`timescale 1ns/1ps

`celldefine
interface cache_mem_if (
    input logic clk,
    input logic rst_n
);
    logic        mem_req_valid;
    logic        mem_req_ready;
    logic [31:0] mem_req_addr;
    logic        mem_req_write;
    logic [3:0]  mem_req_wstrb;
    logic [31:0] mem_req_wdata;
    logic [2:0]  mem_req_len;

    logic        mem_rsp_valid;
    logic        mem_rsp_ready;
    logic [31:0] mem_rsp_rdata;
    logic        mem_rsp_error;
    logic        mem_rsp_last;

    wire         pm_outstanding;
    wire [3:0]   pm_remaining_beats;

    clocking drv_cb @(posedge clk);
        default input #1step output #1ns;
        input  mem_req_valid, mem_req_addr, mem_req_write, mem_req_wstrb, mem_req_wdata, mem_req_len;
        output mem_req_ready;
        output mem_rsp_valid, mem_rsp_rdata, mem_rsp_error, mem_rsp_last;
        input  mem_rsp_ready;
    endclocking

    clocking mon_cb @(posedge clk);
        default input #1step;
        input mem_req_valid, mem_req_ready, mem_req_addr, mem_req_write, mem_req_wstrb, mem_req_wdata, mem_req_len;
        input mem_rsp_valid, mem_rsp_ready, mem_rsp_rdata, mem_rsp_error, mem_rsp_last;
    endclocking

    modport drv_mp (clocking drv_cb, input clk, rst_n);
    modport mon_mp (clocking mon_cb, input clk, rst_n);
    modport dut_mp (
        input  clk, rst_n,
        output mem_req_valid,
        input  mem_req_ready,
        output mem_req_addr, mem_req_write, mem_req_wstrb, mem_req_wdata, mem_req_len,
        input  mem_rsp_valid,
        output mem_rsp_ready,
        input  mem_rsp_rdata, mem_rsp_error, mem_rsp_last
    );

    // Protocol monitor is instantiated at module scope in tb_cache_uvm_top.

    // Cache-specific downstream burst contract assertion:
    // Refill reads must always be 8-word bursts aligned to 32-byte line boundaries.
    always @(posedge clk) begin
        if (rst_n && mem_req_valid && !mem_req_write) begin
            assert (mem_req_len == 3'd7 && mem_req_addr[4:0] == 5'b00000)
                else $fatal(1, "%m: cache refill request must have len==7 and 32B-aligned addr");
        end
    end
endinterface
`endcelldefine
