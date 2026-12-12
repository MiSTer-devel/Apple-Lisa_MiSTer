`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: N/A
// Engineer: AlexTheCat123
// 
// Create Date: 09/23/2025 05:41:58 PM
// Design Name: Apple Lisa Floppy Controller RAM (444C-3)
// Module Name: IO_RAM_444C_3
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


module IO_RAM_444C_3(
    input logic clk_sys,
    input logic [9:0] A,
    input logic spoof_88,
    input logic _CS,
    input logic R_W,
    input logic [3:0] D_in,
    output wire [3:0] D_out,
    // DEBUG (ISSP "LFDR", remove for release): async read port so the shared
    // 6504<->68000 FDC RAM can be dumped over JTAG. Read-only; cannot disturb
    // the real ports.
    input  logic [9:0] dbg_A,
    output logic [3:0] dbg_D
    );

    // The RAM array itself; 1024 x 4 Bits
    `ifdef SIMULATION
        logic [3:0] RAM_array [0:1023] = '{default:4'b0000};
    `else
        logic [3:0] RAM_array [0:1023];
    `endif

    // CS and the bus mux can change on the same clk_sys edge. Use the
    // selected bus values for the first cycle, then retain the read result
    // or commit the write at the end of that cycle. Held CS never retriggers.
    logic cs_prev;
    logic [3:0] D_out_int;
    wire select_start = cs_prev && !_CS;
    wire [3:0] read_data = (A == 10'h018 && spoof_88) ? 4'h8 : RAM_array[A];

    assign D_out = (!_CS && R_W) ? (select_start ? read_data : D_out_int) : 4'bz;
    assign dbg_D = (select_start && !R_W && dbg_A == A) ? D_in : RAM_array[dbg_A];

    always_ff @(posedge clk_sys) begin
        cs_prev <= _CS;
        if (select_start) begin
            D_out_int <= R_W ? read_data : 4'h0;
            if (!R_W)
                RAM_array[A] <= D_in;
        end
    end

endmodule
