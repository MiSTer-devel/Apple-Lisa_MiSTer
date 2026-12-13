// From the repository root:
// iverilog -g2012 -s tb_video -o /tmp/video.vvp tests/tb_video.sv rtl/clock_divider.v rtl/sdram_lisa.sv rtl/mem_board_2mb.sv rtl/parity_generator_LS280.sv rtl/SDRAM_Controller_Flat.sv
// vvp /tmp/video.vvp
// vvp /tmp/video.vvp +stock
`timescale 1ns/1ps
module tb_video;
    reg clk = 0;
    always #5 clk = ~clk;
    reg [1:0] speed = 0;
    wire dot, speed_4x;
    clock_divider divider(.clk_sys(clk), .speed_sel(speed), .dotck_en(dot), .speed_4x(speed_4x));

    reg ras = 1, cas = 1;
    wire [15:0] dq, data;
    reg [15:0] word_id = 0;
    wire nr, nc, nw;
    wire [20:0] address;
    wire [12:0] pins;
    wire ras_pin, cas_pin;
    wire [15:0] md;
    wire [15:0] next_id = word_id + 1;
    wire we, ml, mh;
    wire [15:0] wd;
    integer i, j, errors, start_count;
    reg [3:0] phase;
    wire is_write = !phase[3] && i[0];
    wire [15:0] pattern = word_id ^ 16'hafe5;
    wire [1:0] masks = (i >> 1) % 3;
    reg stock;
    initial stock = $test$plusargs("stock");
    mem_board_2mb board(
        ._OE_SRAM(we), ._UDS_SRAM(mh), ._LDS_SRAM(ml), .DOUT_SRAM(wd),
        .RA(ras ? next_id[7:0] : word_id[15:8]),
        .A16(1'b0), .A17(1'b0), .A18(1'b0), .A19(1'b0), .A20(1'b0),
        .A21(word_id[0]), .RAM_SEL(stock ? 3'd3 : 3'd5), .clk_sys(clk), .dotck_en(dot),
        ._UDS(masks[1]), ._LDS(masks[0]), ._CAS(cas), ._RAS(ras), .MREAD(!is_write),
        .MD_IN(pattern), .MD_OUT(md), ._HDER_in(1'b1), ._SFER_in(1'b1),
        .A_SRAM(address), .DIN_SRAM(data), ._RAS_SDRAM_out(ras_pin), ._CAS_SDRAM_out(cas_pin)
    );
    sdram_lisa dut(
        .clk(clk), .speed_4x(speed_4x), .init(1'b0), .dotck_en(dot), .ras_n(ras_pin), .cas_n(cas_pin), .SDRAM_A(pins),
        .addr(address), .we(we), .wrl(!ml), .wrh(!mh), .din(wd),
        .rd_dly(2'b0), .SDRAM_DQ(dq), .dout(data),
        .SDRAM_nRAS(nr), .SDRAM_nCAS(nc), .SDRAM_nWE(nw)
    );

    // Tag each read with its slot's ID. SDRAM sees commands on the
    // opposite edge and returns one word two SDRAM clocks later.
    reg [2:0] reads = 0;
    reg [15:0] payload;
    integer refreshes = 0;
    integer writes = 0;
    integer cycle = 0, last_act = -100, last_refresh = -100;
    reg row_open = 0;
    always @(negedge clk) begin
        cycle = cycle + 1;
        if ({nr,nc,nw} == 3'b011) begin
            if (row_open || cycle-last_refresh < 6) $fatal(1, "Early ACTIVATE");
            if (pins !== {(!stock && word_id[0]),4'b0,word_id[7:0]}) $fatal(1, "Bad row");
            last_act = cycle;
            row_open = 1;
        end
        if ({nr,nc} == 2'b10) begin
            if (!row_open || cycle-last_act < 2) $fatal(1, "Early column command");
            if (pins[7:0] !== word_id[15:8]) $fatal(1, "Bad column");
            row_open = 0;
        end
        if ({nr,nc,nw} == 3'b100) begin
            writes = writes + 1;
            if (!is_write || pins[12:11] !== masks || dq !== pattern)
                $fatal(1,"write incorrect");
        end
        reads <= {reads[1:0], {nr,nc,nw} == 3'b101};
        if ({nr,nc,nw} == 3'b101) payload <= word_id;
        if ({nr,nc,nw} == 3'b001) begin
            last_refresh = cycle;
            refreshes = refreshes + 1;
        end
    end
    assign dq = reads[2] ? payload : 16'bz;

    // The final pass changes speed during accesses. A 17-clock period
    // walks through every phase of the divider.
    integer ticks = 0, dots;

    always @(negedge clk) begin
        if (j == 4) begin
            ticks = ticks + 1;
            if (ticks % 17 == 0) speed = speed + 1;
        end else speed = j[1:0];
    end
    initial begin
        for (j=0; j<5; j=j+1) begin
            writes = 0;
            repeat (520) @(posedge clk);
            if (j < 4) begin
                dots = 0;
                repeat (4) begin
                    @(posedge clk);
                    if (dot) dots = dots + 1;
                    if (speed_4x !== (j == 3)) $fatal(1, "Wrong memory speed");
                end
                if (dots != j+1) $fatal(1, "Wrong dot rate");
            end
            start_count = refreshes;
            errors = 0;
            phase = 0;
            // Mirror CPU_board's T0/T2/T5/T6 strobes. Use three of four
            // CPU slots and every video slot, sampling before T7 updates.
            for (i=0; i<4096; i=i+1) begin
                repeat (16) begin
                    @(posedge clk);
                    while (!dot) @(posedge clk);
                    case (phase[2:0])
                        0: if (phase[3] || i%4 != 0) begin
                            ras <= 0;
                            word_id <= word_id + 1;
                        end
                        2: if (!ras) cas <= 0;
                        5: ras <= 1;
                        6: cas <= 1;
                        7: if ((phase[3] || i%4 != 0) && !is_write && md !== word_id) errors = errors + 1;
                    endcase
                    phase <= phase + 1;
                end
            end
            if (j < 4) $write("%0dx", j+1);
            else $write("switching");
            $display(" stale=%0d writes=%0d refreshes=%0d owed=%0d",
                     errors, writes, refreshes-start_count, dut.rfs_pending);
            if (writes != 2048 || errors || refreshes == start_count || dut.rfs_pending > 1)
                $fatal(1, "Missed video deadline or refresh starvation");
        end
        $finish;
    end
    initial #8000000 $fatal(1, "Simulation deadline");
endmodule

// Vendor clock-output primitive. The test uses the falling edge of clk.
module altddio_out #(parameter extend_oe_disable="", intended_device_family="",
    invert_output="", lpm_hint="", lpm_type="", oe_reg="", power_up_high="", width=1)
    (input datain_h, datain_l, outclock, aclr, aset, oe, outclocken, sclr, sset, output dataout);
    assign dataout = ~outclock;
endmodule
