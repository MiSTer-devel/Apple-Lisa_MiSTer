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
    input logic [6:0] next_row,
    input logic reset_segment,
    input logic _CS,
    input logic _WE,
    input logic [3:0] D_in,
    output logic [3:0] D_out
    );

    // Reset forces UA[23:17] low but preserves MS2, B_L and MS1.
    wire [9:0] reset_address = {6'b0, A_MMU[3], 1'b0, A_MMU[1:0]};
    wire [9:0] address = reset_segment ? reset_address : A_MMU;

    wire [2:0] bank_select = {A_MMU[3], A_MMU[1:0]};
    wire [6:0] row = {address[9:4], address[2]};
    wire writing = !_CS && !_WE;

    // A write uses the current bus address. If the simultaneous read of
    // the next segment hits that word, bypass the RAM's collision result.
    logic wrote = 1'b0;
    logic [9:0] write_address;
    logic [3:0] write_data;
    always_ff @(posedge clk) begin
        wrote <= writing;
        write_address <= address;
        write_data <= D_in;
    end

    // Read every context and both origin/limit registers alongside AOB.
    // Context and B_L can still change between edges. Keep a copy of row
    // zero so reset can override the segment independently of the CPU.
    wire [3:0] bank_data [0:7];
    wire [3:0] reset_data [0:7];
    genvar bank;
    generate
        for (bank = 0; bank < 8; bank++) begin : banks
            // Store complemented data so zero-initialized FPGA RAM and
            // its output register present the Lisa's all-ones power-up.
            logic [3:0] entries [0:127] = '{default:4'h0};
            logic [3:0] fetched = 4'h0;
            logic [3:0] row_zero = 4'hf;
            always_ff @(posedge clk) begin
                fetched <= entries[next_row];
                if (writing && bank_select == bank) begin
                    entries[row] <= ~D_in;
                    if (row == 0)
                        row_zero <= D_in;
                end
            end
            assign bank_data[bank] = ~fetched;
            assign reset_data[bank] = row_zero;
        end
    endgenerate

    wire [3:0] array_data = reset_segment ? reset_data[bank_select] : bank_data[bank_select];
    wire [3:0] read_data = (wrote && write_address == address) ? write_data : array_data;
    assign D_out = (!_CS && _WE) ? read_data : 4'hf;

endmodule
