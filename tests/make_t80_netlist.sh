#!/bin/sh
# Builds local/t80sim/t80se_net.v and t80se_shim.v, a Verilog netlist of
# rtl/T80 (T80se, T2Write=1) for Icarus tests such as tests/tb_lisadac.sv.
# Needs GHDL with --synth (run under WSL on Windows). From the repo root:
#   sh tests/make_t80_netlist.sh
set -e
out=local/t80sim
mkdir -p "$out"
cp rtl/T80/*.vhd "$out"/
cd "$out"
ghdl -a -fsynopsys -fexplicit T80_Pack.vhd T80_ALU.vhd T80_MCode.vhd \
    T80_Reg.vhd T80.vhd T80se.vhd
ghdl --synth -fsynopsys -fexplicit -gT2Write=1 --out=verilog T80se > raw.v
# Fix-ups for Icarus in SystemVerilog mode:
#  - "do" is a keyword;
#  - GHDL declares alu_q twice in t80 (signal and the ALU instance's port);
#  - registers start at 0 as on the FPGA, so the never-written EXX bank and
#    register-file writes at power-up do not spread X.
awk '
    /^module T80se$/ { print "module T80se_net"; next }
    { gsub(/\<do\>/, "do_o") }
    /^  wire \[7:0\] alu_q;$/ { if (seen_alu++) { print "  wire [7:0] alu_inst_q;"; next } }
    /^  assign alu_n[0-9]+ = alu_q;/ { sub(/= alu_q;/, "= alu_inst_q;") }
    /\.q\(alu_q\)/ { sub(/\.q\(alu_q\)/, ".q(alu_inst_q)") }
    /^  reg (\[[^]]*\] )?[A-Za-z0-9_]+;$/ { sub(/;$/, " = 0;") }
    { print }
' raw.v > t80se_net.v
cat > t80se_shim.v <<'SHIM'
// Simulation shim: parameterised T80se around the GHDL netlist.
module T80se #(parameter Mode = 0, parameter T2Write = 1, parameter IOWait = 1) (
    input RESET_n, input CLK_n, input CLKEN, input WAIT_n, input INT_n,
    input NMI_n, input BUSRQ_n, output M1_n, output MREQ_n, output IORQ_n,
    output RD_n, output WR_n, output RFSH_n, output HALT_n, output BUSAK_n,
    output [15:0] A, input [7:0] DI, output [7:0] DO);
    T80se_net n (.RESET_n(RESET_n), .CLK_n(CLK_n), .CLKEN(CLKEN),
        .WAIT_n(WAIT_n), .INT_n(INT_n), .NMI_n(NMI_n), .BUSRQ_n(BUSRQ_n),
        .DI(DI), .M1_n(M1_n), .MREQ_n(MREQ_n), .IORQ_n(IORQ_n), .RD_n(RD_n),
        .WR_n(WR_n), .RFSH_n(RFSH_n), .HALT_n(HALT_n), .BUSAK_n(BUSAK_n),
        .A(A), .DO(DO));
endmodule
SHIM
echo "wrote $out/t80se_net.v"
