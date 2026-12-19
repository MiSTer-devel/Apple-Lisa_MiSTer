// ============================================================================
// sony_drive.sv  --  Virtual Sony 400K/800K and Lisa Twiggy floppy drive + media
//
// Sits at the Lisa FDC's drive-mechanism boundary (the ESFLOPPY signals routed
// out of top.sv / Apple-Lisa.sv). The Lisa's native 6504 floppy controller +
// P6A/LS323 GCR state machine already live in rtl/IO_board.sv; this module is
// the *drive* that a real Sony would be: it answers the addressable drive
// status/control registers, tracks head position, spins a tachometer, and
// streams an on-the-fly 6-and-2 GCR read bitstream from a raw or DiskCopy 4.2
// image on the SD card.
//
// Ported/adapted from MacPlus_MiSTer/rtl/floppy.v + floppy_track_encoder.v
// (refs/MacPlus_MiSTer). Key differences from the Mac reference:
//   * The Lisa has NO IWM. Its state machine reads a raw SERIAL flux line, so
//     this module SERIALIZES the encoder's byte stream onto one output bit
//     (rda_serial) instead of the Mac byte / newByteReady handshake.
//   * In Sony mode top.sv ties RDA==SNS to this one wire, so rda_serial is a
//     mux: GCR flux when the RDDATA register is addressed, else the addressed
//     sense-register level (floppy.v:218-220, 1-bit serialized).
//
// ============================================================================

