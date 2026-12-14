// LisaDAC: Neville & Steele's Z80 sound card for the Lisa expansion bus.
//
// Modelled from the KiCad reproduction schematic (github.com/warmech/
// lisa-lisadac) and checked against the card's own 68000 driver (the
// "LisaDAC Startup" INIT, DRVR 3 ".Sound"). Under MacWorks Plus the driver
// replaces the Mac Sound Driver: it uploads a small Z80 program into the
// card's 2 KB SRAM and fills a 370-sample Mac-format buffer on the card from
// the card's interrupt.
//
// 68000 view of the slot's low decode (/SLn, 8 KB), byte lanes as on the
// card:
//   BA12 = 0  Any access holds the Z80 in reset and talks to the SRAM
//             directly. Reads return the 2716 ROM on D7-D0 (when LDS) and
//             the SRAM on D15-D8. Writes with UDS store D15-D8.
//   BA12 = 1  Any access releases the Z80. The card requests the Z80 bus
//             (BUSRQ) and answers DTACK once BUSACK arrives. Same lanes.
//   SRAM and ROM addresses are BA11-BA1, so both halves alias every 4 KB.
// The high decode (/SHn) is left unanswered: J5 in position B.
//
// Z80 side (clocked from CPUCK, 5.09 MHz):
//   A15 = 0  SRAM (A10-A0).
//   A15 = 1  Any memory cycle latches D2-D0 into the volume register.
//   I/O      Any OUT loads the AD7224's input register.
// An 8-bit 74LS193 pair divides CPUCK by 224 (22.74 kHz). Each tick sets a
// flip-flop that drives both the Z80's /INT and the DAC's /LDAC, so the
// sample written during the previous tick appears at the output without
// jitter. The Z80's interrupt acknowledge clears it. The Z80 leaving HALT
// raises the Lisa slot interrupt, which the Lisa's acknowledge clears; the
// card answers that acknowledge with VPA (autovector).
//
// Analog: the AD7224 (0-5 V) feeds a six-pole low-pass near 3.4 kHz, which
// is not modelled here, then a non-inverting LM324 stage whose feedback
// ladder the three volume bits switch. Gains for codes 0-7 from the
// schematic: 1, 2, 3, 5, 2.5, 4.5, 5.5, 9 (not monotonic). The analog
// clipping and the AC-coupled speaker are replaced by a DC-blocking
// high-pass so the output sits at zero when idle.

