// Modular UVM 1.2 sequences for direct_mapped_cache verification.

class cache_base_seq extends uvm_sequence #(cache_cpu_item);
    `uvm_object_utils(cache_base_seq)

    cache_mem_cfg mem_cfg;

    function new(string name = "cache_base_seq");
        super.new(name);
    endfunction

    function logic [31:0] make_addr(logic [17:0] tag, logic [8:0] set_idx, logic [2:0] word_off);
        return {tag, set_idx, word_off, 2'b00};
    endfunction

    virtual task do_tx(
        input cache_op_e   op,
        input logic [31:0] addr        = 32'h8000_0000,
        input logic [31:0] wdata       = 32'h0,
        input logic [3:0]  wstrb       = 4'hF,
        input int unsigned req_dly     = 0,
        input int unsigned rsp_dly     = 0
    );
        cache_cpu_item item = cache_cpu_item::type_id::create("item");
        start_item(item);
        item.op                         = op;
        item.addr                       = addr;
        item.wdata                      = wdata;
        item.wstrb                      = (op == WRITE) ? wstrb : 4'h0;
        item.req_delay                  = req_dly;
        item.rsp_ready_delay            = rsp_dly;
        finish_item(item);
    endtask
endclass


// 1. Smoke sequence: directed read/write/hit/miss/strobes/boundary sets/fence + light random
class cache_one_seq extends cache_base_seq;
    `uvm_object_utils(cache_one_seq)
    cache_op_e operation = READ;
    logic [31:0] address = 32'h80000000;
    function new(string name = "cache_one_seq");
        super.new(name);
    endfunction
    task body();
        do_tx(operation, address, 32'hdecafbad, 4'h5, 0, 8);
    endtask
endclass

class cache_smoke_seq extends cache_base_seq;
    `uvm_object_utils(cache_smoke_seq)

    function new(string name = "cache_smoke_seq");
        super.new(name);
    endfunction

    virtual task body();
        logic [17:0] tag_a = 18'h20000;
        logic [17:0] tag_b = 18'h20001;

        // First request arrives while post-reset invalidation has a few cycles left (req_delay=0)
        do_tx(READ, make_addr(tag_a, 9'd0, 3'd7), 32'h0, 4'h0, 0, 0);

        // Read all 8 words of set 0 (should all be READ_HIT now)
        for (int w = 0; w < 8; w++) begin
            do_tx(READ, make_addr(tag_a, 9'd0, 3'(w)), 32'h0, 4'h0, 0, (w % 3));
        end

        // Exercise all 16 write strobes (4'h0..4'hF) on cached set 0 word 3, followed by read-hit
        for (int m = 0; m < 16; m++) begin
            do_tx(WRITE, make_addr(tag_a, 9'd0, 3'd3), 32'hA5A5_0000 | m[31:0], 4'(m), 0, (m % 2));
            do_tx(READ,  make_addr(tag_a, 9'd0, 3'd3), 32'h0, 4'h0, 0, 0);
        end

        // Write miss on set 0 with tag_b MUST NOT evict tag_a (write-no-allocate)
        do_tx(WRITE, make_addr(tag_b, 9'd0, 3'd3), 32'hCAFE_FEED, 4'hF, 0, 1);
        do_tx(READ,  make_addr(tag_a, 9'd0, 3'd3), 32'h0, 4'h0, 0, 0); // Must hit tag_a
        do_tx(READ,  make_addr(tag_b, 9'd0, 3'd3), 32'h0, 4'h0, 0, 0); // Must miss and refill tag_b

        // Exercise boundary set 511 and interior set 255
        do_tx(READ,  make_addr(tag_a, 9'd511, 3'd0), 32'h0, 4'h0, 0, 0);
        do_tx(WRITE, make_addr(tag_a, 9'd511, 3'd0), 32'h1122_3344, 4'h3, 0, 0);
        do_tx(READ,  make_addr(tag_a, 9'd511, 3'd0), 32'h0, 4'h0, 0, 0);

        do_tx(READ,  make_addr(tag_a, 9'd255, 3'd4), 32'h0, 4'h0, 0, 1);
        do_tx(READ,  make_addr(tag_a, 9'd255, 3'd4), 32'h0, 4'h0, 0, 0);

        // Issue FENCE and wait for its completion.
        do_tx(FENCE);
        // Re-access previously cached lines -> must miss after FENCE
        do_tx(READ,  make_addr(tag_b, 9'd0,   3'd3), 32'h0, 4'h0, 0, 0);
        do_tx(READ,  make_addr(tag_a, 9'd511, 3'd0), 32'h0, 4'h0, 0, 0);

        // Constrained-random traffic
        repeat (60) begin
            cache_cpu_item item = cache_cpu_item::type_id::create("rand_item");
            start_item(item);
            if (!item.randomize() with {
                op dist { READ := 55, WRITE := 45 };
                req_delay inside {[0:2]};
                rsp_ready_delay inside {[0:3]};
            }) begin
                `uvm_fatal("RAND_FAIL", "cache_smoke_seq randomization failed")
            end
            finish_item(item);
        end
    endtask
