`timescale 1ns / 1ps

// MiSTer Main sends boot0.rom (H) and boot1.rom (3A) at indices 0 and 64.
// Automatic loads are first-wins (legacy boot.rom also uses zero).
// Manual F2/F3 loads replace only the selected bank. Rotate a spare bank
// into service on completion so malformed transfers preserve both ROMs.
module cpu_rom_override #(
    parameter integer BITS = 13,
    parameter IO = 1'b0
) (
    input  wire        clk_sys,
    input  wire        download,
    input  wire [15:0] index_in,
    input  wire        wr,
    input  wire [26:0] addr,
    input  wire [15:0] data,
    output wire        loading,

    input  wire        select_bank, manual_bank,
    input  wire        read_en,
    input  wire [BITS-1:0] read_addr,
    output wire        enabled,
    output reg  [15:0] read_data
);
    localparam integer DEPTH = 1 << BITS;
    reg [15:0] ram [0:3*DEPTH-1];
    reg [1:0] bank0 = 0, bank1 = 1, spare = 2;
    reg [1:0] valid = 0;
    reg [BITS:0] words = 0;
    reg bad = 0, active = 0, slot = 0;

    // Main puts the extension number (ROM or BIN) in bits 7:6.
    wire manual = (index_in[5:0] == (IO ? 6'd3 : 6'd2));
    wire auto_boot = !IO && (index_in == 0 || index_in == 64);
    assign loading = download && (manual || (auto_boot && !valid[index_in[6]]));
    assign enabled = valid[select_bank];
    wire [1:0] bank = select_bank ? bank1 : bank0;

    // WIDE delivers the first byte in the low lane. Store big endian.
    always @(posedge clk_sys) begin
        if (loading && wr && !bad && !words[BITS])
            ram[{spare, words[BITS-1:0]}] <= {data[7:0], data[15:8]};
        if (read_en) read_data <= ram[{bank, read_addr}];
    end

    always @(posedge clk_sys) begin
        active <= loading;
        if (loading) begin
            if (!active) slot <= manual ? manual_bank : index_in[6];
            if (wr) begin
                if (words[BITS] || addr != {{(26-BITS){1'b0}}, words[BITS-1:0], 1'b0})
                    bad <= 1;
                else
                    words <= words + 1'b1;
            end
        end else begin
            if (active && !bad && words[BITS]) begin
                valid[slot] <= 1;
                spare <= slot ? bank1 : bank0;
                if (slot) bank1 <= spare;
                else bank0 <= spare;
            end
            words <= 0;
            bad <= 0;
        end
    end
endmodule
