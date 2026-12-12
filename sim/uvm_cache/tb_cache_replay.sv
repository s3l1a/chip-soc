`timescale 1ns/1ps
// Replay is a coverage adapter, not an independent oracle. UVM must pass first,
// and every output of this second instance of the real RTL must match its trace.
`celldefine
module tb_cache_replay;
    logic clk = 0;
    always #5 clk = !clk;
    logic rst_n = 0;
    logic req_valid, req_ready, req_write, rsp_valid, rsp_ready, rsp_error, rsp_last;
    logic [31:0] req_addr, req_wdata, rsp_rdata;
    logic [3:0] req_wstrb;
    logic fence_valid, fence_ready, fence_done;
    logic mem_req_valid, mem_req_ready, mem_req_write;
    logic [31:0] mem_req_addr, mem_req_wdata, mem_rsp_rdata;
    logic [3:0] mem_req_wstrb;
    logic [2:0] mem_req_len;
    logic mem_rsp_valid, mem_rsp_ready, mem_rsp_error, mem_rsp_last;
    logic [108:0] stimulus;
    logic [111:0] expected;
    wire [111:0] actual = {req_ready, rsp_valid, rsp_rdata, rsp_error, rsp_last,
        fence_ready, fence_done, mem_req_valid, mem_req_addr, mem_req_write,
        mem_req_wstrb, mem_req_wdata, mem_req_len, mem_rsp_ready};
    direct_mapped_cache dut (.*);
    integer fd, fields, cycles = 0;
    string path;
    initial begin
        if (!$value$plusargs("CACHE_TRACE=%s", path)) $fatal(1, "Missing CACHE_TRACE");
        fd = $fopen(path, "r");
        if (!fd) $fatal(1, "Missing replay trace");
        while (!$feof(fd)) begin
            fields = $fscanf(fd, "%h %h\n", stimulus, expected);
            if (fields != 2) $fatal(1, "Malformed replay row %0d", cycles);
            {rst_n, req_valid, req_addr, req_write, req_wstrb, req_wdata,
             rsp_ready, fence_valid, mem_req_ready, mem_rsp_valid, mem_rsp_rdata,
             mem_rsp_error, mem_rsp_last} = stimulus;
            @(posedge clk);
            if (actual !== expected)
                $fatal(1, "Replay mismatch cycle %0d: actual=%h expected=%h", cycles, actual, expected);
            cycles++;
            @(negedge clk);
        end
        $fclose(fd);
        if (cycles < 512) $fatal(1, "Empty or truncated replay");
        $display("CACHE_REPLAY_PASS cycles=%0d", cycles);
        $finish;
    end
endmodule
`endcelldefine
