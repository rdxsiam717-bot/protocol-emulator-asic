"""Generate harness variants for the AIGER/PDR runs from
formal/formal_capture_red.sv (TS_W=2, 2 active pins).

Variants (written to /tmp/formal-work/):
  fcap_red_nocov.sv    covers disabled (P1-P5 as bad outputs)
  fcap_red_p134.sv     covers, P2 and P5 disabled (P1/P3/P4 proof)
  fcap_red_p134_ts3.sv P1/P3/P4 at TS_W=3 (scaling check)
  fcap_red_covers.sv   properties disabled, covers inverted to bad
                       outputs (a counterexample = cover reachable)
"""
import os
W = "/tmp/formal-work"
os.makedirs(W, exist_ok=True)
src = open("formal/formal_capture_red.sv").read()

COVERS = """    always @(posedge clk) if (rst_seq_n) begin
        cover (cap_push && cap_data[31]);          // gap record emitted
        cover (overflow);                          // a drop occurred
        cover (chk_p5);                            // P5 check fires
        cover (pend_count >= 8'd2);                // two pins pending
        cover (n_emitted >= 8'd3);                 // several emits
    end"""
P2 = """    always @(posedge clk) if (rst_seq_n && base_set) begin
        assert (n_edges == n_emitted + n_dropped + pend_count
                || n_edges == n_emitted + n_dropped + pend_count + 6'd1
                || n_edges + 6'd1 == n_emitted + n_dropped + pend_count);
    end"""
P5 = """    always @(posedge clk) if (rst_seq_n && chk_p5) begin
        assert (base_abs + recon_time == chk_abs);
    end"""
P134 = """    always @(posedge clk) if (rst_seq_n) begin
        assert (!cap_push || !rx_full);
        // P3: overflow exactly tracks drops since clear.
        if (!clear_stats) begin
            if (drop_count != 8'd0) assert (overflow);
            if (drop_count > drops_prev) assert (overflow);
        end
        // P4: emitted event pin was pending.
        if (cap_push && !cap_data[31])
            assert (sh_head_mask[cap_data[30:28]]);
    end"""

def off(s, block, why):
    assert block in s, why
    return s.replace(block, f"    // disabled for variant: {why}")

nocov = off(src, COVERS, "covers")
open(f"{W}/fcap_red_nocov.sv", "w").write(nocov)

p134 = off(off(nocov, P2, "P2"), P5, "P5")
open(f"{W}/fcap_red_p134.sv", "w").write(p134)

p2only = off(off(nocov, P134, "P1/P3/P4"), P5, "P5")
open(f"{W}/fcap_red_p2only.sv", "w").write(p2only)

p5only = off(off(nocov, P134, "P1/P3/P4"), P2, "P2")
open(f"{W}/fcap_red_p5only.sv", "w").write(p5only)

ts3 = p134.replace("logic [1:0] ts;", "logic [2:0] ts;")
ts3 = ts3.replace("capture_unit #(.TS_W(2))", "capture_unit #(.TS_W(3))")
ts3 = ts3.replace("ts <= ts + 2'd1;", "ts <= ts + 3'd1;")
ts3 = ts3.replace("ts <= 2'd0;", "ts <= 3'd0;")
ts3 = ts3.replace("(ts == 2'h3)", "(ts == 3'h7)")
assert "TS_W(3)" in ts3
open(f"{W}/fcap_red_p134_ts3.sv", "w").write(ts3)

covers = off(off(off(src, P134, "P1/P3/P4"), P2, "P2"), P5, "P5")
covers = covers.replace("cover (cap_push && cap_data[31]);", "assert (!(cap_push && cap_data[31]));")
covers = covers.replace("cover (overflow);", "assert (!(overflow));")
covers = covers.replace("cover (chk_p5);", "assert (!(chk_p5));")
covers = covers.replace("cover (pend_count >= 8'd2);", "assert (!(pend_count >= 8'd2));")
covers = covers.replace("cover (n_emitted >= 8'd3);", "assert (!(n_emitted >= 8'd3));")
assert "cover (" not in covers
open(f"{W}/fcap_red_covers.sv", "w").write(covers)
print("variants written to", W)
