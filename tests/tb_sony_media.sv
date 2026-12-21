`timescale 1ns/1ps

// iverilog -g2012 -DSIMULATION -s tb_sony_media -o local/media.vvp \
//   tests/tb_sony_media.sv rtl/sony_drive.sv rtl/sony_gcr_encoder.sv
// timeout 45s vvp local/media.vvp
module tb_sony_media;
    reg [3:0] ph = 6;
    reg hds = 0, upgrade = 0;
    wire rda;
    reg clk = 0;
    always #5 clk = !clk;
    reg reset = 1, mount = 0, readonly = 0;
    reg [63:0] size = 0;
    wire present, rd, wr;
    wire [31:0] lba;
    reg ack = 0, buff_wr = 0;
    reg [7:0] addr = 0;
    reg [15:0] data_out = 0;
    wire [15:0] data_in;
    reg [7:0] image [0:838655];
    integer reads = 0, writes = 0, block_base, i;
    integer checks, before_rd, before_wr;

    sony_drive dut (
        .clk_sys(clk), .reset(reset), .twiggy(1'b0), .eject_button(1'b0), .drive800k(upgrade), .PH(ph), .HDS(hds),
        .MT0(1'b0), .MT1(1'b0), ._DR0(1'b0), ._DR1(1'b1),
        .WRD(1'b0), ._WRQ(1'b1), .rda_serial(rda),
        .img_mounted(mount), .img_size(size), .img_readonly(readonly),
        .disk_present(present), .sd_lba(lba), .sd_rd(rd), .sd_wr(wr),
        .sd_ack(ack), .sd_buff_addr(addr), .sd_buff_dout(data_out),
        .sd_buff_din(data_in), .sd_buff_wr(buff_wr)
    );

    always begin
        @(negedge clk);
        if (rd || wr) begin
            if ((lba << 9) >= size || (rd && wr))
                $fatal(1, "bad SD request for size %0d at block %0d", size, lba);
            block_base = lba << 9;
            ack = 1;
            if (rd) begin
                reads = reads + 1;
                for (i = 0; i < 256; i = i + 1) begin
                    addr = i;
                    data_out = {image[block_base+2*i+1], image[block_base+2*i]};
                    buff_wr = 1;
                    @(negedge clk);
                end
            end else begin
                writes = writes + 1;
                for (i = 0; i < 256; i = i + 1) begin
                    addr = i;
                    @(negedge clk);
                    {image[block_base+2*i+1], image[block_base+2*i]} = data_in;
                end
            end
            ack = 0;
            buff_wr = 0;
        end
    end

    function automatic [7:0] sample(input integer offset, salt);
        sample = ((offset * 71) ^ (offset >> 8) ^ (offset >> 16) ^ salt);
    endfunction

    task automatic mount_image(input integer n, salt, input bit wp);
        integer j;
        begin
            @(negedge clk);
            for (j = 0; j < n; j = j + 1) image[j] = sample(j, salt);
            size = n;
            readonly = wp;
            ph = 6;
            hds = 0;
            mount = 1;
            repeat (3) @(negedge clk);
            mount = 0;
        end
    endtask

    task check_media(input integer n, salt, header, tags, track, sector_start, spt, dirty_sector,
                               input bit wp);
        integer j, data_start, tag_start, data_write_start, tag_write_start;
        reg [6:0] test_track;
        reg [9:0] test_offset;
        begin
            before_rd = reads;
            before_wr = writes;
            test_track = track;
            force dut.sony_track = test_track;
            mount_image(n, salt, wp);
            if (!present || dut.wprot !== wp) $fatal(1, "mount status");
            wait (dut.loaded_track == track && dut.cache_hit);
            @(negedge clk);
            data_start = header + 512 * sector_start;
            tag_start = (n > 800000 ? 819284 : 409684) + 12 * sector_start;
            if (reads - before_rd != spt + (header != 0) +
                (tags ? (tag_start % 512 + spt * 12 + 511) / 512 : 0))
                $fatal(1, "unexpected track reads for size %0d", n);
            for (j = 0; j < spt*256; j = j + 1)
                if (dut.trackbuf[j] !== {sample(data_start+2*j+1, salt), sample(data_start+2*j, salt)})
                    $fatal(1, "bad data word %0d for size %0d", j, n);

            force dut.enc_sector = 4'd0;
            for (j = 0; j < 13; j = j + 1) begin
                test_offset = j;
                force dut.enc_srcoff = test_offset;
                repeat (3) @(negedge clk);
                if (dut.enc_idata !== (j == 12 ? sample(data_start, salt) :
                                      tags ? sample(tag_start+j, salt) : 8'd0))
                    $fatal(1, "bad encoder byte %0d for size %0d", j, n);
            end
            release dut.enc_srcoff;
            release dut.enc_sector;
            if (wp) begin
                if (dut.wr_buffer_ready !== 1'b0 || writes != before_wr)
                    $fatal(1, "protected write");
            end else begin
                // Inject one decoded sector at the cache boundary.
                data_write_start = data_start + 512 * dirty_sector;
                tag_write_start = tag_start + 12 * dirty_sector;
                for (j = 0; j < 256; j = j + 1) dut.trackbuf[256*dirty_sector+j] = 16'ha53c;
                for (j = 0; j < 6; j = j + 1) dut.trackbuf[3072+6*dirty_sector+j] = 16'h6be4;
                before_rd = reads;
                dut.wr_dirty = 12'd1 << dirty_sector;
                wait (dut.wr_dirty == 0);
                repeat (10) @(negedge clk);
                if (reads - before_rd != (header ? 2 + (tags ? 1 + (tag_write_start % 512 > 500) : 0) : 0) ||
                    writes - before_wr != 1 + (header != 0) + (tags ? 1 + (tag_write_start % 512 > 500) : 0))
                    $fatal(1, "wrong writeback block count for size %0d", n);
                for (j = 0; j < n; j = j + 1) begin
                    if (image[j] !== (j >= data_write_start && j < data_write_start+512 ? (j[0] ? 8'ha5 : 8'h3c) :
                                      tags && j >= tag_write_start && j < tag_write_start+12 ? (j[0] ? 8'h6b : 8'he4) :
                                      sample(j, salt)))
                        $fatal(1, "bad image byte %0d after writing size %0d", j, n);
                end
            end
            checks = checks + 1;
            release dut.sony_track;
        end
    endtask

    task check_dirty_seek;
        reg [6:0] test_track;
        begin
            test_track = 79;
            force dut.sony_track = test_track;
            mount_image(409600, 8, 0);
            wait (dut.loaded_track == 79);
            @(negedge clk);
            before_rd = reads;
            before_wr = writes;
            dut.wr_dirty = 12'd1;
            dut.wr_settle = 20'd32;
            test_track = 0;
            force dut.sony_track = test_track;
            wait (writes > before_wr);
            if (lba != 792 || reads != before_rd)
                $fatal(1, "dirty track must write before next track load");
            wait (dut.loaded_track == 0);
            @(negedge clk);
            if (dut.wr_dirty != 0 || writes != before_wr + 1 || reads != before_rd + 12)
                $fatal(1, "dirty seek left pending or duplicate I/O");
            release dut.sony_track;
        end
    endtask

    task automatic select_head(input bit side);
        ph = 4;
        hds = side;
        repeat (2) @(negedge clk);
        ph = 6;
        hds = 0;
        @(negedge clk);
    endtask

    task check_zones(input integer n);
        integer t, side, s, base, sectors, j, pos, expected, seen;
        reg [6:0] test_track;
        begin
            test_track = 0;
            force dut.sony_track = test_track;
            mount_image(n, 13, 0);
            base = 0;
            for (t = 0; t < 80; t++) begin
                sectors = 12 - t/16;
                for (side = 0; side < 2; side++) begin
                    if (t%16 == 0 || t%16 == 15) begin
                        test_track = t;
                        force dut.sony_track = test_track;
                        select_head(side);
                        wait (dut.cache_hit && !dut.stream_reset);
                        @(negedge clk);
                        if (dut.cached_sector_base !== base || dut.spt !== sectors ||
                            dut.enc.track_hi !== (side*32 + t/64) || dut.enc.format !== 34)
                            $fatal(1, "geometry at %d/%d", t, side);
                        for (s = 0; s < sectors; s++) begin
                            pos = (n == 819200 ? 0 : 84) + 512*(base+s);
                            for (j = 0; j < 256; j++)
                                if (dut.trackbuf[s*256+j] !== {image[pos+2*j+1], image[pos+2*j]})
                                    $fatal(1, "data LBA %d", base+s);
                            pos = 819284 + 12*(base+s);
                            if (n == 838484)
                                for (j = 0; j < 6; j++)
                                    if (dut.trackbuf[3072+s*6+j] !== {image[pos+2*j+1], image[pos+2*j]})
                                        $fatal(1, "tag LBA %d", base+s);
                        end
                        // Advance by bytes to check one revolution per zone.
                        if (n == 819200 && side && t%16 == 0) begin
                            force dut.enc_ready = 1;
                            expected = 0;
                            for (seen = 0; seen < sectors; seen++) begin
                                wait (dut.enc.state == dut.enc.STATE_ADDR && dut.enc.count == 7);
                                @(negedge clk);
                                if (dut.enc_sector !== expected ||
                                    dut.enc.sony_addr_in !== ((t%64)^expected^(32+t/64)^34))
                                    $fatal(1, "GCR address %d/%d got %d sum %h", t, expected, dut.enc_sector, dut.enc.sony_addr_in);
                                expected = expected + 2;
                                if (expected >= sectors) expected = 1 - (expected%2);
                                @(negedge clk);
                            end
                            release dut.enc_ready;
                        end
                    end
                    base = base + sectors;
                end
            end
            // Last upper sector must flush before fetching the lower side.
            before_wr = writes;
            dut.trackbuf[2047] = 16'h1357;
            dut.trackbuf[3119] = 16'h2468;
            dut.wr_dirty = 12'h080;
            dut.wr_settle = 32;
            select_head(0);
            if (dut.wr_buffer_ready || !dut.stream_reset) $fatal(1, "stale upper side");
            wait (writes > before_wr);
            if (lba != 1599) $fatal(1, "wrong dirty head LBA");
            wait (dut.cache_hit);
            @(negedge clk);
            pos = n == 819200 ? 819200 : 819284;
            if ({image[pos-1],image[pos-2]} !== 16'h1357 ||
                (n == 838484 && {image[n-1],image[n-2]} !== 16'h2468))
                $fatal(1, "upper writeback");
            release dut.sony_track;
        end
    endtask

    initial begin
        checks = 0;
        repeat (3) @(negedge clk);
        reset = 0;
        upgrade = 1;
        repeat (2) @(negedge clk);
        if (rda !== 0) $fatal(1, "live mechanism change");
        check_media(419284, 7, 84, 1, 0, 0, 12, 0, 0);
        check_media(409600, 6,  0, 0, 0, 0, 12, 0, 0);
        check_media(409684, 5, 84, 0, 0, 0, 12, 0, 0);
        check_media(409600, 4,  0, 0, 79, 792, 8, 0, 0);
        check_media(419284, 3, 84, 1, 79, 792, 8, 0, 1);
        check_media(419284, 2, 84, 1, 25, 291, 11, 0, 0); // tag starts at byte 504
        check_media(419284, 1, 84, 1, 21, 247, 11, 1, 0); // tag fits exactly at byte 500
        check_media(419284, 9, 84, 1, 79, 792, 8, 7, 0);  // last sector
        check_dirty_seek();
        before_rd = reads;
        mount_image(819200, 0, 0);
        if (present) $fatal(1, "mounted an 800K image");
        mount_image(0, 0, 0);
        if (present || reads != before_rd) $fatal(1, "unmount or unsupported image requested reads");
        reset = 1;
        repeat (3) @(negedge clk);
        reset = 0;
        if (rda !== 1 || present) $fatal(1, "SIDES before insertion");
        check_media(409600, 10, 0, 0, 0, 0, 12, 0, 0);
        if (rda !== 1 || dut.enc.format !== 2) $fatal(1, "400K in 800K drive");
        check_media(819284, 11, 84, 0, 0, 0, 12, 0, 0);
        check_media(838484, 12, 84, 1, 1, 24, 12, 11, 0);
        check_media(838484, 13, 84, 1, 79, 1584, 8, 0, 1);
        // Reverse a head change while the upper track is still loading.
        // No partial buffer may be exposed under the old cache key.
        select_head(1);
        wait (ack);
        select_head(0);
        if (dut.cache_hit || !dut.stream_reset) $fatal(1, "partial cache hit");
        wait (dut.loaded_side && dut.loaded_track == 79);
        if (dut.cache_hit || dut.cached_sector_base !== 1592) $fatal(1, "load key changed");
        wait (dut.cache_hit);
        select_head(1);
        wait (dut.cache_hit);
        if (dut.wr_buffer_ready !== 0 || writes != before_wr) $fatal(1, "protected upper");
        check_zones(819200);
        check_zones(838484);
        // Guest eject leaves the HPS file open for the last dirty sector.
        dut.trackbuf[0] = 16'h1234;
        dut.wr_dirty = 1;
        dut.wr_settle = 20;
        ph = 15;
        repeat (3) @(negedge clk);
        ph = 7;
        repeat (3) @(negedge clk);
        if (present) $fatal(1, "eject");
        wait (dut.wr_dirty == 0);
        if (image[84+1584*512] !== 8'h34) $fatal(1, "dirty eject");
        check_media(819200, 14, 0, 0, 79, 1584, 8, 1, 0);
        mount_image(819201, 0, 0);
        if (present) $fatal(1, "unsupported size");
        $display("PASS: %0d media cases, zones, interleave, dirty seek/head/eject, remount", checks);
        $finish;
    end

    initial begin
        #10000000;
        $fatal(1, "simulation deadline");
    end
endmodule
