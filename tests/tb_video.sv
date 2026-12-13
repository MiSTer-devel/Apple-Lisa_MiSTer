// From the repository root:
// iverilog -g2012 -s tb_video -o /tmp/video.vvp tests/tb_video.sv rtl/clock_divider.v rtl/sdram_lisa.sv
// vvp /tmp/video.vvp
`timescale 1ns/1ps
module tb_video;
    reg clk = 0;
    always #5 clk = ~clk;
    reg [1:0] speed;
    wire dot;
    clock_divider divider(.clk_sys(clk), .speed_sel(speed), .dotck_en(dot));

    reg ras = 1, cas = 1;
    wire [15:0] dq, data;
    reg [15:0] word_id = 0;
    wire nr, nc, nw;
    sdram_lisa dut(
        .clk(clk), .init(1'b0), .dotck_en(dot), .ras_n(ras), .cas_n(cas),
        .addr({4'b0,word_id}), .we(1'b0), .wrl(1'b0), .wrh(1'b0), .din(16'b0),
        .rd_dly(2'b0), .SDRAM_DQ(dq), .dout(data),
        .SDRAM_nRAS(nr), .SDRAM_nCAS(nc), .SDRAM_nWE(nw)
    );

    // Tag each read with its slot's ID. SDRAM sees commands on the
    // opposite edge and returns one word two SDRAM clocks later.
    reg [2:0] reads = 0;
    reg [15:0] payload;
    integer refreshes = 0;
    always @(negedge clk) begin
        reads <= {reads[1:0], {nr,nc,nw} == 3'b101};
        if ({nr,nc,nw} == 3'b101) payload <= word_id;
        if ({nr,nc,nw} == 3'b001) refreshes = refreshes + 1;
    end
    assign dq = reads[2] ? payload : 16'bz;

    integer i, j, errors, start_count;
    reg [3:0] phase;
    initial begin
        for (j=0; j<3; j=j+1) begin
            speed = j;
            repeat (520) @(posedge clk);
            start_count = refreshes;
            errors = 0;
            phase = 0;
            // Mirror CPU_board's T0/T2/T5/T6 strobes. Use every fifth
            // CPU slot and every video slot, sampling before T7 updates.
            for (i=0; i<4096; i=i+1) begin
                repeat (16) begin
                    @(posedge clk);
                    while (!dot) @(posedge clk);
                    case (phase[2:0])
                        0: if (phase[3] || i%5 == 0) begin
                            ras <= 0;
                            word_id <= word_id + 1;
                        end
                        2: if (!ras) cas <= 0;
                        5: ras <= 1;
                        6: cas <= 1;
                        7: if (phase[3] && data !== word_id) errors = errors + 1;
                    endcase
                    phase = phase + 1;
                end
            end
            $display("%0dx stale=%0d refreshes=%0d owed=%0d",
                     j+1, errors, refreshes-start_count, dut.rfs_pending);
            if (errors || refreshes == start_count || dut.rfs_pending > 1)
                $fatal(1, "Missed video deadline or refresh starvation");
        end
        $finish;
    end
    initial #6000000 $fatal(1, "Simulation deadline");
endmodule

// Vendor clock-output primitive. The test uses the falling edge of clk.
module altddio_out #(parameter extend_oe_disable="", intended_device_family="",
    invert_output="", lpm_hint="", lpm_type="", oe_reg="", power_up_high="", width=1)
    (input datain_h, datain_l, outclock, aclr, aset, oe, outclocken, sclr, sset, output dataout);
    assign dataout = ~outclock;
endmodule
