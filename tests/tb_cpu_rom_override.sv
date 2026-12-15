`timescale 1ns / 1ps
// iverilog -g2012 -s tb_cpu_rom_override -o local/boot-override.vvp \
//   tests/tb_cpu_rom_override.sv rtl/cpu_rom_override.sv sys/hps_io.sv
module tb_cpu_rom_override;
    reg clk = 0, fp = 0, strobe = 0, select_3a = 0;
    reg [15:0] din = 0;
    reg [12:0] cpu_addr = 0;
    always #5 clk = !clk;

    wire [45:0] bus;
    assign bus[35:33] = {fp, 1'b0, strobe};
    assign bus[31:16] = din;
    wire download, wr, loading, enabled;
    wire [15:0] idx, data, cpu_data;
    wire [26:0] addr;
    hps_io #(.CONF_STR("Apple-Lisa;;"), .VDNUM(2), .WIDE(1)) hps (
        .clk_sys(clk), .HPS_BUS(bus), .ioctl_download(download),
        .ioctl_index(idx), .ioctl_wr(wr), .ioctl_addr(addr), .ioctl_dout(data)
    );
    cpu_rom_override dut (
        .clk_sys(clk), .download(download), .index_in(idx), .wr(wr),
        .addr(addr), .data(data), .loading(loading), .select_bank(select_3a), .manual_bank(select_3a), .read_en(1'b1),
        .read_addr(cpu_addr), .enabled(enabled), .read_data(cpu_data)
    );

    reg io_slot = 0;
    wire io_enabled, io_loading;
    wire [15:0] io_data;
    cpu_rom_override #(.BITS(11), .IO(1)) io_dut (
        .clk_sys(clk), .download(download), .index_in(idx), .wr(wr),
        .addr(addr), .data(data), .loading(io_loading), .select_bank(io_slot),
        .manual_bank(io_slot), .read_en(1'b1), .read_addr(cpu_addr[10:0]),
        .enabled(io_enabled), .read_data(io_data)
    );

    task automatic send(input [15:0] value);
        fp = 1;
        din = value;
        strobe = 1;
        @(negedge clk);
        strobe = 0;
        @(negedge clk);
    endtask

    task automatic finish_packet;
        fp = 0;
        repeat (3) @(negedge clk);
    endtask

    task automatic transfer(input [15:0] index_value, input integer count,
                            input [15:0] seed, input bit expect_load);
        reg [15:0] word_value;
        send('h55); send(index_value); finish_packet();
        send('h53); send(1); finish_packet();
        if ({io_loading,loading} !== {expect_load && index_value[5:0]==3, expect_load && index_value[5:0]!=3}) $fatal(1, "unexpected reset request");
        for (integer i = 0; i < count; i++) begin
            if (i % 2048 == 0) send('h54);
            word_value = seed ^ i[15:0];
            send({word_value[7:0], word_value[15:8]});
            if ({io_loading,loading} !== {expect_load && index_value[5:0]==3, expect_load && index_value[5:0]!=3}) $fatal(1, "loading changed early");
            if (i % 2048 == 2047 || i == count-1) finish_packet();
        end
        send('h53); send(0); finish_packet();
        if ({io_loading,loading} !== 0) $fatal(1, "loading stuck");
    endtask

    task automatic check_slot(input bit slot, input bit expected, input [15:0] seed);
        select_3a = slot;
        for (integer i = 0; i < (expected ? 8192 : 1); i++) begin
            cpu_addr = i[12:0];
            @(negedge clk);
            if (enabled !== expected) $fatal(1, "slot %d enable mismatch", slot);
            if (expected && cpu_data !== (seed ^ i[15:0]))
                $fatal(1, "slot %d word %d got %h", slot, i, cpu_data);
        end
    endtask

    initial begin
        repeat (5) @(negedge clk);
        check_slot(0, 0, 0);
        check_slot(1, 0, 0);
        transfer('h80, 8192, 0, 0);
        transfer('h00, 8191, 0, 1);
        transfer('h40, 8193, 0, 1);
        check_slot(0, 0, 0);
        check_slot(1, 0, 0);
        transfer('h00, 8192, 'h1234, 1);
        check_slot(0, 1, 'h1234);
        check_slot(1, 0, 0);
        transfer('h40, 8192, 'habcd, 1);
        transfer('h00, 8192, 'hffff, 0);
        check_slot(1, 1, 'habcd);
        check_slot(0, 1, 'h1234);
        transfer(2, 8192, 'h1020, 1);
        transfer(2, 8191, 'h9999, 1);
        check_slot(0, 1, 'h1020);
        check_slot(1, 1, 'habcd);
        transfer('h42, 8192, 'h1357, 1);
        transfer(3, 2048, 'h5678, 1);
        io_slot = 1;
        transfer('h43, 2048, 'h3210, 1);
        transfer(3, 2049, 'haaaa, 1);
        for (integer j = 0; j < 4096; j++) begin
            io_slot = j[11];
            cpu_addr = j[10:0];
            @(negedge clk);
            if (!io_enabled || io_data !== ((io_slot ? 16'h3210 : 16'h5678) ^ cpu_addr))
                $fatal(1, "I/O word %d", j);
        end
        check_slot(0, 1, 'h1020);
        check_slot(1, 1, 'h1357);
        $display("PASS automatic and manual CPU and I/O overrides");
        $finish;
    end
endmodule
