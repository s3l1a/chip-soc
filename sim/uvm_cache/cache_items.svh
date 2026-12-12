// Sequence items and configuration objects for direct_mapped_cache UVM verification.

typedef enum logic [1:0] {
    READ  = 2'd0,
    WRITE = 2'd1,
    FENCE = 2'd2
} cache_op_e;

typedef enum logic [2:0] {
    READ_HIT            = 3'd0,
    READ_MISS_REFILL    = 3'd1,
    WRITE_HIT_UPDATE    = 3'd2,
    WRITE_MISS_NO_ALLOC = 3'd3,
    FENCE_SWEEP         = 3'd4
} cache_outcome_e;

// Helper function returning the deterministic initial backing-memory word
// for any 30-bit word address (byte_addr[31:2]).
function automatic logic [31:0] cache_default_mem_word(input logic [29:0] word_addr);
    logic [31:0] idx;
    idx = {2'b00, word_addr};
    return 32'h1234_5678 ^ (32'h9E37_79B9 * idx);
endfunction

class cache_cpu_item extends uvm_sequence_item;
    rand cache_op_e   op;
    rand logic [31:0] addr;
    rand logic [31:0] wdata;
    rand logic [3:0]  wstrb;
    rand int unsigned req_delay;
    rand int unsigned rsp_ready_delay;

    // Monitored outcome fields
    logic [31:0] rdata;
    logic        error;
    int unsigned latency_cycles;
    int unsigned req_stall_cycles;
    int unsigned rsp_stall_cycles;

    `uvm_object_utils_begin(cache_cpu_item)
        `uvm_field_enum(cache_op_e, op, UVM_ALL_ON)
        `uvm_field_int(addr, UVM_ALL_ON | UVM_HEX)
        `uvm_field_int(wdata, UVM_ALL_ON | UVM_HEX)
        `uvm_field_int(wstrb, UVM_ALL_ON | UVM_HEX)
        `uvm_field_int(req_delay, UVM_ALL_ON | UVM_DEC)
        `uvm_field_int(rsp_ready_delay, UVM_ALL_ON | UVM_DEC)
        `uvm_field_int(rdata, UVM_ALL_ON | UVM_HEX)
        `uvm_field_int(error, UVM_ALL_ON | UVM_BIN)
        `uvm_field_int(latency_cycles, UVM_ALL_ON | UVM_DEC)
        `uvm_field_int(req_stall_cycles, UVM_ALL_ON | UVM_DEC)
        `uvm_field_int(rsp_stall_cycles, UVM_ALL_ON | UVM_DEC)
    `uvm_object_utils_end

    constraint c_word_aligned {
        addr[1:0] == 2'b00;
    }

    constraint c_delays {
        req_delay inside {[0:6]};
        rsp_ready_delay inside {[0:8]};
    }

    constraint c_op_dist {
        solve op before wstrb;
        op dist {
            READ  := 55,
            WRITE := 42,
            FENCE := 3
        };
    }

    // Weight hot-set tag aliasing (distinct tags on the same index addr[13:5]),
    // boundary sets 0 and 511, interior sets, and all 8 word offsets addr[4:2].
    constraint c_addr_aliasing {
        addr[31:14] dist {
            18'h20000 := 35,
            18'h20001 := 30,
            18'h20002 := 20,
            18'h20003 := 10,
            [18'h20004:18'h20007] :/ 5
        };
        addr[13:5] dist {
            9'd0   := 18,
            9'd1   := 12,
            9'd2   := 12,
            9'd17  := 12,
            9'd255 := 12,
            9'd256 := 12,
            9'd510 := 10,
            9'd511 := 18,
            [9'd3:9'd509] :/ 14
        };
        addr[4:2] dist {
            3'd0 := 15,
            3'd1 := 12,
            3'd2 := 12,
            3'd3 := 12,
            3'd4 := 12,
            3'd5 := 12,
            3'd6 := 12,
            3'd7 := 15
        };
    }

    constraint c_wstrb_dist {
        if (op == READ) {
            wstrb == 4'h0;
        } else {
            wstrb dist {
                4'hF := 30,
                4'h1 := 8,
                4'h2 := 8,
                4'h4 := 8,
                4'h8 := 8,
                4'h3 := 10,
                4'hC := 10,
                4'h0 := 4,
                [4'h5:4'h7] := 7,
                [4'h9:4'hB] := 4,
                [4'hD:4'hE] := 3
            };
        }
    }

    function new(string name = "cache_cpu_item");
        super.new(name);
    endfunction

    function logic [17:0] get_tag();
        return addr[31:14];
    endfunction

    function logic [8:0] get_set();
        return addr[13:5];
    endfunction

    function logic [2:0] get_word_offset();
        return addr[4:2];
    endfunction

    virtual function string convert2string();
        return $sformatf("op=%s addr=0x%08h (tag=0x%05h set=%0d word=%0d) wdata=0x%08h wstrb=0x%01h rdata=0x%08h err=%0b lat=%0d req_stall=%0d rsp_stall=%0d",
                         op.name(), addr, get_tag(), get_set(), get_word_offset(),
                         wdata, wstrb, rdata, error, latency_cycles, req_stall_cycles, rsp_stall_cycles);
    endfunction
endclass


// Programmable downstream error-injection descriptor for the reactive memory slave.
class cache_mem_err_desc extends uvm_object;
    bit       for_write;     // 1: apply to next downstream write; 0: apply to next refill read
    bit [2:0] error_beat;    // 0..7 for refill reads (ignored for writes)
    bit       early_last;    // 1: terminate refill early with mem_rsp_last=1 on error_beat

    `uvm_object_utils(cache_mem_err_desc)

    function new(string name = "cache_mem_err_desc");
        super.new(name);
    endfunction
