`timescale 1ns / 1ps

// MiSTer Main sends boot0.rom (H) and boot1.rom (3A) at indices 0 and 64.
// Keep the first complete image in each slot until FPGA reconfiguration.
// In particular, a later legacy boot.rom transfer also uses index zero.
module cpu_rom_override (
    input  wire        clk_sys,
    input  wire        download,
    input  wire [15:0] index_in,
    input  wire        wr,
    input  wire [26:0] addr,
    input  wire [15:0] data,
    output wire        loading,

    input  wire        select_3a,
    input  wire [12:0] cpu_addr,
    output wire        enabled,
    output reg  [15:0] cpu_data
);
    reg [15:0] ram [0:16383];
    reg [1:0] valid = 0;
    reg [13:0] words = 0;
    reg bad = 0;
    reg active = 0;
    reg slot = 0;

    wire target = index_in[6];
    assign loading = download && (index_in == 16'h0000 || index_in == 16'h0040)
                              && !valid[target];
    assign enabled = valid[select_3a];

    // WIDE ioctl delivers the first byte in the low lane. The 68000
    // reads it in the high lane. Prefetch while the bus address settles.
    always @(posedge clk_sys) begin
        if (loading && wr && !bad && !words[13])
            ram[{target, words[12:0]}] <= {data[7:0], data[15:8]};
        cpu_data <= ram[{select_3a, cpu_addr}];
    end

    always @(posedge clk_sys) begin
        active <= loading;
        if (loading) begin
            slot <= target;
            if (wr) begin
                if (words[13] || addr != {13'd0, words[12:0], 1'b0})
                    bad <= 1;
                else
                    words <= words + 1'b1;
            end
        end else begin
            if (active && !bad && words == 14'd8192)
                valid[slot] <= 1;
            words <= 0;
            bad <= 0;
        end
    end
endmodule
