// LisaDAC card test: runs the Z80 program that the LisaDAC driver (DRVR 3
// ".Sound", "LisaDAC Startup" v1.0) uploads, through the card's 68000 slot
// interface, and checks ROM discovery, the reset and bus-request paths, the
// sample order and rate, the volume latch and the Lisa interrupt.
//
// T80 is VHDL, so the test uses a Verilog netlist of it made by GHDL. From
// the repo root (WSL on Windows):
//   sh tests/make_t80_netlist.sh
//   cd rtl && iverilog -g2012 -s tb_lisadac -o ../local/lisadac.vvp \
//     ../tests/tb_lisadac.sv lisadac.sv ../local/t80sim/t80se_net.v \
//     ../local/t80sim/t80se_shim.v && vvp -n ../local/lisadac.vvp
// (run from rtl/ so $readmemh finds LisaDAC_ROM.mem; about a minute).
`timescale 1ns/1ps

module tb_lisadac;
    logic clk = 1'b0;
    always #6.135 clk = ~clk;  // 81.5 MHz

    logic        _RESET = 1'b0;
    logic        _SL = 1'b1;
    logic [12:1] A = '0;
    logic        READ = 1'b1;
    logic        _UDS = 1'b1, _LDS = 1'b1;
    logic [15:0] BD_in = '0;
    logic [15:0] BD_out;
    logic        BD_OE, _DTACK, DTACK_OE, _VPA, VPA_OE, _INT;
    logic        _IAK = 1'b1;
    logic signed [15:0] audio;

    lisadac dut (
        .clk_sys(clk), ._RESET(_RESET), .present(1'b1),
        ._SL(_SL), .A(A), .READ(READ), ._UDS(_UDS), ._LDS(_LDS),
        .BD_in(BD_in), .BD_out(BD_out), .BD_OE(BD_OE),
        ._DTACK(_DTACK), .DTACK_OE(DTACK_OE),
        ._IAK(_IAK), ._VPA(_VPA), .VPA_OE(VPA_OE), ._INT(_INT),
        .audio(audio)
    );

    // Z80 program from the driver: 0x00-0x37 main loop, 0x38 RST 38h ISR.
    localparam logic [8*59-1:0] PROG = {
        128'hED5631FF0701B90221B90211B904F31A,
        128'hD300D93E01B728FBB8280447320080D9,
        128'h130D200E4D052006441100041804FB76,
        88'h18DCA7FB30FE18D637ED4D
    };
    function automatic byte unsigned prog(int i);
        return PROG[8 * (58 - i) +: 8];
    endfunction

    localparam logic [55:0] ID = "LisaDAC";
    int errors = 0;
    localparam int NBUF = 370;
    byte unsigned buffer [0:NBUF-1];

    // One 68000 access to the slot. Offsets are bytes within the slot.
    task automatic bus(input int off, input bit rd, input bit uds,
                       input bit lds, input logic [15:0] wd,
                       output logic [15:0] rv);
        int n;
        @(posedge clk);
        A <= off[12:1];
        READ <= rd;
        BD_in <= wd;
        @(posedge clk);
        _SL <= 1'b0;
        _UDS <= ~uds;
        _LDS <= ~lds;
        n = 0;
        while (_DTACK !== 1'b0 && n <= 20000) begin
            @(posedge clk);
            n++;
        end
        if (n > 20000) begin
            $display("FAIL: no DTACK at offset %h", off);
            errors++;
        end
        repeat (2) @(posedge clk);
        rv = BD_out;
        _SL <= 1'b1;
        _UDS <= 1'b1;
        _LDS <= 1'b1;
        repeat (3) @(posedge clk);
    endtask

    // Sample capture: the DAC output after each sample tick.
    localparam int NCAP = 1600;
    byte unsigned cap [0:NCAP-1];
    int ncap = 0;
    longint tick_t [0:NCAP-1];
    int irq_at [0:15];
    int nirq = 0;
    longint now_clk = 0;
    always @(posedge clk) now_clk++;

    always @(posedge clk) begin
        if (dut.tick && !dut.z80_hold && ncap < NCAP) begin
            tick_t[ncap] <= now_clk;
            ncap <= ncap + 1;
        end
    end
    // The output register follows the input while /LDAC is low, so read it
    // just before the next tick.
    always @(posedge clk) begin
        if (dut.tick && !dut.z80_hold && ncap > 0 && ncap <= NCAP)
            cap[ncap-1] <= dut.dac_out;
    end

    // Lisa side of the slot interrupt: acknowledge it like the 68000 would.
    always @(posedge clk) begin
        if (_INT === 1'b0 && _IAK) begin
            if (nirq < 16) irq_at[nirq] = ncap;
            nirq++;
            repeat (20) @(posedge clk);
            _IAK <= 1'b0;
            @(posedge clk);
            if (!(VPA_OE && _VPA === 1'b0)) begin
                $display("FAIL: no VPA during IAK");
                errors++;
            end
            repeat (4) @(posedge clk);
            _IAK <= 1'b1;
            @(posedge clk);
        end
    end

    initial begin
        logic [15:0] rv;
        int base, match;

        repeat (50) @(posedge clk);
        _RESET <= 1'b1;
        repeat (50) @(posedge clk);

        // Driver probe: ROM bytes 10-16 on D7-D0 at slot + $14.
        for (int i = 0; i < 7; i++) begin
            bus(32'h14 + 2 * i, 1, 1, 1, 16'h0, rv);
            if (rv[7:0] !== ID[8 * (6 - i) +: 8]) begin
                $display("FAIL: ROM id byte %0d is %h", i, rv[7:0]);
                errors++;
            end
        end
        if (!dut.z80_hold) begin
            $display("FAIL: low-half access did not hold the Z80");
            errors++;
        end

        // Upload: one byte per word, on D15-D8, from slot + 0.
        for (int i = 0; i < 59; i++)
            bus(2 * i, 0, 1, 0, {prog(i), 8'h00}, rv);
        for (int i = 0; i < 59; i++) begin
            bus(2 * i, 1, 1, 1, 16'h0, rv);
            if (rv[15:8] !== prog(i)) begin
                $display("FAIL: SRAM %h read %h want %h", i, rv[15:8],
                         prog(i));
                errors++;
            end
        end

        // Fill the sound buffer at slot + $1800 (high half: releases the Z80
        // and goes through BUSRQ/BUSACK), then set volume 5 at slot + $1028.
        for (int i = 0; i < NBUF; i++) begin
            buffer[i] = (i * 7 + 3) & 8'hFF;
            bus(32'h1800 + 2 * i, 0, 1, 0, {buffer[i], 8'h00}, rv);
        end
        if (dut.z80_hold) begin
            $display("FAIL: high-half access did not release the Z80");
            errors++;
        end
        bus(32'h1028, 0, 1, 0, 16'h0500, rv);

        wait (ncap >= NCAP);
        repeat (10) @(posedge clk);

        // Rate: 224 CPUCK per sample, CPUCK = clk / 16.
        for (int i = 100; i < 110; i++)
            if (tick_t[i + 1] - tick_t[i] != 224 * 16) begin
                $display("FAIL: tick period %0d clocks",
                         tick_t[i + 1] - tick_t[i]);
                errors++;
            end

        // Order: find a full pass of the buffer and check the next one.
        base = -1;
        for (int s = 0; s < NCAP - 2 * NBUF && base < 0; s++) begin
            match = 1;
            for (int i = 0; i < NBUF && match; i++)
                if (cap[s + i] != buffer[i]) match = 0;
            if (match) base = s;
        end
        if (base < 0) begin
            $display("FAIL: buffer never played in order");
            for (int i = 380; i < 400; i++) $write("%h ", cap[i]);
            $display("");
            errors++;
        end else begin
            match = -1;
            for (int i = 0; i < NBUF; i++)
                if (match < 0 && cap[base + NBUF + i] != buffer[i])
                    match = i;
            if (match >= 0) begin
                $display("FAIL: second pass differs at %0d", match);
                errors++;
            end
            $display("buffer pass starts at sample %0d", base);
        end

        if (dut.volume != 3'd5) begin
            $display("FAIL: volume %0d want 5", dut.volume);
            errors++;
        end

        // One Lisa interrupt per pass, half way through it.
        $display("interrupts %0d at samples %0d %0d %0d", nirq, irq_at[0],
                 irq_at[1], irq_at[2]);
        if (nirq < 3 || irq_at[2] - irq_at[1] != NBUF) begin
            $display("FAIL: interrupt spacing");
            errors++;
        end
        // The Z80 halts after sample 185 of a pass and wakes on the next
        // tick, so the request lands half way through the buffer.
        if (base >= 0 && ((irq_at[2] - base) % NBUF) != 185) begin
            $display("FAIL: interrupt at pass offset %0d",
                     (irq_at[2] - base) % NBUF);
            errors++;
        end
        if (_INT !== 1'b1) begin
            $display("FAIL: interrupt not cleared by IAK");
            errors++;
        end

        if (errors == 0) $display("PASS");
        else $display("FAILED with %0d errors", errors);
        $finish;
    end

    initial begin
        #200ms;
        $display("FAIL: timeout");
        $finish;
    end
endmodule
