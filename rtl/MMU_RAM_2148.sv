`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: N/A
// Engineer: AlexTheCat123
// 
// Create Date: 09/01/2025 05:16:49 PM
// Design Name: Lisa 2148 MMU RAM Chip
// Module Name: MMU_RAM_2148
// Project Name: LisaFPGA
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////


module MMU_RAM_2148(
    input logic clk,
    input logic [9:0] A_MMU,
    input logic reset_segment,
    input logic _CS,
    input logic _WE,
    input logic [3:0] D_in,
    output logic [3:0] D_out
    );

    // Reset forces UA[23:17] low but preserves MS2, B_L and MS1.
    wire [9:0] reset_address = {6'b0, A_MMU[3], 1'b0, A_MMU[1:0]};
    wire [9:0] address = reset_segment ? reset_address : A_MMU;

    logic       write_pending = 1'b0;
    logic [9:0] write_address;
    logic [3:0] write_data;

    // Register the write inputs before driving the high-fanout array decoder.
    always_ff @(posedge clk) begin
        write_pending <= !_CS & !_WE;
        write_address <= address;
        write_data <= D_in;
    end

    // MS2, B_L and MS1 arrive through the special-I/O decode. Select the
    // bank after the segment lookup so they don't drive the whole read tree.
    wire [2:0] read_bank = {A_MMU[3], A_MMU[1:0]};
    wire [6:0] read_segment = {A_MMU[9:4], A_MMU[2]};
    wire [2:0] write_bank = {write_address[3], write_address[1:0]};
    wire [6:0] write_segment = {write_address[9:4], write_address[2]};
    wire [3:0] bank_data [0:7];
    wire [3:0] reset_data [0:7];

    genvar bank;
    generate
        for (bank = 0; bank < 8; bank++) begin : banks
            // The Lisa expects all MMU registers to power up as ones.
            logic [3:0] entries [0:127] = '{default:4'hf};
            always_ff @(posedge clk) begin
                if (write_pending && write_bank == bank)
                    entries[write_segment] <= write_data;
            end

            // Preserve the boundary between segment lookup and bank selection.
            (* keep *) wire [3:0] segment_data = entries[read_segment];
            assign bank_data[bank] = segment_data;
            assign reset_data[bank] = entries[0];
        end
    endgenerate

    // Forward the pending write to an immediate read of the same address.
    // Reads remain asynchronous, with pull-ups while deselected or writing.
    wire [3:0] array_data = reset_segment ? reset_data[read_bank] : bank_data[read_bank];
    wire [3:0] read_data = (write_pending && (write_address == address))
                         ? write_data : array_data;
    assign D_out = (!_CS & _WE) ? read_data : 4'b1111;

endmodule
