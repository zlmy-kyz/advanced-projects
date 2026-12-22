# PYNQ-Z2 引脚（来自 PYNQ-Z2 Reference Manual v1.0 的表 9、10、11、13 和第 5 节）
set_property -dict {PACKAGE_PIN H16 IOSTANDARD LVCMOS33} [get_ports clk125]
create_clock -name clk125 -period 8.000 [get_ports clk125]

set_property -dict {PACKAGE_PIN D19 IOSTANDARD LVCMOS33} [get_ports {btn[0]}]
set_property -dict {PACKAGE_PIN D20 IOSTANDARD LVCMOS33} [get_ports {btn[1]}]
set_property -dict {PACKAGE_PIN L20 IOSTANDARD LVCMOS33} [get_ports {btn[2]}]
set_property -dict {PACKAGE_PIN L19 IOSTANDARD LVCMOS33} [get_ports {btn[3]}]
set_property -dict {PACKAGE_PIN M20 IOSTANDARD LVCMOS33} [get_ports {sw[0]}]
set_property -dict {PACKAGE_PIN M19 IOSTANDARD LVCMOS33} [get_ports {sw[1]}]
set_property -dict {PACKAGE_PIN R14 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN P14 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN N16 IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN M14 IOSTANDARD LVCMOS33} [get_ports {led[3]}]

# 串口在 40 针树莓派接口（手册表 22）：37 脚 = FPGA 发送，35 脚 = FPGA 接收，39 脚 = GND，离 2、4 脚的 5V 最远。
# 模块必须是 3.3V 电平，不要接它的 VCC
set_property -dict {PACKAGE_PIN W9 IOSTANDARD LVCMOS33} [get_ports uart_tx]
set_property -dict {PACKAGE_PIN Y8 IOSTANDARD LVCMOS33 PULLUP true} [get_ports uart_rx]

# 按键、开关、LED、串口都是慢速异步信号，里面有两级同步器，不做时序检查
set_false_path -from [get_ports {btn[*] sw[*] uart_rx}]
set_false_path -to   [get_ports {led[*] uart_tx}]