module sony_drive #(
    // ~2 us bit cell: 2us * 81.50016 MHz ~= 163 clk_sys cycles. Tunable on HW.
    parameter [8:0]  BIT_PERIOD = 9'd163,
    parameter [8:0]  PULSE_W    = 9'd4,     // flux pulse width in clk_sys cycles
    // DiskCopy 4.2 layout for a 400K (single-sided Sony) image:
    // 84-byte header, 409600 data bytes, then 9600 tag bytes.
    parameter [31:0] DC42_DATA_BASE = 32'd84,
    parameter [31:0] DC42_TAG_BASE  = 32'd409684,
    // Twiggy position. 0: lower drive, DR1 and MT1, boot choice 2 (Apple+2),
    // also the Sony drive in A8 mode. 1: upper drive, DR0 and MT0, boot
    // choice 1 (Apple+1), Twiggy only. Boot ROM TWIG1/TWIG2 = DRV1/DRV2.
    parameter        UPPER = 0
)(
    input  wire        clk_sys,
    input  wire        reset,          // active high

    // ---- Drive-mechanism boundary (from top.sv, Sony/ESFLOPPY side) ----
    input  wire [3:0]  PH,             // PH0=CA0, PH1=CA1, PH2=CA2, PH3=LSTRB
    input  wire        HDS,            // = SEL (register-address bit 3 + side)
    input  wire        MT0,
    input  wire        MT1,
    input  wire        _DR0,           // drive select 0 (active low)
    input  wire        _DR1,           // drive select 1 (active low)
    input  wire        WRD,            // write data (serialized flux from the FDC sequencer)
    input  wire        _WRQ,           // write request (low = FDC is writing)
    output wire        rda_serial,     // -> top.RDA_ESFLOPPY (RDA == SNS)

    // ---- Media / OSD ----
    input  wire        twiggy,
    output wire        sns,
    input  wire        eject_button,   // Twiggy front-panel eject button (high = pressed)
    input  wire        drive800k,      // mechanism option sampled during reset
    input  wire        img_mounted,    // slot-1 mount pulse
    input  wire [63:0] img_size,
    input  wire        img_readonly,   // hps_io: mounted read-only (valid at the mount pulse)
    output wire        disk_present,   // status LED / OSD

    // ---- SD/HPS (slot 1) ----
    output reg  [31:0] sd_lba,
    output reg         sd_rd,
    output reg         sd_wr,          // dirty-sector writeback (W4)
    input  wire        sd_ack,
    input  wire  [7:0] sd_buff_addr,
    input  wire [15:0] sd_buff_dout,
    output wire [15:0] sd_buff_din,    // writeback block cache readout
    input  wire        sd_buff_wr
);


    // ------------------------------------------------------------------
    // Drive select / register addressing (live-tunable via the LFLP JTAG source
    // during bring-up: phmap picks how PH[3:0]/HDS map to the Sony CA/SEL/LSTRB
    // register-select lines -- the #1 unknown vs the real 6504 firmware).
    //   read addr {CA2,CA1,CA0,SEL}; write addr = read[2:0]; write data = read[3].
    // ------------------------------------------------------------------
    wire       sel   = !twiggy ? !UPPER && (~_DR0 | ~_DR1) :
                       UPPER   ? (!_DR0 && _DR1) : (_DR0 && !_DR1);
    wire       motor = UPPER ? MT0 : MT1;
    wire [1:0] phmap;                              // from LFLP source (default 0)
    wire       lstrb_is_hds;                       // from LFLP source (default 0)

    wire [3:0] ra0 = {PH[2], PH[1], PH[0], HDS};   // standard (floppy.v:152)
    wire [3:0] ra1 = {PH[0], PH[1], PH[2], HDS};   // PH order reversed
    wire [3:0] ra2 = {HDS,   PH[2], PH[1], PH[0]}; // HDS as MSB
    wire [3:0] ra3 = {PH[3], PH[2], PH[1], PH[0]}; // PH3 as SEL, HDS unused
    wire [3:0] raddr = (phmap==2'd0)?ra0:(phmap==2'd1)?ra1:(phmap==2'd2)?ra2:ra3;
    wire [2:0] waddr = raddr[2:0];                 // write reg addr = read[2:0]
    wire       wca2  = raddr[3];                   // write data bit (CA2)
    wire       lstrb = lstrb_is_hds ? HDS : PH[3];

    // falling edge of LSTRB latches register writes
    reg lstrb_d;
    always @(posedge clk_sys) lstrb_d <= lstrb;
    wire lstrb_edge = (lstrb == 1'b0) && (lstrb_d == 1'b1);

    // drive register file
    reg [15:0] driveRegs;
    reg [6:0]  sony_track;
    reg        wprot = 1'b1;
    reg image_twiggy = 0;
    wire [6:0] twig_track;
    wire twig_eject, on_disk, twig_timing;
    twiggy_mechanism carriage(
        .clk(clk_sys), .reset(reset || !twiggy), .selected(sel), .ph(PH), .side(HDS),
        .inserted(disk_present), .protected_disk(wprot), .button(eject_button), .sense(sns),
        .track(twig_track), .eject(twig_eject), .on_disk(on_disk),
        .timing(twig_timing));
    // The Twiggy timing track (carriage -1) gets its own track number. It
    // lives only in the track buffer: ROM 40 formats and reads it back to
    // calibrate the speed, and it never reaches the image.
    localparam [6:0] T_TIMING = 7'd126;
    wire [6:0] driveTrack = !twiggy ? sony_track : twig_timing ? T_TIMING : twig_track;
    reg        tach_q;      // TACH kept separate (driven by its own always block)
    reg        disk_in = 1'b0;  // disk-in-place latch (survives CPU reset; see below)
    reg        image_dc42 = 1'b0;
    reg        image_tags = 1'b0;

    localparam DIRTN   = 4'd0;  // R/W step direction (0=toward 79, 1=toward 0)
    localparam CSTIN   = 4'd1;  // R disk-in-place (1 = no disk)
    localparam STEPR   = 4'd2;  // R stepping(1=done)  W 0=step
    localparam WRTPRT  = 4'd3;  // R 0=write protected
    localparam MOTORON = 4'd4;  // R/W 0=motor on
    localparam TK0     = 4'd5;  // R 0=head at track 0
    localparam EJECT   = 4'd6;  // W 1=eject
    localparam TACH    = 4'd7;  // R tachometer
    localparam RDDATA0 = 4'd8;  // R read data, side 0
    localparam RDDATA1 = 4'd9;  // R read data, side 1

    // ------------------------------------------------------------------
    // The bundled SS+DS A8 ROM probes SIDES before a disk is inserted.
    // ------------------------------------------------------------------
    reg double_head = 1'b0;
    reg image_ds = 1'b0;
    always @(posedge clk_sys)
        if (reset) double_head <= drive800k;

    wire [15:0] sense_reg = {
        1'b0,                  // 15 DRVIN     (0 = drive installed)
        1'b0,                  // 14 INSTALLED (0 = present)
        1'b0,                  // 13 READY     (0 = ready)
        double_head,           // 12 SIDES (mechanism, independent of media)
        1'b0,                  // 11 unused
        1'b0,                  // 10 SUPERDR   (0 = not a superdrive)
        1'b0,                  //  9 RDDATA1   (served by flux mux)
        1'b0,                  //  8 RDDATA0   (served by flux mux)
        tach_q,                //  7 TACH
        1'b0,                  //  6 switched
        ~(driveTrack == 7'd0), //  5 TK0
        driveRegs[MOTORON],    //  4 MOTORON
        ~wprot,                //  3 WRTPRT (0 = protected; from hps_io img_readonly)
        1'b1,                  //  2 STEP complete
        ~disk_present,        //  1 CSTIN disk-in-place (1 = no disk)
        driveRegs[DIRTN]       //  0 DIRTN
    };

    // Disk-in-place is a PHYSICAL property of the drive: it is set when an image
    // is mounted and must SURVIVE the Lisa CPU reset (which pulses sony_drive's
    // `reset` repeatedly during boot). Gating it on `reset` made the drive report
    // "no disk" after the first boot reset. Cleared only by an eject.
    wire eject_wr = twiggy ? twig_eject : sel && lstrb_edge && (waddr == EJECT[2:0]) && wca2;
    // MiSTer Main sends size before the slot's mount notice. Latch both
    // format and write protection there, since the inputs are shared.
    localparam [63:0] RAW_SIZE = 64'd409600;
    localparam [63:0] DC42_SIZE = RAW_SIZE + {32'd0, DC42_DATA_BASE};
    localparam [63:0] DC42_TAGGED_SIZE = {32'd0, DC42_TAG_BASE} + 64'd9600;
    localparam [63:0] RAW_DS = RAW_SIZE + RAW_SIZE;
    localparam [63:0] DC42_DS = DC42_SIZE + RAW_SIZE;
    localparam [63:0] TAGGED_DS = DC42_DS + 64'd19200;
    // mount diagnostics for the LFLP probe
    reg        mnt_seen = 1'b0, eject_seen = 1'b0;
    reg [1:0]  mnt_cnt  = 2'd0;
    reg        img_mounted_d = 1'b0;
    wire       img_size_nz = (img_size != 64'd0);
    wire       mount_event = img_mounted && !img_mounted_d;
    wire       mount_ds = img_size == RAW_DS || img_size == DC42_DS || img_size == TAGGED_DS;
    // FileWare: 1702 sectors, either raw or DC42 with optional 12-byte tags.
    // The Bitsavers dumps pad the file to 892928 bytes.
    wire twig_tags = img_size == 891932 || img_size == 892928;
    wire twig_image = twig_tags || img_size == 871424 || img_size == 871508;
    wire       tagged_dc42 = twig_tags || (img_size == DC42_TAGGED_SIZE) || (img_size == TAGGED_DS);
    wire       dc42 = tagged_dc42 || img_size == 871508 || (img_size == DC42_SIZE) || (img_size == DC42_DS);
    always @(posedge clk_sys) begin
        img_mounted_d <= img_mounted;
        if (eject_wr) eject_seen <= 1'b1;

        if (mount_event) begin
            mnt_seen   <= 1'b1;
            mnt_cnt    <= mnt_cnt + 2'd1;
            image_twiggy <= twig_image;
            disk_in    <= twig_image || dc42 || (img_size == RAW_SIZE) || mount_ds;
            image_ds   <= mount_ds;
            wprot      <= img_readonly;
            image_dc42 <= dc42;
            image_tags <= tagged_dc42;
        end else if (eject_wr) disk_in <= 1'b0;
    end

    // ------------------------------------------------------------------
    // Register writes: DIRTN / STEP / MOTORON / EJECT  (floppy.v)
    // ------------------------------------------------------------------
    always @(posedge clk_sys) begin
        if (reset) begin
            driveRegs[DIRTN]   <= 1'b0;
            driveRegs[MOTORON] <= 1'b1;      // motor off
            sony_track         <= 7'd0;
        end else begin
            if (sel && lstrb_edge) begin
                case (waddr)
                    DIRTN[2:0]:   driveRegs[DIRTN]   <= wca2;         // ca2 = write data
                    MOTORON[2:0]: driveRegs[MOTORON] <= wca2;
                    STEPR[2:0]: if (wca2 == 1'b0) begin              // step
                        if (driveRegs[DIRTN] == 1'b0 && sony_track != 7'd79)
                            sony_track <= sony_track + 7'd1;
                        if (driveRegs[DIRTN] == 1'b1 && sony_track != 7'd0)
                            sony_track <= sony_track - 7'd1;
                    end
                    default: ;
                endcase
            end
        end
    end

    // force_absent: JTAG-scriptable EJECT (source[16]). The Lisa boot ROM only
    // arms the disk-inserted interrupt when it reaches the STARTUP FROM dialog,
    // so a disk mounted before that is never noticed. Pulsing force_absent
    // 1->0 at the menu generates a fresh insertion event (6504 sees eject then
    // insert) -> FDIR -> the ROM auto-boots the floppy.
    wire   force_absent, force_motor;              // from LFLP source (default 0)
    assign disk_present = disk_in && (image_twiggy == twiggy) && !force_absent && (!image_ds || double_head);

    // $1305 in the A8 SS+DS ROM selects $0408/$0409 (inverted HDS)
    // before addressing RDDATA. Status reads also toggle HDS, so retain
    // the last data head across sense accesses and the write burst.
    reg head = 0;
    wire reading_data = sel && !lstrb && (raddr == RDDATA0 || raddr == RDDATA1);
    always @(posedge clk_sys) begin
        if (reset || mount_event) head <= 0;
        else if (reading_data && _WRQ) head <= raddr[0];
    end
    wire drive_side = twiggy ? HDS : image_ds && head;
    wire   motor_on     = ~driveRegs[MOTORON] | force_motor;

    // ------------------------------------------------------------------
    // Tachometer  (floppy.v:308-340, periods rescaled 8.125 -> 81.5 MHz, x~10)
    // ------------------------------------------------------------------
    reg  [17:0] tachTimer;
    reg  [17:0] tachPeriod;
    always @(*) begin
        case (driveTrack[6:4])
            3'd0:    tachPeriod = 18'd100260; // tracks  0-15
            3'd1:    tachPeriod = 18'd91494;  // tracks 16-31
            3'd2:    tachPeriod = 18'd83170;  // tracks 32-47
            3'd3:    tachPeriod = 18'd74857;  // tracks 48-63
            default: tachPeriod = 18'd66545;  // tracks 64-79
        endcase
    end
    // TACH period is live-tunable via the LFLP source [31:19] (units of 32
    // clk_sys cycles; 0 = use the per-zone default) so the 6504 speed-lock can
    // be swept on hardware without recompiling.
    wire [8:0]  tach_ovr        = flp_src[31:23];
    wire [3:0]  sync_cells_ovr  = flp_src[22:19];   // self-sync byte cell count override (0=default 10)
    wire [17:0] tach_period_eff = (tach_ovr != 9'd0) ? {tach_ovr, 8'd0} : tachPeriod;
    always @(posedge clk_sys) begin
        if (reset) begin
            tachTimer <= 18'd0;
            tach_q    <= 1'b0;
        end else if (tachTimer >= tach_period_eff) begin
            tachTimer <= 18'd0;
            tach_q    <= ~tach_q;
        end else begin
            tachTimer <= tachTimer + 18'd1;
        end
    end

    // ------------------------------------------------------------------
    // 22 data sectors and 132 tag words fit in 5764 words. Keep
    // the Sony layout for existing diagnostic probes.
    wire [12:0] tag_wbase = twiggy ? 13'd5632 : 13'd3072;
    (* ramstyle = "M10K" *) reg [15:0] trackbuf [0:5763];

    // write port (SD loader + FDC write decoder, loader wins) and read port
    // (GCR encoder) -> inferred dual-port
    reg  [12:0] load_widx;
    reg         load_we;
    reg  [15:0] load_wdata;
    reg  [12:0] wrw_widx;
    reg         wrw_we;
    reg  [15:0] wrw_wdata;
    always @(posedge clk_sys) begin
        if (load_we)      trackbuf[load_widx] <= load_wdata;
        else if (wrw_we)  trackbuf[wrw_widx]  <= wrw_wdata;
    end

    // Encoder source-byte selectors -> per-track buffer word/byte. A Lisa sector
    // is 524 bytes: src_offset 0..11 = tags (buffer word tag_wbase + sector*6 + t/2),
    // 12..523 = data (buffer word sector*256 + (off-12)/2). Two register stages
    // preserve the read latency the encoder's prefetch pipeline expects.
    wire [4:0] enc_sector;
    wire [9:0] enc_srcoff;
    wire       enc_istag = (enc_srcoff < 10'd12);
    wire [9:0] enc_doff  = enc_srcoff - 10'd12;
    wire [12:0] enc_word = enc_istag
        ? (tag_wbase + {6'd0, enc_sector, 2'b00} + {7'd0, enc_sector, 1'b0} + {9'd0, enc_srcoff[3:1]})
        : ({enc_sector, 8'd0} + {4'd0, enc_doff[8:1]});
    wire       enc_bytesel = enc_istag ? enc_srcoff[0] : enc_doff[0];

    reg  [12:0] enc_word_r;
    reg         enc_bsel_r;
    reg  [15:0] rd_word;
    reg         rd_sel;
    reg         zero_tag_r, zero_tag;
    always @(posedge clk_sys) begin
        enc_word_r <= enc_word;
        enc_bsel_r <= enc_bytesel;
        zero_tag_r <= enc_istag && !image_tags;
        rd_word    <= trackbuf[enc_word_r];
        rd_sel     <= enc_bsel_r;
        zero_tag   <= zero_tag_r;
    end
    wire [7:0] enc_idata = zero_tag ? 8'd0 : (rd_sel ? rd_word[15:8] : rd_word[7:0]);

    // ------------------------------------------------------------------
    // Per-zone running sector total (soff) and sectors-per-track (spt) for the
    // track being loaded. IMPORTANT: these are derived from ld_track (the track
    // LATCHED at load start), NOT the live driveTrack -- otherwise a head step
    // during a load would shift soff under the in-flight fetch and mislabel the
    // buffer. Mirrors the encoder's shift-add math.
    // ------------------------------------------------------------------
    reg        ld_side;
    reg  [6:0] ld_track;                     // track latched for the current load
    // Twiggy DC42 stores all of side 0, then all of side 1.
    // Zone boundaries are cumulative track and sector counts.
    reg [4:0] twig_spt;
    reg [10:0] twig_base;
    always @* begin
        if (ld_track < 4) begin twig_spt = 22; twig_base = 0 + ld_track * 11'd22; end
        else if (ld_track < 11) begin twig_spt = 21; twig_base = 4 + ld_track * 11'd21; end
        else if (ld_track < 17) begin twig_spt = 20; twig_base = 15 + ld_track * 11'd20; end
        else if (ld_track < 23) begin twig_spt = 19; twig_base = 32 + ld_track * 11'd19; end
        else if (ld_track < 29) begin twig_spt = 18; twig_base = 55 + ld_track * 11'd18; end
        else if (ld_track < 35) begin twig_spt = 17; twig_base = 84 + ld_track * 11'd17; end
        else if (ld_track < 42) begin twig_spt = 16; twig_base = 119 + ld_track * 11'd16; end
        else begin twig_spt = 15; twig_base = 161 + ld_track * 11'd15; end
    end
    // Timing track: ROM 40 formats it with 14 sectors, then 15 (21 on side
    // 1), counts that no interleave table covers. Like ESFloppy, keep the
    // headers in the order they arrive (physical slots) and play them back
    // as written: {track, sector, side, format}, six bits each.
    reg  [6:0] loaded_track = 7'd127;  // invalid at power-up so the first track loads
    wire       timing_loaded = loaded_track == T_TIMING;
    reg  [4:0] tt_count = 5'd0;        // headers written since the track loaded
    reg [23:0] tt_hdr [0:21];
    wire [4:0] spt = timing_loaded ? tt_count : twiggy ? twig_spt :
        (ld_track[6:4]==3'd0)?5'd12:(ld_track[6:4]==3'd1)?5'd11:
        (ld_track[6:4]==3'd2)?5'd10:(ld_track[6:4]==3'd3)?5'd9:5'd8;
    wire [6:0] trackm1 = ld_track - 7'd1;
    wire [9:0] tt12 = {ld_track,3'b000} + {1'b0,ld_track,2'b00};
    wire [9:0] tt11 = {ld_track,3'b000} + {2'b00,ld_track,1'b0} + {3'b000,ld_track};
    wire [9:0] tt10 = {ld_track,3'b000} + {2'b00,ld_track,1'b0};
    wire [9:0] tt9  = {ld_track,3'b000} + {3'b000,ld_track};
    wire [9:0] tt8  = {ld_track,3'b000};
    wire [9:0] single_base =
        (ld_track==7'd0)?10'd0:
        (trackm1[6:4]==3'd0)?tt12:
        (trackm1[6:4]==3'd1)?(tt11+10'd16):
        (trackm1[6:4]==3'd2)?(tt10+10'd48):
        (trackm1[6:4]==3'd3)?(tt9 +10'd96):
        (tt8+10'd160);

    // ------------------------------------------------------------------
    // Sony image order is cylinder 0 lower, cylinder 0 upper, cylinder 1
    // lower, etc. Tags follow all data sectors in the same order.
    wire [10:0] soff = twiggy ? twig_base + (ld_side ? 11'd851 : 11'd0) :
                         image_ds ? {single_base, 1'b0} + (ld_side ? {6'd0, spt} : 11'd0)
                                : {1'b0, single_base};
    wire [19:0] tag_base = twiggy ? 20'd871508 : image_ds ? DC42_DS[19:0] : DC42_TAG_BASE[19:0];

    // SD track-load engine. Load DATA, then TAGS when the image has them. Each job
    // copies `wcount` 16-bit words starting at image word `src_wbase` into the
    // track buffer at word `dst_wbase`, streaming whole SD blocks and skipping
    // the leading partial-block words. Handles the DC42 84-byte header (data at
    // byte 84 = word 42) and the separate tag block (byte 409684 or 819284),
    // both word-aligned because sector/tag strides are even.
    //   buffer layout (16-bit words): DATA sector s -> [s*256 .. s*256+255];
    //                                 TAGS sector s -> [tag_wbase + s*6 .. +5] (12 B)
    // ------------------------------------------------------------------
    wire [9:0] data_offset = image_dc42 ? DC42_DATA_BASE[9:0] : 10'd0;
    // Register the geometry once per load, before either address calculation.
    // Writeback uses this same base until the cached track is replaced.
    reg [10:0] cached_sector_base;
    wire [19:0] data_src = {11'd0, data_offset[9:1]} + {1'b0, cached_sector_base, 8'd0};
    wire [19:0] tag_src  = {1'b0, tag_base[19:1]} + {7'd0, cached_sector_base, 2'b00}
                                                + {8'd0, cached_sector_base, 1'b0};
    wire [12:0] data_cnt = {spt, 8'd0};                            // spt*256 data words
    wire [12:0] tag_cnt  = {6'd0, spt, 2'b00} + {7'd0, spt, 1'b0}; // spt*6 tag words

    localparam LD_IDLE=4'd0, LD_SETUP=4'd1, LD_REQ=4'd2, LD_STREAM=4'd3, LD_BLKDONE=4'd4,
               FB_SECTOR=4'd5, LD_GEOMETRY=4'd6,
               FB_SETUP=4'd8, FB_RDREQ=4'd9, FB_RDSTR=4'd10, FB_PATCH=4'd11,
               FB_WRREQ=4'd12, FB_WRSTR=4'd13;
    reg [3:0]  ld_state;
    reg        job;                          // 0 = data, 1 = tags
    reg [15:0] cur_block;
    reg [7:0]  skip_left;
    reg [12:0] words_written;
    reg [12:0] wcount;
    reg [12:0] dst_wbase;
    reg        loaded_side;
    reg        sd_ack_d;

    wire [19:0] job_src = (job==1'b0) ? data_src : tag_src;
    wire [12:0] job_cnt = (job==1'b0) ? data_cnt : tag_cnt;
    wire [12:0] job_dst = (job==1'b0) ? 13'd0 : tag_wbase;

    // Bulletproof reload: load whenever a disk is present and the buffer does
    // not hold the current track. loaded_track resets to 127 (invalid), so a
    // fresh disk or a post-reset state always triggers a load. Combinational so
    // there is no pulse to miss.
    // The timing track ignores HDS: ROM 40 uses one side for it, and a side
    // change there would wipe the sectors it just formatted.
    wire cache_hit = driveTrack == loaded_track && (drive_side == loaded_side || timing_loaded);
    wire need_load = disk_present && !cache_hit;

    // sticky diagnostics (survive reset) for the LFLP probe
    reg load_ever = 1'b0, sdack_ever = 1'b0;
    always @(posedge clk_sys) begin
        if (ld_state == LD_REQ) load_ever  <= 1'b1;
        if (sd_ack)             sdack_ever <= 1'b1;
    end

    // ---- W4: dirty-sector writeback -----------------------------------
    // Raw sectors fill one whole file block. DC42 sectors span two blocks
    // after the header, with optional tags in a separate region. Read the
    // existing file block only when patching a portion of it.
    reg [7:0] wb_even [0:255];
    reg [7:0] wb_odd  [0:255];
    reg [7:0] wb_evq, wb_odq;
    always @(posedge clk_sys) begin
        wb_evq <= wb_even[sd_buff_addr];
        wb_odq <= wb_odd[sd_buff_addr];
    end
    assign sd_buff_din = {wb_odq, wb_evq};

    reg  [4:0] fb_sector = 5'd0;
    reg  [2:0] fb_job = 3'd0;
    reg [19:0] fb_lba = 20'd0;
    reg  [9:0] fb_lo = 10'd0, fb_hi = 10'd0, fb_i = 10'd0, fb_soff_cur = 10'd0;
    reg  [3:0] fb_len1 = 4'd0;
    reg        fb_istag = 1'b0;
    reg  [1:0] fb_ph = 2'd0;
    reg [12:0] fb_raddr = 13'd0;
    wire [15:0] fb_q;
    reg        fb_clr_stb = 1'b0;
    reg  [4:0] fb_clr_sec = 5'd0;
    reg  [7:0] fb_flushed = 8'd0;              // sectors flushed (probe)

    reg  [10:0] fb_sabs;
    reg  [19:0] fb_tagaddr;
    wire [8:0]  fb_tag_offset = fb_tagaddr[8:0];
    wire        fb_tag_split  = fb_tag_offset > 9'd500;
    reg [21:0] wr_dirty = 0;              // per-sector dirty flags
    integer dirty_index;
    reg [4:0] fb_pick;
    always @* begin
        fb_pick = 0;
        for (dirty_index = 21; dirty_index >= 0; dirty_index = dirty_index - 1)
            if (wr_dirty[dirty_index]) fb_pick = dirty_index[4:0];
    end
    // Guest eject clears disk_in but leaves the file open for writeback.
    // Only a slot change or reset cancels pending writes.
    wire fb_ok = (|wr_dirty) && !fb_clr_stb && (wr_settle == 20'd0) && !wr_active
                 && !wprot;

    always @(posedge clk_sys) begin
        sd_ack_d   <= sd_ack;
        load_we    <= 1'b0;
        fb_clr_stb <= 1'b0;

        if (reset || mount_event) begin
            ld_state     <= LD_IDLE;
            sd_rd        <= 1'b0;
            sd_wr        <= 1'b0;
            sd_lba       <= 32'd0;
            job          <= 1'b0;
            loaded_track <= 7'd127;
        end else begin
            case (ld_state)
                LD_IDLE: begin
                    // Finish writing the cached track before replacing it.
                    if (fb_ok) begin
                        fb_sector <= fb_pick;
                        fb_job    <= 3'd0;
                        ld_state  <= FB_SECTOR;
                    end else if (need_load && !(|wr_dirty) && driveTrack == T_TIMING) begin
                        // Nothing to read: the format writes fill it.
                        loaded_track <= T_TIMING;
                        loaded_side  <= drive_side;
                    end else if (need_load && !(|wr_dirty)) begin
                        loaded_track <= 7'd127; // buffer is being overwritten
                        ld_side  <= drive_side;
                        ld_track <= driveTrack;   // latch the track for this load
                        job      <= 1'b0;
                        ld_state <= LD_GEOMETRY;
                    end
                end

                FB_SECTOR: begin
                    fb_sabs  <= cached_sector_base + {6'd0, fb_sector};
                    ld_state <= FB_SETUP;
                end

                FB_SETUP: begin
                    fb_ph <= 2'd0;
                    case (fb_job)
                    3'd0: begin
                        // Prepare the tag address while starting the data block.
                        if (image_tags)
                            fb_tagaddr <= tag_base + {6'd0, fb_sabs, 3'b000}
                                                   + {7'd0, fb_sabs, 2'b00};
                        fb_lba <= {9'd0, fb_sabs};             // data block s_abs
                        fb_lo  <= data_offset;  fb_hi <= 10'd512;
                        fb_soff_cur <= 10'd0;  fb_istag <= 1'b0;
                        fb_i <= 10'd0;
                        ld_state <= image_dc42 ? FB_RDREQ : FB_PATCH;
                    end
                    3'd1: begin
                        fb_lba <= {9'd0, fb_sabs} + 20'd1;     // data spill block
                        fb_lo  <= 10'd0;   fb_hi <= data_offset;
                        fb_soff_cur <= 10'd512 - data_offset; fb_istag <= 1'b0;
                        ld_state <= FB_RDREQ;
                    end
                    3'd2: begin
                        fb_lba <= {9'd0, fb_tagaddr[19:9]};     // tag block
                        fb_lo  <= {1'b0, fb_tag_offset};
                        // A split leaves 1 to 11 bytes in this block, so the
                        // low four bits of 512 - offset give the full length.
                        fb_len1 <= fb_tag_split ? (4'd0 - fb_tag_offset[3:0]) : 4'd12;
                        fb_hi  <= fb_tag_split ? 10'd512 : ({1'b0, fb_tag_offset} + 10'd12);
                        fb_soff_cur <= 10'd0;  fb_istag <= 1'b1;
                        ld_state <= FB_RDREQ;
                    end
                    3'd3: begin
                        if (fb_len1 == 4'd12) begin             // no straddle: done
                            fb_clr_stb <= 1'b1; fb_clr_sec <= fb_sector;
                            fb_flushed <= fb_flushed + 8'd1;
                            ld_state   <= LD_IDLE;
                        end else begin
                            fb_lba <= fb_tagaddr[19:9] + 20'd1;
                            fb_lo  <= 10'd0;
                            fb_hi  <= 10'd12 - {6'd0, fb_len1};
                            fb_soff_cur <= {6'd0, fb_len1}; fb_istag <= 1'b1;
                            ld_state <= FB_RDREQ;
                        end
                    end
                    default: begin
                        fb_clr_stb <= 1'b1; fb_clr_sec <= fb_sector;
                        fb_flushed <= fb_flushed + 8'd1;
                        ld_state   <= LD_IDLE;
                    end
                    endcase
                end

                FB_RDREQ: begin
                    if (!sd_ack) begin
                        sd_lba   <= {12'd0, fb_lba};
                        sd_rd    <= 1'b1;
                        ld_state <= FB_RDSTR;
                    end
                end

                FB_RDSTR: begin
                    if (sd_ack && sd_buff_wr) begin
                        wb_even[sd_buff_addr] <= sd_buff_dout[7:0];
                        wb_odd [sd_buff_addr] <= sd_buff_dout[15:8];
                    end
                    if (sd_ack_d && !sd_ack) begin
                        sd_rd    <= 1'b0;
                        fb_i     <= fb_lo;
                        fb_ph    <= 2'd0;
                        ld_state <= FB_PATCH;
                    end
                end

                FB_PATCH: begin
                    if (fb_i >= fb_hi) begin
                        ld_state <= FB_WRREQ;
                    end else begin
                        case (fb_ph)
                        2'd0: begin
                            fb_raddr <= fb_istag
                                ? (tag_wbase + {6'd0, fb_sector, 2'b00}
                                            + {7'd0, fb_sector, 1'b0}
                                            + {9'd0, fb_soff_cur[3:1]})
                                : ({fb_sector, 8'd0} + {4'd0, fb_soff_cur[9:2], fb_soff_cur[1]});
                            fb_ph <= 2'd1;
                        end
                        2'd1: fb_ph <= 2'd2;    // fb_q loading
                        default: begin
                            if (fb_i[0]) wb_odd [fb_i[9:1]] <= fb_soff_cur[0] ? fb_q[15:8] : fb_q[7:0];
                            else         wb_even[fb_i[9:1]] <= fb_soff_cur[0] ? fb_q[15:8] : fb_q[7:0];
                            fb_i        <= fb_i + 10'd1;
                            fb_soff_cur <= fb_soff_cur + 10'd1;
                            fb_ph       <= 2'd0;
                        end
                        endcase
                    end
                end

                FB_WRREQ: begin
                    if (!sd_ack) begin
                        sd_lba   <= {12'd0, fb_lba};
                        sd_wr    <= 1'b1;
                        ld_state <= FB_WRSTR;
                    end
                end

                FB_WRSTR: begin
                    if (sd_ack_d && !sd_ack) begin
                        sd_wr    <= 1'b0;
                        // Job 4 finishes the sector. Raw has one block,
                        // and tagless DC42 finishes after the data spill.
                        fb_job   <= ((!image_dc42 && fb_job == 3'd0) ||
                                     (!image_tags && fb_job == 3'd1)) ? 3'd4 : fb_job + 3'd1;
                        ld_state <= FB_SETUP;
                    end
                end

                LD_GEOMETRY: begin
                    cached_sector_base <= soff;
                    ld_state <= LD_SETUP;
                end

                LD_SETUP: begin
                    cur_block     <= job_src[19:8];
                    skip_left     <= job_src[7:0];
                    words_written <= 13'd0;
                    wcount        <= job_cnt;
                    dst_wbase     <= job_dst;
                    ld_state      <= LD_REQ;
                end

                LD_REQ: begin
                    if (!sd_ack) begin
                        sd_lba   <= {16'd0, cur_block};
                        sd_rd    <= 1'b1;
                        ld_state <= LD_STREAM;
                    end
                end

                LD_STREAM: begin
                    if (sd_ack && sd_buff_wr) begin
                        if (skip_left != 8'd0) begin
                            skip_left <= skip_left - 8'd1;
                        end else if (words_written < wcount) begin
                            load_we    <= 1'b1;
                            load_widx  <= dst_wbase + words_written;
                            load_wdata <= sd_buff_dout;
                            words_written <= words_written + 12'd1;
                        end
                    end
                    if (sd_ack_d && !sd_ack) begin
                        sd_rd    <= 1'b0;
                        ld_state <= LD_BLKDONE;
                    end
                end

                LD_BLKDONE: begin
                    if (words_written >= wcount) begin
                        if (job == 1'b0 && image_tags) begin
                            job      <= 1'b1;
                            ld_state <= LD_SETUP;
                        end else begin
                            loaded_track <= ld_track;
                            loaded_side  <= ld_side;
                            ld_state     <= LD_IDLE;
                        end
                    end else begin
                        cur_block <= cur_block + 16'd1;
                        ld_state  <= LD_REQ;
                    end
                end
            endcase
        end
    end

    // ------------------------------------------------------------------
    // GCR track encoder
    // ------------------------------------------------------------------
    wire [7:0] enc_odata;
    wire       enc_sync;
    reg        enc_ready;               // pulses once per GCR byte (from serializer)

    // Never splice a partial sector from the old head into the new one.
    reg stream_reset = 1;
    // An unformatted timing track has no sectors: send no flux.
    always @(posedge clk_sys)
        stream_reset <= reset || !disk_present || !cache_hit || mount_event ||
                        (timing_loaded && tt_count == 5'd0);
    wire [23:0] tt_play = tt_hdr[enc_sector < 5'd22 ? enc_sector : 5'd0];

    // Last cell index of a self-sync byte; see the serializer below.
    wire [3:0] sync_cells_eff = (sync_cells_ovr != 4'd0) ? sync_cells_ovr : 4'd11;

    // Twiggy revolution length in bit cells, from ESFloppy's
    // targetTrackLength (GCR byte times). ROM 40 times a revolution of the
    // timing track between $A9 bursts and wants $494F-$49E6 loop counts of
    // 20 6504 cycles, so a short track fails with err_cant_setspd. Our 6504
    // runs at 16.3/8 = 2.0375 MHz, not 2.000, so a real 4-cycle bit cell is
    // 160 clk while ours is 163: each length is ESFloppy's x8 x160/163.
    // Timing track: 11781 bytes on side 0 (14 or 15 sectors), 17266 on side
    // 1 (21). Normal tracks scale with the zone's sector count; ours already
    // run longer than these (12-cell syncs), so they get no padding today.
    reg [17:0] rev_cells;
    always @* begin
        if (!twiggy) rev_cells = 18'd0;
        else if (timing_loaded) rev_cells = drive_side ? 18'd135586 : 18'd92513;
        else case (twig_spt)
            5'd22: rev_cells = 18'd134887;
            5'd21: rev_cells = 18'd128762;
            5'd20: rev_cells = 18'd122637;
            5'd19: rev_cells = 18'd116511;
            5'd18: rev_cells = 18'd110386;
            5'd17: rev_cells = 18'd104253;
            5'd16: rev_cells = 18'd98128;
            default: rev_cells = 18'd91995;
        endcase
    end

    sony_gcr_encoder enc (
        .clk   (clk_sys),
        .ready (enc_ready),
        .rst   (stream_reset),
        .side  (loaded_side),
        .sides (image_ds),
        .twiggy(twiggy), .spt(spt),
        .track (loaded_track),
        .timing(timing_loaded), .header(tt_play),
        .rev_cells_target(rev_cells),
        .sync_cells(sync_cells_eff),
        .o_sector (enc_sector),
        .o_srcoff (enc_srcoff),
        .idata (enc_idata),
        .odata (enc_odata),
        .o_sync (enc_sync)
    );

    // ------------------------------------------------------------------
    // Serializer: shift each GCR byte MSB-first onto flux_bit at the bit rate.
    // HW TODO(M3): 10-cell self-sync for sync bytes; fine timing sweep.
    // ------------------------------------------------------------------
    // The Lisa spins the drive whenever it is SELECTED (it does not use the Sony
    // MOTORON register; the firmware left it off on hardware). force_motor keeps
    // a live override for experiments.
    wire active = (sel && (!twiggy || (motor && (on_disk || timing_loaded)))) | force_motor;

    reg [8:0] bit_div;
    reg [3:0] cell_idx;
    reg [7:0] shreg;
    reg       load_next;
    reg       flux;
    reg       cur_sync;   // current byte is a self-sync byte -> 10 cells

    // Self-sync bytes get extra cells (default 10 = 0xFF + 2 zero cells, the gap
    // the FDC sequencer needs to establish byte framing); tunable via source to
    // find the count that locks the frame (watch LSEQ.saw_addr). Normal = 8.
    // Default 11 -> 12-cell self-sync bytes. 10-cell (value 9) is the Sony
    // nominal, but the 6504 firmware deselects RDDATA for ~30 CPU cycles
    // (S13cd re-select) between the address field and the data-mark hunt,
    // costing the sequencer ~1 sync byte of re-framing; at 10 cells the
    // remaining gap was marginal and find_data_header timed out (~half the
    // attempts, err $48). Measured on hw: 12-cell syncs -> $48 = 0.
    // (sync_cells_eff is declared above the encoder, which also needs it.)
    wire [3:0] cells_last = cur_sync ? sync_cells_eff : 4'd7;

    always @(posedge clk_sys) begin
        enc_ready <= 1'b0;
        flux      <= 1'b0;

        if (stream_reset) begin
            bit_div   <= 9'd0;
            cell_idx  <= 4'd0;
            shreg     <= 8'hFF;
            load_next <= 1'b0;
            cur_sync  <= 1'b0;
        end else begin
            if (load_next) begin
                shreg     <= enc_odata;   // encoder byte is valid now (after ready)
                cur_sync  <= enc_sync;    // latch its sync flag with it
                load_next <= 1'b0;
            end

            if (active) begin
                // flux pulse at start of a bit cell if the current bit is 1.
                // At a BYTE boundary shreg still holds the old byte's bit0 for
                // one clk (load_next latches enc_odata this cycle), so use the
                // incoming byte's bit7 directly: without this, the first pulse
                // after a 0-ending byte started 1 clk late and was only 19 clk
                // wide -- narrower than the FDC sequencer's exactly-20-clk
                // sample grid, so at ~1/20 of cell phases the pulse fell in the
                // blind spot and the byte's leading '1' vanished (a 3-bit slip
                // after absorbing the leading zeros). That was the intermittent
                // track/sector-deterministic address-field corruption on hw.
                if (bit_div < pulse_w_eff && cell_idx <= cells_last &&
                    (load_next ? enc_odata[7] : shreg[7]))
                    flux <= 1'b1;

                if (bit_div >= bit_period_eff - 9'd1) begin
                    bit_div <= 9'd0;
                    if (cell_idx >= cells_last) begin
                        cell_idx  <= 4'd0;
                        enc_ready <= 1'b1;    // advance encoder to next byte
                        load_next <= 1'b1;    // latch its odata next cycle
                    end else begin
                        cell_idx <= cell_idx + 4'd1;
                        shreg    <= {shreg[6:0], 1'b0};
                    end
                end else begin
                    bit_div <= bit_div + 9'd1;
                end
            end
        end
    end

    // ------------------------------------------------------------------
    // Output mux: one serial line == RDA == SNS in Sony mode.
    // ------------------------------------------------------------------
    // flux_invert (LFLP source[15]): real Apple drives use active-LOW read pulses
    // (idle high, pulse low). Live-tunable so the FDC sequencer's expected
    // polarity can be found on hardware.
    wire flux_out = flux_invert ? ~flux : flux;
    assign rda_serial =
        ~sel                              ? 1'b1 :          // not selected -> idle high
        (twiggy || raddr == RDDATA0 || raddr == RDDATA1) ? (stream_reset ? flux_invert : flux_out) :
                                            sense_reg[raddr]; // else -> held status level

    // ==================================================================
    // WRITE PATH: decode the FDC's WRD stream back into sector data and
    // commit it to the track buffer.
    //
    // While _WRQ is low the 6504 firmware (cycle-timed `sta q6h` loops)
    // serializes GCR bytes through the P6A sequencer onto WRD. We decode it
    // like real flux: quantize the interval between WRD EDGES (any toggle;
    // edges <100 clk apart are the two edges of one pulse and the second is
    // ignored) in write-clock cells of 8 sequencer ticks = 160 clk. An
    // interval of ~n cells contributes (n-1) zero bits and a 1. Bytes frame
    // on the leading 1 reaching bit 7 (exactly like the read sequencer).
    // Byte stream: hunt D5 AA AD, take the sector byte, then 6&2-decode the
    // 699 GCR bytes (inverse of sony_gcr_encoder's whitening chain) and
    // write the 524 payload bytes pairwise into the track buffer words.
    // Address-field writes (format, D5 AA 96) only matter on the timing
    // track, which keeps them; the fixed layout regenerates all others.
    // ==================================================================
    function automatic [6:0] denib;   // {valid, 6-bit value} from a GCR byte
        input [7:0] g;
        begin
            case (g)
            8'h96: denib={1'b1,6'h00}; 8'h97: denib={1'b1,6'h01}; 8'h9a: denib={1'b1,6'h02}; 8'h9b: denib={1'b1,6'h03};
            8'h9d: denib={1'b1,6'h04}; 8'h9e: denib={1'b1,6'h05}; 8'h9f: denib={1'b1,6'h06}; 8'ha6: denib={1'b1,6'h07};
            8'ha7: denib={1'b1,6'h08}; 8'hab: denib={1'b1,6'h09}; 8'hac: denib={1'b1,6'h0a}; 8'had: denib={1'b1,6'h0b};
            8'hae: denib={1'b1,6'h0c}; 8'haf: denib={1'b1,6'h0d}; 8'hb2: denib={1'b1,6'h0e}; 8'hb3: denib={1'b1,6'h0f};
            8'hb4: denib={1'b1,6'h10}; 8'hb5: denib={1'b1,6'h11}; 8'hb6: denib={1'b1,6'h12}; 8'hb7: denib={1'b1,6'h13};
            8'hb9: denib={1'b1,6'h14}; 8'hba: denib={1'b1,6'h15}; 8'hbb: denib={1'b1,6'h16}; 8'hbc: denib={1'b1,6'h17};
            8'hbd: denib={1'b1,6'h18}; 8'hbe: denib={1'b1,6'h19}; 8'hbf: denib={1'b1,6'h1a}; 8'hcb: denib={1'b1,6'h1b};
            8'hcd: denib={1'b1,6'h1c}; 8'hce: denib={1'b1,6'h1d}; 8'hcf: denib={1'b1,6'h1e}; 8'hd3: denib={1'b1,6'h1f};
            8'hd6: denib={1'b1,6'h20}; 8'hd7: denib={1'b1,6'h21}; 8'hd9: denib={1'b1,6'h22}; 8'hda: denib={1'b1,6'h23};
            8'hdb: denib={1'b1,6'h24}; 8'hdc: denib={1'b1,6'h25}; 8'hdd: denib={1'b1,6'h26}; 8'hde: denib={1'b1,6'h27};
            8'hdf: denib={1'b1,6'h28}; 8'he5: denib={1'b1,6'h29}; 8'he6: denib={1'b1,6'h2a}; 8'he7: denib={1'b1,6'h2b};
            8'he9: denib={1'b1,6'h2c}; 8'hea: denib={1'b1,6'h2d}; 8'heb: denib={1'b1,6'h2e}; 8'hec: denib={1'b1,6'h2f};
            8'hed: denib={1'b1,6'h30}; 8'hee: denib={1'b1,6'h31}; 8'hef: denib={1'b1,6'h32}; 8'hf2: denib={1'b1,6'h33};
            8'hf3: denib={1'b1,6'h34}; 8'hf4: denib={1'b1,6'h35}; 8'hf5: denib={1'b1,6'h36}; 8'hf6: denib={1'b1,6'h37};
            8'hf7: denib={1'b1,6'h38}; 8'hf9: denib={1'b1,6'h39}; 8'hfa: denib={1'b1,6'h3a}; 8'hfb: denib={1'b1,6'h3b};
            8'hfc: denib={1'b1,6'h3c}; 8'hfd: denib={1'b1,6'h3d}; 8'hfe: denib={1'b1,6'h3e}; 8'hff: denib={1'b1,6'h3f};
            default: denib = 7'd0;
            endcase
        end
    endfunction

    // --- WRD edge -> bit -> byte assembly --------------------------------
    reg        wrd_d = 1'b0, wrq_d = 1'b1;
    reg [10:0] wr_ival = 11'h7FF;             // clk since last accepted edge (sat)
    reg [7:0]  wr_sh = 8'd0;                  // leading-1 framed shift register
    wire       wr_active = ~wrq_d;
    reg        wr_byte_stb;                   // one-clk: wr_byte valid
    reg [7:0]  wr_byte;
    // field parser
    localparam WPS_HUNT_D5=3'd0, WPS_AA=3'd1, WPS_AD=3'd2, WPS_SECT=3'd3, WPS_FIELD=3'd4,
               WPS_HDR=3'd5;
    reg [2:0]  wps = WPS_HUNT_D5;
    // address-field (format) writes: D5 AA 96, track, sector, side, format, sum
    reg [2:0]  wr_hcnt = 3'd0;
    reg [23:0] wr_hdr = 24'd0;
    reg        wr_hbad = 1'b0;
    reg  [4:0] tt_first = 5'd0;               // first sector of this format pass
    reg  [4:0] tt_prev = 5'd0;                // slot of the last header
    reg        tt_hdr_last = 1'b0;            // the next data field follows it
    reg [4:0]  wr_sector = 5'd0;
    reg [9:0]  wr_gcrcnt = 10'd0;             // GCR bytes consumed in the field
    reg [1:0]  wr_qpos = 2'd0;                // position within a quad
    reg [9:0]  wr_bytecnt = 10'd0;            // payload bytes emitted (0..523)
    // inverse whitening chain
    reg [7:0]  wc1=0, wc2=0, wc3=0;
    reg        wc2x=0, wc3x=0;
    reg [5:0]  wq_comb=0, wq_x0=0, wq_x1=0;
    // 3-byte emit micro-sequence after each completed quad
    reg [1:0]  wr_emit = 2'd0;                // 0=idle, else bytes left to emit
    reg [7:0]  wr_b0=0, wr_b1=0, wr_b2=0;
    // word assembler
    reg [7:0]  wr_lowbyte = 8'd0;
    // probes / status
    reg [7:0]  wrq_falls = 8'd0;
    reg [15:0] wrd_edges = 16'd0;
    reg [15:0] wr_gcr_total = 16'd0;
    reg [7:0]  wr_marks = 8'd0, wr_commits = 8'd0;
    reg        wr_denib_err = 1'b0;
    reg [19:0] wr_settle = 20'd0;             // ~10ms since last write activity

    wire [6:0] dn = denib(wr_byte);
    // A timing-track data field with no header just before it goes to the
    // slot whose header carries its sector number.
    integer tt_i;
    reg  [4:0] tt_find;
    always @* begin
        tt_find = 5'd31;
        for (tt_i = 21; tt_i >= 0; tt_i = tt_i - 1)
            if (tt_i < tt_count && tt_hdr[tt_i][17:12] == dn[5:0])
                tt_find = tt_i[4:0];
    end
    wire [5:0] wr_hsum = wr_hdr[23:18] ^ wr_hdr[17:12] ^ wr_hdr[11:6] ^ wr_hdr[5:0];
    // payload byte target word/bytesel (byte offset = wr_bytecnt: 0..11 tags, 12..523 data)
    wire       wr_istag  = (wr_bytecnt < 10'd12);
    wire [9:0] wr_doff   = wr_bytecnt - 10'd12;
    wire [12:0] wr_word  = wr_istag
        ? (tag_wbase + {6'd0, wr_sector, 2'b00} + {7'd0, wr_sector, 1'b0} + {9'd0, wr_bytecnt[3:1]})
        : ({wr_sector, 8'd0} + {4'd0, wr_doff[8:1]});
    wire       wr_bsel   = wr_istag ? wr_bytecnt[0] : wr_doff[0];
    // A writeback only reads the track buffer, so the guest may keep writing
    // while one runs: the HPS takes milliseconds per block, and a write
    // dropped here would read back fine until the track is reloaded.
    wire       fb_busy = ld_state == FB_SECTOR || ld_state >= FB_SETUP;
    wire       ld_filling = ld_state != LD_IDLE && !fb_busy;
    reg        fb_redirty = 1'b0;     // flushing sector rewritten meanwhile
    wire       wr_track_ready = disk_present && !wprot && !ld_filling && cache_hit &&
                                (!twiggy || (sel && (on_disk || timing_loaded)));
    wire       wr_buffer_ready = wr_track_ready && wr_sector < spt;

    always @(posedge clk_sys) begin
        wrd_d <= WRD;
        wrq_d <= _WRQ;
        wr_byte_stb <= 1'b0;
        wrw_we      <= 1'b0;
        // Keep the sector dirty if the guest rewrote it after the flush
        // copied it, so the newer data goes out on the next pass.
        if (fb_clr_stb && !fb_redirty) wr_dirty[fb_clr_sec] <= 1'b0;
        if (fb_clr_stb) fb_redirty <= 1'b0;
        // Every visit to the timing track starts unformatted.
        if (!timing_loaded) begin
            tt_count    <= 5'd0;
            tt_hdr_last <= 1'b0;
        end
        if (wr_active)       wr_settle <= 20'd815000;      // ~10ms @81.5MHz
        else if (|wr_settle) wr_settle <= wr_settle - 20'd1;

        if (wrq_d && !_WRQ) begin             // write burst starting
            wrq_falls <= wrq_falls + 8'd1;
            wr_ival   <= 11'h7FF;
            wr_sh     <= 8'd0;
            wps       <= WPS_HUNT_D5;
            wr_emit   <= 2'd0;
        end

        if (wr_active) begin
            if (~&wr_ival) wr_ival <= wr_ival + 11'd1;
            if (WRD != wrd_d) begin           // an edge
                if (wr_ival >= 11'd100) begin // debounce: accept as a flux transition
                    wrd_edges <= wrd_edges + 16'd1;
                    wr_ival   <= 11'd0;
                    // (n_cells-1) zeros then a 1, n_cells = round(ival/160), max 3.
                    // A byte completes when its leading 1 reaches bit 7 -- possibly
                    // on one of the ZEROS, in which case this edge's 1 seeds the
                    // NEXT byte. Only one completion per edge is possible (a fresh
                    // register can't fill from <=2 remaining bits).
                    begin : shifter
                        reg [7:0] t;
                        t = wr_sh;
                        if (wr_ival >= 11'd240) begin
                            t = {t[6:0], 1'b0};
                            if (t[7]) begin wr_byte <= t; wr_byte_stb <= 1'b1; t = 8'd0; end
                            if (wr_ival >= 11'd400) begin
                                t = {t[6:0], 1'b0};
                                if (t[7]) begin wr_byte <= t; wr_byte_stb <= 1'b1; t = 8'd0; end
                            end
                        end
                        t = {t[6:0], 1'b1};
                        if (t[7]) begin wr_byte <= t; wr_byte_stb <= 1'b1; t = 8'd0; end
                        wr_sh <= t;
                    end
                end else begin
                    wr_ival <= 11'd0;         // second edge of one pulse: restart timer
                end
            end
        end

        // --- byte-stream parser ---
        if (wr_byte_stb) begin
            wr_gcr_total <= wr_gcr_total + 16'd1;
            case (wps)
            WPS_HUNT_D5: if (wr_byte == 8'hD5) wps <= WPS_AA;
            WPS_AA:      wps <= (wr_byte == 8'hAA) ? WPS_AD : WPS_HUNT_D5;
            WPS_AD:      if (wr_byte == 8'hAD) begin wps <= WPS_SECT; wr_marks <= wr_marks + 8'd1; end
                         else if (wr_byte == 8'h96) begin
                             wps <= WPS_HDR; wr_hcnt <= 3'd0; wr_hbad <= 1'b0;
                         end
                         else wps <= (wr_byte == 8'hD5) ? WPS_AA : WPS_HUNT_D5;
            WPS_HDR: begin
                // Only the timing track keeps headers; elsewhere the fixed
                // layout regenerates them.
                wr_hbad <= wr_hbad | !dn[6];
                wr_hcnt <= wr_hcnt + 3'd1;
                if (wr_hcnt != 3'd4) begin
                    wr_hdr <= {wr_hdr[17:0], dn[5:0]};
                end else begin
                    wps <= WPS_HUNT_D5;
                    if (!wr_hbad && dn[6] && dn[5:0] == wr_hsum && wr_hdr[23:18] == 6'h3F &&
                        timing_loaded && wr_track_ready) begin : tt_store
                        // ESFloppy: the first sector again starts a new pass.
                        reg [4:0] slot;
                        slot = (tt_count == 5'd0 || wr_hdr[17:12] == {1'b0, tt_first}) ? 5'd0 : tt_count;
                        if (slot == 5'd0) tt_first <= wr_hdr[16:12];
                        if (slot < 5'd22) begin
                            tt_hdr[slot] <= wr_hdr;
                            tt_count     <= slot + 5'd1;
                            tt_prev      <= slot;
                            tt_hdr_last  <= 1'b1;
                        end
                    end
                end
            end
            WPS_SECT: begin
                if (timing_loaded) begin
                    wr_sector   <= tt_hdr_last ? tt_prev : tt_find;
                    tt_hdr_last <= 1'b0;
                end else
                    wr_sector <= dn[6] && !dn[5] ? dn[4:0] : 5'd31;
                wc1 <= 8'd0; wc2 <= 8'd0; wc3 <= 8'd0; wc2x <= 1'b0; wc3x <= 1'b0;
                wr_gcrcnt  <= 10'd0;
                wr_qpos    <= 2'd0;
                wr_bytecnt <= 10'd0;
                wps        <= WPS_FIELD;
            end
            WPS_FIELD: begin
                if (!dn[6]) begin             // not a data GCR byte: field over/aborted
                    wr_denib_err <= wr_denib_err | (wr_gcrcnt < 10'd699);
                    wps <= WPS_HUNT_D5;
                end else if (wr_gcrcnt < 10'd699) begin
                    wr_gcrcnt <= wr_gcrcnt + 10'd1;
                    case (wr_qpos)
                    2'd0: begin wq_comb <= dn[5:0]; wr_qpos <= 2'd1; end
                    2'd1: begin wq_x0   <= dn[5:0]; wr_qpos <= 2'd2; end
                    2'd2: begin
                        if (wr_gcrcnt == 10'd698) begin
                            // final partial group (699 = 174*4 + 3): comb+x0lo+x1lo
                            // carry the last TWO payload bytes; the 3rd emit slot is
                            // count-guarded off in the emitter.
                            begin : unwhiten_tail
                                reg [7:0] x0, x1, nc1, b0, b1, nc3;
                                reg [8:0] t3;
                                x0  = {wq_comb[5:4], wq_x0};
                                x1  = {wq_comb[3:2], dn[5:0]};
                                nc1 = {wc1[6:0], wc1[7]};
                                b0  = x0 ^ nc1;
                                t3  = {1'b0, wc3} + {1'b0, b0} + {8'd0, wc1[7]};
                                nc3 = t3[7:0];
                                b1  = x1 ^ nc3;
                                wr_b0 <= b0; wr_b1 <= b1; wr_b2 <= 8'd0;
                                wr_emit <= 2'd3;
                            end
                            wps <= WPS_HUNT_D5;   // field done; csum/trailer ignored
                        end else begin
                            wq_x1 <= dn[5:0]; wr_qpos <= 2'd3;
                        end
                    end
                    2'd3: begin
                        // full quad: run the inverse whitening chain
                        begin : unwhiten
                            reg [7:0] x0, x1, x2, nc1, b0, b1, b2, nc3, nc2;
                            reg [8:0] t3, t2;
                            reg ncx3, ncx2;
                            x0  = {wq_comb[5:4], wq_x0};
                            x1  = {wq_comb[3:2], wq_x1};
                            x2  = {wq_comb[1:0], dn[5:0]};
                            nc1 = {wc1[6:0], wc1[7]};
                            b0  = x0 ^ nc1;
                            t3  = {1'b0, wc3} + {1'b0, b0} + {8'd0, wc1[7]};
                            ncx3 = t3[8]; nc3 = t3[7:0];
                            b1  = x1 ^ nc3;
                            t2  = {1'b0, wc2} + {1'b0, b1} + {8'd0, ncx3};
                            ncx2 = t2[8]; nc2 = t2[7:0];
                            b2  = x2 ^ nc2;
                            wc1 <= nc1 + b2 + {7'd0, ncx2};
                            wc2 <= nc2;
                            wc3 <= nc3;
                            wr_b0 <= b0; wr_b1 <= b1; wr_b2 <= b2;
                            wr_emit <= 2'd3;
                        end
                        wr_qpos <= 2'd0;
                    end
                    endcase
                end
            end
            default: wps <= WPS_HUNT_D5;
            endcase
        end

        // --- payload byte emitter -> pairwise word writes into trackbuf ---
        if (wr_emit != 2'd0 && !wr_byte_stb) begin
            begin : emitter
                reg [7:0] b;
                b = (wr_emit == 2'd3) ? wr_b0 : (wr_emit == 2'd2) ? wr_b1 : wr_b2;
                if (wr_bytecnt < 10'd524) begin
                    if (!wr_bsel) begin
                        wr_lowbyte <= b;
                    end else if (wr_buffer_ready && (!wr_istag || image_tags)) begin
                        wrw_widx  <= wr_word;
                        wrw_wdata <= {b, wr_lowbyte};
                        wrw_we    <= 1'b1;
                    end
                    wr_bytecnt <= wr_bytecnt + 10'd1;
                    if (wr_bytecnt == 10'd523 && wr_buffer_ready) begin
                        wr_commits <= wr_commits + 8'd1;
                        if (!timing_loaded) wr_dirty[wr_sector] <= 1'b1;
                        if (fb_busy && wr_sector == fb_sector) fb_redirty <= 1'b1;
                    end
                end
            end
            wr_emit <= wr_emit - 2'd1;
        end

        if (reset || mount_event) begin
            wr_dirty <= 0;
            fb_redirty <= 1'b0;
            wr_settle <= 20'd0;
            wrw_we <= 1'b0;
            wr_byte_stb <= 1'b0;
            wr_emit <= 2'd0;
            wps <= WPS_HUNT_D5;
            wr_sh <= 8'd0;
        end
    end

    // ==================================================================
    // DEBUG (ISSP "LFLP", remove for release): floppy bring-up probe+source.
    // SOURCE (32b): [8:0] bit_period override (0=default 163); [12:9] pulse_w
    //   override (0=default); [14:13] phmap (PH<->register mapping select);
    //   [16] force_absent (eject); [17] lstrb_is_hds; [18] force_motor.
    // PROBE (64b): what the 6504 firmware is doing at the drive boundary.
    // ==================================================================
    wire [31:0] flp_src;
    wire [11:0] buf_src;          // DEBUG (ISSP "LBUF"): trackbuf word select
    wire [8:0]  bit_period_ovr = flp_src[8:0];
    wire [3:0]  pulse_w_ovr    = flp_src[12:9];
    assign      phmap          = flp_src[14:13];
    wire        flux_invert    = flp_src[15];
    assign      force_absent   = flp_src[16];
    assign      lstrb_is_hds   = flp_src[17];
    assign      force_motor    = flp_src[18];
    wire [8:0]  bit_period_eff = (bit_period_ovr != 9'd0) ? bit_period_ovr : BIT_PERIOD;
    // The FDC samples RDA every ~123-250ns and catches flux by rising-edge
    // detection, so the pulse must be held a good fraction of the bit cell.
    // Default = HALF the bit cell; override = pulse_w_ovr*8 clk for sweeping.
    wire [8:0]  pulse_w_eff    = (pulse_w_ovr    != 4'd0) ? {pulse_w_ovr, 3'd0} : 9'd20;

    // activity counters (edge-detected) so a single probe read shows progress
    reg  [4:0] ph_prev;
    reg        rddata_prev, sdrd_prev;
    reg  [6:0] trk_prev;
    reg  [7:0] ph_activity_cnt, rddata_cnt, step_cnt, sd_rd_cnt;
    wire       rddata_now = sel && (raddr == RDDATA0 || raddr == RDDATA1);
    always @(posedge clk_sys) begin
        if (reset) begin
            ph_activity_cnt <= 8'd0; rddata_cnt <= 8'd0; step_cnt <= 8'd0; sd_rd_cnt <= 8'd0;
            ph_prev <= 5'd0; rddata_prev <= 1'b0; sdrd_prev <= 1'b0; trk_prev <= 7'd0;
        end else begin
            ph_prev <= {PH, HDS};
            if ({PH, HDS} != ph_prev)          ph_activity_cnt <= ph_activity_cnt + 8'd1;
            rddata_prev <= rddata_now;
            if (rddata_now && !rddata_prev)    rddata_cnt <= rddata_cnt + 8'd1;
            trk_prev <= driveTrack;
            if (driveTrack != trk_prev)        step_cnt <= step_cnt + 8'd1;
            sdrd_prev <= sd_rd;
            if (sd_rd && !sdrd_prev)           sd_rd_cnt <= sd_rd_cnt + 8'd1;
        end
    end

    wire [63:0] flp_probe = {
        load_ever, sdack_ever, need_load, // [63:61] loader-ever-ran / SD-ever-acked / need_load
        mnt_seen,              // [60] img_mounted[1] pulsed since config (sticky)
        img_size_nz,           // [59] live: img_size != 0
        eject_seen,            // [58] eject_wr fired since config (sticky)
        mnt_cnt,               // [57:56] count of img_mounted pulses
        sd_rd_cnt,             // [55:48]
        step_cnt,              // [47:40]
        rddata_cnt,            // [39:32]
        ph_activity_cnt,       // [31:24]
        sel,                   // [23]
        motor_on,              // [22]
        disk_present,          // [21]
        ld_state,              // [20:18]
        raddr,                 // [17:14]
        loaded_track,          // [13:7]
        driveTrack             // [6:0]
    };

    // LFL2: sticky bitmask of every drive register the FDC has addressed for
    // read (reg_seen) and written (reg_wr_seen). Shows the firmware's full
    // register-access pattern -> whether it ever reaches TACH/RDDATA/MOTORON.
    reg [15:0] reg_seen    = 16'd0;
    reg [15:0] reg_wr_seen = 16'd0;
    reg [3:0]  raddr_hist0=0, raddr_hist1=0, raddr_hist2=0, raddr_hist3=0;
    reg [3:0]  raddr_p=0;
    always @(posedge clk_sys) begin
        if (sel) reg_seen[raddr] <= 1'b1;
        if (sel && lstrb_edge) reg_wr_seen[{1'b0, waddr}] <= 1'b1;
        // history of last 4 DISTINCT addressed registers
        raddr_p <= raddr;
        if (sel && raddr != raddr_p) begin
            raddr_hist3 <= raddr_hist2; raddr_hist2 <= raddr_hist1;
            raddr_hist1 <= raddr_hist0; raddr_hist0 <= raddr;
        end
    end
    // rda_serial is ONE multiplexed line: any excursion of raddr away from
    // RDDATA while the drive streams robs the FDC sequencer of flux for the
    // excursion's duration (the hardware L65B capture shows a ~3-bit-cell hole
    // mid-address-field on track 1 = exactly such a theft). Count them, note
    // the register they went to, and whether the serializer was mid-FIELD
    // (!cur_sync = an address/data byte was being emitted). Also count sel
    // drops (rda_serial forces idle-high when deselected).
    wire raddr_is_rd = (raddr == RDDATA0) || (raddr == RDDATA1);
    reg        raddr_was_rd = 1'b0, sel_p = 1'b0;
    reg [7:0]  exc_cnt = 8'd0;
    reg [3:0]  exc_last = 4'd0;
    reg [1:0]  exc_infield = 2'd0, sel_drop_cnt = 2'd0;
    always @(posedge clk_sys) begin
        sel_p <= sel;
        if (sel) raddr_was_rd <= raddr_is_rd;
        if (sel && raddr_was_rd && !raddr_is_rd) begin
            if (~&exc_cnt) exc_cnt <= exc_cnt + 8'd1;
            exc_last <= raddr;
            if (!cur_sync && ~&exc_infield) exc_infield <= exc_infield + 2'd1;
        end
        if (sel_p && !sel && ~&sel_drop_cnt) sel_drop_cnt <= sel_drop_cnt + 2'd1;
    end
    // LFL2 (repurposed for the WRITE path):
    // [63:56]wrq_falls [55:48]wr_commits(sectors committed to trackbuf)
    // [47:32]wrd_edges [31:16]wr_gcr_total(GCR bytes assembled)
    // [15:8]wr_marks(D5AAAD seen) [7:4]last wr_sector [3]denib_err
    // [2]any dirty [1:0]wps[1:0]
    wire [63:0] flp2_probe = {
        wrq_falls, wr_commits, wrd_edges, wr_gcr_total,
        fb_flushed, wr_sector[3:0], wr_denib_err, |wr_dirty, wps[1:0]
    };

    // DEBUG (ISSP "LBUF", remove for release): track-buffer readback. The GCR
    // read path is proven to FRAME correctly on hardware (LSEQ saw_addr/saw_data/
    // saw_depi all 1) yet the OS judges every disk "not in standard LOS format"
    // and the boot-block signature check fails -> the framing is right and the
    // CONTENT is wrong. Sim says the loader is byte-exact, so read the actual
    // buffer back over JTAG and diff it against the image to find where the real
    // HPS SD path diverges. dbg_word_sel selects a word; the read port is
    // separate from the encoder's so it cannot perturb the live read.
    // shared with the W4 flush engine (fb_raddr wins while a flush is active;
    // the JTAG dump is never used concurrently with writes)
    wire fb_porting = (ld_state == FB_PATCH);
    wire [12:0] dbg_word_sel = fb_porting ? fb_raddr : {1'b0, buf_src[11:0]};
    reg  [15:0] dbg_rd_word;
    always @(posedge clk_sys) dbg_rd_word <= trackbuf[dbg_word_sel];
    assign fb_q = dbg_rd_word;

    wire [63:0] buf_probe = {
        13'd0,
        ld_state,          // [50:47]
        loaded_track,      // [46:40]
        driveTrack,        // [39:33]
        disk_present,      // [32]
        dbg_word_sel[11:0],// [31:20]
        4'd0,              // [19:16]
        dbg_rd_word        // [15:0]
    };

`ifdef LISA_DEBUG
    altsource_probe #(
        .instance_id ("LFLP"), .probe_width (64), .source_width (32),
        .source_initial_value ("0"), .enable_metastability ("NO")
    ) u_flp_probe ( .source(flp_src), .probe(flp_probe),
        .source_clk(clk_sys), .source_ena(1'b1) );
    altsource_probe #(
        .instance_id ("LBUF"), .probe_width (64), .source_width (12),
        .source_initial_value ("0"), .enable_metastability ("NO")
    ) u_buf_probe ( .source(buf_src), .probe(buf_probe),
        .source_clk(clk_sys), .source_ena(1'b1) );
    altsource_probe #(
        .instance_id ("LFL2"), .probe_width (64), .source_width (1),
        .source_initial_value ("0"), .enable_metastability ("NO")
    ) u_flp2_probe ( .source(), .probe(flp2_probe),
        .source_clk(clk_sys), .source_ena(1'b1) );
`else
    assign flp_src = 32'd0;   // overrides off, defaults apply
    assign buf_src = 12'd0;
`endif

endmodule

// One Twiggy mechanism, upper or lower by the caller's select. PH0 and HDS
// address the sense mux independently of the flux output. The two heads move
// in opposite track order.
// Interface reference: alexthecat123/ESFloppy, twiggyInterface.cpp.
module twiggy_mechanism(
    input wire clk, reset, selected, side, inserted, protected_disk, button,
    input wire [3:0] ph,
    output wire sense, eject, on_disk, timing,
    output wire [6:0] track
);
    reg [8:0] position = 16;
    reg [1:0] last_phase;
    reg known = 0;
    reg [2:0] phase;
    always_comb case (ph)
        4'b0011: phase = 0;
        4'b0110: phase = 1;
        4'b1100: phase = 2;
        4'b1001: phase = 3;
        default: phase = 4;
    endcase
    wire [1:0] delta = phase[1:0] - last_phase;
    assign eject = position == 432;
    // Neither the timing track (-1) nor the eject ramp belongs in DC42.
    assign on_disk = position > 12 && position < 380;
    assign timing = position <= 12;
    // The carriage stays put while the drive is deselected, so keep the last
    // phase across a deselect. Forgetting it made the first pattern after a
    // reselect a free reference instead of a step, and inward seeks lost
    // one transition each time until the head sat a track short.
    always @(posedge clk) begin
        if (reset || eject) begin
            position <= 16;
            known <= 0;
        end else if (selected && !phase[2]) begin
            known <= 1;
            last_phase <= phase[1:0];
            if (known && delta == 1) position <= position + 1'b1;
            if (known && delta == 3 && position != 0) position <= position - 1'b1;
        end
    end
    // The eject button only asks: ROM 40 polls it (PH0 low, HDS high), then
    // interrupts the 68000 or, with the drive disabled, unclamps the disk
    // itself by stepping the carriage out. The drive latches a press until
    // the controller raises PH2 with the button released.
    reg pressed = 0;
    always @(posedge clk) begin
        if (reset || eject || !inserted) pressed <= 0;
        else if (button) pressed <= 1;
        else if (selected && ph[2]) pressed <= 0;
    end
    // Eight phase transitions per track. CAL asserts just past track zero.
    wire [8:0] offset = position - 9'd12;
    wire [6:0] cylinder = position < 12 ? 7'd0 :
                          position >= 372 ? 7'd45 : {1'b0,offset[8:3]};
    assign track = side ? cylinder : 7'd45 - cylinder;
    assign sense = selected && (ph[0] ? (side ? inserted : position <= 12)
                                      : (side ? pressed : protected_disk));
endmodule
