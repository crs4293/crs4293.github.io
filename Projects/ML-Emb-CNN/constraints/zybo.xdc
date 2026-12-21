## Zybo Z7-10 pins used by the CNN accelerator (from Digilent's Zybo-Z7-Master.xdc)
## BTN0: switch between weight-loading mode and image mode
set_property -dict { PACKAGE_PIN K18 IOSTANDARD LVCMOS33 } [get_ports { btn }]
## LD0..LD3: predicted digit in binary (all four on = waiting for weights)
set_property -dict { PACKAGE_PIN M14 IOSTANDARD LVCMOS33 } [get_ports { led[0] }]
set_property -dict { PACKAGE_PIN M15 IOSTANDARD LVCMOS33 } [get_ports { led[1] }]
set_property -dict { PACKAGE_PIN G14 IOSTANDARD LVCMOS33 } [get_ports { led[2] }]
set_property -dict { PACKAGE_PIN D18 IOSTANDARD LVCMOS33 } [get_ports { led[3] }]
## The button is asynchronous and the LEDs are slow: no timing on these paths
set_false_path -from [get_ports btn]
set_false_path -to [get_ports led[*]]
