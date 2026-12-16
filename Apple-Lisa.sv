// Lisa.sv
// Top-Level wrapper module for Apple Lisa on MiSTer FPGA
//
// Bring-up instrumentation (In-System Sources & Probes over JTAG, decoded by
// the scripts in debug/) is compiled only when LISA_DEBUG is defined, e.g.
//   set_global_assignment -name VERILOG_MACRO "LISA_DEBUG=1"
// in the project's .qsf. Release builds leave it undefined.

`timescale 1 ps / 1 ps

module emu
(
	`include "sys/emu_ports.vh"
);

    reg twiggy = 0, cpu_3a = 0;
    wire changes_pending;  // OSD settings that wait for Apply & Reset
    wire  [5:0] CONT_core;

    assign ADC_BUS  = 'Z;
    assign USER_OUT = '1;

`ifdef LISA_TV525
    assign DDRAM_CLK = clk_sys;
`else
    assign DDRAM_CLK = 1'b0;
    assign DDRAM_ADDR = 29'b0;
    assign DDRAM_BURSTCNT = 8'b0;
    assign DDRAM_RD = 1'b0;
    assign DDRAM_DIN = 64'b0;
    assign DDRAM_BE = 8'b0;
    assign DDRAM_WE = 1'b0;
`endif
    assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;

    // Disk-activity LED wired to the ProFile: light on any parallel-port access
    // (Lisa asserting _CMD, or the ProFile asserting _BSY). Pulse-stretched
    // (~2^24/81.5MHz ~= 0.2s) so brief accesses are visible as blinks. Lets you
    // see ProFile disk status on the MiSTer disk LED (was tied to 0). _CMD/_BSY
    // are wires declared with the profile instance further down (module scope).
    reg  [24:0] disk_led_cnt = 0;
    wire        profile_active = ~_CMD_esprofile | ~_BSY_esprofile;
    always @(posedge clk_sys) begin
        if (profile_active)            disk_led_cnt <= {25{1'b1}};
        else if (disk_led_cnt != 0)    disk_led_cnt <= disk_led_cnt - 1'b1;
    end
    assign LED_DISK  = {1'b0, |disk_led_cnt};
    assign LED_POWER = 0;
    assign BUTTONS   = 0;
`ifdef LISA_TV525
    assign VGA_SCALER = 0;
`else
    // Lisa native video is ~720x364 @ ~22.75 kHz Hsync -- BELOW a standard VGA
    // monitor's ~31 kHz sync floor, and a scandoubler only reaches ~45.5 kHz
    // (still non-standard). Force the analog DAC to mirror the ascal-scaled,
    // standard-timing signal so a real VGA monitor can lock. (HDMI is always fed
    // by the scaler regardless; this only affects the analog output.)
    assign VGA_SCALER= 1;
`endif
    assign VGA_DISABLE = 0;
    assign HDMI_FREEZE = 0;
    assign HDMI_BLACKOUT = 0;
    assign HDMI_BOB_DEINT = 0;

    // ---- Serial: SCC Serial A AND B both bridged to the MiSTer USER-port UART -
    // Both channels' TxD are idle-high, so ANDing merges them onto the single host
    // UART: whichever channel transmits pulls the line low, the idle one stays
    // high. The host RxD is broadcast to both channels' RxD (the inactive channel
    // ignores it). So BOTH Lisa serial ports work over the one MiSTer UART --
    // Serial A (~3.9 MHz clock) and Serial B (exact 3.6864 MHz, required for 19200;
    // Lisa Terminal itself directs 19200 to port B, which is why A alone failed).
    // CTS/DCD are held asserted at the SCC so TX/RX are never gated; RTS/DTR (from
    // B) are surfaced to the host, inverted to the UART's active-high sense.
    wire scc_txda, scc_txdb, scc_rtsb_n, scc_dtrb_n;
    assign UART_TXD = scc_txda & scc_txdb;
    assign UART_RTS = ~scc_rtsb_n;
    assign UART_DTR = ~scc_dtrb_n;