module lisadac #(
    parameter ROM_FILE = "LisaDAC_ROM.mem"
) (
    input  logic        clk_sys,
    input  logic        _RESET,      // Lisa system reset
    input  logic        present,     // card fitted; when low it is inert

    // Lisa expansion bus, as seen by this slot
    input  logic        _SL,         // this slot's low decode
    input  logic [12:1] A,
    input  logic        READ,
    input  logic        _UDS,
    input  logic        _LDS,
    input  logic [15:0] BD_in,
    output logic [15:0] BD_out,
    output logic        BD_OE,
    output logic        _DTACK,
    output logic        DTACK_OE,
    input  logic        _IAK,        // this slot's interrupt acknowledge
    output logic        _VPA,
    output logic        VPA_OE,
    output logic        _INT,

    output logic signed [15:0] audio
);

    // ----------------------------------------------------------------------
    // Card clock: CPUCK at 1x speed is clk_sys / 16 (81.5 MHz / 16 =
    // 5.09375 MHz). The card keeps this rate at every CPU speed setting so
    // the sample rate and pitch do not change.
    // ----------------------------------------------------------------------
    logic [3:0] ck_div = 4'd0;
    logic       cpuck_en;
    always_ff @(posedge clk_sys) ck_div <= ck_div + 4'd1;
    assign cpuck_en = (ck_div == 4'd0);

    // ----------------------------------------------------------------------
    // 68000 slot interface
    // ----------------------------------------------------------------------
    wire sl = present & ~_SL;
    logic sl_prev = 1'b0;
    always_ff @(posedge clk_sys) sl_prev <= sl;

    // U14A: the start of every slot access latches ~BA12. Set means the Z80
    // is in reset and the sample counter is cleared. Lisa reset sets it.
    logic z80_hold = 1'b1;
    always_ff @(posedge clk_sys) begin
        if (!_RESET || !present)
            z80_hold <= 1'b1;
        else if (sl && !sl_prev)
            z80_hold <= ~A[12];
    end

    logic busak_n;
    wire  busrq_n = ~(sl & A[12]);

    // U15B: cleared between accesses, set by BUSACK during one.
    logic granted = 1'b0;
    always_ff @(posedge clk_sys) begin
        if (!sl)
            granted <= 1'b0;
        else if (!busak_n)
            granted <= 1'b1;
    end

    // The buffers (and DTACK) open for the low half at once, or for the high
    // half after the grant. DTACK waits two more clocks so the registered
    // SRAM and ROM data are on the bus first.
    wire xfer = sl & (~A[12] | granted);
    logic [1:0] xfer_d = 2'b00;
    always_ff @(posedge clk_sys)
        xfer_d <= xfer ? {xfer_d[0], 1'b1} : 2'b00;

    assign _DTACK   = ~xfer_d[1];
    assign DTACK_OE = xfer_d[1];
    assign BD_OE    = xfer & READ;

    // 2716 card ROM (U9) on D7-D0.
    logic [7:0] rom [0:2047];
    initial $readmemh(ROM_FILE, rom);
    logic [7:0] rom_q;
    always_ff @(posedge clk_sys) rom_q <= rom[A[11:1]];

    // The 6116 SRAM (U2) sits on the Z80's bus; it is below, after the Z80.
    logic [7:0] sram_q;
    assign BD_out = {sram_q, _LDS ? 8'hFF : rom_q};

    // ----------------------------------------------------------------------
    // Z80 (U10)
    // ----------------------------------------------------------------------
    wire        z80_reset_n = ~z80_hold;
    logic [15:0] z_a;
    logic [7:0]  z_do;
    logic [7:0]  z_di;
    logic        m1_n, mreq_n, iorq_n, rd_n, wr_n, halt_n;
    logic        tick_ff = 1'b0;       // U14B Q: drives /INT and /LDAC

    T80se #(.Mode(0), .T2Write(1), .IOWait(1)) z80 (
        .RESET_n(z80_reset_n),
        .CLK_n(clk_sys),
        .CLKEN(cpuck_en),
        .WAIT_n(1'b1),
        .INT_n(~tick_ff),
        .NMI_n(1'b1),
        .BUSRQ_n(busrq_n),
        .M1_n(m1_n),
        .MREQ_n(mreq_n),
        .IORQ_n(iorq_n),
        .RD_n(rd_n),
        .WR_n(wr_n),
        .RFSH_n(),
        .HALT_n(halt_n),
        .BUSAK_n(busak_n),
        .A(z_a),
        .DI(z_di),
        .DO(z_do)
    );

    // The Z80 owns its bus unless it is in reset or has granted it.
    wire z_bus = z80_reset_n & busak_n;
    wire z_mem = z_bus & ~mreq_n;

    // 6116 SRAM (U2): one RAM on the Z80's bus, as on the card. While the
    // 68000's buffers are open (xfer) they drive that bus: the Z80 is then
    // in reset or has granted it. Otherwise the Z80 addresses it.
    logic [7:0]  sram [0:2047];
    initial for (int i = 0; i < 2048; i++) sram[i] = 8'h00;
    wire  [10:0] sram_a  = xfer ? A[11:1] : z_a[10:0];
    wire  [7:0]  sram_d  = xfer ? BD_in[15:8] : z_do;
    wire         sram_we = xfer ? (~READ & ~_UDS)
                                : (z_mem & ~z_a[15] & ~wr_n);
    always_ff @(posedge clk_sys) begin
        if (sram_we)
            sram[sram_a] <= sram_d;
        sram_q <= sram[sram_a];
    end
    // A15 = 1 selects nothing on the data bus; it floats high.
    assign z_di = z_a[15] ? 8'hFF : sram_q;

    // Volume latch (U13A/B, U8B): D2-D0 taken at the end of any A15 memory
    // cycle that does not coincide with a 68000 access to this slot. Lisa
    // reset leaves it alone, as on the card.
    logic [2:0] volume = 3'd0;
    logic [2:0] vol_next = 3'd0;
    logic       vol_cyc = 1'b0;
    always_ff @(posedge clk_sys) begin
        vol_cyc <= z_mem & z_a[15] & ~sl;
        if (z_mem && z_a[15] && !sl)
            vol_next <= wr_n ? 3'b111 : z_do[2:0];
        if (vol_cyc && !(z_mem && z_a[15] && !sl))
            volume <= vol_next;
    end

    // AD7224 (U19): input register written by any OUT; output register
    // transparent while /LDAC is low. Its /RST is the Z80's reset.
    logic [7:0] dac_in = 8'h00;
    logic [7:0] dac_out = 8'h00;
    always_ff @(posedge clk_sys) begin
        if (!z80_reset_n) begin
            dac_in  <= 8'h00;
            dac_out <= 8'h00;
        end else begin
            if (z_bus && !iorq_n && !wr_n && m1_n)
                dac_in <= z_do;
            if (tick_ff)
                dac_out <= dac_in;
        end
    end

    // Sample clock (U3, U4 74LS193 preset to 223, U8A reload). Cleared and
    // ticking every CPUCK while the Z80 is held.
    logic [7:0] ctr = 8'd0;
    logic       tick;
    always_ff @(posedge clk_sys) begin
        tick <= 1'b0;
        if (cpuck_en) begin
            if (z80_hold) begin
                ctr  <= 8'd0;
                tick <= 1'b1;
            end else if (ctr == 8'd0) begin
                ctr  <= 8'd223;
                tick <= 1'b1;
            end else begin
                ctr <= ctr - 8'd1;
            end
        end
    end

    // U14B: set by each tick, cleared by the Z80's interrupt acknowledge
    // (M1 and IORQ together). The clear wins.
    wire z_iack = z80_reset_n & ~m1_n & ~iorq_n;
    always_ff @(posedge clk_sys) begin
        if (z_iack)
            tick_ff <= 1'b0;
        else if (tick)
            tick_ff <= 1'b1;
    end

    // U15A: the Z80 leaving HALT interrupts the Lisa; the slot's IAK clears
    // it. Also cleared at Lisa reset so a halted Z80 cannot leave a stale
    // request behind.
    logic halt_n_prev = 1'b1;
    logic lisa_irq = 1'b0;
    always_ff @(posedge clk_sys) begin
        halt_n_prev <= halt_n;
        if (!_RESET || !present || !_IAK)
            lisa_irq <= 1'b0;
        else if (z80_reset_n && halt_n && !halt_n_prev)
            lisa_irq <= 1'b1;
    end

    assign _INT   = ~lisa_irq;
    // CR1 pulls VPA low during this slot's acknowledge.
    assign VPA_OE = present & ~_IAK;
    assign _VPA   = 1'b0;

    // ----------------------------------------------------------------------
    // Audio: centre the DAC code, apply the volume stage gain, then block DC
    // (about 30 Hz). Gains are doubled to stay in integers: 2, 4, 6, 10, 5,
    // 9, 11, 18; full scale at code 7 is 128 * 18 * 14 = 32256.
    // ----------------------------------------------------------------------
    logic [4:0] gain2;
    always_comb begin
        case (volume)
            3'd0: gain2 = 5'd2;
            3'd1: gain2 = 5'd4;
            3'd2: gain2 = 5'd6;
            3'd3: gain2 = 5'd10;
            3'd4: gain2 = 5'd5;
            3'd5: gain2 = 5'd9;
            3'd6: gain2 = 5'd11;
            default: gain2 = 5'd18;
        endcase
    end

    logic signed [8:0]  centred;
    logic signed [19:0] product;
    logic signed [15:0] scaled;
    always_ff @(posedge clk_sys) begin
        centred <= $signed({1'b0, dac_out}) - 9'sd128;
        product <= centred * $signed({1'b0, gain2}) * 20'sd14;
        scaled  <= product[15:0];
    end

    // DC tracker with 8 fraction bits: dc += (x - dc) / 256 at about 48 kHz
    // (clk_sys / 1700), a corner near 30 Hz.
    logic [10:0] hp_div = 11'd0;
    logic signed [23:0] dc = 24'sd0;
    logic signed [16:0] hp;
    wire  signed [23:0] x_fix = $signed({scaled, 8'd0});
    always_ff @(posedge clk_sys) begin
        if (!present) begin
            dc     <= 24'sd0;
            hp_div <= 11'd0;
        end else if (hp_div == 11'd1699) begin
            hp_div <= 11'd0;
            dc     <= dc + ((x_fix - dc) >>> 8);
        end else begin
            hp_div <= hp_div + 11'd1;
        end
        hp <= $signed({scaled[15], scaled}) - $signed({dc[23], dc[23:8]});
        if (!present)
            audio <= 16'sd0;
        else if (hp > 17'sd32767)
            audio <= 16'sd32767;
        else if (hp < -17'sd32768)
            audio <= -16'sd32768;
        else
            audio <= hp[15:0];
    end

endmodule