endclass


// 2. Thrash & Backpressure sequence: tag aliasing A->B->A, all critical words x outcomes x backpressure
class cache_thrash_backpressure_seq extends cache_base_seq;
    `uvm_object_utils(cache_thrash_backpressure_seq)

    function new(string name = "cache_thrash_backpressure_seq");
        super.new(name);
    endfunction

    virtual task body();
        logic [17:0] tag_a = 18'h20000;
        logic [17:0] tag_b = 18'h20001;
        logic [17:0] tag_c = 18'h20002;

        // Phase A: Zero-backpressure pass across all 8 word offsets and all 4 cache outcomes
        if (mem_cfg != null) begin
            mem_cfg.min_req_ready_delay = 0;
            mem_cfg.max_req_ready_delay = 0;
            mem_cfg.min_beat_delay      = 0;
            mem_cfg.max_beat_delay      = 0;
        end
        do_tx(FENCE);

        for (int w = 0; w < 8; w++) begin
            logic [8:0] s = 9'(w + 10);
            // 1. WRITE_MISS_NO_ALLOC at word offset w (no_bp)
            do_tx(WRITE, make_addr(tag_a, s, 3'(w)), 32'h5500_0000 | w[31:0], 4'hF, 0, 0);
            // 2. READ_MISS_REFILL with critical word offset w (no_bp)
            do_tx(READ,  make_addr(tag_a, s, 3'(w)), 32'h0, 4'h0, 0, 0);
            // 3. WRITE_HIT_UPDATE at word offset w (no_bp)
            do_tx(WRITE, make_addr(tag_a, s, 3'(w)), 32'hAA00_0000 | w[31:0], 4'hC, 0, 0);
            // 4. READ_HIT immediately after write-hit to same word (no_bp)
            do_tx(READ,  make_addr(tag_a, s, 3'(w)), 32'h0, 4'h0, 0, 0);
        end

        // Phase B: Single-cycle inter-beat gap pass (beat_delay == 1)
        if (mem_cfg != null) begin
            mem_cfg.min_req_ready_delay = 1;
            mem_cfg.max_req_ready_delay = 2;
            mem_cfg.min_beat_delay      = 1;
            mem_cfg.max_beat_delay      = 1;
        end
        for (int w = 0; w < 8; w++) begin
            logic [8:0] s = 9'(w + 20);
            do_tx(WRITE, make_addr(tag_a, s, 3'(w)), 32'h7700_0000 | w[31:0], 4'h3, 0, 2);
            do_tx(READ,  make_addr(tag_a, s, 3'(w)), 32'h0, 4'h0, 0, 2);
            do_tx(WRITE, make_addr(tag_a, s, 3'(w)), 32'h8800_0000 | w[31:0], 4'h5, 0, 2);
            do_tx(READ,  make_addr(tag_a, s, 3'(w)), 32'h0, 4'h0, 0, 2);
        end

        // Phase C: Multi-cycle inter-beat gaps and heavy simultaneous backpressure + A->B->A thrashing
        if (mem_cfg != null) begin
            mem_cfg.min_req_ready_delay = 0;
            mem_cfg.max_req_ready_delay = 6;
            mem_cfg.min_beat_delay      = 2;
            mem_cfg.max_beat_delay      = 5;
        end

        // Explicit A -> B -> A tag thrashing on sets 0, 1, 511
        begin
            logic [8:0] hot_sets[3] = '{9'd0, 9'd1, 9'd511};
            foreach (hot_sets[i]) begin
                logic [8:0] hs = hot_sets[i];
                do_tx(READ,  make_addr(tag_a, hs, 3'd2), 32'h0, 4'h0, 0, 1);
                do_tx(WRITE, make_addr(tag_a, hs, 3'd2), 32'h1357_2468, 4'hF, 0, 0);
                do_tx(READ,  make_addr(tag_b, hs, 3'd5), 32'h0, 4'h0, 0, 2);
                do_tx(READ,  make_addr(tag_a, hs, 3'd2), 32'h0, 4'h0, 0, 1);
                do_tx(READ,  make_addr(tag_c, hs, 3'd7), 32'h0, 4'h0, 0, 0);
                do_tx(READ,  make_addr(tag_b, hs, 3'd5), 32'h0, 4'h0, 0, 1);
            end
        end

        // Constrained-random thrashing with heavy CPU and memory backpressure
        if (mem_cfg != null) begin
            mem_cfg.min_req_ready_delay = 0;
            mem_cfg.max_req_ready_delay = 8;
            mem_cfg.min_beat_delay      = 0;
            mem_cfg.max_beat_delay      = 6;
        end

        for (int i = 0; i < 140; i++) begin
            cache_cpu_item item = cache_cpu_item::type_id::create("thrash_item");
            start_item(item);
            if (!item.randomize() with {
                op dist { READ := 52, WRITE := 44, FENCE := 4 };
                addr[31:14] inside {18'h20000, 18'h20001, 18'h20002};
                addr[13:5]  inside {9'd0, 9'd1, 9'd2, 9'd255, 9'd510, 9'd511};
                req_delay inside {[0:6]};
                rsp_ready_delay inside {[0:8]};
            }) begin
                `uvm_fatal("RAND_FAIL", "cache_thrash_backpressure_seq randomization failed")
            end
            finish_item(item);
        end
    endtask
