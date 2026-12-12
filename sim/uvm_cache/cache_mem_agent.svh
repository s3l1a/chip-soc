// Reactive Memory Slave Agent: Reactive Driver + Storage Model, Passive Monitor, and Agent container.

class cache_mem_driver extends uvm_driver #(cache_mem_item);
    `uvm_component_utils(cache_mem_driver)

    virtual cache_mem_if vif;
    cache_mem_cfg        cfg;

    // Backing memory associative array indexed by 30-bit word address (addr[31:2]).
    // Unwritten addresses return cache_default_mem_word(word_addr).
    logic [31:0] mem_storage [logic [29:0]];

    function new(string name = "cache_mem_driver", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual cache_mem_if)::get(this, "", "vif", vif)) begin
            `uvm_fatal("NOVIF", "cache_mem_driver: virtual cache_mem_if not found in uvm_config_db")
        end
        if (!uvm_config_db#(cache_mem_cfg)::get(this, "", "cfg", cfg)) begin
            cfg = cache_mem_cfg::type_id::create("cfg");
        end
    endfunction

    function logic [31:0] read_word(logic [29:0] word_addr);
        if (mem_storage.exists(word_addr)) begin
            return mem_storage[word_addr];
        end else begin
            return cache_default_mem_word(word_addr);
        end
    endfunction

    function void write_word(logic [29:0] word_addr, logic [31:0] data, logic [3:0] strb);
        logic [31:0] cur;
        cur = read_word(word_addr);
        for (int lane = 0; lane < 4; lane++) begin
            if (strb[lane]) begin
                cur[lane*8 +: 8] = data[lane*8 +: 8];
            end
        end
        mem_storage[word_addr] = cur;
    endfunction

    virtual task reset_signals();
        vif.drv_cb.mem_req_ready <= 1'b0;
        vif.drv_cb.mem_rsp_valid <= 1'b0;
        vif.drv_cb.mem_rsp_rdata <= 32'h0;
        vif.drv_cb.mem_rsp_error <= 1'b0;
        vif.drv_cb.mem_rsp_last  <= 1'b0;
    endtask

    virtual task run_phase(uvm_phase phase);
        int unsigned planned_req_delay;
        reset_signals();

        forever begin
            while (vif.rst_n !== 1'b1) begin
                @(vif.drv_cb);
                reset_signals();
            end

            // Wait for downstream request while pre-selecting whether mem_req_ready
            // is immediately ready (0 stall cycles) or stalled (1..N stall cycles).
            planned_req_delay = $urandom_range(cfg.max_req_ready_delay, cfg.min_req_ready_delay);
            vif.drv_cb.mem_req_ready <= (planned_req_delay == 0);

            while (vif.rst_n === 1'b1) begin
                @(vif.drv_cb);
                if (vif.rst_n !== 1'b1) begin
                    reset_signals();
                    break;
                end

                if (vif.drv_cb.mem_req_valid === 1'b1) begin
                    if (planned_req_delay > 0) begin
                        // First stall cycle has just occurred at this clock edge.
                        if (planned_req_delay > 1) begin
                            repeat (planned_req_delay - 1) begin
                                @(vif.drv_cb);
                                if (vif.rst_n !== 1'b1) break;
                            end
                        end
                        if (vif.rst_n !== 1'b1) begin
                            reset_signals();
                            break;
                        end
                        vif.drv_cb.mem_req_ready <= 1'b1;
                        @(vif.drv_cb);
                        if (vif.rst_n !== 1'b1) begin
                            reset_signals();
                            break;
                        end
                    end

                    // Handshake occurred at this clock edge (mem_req_valid && mem_req_ready)
                    service_request(
                        vif.drv_cb.mem_req_addr,
                        vif.drv_cb.mem_req_write,
                        vif.drv_cb.mem_req_wstrb,
                        vif.drv_cb.mem_req_wdata,
                        vif.drv_cb.mem_req_len
                    );

                    // Prepare next idle cycle's ready delay
                    planned_req_delay = $urandom_range(cfg.max_req_ready_delay, cfg.min_req_ready_delay);
                    vif.drv_cb.mem_req_ready <= (planned_req_delay == 0);
                end else begin
                    // Refresh planned delay while bus is idle so dynamic cfg updates take effect
                    planned_req_delay = $urandom_range(cfg.max_req_ready_delay, cfg.min_req_ready_delay);
                    vif.drv_cb.mem_req_ready <= (planned_req_delay == 0);
                end
            end
        end
    endtask

    virtual task service_request(
        input logic [31:0] req_addr,
        input logic        req_write,
        input logic [3:0]  req_wstrb,
        input logic [31:0] req_wdata,
        input logic [2:0]  req_len
    );
        bit          inject_err;
        bit [2:0]    err_beat;
        bit          early_last;
        int unsigned beat_wait;

        vif.drv_cb.mem_req_ready <= 1'b0;
        vif.drv_cb.mem_rsp_valid <= 1'b0;

        inject_err = 1'b0;
        err_beat   = 3'd0;
        early_last = 1'b0;

        // Check directed error queue first, then probabilistic error settings
        if (cfg.err_q.size() > 0 && (cfg.err_q[0].for_write == req_write)) begin
            cache_mem_err_desc d = cfg.err_q.pop_front();
            inject_err = 1'b1;
            err_beat   = d.error_beat;
            early_last = d.early_last;
        end else if (req_write && (cfg.rand_write_err_pct > 0)) begin
            if ($urandom_range(99, 0) < cfg.rand_write_err_pct) begin
                inject_err = 1'b1;
                err_beat   = 3'd0;
                early_last = 1'b1;
            end
        end else if (!req_write && (cfg.rand_refill_err_pct > 0)) begin
            if ($urandom_range(99, 0) < cfg.rand_refill_err_pct) begin
                inject_err = 1'b1;
                err_beat   = 3'($urandom_range(7, 0));
                early_last = ($urandom_range(3, 0) == 0);
            end
        end

        if (req_write) begin
            // Commit enabled byte lanes to backing storage.
            // Even when a write response error is injected on the acknowledgment,
            // committing to backing storage verifies that a write-hit error invalidates
            // the cached line and forces the next read to refill the new memory value.
            write_word(req_addr[31:2], req_wdata, req_wstrb);

            beat_wait = $urandom_range(cfg.max_beat_delay, cfg.min_beat_delay);
            repeat (beat_wait) begin
                @(vif.drv_cb);
                if (vif.rst_n !== 1'b1) begin
                    reset_signals();
                    return;
                end
            end

            vif.drv_cb.mem_rsp_valid <= 1'b1;
            vif.drv_cb.mem_rsp_rdata <= 32'h0;
            vif.drv_cb.mem_rsp_error <= inject_err;
            vif.drv_cb.mem_rsp_last  <= 1'b1;

            forever begin
                @(vif.drv_cb);
                if (vif.rst_n !== 1'b1) begin
                    reset_signals();
                    return;
                end
                if (vif.drv_cb.mem_rsp_ready === 1'b1) break;
            end

            vif.drv_cb.mem_rsp_valid <= 1'b0;
            vif.drv_cb.mem_rsp_error <= 1'b0;
            vif.drv_cb.mem_rsp_last  <= 1'b0;
        end else begin
            // 8-word line refill burst (req_len == 3'd7)
            for (int b = 0; b <= int'(req_len); b++) begin
                bit          beat_err;
                bit          beat_last;
                logic [29:0] beat_word_addr;

                beat_wait = $urandom_range(cfg.max_beat_delay, cfg.min_beat_delay);
                repeat (beat_wait) begin
                    @(vif.drv_cb);
                    if (vif.rst_n !== 1'b1) begin
                        reset_signals();
                        return;
                    end
                end

                beat_err       = inject_err && (b == int'(err_beat));
                beat_last      = (b == int'(req_len)) || (beat_err && early_last);
                beat_word_addr = req_addr[31:2] + 30'(b);

                vif.drv_cb.mem_rsp_valid <= 1'b1;
                vif.drv_cb.mem_rsp_rdata <= read_word(beat_word_addr);
                vif.drv_cb.mem_rsp_error <= beat_err;
                vif.drv_cb.mem_rsp_last  <= beat_last;

                forever begin
                    @(vif.drv_cb);
                    if (vif.rst_n !== 1'b1) begin
                        reset_signals();
                        return;
                    end
                    if (vif.drv_cb.mem_rsp_ready === 1'b1) break;
                end

                vif.drv_cb.mem_rsp_valid <= 1'b0;
                vif.drv_cb.mem_rsp_rdata <= 32'h0;
                vif.drv_cb.mem_rsp_error <= 1'b0;
                vif.drv_cb.mem_rsp_last  <= 1'b0;

                if (beat_last) break;
            end
        end
    endtask
endclass


class cache_mem_monitor extends uvm_monitor;
    `uvm_component_utils(cache_mem_monitor)

    virtual cache_mem_if vif;
    uvm_analysis_port #(cache_mem_item) ap;
    uvm_analysis_port #(cache_mem_item) request_ap;

    function new(string name = "cache_mem_monitor", uvm_component parent = null);
        super.new(name, parent);
        ap = new("ap", this);
        request_ap = new("request_ap", this);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual cache_mem_if)::get(this, "", "vif", vif)) begin
            `uvm_fatal("NOVIF", "cache_mem_monitor: virtual cache_mem_if not found in uvm_config_db")
        end
    endfunction

    virtual task run_phase(uvm_phase phase);
        bit            tx_active         = 1'b0;
        cache_mem_item active_tx         = null;
        int unsigned   pending_req_stall = 0;
        int unsigned   cur_beat_gap      = 0;

        forever begin
            @(vif.mon_cb);

            if (vif.rst_n !== 1'b1) begin
                tx_active         = 1'b0;
                active_tx         = null;
                pending_req_stall = 0;
                cur_beat_gap      = 0;
                continue;
            end

            if (!tx_active) begin
                if (vif.mon_cb.mem_req_valid === 1'b1) begin
                    if (vif.mon_cb.mem_req_ready === 1'b1) begin
                        active_tx = cache_mem_item::type_id::create("active_mem_tx");
                        active_tx.addr               = vif.mon_cb.mem_req_addr;
                        active_tx.write              = vif.mon_cb.mem_req_write;
                        active_tx.wstrb              = vif.mon_cb.mem_req_wstrb;
                        active_tx.wdata              = vif.mon_cb.mem_req_wdata;
                        active_tx.len                = vif.mon_cb.mem_req_len;
                        active_tx.req_stall_cycles   = pending_req_stall;
                        active_tx.num_beats          = 0;
                        active_tx.max_inter_beat_gap = 0;
                        active_tx.rsp_stall_cycles   = 0;
                        active_tx.any_error          = 1'b0;
                        active_tx.first_error_beat   = -1;
                        active_tx.terminated_early   = 1'b0;
                        pending_req_stall            = 0;
                        cur_beat_gap                 = 0;
                        tx_active                    = 1'b1;
                        request_ap.write(active_tx);
                    end else begin
                        pending_req_stall++;
                    end
                end
            end else begin
                if (vif.mon_cb.mem_rsp_valid === 1'b1) begin
                    if (vif.mon_cb.mem_rsp_ready === 1'b1) begin
                        int unsigned b = active_tx.num_beats;
                        if (b < 8) begin
                            active_tx.rdata_beats[b]     = vif.mon_cb.mem_rsp_rdata;
                            active_tx.error_beats[b]     = vif.mon_cb.mem_rsp_error;
                            active_tx.beat_gap_cycles[b] = cur_beat_gap;
                        end
                        if (cur_beat_gap > active_tx.max_inter_beat_gap) begin
                            active_tx.max_inter_beat_gap = cur_beat_gap;
                        end
                        if (vif.mon_cb.mem_rsp_error === 1'b1) begin
                            active_tx.any_error = 1'b1;
                            if (active_tx.first_error_beat < 0) begin
                                active_tx.first_error_beat = int'(b);
                            end
                        end
                        active_tx.num_beats++;
                        cur_beat_gap = 0;

                        if (vif.mon_cb.mem_rsp_last === 1'b1) begin
                            active_tx.terminated_early = (!active_tx.write) && (active_tx.num_beats < 8);
                            tx_active = 1'b0;
                            ap.write(active_tx);
                        end
                    end else begin
                        active_tx.rsp_stall_cycles++;
                    end
                end else begin
                    cur_beat_gap++;
                end
            end
        end
    endtask
endclass


class cache_mem_agent extends uvm_agent;
    `uvm_component_utils(cache_mem_agent)

    cache_mem_driver                    driver;
    cache_mem_monitor                   monitor;
    uvm_analysis_port #(cache_mem_item) ap;
    uvm_analysis_port #(cache_mem_item) request_ap;

    function new(string name = "cache_mem_agent", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        monitor = cache_mem_monitor::type_id::create("monitor", this);
        if (get_is_active() == UVM_ACTIVE) begin
            driver = cache_mem_driver::type_id::create("driver", this);
        end
    endfunction

    virtual function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        ap = monitor.ap;
        request_ap = monitor.request_ap;
    endfunction
endclass
