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
    // DEBUG (ISSP "LFDR", remove for release): synchronous read port so the shared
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

    // The board settles A before asserting processed CS. Read ahead on
    // that same edge, then hold the first result through the rest of CS.
    // Sample direction and write data *after* the counter advances.
    logic cs_prev;
    logic [3:0] prefetched, D_out_int;
    wire select_start = cs_prev && !_CS;
    wire write_now = select_start && !R_W;
    wire [3:0] read_data = (A == 10'h018 && spoof_88) ? 4'h8 : prefetched;

    assign D_out = (!_CS && R_W) ? (select_start ? read_data : D_out_int) : 4'bz;

    // Match the registered LFDR address echo. Bypass both the current
    // write and a simultaneous port collision, independent of RAM mode.
    logic [9:0] dbg_address;
    logic [3:0] dbg_read, dbg_write;
    logic dbg_collision;
    assign dbg_D = (write_now && dbg_address == A) ? D_in :
                   dbg_collision ? dbg_write : dbg_read;

    always_ff @(posedge clk_sys) begin
        prefetched <= RAM_array[A];
        dbg_read <= RAM_array[dbg_A];
        if (write_now)
            RAM_array[A] <= D_in;
        dbg_address <= dbg_A;
        dbg_collision <= write_now && dbg_A == A;
        dbg_write <= D_in;
    end

    always_ff @(posedge clk_sys) begin
        cs_prev <= _CS;
        if (select_start)
            D_out_int <= R_W ? read_data : 4'h0;
    end

endmodule
