# sys_top.sdc derives PLL clocks. Capture and DDR both run on clk_sys,
# including both ends of capture_fifo. Keep those paths fully timed.
set tv_clock [get_clocks {*tv525_pll|*|divclk}]
set lisa_clock [get_clocks {*|pll|pll_inst|altera_pll_i|*[0].*|divclk}]
if {[get_collection_size $tv_clock] != 1 || [get_collection_size $lisa_clock] != 1} {
    error "Expected one TV clock and one Lisa master clock"
}
set tv_other [remove_from_collection [get_clocks *] [add_to_collection $tv_clock $lisa_clock]]
set_false_path -from $tv_clock -to $tv_other
set_false_path -from $tv_other -to $tv_clock
set_false_path -to [get_pins -compatibility_mode {*emu|tv_reset_pipe*|clrn}]
set_false_path -to [get_registers {*tv_mem_reset_meta}]
set_false_path -to [get_registers {*emu|tv_off_s[0]}]

# The template uses the core clock for HPS and CLK_VIDEO for the raster.
# With separate PLLs there is no guaranteed sampling phase. Bound the
# identified configuration and telemetry paths to one receiving period
# (rounded down), without relaxing other paths between these clocks.
# These are routing limits, not a guarantee of atomic HPS readback.
set tv_controls [get_registers {
    cfg_done FREESCALE HDMI_PR LFB_EN LFB_FLT lowlat subcarrier
    *vga_osd|info* *vga_osd|osd_enable *vga_osd|osd_h[*] *vga_osd|osd_w[*]
}]
set tv_monitors [get_registers {
    *hps_io|video_calc|dout[*] vs_r vs_old vs_d0 vs_d1 vsd
}]
if {![get_collection_size $tv_controls] || ![get_collection_size $tv_monitors]} {
    error "Missing MiSTer TV control or monitor registers"
}
set_max_delay 37.0 -from $tv_controls -to $tv_clock
set_false_path -hold -from $tv_controls -to $tv_clock
set_max_delay 12.0 -from $tv_clock -to $tv_monitors
set_false_path -hold -from $tv_clock -to $tv_monitors

# Cut only the first stage of each toggle/valid synchronizer. The two
# line RAM banks use independent write/read clocks and switch on ack.
foreach head {pair_meta line_meta pair_ack_meta line_ack_meta display_meta} {
    set sync_head [get_registers "*crt_tv|*|$head"]
    if {[get_collection_size $sync_head] == 0} {error "Missing TV synchronizer $head"}
    set_false_path -to $sync_head
}

# Held through handshake. Allow less than two 81.5 MHz clocks for the
# request, and less than one 27 MHz clock for the returning dimensions.
foreach {src dst} {
    {*crt_tv|*|line_payload[*]} {*crt_tv|*|store|*}
    {*crt_tv|*|store|display_width[*]} {*crt_tv|*|picture_width[*]}
    {*crt_tv|*|store|display_height[*]} {*crt_tv|*|picture_height[*]}
} {
    set payload [get_registers $src]
    set receivers [get_registers $dst]
    if {[get_collection_size $payload] == 0 || [get_collection_size $receivers] == 0} {
        error "Missing TV mailbox endpoint $src -> $dst"
    }
    set_max_delay 20.0 -from $payload -to $receivers
    set_false_path -hold -from $payload -to $receivers
}