`ifdef LISA_TV525
    // HDMI sees the full interlaced canvas, including the black borders.
    assign VIDEO_ARX = 13'd4;
    assign VIDEO_ARY = 13'd3;
`else
    // Aspect Ratio Configuration. "Original" is the real screen shape: the
    // Lisa's ~4:3 with the H ROM, the Screen Kit's square pixels (608:431)
    // with the 3A ROM. There is no raw pixel-count option: 720:364 would
    // stretch the H ROM picture to ~2:1. ar 1..3 map to video_freak's
    // Full Screen / ARC1 / ARC2 codes (ARX 1..3, ARY 0).
    wire [1:0] ar = status[10:9];
    wire [11:0] ar_nx = cpu_3a ? 12'd608 : 12'd4;
    wire [11:0] ar_ny = cpu_3a ? 12'd431 : 12'd3;
    video_freak video_freak
    (
        .*,
        .VGA_DE_IN(VGA_DE_core),
        .VGA_DE(),
        .ARX((!ar) ? ar_nx : {10'd0, ar}),
        .ARY((!ar) ? ar_ny : 12'd0),
        .CROP_SIZE(0),
        .CROP_OFF(0),
        .SCALE(status[12:11])
    );

`endif
    // OSD / Config String Definition
    `include "build_id.v"
    localparam CONF_STR = {
        "Apple-Lisa;UART19200:9600:4800:2400:1200:300;",
        "-;",
        "S0,IM*VHD,HDD;",
        "H0S1,IM*DC*DSK,Floppy (Sony);",
        "h0S1,DC*IM*DSK,Floppy (Twiggy);",
        "-;",
        "D2O34,RAM Size,512KB,1MB,1.5MB,2MB;",
        "O56,CPU Speed,5 MHz,10 MHz,15 MHz,20 MHz;",
        "-;",
        "P1,Video;",
`ifdef LISA_TV525
        "P1OIJ,CRT Filter,Strong,Adaptive,None,Mild;",
`else
        "P1O9A,Aspect Ratio,Original,Full Screen,[ARC1],[ARC2];",
        "P1OBC,Scale,Normal,V-Integer,Narrower HV-Integer,Wider HV-Integer;",
`endif
        "P1ODE,Monitor,Paper White,Green CRT,Amber CRT;",
        "P2,Advanced;",
        "P2O7,CPU ROM,H,3A;",
        "P2F2,ROMBIN,Load CPU ROM;",
        "P2-;",
        "P2O8,I/O ROM,A8 (Sony),40 (Twiggy);",
        "P2F3,ROMBIN,Load I/O ROM;",
        "P2-;",
        "D1P2OFG,XL RAM,Off,3.875MB,4MB;",
        "D0P2OH,Sony Drive,400K,800K;",
        "P2-;",
        "P2OKL,LisaDAC,Off,Slot 1,Slot 2,Slot 3;",
        "h3P2-;",
        "h3P2-,Changes pending;",
        "-;",
        "h3-,Changes pending;",
        "R0,Apply & Reset;",
        "v,0;",
        "V,v",`BUILD_DATE
    };

    // OSD Control Status register
    wire [127:0] status;
    wire  [1:0] buttons;
    wire [10:0] ps2_key;
    wire [24:0] ps2_mouse;
    wire        dio_download;
    wire [15:0] dio_index;
    wire        ioctl_write;
    wire [26:0] ioctl_addr;
    wire [15:0] ioctl_data;

    // HPS SD/disk-image signals. Two virtual drives: slot 0 = ProFile hard
    // disk, slot 1 = Sony or Twiggy floppy. hps_io makes the per-slot signals arrays /
    // vectors of width VDNUM; the buff_addr/dout/wr bus is shared.
    wire [31:0] sd_lba[2];
    wire  [1:0] sd_rd;
    wire  [1:0] sd_wr;
    wire  [1:0] sd_ack;
    wire  [7:0] sd_buff_addr;
    wire [15:0] sd_buff_dout;
    wire [15:0] sd_buff_din[2];
    wire        sd_buff_wr;
    wire  [1:0] img_mounted;
    wire [63:0] img_size;
    wire        img_readonly;

    hps_io #(.CONF_STR(CONF_STR), .VDNUM(2), .WIDE(1)) hps_io
    (
        .clk_sys(clk_sys),
        .HPS_BUS(HPS_BUS),

        .buttons(buttons),
        .status(status),
        // Mask bits 3..0: changes pending, XL RAM active, H ROM selected,
        // Twiggy selected.
        .status_menumask({12'd0, changes_pending, status[7] && (^status[16:15]),
                          !status[7], status[8]}),

        .sd_lba(sd_lba),
        .sd_rd(sd_rd),
        .sd_wr(sd_wr),
        .sd_ack(sd_ack),

        .sd_buff_addr(sd_buff_addr),
        .sd_buff_dout(sd_buff_dout),
        .sd_buff_din(sd_buff_din),
        .sd_buff_wr(sd_buff_wr),

        .img_mounted(img_mounted),
        .img_size(img_size),
        .img_readonly(img_readonly),

        .ioctl_download(dio_download),
        .ioctl_index(dio_index),
        .ioctl_wr(ioctl_write),
        .ioctl_addr(ioctl_addr),
        .ioctl_dout(ioctl_data),
        .ioctl_wait(1'b0),

        .ps2_key(ps2_key),
        .ps2_mouse(ps2_mouse),

        // Light the host keyboard's Caps Lock LED when the Lisa's Caps Lock is on.
        // MiSTer LED vector is {scroll, num, caps}; we only own caps (bit 0).
        .ps2_kbd_led_status({2'b00, caps_lock_led}),
        .ps2_kbd_led_use(3'b001),

        // MiSTer host RTC (MSM6242B BCD) -> seeds the Lisa COP421 clock at boot
        .RTC(rtc_raw)
    );

    // ---- RTC: convert host time to the Lisa COP clock packet -----------------
    wire [64:0] rtc_raw;
    wire [63:0] rtc_nibbles;
    wire        rtc_valid;
    wire        rtc_load_req;
    rtc_lisa rtc_conv (
        .clk(clk_sys),
        .rst(~pll_locked),
        .rtc(rtc_raw),
        .nibbles(rtc_nibbles),
        .valid(rtc_valid),
        .load_req(rtc_load_req)
    );
    // seeding-complete signal comes back from the IO board's COP sequencer
    wire rtc_seed_done;

    // Single core PLL: produces the 81.5 MHz master (clk_sys). Every other Lisa
    // clock is divided from clk_sys inside top/clock_divider/dotck_mmcm.
    // clk_mem (phase-shifted twin) is no longer used: the SDRAM controller
    // generates SDRAM_CLK itself via DDIO.
    wire clk_sys;
    wire clk_mem;
    wire usbclk_en;        // ~12MHz usbclk clock-enable strobe, generated inside top from clk_sys
    wire pll_locked;

    pll pll (
        .refclk(CLK_50M),
        .rst(1'b0),
        .outclk_0(clk_sys),  // 81.5 MHz system / master clock
        .outclk_1(clk_mem),  // 81.5 MHz phase-shifted clock for SDRAM
        .locked(pll_locked)
    );

    wire rom_loading, rom_override, io_loading, io_override;
    wire [11:0] io_addr;
    wire [15:0] io_data;
    wire io_read;
    cpu_rom_override #(.BITS(11), .IO(1)) io_images (
        .clk_sys(clk_sys), .download(dio_download), .index_in(dio_index),
        .wr(ioctl_write), .addr(ioctl_addr), .data(ioctl_data),
        .loading(io_loading), .select_bank(twiggy), .manual_bank(status[8]),
        .read_addr(io_addr[11:1]),
        .read_en(io_read), .enabled(io_override), .read_data(io_data)
    );
    wire [12:0] rom_addr;
    wire [15:0] rom_data;
    cpu_rom_override boot_images (
        .clk_sys(clk_sys), .download(dio_download), .index_in(dio_index),
        .wr(ioctl_write), .addr(ioctl_addr), .data(ioctl_data),
        .loading(rom_loading), .select_bank(cpu_3a), .manual_bank(status[7]),
        .read_addr(rom_addr), .read_en(1'b1),
        .enabled(rom_override), .read_data(rom_data)
    );

    // Reset Generator
    reg n_reset = 0;
    always_ff @(posedge clk_sys) begin
        reg [15:0] rst_cnt;
        if (!pll_locked || status[0] || buttons[1] || RESET || rom_loading || io_loading) begin
            rst_cnt <= '1;
            n_reset <= 0;
        end else if (rst_cnt) begin
            rst_cnt <= rst_cnt - 1'b1;
        end else begin
            n_reset <= 1;
        end
    end

    // Apply ROM, drive and capacity changes only during reset, never mid-access. Preserve
    // saved O34 choices for H ROM and when the XL override is off.
    logic [2:0] ram_size, ram_size_osd;
    logic [1:0] lisadac_slot = 2'd0;
    logic sony_800k = 1'b0;          // copy of what sony_drive samples at reset
    wire  sony_800k_osd = status[17] && !status[8];
    always_comb begin
        case ({status[7], status[16:15]})
            3'b101: ram_size_osd = 3'd4; // 3A, top 128 KiB absent
            3'b110: ram_size_osd = 3'd5; // 3A, full 4 MiB
            default: ram_size_osd = {1'b0, status[4:3]};
        endcase
    end
    always_ff @(posedge clk_sys) begin
        if (!n_reset) begin
            twiggy <= status[8];
            cpu_3a <= status[7];
            lisadac_slot <= status[21:20];
            ram_size <= ram_size_osd;
            sony_800k <= sony_800k_osd;
        end
    end
    // Lights "Changes pending" in the OSD until the next reset applies them.
    assign changes_pending = (twiggy != status[8]) || (cpu_3a != status[7])
                          || (lisadac_slot != status[21:20])
                          || (ram_size != ram_size_osd)
                          || (sony_800k != sony_800k_osd);

    // Video Output Mapping
    // CLK_VIDEO is the fast master; CE_PIXEL must strobe once per Lisa pixel
    // (DOTCK rate), otherwise the scaler samples 4x too fast and the HPS computes
    // a bogus (1x1) resolution. pixel_ce comes out of the core as dotck_en.
    wire pixel_ce, pixel_ce_raw, speed_4x;

    // The Lisa's power state (the COP's ON output), synchronized. While the
    // Lisa is off the core freezes, video included, and the scaler would keep
    // showing the last frame. Both builds show black instead, as a real Lisa's
    // switched-off CRT would. Only the MiSTer-side picture changes; the
    // emulated machine is untouched.
    wire       lisa_on;
    reg  [1:0] lisa_on_s = 2'b00;
    always @(posedge clk_sys) lisa_on_s <= {lisa_on_s[0], lisa_on};
    wire       lisa_off = !lisa_on_s[1];
    // Pixel enable for the scaler side: the core's own while on, and the same
    // DOTCK rate ungated while off so the stand-in raster keeps running.
    wire       vid_ce = lisa_off ? pixel_ce_raw : pixel_ce;
`ifdef LISA_TV525
    wire tv_de, tv_line, tv_frame;
    wire clk_tv, tv_locked;
    pll_tv tv525_pll (
        .refclk(CLK_50M), .rst(1'b0), .outclk_0(clk_tv), .locked(tv_locked)
    );
    reg [1:0] tv_reset_pipe = 2'b11;
    always @(posedge clk_tv or negedge tv_locked) begin
        if (!tv_locked) tv_reset_pipe <= 2'b11;
        else tv_reset_pipe <= {tv_reset_pipe[0], 1'b0};
    end
    reg tv_mem_reset_meta = 1, tv_mem_reset = 1;
    always @(posedge clk_sys) begin
        tv_mem_reset_meta <= !pll_locked;
        tv_mem_reset <= tv_mem_reset_meta;
    end
    assign CLK_VIDEO = clk_tv;
    assign CE_PIXEL = 1'b1;
`else
    assign VGA_F1 = 0;
    assign CLK_VIDEO = clk_sys;
    assign CE_PIXEL  = vid_ce;

`endif
    wire _VSYNC_core;
    wire _HSYNC_core;
    wire VID_core;
    wire dbg_va, dbg_clr;
`ifndef LISA_TV525
    wire VGA_DE_core;

    // ---- Regenerated, self-consistent raster (HS + VS + DE from ONE ref) ----
    // The Lisa's raw _HSYNC/_VSYNC do NOT line up with the active-pixel region:
    // top.sv notes _HSYNC is "longer" than the true hsync and _clr_vid_clk is a
    // better proxy, and _VSYNC is "shorter" than the true vsync (VA_overflow is
    // the proxy). The old output drove VGA_HS/VS from the raw sync while
    // building DE from _clr_vid_clk — two inconsistent references. The scaler
    // resets its H counter on VGA_HS, which landed in the wrong place vs DE, so
    // it measured a bogus active width (screenshot ~35px) and the picture sat
    // off-centre. Here EVERYTHING is regenerated from a per-line dot counter
    // locked to the one reliable per-line marker: the rising edge of
    // _clr_vid_clk (dbg_clr), which fires once per line at the start of the
    // 45-word active fetch. Vertical uses ~VA_overflow (dbg_va).
    //
    // Live-tunable over the LVID ISSP source (16 bits):
    //   [10:0]  h_de_start  dot offset from line start to DE open (def 18)
    //   [15:11] (reserved)
    // so the picture can be centred without a rebuild.

    wire [15:0] vid_src;
    // The Lisa's active video straddles the raw _HSYNC pulse (content sits at
    // ~[370..line_end)+[0..194), i.e. wrapped around hcnt=0). So we shift the
    // per-line origin ORIGIN_DELAY dots after _HSYNC — into the blanking GAP
    // between the two content halves — making the 720 active dots contiguous,
    // and regenerate a clean VGA_HS at that origin (in the blank). Both the
    // origin and the DE start are live-tunable via the LVID source so the
    // picture can be centred from screenshots without a rebuild:
    //   vid_src[10:0]  = h_de_start   (DE window start from origin; def 90)
    //   vid_src[15:11] = origin coarse (x16 dots; def 280 when 0)
    // Defaults (144, 20) were dialed in live from screenshots: they place the
    // origin in the content gap and centre the 720-wide picture.
    // Video reconstruction now uses a LINE BUFFER (like the original Xilinx
    // framebuffer approach): each line's pixels are captured into lbuf indexed
    // by dots-from-origin (hcnt) — which de-straddles the content into one
    // contiguous run — then read back into a FIXED DE window. The old approach
    // fed VID straight out and tried to align a separately-generated DE window
    // to it, which is impossible for 720 content in an ~895-dot line that
    // straddles _HSYNC -> the ~50px left white bar. Now the horizontal offset is
    // just the read pointer X0 (live-tunable on the LVID source) and the DE
    // window is fixed, so no bar is possible at any offset.
    // Two rasters, picked by the CPU ROM option (status[7]), because the 3A
    // boot ROM ships with the Macintosh XL Screen Kit's video state ROM:
    //   H  ROM: 720x364, 56-word (896-dot) lines, _HSYNC rises at word 43
    //   3A ROM: 608x431 square pixels, 48-word (768-dot) lines, _HSYNC at 37
    // Both figures come straight from VSROM_{H,3A}.mem (bit 0 = end of line,
    // bit 2 = _clr_vid_clk, low outside the active fetch, bit 6 = _HSYNC).
    // Content starts (line_words - hs_word) * 16 + ~7 dots after _HSYNC rises:
    // 215 for H, 183 for 3A. An origin of 144 (H) or 112 (3A) puts the line
    // origin in the blanking gap and both pictures at buffer index 71.
    reg mode_3a = 1'b0;
    always_ff @(posedge clk_sys) mode_3a <= cpu_3a;

    wire [10:0] x0_read     = (vid_src[10:0] == 11'd0) ? 11'd71 : vid_src[10:0];
    wire [10:0] origin_def  = mode_3a ? 11'd112 : 11'd144;
    wire [10:0] origin_delay= (vid_src[15:11] == 5'd0) ? origin_def
                                                        : {vid_src[15:11], 4'b0};

    wire [10:0] H_ACTIVE = mode_3a ? 11'd608 : 11'd720; // active dots per line
    localparam [10:0] HS_WIDTH = 11'd64;   // regenerated HS pulse width
    localparam [10:0] DE_START = 11'd20;   // fixed DE window start (dots from origin)

    // Ping-pong line buffer (2 x 1024 x 1 bit -> one M10K). Written at the
    // current line's dots-from-origin (hcnt); read from the OTHER half (the
    // previous, completed line) for display.
    (* ramstyle = "M10K" *) reg lbuf [0:2047]; // force block RAM, not registers
    reg  wr_sel  = 1'b0;                    // buffer half being written this line
    reg  rd_bit  = 1'b0;                    // registered pixel read-back
    reg  de_pipe = 1'b0;                    // DE delayed to match the read latency
    wire [10:0] rd_addr = x0_read + (hcnt - DE_START);
    wire        in_de   = (hcnt >= DE_START) && (hcnt < DE_START + H_ACTIVE);

    // DE window only. HS/VS are the Lisa's RAW sync (passed through below) —
    // real pulses in the blanking that MiSTer's sync_fix + scandoubler
    // understand. (A regenerated HS confused that chain and made the scaler
    // measure an ~11px active width.)
    // Stand-in raster while the Lisa is off: the same line length, line count
    // and vertical blank as the selected video ROM (measured from the VSROMs
    // in simulation: H 896 dots x 379 lines, 15 blank; 3A 768 x 450, 19
    // blank), with black pixels. It replaces the frozen core signals below,
    // so the scaler sees an unchanged mode and just a dark screen.
    wire [9:0] OFF_DOTS  = mode_3a ? 10'd768 : 10'd896;
    wire [8:0] OFF_LINES = mode_3a ? 9'd450  : 9'd379;
    wire [8:0] OFF_VIS   = mode_3a ? 9'd431  : 9'd364;
    reg  [9:0] off_dot  = 10'd0;
    reg  [8:0] off_line = 9'd0;
    always_ff @(posedge clk_sys) if (pixel_ce_raw) begin
        if (off_dot >= OFF_DOTS - 10'd1) begin
            off_dot  <= 10'd0;
            off_line <= (off_line >= OFF_LINES - 9'd1) ? 9'd0 : off_line + 9'd1;
        end else
            off_dot  <= off_dot + 10'd1;
    end
    // _HSYNC rises once per line (dot 64); VA flips at the line start, before
    // that edge, so the anchoring below sees it on a line boundary.
    wire hsync_n = lisa_off ? (off_dot >= 10'd64)    : _HSYNC_core;
    wire va_now  = lisa_off ? (off_line >= OFF_VIS)  : dbg_va;
    wire vid_bit = lisa_off ? 1'b0                   : VID_core;

    reg  [10:0] hcnt = 0;      // dots since line start (_HSYNC rising)
    reg  v_active = 0;
    // Vertical active = a COUNTER of exactly V_ACTIVE lines, anchored to the
    // first line where VA_overflow deasserts (active resume), clocked by _HSYNC
    // (which — unlike _clr_vid_clk — pulses on every line). VA_overflow does not
    // cleanly bound 364 lines (its raw extent gave ~443 active lines and leaked
    // DE into the blank, which is what video_freak mis-measured as the width).
    // A fixed line count guarantees exactly 364 clean active lines.
    // MEASURED signal behavior (per frame): _HSYNC = 380 edges (one clean pulse
    // per line), VA_overflow = 1 rise/1 fall, but _clr_vid_clk = 575 edges — it
    // is NOT a clean per-line signal (toggles ~1.5x/line), so resetting hcnt on
    // it chopped DE into extra pulses. So: horizontal line reference = _HSYNC
    // (reset hcnt at its rising edge), horizontal active = a 720-dot window at a
    // tunable offset h_de_start; vertical = a fixed 364-line counter clocked by
    // _HSYNC and anchored to VA_overflow's (clean) falling edge.
    // VA_overflow falls mid-line, and the picture's first word is fetched later
    // on that same line (simulated against both VSROMs: row 0 loads at dot 214
    // (H) or 182 (3A) of the line before the _HSYNC that first sees VA low).
    // The display reads the previous line's capture, so the window opens on
    // that _HSYNC and every row is shown. DE comes from the fixed window, so
    // there is no short first line to skip any more; skipping one dropped row 0.
    wire [9:0] V_ACTIVE = mode_3a ? 10'd431 : 10'd364;
    reg hs_de = 1;
    reg va_line = 1;                 // VA_overflow sampled at previous line
    reg [9:0] vcnt = 10'd511;        // >=V_ACTIVE => vertically blanked
    reg [10:0] since_hs = 11'd2047;  // dots since raw _HSYNC rising
    reg hs_out = 1;                  // regenerated HS (active high pulse at origin)
    always_ff @(posedge clk_sys) if (vid_ce) begin
        hs_de <= hsync_n;
        if (!hs_de && hsync_n) begin          // raw _HSYNC rising = line marker
            since_hs <= 11'd0;
            if (!va_now && va_line)               // VA just FELL: row 0 shows now
                vcnt <= 10'd0;
            else if (vcnt < 10'd511)
                vcnt <= vcnt + 10'd1;
            va_line <= va_now;
        end else if (since_hs != 11'd2047) begin
            since_hs <= since_hs + 11'd1;
        end
        // Line origin = ORIGIN_DELAY dots after _HSYNC (in the content gap).
        if (since_hs == origin_delay) begin
            hcnt   <= 11'd0;
            wr_sel <= ~wr_sel;                    // new line origin -> ping-pong
        end else
            hcnt   <= hcnt + 11'd1;
        v_active <= (vcnt < V_ACTIVE);            // fixed active line count
        hs_out   <= (hcnt < HS_WIDTH);            // regen HS at origin (in blank)
    end

    // Line-buffer capture (write this line) + display read (previous line).
    // Both gated by pixel_ce; the read is registered (1-cycle latency), and DE
    // is delayed to match, so pixel and DE stay aligned within the fixed window.
    always_ff @(posedge clk_sys) if (vid_ce) begin
        lbuf[{wr_sel, hcnt[9:0]}] <= vid_bit;      // capture at dots-from-origin
        rd_bit  <= lbuf[{~wr_sel, rd_addr[9:0]}];   // read the completed line
        de_pipe <= in_de & v_active;
    end
    assign VGA_DE_core = de_pipe;

    // Regenerate VGA_VS: rise cleanly at a LINE BOUNDARY inside vertical blank.
    // VA_overflow marks the blank but rises mid-line, so using it (or the raw
    // _VSYNC) directly makes video_freak/ascal reset their line counter mid-
    // line and measure a partial line as the width. Instead: when VA_overflow
    // rises, arm; then assert VS on the NEXT _HSYNC edge (a real per-line marker
    // that — unlike _clr_vid_clk — keeps pulsing through the blank) and hold it
    // 3 lines. So VS rises between lines in the blank and the first active line
    // after it is a full 720-wide DE.
    reg hs_dv = 1, va_dv = 0, va_armed = 0, vs_out_r = 0;
    reg [1:0] vs_cnt = 0;
    always_ff @(posedge clk_sys) if (vid_ce) begin
        hs_dv <= hsync_n;
        va_dv <= va_now;
        if (va_now && !va_dv) va_armed <= 1'b1;        // VA_overflow rose -> arm
        if (!hs_dv && hsync_n) begin               // _HSYNC rising = line boundary
            if (va_armed) begin
                vs_out_r <= 1'b1; vs_cnt <= 2'd0; va_armed <= 1'b0;
            end else if (vs_out_r) begin
                if (vs_cnt == 2'd2) vs_out_r <= 1'b0;
                else vs_cnt <= vs_cnt + 2'd1;
            end
        end
    end
    wire _VSYNC_out = vs_out_r;

`ifdef LISA_DEBUG
    // DEBUG (ISSP "LVID"): comprehensive per-frame structure measurement,
    // latched at regenerated-VS rising. Stop guessing — measure the raw signals:
    //   LVID probe (32b): {first_w[11:0], n_lines[9:0], first_de_pos[9:0]}
    //   LVI2 probe (32b): {va_dots[13:0], vs_edges[5:0], de_falls[9:0], hglitch}
    //     first_w       = width of the first DE pulse after VS (video_freak's #)
    //     first_de_pos  = dots from VS-rising to that first DE pulse start
    //     n_lines       = DE pulses (active lines) counted between VS edges
    //     va_dots       = pixel_ce ticks with dbg_va (VA_overflow) high per frame
    //     vs_edges      = rising edges of _VSYNC_out per frame (should be 1)
    //     de_falls      = DE falling edges per frame (active lines, ~364)
    //     hglitch       = 1 if any DE pulse < 8 dots was seen this frame
    reg [11:0] hcpt = 0, first_w = 0;
    reg [9:0]  vcpt = 0, n_lines_lat = 0;
    reg [9:0]  de_pos = 0, first_de_pos = 0;
    reg [13:0] va_dots = 0, va_dots_lat = 0;
    reg [5:0]  vs_edges = 0, vs_edges_lat = 0;
    reg [9:0]  de_falls = 0, de_falls_lat = 0;
    reg        hglitch = 0, hglitch_lat = 0, got_first = 0;
    reg        de_p = 0, vs_p = 1;
    always_ff @(posedge clk_sys) if (pixel_ce) begin
        de_p <= VGA_DE_core;
        vs_p <= _VSYNC_out;
        de_pos <= de_pos + 10'd1;
        if (dbg_va) va_dots <= va_dots + 14'd1;
        if (!vs_p && _VSYNC_out) vs_edges <= vs_edges + 6'd1;
        if (!vs_p && _VSYNC_out) begin       // VS rising: latch previous frame + reset
            n_lines_lat  <= vcpt;
            va_dots_lat  <= va_dots;
            vs_edges_lat <= vs_edges;
            de_falls_lat <= de_falls;
            hglitch_lat  <= hglitch;
            vcpt <= 0; va_dots <= 0; vs_edges <= 0; de_falls <= 0;
            hglitch <= 0; got_first <= 0; de_pos <= 0;
        end
        if (VGA_DE_core) hcpt <= hcpt + 12'd1;
        if (!de_p && VGA_DE_core && !got_first) begin // first DE rising after VS
            first_de_pos <= de_pos; got_first <= 1'b1;
        end
        if (de_p && !VGA_DE_core) begin      // DE falling: end of an active line
            if (vcpt == 10'd0) first_w <= hcpt;
            if (hcpt < 12'd8) hglitch <= 1'b1;
            vcpt <= vcpt + 10'd1;
            de_falls <= de_falls + 10'd1;
            hcpt <= 12'd0;
        end
    end
    wire [31:0] vid_dbg  = { first_w, n_lines_lat, first_de_pos };
    // CONTENT + LINE-LENGTH measurement (in the origin-shifted hcnt domain):
    //   vid_l   = min hcnt where VID_core is active (left edge of picture)
    //   vid_r   = max hcnt where VID_core is active (right edge of picture)
    //   per_min = shortest line length (max hcnt before origin reset), min over
    //             frame — reveals if the first active line is short.
    //   per_max = longest line length.
    // Measured on active lines only (v_active). This tells me exactly where to
    // put the DE window and whether the first-line truncation is real.
    reg [10:0] vid_l = 11'd2047, vid_l_lat = 0;
    reg [10:0] vid_r = 0, vid_r_lat = 0;
    reg [10:0] per_min = 11'd2047, per_min_lat = 0;
    reg [10:0] per_max = 0, per_max_lat = 0;
    reg        vs_p2 = 1;
    always_ff @(posedge clk_sys) if (pixel_ce) begin
        vs_p2 <= _VSYNC_out;
        if (v_active && VID_core) begin
            if (hcnt < vid_l) vid_l <= hcnt;
            if (hcnt > vid_r) vid_r <= hcnt;
        end
        if (since_hs == origin_delay) begin   // origin reset = end of a line
            if (v_active) begin
                if (hcnt < per_min) per_min <= hcnt;   // hcnt just before reset = line len
                if (hcnt > per_max) per_max <= hcnt;
            end
        end
        if (!vs_p2 && _VSYNC_out) begin       // frame latch
            vid_l_lat <= vid_l; vid_l <= 11'd2047;
            vid_r_lat <= vid_r; vid_r <= 0;
            per_min_lat <= per_min; per_min <= 11'd2047;
            per_max_lat <= per_max; per_max <= 0;
        end
    end
    altsource_probe #(
        .sld_auto_instance_index ("YES"), .sld_instance_index (0),
        .instance_id ("LVID"), .probe_width (32), .source_width (16),
        .source_initial_value ("0"), .enable_metastability ("NO")
    ) u_vid_probe ( .source(vid_src), .probe(vid_dbg), .source_clk(clk_sys), .source_ena(1'b1) );
`else
    assign vid_src = 16'd0;  // built-in raster defaults
`endif

`else
    wire rd_bit = VID_core;
`endif
    // Color palette mapping (OSD selection supported). Pixel comes from the
    // line buffer (rd_bit), aligned to the fixed DE window.
    wire [7:0] gray = rd_bit ? 8'hFF : 8'h00;
    wire [1:0] color_sel = status[14:13];
    reg [7:0] vga_r_val, vga_g_val, vga_b_val;
    always_comb begin
        case (color_sel)
            2'b01: begin // Green CRT
                vga_r_val = 8'h00;
                vga_g_val = gray;
                vga_b_val = 8'h00;
            end
            2'b10: begin // Amber CRT
                vga_r_val = gray;
                vga_g_val = {gray[7:1], 1'b0} + {gray[7:2], 2'b00}; // approx gray * 0.75
                vga_b_val = 8'h00;
            end
            default: begin // Paper White
                vga_r_val = gray;
                vga_g_val = gray;
                vga_b_val = gray;
            end
        endcase
    end
`ifdef LISA_TV525
    // The TV raster free-runs on clk_tv and replays the last captured frame,
    // so blanking for a powered-off Lisa happens here, at the output.
    wire [23:0] tv_rgb;
    reg  [1:0]  tv_off_s = 2'b11;
    always @(posedge clk_tv) tv_off_s <= {tv_off_s[0], lisa_off};
    assign {VGA_R,VGA_G,VGA_B} = tv_off_s[1] ? 24'd0 : tv_rgb;
    // Capture and DDR share clk_sys. Guest resets abort only capture.
    tv525_pipeline #(.FILTER_ENABLE(1)) crt_tv (
        .clk_source(clk_sys), .source_reset(!n_reset || tv_mem_reset),
        .source_ce(pixel_ce), .source_de(tv_de), .source_line(tv_line),
        .source_frame(tv_frame), .source_width(cpu_3a ? 10'd608 : 10'd720),
        .source_height(cpu_3a ? 9'd431 : 9'd364),
        .source_rgb({vga_r_val,vga_g_val,vga_b_val}), .filter_mode({~status[19], status[18]}),
        .clk_mem(clk_sys), .inhibit(tv_mem_reset),
        .clk_tv(clk_tv), .reset_tv(tv_reset_pipe[1]),
        .rgb(tv_rgb), .hs(VGA_HS), .vs(VGA_VS),
        .de(VGA_DE), .field_id(VGA_F1), .csync_n(),
        .address(DDRAM_ADDR), .burstcount(DDRAM_BURSTCNT),
        .writedata(DDRAM_DIN), .byteenable(DDRAM_BE),
        .read(DDRAM_RD), .write(DDRAM_WE), .waitrequest(DDRAM_BUSY),
        .readdatavalid(DDRAM_DOUT_READY), .readdata(DDRAM_DOUT),
        .published(), .dropped(), .repeated(), .overflows(), .underruns()
    );
`else
    assign VGA_R = vga_r_val;
    assign VGA_G = vga_g_val;
    assign VGA_B = vga_b_val;
    // HS = regenerated at the shifted line origin (in the blanking gap), so the
    // active video no longer straddles the sync. VS = regenerated from
    // VA_overflow, in the vertical blank.
    assign VGA_HS = hs_out;
    assign VGA_VS = _VSYNC_out;
    assign VGA_DE = VGA_DE_core;

`endif
    // Audio Output Conversion
    // Square wave output (TONE) combined with 3-bit volume attenuation (VC),
    // mixed with the LisaDAC card. Samples are signed (AUDIO_S = 1); with
    // AUDIO_S = 0 the framework flips the top bit and the beeper's volume
    // ran backwards.
    wire TONE_core;
    wire [2:0] VC_core;
    wire signed [15:0] lisadac_audio;
    reg [15:0] audio_sample;
    always_ff @(posedge clk_sys) begin
        // Volume levels: maps VC volume level to 15-bit amplitude
        reg [14:0] ampl;
        reg signed [15:0] tone_s;
        reg signed [16:0] mix;
        case (VC_core)
            3'd0: ampl <= 15'd0;
            3'd1: ampl <= 15'd2000;
            3'd2: ampl <= 15'd4000;
            3'd3: ampl <= 15'd6000;
            3'd4: ampl <= 15'd8000;
            3'd5: ampl <= 15'd12000;
            3'd6: ampl <= 15'd18000;
            3'd7: ampl <= 15'd24000;
        endcase
        tone_s = TONE_core ? $signed({1'b0, ampl}) : -$signed({1'b0, ampl});
        mix = tone_s + lisadac_audio;
        if (mix > 17'sd32767)
            audio_sample <= 16'h7FFF;
        else if (mix < -17'sd32768)
            audio_sample <= 16'h8000;
        else
            audio_sample <= mix[15:0];
    end
    assign AUDIO_L = audio_sample;
    assign AUDIO_R = audio_sample;
    assign AUDIO_S = 1'b1;
    assign AUDIO_MIX = 2'b00;

    // SDRAM Controller Interface
    wire _CE_SRAM;
    wire _OE_SRAM;
    wire _WE_SRAM;
    wire _UDS_SRAM;
    wire _LDS_SRAM;
    wire [21:1] A_SRAM;
    wire _RAS_SRAM;   // RAM-size-inhibited RAS (T0), from top/mem_board_2mb
    wire _CAS_SRAM;   // RAM-size-inhibited CAS (T2)

    // Deterministic, Lisa-cycle-locked SDRAM controller (rtl/sdram_lisa.sv):
    // ACTIVATE on _RAS (T0), READ/WRITE on _CAS (T2), auto-precharge, refresh in
    // idle. Read data is available within the memory cycle at every CPU speed
    // (1x..4x). Keep controller read and write data on separate buses.
    wire [15:0] sdram_dout;
    wire [15:0] sdram_din;
    wire        sdram_we  = _OE_SRAM;    // _OE_SRAM = ~R_W ; 1 = write cycle
    wire        sdram_wrl = ~_LDS_SRAM;  // low byte written (during a write)
    wire        sdram_wrh = ~_UDS_SRAM;  // high byte written

    // Deterministic SDRAM controller instance (replaces the async req/ack bridge
    // + Sorgelig arbiter). It phase-locks to the Lisa memory cycle so read data
    // is always ready in time, at 1x..4x. See rtl/sdram_lisa.sv.
    wire [23:0] sdram_refresh_cnt;
    wire [15:0] sdram_access_cnt;

    sdram_lisa sdram_i (
        .SDRAM_DQ(SDRAM_DQ),
        .SDRAM_A(SDRAM_A),
        .SDRAM_DQML(SDRAM_DQML),
        .SDRAM_DQMH(SDRAM_DQMH),
        .SDRAM_BA(SDRAM_BA),
        .SDRAM_nCS(SDRAM_nCS),
        .SDRAM_nWE(SDRAM_nWE),
        .SDRAM_nRAS(SDRAM_nRAS),
        .SDRAM_nCAS(SDRAM_nCAS),
        .SDRAM_CLK(SDRAM_CLK),
        .SDRAM_CKE(SDRAM_CKE),

        .init(!pll_locked),
        .clk(clk_sys),
        .dotck_en(pixel_ce),
        .speed_4x(speed_4x),

        .ras_n(_RAS_SRAM),
        .cas_n(_CAS_SRAM),
        .addr(A_SRAM),
        .we(sdram_we),
        .wrl(sdram_wrl),
        .wrh(sdram_wrh),
        .din(sdram_din),
        .dout(sdram_dout),
        .rd_dly(2'b00),                 // proven-correct read capture
        .refresh_cnt(sdram_refresh_cnt),
        .access_cnt(sdram_access_cnt)
    );

    // Keyboard Adaptor
    wire [7:0] hid_key_code;
    wire       hid_key_press;
    wire       hid_report;

    ps2_to_usb_hid ps2_to_hid_i (
        .clk(clk_sys),
        .reset(!n_reset),
        .ps2_key(ps2_key),
        .key_press(hid_key_press),
        .key_code(hid_key_code),
        .report(hid_report)
    );

    wire kbd_serial_wire;
    wire kbd_out_sig;

    // hid_report is a one-clk_sys pulse; the adapter's FIFO push runs every
    // clk_sys (ungated), so it catches the pulse directly — no holding needed.
    usb_keyboard_interface kbd_adapter_i (
        .clk_sys(clk_sys),
        .usbclk_en(usbclk_en), // serial send is paced by usbclk_en; FIFO push is not
        .usbrst(n_reset),
        .key_code_in(hid_key_code),
        .key_press_in(hid_key_press),
        .report(hid_report),
        .KBD_in(kbd_serial_wire),
        .KBD_out(kbd_out_sig),
        .caps_lock_led(caps_lock_led)
    );
    wire caps_lock_led;   // -> host keyboard Caps Lock LED via hps_io

    // Open-collector keyboard line as an explicit wired-AND (idle high): the
    // Lisa side (COP/VIA via top) and our USB keyboard adapter each pull it low.
    // (Was a tri-state z-net, which Quartus resolved to a constant 0 — the COP
    // saw a permanently jammed keyboard line.)
    wire kbd_line_out_top;
    // DEBUG: kbd_mute (LKBD source bit 0) forces the adapter's keyboard-line
    // output idle-high, so the COP sees no keyboard traffic. The Lisa's boot
    // scan reads any key-DOWNSTROKE (bit7 set) as "a key was hit" and shows the
    // STARTUP FROM menu instead of auto-booting the ProFile — and our adapter's
    // 0x80 reset ID = downstroke of key 0. Mute it to test ProFile auto-boot.
    // NOTE: the STARTUP-FROM menu is NOT caused by the adapter's reset ID —
    // muting the adapter still leaves the COP presenting 0x80 (the keyboard
    // reset code) to the Lisa, and the boot scan still pops the menu. The 0x80
    // originates in the COP's reset handling and races the ROM's RSTSCAN. The
    // JTAG kbd_mute is kept only as a debug knob (LKBD source bit 0).
    wire kbd_mute;
    wire kbd_out_eff = kbd_mute ? 1'b1 : kbd_out_sig;
    assign kbd_serial_wire = kbd_line_out_top & kbd_out_eff;

`ifdef LISA_DEBUG
    // DEBUG (bring-up ISSP "LKBD"): adapter-side view of the keyboard line —
    // is our USB adapter driving it low, and does the shared net follow?
    reg [7:0] kbdsig_edges = 0, kbdwire_edges = 0;
    reg ksig_d = 1, kwire_d = 1;
    always @(posedge clk_sys) begin
        ksig_d  <= kbd_out_sig;
        kwire_d <= kbd_serial_wire;
        if (kbd_out_sig != ksig_d)      kbdsig_edges  <= kbdsig_edges + 1'd1;
        if (kbd_serial_wire != kwire_d) kbdwire_edges <= kbdwire_edges + 1'd1;
    end
    altsource_probe #(
        .sld_auto_instance_index ("YES"), .sld_instance_index (0),
        .instance_id ("LKBD"), .probe_width (32), .source_width (1),
        .source_initial_value ("0"), .enable_metastability ("NO")
    ) u_kbd_probe ( .source(kbd_mute), .probe({kbdsig_edges, kbdwire_edges,
        kbd_out_sig, kbd_serial_wire, 14'd0}), .source_clk(clk_sys), .source_ena(1'b1) );
`else
    assign kbd_mute = 1'b0;
`endif

    // Mouse Adaptor
    wire [6:0] m_lisa_quad;

    // ps2_mouse[24] toggle -> one consumed report per packet (see note below)
    reg mouse_report_pend = 0;
    reg m24_d = 0;
    always @(posedge clk_sys) begin
        m24_d <= ps2_mouse[24];
        if (usbclk_en && mouse_report_pend) mouse_report_pend <= 1'b0;
        if (ps2_mouse[24] != m24_d) mouse_report_pend <= 1'b1;
    end

    // Use usbclk from the clock_divider module (via top's usbclk output)
`ifdef LISA_DEBUG
    // DEBUG (ISSP "LMOU"): confirm mouse events reach the adapter. Counts
    // report pulses actually consumed on usbclk_en ticks, packet toggles, and
    // shows the last dx/dy/buttons. If pkt_cnt climbs when you move the mouse
    // but rep_cnt doesn't, the report pulse is being missed.
    reg [15:0] mou_pkt_cnt = 0, mou_rep_cnt = 0;
    always @(posedge clk_sys) begin
        if (ps2_mouse[24] != m24_d) mou_pkt_cnt <= mou_pkt_cnt + 1'd1;
        if (usbclk_en && mouse_report_pend) mou_rep_cnt <= mou_rep_cnt + 1'd1;
    end
    altsource_probe #(
        .sld_auto_instance_index ("YES"), .sld_instance_index (0),
        .instance_id ("LMOU"), .probe_width (64), .source_width (1),
        .source_initial_value ("0"), .enable_metastability ("NO")
    ) u_mou_probe ( .source(), .probe({ mou_pkt_cnt, mou_rep_cnt,
        ps2_mouse[15:8], ps2_mouse[23:16], ps2_mouse[7:0], mouse_report_pend, 7'd0 }),
        .source_clk(clk_sys), .source_ena(1'b1) );
`endif

    usb_mouse_interface mouse_adapter_i (
        .clk_sys(clk_sys),
        .usbclk_en(usbclk_en),
        .usbrst(n_reset),
        // hps_io ps2_mouse layout: [7:0]=flags/buttons (bit0=L,bit1=R,bit2=M),
        // [15:8]=X delta, [23:16]=Y delta (PS/2 Y+ = up), [24]=update TOGGLE
        // (flips each packet — NOT a strobe). Convert the toggle to a one-tick
        // report the adapter consumes on its usbclk_en pacing; feeding the raw
        // toggle made the adapter re-latch the same delta for whole half-periods.
        .mouse_dx_in(ps2_mouse[15:8]),
        .mouse_dy_in(-ps2_mouse[23:16]), // Invert Y delta for Mac/Lisa standard
        .mouse_btn_in({5'b0, ps2_mouse[2], ps2_mouse[1], ps2_mouse[0]}),
        .report(mouse_report_pend),
        .M(m_lisa_quad)
    );

    // Parallel Hard Disk ProFile Emulator
    wire       _CMD_esprofile;
    wire       _BSY_esprofile;
    wire       R_W_esprofile;
    wire       _STRB_esprofile;
    wire       _PRES_esprofile;
    wire       _PARITY_esprofile;
    // Explicit ProFile data bus (was a shared tri-state net). Lisa reads see
    // the profile emulator when it drives; profile command replies see the
    // Lisa's Port A output while R_W is low.
    wire [7:0] pd_top_out;
    wire [7:0] profile_pd_out;
    wire       profile_pd_oe;
    wire       profile_present;
    wire [7:0] pd_to_lisa = profile_pd_oe ? profile_pd_out : pd_top_out;
    wire [7:0] pd_to_profile = !R_W_esprofile ? pd_top_out : pd_to_lisa;

    profile profile_i (
        .clk(clk_sys),
        .reset(!n_reset),

        // Core parallel lines
        ._PRES(_PRES_esprofile),
        ._CMD(_CMD_esprofile),
        ._PSTRB(_STRB_esprofile),
        .R_W(R_W_esprofile),
        ._BSY(_BSY_esprofile),
        ._PARITY(_PARITY_esprofile),
        .PD_i(pd_to_profile),
        .PD_o(profile_pd_out),
        .PD_oe_o(profile_pd_oe),

        // HPS sector interface (slot 0)
        .sd_lba(sd_lba[0]),
        .sd_rd(sd_rd[0]),
        .sd_wr(sd_wr[0]),
        .sd_ack(sd_ack[0]),
        .sd_buff_addr(sd_buff_addr),
        .sd_buff_dout(sd_buff_dout),
        .sd_buff_din(sd_buff_din[0]),
        .sd_buff_wr(sd_buff_wr && sd_ack[0]),
        .img_mounted(img_mounted[0]),
        .img_readonly(img_readonly),
        .img_size(img_size),
        .present(profile_present)
    );

    // ---- Sony or lower Twiggy drive (slot 1) ------------------------------
    // Attaches to the Lisa FDC's internal (ESFLOPPY) drive boundary exposed by
    // top.sv. In Sony mode (IO_ROM_SEL=status[8]=0, FLOPPY_SRC=0) top ties
    // RDA==SNS to the single wire flp_rda that this drive drives.
    wire [3:0] flp_PH;
    wire       flp_HDS, flp_MT0, flp_MT1, flp_DR0n, flp_DR1n, flp_WRD, flp_WRQn, flp_PWM;
    wire       flp_rda, flp_sns;
    wire       flp_disk_present;

    sony_drive sony_i (
        .clk_sys(clk_sys),
        .reset(!n_reset),

        // drive-mechanism boundary (from top.sv ESFLOPPY outputs)
        .twiggy(twiggy), .sns(flp_sns),
        .drive800k(status[17] && !status[8]),
        .PH(flp_PH),
        .HDS(flp_HDS),
        .MT0(flp_MT0),
        .MT1(flp_MT1),
        ._DR0(flp_DR0n),
        ._DR1(flp_DR1n),
        .WRD(flp_WRD),
        ._WRQ(flp_WRQn),
        .rda_serial(flp_rda),

        // media / OSD
        .img_mounted(img_mounted[1]),
        .img_size(img_size),
        .img_readonly(img_readonly),
        .disk_present(flp_disk_present),

        // HPS sector interface (slot 1)
        .sd_lba(sd_lba[1]),
        .sd_rd(sd_rd[1]),
        .sd_wr(sd_wr[1]),
        .sd_ack(sd_ack[1]),
        .sd_buff_addr(sd_buff_addr),
        .sd_buff_dout(sd_buff_dout),
        .sd_buff_din(sd_buff_din[1]),
        .sd_buff_wr(sd_buff_wr)
    );

    // Power button. The Lisa's COP powers the machine on/off on each power-button
    // press = a falling edge on _PWRSW (top.sv stretches it into a bounded COP
    // pulse). We (1) auto-press once ~0.41s after config to boot, and (2) map host
    // F11 to the power button so pressing it while running triggers the Lisa's
    // clean power-OFF (the OS saves state) -- so quitting the core doesn't corrupt
    // the ProFile. The RTC seed no longer gates power-on (it now runs AFTER the COP
    // is powered -- see the IO_board seed sequencer -- since the COP ignores
    // commands while off), which also removes a seed<->power deadlock.
    //
    // Apply & Reset only resets the CPU side; the COP keeps its power state. So
    // a reset while the Lisa is OFF re-arms the automatic press (counted from
    // the end of the reset), otherwise the machine would stay dark. A reset
    // while it is ON never presses, since a press then would request shutdown.
    //
    // F11 fires once per physical press: a typematic repeat of the make code
    // (key held down) would otherwise land as a second press and undo the
    // first. If no F11 event arrives for ~1.6 s (longer than any typematic
    // delay), a missed key-up is assumed and the next make counts again.
    reg [27:0] pwron_cnt = 28'd0;
    reg        auto_pwr_done = 1'b0;
    reg [19:0] pwr_pulse = 20'd0;    // nonzero => _PWRSW asserted (a press in progress)
    reg        ps2_tgl_d = 1'b0;
    reg        f11_held = 1'b0;
    reg [27:0] f11_quiet = 28'd0;    // clk_sys ticks since the last F11 event
    wire      ps2_evt = ps2_key[10] != ps2_tgl_d;
    wire       f11_evt = ps2_evt && !ps2_key[8] && ps2_key[7:0] == 8'h78;
    always @(posedge clk_sys) begin
        if (!pwron_cnt[27]) pwron_cnt <= pwron_cnt + 28'd1;
        if (pwron_cnt[25] && !auto_pwr_done) begin          // one automatic power-on press
            auto_pwr_done <= 1'b1;
            pwr_pulse     <= 20'hFFFFF;
        end
        if (!n_reset && !lisa_on_s[1]) begin                 // reset while off: re-arm
            pwron_cnt     <= 28'd0;
            auto_pwr_done <= 1'b0;
        end
        ps2_tgl_d <= ps2_key[10];
        if (!f11_quiet[27]) f11_quiet <= f11_quiet + 28'd1;
        if (f11_quiet[27]) f11_held <= 1'b0;                 // lost key-up: forget
        if (f11_evt) begin                                   // F11 (scancode 0x78)
            f11_held  <= ps2_key[9];
            f11_quiet <= 28'd0;
            if (ps2_key[9] && !f11_held)
                pwr_pulse <= 20'hFFFFF;                      // = a power-button press (toggle)
        end
        if (pwr_pulse != 0) pwr_pulse <= pwr_pulse - 20'd1;
    end
    wire lisa_pwrsw_n = (pwr_pulse == 20'd0);               // active-low press

    // Instantiate Apple Lisa Motherboard core (top)
    top core (
        .sysclk(CLK_50M), // Legacy 50MHz reference (still used by some sys-domain logic inside top)
        .clk_sys(clk_sys), // 81.50016 MHz master; all Lisa clocks divided from this

        // Video
        ._VSYNC(_VSYNC_core),
        ._HSYNC(_HSYNC_core),
        .VID(VID_core),
        .CONT(CONT_core),
        .INVID(1'b1), // REG jumper position on the LisaFPGA board (top inverts it; 0 here = inverted video)
        .SCANLINES(1'b0),
        .FRAMERATE_SEL(1'b1),

        // Audio
        .TONE(TONE_core),
        .VC(VC_core),
        .LISADAC_SLOT(lisadac_slot),
        .LISADAC_AUDIO(lisadac_audio),

        // HDMI (unused, assign outputs to dummy ports)
        .HDMI_CLK_N(),
        .HDMI_CLK_P(),
        .HDMI_D_N(),
        .HDMI_D_P(),

        // SRAM (mapped to SDRAM)
        ._CE_SRAM(_CE_SRAM),
        ._OE_SRAM(_OE_SRAM),
        ._WE_SRAM(_WE_SRAM),
        ._UDS_SRAM(_UDS_SRAM),
        ._LDS_SRAM(_LDS_SRAM),
        .A_SRAM(A_SRAM),
        .DIN_SRAM(sdram_dout),
        .DOUT_SRAM(sdram_din),
        ._RAS_SRAM(_RAS_SRAM),
        ._CAS_SRAM(_CAS_SRAM),

        // Floppy: internal Sony or Twiggy drive, attached via ESFLOPPY.
        .RAM_SEL(ram_size),
        .ESFLOPPY_COMM_BUS(),
        .RDA_ESFLOPPY(flp_rda),   // drive -> Lisa (RDA == SNS in Sony mode)
        .WRD_ESFLOPPY(flp_WRD),   // Lisa -> drive
        .SNS_ESFLOPPY(flp_sns),
        ._WRQ_ESFLOPPY(flp_WRQn),
        .HDS_ESFLOPPY(flp_HDS),
        .PH_ESFLOPPY(flp_PH),
        .MT1_ESFLOPPY(flp_MT1),
        .MT0_ESFLOPPY(flp_MT0),
        ._DR1_ESFLOPPY(flp_DR1n),
        ._DR0_ESFLOPPY(flp_DR0n),
        .PWM_ESFLOPPY(flp_PWM),
        .LEFT_ESFLOPPY(1'b1),
        .OK_ESFLOPPY(1'b1),
        .RIGHT_ESFLOPPY(1'b1),

        .RDA_EXTFLOPPY(1'b1),
        .WRD_EXTFLOPPY(),
        .SNS_EXTFLOPPY(1'b1),
        ._WRQ_EXTFLOPPY(),
        .HDS_EXTFLOPPY(),
        .PH_EXTFLOPPY(),
        .MT1_EXTFLOPPY(),
        .MT0_EXTFLOPPY(),
        ._DR1_EXTFLOPPY(),
        ._DR0_EXTFLOPPY(),
        .PWM_EXTFLOPPY(),
        .FLOPPY_SRC(1'b0),

        // ProFile Hard Disk
        .ESPROFILE_COMM_BUS(),
        ._CMD_ESPROFILE(_CMD_esprofile),
        ._BSY_ESPROFILE(_BSY_esprofile),
        .R_W_ESPROFILE(R_W_esprofile),
        ._STRB_ESPROFILE(_STRB_esprofile),
        ._PRES_ESPROFILE(_PRES_esprofile),
        ._PARITY_ESPROFILE(_PARITY_esprofile),
        .OCD_ESPROFILE(~profile_present), // Active low: open cable with no image
        .PD_ESPROFILE_in(pd_to_lisa),
        .PD_ESPROFILE_out(pd_top_out),

        ._CMD_EXTPROFILE(),
        ._BSY_EXTPROFILE(1'b1),
        .R_W_EXTPROFILE(),
        ._STRB_EXTPROFILE(),
        ._PRES_EXTPROFILE(),
        ._PARITY_EXTPROFILE(1'b0),
        .OCD_EXTPROFILE(1'b0),
        .PD_EXTPROFILE(),

        .HDD_SRC(1'b0), // Always boot from internal ESProFile emulator

        // Keyboard & Mouse
        .KBD_DN(),
        .KBD_DP(),
        .KBD_line_in(kbd_serial_wire),
        .KBD_line_out(kbd_line_out_top),
        .KBD_SEL(1'b0), // Use KBD (Lisa keyboard line)

        .MOUSE_DN(),
        .MOUSE_DP(),
        .M_LISA(m_lisa_quad),
        .MOUSE_SEL(1'b0), // Use M_LISA

        // Extra I/O & Switches
        .GPIO(6'b0),
        .SYNCA(1'b0),
        .TXDA(scc_txda),   // merged into UART_TXD (AND with TXDB)
        .RTSA(),
        .DTRA(),
        .RXDA(UART_RXD),   // host RxD broadcast to Ch A
        .CTSA(1'b0),       // CTS asserted (active-low): never gate TX
        .DCDA(1'b0),       // DCD asserted (active-low): never gate RX
        .TRXCA(),
        .RTXCA(1'b1),
        .TXDB(scc_txdb),   // merged into UART_TXD (AND with TXDA)
        .DTRB(scc_dtrb_n), // active-low DTR out
        .RTSB(scc_rtsb_n), // active-low RTS out
        .RXDB(UART_RXD),   // host RxD broadcast to Ch B
        .CTSB_TRXCB(1'b0), // CTS asserted; TRxC pin unused (RTXC_XTAL_FULLRATE_B)
        .INTERNAL_SCC_EN(),

        ._PWRSW(lisa_pwrsw_n), // Auto power-on pulse (was tied 1'b1 = never on)
        .ON(lisa_on),
        ._RSTSW(n_reset),
        ._RESET(),
        ._NMISW(1'b1), // NMI switch normally open (high)

        .SPEED_SEL(status[6:5]),
        .speed_4x(speed_4x),
        .CPU_ROM_SEL(cpu_3a),
        .rom_addr(rom_addr), .rom_override(rom_override), .rom_data(rom_data),
        .IO_ROM_SEL(twiggy),
        .io_addr(io_addr), .io_read(io_read), .io_data(io_data), .io_override(io_override),
        .usbclk_en(usbclk_en),

        // RTC clock seeding: packet + trigger down, seed-complete back up
        .rtc_nibbles(rtc_nibbles),
        .rtc_valid(rtc_valid),
        .rtc_load_req(rtc_load_req),
        .rtc_seed_done(rtc_seed_done),

        .pll_locked(pll_locked), // DEBUG (bring-up ISSP)
        .pixel_ce(pixel_ce), // DOTCK-rate pixel enable -> CE_PIXEL
        .pixel_ce_raw(pixel_ce_raw), // same, ungated by power (stand-in raster)
`ifdef LISA_TV525
        .tv_de(tv_de), .tv_line(tv_line), .tv_frame(tv_frame),
`endif
        .dbg_va(dbg_va),   // VA_overflow -> vertical blank
        .dbg_clr(dbg_clr)  // _clr_vid_clk -> horizontal active start
    );

endmodule
