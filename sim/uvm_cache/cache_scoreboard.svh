// Cycle-Independent Golden Scoreboard modeling direct_mapped_cache's exact contract.

`uvm_analysis_imp_decl(_cpu)
`uvm_analysis_imp_decl(_mem)
`uvm_analysis_imp_decl(_mem_req)

class cache_scoreboard extends uvm_scoreboard;
    `uvm_component_utils(cache_scoreboard)

    uvm_analysis_imp_cpu #(cache_cpu_item, cache_scoreboard) cpu_export;
    uvm_analysis_imp_mem #(cache_mem_item, cache_scoreboard) mem_export;
    uvm_analysis_imp_mem_req #(cache_mem_item, cache_scoreboard) mem_request_export;

    virtual cache_cpu_if cpu_vif;

    // Golden cache state: 512 sets, 18-bit tag, 8 words (32B) per line
    bit          model_valid [512];
    logic [17:0] model_tag   [512];
    logic [31:0] model_data  [512][8];

    // Golden backing-memory truth indexed by 30-bit word address (byte_addr[31:2])
    logic [31:0] mem_truth [logic [29:0]];

    // Queue of observed downstream memory transactions waiting to be paired with CPU items
    cache_mem_item observed_mem_q[$];

    // Scoreboard counters
    int unsigned total_cpu_tx      = 0;
    int unsigned read_hit_cnt      = 0;
    int unsigned read_miss_cnt     = 0;
    int unsigned write_hit_cnt     = 0;
    int unsigned write_miss_cnt    = 0;
    int unsigned fence_cnt         = 0;
    int unsigned refill_error_cnt  = 0;
    int unsigned write_error_cnt   = 0;
    int unsigned mismatch_cnt      = 0;

    // Negative self-test support (+UVM_SCOREBOARD_NEG_TEST)
    bit neg_test_mode     = 1'b0;
    bit neg_test_injected = 1'b0;

    function new(string name = "cache_scoreboard", uvm_component parent = null);
        super.new(name, parent);
        cpu_export = new("cpu_export", this);
        mem_export = new("mem_export", this);
        mem_request_export = new("mem_request_export", this);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if ($test$plusargs("UVM_SCOREBOARD_NEG_TEST")) begin
            neg_test_mode = 1'b1;
            `uvm_info("SB_NEG_TEST", "Scoreboard negative self-check enabled via +UVM_SCOREBOARD_NEG_TEST", UVM_LOW)
        end
        void'(uvm_config_db#(virtual cache_cpu_if)::get(this, "", "vif", cpu_vif));
        invalidate_cache_model();
    endfunction

    function void invalidate_cache_model();
        for (int i = 0; i < 512; i++) begin
            model_valid[i] = 1'b0;
        end
    endfunction

    function logic [31:0] get_mem_truth(logic [29:0] word_addr);
        if (mem_truth.exists(word_addr)) begin
            return mem_truth[word_addr];
        end else begin
            return cache_default_mem_word(word_addr);
        end
    endfunction

    function void set_mem_truth(logic [29:0] word_addr, logic [31:0] data, logic [3:0] strb);
        logic [31:0] cur;
        cur = get_mem_truth(word_addr);
        for (int lane = 0; lane < 4; lane++) begin
            if (strb[lane]) begin
                cur[lane*8 +: 8] = data[lane*8 +: 8];
            end
        end
        mem_truth[word_addr] = cur;
    endfunction

    virtual task run_phase(uvm_phase phase);
        if (cpu_vif != null) begin
            forever begin
                @(negedge cpu_vif.rst_n);
                `uvm_info("SB_RST", "Reset detected: clearing golden cache valid state and in-flight downstream queue", UVM_MEDIUM)
                invalidate_cache_model();
                observed_mem_q.delete();
                @(posedge cpu_vif.rst_n);
            end
        end
    endtask

    // Memory writes commit at downstream acceptance, including writes whose
    // response is subsequently cancelled by coherent reset.
    virtual function void write_mem_req(cache_mem_item item);
        if (item.write === 1'b1)
            set_mem_truth(item.addr[31:2], item.wdata, item.wstrb);
    endfunction

    virtual function void write_mem(cache_mem_item item);
        cache_mem_item cloned;
        $cast(cloned, item.clone());
        observed_mem_q.push_back(cloned);
    endfunction

    virtual function void write_cpu(cache_cpu_item item);
        logic [8:0]  set_idx;
        logic [17:0] tag;
        logic [2:0]  word_off;
        bit          is_hit;

        total_cpu_tx++;

        // 1. Handle FENCE invalidation
        if (item.op == FENCE) begin
            fence_cnt++;
            if (observed_mem_q.size() != 0) begin
                mismatch_cnt++;
                `uvm_error("SB_FENCE_MEM_REQ",
                           $sformatf("FENCE unexpectedly generated %0d downstream mem_req(s)",
                                     observed_mem_q.size()))
                observed_mem_q.delete();
            end
            if (item.latency_cycles != 512) begin
                mismatch_cnt++;
                `uvm_error("SB_FENCE_LATENCY",
                           $sformatf("FENCE sweep took %0d cycles, expected exactly 512",
                                     item.latency_cycles))
            end
            invalidate_cache_model();
            return;
        end

        if (item.addr[1:0] != 2'b00) begin
            mismatch_cnt++;
            `uvm_error("SB_ALIGN", $sformatf("Unaligned CPU request addr=0x%08h", item.addr))
        end

        set_idx  = item.get_set();
        tag      = item.get_tag();
        word_off = item.get_word_offset();
        is_hit   = model_valid[set_idx] && (model_tag[set_idx] == tag);

        // 2. Handle CPU READ
        if (item.op == READ) begin
            logic [31:0] expected_rdata;
            bit          expected_err;

            if (is_hit) begin
                read_hit_cnt++;
                if (observed_mem_q.size() != 0) begin
                    mismatch_cnt++;
                    `uvm_error("SB_READ_HIT_MEM_REQ",
                               $sformatf("READ HIT at addr=0x%08h (set=%0d tag=0x%05h) unexpectedly issued %0d downstream mem_req(s)",
                                         item.addr, set_idx, tag, observed_mem_q.size()))
                    observed_mem_q.delete();
                end
                expected_err   = 1'b0;
                expected_rdata = model_data[set_idx][word_off];

                // Cross-check cache residency model against backing-memory truth
                if (expected_rdata !== get_mem_truth(item.addr[31:2])) begin
                    mismatch_cnt++;
                    `uvm_error("SB_COHERENCE_BUG",
                               $sformatf("Internal model coherence mismatch at addr=0x%08h: cache_model=0x%08h mem_truth=0x%08h",
                                         item.addr, expected_rdata, get_mem_truth(item.addr[31:2])))
                end
            end else begin
                // READ MISS -> must have issued exactly 1 downstream 8-word refill request
                read_miss_cnt++;
                if (observed_mem_q.size() != 1) begin
                    mismatch_cnt++;
                    `uvm_error("SB_READ_MISS_MEM_REQ",
                               $sformatf("READ MISS at addr=0x%08h (set=%0d tag=0x%05h) expected 1 downstream refill mem_req, observed %0d",
                                         item.addr, set_idx, tag, observed_mem_q.size()))
                    expected_err   = item.error;
                    expected_rdata = get_mem_truth(item.addr[31:2]);
                    observed_mem_q.delete();
                end else begin
                    cache_mem_item m = observed_mem_q.pop_front();
                    logic [31:0] expected_line_addr = {item.addr[31:5], 5'b00000};
                    bit          refill_failed;

                    if (m.write !== 1'b0 || m.len !== 3'd7 || m.addr !== expected_line_addr ||
                        m.wstrb !== 4'h0 || m.wdata !== 32'h0) begin
                        mismatch_cnt++;
                        `uvm_error("SB_REFILL_REQ_PAYLOAD",
                                   $sformatf("READ MISS at addr=0x%08h issued malformed refill request: %s",
                                             item.addr, m.convert2string()))
                    end

                    // Direct-mapped cache writes data_ram beats during REFILL and clears valid_ram
                    // in LOOKUP on a read miss. Update model_data for all received beats.
                    for (int unsigned b = 0; b < m.num_beats && b < 8; b++) begin
                        logic [29:0] beat_word_addr = expected_line_addr[31:2] + 30'(b);
                        logic [31:0] truth_beat     = get_mem_truth(beat_word_addr);
                        if (m.rdata_beats[b] !== truth_beat) begin
                            mismatch_cnt++;
                            `uvm_error("SB_MEM_BEAT_DATA",
                                       $sformatf("Downstream beat %0d data 0x%08h != backing truth 0x%08h at line 0x%08h",
                                                 b, m.rdata_beats[b], truth_beat, expected_line_addr))
                        end
                        model_data[set_idx][b] = m.rdata_beats[b];
                    end

                    refill_failed = (m.any_error === 1'b1) || (m.num_beats != 8);
                    if (refill_failed) begin
                        refill_error_cnt++;
                        expected_err        = 1'b1;
                        expected_rdata      = 32'h0000_0000;
                        // Failed refill MUST NOT leave a valid line (and must have invalidated any prior valid tag)
                        model_valid[set_idx] = 1'b0;
                    end else begin
                        expected_err        = 1'b0;
                        expected_rdata      = model_data[set_idx][word_off];
                        model_valid[set_idx] = 1'b1;
                        model_tag[set_idx]   = tag;
                    end
                end
            end

            // Intentional scoreboard fault injection for +UVM_SCOREBOARD_NEG_TEST
            if (neg_test_mode && !neg_test_injected) begin
                neg_test_injected = 1'b1;
                expected_rdata    = expected_rdata ^ 32'hDEAD_BEEF;
                `uvm_info("SB_NEG_TEST",
                          $sformatf("Injecting intentional expected_rdata corruption at addr=0x%08h", item.addr),
                          UVM_LOW)
            end

            if (item.error !== expected_err || item.rdata !== expected_rdata) begin
                mismatch_cnt++;
                `uvm_error("SB_DATA_MISMATCH",
                           $sformatf("READ mismatch at addr=0x%08h (hit=%0b set=%0d tag=0x%05h word=%0d): got rdata=0x%08h err=%0b, expected rdata=0x%08h err=%0b",
                                     item.addr, is_hit, set_idx, tag, word_off,
                                     item.rdata, item.error, expected_rdata, expected_err))
            end
        end

        // 3. Handle CPU WRITE (write-through, write-no-allocate)
        else if (item.op == WRITE) begin
            bit expected_err;

            if (is_hit) begin
                write_hit_cnt++;
            end else begin
                write_miss_cnt++;
            end

            if (observed_mem_q.size() != 1) begin
                mismatch_cnt++;
                `uvm_error("SB_WRITE_MEM_REQ",
                           $sformatf("WRITE at addr=0x%08h (hit=%0b) expected 1 write-through mem_req, observed %0d",
                                     item.addr, is_hit, observed_mem_q.size()))
                expected_err = item.error;
                observed_mem_q.delete();
            end else begin
                cache_mem_item m = observed_mem_q.pop_front();
                if (m.write !== 1'b1 || m.len !== 3'd0 || m.addr !== item.addr ||
                    m.wstrb !== item.wstrb || m.wdata !== item.wdata || m.num_beats != 1) begin
                    mismatch_cnt++;
                    `uvm_error("SB_WRITE_REQ_PAYLOAD",
                               $sformatf("WRITE at addr=0x%08h issued mismatched downstream write-through: %s (cpu wstrb=0x%01h wdata=0x%08h)",
                                         item.addr, m.convert2string(), item.wstrb, item.wdata))
                end

                // Update backing-memory truth on enabled byte lanes
                // Backing truth was updated at the observed request handshake.

                expected_err = (m.any_error === 1'b1);
                if (expected_err) begin
                    write_error_cnt++;
                end

                if (is_hit) begin
                    if (!expected_err) begin
                        // Write hit with clean response updates enabled byte lanes in cache data_ram
                        for (int lane = 0; lane < 4; lane++) begin
                            if (item.wstrb[lane]) begin
                                model_data[set_idx][word_off][lane*8 +: 8] = item.wdata[lane*8 +: 8];
                            end
                        end
                    end else begin
                        // Failed write on a cached hit invalidates the line
                        model_valid[set_idx] = 1'b0;
                    end
                end
                // On write miss (!is_hit): write-no-allocate leaves model_valid, model_tag,
                // and model_data for set_idx completely untouched.
            end

            if (item.error !== expected_err || item.rdata !== 32'h0000_0000) begin
                mismatch_cnt++;
                `uvm_error("SB_WRITE_RSP_MISMATCH",
                           $sformatf("WRITE response mismatch at addr=0x%08h (hit=%0b): got rdata=0x%08h err=%0b, expected rdata=0x00000000 err=%0b",
                                     item.addr, is_hit, item.rdata, item.error, expected_err))
            end
        end
    endfunction

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (observed_mem_q.size() != 0) begin
            mismatch_cnt++;
            `uvm_error("SB_ORPHAN_MEM_TX",
                       $sformatf("%0d downstream memory transaction(s) remained unpaired at end of test",
                                 observed_mem_q.size()))
        end
        if (total_cpu_tx == 0) begin
            mismatch_cnt++;
            `uvm_error("SB_EMPTY_TEST", "Scoreboard observed 0 CPU transactions!")
        end
    endfunction

    virtual function void report_phase(uvm_phase phase);
        super.report_phase(phase);
        `uvm_info("SB_SUMMARY",
                  $sformatf("Scoreboard Summary: total_cpu_tx=%0d (read_hit=%0d read_miss=%0d write_hit=%0d write_miss=%0d fence=%0d refill_err=%0d write_err=%0d mismatches=%0d)",
                            total_cpu_tx, read_hit_cnt, read_miss_cnt,
                            write_hit_cnt, write_miss_cnt, fence_cnt,
                            refill_error_cnt, write_error_cnt, mismatch_cnt),
                  UVM_LOW)
    endfunction
endclass
