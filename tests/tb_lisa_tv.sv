// From rtl/ with Verilator 5.032 (create ../local first):
// env verilator --binary --timing -j 4 -DSIMULATION -DLISA_TV525 -Wno-fatal \
//   -Wno-BLKANDNBLK -Wno-PROCASSWIRE --top-module tb_lisa_tv --Mdir ../local/obj_tv \
//   ../tests/tb_lisa_tv.sv CPU_board.sv fx68k.sv fx68kAlu.sv uaddrPla.sv decoder*.sv \
//   encoder*.sv lisa_page_latch.sv MMU_RAM_2148.sv addressable_latch_LS259.sv \
//   bootrom_2764.sv PROM_6309.sv
// ../local/obj_tv/Vtb_lisa_tv
// Feed address-coded words into the real video ROMs and serial shifter.
module tb_lisa_tv;
    bit clk, xl;
    always #1 clk = !clk;
    bit [1:0] phase;
    always @(posedge clk) phase <= phase + 1'b1;
    wire ce = phase == 0;
    wire vid, de, line_start, frame_start;
    wire [15:0] pattern = dut.vid_addr_counter ^ 16'ha513;
    CPU_board dut(.clk_sys(clk), .dotck_en(ce), .CPU_ROM_SEL(xl),
        ._RSTSW(1'b1), .INVID(1'b0), .MD_IN(pattern), .VID(vid),
        .tv_de(de), .tv_line(line_start), .tv_frame(frame_start));

    integer pixels, width, height, frames;
    reg [15:0] expected;
    initial begin
        force dut._HALTOUT_CPU = 1;
        force dut._RSTOUT_CPU = 1;
        for (int m=0;m<2;m++) begin
            xl = m[0];
            width = xl ? 608 : 720;
            height = xl ? 431 : 364;
            frames = 0;
            repeat (800000) begin
                do @(negedge clk); while (!ce);
                if (frame_start && !(de && line_start)) $fatal(1,"misaligned frame");
                if (frame_start) begin
                    if (frames != 0 && pixels != width*height) $fatal(1,"count %d",pixels);
                    frames++;
                    pixels = 0;
                end
                if (frames != 0) begin
                    if (line_start != (de && pixels%width == 0)) $fatal(1,"line at %d",pixels);
                    if (de) begin
                        expected = 16'(pixels/16) ^ 16'ha513;
                        if (vid !== expected[15-pixels%16]) $fatal(1,"pixel %d",pixels);
                        pixels++;
                    end
                end
            end
            if (frames < 2) $fatal(1,"missing frame");
            $display("PASS %0dx%0d",width,height);
        end
        $finish;
    end
endmodule
