// Stock 5 MHz clock enables. Model Rev H's shared RAM writes and observe
// FDIR at the VIA input. No substitutes for the 6504, P6A or shift register.
// Both Twiggy drives are present; the disk goes in the lower one unless
// upper is set.
module tb_fdc_boot(
    input bit clk, reset, mount, bus, twiggy, upper, dtrace, eject,
    input [9:0] addr,
    input [7:0] data,
    output dtack_n, pb4, ready, rd, wr, present,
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
        .WRD(wrd), ._WRQ(wrq), .rda_serial(lo_rda), .sns(lo_sns), .eject_button(eject && !upper),
        .img_mounted(mount && !upper), .img_size(size),
        .img_readonly(1'b0), .sd_rd(lo_rd), .sd_wr(lo_wr), .sd_ack(ack && !upper),
        .sd_buff_wr(bwr && !upper), .sd_buff_addr(idx), .sd_buff_dout(word_in),
        .sd_buff_din(lo_din), .sd_lba(lo_lba));

    sony_drive #(.UPPER(1)) upper_drive(
        .clk_sys(clk), .reset(reset), .twiggy(twiggy), .drive800k(1'b0),
        .PH(ph), .HDS(hds), ._DR0(dr0), ._DR1(dr1), .MT0(mt0), .MT1(mt1),
        .WRD(wrd), ._WRQ(wrq), .rda_serial(up_rda), .sns(up_sns), .eject_button(eject && upper),
        .img_mounted(mount && upper), .img_size(size),
        .img_readonly(1'b0), .sd_rd(up_rd), .sd_wr(up_wr), .sd_ack(ack && upper),
        .sd_buff_wr(bwr && upper), .sd_buff_addr(idx), .sd_buff_dout(word_in),
        .sd_buff_din(up_din), .sd_lba(up_lba));

    // DRIVE_TRACE=1: print the lower drive's head, side and loader state on
    // every change.
    reg [6:0] t_trk; reg t_side, t_hds, t_dirty, t_wrq; reg [6:0] t_lt; reg t_ls; reg [4:0] t_ld;
    always @(posedge clk) if (dtrace) begin
        t_trk <= drive.driveTrack; t_side <= drive.drive_side; t_hds <= hds;
        t_lt <= drive.loaded_track; t_ls <= drive.loaded_side; t_ld <= 5'(drive.ld_state);
        t_dirty <= |drive.wr_dirty; t_wrq <= wrq;
        if (t_trk != drive.driveTrack || t_side != drive.drive_side || t_hds != hds ||
            t_lt != drive.loaded_track || t_ls != drive.loaded_side ||
            t_ld != 5'(drive.ld_state) || t_dirty != |drive.wr_dirty || t_wrq != wrq)
            $display("TRACE trk %0d side %0d hds %0d loaded %0d/%0d ld %0d dirty %0d wrq %0d",
                     drive.driveTrack, drive.drive_side, hds, drive.loaded_track,
                     drive.loaded_side, drive.ld_state, |drive.wr_dirty, wrq);
    end

    // A phase jump of two steps is ambiguous; the mechanism ignores it.
    reg [3:0] t_ph;
    always @(posedge clk) if (dtrace) begin
        t_ph <= ph;
        if (t_ph != ph && drive.carriage.selected)
            $display("PHASE %b -> %b pos %0d known %0d%s", t_ph, ph,
                     drive.carriage.position, drive.carriage.known,
                     (!drive.carriage.phase[2] && drive.carriage.known &&
                      drive.carriage.delta == 2) ? " JUMP2" : "");
    end

    // Timing track (carriage -1): report each header and data field the
    // lower drive keeps there. Only a format writes it.
    reg [4:0] t_tt = 0;
    reg [7:0] t_commits = 0;
    always @(posedge clk) begin
        t_tt <= drive.tt_count;
        t_commits <= drive.wr_commits;
        if (!twiggy && drive.wr_commits != t_commits)
            $display("SONY data track %0d sector %0d dirty %h", drive.driveTrack, drive.wr_sector, drive.wr_dirty);
        if (drive.timing_loaded && drive.tt_count != t_tt && drive.tt_count != 0)
            $display("TIMING header slot %0d sector %0d side %0d format %02x",
                     drive.tt_count - 1, drive.wr_hdr[17:12], drive.wr_hdr[11:6],
                     drive.wr_hdr[5:0]);
        if (drive.timing_loaded && drive.wr_commits != t_commits)
            $display("TIMING data slot %0d", drive.wr_sector);
    end

    assign present = upper ? upper_drive.disk_present : drive.disk_present;
    assign rd = lo_rd | up_rd;
    assign wr = lo_wr | up_wr;
    assign lba = upper ? up_lba : lo_lba;
    assign word_out = upper ? up_din : lo_din;
    assign ram = {io.high_FDC_RAM.RAM_array[addr], io.low_FDC_RAM.RAM_array[addr]};
    assign pb4 = io.port_b_in_KBD_VIA[4];
    assign ready = io.DISK_DIAG_sync;
    assign ma = io.MA;
endmodule
