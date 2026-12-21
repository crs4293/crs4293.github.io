# Synthesis, implementation, bitstream, and the .xsa for Vitis.
#     vivado -mode batch -source scripts/build.tcl
set root [file normalize [file join [file dirname [info script]] ..]]
if {[catch {current_project}]} { open_project [file join $root vivado Cnn.xpr] }

reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { error "implementation failed, see the impl_1 log" }

open_run impl_1
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
puts "Worst setup slack: $wns ns, worst hold slack: $whs ns"
report_timing_summary -file [file join [get_property DIRECTORY [current_project]] timing.txt]
report_utilization -file [file join [get_property DIRECTORY [current_project]] utilization.txt]

write_hw_platform -fixed -include_bit -force -file [file join [get_property DIRECTORY [current_project]] system.xsa]
puts "Wrote system.xsa. Next: vitis -s scripts/createVitis.py"