endclass


class cache_mem_item extends uvm_sequence_item;
    // Observed downstream request fields
    logic [31:0] addr;
    logic        write;
    logic [3:0]  wstrb;
    logic [31:0] wdata;
    logic [2:0]  len;

    // Reactive slave timing & error injection knobs
    rand int unsigned req_ready_delay;
    rand int unsigned beat_delay[8];
    rand bit          inject_error;
    rand bit [2:0]    error_beat;
    rand bit          early_last_on_error;

    // Observed downstream response & timing fields
    int unsigned req_stall_cycles;
    int unsigned num_beats;
    logic [31:0] rdata_beats[8];
    logic        error_beats[8];
    int unsigned beat_gap_cycles[8];
    int unsigned max_inter_beat_gap;
    int unsigned rsp_stall_cycles;
    logic        any_error;
    int          first_error_beat;
    logic        terminated_early;

    `uvm_object_utils_begin(cache_mem_item)
        `uvm_field_int(addr, UVM_ALL_ON | UVM_HEX)
        `uvm_field_int(write, UVM_ALL_ON | UVM_BIN)
        `uvm_field_int(wstrb, UVM_ALL_ON | UVM_HEX)
        `uvm_field_int(wdata, UVM_ALL_ON | UVM_HEX)
        `uvm_field_int(len, UVM_ALL_ON | UVM_DEC)
        `uvm_field_int(req_ready_delay, UVM_ALL_ON | UVM_DEC)
        `uvm_field_int(inject_error, UVM_ALL_ON | UVM_BIN)
        `uvm_field_int(error_beat, UVM_ALL_ON | UVM_DEC)
        `uvm_field_int(early_last_on_error, UVM_ALL_ON | UVM_BIN)
        `uvm_field_int(req_stall_cycles, UVM_ALL_ON | UVM_DEC)
        `uvm_field_int(num_beats, UVM_ALL_ON | UVM_DEC)
        `uvm_field_sarray_int(rdata_beats, UVM_ALL_ON)
        `uvm_field_sarray_int(error_beats, UVM_ALL_ON)
        `uvm_field_sarray_int(beat_gap_cycles, UVM_ALL_ON)
        `uvm_field_int(max_inter_beat_gap, UVM_ALL_ON | UVM_DEC)
        `uvm_field_int(rsp_stall_cycles, UVM_ALL_ON | UVM_DEC)
        `uvm_field_int(any_error, UVM_ALL_ON | UVM_BIN)
        `uvm_field_int(first_error_beat, UVM_ALL_ON | UVM_DEC)
        `uvm_field_int(terminated_early, UVM_ALL_ON | UVM_BIN)
    `uvm_object_utils_end

    constraint c_mem_timings {
        req_ready_delay inside {[0:8]};
        foreach (beat_delay[i]) {
            beat_delay[i] inside {[0:6]};
        }
    }

    function new(string name = "cache_mem_item");
        super.new(name);
        first_error_beat = -1;
    endfunction

    virtual function string convert2string();
        return $sformatf("mem_tx write=%0b addr=0x%08h len=%0d wstrb=0x%01h wdata=0x%08h beats=%0d req_stall=%0d max_gap=%0d any_err=%0b err_beat=%0d early_term=%0b",
                         write, addr, len, wstrb, wdata, num_beats,
                         req_stall_cycles, max_inter_beat_gap, any_error,
                         first_error_beat, terminated_early);
    endfunction
endclass


// Reactive slave configuration object shared via uvm_config_db or environment handle.
class cache_mem_cfg extends uvm_object;
    int unsigned min_req_ready_delay = 0;
    int unsigned max_req_ready_delay = 4;
    int unsigned min_beat_delay      = 0;
    int unsigned max_beat_delay      = 3;

    // Probabilistic error injection percentages (0..100)
    int unsigned rand_write_err_pct  = 0;
    int unsigned rand_refill_err_pct = 0;

    // Directed error queue
    cache_mem_err_desc err_q[$];

    `uvm_object_utils(cache_mem_cfg)

    function new(string name = "cache_mem_cfg");
        super.new(name);
    endfunction

    function void queue_refill_error(bit [2:0] beat, bit early_last = 1'b0);
        cache_mem_err_desc d = cache_mem_err_desc::type_id::create("d");
        d.for_write  = 1'b0;
        d.error_beat = beat;
        d.early_last = early_last;
        err_q.push_back(d);
    endfunction

    function void queue_write_error();
        cache_mem_err_desc d = cache_mem_err_desc::type_id::create("d");
        d.for_write  = 1'b1;
        d.error_beat = 3'd0;
        d.early_last = 1'b1;
        err_q.push_back(d);
    endfunction
endclass
