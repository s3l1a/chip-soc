# Generic SoC clocks are externally supplied. This is not a board clock plan.
create_clock -name cpu_clk -period 20.000 [get_ports cpu_clk]
create_clock -name pixel_clk -period 39.721946 [get_ports pixel_clk]
# Only asynchronous source-to-first-stage paths of the five explicitly marked
# video synchronizers are excepted. Keep first-to-second-stage paths timed.
set_false_path -to [get_pins -hierarchical -filter {NAME =~ *ack_meta_reg/D}]
set_false_path -to [get_pins -hierarchical -filter {NAME =~ *blank_meta_reg/D}]
set_false_path -to [get_pins -hierarchical -filter {NAME =~ *flip_meta_reg/D}]
set_false_path -to [get_pins -hierarchical -filter {NAME =~ *page_meta_reg/D}]
set_false_path -to [get_pins -hierarchical -filter {NAME =~ *enable_meta_reg/D}]
