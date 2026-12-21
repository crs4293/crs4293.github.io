# Creates the Vivado project in vivado/ with the block design (PS7 + cnn + debounce).
#     cd "~/Documents/Embedded System"
#     vivado -mode batch -source scripts/createProject.tcl [-tclargs <clockMhz> <projectDir>]
set root [file normalize [file join [file dirname [info script]] ..]]
set clockMhz 200
set projDir [file join $root vivado]
if {[llength $argv] >= 1} { set clockMhz [lindex $argv 0] }
if {[llength $argv] >= 2} { set projDir [file normalize [lindex $argv 1]] }
source [file join $root scripts zyboPs7.tcl]

create_project Cnn $projDir -part xc7z010clg400-1 -force
set_property target_language VHDL [current_project]
set_property simulator_language VHDL [current_project]

foreach f {CnnPkg.vhd Ram.vhd debounce.vhd MacArray.vhd ArgMax.vhd PoolLayer.vhd ConvLayer.vhd DenseLayer.vhd LayerController.vhd cnnEngine.vhd cnn.vhd} {
    add_files -norecurse [list [file join $root hdl $f]]
}
set_property file_type {VHDL 2008} [get_files -of_objects [get_filesets sources_1] *.vhd]
add_files -fileset constrs_1 -norecurse [list [file join $root constraints zybo.xdc]]
add_files -fileset sim_1 -norecurse [list [file join $root sim tbCnn.vhd]]
set_property file_type {VHDL 2008} [get_files -of_objects [get_filesets sim_1] tbCnn.vhd]
update_compile_order -fileset sources_1

create_bd_design system
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 ps7]
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" apply_board_preset "0" Master "Disable" Slave "Disable"} $ps
applyZyboPs7 $ps
set_property -dict [list CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ $clockMhz \
                         CONFIG.PCW_USE_M_AXI_GP0 {1}] $ps

create_bd_cell -type module -reference cnn cnn0
apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
    -config {Clk_master {Auto} Clk_slave {Auto} Clk_xbar {Auto} Master {/ps7/M_AXI_GP0} Slave {/cnn0/s_axi} intc_ip {New AXI Interconnect} master_apm {0}} \
    [get_bd_intf_pins cnn0/s_axi]

create_bd_cell -type module -reference debounce debounce0
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins debounce0/clk]

create_bd_port -dir I btn
create_bd_port -dir O -from 3 -to 0 led
connect_bd_net [get_bd_ports btn] [get_bd_pins debounce0/btnSignal]
connect_bd_net [get_bd_pins debounce0/cleanOut] [get_bd_pins cnn0/btn]
connect_bd_net [get_bd_ports led] [get_bd_pins cnn0/led]

foreach seg [get_bd_addr_segs -of_objects [get_bd_addr_spaces ps7/Data]] {
    set_property range 64K $seg
    set_property offset 0x43C00000 $seg
}

validate_bd_design
regenerate_bd_layout
save_bd_design
set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]

set wrapper [make_wrapper -files [get_files system.bd] -top]
add_files -norecurse [list $wrapper]
set_property top system_wrapper [current_fileset]
set_property top tbCnn [get_filesets sim_1]
set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
update_compile_order -fileset sources_1
puts "Project ready: vivado/Cnn.xpr. Next: scripts/build.tcl"
