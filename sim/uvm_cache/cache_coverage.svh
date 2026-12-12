// Functional Coverage Subscriber (cache_coverage extends uvm_subscriber)
// Covers operations, write strobes, cache outcomes, set/word corners,
// backpressure, hazards, error paths, and cross-coverage.

`uvm_analysis_imp_decl(_cov_mem)

class cache_coverage extends uvm_subscriber #(cache_cpu_item);
    `uvm_component_utils(cache_coverage)

    uvm_analysis_imp_cov_mem #(cache_mem_item, cache_coverage) mem_export;
    virtual cache_cpu_if cpu_vif;

    // Shadow cache tag/valid state to classify transaction outcomes & hazards
    bit          shadow_valid       [512];
    logic [17:0] shadow_tag         [512];
    bit          valid_before_fence [512];
    logic [17:0] tag_before_fence   [512];
    bit          after_fence_window;

    // Per-set tag history for A -> B -> A thrashing detection
    bit          hist_valid_1 [512];
    logic [17:0] hist_tag_1   [512]; // Most recent allocated tag on set
    bit          hist_valid_2 [512];
    logic [17:0] hist_tag_2   [512]; // Previous allocated tag on set

    // Track last failed refill / failed write address for clean re-miss verification
    bit          last_refill_failed;
    logic [8:0]  last_failed_refill_set;
    logic [17:0] last_failed_refill_tag;

    bit          last_write_hit_failed;
    logic [8:0]  last_failed_write_set;
    logic [17:0] last_failed_write_tag;

    // Previous transaction tracking for write-hit -> immediate read-hit to same word
    bit          prev_was_clean_write_hit;
    logic [31:0] prev_write_hit_addr;

    // Pending downstream memory transactions observed before CPU response completion
    cache_mem_item mem_q[$];

    // Sampled variables for covergroups
    cache_op_e      cov_op;
    cache_outcome_e cov_outcome;
    bit             cov_is_hit;
    logic [3:0]     cov_wstrb;
    logic [8:0]     cov_set;
    logic [2:0]     cov_word_offset;
    bit             cov_cpu_req_stall;
    bit             cov_cpu_rsp_stall;
    bit             cov_mem_req_stall;
    int unsigned    cov_mem_inter_beat_gap;
    bit             cov_any_backpressure;

    // Hazard flags sampled on transaction completion
    bit             cov_raw_write_hit_to_read_hit;
    bit             cov_tag_thrash_aba;
    bit             cov_fence_then_miss_cached;

    // Error path flags sampled on transaction completion
    int             cov_refill_err_beat;      // -1: none, 0..7: beat index
    bit             cov_refill_early_term;
    bit             cov_remiss_after_refill_err;
    bit             cov_write_err;
    bit             cov_remiss_after_write_err;

    // 1. Core operation, strobe, outcome, set/word corner, and cross covergroup
    covergroup cg_cache_core;
        option.per_instance = 1;

        cp_op: coverpoint cov_op {
            bins read_op  = {READ};
            bins write_op = {WRITE};
            bins fence_op = {FENCE};
        }

        cp_op_rw: coverpoint cov_op iff (cov_op != FENCE) {
            bins read_op  = {READ};
            bins write_op = {WRITE};
        }

        cp_wstrb: coverpoint cov_wstrb iff (cov_op == WRITE) {
            bins full_word      = {4'hF};
            bins byte_0         = {4'h1};
            bins byte_1         = {4'h2};
            bins byte_2         = {4'h4};
            bins byte_3         = {4'h8};
            bins half_low       = {4'h3};
            bins half_high      = {4'hC};
            bins zero_strobe    = {4'h0};
            bins other_partial  = {4'h5, 4'h6, 4'h7, 4'h9, 4'hA, 4'hB, 4'hD, 4'hE};
        }

        cp_outcome: coverpoint cov_outcome iff (cov_op != FENCE) {
            bins read_hit            = {READ_HIT};
            bins read_miss_refill    = {READ_MISS_REFILL};
            bins write_hit_update    = {WRITE_HIT_UPDATE};
            bins write_miss_no_alloc = {WRITE_MISS_NO_ALLOC};
        }

        cp_hit_miss: coverpoint cov_is_hit iff (cov_op != FENCE) {
            bins hit  = {1'b1};
            bins miss = {1'b0};
        }

        cp_set_corner: coverpoint cov_set iff (cov_op != FENCE) {
            bins set_0        = {9'd0};
            bins set_511      = {9'd511};
            bins set_interior = {[9'd1:9'd510]};
        }

        cp_word_offset: coverpoint cov_word_offset iff (cov_op != FENCE) {
            bins word_0 = {3'd0};
            bins word_1 = {3'd1};
            bins word_2 = {3'd2};
            bins word_3 = {3'd3};
            bins word_4 = {3'd4};
            bins word_5 = {3'd5};
            bins word_6 = {3'd6};
            bins word_7 = {3'd7};
        }

        // Critical requested word offset during an 8-word READ_MISS_REFILL
        cp_refill_critical_word: coverpoint cov_word_offset iff (cov_outcome == READ_MISS_REFILL) {
            bins crit_word_0 = {3'd0};
            bins crit_word_1 = {3'd1};
            bins crit_word_2 = {3'd2};
            bins crit_word_3 = {3'd3};
            bins crit_word_4 = {3'd4};
            bins crit_word_5 = {3'd5};
            bins crit_word_6 = {3'd6};
            bins crit_word_7 = {3'd7};
        }

        cp_backpressure: coverpoint cov_any_backpressure iff (cov_op != FENCE) {
            bins no_bp   = {1'b0};
            bins with_bp = {1'b1};
        }

        // Key cross-coverage: op x outcome (hit/miss) x backpressure, and outcome x backpressure
        cx_op_outcome_bp: cross cp_op_rw, cp_hit_miss, cp_backpressure iff (cov_op != FENCE);
        cx_outcome_bp:    cross cp_outcome, cp_backpressure iff (cov_op != FENCE);

        // Key cross-coverage: word_offset x outcome (including all 8 word offsets on read_miss)
        cx_word_offset_outcome: cross cp_word_offset, cp_outcome iff (cov_op != FENCE);
    endgroup

    // 2. Backpressure & hazard covergroup
    covergroup cg_cache_hazards;
        option.per_instance = 1;

        cp_cpu_req_stall: coverpoint cov_cpu_req_stall {
            bins no_stall = {1'b0};
            bins stalled  = {1'b1};
        }

        cp_cpu_rsp_stall: coverpoint cov_cpu_rsp_stall iff (cov_op != FENCE) {
            bins no_stall = {1'b0};
            bins stalled  = {1'b1};
        }

        cp_mem_req_stall: coverpoint cov_mem_req_stall iff (cov_outcome == READ_MISS_REFILL || cov_op == WRITE) {
            bins no_stall = {1'b0};
            bins stalled  = {1'b1};
        }

        cp_mem_beat_gap: coverpoint cov_mem_inter_beat_gap iff (cov_outcome == READ_MISS_REFILL) {
            bins zero_gap       = {0};
            bins single_cycle   = {1};
            bins multi_cycle    = {[2:32]};
        }

        cp_raw_write_to_read_hit: coverpoint cov_raw_write_hit_to_read_hit {
            bins observed = {1'b1};
        }

        cp_tag_thrash_aba: coverpoint cov_tag_thrash_aba {
            bins observed = {1'b1};
        }

        cp_fence_then_miss: coverpoint cov_fence_then_miss_cached {
            bins observed = {1'b1};
        }
    endgroup

    // 3. Error paths covergroup
    covergroup cg_cache_errors;
        option.per_instance = 1;

        cp_refill_err_beat: coverpoint cov_refill_err_beat iff (cov_outcome == READ_MISS_REFILL) {
            bins clean_refill     = {-1};
            bins err_beat_0       = {0};
            bins err_beat_middle  = {[1:6]};
            bins err_beat_7       = {7};
        }

        cp_refill_early_term: coverpoint cov_refill_early_term iff (cov_outcome == READ_MISS_REFILL) {
            bins full_8_beats     = {1'b0};
            bins early_terminated = {1'b1};
        }

        cp_remiss_after_refill_err: coverpoint cov_remiss_after_refill_err {
            bins observed = {1'b1};
        }

        cp_write_err: coverpoint cov_write_err iff (cov_op == WRITE) {
            bins clean_write = {1'b0};
            bins write_error = {1'b1};
        }

        cp_remiss_after_write_err: coverpoint cov_remiss_after_write_err {
            bins observed = {1'b1};
        }
    endgroup

    function new(string name = "cache_coverage", uvm_component parent = null);
        super.new(name, parent);
        mem_export       = new("mem_export", this);
        cg_cache_core    = new();
        cg_cache_hazards = new();
        cg_cache_errors  = new();
        reset_shadow_state();
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        void'(uvm_config_db#(virtual cache_cpu_if)::get(this, "", "vif", cpu_vif));
    endfunction

    function void reset_shadow_state();
        for (int i = 0; i < 512; i++) begin
            shadow_valid[i]       = 1'b0;
            valid_before_fence[i] = 1'b0;
            hist_valid_1[i]       = 1'b0;
            hist_valid_2[i]       = 1'b0;
        end
        after_fence_window       = 1'b0;
        last_refill_failed       = 1'b0;
        last_write_hit_failed    = 1'b0;
        prev_was_clean_write_hit = 1'b0;
        mem_q.delete();
    endfunction

    virtual task run_phase(uvm_phase phase);
        if (cpu_vif != null) begin
            forever begin
                @(negedge cpu_vif.rst_n);
                reset_shadow_state();
                @(posedge cpu_vif.rst_n);
            end
        end
    endtask

    virtual function void write_cov_mem(cache_mem_item item);
        cache_mem_item cloned;
        $cast(cloned, item.clone());
        mem_q.push_back(cloned);
    endfunction

    virtual function void write(cache_cpu_item t);
        logic [8:0]    s;
        logic [17:0]   tg;
        logic [2:0]    w;
        bit            hit;
        cache_mem_item m;
        bit            has_m;

        cov_op                         = t.op;
        cov_wstrb                      = t.wstrb;
        cov_set                        = t.get_set();
        cov_word_offset                = t.get_word_offset();
        cov_cpu_req_stall              = (t.req_stall_cycles > 0);
        cov_cpu_rsp_stall              = (t.rsp_stall_cycles > 0);
        cov_mem_req_stall              = 1'b0;
        cov_mem_inter_beat_gap         = 0;
        cov_raw_write_hit_to_read_hit  = 1'b0;
        cov_tag_thrash_aba             = 1'b0;
        cov_fence_then_miss_cached     = 1'b0;
        cov_refill_err_beat            = -1;
        cov_refill_early_term          = 1'b0;
        cov_remiss_after_refill_err    = 1'b0;
        cov_write_err                  = 1'b0;
        cov_remiss_after_write_err     = 1'b0;

        if (t.op == FENCE) begin
            cov_outcome          = FENCE_SWEEP;
            cov_is_hit           = 1'b0;
            cov_any_backpressure = cov_cpu_req_stall;

            // Snapshot valid lines before fence so we can detect post-fence misses on them
            for (int i = 0; i < 512; i++) begin
                valid_before_fence[i] = shadow_valid[i];
                tag_before_fence[i]   = shadow_tag[i];
                shadow_valid[i]       = 1'b0;
            end
            after_fence_window       = 1'b1;
            prev_was_clean_write_hit = 1'b0;
            mem_q.delete();

            cg_cache_core.sample();
            cg_cache_hazards.sample();
            return;
        end

        s   = t.get_set();
        tg  = t.get_tag();
        w   = t.get_word_offset();
        hit = shadow_valid[s] && (shadow_tag[s] == tg);
        cov_is_hit = hit;

        has_m = (mem_q.size() > 0);
        if (has_m) begin
            m = mem_q.pop_front();
            cov_mem_req_stall      = (m.req_stall_cycles > 0);
            cov_mem_inter_beat_gap = m.max_inter_beat_gap;
        end

        cov_any_backpressure = cov_cpu_req_stall || cov_cpu_rsp_stall ||
                               cov_mem_req_stall || (cov_mem_inter_beat_gap > 0);

        if (t.op == READ) begin
            if (hit) begin
                cov_outcome = READ_HIT;
                if (prev_was_clean_write_hit && (t.addr == prev_write_hit_addr)) begin
                    cov_raw_write_hit_to_read_hit = 1'b1;
                end
            end else begin
                bit refill_err;
                cov_outcome = READ_MISS_REFILL;

                // Check post-fence miss on a line that was cached prior to FENCE
                if (after_fence_window && valid_before_fence[s] && (tag_before_fence[s] == tg)) begin
                    cov_fence_then_miss_cached = 1'b1;
                    valid_before_fence[s]      = 1'b0;
                end

                // Check clean re-miss after a previous failed refill on the same line
                if (has_m && !m.any_error && m.num_beats == 8 &&
                    last_refill_failed && (s == last_failed_refill_set) && (tg == last_failed_refill_tag)) begin
                    cov_remiss_after_refill_err = 1'b1;
                    last_refill_failed          = 1'b0;
                end

                // Check clean re-miss after a previous failed write-hit invalidated the line
                if (has_m && !m.any_error && m.num_beats == 8 &&
                    last_write_hit_failed && (s == last_failed_write_set) && (tg == last_failed_write_tag)) begin
                    cov_remiss_after_write_err = 1'b1;
                    last_write_hit_failed      = 1'b0;
                end

                refill_err = has_m && ((m.any_error === 1'b1) || (m.num_beats != 8));
                if (refill_err) begin
                    cov_refill_err_beat    = m.first_error_beat;
                    cov_refill_early_term  = (m.terminated_early === 1'b1);
                    shadow_valid[s]        = 1'b0;
                    last_refill_failed     = 1'b1;
                    last_failed_refill_set = s;
                    last_failed_refill_tag = tg;
                end else begin
                    // Check tag thrashing A -> B -> A on set s
                    if (hist_valid_1[s] && hist_valid_2[s] &&
                        (hist_tag_1[s] != tg) && (hist_tag_2[s] == tg)) begin
                        cov_tag_thrash_aba = 1'b1;
                    end
                    if (!hist_valid_1[s] || (hist_tag_1[s] != tg)) begin
                        hist_valid_2[s] = hist_valid_1[s];
                        hist_tag_2[s]   = hist_tag_1[s];
                        hist_valid_1[s] = 1'b1;
                        hist_tag_1[s]   = tg;
                    end
                    shadow_valid[s] = 1'b1;
                    shadow_tag[s]   = tg;
                end
            end
            prev_was_clean_write_hit = 1'b0;
        end else if (t.op == WRITE) begin
            bit w_err;
            w_err         = has_m && (m.any_error === 1'b1);
            cov_write_err = w_err;

            if (hit) begin
                cov_outcome = WRITE_HIT_UPDATE;
                if (w_err) begin
                    shadow_valid[s]           = 1'b0;
                    last_write_hit_failed     = 1'b1;
                    last_failed_write_set     = s;
                    last_failed_write_tag     = tg;
                    prev_was_clean_write_hit  = 1'b0;
                end else begin
                    prev_was_clean_write_hit  = 1'b1;
                    prev_write_hit_addr       = t.addr;
                end
            end else begin
                cov_outcome              = WRITE_MISS_NO_ALLOC;
                prev_was_clean_write_hit = 1'b0;
            end
        end

        cg_cache_core.sample();
        cg_cache_hazards.sample();
        cg_cache_errors.sample();
    endfunction

    virtual function void report_phase(uvm_phase phase);
        real core_cov, haz_cov, err_cov, avg_cov;
        super.report_phase(phase);
        core_cov = cg_cache_core.get_inst_coverage();
        haz_cov  = cg_cache_hazards.get_inst_coverage();
        err_cov  = cg_cache_errors.get_inst_coverage();
        avg_cov  = (core_cov + haz_cov + err_cov) / 3.0;
        `uvm_info("COV_SUMMARY",
                  $sformatf("Functional Coverage: cg_cache_core=%0.2f%% cg_cache_hazards=%0.2f%% cg_cache_errors=%0.2f%% (overall=%0.2f%%)",
                            core_cov, haz_cov, err_cov, avg_cov),
                  UVM_LOW)
    endfunction
endclass
