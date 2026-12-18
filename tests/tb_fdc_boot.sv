// Stock 5 MHz clock enables. Model Rev H's shared RAM writes and observe
// FDIR at the VIA input. No substitutes for the 6504, P6A or shift register.
// Both Twiggy drives are present; the disk goes in the lower one unless
// upper is set.
module tb_fdc_boot(
    input bit clk, reset, mount, bus, twiggy, upper,
    input [9:0] addr,
    input [7:0] data,
    output dtack_n, pb4, ready, rd, wr,
    output [31:0] lba,
    input ack, bwr,
    input [7:0] idx,
    input [15:0] word_in,
    output [15:0] word_out,
    output [7:0] ram,
    output [15:0] ma
);
    wire [3:0] ph;
    wire hds, dr0, dr1, mt0, mt1, wrd, wrq;
    wire lo_rda, lo_sns, lo_rd, lo_wr, up_rda, up_sns, up_rd, up_wr;
    wire [31:0] lo_lba, up_lba;
    wire [15:0] lo_din, up_din;
    wire rda = lo_rda & up_rda, sns = lo_sns | up_sns;
    reg [1:0] dot = 0;
    reg [2:0] c = 0;
    always @(posedge clk) begin
        dot <= dot + 1'b1;
        c <= c == 4 ? 0 : c + 1'b1;
    end

    IO_board io(
        .clk_sys(clk), .dotck_en(dot == 0), .c16m_en(c == 0), ._RESET_SYSTEM(!reset),
        .IO_ROM_SEL(twiggy), .io_override(1'b0), .spoof_88(1'b0),
        ._AS(!bus), ._INTIO(!bus), .A({2'b0,addr}), .READ(1'b0),
        .BD_in({8'b0,data}), ._DTACK_out(dtack_n),
        .PH(ph), .HDS(hds), ._DR0(dr0), ._DR1(dr1), .MT0(mt0), .MT1(mt1),
        .WRD(wrd), ._WRQ(wrq), .RDA(rda), .SNS(twiggy ? sns : rda));

    wire [63:0] size = twiggy ? 64'd892928 : 64'd419284;
    sony_drive drive(
        .clk_sys(clk), .reset(reset), .twiggy(twiggy), .drive800k(1'b0),
        .PH(ph), .HDS(hds), ._DR0(dr0), ._DR1(dr1), .MT0(mt0), .MT1(mt1),
        .WRD(wrd), ._WRQ(wrq), .rda_serial(lo_rda), .sns(lo_sns),
        .img_mounted(mount && !upper), .img_size(size),
        .img_readonly(1'b0), .sd_rd(lo_rd), .sd_wr(lo_wr), .sd_ack(ack && !upper),
        .sd_buff_wr(bwr && !upper), .sd_buff_addr(idx), .sd_buff_dout(word_in),
        .sd_buff_din(lo_din), .sd_lba(lo_lba));

    sony_drive #(.UPPER(1)) upper_drive(
        .clk_sys(clk), .reset(reset), .twiggy(twiggy), .drive800k(1'b0),
        .PH(ph), .HDS(hds), ._DR0(dr0), ._DR1(dr1), .MT0(mt0), .MT1(mt1),
        .WRD(wrd), ._WRQ(wrq), .rda_serial(up_rda), .sns(up_sns),
        .img_mounted(mount && upper), .img_size(size),
        .img_readonly(1'b0), .sd_rd(up_rd), .sd_wr(up_wr), .sd_ack(ack && upper),
        .sd_buff_wr(bwr && upper), .sd_buff_addr(idx), .sd_buff_dout(word_in),
        .sd_buff_din(up_din), .sd_lba(up_lba));

    assign rd = lo_rd | up_rd;
    assign wr = lo_wr | up_wr;
    assign lba = upper ? up_lba : lo_lba;
    assign word_out = upper ? up_din : lo_din;
    assign ram = {io.high_FDC_RAM.RAM_array[addr], io.low_FDC_RAM.RAM_array[addr]};
    assign pb4 = io.port_b_in_KBD_VIA[4];
    assign ready = io.DISK_DIAG_sync;
    assign ma = io.MA;
endmodule
