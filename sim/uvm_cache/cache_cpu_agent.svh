// Active CPU Master Agent: Sequencer, Driver, Monitor, and Agent container.

typedef uvm_sequencer #(cache_cpu_item) cache_cpu_sequencer;

class cache_cpu_driver extends uvm_driver #(cache_cpu_item);
    `uvm_component_utils(cache_cpu_driver)

    virtual cache_cpu_if vif;

    function new(string name = "cache_cpu_driver", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual cache_cpu_if)::get(this, "", "vif", vif)) begin
            `uvm_fatal("NOVIF", "cache_cpu_driver: virtual cache_cpu_if not found in uvm_config_db")
        end
    endfunction

    virtual task reset_signals();
        vif.drv_cb.req_valid   <= 1'b0;
        vif.drv_cb.req_addr    <= 32'h0;
        vif.drv_cb.req_write   <= 1'b0;
        vif.drv_cb.req_wstrb   <= 4'h0;
        vif.drv_cb.req_wdata   <= 32'h0;
        vif.drv_cb.rsp_ready   <= 1'b0;
        vif.drv_cb.fence_valid <= 1'b0;
    endtask

    virtual task run_phase(uvm_phase phase);
        reset_signals();
        forever begin
            // Wait for reset release
            while (vif.rst_n !== 1'b1) begin
                @(vif.drv_cb);
                reset_signals();
            end
            // Wait through most of the 512-cycle post-reset invalidation sweep,
            // leaving a small window so the first transaction can exercise
            // req_valid && !req_ready stall stability before IDLE is entered.
            repeat (506) begin
                if (vif.rst_n !== 1'b1) break;
                @(vif.drv_cb);
            end

            while (vif.rst_n === 1'b1) begin
                seq_item_port.get_next_item(req);
                drive_item(req);
                seq_item_port.item_done();
            end
        end
    endtask

    virtual task drive_item(cache_cpu_item item);
        // A sequencer may unblock at any simulation time. Launch only from a
        // clocking event so sampled ready cannot precede the driven valid.
        @(vif.drv_cb);
        // Optional inter-request idle delay
        repeat (item.req_delay) begin
            if (vif.rst_n !== 1'b1) begin
                reset_signals();
                return;
            end
            @(vif.drv_cb);
        end

        if (vif.rst_n !== 1'b1) begin
            reset_signals();
            return;
        end

        if (item.op == FENCE) begin
            vif.drv_cb.req_valid   <= 1'b0;
            vif.drv_cb.rsp_ready   <= 1'b0;
            vif.drv_cb.fence_valid <= 1'b1;

            // Wait for fence_ready handshake
            forever begin
                @(vif.drv_cb);
                if (vif.rst_n !== 1'b1) begin
                    reset_signals();
                    return;
                end
                if (vif.drv_cb.fence_ready === 1'b1) break;
            end

            // Deassert fence_valid after handshake
            vif.drv_cb.fence_valid <= 1'b0;

            // Sequence completion means the actual fence_done pulse was observed.
            begin
                forever begin
                    @(vif.drv_cb);
                    if (vif.rst_n !== 1'b1) begin
                        reset_signals();
                        return;
                    end
                    if (vif.drv_cb.fence_done === 1'b1) break;
                end
            end
        end else begin
            // Drive READ or WRITE request and hold payload strictly stable until req_ready
            vif.drv_cb.fence_valid <= 1'b0;
            vif.drv_cb.req_valid   <= 1'b1;
            vif.drv_cb.req_addr    <= item.addr;
            vif.drv_cb.req_write   <= (item.op == WRITE);
            vif.drv_cb.req_wstrb   <= (item.op == WRITE) ? item.wstrb : 4'h0;
            vif.drv_cb.req_wdata   <= (item.op == WRITE) ? item.wdata : 32'h0;
            vif.drv_cb.rsp_ready   <= (item.rsp_ready_delay == 0);

            forever begin
                @(vif.drv_cb);
                if (vif.rst_n !== 1'b1) begin
                    reset_signals();
                    return;
                end
                if (vif.drv_cb.req_ready === 1'b1) break;
            end

            // Request accepted at this clock edge; deassert req_valid and scramble
            // inactive payload lines to verify the DUT latched all request fields.
            vif.drv_cb.req_valid <= 1'b0;
            vif.drv_cb.req_addr  <= ~item.addr;
            vif.drv_cb.req_write <= (item.op != WRITE);
            vif.drv_cb.req_wstrb <= ~item.wstrb;
            vif.drv_cb.req_wdata <= ~item.wdata;

            // Wait for response completion with randomized rsp_ready backpressure
            if (item.rsp_ready_delay == 0) begin
                forever begin
                    @(vif.drv_cb);
                    if (vif.rst_n !== 1'b1) begin
                        reset_signals();
                        return;
                    end
                    if (vif.drv_cb.rsp_valid === 1'b1) break;
                end
                item.rdata = vif.drv_cb.rsp_rdata;
                item.error = vif.drv_cb.rsp_error;
                vif.drv_cb.rsp_ready <= 1'b0;
            end else begin
                // Wait for rsp_valid assertion while rsp_ready == 0 (first stall cycle)
                forever begin
                    @(vif.drv_cb);
                    if (vif.rst_n !== 1'b1) begin
                        reset_signals();
                        return;
                    end
                    if (vif.drv_cb.rsp_valid === 1'b1) break;
                end
                // Hold rsp_ready low for remaining stall cycles
                if (item.rsp_ready_delay > 1) begin
                    repeat (item.rsp_ready_delay - 1) begin
                        @(vif.drv_cb);
                        if (vif.rst_n !== 1'b1) begin
                            reset_signals();
                            return;
                        end
                    end
                end
                // Assert rsp_ready and consume on next edge
                vif.drv_cb.rsp_ready <= 1'b1;
                @(vif.drv_cb);
                if (vif.rst_n !== 1'b1) begin
                    reset_signals();
                    return;
                end
                item.rdata = vif.drv_cb.rsp_rdata;
                item.error = vif.drv_cb.rsp_error;
                vif.drv_cb.rsp_ready <= 1'b0;
            end
        end
    endtask
endclass


class cache_cpu_monitor extends uvm_monitor;
    `uvm_component_utils(cache_cpu_monitor)

    virtual cache_cpu_if vif;
    uvm_analysis_port #(cache_cpu_item) ap;

    function new(string name = "cache_cpu_monitor", uvm_component parent = null);
        super.new(name, parent);
        ap = new("ap", this);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual cache_cpu_if)::get(this, "", "vif", vif)) begin
            `uvm_fatal("NOVIF", "cache_cpu_monitor: virtual cache_cpu_if not found in uvm_config_db")
        end
    endfunction

    virtual task run_phase(uvm_phase phase);
        int unsigned   cycle_cnt           = 0;
        bit            tx_active           = 1'b0;
        cache_cpu_item active_tx           = null;
        int unsigned   tx_accept_cycle     = 0;
        int unsigned   pending_req_stall   = 0;
        int unsigned   pending_fence_stall = 0;
        bit            fence_active        = 1'b0;
        int unsigned   fence_accept_cycle  = 0;
        int unsigned   latched_fence_stall = 0;

        forever begin
            @(vif.mon_cb);
            cycle_cnt++;

            if (vif.rst_n !== 1'b1) begin
                tx_active           = 1'b0;
                active_tx           = null;
                pending_req_stall   = 0;
                pending_fence_stall = 0;
                fence_active        = 1'b0;
                continue;
            end

            // 1. Check fence completion before new request acceptance on the same IDLE edge
            if (fence_active && (vif.mon_cb.fence_done === 1'b1)) begin
                cache_cpu_item fence_tx = cache_cpu_item::type_id::create("fence_tx");
                fence_tx.op               = FENCE;
                fence_tx.addr             = 32'h0;
                fence_tx.wdata            = 32'h0;
                fence_tx.wstrb            = 4'h0;
                fence_tx.rdata            = 32'h0;
                fence_tx.error            = 1'b0;
                // Sweep takes 512 INVALIDATE edges after the IDLE->INVALIDATE acceptance edge
                fence_tx.latency_cycles   = (cycle_cnt - fence_accept_cycle) - 1;
                fence_tx.req_stall_cycles = latched_fence_stall;
                fence_tx.rsp_stall_cycles = 0;
                fence_active              = 1'b0;
                ap.write(fence_tx);
            end

            // 2. Monitor fence request handshake
            if (vif.mon_cb.fence_valid === 1'b1) begin
                if (vif.mon_cb.fence_ready === 1'b1) begin
                    fence_active        = 1'b1;
                    fence_accept_cycle  = cycle_cnt;
                    latched_fence_stall = pending_fence_stall;
                    pending_fence_stall = 0;
                end else begin
                    pending_fence_stall++;
                end
            end

            // 3. Monitor CPU request handshake
            if (vif.mon_cb.req_valid === 1'b1) begin
                if (vif.mon_cb.req_ready === 1'b1) begin
                    active_tx = cache_cpu_item::type_id::create("active_tx");
                    active_tx.op               = (vif.mon_cb.req_write === 1'b1) ? WRITE : READ;
                    active_tx.addr             = vif.mon_cb.req_addr;
                    active_tx.wdata            = vif.mon_cb.req_wdata;
                    active_tx.wstrb            = vif.mon_cb.req_wstrb;
                    active_tx.req_stall_cycles = pending_req_stall;
                    active_tx.rsp_stall_cycles = 0;
                    pending_req_stall          = 0;
                    tx_accept_cycle            = cycle_cnt;
                    tx_active                  = 1'b1;
                end else begin
                    pending_req_stall++;
                end
            end

            // 4. Monitor CPU response handshake
            if (tx_active && (vif.mon_cb.rsp_valid === 1'b1)) begin
                if (vif.mon_cb.rsp_ready === 1'b1) begin
                    active_tx.rdata           = vif.mon_cb.rsp_rdata;
                    active_tx.error           = vif.mon_cb.rsp_error;
                    active_tx.rsp_ready_delay = active_tx.rsp_stall_cycles;
                    active_tx.latency_cycles  = cycle_cnt - tx_accept_cycle;
                    tx_active                 = 1'b0;
                    ap.write(active_tx);
                end else begin
                    active_tx.rsp_stall_cycles++;
                end
            end
        end
    endtask
endclass


class cache_cpu_agent extends uvm_agent;
    `uvm_component_utils(cache_cpu_agent)

    cache_cpu_sequencer                 sequencer;
    cache_cpu_driver                    driver;
    cache_cpu_monitor                   monitor;
    uvm_analysis_port #(cache_cpu_item) ap;

    function new(string name = "cache_cpu_agent", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        monitor = cache_cpu_monitor::type_id::create("monitor", this);
        if (get_is_active() == UVM_ACTIVE) begin
            sequencer = cache_cpu_sequencer::type_id::create("sequencer", this);
            driver    = cache_cpu_driver::type_id::create("driver", this);
        end
    endfunction

    virtual function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        ap = monitor.ap;
        if (get_is_active() == UVM_ACTIVE) begin
            driver.seq_item_port.connect(sequencer.seq_item_export);
        end
    endfunction
endclass
