`timescale 1ns/1ps

// Testbench library: exclude class infrastructure from RTL code coverage.
`celldefine
package cache_uvm_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    `include "cache_items.svh"
    `include "cache_cpu_agent.svh"
    `include "cache_mem_agent.svh"
    `include "cache_scoreboard.svh"
    `include "cache_coverage.svh"
    `include "cache_env.sv"
    `include "cache_sequences.sv"
    `include "cache_tests.sv"
endpackage
`endcelldefine
