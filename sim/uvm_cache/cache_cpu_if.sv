`timescale 1ns/1ps

`celldefine
interface cache_cpu_if (
    input logic clk,
    input logic rst_n
);
    // Testbench-only coherent reset control; never connected to a DUT bus input.
    bit reset_request = 0;
    logic        req_valid;
    logic        req_ready;
    logic [31:0] req_addr;
    logic        req_write;
    logic [3:0]  req_wstrb;
    logic [31:0] req_wdata;

    logic        rsp_valid;
    logic        rsp_ready;
    logic [31:0] rsp_rdata;
    logic        rsp_error;
    logic        rsp_last;

    logic        fence_valid;
    logic        fence_ready;
    logic        fence_done;

    wire         pm_outstanding;
    wire [3:0]   pm_remaining_beats;

    clocking drv_cb @(posedge clk);
        default input #1step output #1ns;
        output req_valid, req_addr, req_write, req_wstrb, req_wdata;
        input  req_ready;
        input  rsp_valid, rsp_rdata, rsp_error, rsp_last;
        output rsp_ready;
        output fence_valid;
        input  fence_ready, fence_done;
    endclocking

    clocking mon_cb @(posedge clk);
        default input #1step;
        input req_valid, req_ready, req_addr, req_write, req_wstrb, req_wdata;
        input rsp_valid, rsp_ready, rsp_rdata, rsp_error, rsp_last;
        input fence_valid, fence_ready, fence_done;
    endclocking

    modport drv_mp (clocking drv_cb, input clk, rst_n);
    modport mon_mp (clocking mon_cb, input clk, rst_n);
    modport dut_mp (
        input  clk, rst_n,
        input  req_valid, req_addr, req_write, req_wstrb, req_wdata,
        output req_ready,
        output rsp_valid, rsp_rdata, rsp_error, rsp_last,
        input  rsp_ready,
        input  fence_valid,
        output fence_ready, fence_done
    );

    // Protocol monitor is instantiated at module scope in tb_cache_uvm_top.

    // Additional CPU/fence handshake protocol assertions.
    logic fence_active;
    logic fence_stalled;
    always @(posedge clk) begin
        if (!rst_n) begin
            fence_active  <= 1'b0;
            fence_stalled <= 1'b0;
        end else begin
            if (fence_stalled) begin
                assert (fence_valid)
                    else $fatal(1, "%m: fence_valid dropped before fence_ready");
            end
            fence_stalled <= fence_valid && !fence_ready;

            if (fence_valid) begin
                assert (!req_ready)
                    else $fatal(1, "%m: req_ready asserted while fence_valid is high");
            end
            if (pm_outstanding) begin
                assert (!req_ready && !fence_ready && !fence_done)
                    else $fatal(1, "%m: ready or fence_done asserted while CPU request is outstanding");
            end
            if (fence_active) begin
                if (!fence_done) begin
                    assert (!req_ready && !fence_ready)
                        else $fatal(1, "%m: ready asserted during active fence sweep");
                end else begin
                    assert (fence_ready && (req_ready == !fence_valid))
                        else $fatal(1, "%m: cache did not return to IDLE on fence_done");
                end
            end

            if (fence_valid && fence_ready) begin
                assert (!fence_active && !pm_outstanding)
                    else $fatal(1, "%m: fence accepted while busy");
                fence_active <= 1'b1;
            end else if (fence_done) begin
                assert (fence_active)
                    else $fatal(1, "%m: unsolicited fence_done pulse");
                fence_active <= 1'b0;
            end
        end
    end
endinterface
`endcelldefine
