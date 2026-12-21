`timescale 1ns/1ps
// iverilog -g2012 -s tb_twiggy_rom -o local/twiggy-rom.vvp \
//   tests/tb_twiggy_rom.sv rtl/6502.v rtl/ALU.v rtl/sony_gcr_encoder.sv
// vvp local/twiggy-rom.vvp
//
// Run ROM 40's address reader against bytes from the actual encoder.
// The byte handshake replaces P6A and the shift register for this test.
module tb_twiggy_rom;
    reg clk = 0, reset = 1, side = 0, ready = 0;
    always #5 clk = !clk;
    wire [15:0] addr;
    wire [7:0] dout, encoded;
    wire [4:0] sector;
    wire we;
    reg [7:0] din;
    reg [7:0] rom [0:4095];
    reg [7:0] ram [0:1023];
    reg [7:0] header [0:9];
    integer pos;
    cpu fdc(.clk(clk), .phi(!ready), .reset(reset), .AB(addr), .DI(din),
            .DO(dout), .WE(we), .IRQ(1'b0), .NMI(1'b0), .RDY(1'b1));
    sony_gcr_encoder enc(.clk(clk), .rst(reset), .ready(ready), .side(side),
        .sides(1'b0), .twiggy(1'b1), .spt(5'd22), .track(7'd3),
        .timing(1'b0), .header(24'd0), .rev_cells_target(18'd0), .sync_cells(4'd11),
        .o_sector(sector), .o_srcoff(), .idata(8'd0), .odata(encoded), .o_sync());

    always @(posedge clk) begin
        if (addr == 16'hfffc) din <= 0;
        else if (addr == 16'hfffd) din <= 2;
        else if (addr[12]) din <= rom[addr[11:0]];
        else if (addr == 16'h040e) begin
            din <= header[pos];
            pos <= pos+1;
        end else din <= ram[addr[9:0]];
        if (we && addr < 1024) ram[addr[9:0]] <= dout;
    end

    initial begin
        $readmemh("rtl/IOROM_40.mem",rom);
        // LDX #$cf / TXS / JSR $1272 / JMP $0206
        {ram['h200],ram['h201],ram['h202]} = 24'ha2cf9a;
        {ram['h203],ram['h204],ram['h205]} = 24'h207212;
        {ram['h206],ram['h207],ram['h208]} = 24'h4c0602;
        for (integer i=0; i<2; i++) begin
            side = i;
            reset = 1;
            repeat (5) @(negedge clk);
            reset = 0;
            ready = 1;
            wait (enc.state == enc.STATE_ADDR && sector == 21);
            for (integer j=0; j<10; j++) begin
                @(negedge clk);
                header[j] = encoded;
            end
            ready = 0;
            reset = 1;
            repeat (5) @(negedge clk);
            pos = 0;
            ram['h35] = 3;
            ram['h34] = 21;
            ram['h09] = 0;
            reset = 0;
            wait (addr == 'h206 && pos == 10);
            if (ram['h09] !== 1 || ram['h22] !== side || ram['h23] !== 21 || ram['h24] !== 3)
                $fatal(1,"ROM 40 rejected address");
        end
        $display("PASS ROM 40 decoded Twiggy sector 21 on both sides");
        $finish;
    end
    initial #1000000 $fatal(1,"timeout %h pos %d",addr,pos);
endmodule
