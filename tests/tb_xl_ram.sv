// From the repository root, run with and without -DSIMULATION:
// iverilog -g2012 -DSIMULATION -s tb_xl_ram -o /tmp/xl.vvp tests/tb_xl_ram.sv rtl/lisa_page_latch.sv rtl/mem_board_2mb.sv rtl/parity_generator_LS280.sv rtl/SDRAM_Controller_Flat.sv
// vvp /tmp/xl.vvp
`timescale 1ns/1ps
module tb_xl_ram;
    reg clk = 0, reset_n = 1, val_n = 1, video = 0, owner = 1;
    always #5 clk = !clk;
    reg [7:0] data;
    reg [1:0] cpu;
    wire [5:0] page;
    wire led, bank;
    lisa_page_latch latch(
        .clk(clk), .dotck_en(1'b1), .reset_n(reset_n), .val_n(val_n),
        .video_cycle(video), .cpu_owner(owner), .cpu_high(cpu),
        .data(data), .page(page), .led(led), .bank(bank)
    );

    reg [2:0] size;
    reg [3:0] high_addr;
    reg [7:0] ra;
    reg ras = 1, cas = 1, reading = 1, good = 1;
    reg [15:0] word_in;
    wire [15:0] word_out;
    wire [20:0] addr;
    wire gated_ras, gated_cas, fault;
    mem_board_2mb board(
        .clk_sys(clk), .dotck_en(1'b1), .RAM_SEL(size), .A21(bank),
        .A20(high_addr[3]), .A19(high_addr[2]), .A18(high_addr[1]),
        .A17(high_addr[0]), .A16(1'b0), .RA(ra), .A_SRAM(addr),
        ._RAS(ras), ._CAS(cas), .MREAD(reading), ._UDS(1'b0), ._LDS(1'b0),
        .MD_IN(word_in), .MD_OUT(word_out), .DIN_SRAM(16'b0),
        ._HDER_in(good), .HDER_OE(fault), ._SFER_in(1'b1),
        ._RAS_SDRAM_out(gated_ras), ._CAS_SDRAM_out(gated_cas)
    );

    // Identical low addresses in both banks. In hardware mode check the
    // controller interface, in simulation also verify stored data.
    task automatic access_word(input [1:0] upper, input rd, bad, input [15:0] value);
        begin
            cpu = upper;
            reading = rd;
            good = rd || !bad;
            word_in = value;
            ra = 8'h5a;
            repeat (2) @(negedge clk);
            ras = 0;
            repeat (2) @(negedge clk);
            ra = 8'h23;
            repeat (2) @(negedge clk);
            cas = 0;
            repeat (4) @(negedge clk);
            #1;
            if (addr !== {|upper, 4'hf, 16'h5a23}) $fatal(1,"Wrong word address");
            if (rd && fault !== bad) $fatal(1,"Parity alias");
`ifdef SIMULATION
            if (rd && word_out !== value) $fatal(1,"Data alias %h vs %h",word_out,value);
`endif
            ras = 1;
            cas = 1;
            repeat (2) @(negedge clk);
        end
    endtask

    integer i, j, limit, block_number;
    initial begin
        #1 reset_n = 0;
        video = 1;
        #1;
        if ({led,bank,page} !== 8'h00) $fatal(1,"Reset");
        @(negedge clk);
        reset_n = 1;
        for (i=0; i<256; i++) begin
            cpu = i[1:0];
            data = i;
            val_n = 0;
            @(negedge clk);
            data = ~data;
            @(negedge clk);
            if ({led,bank,page} !== i[7:0]) $fatal(1,"Video latch %h",i);
            val_n = 1;
            @(negedge clk);
        end
        video = 0;
        owner = 0;
        #1;
        if (bank !== 0 || led !== 1'bz) $fatal(1,"DMA");
        owner = 1;
        for (i=0; i<6; i++) begin
            size = i;
            limit = i<4 ? (i+1)*4 : (i==4 ? 31 : 32);
            for (j=0; j<64; j++) begin
                {cpu,high_addr} = j[5:0];
                ras = 0;
                cas = 0;
                #1;
                if (bank !== (j>=16)) $fatal(1,"CPU bank");
                if (addr[20] !== (i>=4 && j>=16)) $fatal(1,"Physical bank");
                block_number = j%16 + (i>=4 && j>=16 ? 16 : 0);
                if ({gated_ras,gated_cas} !== {2{block_number>=limit}})
                    $fatal(1,"Size %d block %h",i,j);
                ras = 1;
                cas = 1;
                #1;
            end
        end
        @(negedge clk);
        access_word(1,1,0,16'h0000);
        access_word(0,0,1,16'habcd);
        access_word(1,0,0,16'h1234);
        access_word(0,1,1,16'habcd);
        access_word(2,1,0,16'h1234);
        access_word(3,1,0,16'h1234);
        access_word(0,0,0,16'h8765);
        access_word(0,1,0,16'h8765);
        $display("PASS: video latch, CPU/DMA, all six sizes, bank isolation and parity");
        $finish;
    end
endmodule
