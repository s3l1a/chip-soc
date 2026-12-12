// UVM 1.2 Test classes for direct_mapped_cache verification.

class cache_base_test extends uvm_test;
    `uvm_component_utils(cache_base_test)

    cache_env     env;
    cache_mem_cfg mem_cfg;

    function new(string name = "cache_base_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        mem_cfg = cache_mem_cfg::type_id::create("mem_cfg");
        uvm_config_db#(cache_mem_cfg)::set(this, "env", "mem_cfg", mem_cfg);
        env = cache_env::type_id::create("env", this);
    endfunction

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (mem_cfg.err_q.size() != 0)
            `uvm_error("UNUSED_FAULT", "Directed memory fault was never consumed")
        if (env.cpu_agent.monitor.vif.pm_outstanding ||
            env.cpu_agent.monitor.vif.fence_active ||
            env.mem_agent.monitor.vif.pm_outstanding)
            `uvm_error("UNDRAINED", "Test ended with an outstanding transaction or fence")
    endfunction

    virtual function void final_phase(uvm_phase phase);
        uvm_report_server svr;
        int unsigned      err_cnt;
        super.final_phase(phase);
        svr     = uvm_report_server::get_server();
        err_cnt = svr.get_severity_count(UVM_ERROR) +
                  svr.get_severity_count(UVM_FATAL) +
                  env.scoreboard.mismatch_cnt;
        if ((err_cnt == 0) && (env.scoreboard.total_cpu_tx > 0)) begin
            `uvm_info("UVM_TEST_STATUS",
                      $sformatf("UVM_TEST_PASS test=%s total_cpu_tx=%0d",
                                get_type_name(), env.scoreboard.total_cpu_tx),
                      UVM_NONE)
        end else begin
            `uvm_info("UVM_TEST_STATUS",
                      $sformatf("UVM_TEST_FAIL test=%s errors=%0d mismatches=%0d total_cpu_tx=%0d",
                                get_type_name(), err_cnt, env.scoreboard.mismatch_cnt,
                                env.scoreboard.total_cpu_tx),
                      UVM_NONE)
            $fatal(1, "UVM_TEST_FAIL: %s encountered %0d error(s)", get_type_name(), err_cnt);
        end
    endfunction
endclass


class cache_smoke_test extends cache_base_test;
    `uvm_component_utils(cache_smoke_test)

    function new(string name = "cache_smoke_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual task run_phase(uvm_phase phase);
        cache_smoke_seq seq = cache_smoke_seq::type_id::create("seq");
        phase.raise_objection(this);
        seq.mem_cfg = mem_cfg;
        seq.start(env.cpu_agent.sequencer);
        #50;
        phase.drop_objection(this);
    endtask
endclass


class cache_thrash_backpressure_test extends cache_base_test;
    `uvm_component_utils(cache_thrash_backpressure_test)

    function new(string name = "cache_thrash_backpressure_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual task run_phase(uvm_phase phase);
        cache_thrash_backpressure_seq seq = cache_thrash_backpressure_seq::type_id::create("seq");
        phase.raise_objection(this);
        seq.mem_cfg = mem_cfg;
        seq.start(env.cpu_agent.sequencer);
        #50;
        phase.drop_objection(this);
    endtask
endclass


class cache_error_fence_test extends cache_base_test;
    `uvm_component_utils(cache_error_fence_test)

    function new(string name = "cache_error_fence_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual task run_phase(uvm_phase phase);
        cache_error_fence_seq seq = cache_error_fence_seq::type_id::create("seq");
        phase.raise_objection(this);
        seq.mem_cfg = mem_cfg;
        seq.start(env.cpu_agent.sequencer);
        #50;
        phase.drop_objection(this);
    endtask
endclass


class cache_reset_test extends cache_base_test;
    `uvm_component_utils(cache_reset_test)
    int reset_cases;
    function new(string name = "cache_reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    task run_phase(uvm_phase phase);
        virtual cache_cpu_if c;
        virtual cache_mem_if m;
        cache_one_seq seq;
        phase.raise_objection(this);
        c = env.cpu_agent.monitor.vif;
        m = env.mem_agent.monitor.vif;
        // Request stall, partial refill, write acknowledgment wait, held CPU
        // response, and active fence. Every reset is applied to both agents/DUT.
        for (int scenario = 0; scenario < 5; scenario++) begin
            seq = cache_one_seq::type_id::create("warm_line");
            seq.address = 32'h80000000 + 32'(scenario * 32);
            seq.start(env.cpu_agent.sequencer);
            mem_cfg.min_req_ready_delay = 8;
            mem_cfg.max_req_ready_delay = 8;
            mem_cfg.min_beat_delay = 6;
            mem_cfg.max_beat_delay = 6;
            seq = cache_one_seq::type_id::create("cancelled");
            seq.address = 32'h80004000 + 32'(scenario * 32);
            if (scenario == 2) begin
                seq.operation = WRITE;
                seq.address = 32'h80000000 + 32'(scenario * 32);
            end
            if (scenario == 4) seq.operation = FENCE;
            fork
                seq.start(env.cpu_agent.sequencer);
                begin
                    case (scenario)
                        0: wait (m.mem_req_valid && !m.mem_req_ready);
                        1: begin
                            repeat (3) begin
                                do @(m.mon_cb); while (!(m.mon_cb.mem_rsp_valid && m.mon_cb.mem_rsp_ready));
                            end
                        end
                        2: begin
                            do @(m.mon_cb); while (!(m.mon_cb.mem_req_valid && m.mon_cb.mem_req_ready));
                        end
                        3: wait (c.rsp_valid && !c.rsp_ready);
                        4: begin
                            do @(c.mon_cb); while (!(c.mon_cb.fence_valid && c.mon_cb.fence_ready));
                            repeat (20) @(negedge c.clk);
                        end
                    endcase
                    @(negedge c.clk);
                    c.reset_request = 1;
                    repeat (4) @(negedge c.clk);
                    c.reset_request = 0;
                    reset_cases++;
                    `uvm_info("RESET_PROGRESS", $sformatf("Released reset scenario %0d", scenario), UVM_LOW)
                end
            join
            `uvm_info("RESET_PROGRESS", $sformatf("Cancelled item retired scenario %0d", scenario), UVM_LOW)
            // Wait for the repeated top-level 512-cycle sweep check before
            // issuing recovery traffic. The scoreboard requires a fresh miss.
            repeat (514) @(negedge c.clk);
            `uvm_info("RESET_PROGRESS", $sformatf("Recovery scenario %0d ready=%b", scenario, c.req_ready), UVM_LOW)
            seq = cache_one_seq::type_id::create("recovery");
            seq.address = (scenario == 2 ? 32'h80000000 : 32'h80004000) + 32'(scenario * 32);
            seq.operation = READ;
            seq.start(env.cpu_agent.sequencer);
            seq = cache_one_seq::type_id::create("recovery_hit");
            seq.address = (scenario == 2 ? 32'h80000000 : 32'h80004000) + 32'(scenario * 32);
            seq.start(env.cpu_agent.sequencer);
        end
        #50;
        `uvm_info("RESET_SUMMARY", $sformatf("Completed %0d reset/recovery scenarios", reset_cases), UVM_LOW)
        phase.drop_objection(this);
    endtask

    function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (reset_cases != 5)
            `uvm_error("RESET_INCOMPLETE", "Not all reset scenarios completed")
    endfunction
endclass

class cache_full_regression_test extends cache_base_test;
    `uvm_component_utils(cache_full_regression_test)

    function new(string name = "cache_full_regression_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual task run_phase(uvm_phase phase);
        cache_full_regression_seq seq = cache_full_regression_seq::type_id::create("seq");
        phase.raise_objection(this);
        seq.mem_cfg = mem_cfg;
        seq.start(env.cpu_agent.sequencer);
        #50;
        phase.drop_objection(this);
    endtask
endclass
