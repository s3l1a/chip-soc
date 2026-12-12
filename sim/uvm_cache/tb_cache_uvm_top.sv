`timescale 1ns/1ps

`celldefine
module tb_cache_uvm_top;
    import uvm_pkg::*;
    `include "uvm_macros.svh"
    import cache_uvm_pkg::*;

    logic clk   = 1'b0;
    wire rst_n;
    logic power_reset_n = 1'b0;
    assign rst_n = power_reset_n && !cpu_if.reset_request;

    always #5 clk = ~clk;

    cache_cpu_if cpu_if (
        .clk   (clk),
        .rst_n (rst_n)
    );

    cache_mem_if mem_if (
        .clk   (clk),
        .rst_n (rst_n)
    );

    direct_mapped_cache dut (
        .clk           (clk),
        .rst_n         (rst_n),
        .req_valid     (cpu_if.req_valid),
        .req_ready     (cpu_if.req_ready),
        .req_addr      (cpu_if.req_addr),
        .req_write     (cpu_if.req_write),
        .req_wstrb     (cpu_if.req_wstrb),
        .req_wdata     (cpu_if.req_wdata),
        .rsp_valid     (cpu_if.rsp_valid),
        .rsp_ready     (cpu_if.rsp_ready),
        .rsp_rdata     (cpu_if.rsp_rdata),
        .rsp_error     (cpu_if.rsp_error),
        .rsp_last      (cpu_if.rsp_last),
        .fence_valid   (cpu_if.fence_valid),
        .fence_ready   (cpu_if.fence_ready),
        .fence_done    (cpu_if.fence_done),
        .mem_req_valid (mem_if.mem_req_valid),
        .mem_req_ready (mem_if.mem_req_ready),
        .mem_req_addr  (mem_if.mem_req_addr),
        .mem_req_write (mem_if.mem_req_write),
        .mem_req_wstrb (mem_if.mem_req_wstrb),
        .mem_req_wdata (mem_if.mem_req_wdata),
        .mem_req_len   (mem_if.mem_req_len),
        .mem_rsp_valid (mem_if.mem_rsp_valid),
        .mem_rsp_ready (mem_if.mem_rsp_ready),
        .mem_rsp_rdata (mem_if.mem_rsp_rdata),
        .mem_rsp_error (mem_if.mem_rsp_error),
        .mem_rsp_last  (mem_if.mem_rsp_last)
    );

    protocol_monitor cpu_protocol_monitor (
        .clk(clk), .rst_n(rst_n),
        .req_valid(cpu_if.req_valid), .req_ready(cpu_if.req_ready),
        .req_addr(cpu_if.req_addr), .req_write(cpu_if.req_write),
        .req_wstrb(cpu_if.req_wstrb), .req_wdata(cpu_if.req_wdata), .req_len(3'd0),
        .rsp_valid(cpu_if.rsp_valid), .rsp_ready(cpu_if.rsp_ready),
        .rsp_rdata(cpu_if.rsp_rdata), .rsp_error(cpu_if.rsp_error), .rsp_last(cpu_if.rsp_last),
        .outstanding(cpu_if.pm_outstanding), .remaining_beats(cpu_if.pm_remaining_beats)
    );
    protocol_monitor mem_protocol_monitor (
        .clk(clk), .rst_n(rst_n),
        .req_valid(mem_if.mem_req_valid), .req_ready(mem_if.mem_req_ready),
        .req_addr(mem_if.mem_req_addr), .req_write(mem_if.mem_req_write),
        .req_wstrb(mem_if.mem_req_wstrb), .req_wdata(mem_if.mem_req_wdata), .req_len(mem_if.mem_req_len),
        .rsp_valid(mem_if.mem_rsp_valid), .rsp_ready(mem_if.mem_rsp_ready),
        .rsp_rdata(mem_if.mem_rsp_rdata), .rsp_error(mem_if.mem_rsp_error), .rsp_last(mem_if.mem_rsp_last),
        .outstanding(mem_if.pm_outstanding), .remaining_beats(mem_if.pm_remaining_beats)
    );

    // Reset generation and post-reset 512-cycle INVALIDATE sweep verification
    initial begin
        power_reset_n = 1'b0;
        repeat (4) @(negedge clk);
        power_reset_n = 1'b1;
    end

    initial forever begin
        @(posedge rst_n);

        // Verify post-reset invalidation window (512 clocks in INVALIDATE state)
        for (int i = 0; i < 512; i++) begin
            assert (!cpu_if.req_ready && !cpu_if.fence_ready && !cpu_if.fence_done &&
                    !cpu_if.rsp_valid && !mem_if.mem_req_valid)
                else $fatal(1, "tb_cache_uvm_top: illegal output during post-reset invalidation cycle %0d", i);
            @(negedge clk);
        end

        // After 512 cycles of INVALIDATE, cache enters IDLE without pulsing fence_done
        assert (cpu_if.fence_ready && !cpu_if.fence_done)
            else $fatal(1, "tb_cache_uvm_top: post-reset invalidation did not complete cleanly into IDLE");
        for (int i = 0; i < 512; i++) begin
            assert (dut.valid_ram[i] === 1'b0)
                else $fatal(1, "tb_cache_uvm_top: post-reset sweep left valid_ram[%0d] != 0", i);
        end
    end

    // UVM configuration and test launch
    initial begin
        uvm_config_db#(virtual cache_cpu_if)::set(null, "uvm_test_top.*", "vif", cpu_if);
        uvm_config_db#(virtual cache_mem_if)::set(null, "uvm_test_top.*", "vif", mem_if);
        run_test("cache_smoke_test");
    end

    // Global simulation watchdog
    // Optional cycle trace for checked RTL-only code-coverage replay. The
    // record contains all inputs and outputs, sampled before the active edge.
    integer trace_fd = 0;
    string trace_path;
    initial begin
        if ($value$plusargs("CACHE_TRACE=%s", trace_path)) begin
            trace_fd = $fopen(trace_path, "w");
            if (!trace_fd) $fatal(1, "Cannot open cache replay trace");
        end
    end
    always @(posedge clk) if (trace_fd) begin
        $fdisplay(trace_fd, "%h %h",
            {rst_n, cpu_if.req_valid, cpu_if.req_addr, cpu_if.req_write,
             cpu_if.req_wstrb, cpu_if.req_wdata, cpu_if.rsp_ready, cpu_if.fence_valid,
             mem_if.mem_req_ready, mem_if.mem_rsp_valid, mem_if.mem_rsp_rdata,
             mem_if.mem_rsp_error, mem_if.mem_rsp_last},
            {cpu_if.req_ready, cpu_if.rsp_valid, cpu_if.rsp_rdata, cpu_if.rsp_error,
             cpu_if.rsp_last, cpu_if.fence_ready, cpu_if.fence_done,
             mem_if.mem_req_valid, mem_if.mem_req_addr, mem_if.mem_req_write,
             mem_if.mem_req_wstrb, mem_if.mem_req_wdata, mem_if.mem_req_len,
             mem_if.mem_rsp_ready});
    end
    final if (trace_fd) $fclose(trace_fd);

    initial begin
        #50000000;
        $fatal(1, "tb_cache_uvm_top: simulation watchdog timeout");
    end
endmodule
`endcelldefine
