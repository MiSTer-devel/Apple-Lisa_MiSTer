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

    // The RAM array itself; 1024 x 4 Bits
    // Must be filled with 1s on startup or else the Lisa will hang when accessing the MMU regs
    logic [3:0] RAM_array [0:1023] = '{default:4'b1111};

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

        if (write_pending) begin
            RAM_array[write_address] <= write_data;
        end
    end

    // Forward the pending write to an immediate read of the same address.
    // Reads remain asynchronous, with pull-ups while deselected or writing.
    // Select the eight possible reset locations separately so reset only
    // gates the result, not every level of the 1024-entry read mux.
    wire [3:0] array_data = reset_segment ? RAM_array[reset_address] : RAM_array[A_MMU];
    wire [3:0] read_data = (write_pending && (write_address == address))
                         ? write_data : array_data;
    assign D_out = (!_CS & _WE) ? read_data : 4'b1111;

endmodule