endclass


// 3. Error & Fence sequence: targeted + randomized mem_rsp_error on beats 0..7, early termination,
// write errors, and interleaved fences proving zero cache poisoning.
class cache_error_fence_seq extends cache_base_seq;
    `uvm_object_utils(cache_error_fence_seq)

    function new(string name = "cache_error_fence_seq");
        super.new(name);
    endfunction

    virtual task body();
        logic [17:0] tag_a = 18'h20000;
        logic [17:0] tag_b = 18'h20001;

        if (mem_cfg == null) begin
            `uvm_fatal("NOCFG", "cache_error_fence_seq requires mem_cfg handle")
        end

        mem_cfg.min_req_ready_delay = 0;
        mem_cfg.max_req_ready_delay = 3;
        mem_cfg.min_beat_delay      = 0;
        mem_cfg.max_beat_delay      = 2;
        mem_cfg.rand_write_err_pct  = 0;
        mem_cfg.rand_refill_err_pct = 0;
        mem_cfg.err_q.delete();

        // Start from a clean invalidated cache
        do_tx(FENCE);

        // A. Directed refill error on each beat 0..7 (full 8-beat transfer with error on beat b),
        // followed immediately by a clean re-read of the same line to prove it was not allocated.
        for (int b = 0; b < 8; b++) begin
            logic [8:0] s = 9'(100 + b);
            mem_cfg.queue_refill_error(3'(b), 1'b0);
            do_tx(READ, make_addr(tag_a, s, 3'(b)), 32'h0, 4'h0, 0, 1);
            // Subsequent read to the same line must re-miss and refill cleanly
            do_tx(READ, make_addr(tag_a, s, 3'(b)), 32'h0, 4'h0, 0, 0);
            // And now it is cached, so a third read must hit
            do_tx(READ, make_addr(tag_a, s, 3'(b)), 32'h0, 4'h0, 0, 0);
        end

        // B. Early-terminated refill errors (mem_rsp_error=1 && mem_rsp_last=1 on beat 0, 3, 6)
        begin
            int early_beats[3] = '{0, 3, 6};
            foreach (early_beats[i]) begin
                int eb        = early_beats[i];
                logic [8:0] s = 9'(120 + i);
                mem_cfg.queue_refill_error(3'(eb), 1'b1);
                do_tx(READ, make_addr(tag_a, s, 3'(eb)), 32'h0, 4'h0, 0, 1);
                // Re-read must re-miss and refill cleanly
                do_tx(READ, make_addr(tag_a, s, 3'(eb)), 32'h0, 4'h0, 0, 0);
            end
        end

        // C. Verify a failed refill of Tag B on a set holding valid Tag A invalidates Tag A
        // (preventing partial Tag B data beats from poisoning Tag A!).
        begin
            logic [8:0] s = 9'd140;
            // Cache Tag A on set 140
            do_tx(READ, make_addr(tag_a, s, 3'd2), 32'h0, 4'h0, 0, 0);
            do_tx(READ, make_addr(tag_a, s, 3'd2), 32'h0, 4'h0, 0, 0); // Hit
            // Read Tag B on set 140 with a beat-5 refill error (beats 0..4 overwrote data_ram!)
            mem_cfg.queue_refill_error(3'd5, 1'b0);
            do_tx(READ, make_addr(tag_b, s, 3'd2), 32'h0, 4'h0, 0, 0);
            // Re-read Tag A on set 140 -> MUST re-miss and refill Tag A rather than returning Tag B's beat 2!
            do_tx(READ, make_addr(tag_a, s, 3'd2), 32'h0, 4'h0, 0, 0);
        end

        // D. Write error on a cached line (WRITE_HIT) must invalidate the cached line
        begin
            logic [8:0] s = 9'd150;
            do_tx(READ,  make_addr(tag_a, s, 3'd4), 32'h0, 4'h0, 0, 0);
            mem_cfg.queue_write_error();
            do_tx(WRITE, make_addr(tag_a, s, 3'd4), 32'hF00D_CAFE, 4'hF, 0, 1);
            // Next read to tag_a on set 150 must re-miss and fetch updated backing truth
            do_tx(READ,  make_addr(tag_a, s, 3'd4), 32'h0, 4'h0, 0, 0);
        end

        // E. Write error on an uncached line (WRITE_MISS) must NOT evict the valid tag on that set
        begin
            logic [8:0] s = 9'd151;
            do_tx(READ,  make_addr(tag_a, s, 3'd1), 32'h0, 4'h0, 0, 0);
            mem_cfg.queue_write_error();
            do_tx(WRITE, make_addr(tag_b, s, 3'd1), 32'hBAD0_1234, 4'hF, 0, 0);
            // Tag A must still be valid and hit!
            do_tx(READ,  make_addr(tag_a, s, 3'd1), 32'h0, 4'h0, 0, 0);
        end

        // F. Randomized error injection + interleaved fences
        mem_cfg.rand_refill_err_pct = 20;
        mem_cfg.rand_write_err_pct  = 20;

        for (int i = 0; i < 100; i++) begin
            cache_cpu_item item = cache_cpu_item::type_id::create("err_rand_item");
            start_item(item);
            if (!item.randomize() with {
                op dist { READ := 52, WRITE := 42, FENCE := 6 };
                addr[31:14] inside {18'h20000, 18'h20001};
                addr[13:5]  inside {9'd0, 9'd1, 9'd150, 9'd255, 9'd511};
                req_delay inside {[0:3]};
                rsp_ready_delay inside {[0:4]};
            }) begin
                `uvm_fatal("RAND_FAIL", "cache_error_fence_seq randomization failed")
            end
            finish_item(item);
        end

        // G. Disable error injection and verify clean recovery across all hot sets
        mem_cfg.rand_refill_err_pct = 0;
        mem_cfg.rand_write_err_pct  = 0;
        do_tx(FENCE);

        for (int i = 0; i < 40; i++) begin
            cache_cpu_item item = cache_cpu_item::type_id::create("recovery_item");
            start_item(item);
            if (!item.randomize() with {
                op dist { READ := 65, WRITE := 35 };
                addr[31:14] inside {18'h20000, 18'h20001};
                addr[13:5]  inside {9'd0, 9'd1, 9'd150, 9'd255, 9'd511};
                req_delay inside {[0:2]};
                rsp_ready_delay inside {[0:3]};
            }) begin
                `uvm_fatal("RAND_FAIL", "cache_error_fence_seq recovery randomization failed")
            end
            finish_item(item);
        end
    endtask
endclass


// 4. Full regression sequence combining all phases for comprehensive functional coverage
class cache_full_regression_seq extends cache_base_seq;
    `uvm_object_utils(cache_full_regression_seq)

    function new(string name = "cache_full_regression_seq");
        super.new(name);
    endfunction

    virtual task body();
        cache_smoke_seq               smoke_seq;
        cache_thrash_backpressure_seq thrash_seq;
        cache_error_fence_seq         err_seq;

        smoke_seq  = cache_smoke_seq::type_id::create("smoke_seq");
        thrash_seq = cache_thrash_backpressure_seq::type_id::create("thrash_seq");
        err_seq    = cache_error_fence_seq::type_id::create("err_seq");

        smoke_seq.mem_cfg  = mem_cfg;
        thrash_seq.mem_cfg = mem_cfg;
        err_seq.mem_cfg    = mem_cfg;

        smoke_seq.start(m_sequencer, this);
        thrash_seq.start(m_sequencer, this);
        err_seq.start(m_sequencer, this);
    endtask
endclass
