// UVM Environment connecting active CPU agent, reactive memory agent,
// cycle-independent golden scoreboard, and functional coverage subscriber.

class cache_env extends uvm_env;
    `uvm_component_utils(cache_env)

    cache_cpu_agent  cpu_agent;
    cache_mem_agent  mem_agent;
    cache_scoreboard scoreboard;
    cache_coverage   coverage;
    cache_mem_cfg    mem_cfg;

    function new(string name = "cache_env", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(cache_mem_cfg)::get(this, "", "mem_cfg", mem_cfg)) begin
            mem_cfg = cache_mem_cfg::type_id::create("mem_cfg");
        end
        uvm_config_db#(cache_mem_cfg)::set(this, "mem_agent*", "cfg", mem_cfg);

        cpu_agent  = cache_cpu_agent::type_id::create("cpu_agent", this);
        mem_agent  = cache_mem_agent::type_id::create("mem_agent", this);
        scoreboard = cache_scoreboard::type_id::create("scoreboard", this);
        coverage   = cache_coverage::type_id::create("coverage", this);
    endfunction

    virtual function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        cpu_agent.ap.connect(scoreboard.cpu_export);
        mem_agent.ap.connect(scoreboard.mem_export);
        mem_agent.request_ap.connect(scoreboard.mem_request_export);
        cpu_agent.ap.connect(coverage.analysis_export);
        mem_agent.ap.connect(coverage.mem_export);
    endfunction
endclass
