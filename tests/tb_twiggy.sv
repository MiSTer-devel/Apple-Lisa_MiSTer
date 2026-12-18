`timescale 1ns/1ps

// iverilog -g2012 -DSIMULATION -s tb_twiggy -o local/twiggy.vvp \
//   tests/tb_twiggy.sv rtl/sony_drive.sv rtl/sony_gcr_encoder.sv
// Optional +image=path/to/padded.dc42 (read into memory only)
// timeout 30s vvp local/twiggy.vvp
module tb_twiggy;
    reg [3:0] ph = 3;
    reg hds = 1, lower = 1;
    wire rda, sns;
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
    reg [7:0] image [0:892927];
    integer reads = 0, writes = 0, block_base, i;
    sony_drive dut (
        .clk_sys(clk), .reset(reset), .twiggy(1'b1), .eject_button(1'b0), .sns(sns), .drive800k(1'b0), .PH(ph), .HDS(hds),
        .MT0(1'b0), .MT1(1'b1), ._DR0(lower), ._DR1(!lower),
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


    task automatic insert(input integer bytes, input bit wp);
        size = bytes;
        readonly = wp;
        mount = 1;
        @(negedge clk);
        mount = 0;
        @(negedge clk);
    endtask

    task automatic step(input bit forward_step);
        ph = forward_step ? {ph[2:0],ph[3]} : {ph[0],ph[3:1]};
        @(negedge clk);
    endtask

    integer fd, t, side, base, n, j, offset, sector, expected;
    string filename;
    initial begin
        if ($value$plusargs("image=%s",filename)) begin
            fd = $fopen(filename,"rb");
            if (!fd || $fread(image,fd) != 892928) $fatal(1,"image size");
            $fclose(fd);
        end else begin
            for (j=0; j<892928; j++) image[j] = j ^ (j>>8) ^ (j>>16);
        end
        repeat (4) @(negedge clk);
        reset = 0;
        insert(838484,0);
        if (present || rd) $fatal(1,"Sony image in Twiggy");
        insert(892928,1);
        if (!present || !sns) $fatal(1,"disk in place");
        lower = 0;
        @(negedge clk);
        if (sns || !rda) $fatal(1,"upper should be empty");
        lower = 1;
        @(negedge clk);
        repeat (4) step(0);
        hds = 0;
        @(negedge clk);
        if (!sns || dut.on_disk) $fatal(1,"CAL");
        repeat (4) step(1);
        if (sns) $fatal(1,"CAL release");
        ph = 0;
        @(negedge clk);
        if (!sns) $fatal(1,"protect");
        ph = 3;
        @(negedge clk);
        repeat (360) step(1);
        base = 0;
        for (side=0; side<2; side++) begin
            hds = side;
            for (t=0; t<46; t++) begin
                if (t) repeat (8) step(side);
                @(negedge clk);
                if (dut.driveTrack !== t) $fatal(1,"carriage %d/%d",side,t);
                wait (dut.cache_hit && !dut.stream_reset);
                @(negedge clk);
                n = 22-(t>=4)-(t>=11)-(t>=17)-(t>=23)-(t>=29)-(t>=35)-(t>=42);
                if (dut.cached_sector_base !== base || dut.spt !== n ||
                    dut.enc.track_hi !== side || dut.enc.format !== 1 || dut.wr_buffer_ready)
                    $fatal(1,"geometry %d/%d",side,t);
                for (j=0; j<n*256; j++) begin
                    offset = 84+512*base+2*j;
                    if (dut.trackbuf[j] !== {image[offset+1],image[offset]}) $fatal(1,"data %d",offset);
                end
                for (j=0; j<n*6; j++) begin
                    offset = 871508+12*base+2*j;
                    if (dut.trackbuf[5632+j] !== {image[offset+1],image[offset]}) $fatal(1,"tag %d",offset);
                end
                if (side && (t==0 || t==4 || t==11 || t==17 || t==23 || t==29 || t==35 || t==42)) begin
                    force dut.enc_ready = 1;
                    for (sector=0; sector<=n; sector++) begin
                        wait (dut.enc.state == dut.enc.STATE_ADDR && dut.enc.count == 7);
                        @(negedge clk);
                        expected = sector==n ? 0 : sector/2 + (sector%2)*((n+1)/2);
                        if (dut.enc_sector !== expected || dut.enc.sony_addr_in !== (t^expected^side^1))
                            $fatal(1,"address %d/%d",t,sector);
                        @(negedge clk);
                    end
                    release dut.enc_ready;
                end
                base = base+n;
            end
        end
        if (base != 1702 || writes) $fatal(1,"sector total or protected write");
        hds = 0;
        insert(892928,0);
        wait (dut.cache_hit);
        @(negedge clk);
        dut.trackbuf[21*256] = 16'h1234;
        dut.trackbuf[5632+21*6] = 16'h5678;
        dut.wr_dirty = 22'h200000;
        wait (!dut.wr_dirty);
        if (writes != 3 || image[84+21*512] !== 8'h34 || image[871508+21*12] !== 8'h78)
            $fatal(1,"sector 21 writeback");
        @(negedge clk);
        repeat (56) step(1);
        @(negedge clk);
        if (present) $fatal(1,"guest eject at %d",dut.carriage.position);
        insert(891932,1);
        if (!present || !dut.image_tags) $fatal(1,"unpadded DC42");
        insert(871508,1);
        if (!present || dut.image_tags || !dut.image_dc42) $fatal(1,"tagless DC42");
        insert(871424,1);
        if (!present || dut.image_dc42) $fatal(1,"raw");
        insert(0,0);
        if (present) $fatal(1,"unmount");
        $display("PASS Twiggy 1702 sectors, tags, interleave, sense, seek, writeback and eject");
        $finish;
    end
    initial #15000000 $fatal(1,"timeout track %d side %d",t,side);
endmodule
