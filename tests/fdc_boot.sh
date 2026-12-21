#!/bin/bash
# From repository root: bash tests/fdc_boot.sh [upper] [write | race | verify | seek | format | eject] [path/to/t001.dc42 | sony]
# No argument uses synthetic Twiggy sectors. Optional image is read-only.
# "format sony" checks A8 track 0 verification and stops the disk format
# before track 3. Only the Twiggy format runs through the entire disk.
# FDC_TIMEOUT (default 900s) caps the run; a whole-disk format needs hours.
set -eu
mode=(); while [[ $# -gt 0 && ($1 == upper || $1 == write || $1 == race || $1 == verify || $1 == seek || $1 == format || $1 == eject) ]]; do mode+=("$1"); shift; done
if [[ $# -gt 0 && $1 != sony ]]; then set -- "$(realpath "$1")"; fi
mkdir -p local
cd rtl
timeout 45s verilator -j 4 --cc --exe --build --Mdir ../local/obj_fdc_boot \
    --top-module tb_fdc_boot -DSIMULATION -DSIM_COP_STUB -Wno-fatal \
    -Wno-PINMISSING -Wno-BLKANDNBLK -Wno-PROCASSWIRE --bbox-unsup \
    ../tests/tb_fdc_boot.sv "$PWD/../tests/tb_fdc_boot.cpp" \
    stubs.sv IO_board.sv 6502.v ALU.v sony_drive.sv sony_gcr_encoder.sv \
    IOROM_2732.sv IO_RAM_444C_3.sv LS323_shiftreg.sv PROM_6309.sv \
    addressable_latch_LS259.sv decoder_2to4.sv parity_generator_LS280.sv \
    via6522.v z8530_scc.sv AM9512_FPU.sv
timeout "${FDC_TIMEOUT:-900s}" ../local/obj_fdc_boot/Vtb_fdc_boot "${mode[@]}" "$@"
