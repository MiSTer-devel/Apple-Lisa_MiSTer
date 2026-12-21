`timescale 1ns/1ps
// iverilog -g2012 -DSIMULATION -s tb_sony_rom -o local/sony-rom.vvp \
//   tests/tb_sony_rom.sv rtl/6502.v rtl/ALU.v rtl/addressable_latch_LS259.sv \
//   rtl/sony_drive.sv rtl/sony_gcr_encoder.sv
// vvp local/sony-rom.vvp
module tb_sony_rom;
    reg clk = 0, reset = 1, upgrade = 0;
    always #5 clk = !clk;
    wire [15:0] addr;
    wire [7:0] dout, latch;
    wire we, rda;
    reg [7:0] din;
    reg [7:0] rom [0:4095];
    reg [7:0] ram [0:1023];
    cpu fdc(.clk(clk), .phi(1'b1), .reset(reset), .AB(addr), .DI(din),
            .DO(dout), .WE(we), .IRQ(1'b0), .NMI(1'b0), .RDY(1'b1));
    addressable_latch_LS259 control(
        .clk(clk), .A(addr[3:1]), .D(addr[0]), ._G(addr[15:4] != 12'h040),
        ._CLR(!reset), .Q(latch));
    sony_drive drive(
        .clk_sys(clk), .reset(reset), .twiggy(1'b0), .eject_button(1'b0), .drive800k(upgrade),
        .PH(latch[3:0]), .HDS(!latch[4]), ._DR0(1'b0), ._DR1(1'b1),
        .MT0(1'b0), .MT1(1'b0), .WRD(1'b0), ._WRQ(1'b1), .rda_serial(rda),
        .img_mounted(1'b0), .img_size(64'd0), .img_readonly(1'b0),
        .sd_ack(1'b0), .sd_buff_addr(8'd0), .sd_buff_dout(16'd0), .sd_buff_wr(1'b0));

    // Substitute a short caller for POST. Model the sense bit in D7
    // directly, bypassing the P6A sequencer and LS323 shift timing.
    always @(posedge clk) begin
        if (addr == 16'hfffc) din <= 0;
        else if (addr == 16'hfffd) din <= 2;
        else if (addr[12]) din <= rom[addr[11:0]];
        else if (addr == 16'h040e) din <= {rda, 7'd0};
        else din <= ram[addr[9:0]];
        if (we && addr < 1024) ram[addr[9:0]] <= dout;
    end

    task automatic probe(input bit ds);
        reset = 1;
        upgrade = ds;
        repeat (5) @(negedge clk);
        reset = 0;
        wait (addr == 16'h206);
        if (ram['h25] !== (ds ? 8'h22 : 8'h02))
            $fatal(1, "unexpected format %h", ram['h25]);
        wait (addr == 16'h20d);
        if (drive.raddr !== 8 || drive.head !== 0) $fatal(1, "lower head");
        wait (addr == 16'h214);
        if (drive.raddr !== 9 || drive.head !== 1) $fatal(1, "upper head");
    endtask

    initial begin
        $readmemh("rtl/IOROM_A8.mem", rom);
        // LDX #$cf / TXS / JSR $1405 (drive probe)
        {ram['h200],ram['h201],ram['h202]} = 24'ha2cf9a;
        {ram['h203],ram['h204],ram['h205]} = 24'h200514;
        // LDA #side / STA $33 / JSR $13cd (select data head)
        {ram['h206],ram['h207],ram['h208],ram['h209]} = 32'ha9008533;
        {ram['h20a],ram['h20b],ram['h20c]} = 24'h20cd13;
        {ram['h20d],ram['h20e],ram['h20f],ram['h210]} = 32'ha9208533;
        {ram['h211],ram['h212],ram['h213]} = 24'h20cd13;
        probe(0);
        probe(1);
        $display("PASS A8 SS+DS drive detection and head selection");
        $finish;
    end
    initial #10000 $fatal(1, "timeout at %h", addr);
endmodule
