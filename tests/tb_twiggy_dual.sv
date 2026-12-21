`timescale 1ns/1ps

// Upper (DR0, MT0, slot 2) and lower (DR1, MT1, slot 1) Twiggy drives on one
// shared FDC boundary, combined as in Apple-Lisa.sv.
// iverilog -g2012 -DSIMULATION -s tb_twiggy_dual -o local/twiggy_dual.vvp \
//   tests/tb_twiggy_dual.sv rtl/sony_drive.sv rtl/sony_gcr_encoder.sv
// timeout 60s vvp local/twiggy_dual.vvp
module tb_twiggy_dual;
    reg clk = 0;
    always #5 clk = !clk;
    reg reset = 1, twiggy = 1;
    reg [3:0] ph = 3;
    reg hds = 1, dr0n = 1, dr1n = 0, mt0 = 0, mt1 = 1;
    reg [63:0] size = 0;
    reg readonly = 0;
    reg [1:0] mount = 0;               // [0] lower, [1] upper
    wire lo_rda, lo_sns, up_rda, up_sns;
    wire rda = lo_rda & up_rda;
    wire sns = lo_sns | up_sns;
    wire lo_present, up_present;

    // One SD server per slot; the buff_addr/dout/wr bus is shared, as in hps_io.
    wire [31:0] lba [2];
    wire [1:0]  rd, wr;
    reg  [1:0]  ack = 0;
    reg  [7:0]  addr = 0;
    reg  [15:0] data_out = 0;
    reg         buff_wr = 0;
    wire [15:0] data_in [2];
    reg  [7:0]  image [2][0:892927];
    integer reads [2], writes [2];

    sony_drive lower_i (
        .clk_sys(clk), .reset(reset), .twiggy(twiggy), .eject_button(1'b0), .sns(lo_sns), .drive800k(1'b0),
        .PH(ph), .HDS(hds), .MT0(mt0), .MT1(mt1), ._DR0(dr0n), ._DR1(dr1n),
        .WRD(1'b0), ._WRQ(1'b1), .rda_serial(lo_rda),
        .img_mounted(mount[0]), .img_size(size), .img_readonly(readonly),
        .disk_present(lo_present), .sd_lba(lba[0]), .sd_rd(rd[0]), .sd_wr(wr[0]),
        .sd_ack(ack[0]), .sd_buff_addr(addr), .sd_buff_dout(data_out),
        .sd_buff_din(data_in[0]), .sd_buff_wr(buff_wr)
    );
    sony_drive #(.UPPER(1)) upper_i (
        .clk_sys(clk), .reset(reset), .twiggy(twiggy), .eject_button(1'b0), .sns(up_sns), .drive800k(1'b0),
        .PH(ph), .HDS(hds), .MT0(mt0), .MT1(mt1), ._DR0(dr0n), ._DR1(dr1n),
        .WRD(1'b0), ._WRQ(1'b1), .rda_serial(up_rda),
        .img_mounted(mount[1]), .img_size(size), .img_readonly(readonly),
        .disk_present(up_present), .sd_lba(lba[1]), .sd_rd(rd[1]), .sd_wr(wr[1]),
        .sd_ack(ack[1]), .sd_buff_addr(addr), .sd_buff_dout(data_out),
        .sd_buff_din(data_in[1]), .sd_buff_wr(buff_wr)
    );

    // hps_io serves one slot at a time.
    integer s, i, block_base;
    always begin
        @(negedge clk);
        for (s = 0; s < 2; s = s + 1) if (rd[s] || wr[s]) begin
            if (rd[s] && wr[s]) $fatal(1, "slot %0d read and write", s);
            block_base = lba[s] << 9;
            ack[s] = 1;
            if (rd[s]) begin
                reads[s] = reads[s] + 1;
                for (i = 0; i < 256; i = i + 1) begin
                    addr = i;
                    data_out = {image[s][block_base+2*i+1], image[s][block_base+2*i]};
                    buff_wr = 1;
                    @(negedge clk);
                end
            end else begin
                writes[s] = writes[s] + 1;
                for (i = 0; i < 256; i = i + 1) begin
                    addr = i;
                    @(negedge clk);
                    {image[s][block_base+2*i+1], image[s][block_base+2*i]} = data_in[s];
                end
            end
            ack[s] = 0;
            buff_wr = 0;
        end
    end

    task automatic insert(input integer slot, input integer bytes, input bit wp);
        size = bytes;
        readonly = wp;
        mount[slot] = 1;
        @(negedge clk);
        mount = 0;
        @(negedge clk);
    endtask

    // 0 = lower (DR1 low), 1 = upper (DR0 low), 2 = none
    task automatic select(input integer d);
        dr0n = d != 1;
        dr1n = d != 0;
        @(negedge clk);
    endtask

    task automatic step(input bit forward_step);
        ph = forward_step ? {ph[2:0],ph[3]} : {ph[0],ph[3:1]};
        @(negedge clk);
    endtask

    // The cached track must come from the drive's own image.
    `define CHECK_TRACK(d, slot, msg) \
        wait (d.cache_hit && !d.stream_reset); \
        @(negedge clk); \
        for (j = 0; j < d.spt*256; j++) begin \
            offset = 84 + 512*d.cached_sector_base + 2*j; \
            if (d.trackbuf[j] !== {image[slot][offset+1], image[slot][offset]}) \
                $fatal(1, "%s data %0d", msg, offset); \
        end

    integer j, offset, base;
    initial begin
        reads[0] = 0; reads[1] = 0; writes[0] = 0; writes[1] = 0;
        for (j = 0; j < 892928; j++) begin
            image[0][j] = j ^ (j >> 8);
            image[1][j] = ~(j ^ (j >> 9)) + 8'h5a;
        end
        repeat (4) @(negedge clk);
        reset = 0;

        // Upper only: boot-from-Apple+1 case. PH0=1, HDS=1 reads disk-in-place.
        insert(1, 892928, 1);
        if (!up_present || lo_present) $fatal(1, "upper mount reached lower");
        select(1);
        if (!sns || !upper_i.sel || lower_i.sel) $fatal(1, "upper select/sense");
        select(0);
        if (sns) $fatal(1, "empty lower reports a disk");
        select(2);
        if (sns || !rda) $fatal(1, "deselected lines not idle");

        // Upper motor follows MT0, not MT1.
        select(1);
        mt0 = 0; mt1 = 1;
        @(negedge clk);
        if (upper_i.active) $fatal(1, "upper spins on MT1");
        mt0 = 1; mt1 = 0;
        @(negedge clk);
        if (!upper_i.active) $fatal(1, "upper ignores MT0");
        if (lower_i.active) $fatal(1, "lower spins on MT0");
        `CHECK_TRACK(upper_i, 1, "upper")

        // Both mounted; each reads its own image.
        insert(0, 892928, 0);
        if (!lo_present || !up_present) $fatal(1, "both present");
        select(0);
        mt0 = 0; mt1 = 1;
        `CHECK_TRACK(lower_i, 0, "lower")

        // Seeking the upper leaves the lower carriage where it was.
        select(1);
        repeat (40) step(1);
        if (lower_i.carriage.position !== 16 || upper_i.carriage.position !== 56)
            $fatal(1, "carriages not independent %0d %0d",
                   lower_i.carriage.position, upper_i.carriage.position);
        `CHECK_TRACK(upper_i, 1, "upper seek")

        // Lower writeback reaches slot 1 only.
        select(0);
        `CHECK_TRACK(lower_i, 0, "lower again")
        base = lower_i.cached_sector_base;
        lower_i.trackbuf[21*256] = 16'h1234;
        lower_i.wr_dirty = 22'h200000;
        wait (!lower_i.wr_dirty);
        @(negedge clk);
        if (writes[1] || !writes[0] || image[0][84+512*(base+21)] !== 8'h34)
            $fatal(1, "writeback slot %0d/%0d", writes[0], writes[1]);

        // Guest eject of the upper leaves the lower mounted.
        select(1);
        while (upper_present_check()) step(1);
        if (!lo_present) $fatal(1, "upper eject dropped lower");
        select(2);
        ph = 3;                        // PH0 high: sense shows disk-in-place
        select(0);
        if (!sns) $fatal(1, "lower lost disk-in-place");

        // A8/Sony mode: the upper drive never answers.
        twiggy = 0;
        select(1);
        if (upper_i.sel || up_sns || !up_rda) $fatal(1, "upper active in Sony mode");

        $display("PASS dual Twiggy: select, sense, motor, own images, seek, writeback, eject, Sony isolation");
        $finish;
    end

    function automatic bit upper_present_check;
        upper_present_check = up_present && upper_i.carriage.position < 440;
    endfunction

    initial #20000000 $fatal(1, "timeout");
endmodule
