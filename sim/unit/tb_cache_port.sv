`timescale 1ns/1ps
module tb_cache_port;
    import soc_pkg::*;
    logic clk = 0;
    always #5 clk = !clk;
    logic rst_n = 0, req_valid = 0, req_ready, rsp_valid, rsp_ready = 0;
    logic invalidate = 0, invalidate_done;
    logic mem_valid, mem_ready = 0, mem_rsp_valid = 0, mem_rsp_ready;
    req_t req = '0, rsp_req;
    rsp_t rsp, mem_rsp = '0;
    cache_port dut (.*,
        .req(req), .rsp(rsp), .mem_req(rsp_req), .mem_rsp(mem_rsp));

    integer downstream = 0;
    req_t accepted_mem;
    logic got_mem = 0;
    logic response_seen = 0;
    rsp_t response_latched;

    always @(posedge clk) begin
        if (!rst_n) begin
            downstream <= 0;
            got_mem <= 0;
            response_seen <= 0;
            response_latched <= '0;
        end else if (mem_valid && mem_ready) begin
            accepted_mem <= rsp_req;
            downstream <= downstream + 1;
            got_mem <= 1;
        end
        if (rst_n && rsp_valid && rsp_ready) begin
            response_latched <= rsp;
            response_seen <= 1;
        end
    end

    function automatic [31:0] word_at(input logic [31:0] address);
        word_at = address ^ 32'h5a39c6e1;
    endfunction

    task automatic send_response(input logic [31:0] data, input logic error,
                                 input logic last);
        begin
            @(negedge clk);
            mem_rsp.data = data;
            mem_rsp.error = error;
            mem_rsp.last = last;
            mem_rsp_valid = 1;
            do @(posedge clk); while (!mem_rsp_ready);
            @(negedge clk);
            mem_rsp_valid = 0;
            mem_rsp = '0;
        end
    endtask

    task automatic request(input logic [31:0] address, input logic write,
                           input logic [31:0] wdata, input logic expect_error,
                           input logic [31:0] expected);
        integer before_count;
        logic cached_read, cached_path;
        logic [31:0] base;
        begin
            before_count = downstream;
            response_seen = 0;
            cached_path = (address >= 32'h80000000 && address < 32'h81000000) ||
                          (!write && address >= 32'h60000000 && address < 32'h64000000);
            cached_read = !write && ((address >= 32'h80000000 && address < 32'h81000000) ||
                                      (address >= 32'h60000000 && address < 32'h64000000));
            @(negedge clk);
            req.addr = address;
            req.write = write;
            req.strb = write ? 4'hf : 0;
            req.data = wdata;
            req.len = 0;
            req_valid = 1;
            mem_ready = 1;
            do @(posedge clk); while (!req_ready);
            @(negedge clk);
            req_valid = 0;
            mem_ready = cached_path;

            wait (downstream != before_count || rsp_valid);
            if (downstream != before_count) begin
                @(negedge clk);
                mem_ready = 0;
                base = accepted_mem.addr;
                if (cached_read) begin
                    if (accepted_mem.len != 7 || accepted_mem.write)
                        $fatal(1, "cached miss did not issue an eight-beat line read");
                    for (integer beat = 0; beat < 8; beat = beat + 1)
                        send_response(word_at(base + 4*beat),
                                      expect_error && beat == 2, beat == 7);
                end else begin
                    if (accepted_mem.addr != address || accepted_mem.len != 0 ||
                        accepted_mem.write != write)
                        $fatal(1, "bypass request was changed: got %h write=%b len=%d",
                               accepted_mem.addr, accepted_mem.write, accepted_mem.len);
                    rsp_ready = 1;
                    send_response(expected, expect_error, 1);
                end
            end

            rsp_ready = 1;
            wait (response_seen);
            if (response_latched.error !== expect_error ||
                (!write && !expect_error && response_latched.data !== expected))
                $fatal(1, "response mismatch at %h: error=%b data=%h expected=%h err=%b",
                       address, response_latched.error, response_latched.data, expected, expect_error);
            @(posedge clk);
            @(negedge clk);
            rsp_ready = 0;
            req = '0;
        end
    endtask

    integer before_hit;
    initial begin
        repeat (4) @(negedge clk);
        rst_n = 1;
        wait (dut.cache.state == 3'd1);

        request(32'h80000024, 0, 0, 0, word_at(32'h80000024));
        before_hit = downstream;
        request(32'h80000024, 0, 0, 0, word_at(32'h80000024));
        if (downstream != before_hit) $fatal(1, "cached hit accessed downstream memory");
        request(32'h80000028, 1, 32'h12345678, 0, 0);
        before_hit = downstream;
        request(32'h80000028, 0, 0, 0, 32'h12345678);
        if (downstream != before_hit) $fatal(1, "write-through update missed in cache");

        request(32'h60000010, 0, 0, 0, word_at(32'h60000010));
        request(32'h5fffffff, 0, 0, 0, word_at(32'h5fffffff));
        request(32'h64000000, 0, 0, 0, word_at(32'h64000000));
        request(32'h81000000, 0, 0, 0, word_at(32'h81000000));
        request(32'h63fffffc, 0, 0, 0, word_at(32'h63fffffc));
        request(32'h80fffffc, 0, 0, 0, word_at(32'h80fffffc));
        request(32'h60000010, 1, 32'h12345678, 0, 0);

        request(32'h80000080, 0, 0, 1, 0);
        request(32'h80000080, 0, 0, 0, word_at(32'h80000080));

        // Reset after a cached refill request has reached downstream memory.
        // No stale response may escape after reset; the retry must refill anew.
        before_hit = downstream;
        @(negedge clk);
        req.addr = 32'h800000c0;
        req.write = 0;
        req.strb = 0;
        req.data = 0;
        req.len = 0;
        req_valid = 1;
        mem_ready = 1;
        do @(posedge clk); while (!req_ready);
        @(negedge clk);
        req_valid = 0;
        wait (downstream != before_hit);
        @(negedge clk);
        mem_ready = 0;
        rst_n = 0;
        repeat (3) @(negedge clk);
        rst_n = 1;
        wait (dut.cache.state == 3'd1);
        if (rsp_valid || dut.busy) $fatal(1, "reset did not cancel outstanding cache transaction");
        request(32'h800000c0, 0, 0, 0, word_at(32'h800000c0));

        // FENCE.I must acknowledge only after invalidating the cache; the next
        // read of the line must miss rather than return its former cached value.
        before_hit = downstream;
        @(negedge clk);
        invalidate = 1;
        wait (invalidate_done);
        @(negedge clk);
        invalidate = 0;
        wait (dut.cache.state == 3'd1);
        request(32'h80000024, 0, 0, 0, word_at(32'h80000024));
        if (downstream != before_hit + 1)
            $fatal(1, "FENCE.I did not force a cache miss");

        $display("PASS tb_cache_port: downstream=%0d", downstream);
        $finish;
    end

    initial begin
        repeat (200000) @(posedge clk);
        $fatal(1, "cache_port watchdog");
    end
endmodule
