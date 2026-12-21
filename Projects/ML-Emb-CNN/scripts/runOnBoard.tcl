# Programs the Zybo over JTAG and starts the ARM program (no Vitis GUI needed).
# Board on micro-USB, JP5 jumper on JTAG, power on:
#     xsdb scripts/runOnBoard.tcl
set root [file normalize [file join [file dirname [info script]] ..]]
set bit  [file join $root vivado Cnn.runs impl_1 system_wrapper.bit]
set init [file join $root vitis cnnPlatform export cnnPlatform hw sdt ps7_init.tcl]
set elf  [file join $root vitis cnnApp build cnnApp.elf]

connect
targets -set -nocase -filter {name =~ "*APU*"}
rst -system
after 1000
targets -set -nocase -filter {name =~ "xc7z*"}
fpga -file $bit
targets -set -nocase -filter {name =~ "*APU*"}
source $init
ps7_init
ps7_post_config
targets -set -nocase -filter {name =~ "*Cortex-A9*#0"}
dow $elf
con
puts "Program running. The LEDs should all be on (weight mode)."
disconnect
