#!/usr/bin/env python3
"""Random constrained verification driver.

Generates seeded random cases (programs, configs, pin stimulus),
runs the RTL harness tb/tb_rand.sv under Icarus Verilog, replays the
same case through the Python reference model, and compares pin
traces, RX FIFO contents and capture statistics cycle by cycle.
Reports seed count, instructions executed, coverage and mismatches.
"""
import json
import os
import random
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from model import Block

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
WORK = "/tmp/rand_verify"


def gen_program(rng):
    words = []
    for _ in range(32):
        op = rng.choices(range(8), weights=[3, 2, 3, 4, 3, 3, 1, 3])[0]
        delay = rng.choice([0, 0, 0, 1, 2, 3, 5, 8, 15, 31])
        if op == 0:      # JMP
            oper = (rng.randrange(8) << 5) | rng.randrange(32)
        elif op == 1:    # WAIT
            oper = (rng.randrange(2) << 7) | (rng.randrange(3) << 5) | rng.randrange(8)
        elif op == 2:    # IN
            oper = (rng.randrange(6) << 5) | rng.choice([1, 2, 4, 8, 16, 0, 3, 5])
        elif op == 3:    # OUT
            oper = (rng.choice([0, 0, 1, 2, 3, 4, 6]) << 5) | rng.choice([1, 2, 4, 8, 16, 0, 3])
        elif op == 4:    # PUSH/PULL
            oper = (rng.randrange(2) << 7) | (rng.randrange(2) << 6) | (rng.randrange(2) << 5)
        elif op == 5:    # MOV
            oper = (rng.choice([0, 1, 2, 3, 4, 6, 7]) << 5) | (rng.randrange(3) << 3) | rng.randrange(7)
        elif op == 6:    # IRQ
            oper = (rng.randrange(2) << 7) | (rng.randrange(2) << 6) | rng.randrange(4)
        else:            # SET
            oper = (rng.choice([0, 1, 2, 4]) << 5) | rng.randrange(32)
        words.append((op << 13) | (delay << 8) | oper)
    return words


def gen_cfg(rng, bank):
    return dict(
        bank=bank,
        clkdiv=rng.choice([1, 1, 1, 2, 3, 4]),
        wrap_bottom=rng.randrange(0, 8),
        wrap_top=rng.randrange(8, 32),
        out_base=rng.randrange(8), out_count=rng.randrange(1, 9),
        set_base=rng.randrange(8), set_count=rng.randrange(1, 9),
        in_base=rng.randrange(8), jmp_pin=rng.randrange(8),
        autopull=rng.randrange(2), autopush=rng.randrange(2),
        out_sr=rng.randrange(2), in_sr=rng.randrange(2),
        start=rng.randrange(0, 8),
        pull_thresh=rng.choice([1, 4, 8, 16, 32]),
    )


def gen_case(seed):
    rng = random.Random(seed)
    nwin = rng.choice([1500, 2500, 4000])
    progs = [gen_program(rng), gen_program(rng)]
    cfgs = [gen_cfg(rng, 0), gen_cfg(rng, 1)]
    # SM1 sometimes runs bank 0 too (bank switching coverage both ways)
    if rng.random() < 0.3:
        cfgs[1]["bank"] = 0
    capcfgs = [(rng.randrange(2), rng.randrange(256), rng.randrange(3)),
               (rng.randrange(2), rng.randrange(256), rng.randrange(3))]
    tx = [[rng.getrandbits(32) for _ in range(rng.randrange(5))],
          [rng.getrandbits(32) for _ in range(rng.randrange(5))]]
    stim = []
    cur = 0
    burst = 0
    for _ in range(nwin):
        r = rng.random()
        if burst > 0:
            cur ^= rng.randrange(256)  # dense edges: queue pressure
            burst -= 1
        elif r < 0.06:
            burst = rng.randrange(5, 40)
            cur ^= 1 << rng.randrange(8)
        elif r < 0.25:
            cur ^= 1 << rng.randrange(8)
        stim.append(cur)
    return nwin, progs, cfgs, capcfgs, tx, stim


def write_case(path, nwin, progs, cfgs, capcfgs, tx, stim):
    with open(os.path.join(path, "rand_case.txt"), "w") as f:
        f.write("%d\n" % nwin)
        for c in cfgs:
            f.write("%d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d\n" % (
                c["bank"], c["clkdiv"], c["wrap_bottom"], c["wrap_top"],
                c["out_base"], c["out_count"], c["set_base"], c["set_count"],
                c["in_base"], c["jmp_pin"], c["autopull"], c["autopush"],
                c["out_sr"], c["in_sr"], c["start"], c["pull_thresh"]))
        for e, m, p in capcfgs:
            f.write("%d %d %d\n" % (e, m, p))
        for i in range(2):
            f.write("%d\n" % len(tx[i]))
            for w in tx[i]:
                f.write("%08x\n" % w)
        for p in progs:
            for w in p:
                f.write("%04x\n" % w)
    with open(os.path.join(path, "rand_stim.txt"), "w") as f:
        for s in stim:
            f.write("%02x\n" % s)


def run_rtl(path):
    out = subprocess.run(["vvp", os.path.join(path, "sim_rand.vvp")],
                         cwd=path, capture_output=True, text=True, timeout=900)
    return out.stdout


def parse_log(text):
    init = None
    pins = {}
    ev = evdis = None
    rx = [[], []]
    drops = [None, None]
    ovf = [None, None]
    for line in text.splitlines():
        p = line.split()
        if not p:
            continue
        if p[0] == "INIT":
            init = (int(p[1], 16), int(p[2], 16))
        elif p[0] == "PIN":
            pins[int(p[1])] = (int(p[2], 16), int(p[3], 16))
        elif p[0] == "EV":
            ev = [int(x) for x in p[1:6]]
        elif p[0] == "EVDIS":
            evdis = [int(x) for x in p[1:5]]
        elif p[0] in ("RX0", "RX1"):
            rx[int(p[0][2])].append(int(p[1], 16))
        elif p[0] in ("DROPS0", "DROPS1"):
            drops[int(p[0][5])] = int(p[1])
        elif p[0] in ("OVF0", "OVF1"):
            ovf[int(p[0][3])] = int(p[1])
    return init, pins, ev, evdis, rx, drops, ovf


def run_model(nwin, progs, cfgs, capcfgs, tx, stim, ev, evdis):
    r_off = [ev[0], ev[1]]
    cap_off = [ev[2], ev[3]]
    ts0 = ev[4]
    dis_off = [evdis[0], evdis[1]]
    capdis_off = [evdis[2], evdis[3]]
    t_start = min(0, r_off[0], r_off[1],
                  cap_off[0] if cap_off[0] > -10**9 else 0,
                  cap_off[1] if cap_off[1] > -10**9 else 0)
    t_end = max(dis_off[0], dis_off[1], capdis_off[0], capdis_off[1]) + 3
    imem = progs[0] + progs[1]
    blk = Block(imem, cfgs, capcfgs, tx, (ts0 + t_start) % 65536)
    trace = {}
    init = None
    for t in range(t_start, t_end):
        ext = stim[t] if 0 <= t < nwin else 0
        enables = [r_off[i] <= t < dis_off[i] for i in range(2)]
        restarts = [t == r_off[i] for i in range(2)]
        cap_en = [bool(capcfgs[i][0]) and cap_off[i] <= t < capdis_off[i]
                  for i in range(2)]
        if t == 0:
            init = blk.pin_out_oe()
        blk.step(ext, enables, restarts, cap_en)
        if 0 <= t < nwin:
            trace[t + 1] = blk.pin_out_oe()
    # compress trace to changes at TB sample points (state at t+1)
    changes = {}
    prev = init
    for i in range(nwin):
        v = trace[i + 1]
        if v != prev:
            changes[i] = v
            prev = v
    rx = [blk.rx[0].contents(), blk.rx[1].contents()]
    drops = [blk.caps[0].drops, blk.caps[1].drops]
    ovf = [blk.caps[0].overflow, blk.caps[1].overflow]
    return init, changes, rx, drops, ovf, blk


def main():
    nseeds = int(sys.argv[1]) if len(sys.argv) > 1 else 20
    seed0 = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    os.makedirs(WORK, exist_ok=True)
    srcs = [os.path.join(ROOT, "src", f) for f in sorted(os.listdir(os.path.join(ROOT, "src"))) if f.endswith(".sv")]
    subprocess.run(["iverilog", "-g2012", "-o", os.path.join(WORK, "sim_rand.vvp"),
                    os.path.join(ROOT, "tb", "tb_rand.sv")] + srcs, check=True)
    cov = dict(opcodes=set(), delays=set(), execs=0, stalls=0,
               fifo_full=[0, 0], queue_full=0, drops=0, bank_switch=0,
               rx_words=0, cap_records=0)
    mismatches = []
    ckpt = os.path.join(ROOT, "tools", "rand_verify", "results.jsonl")
    done = {}
    if os.path.exists(ckpt):
        for line in open(ckpt):
            r = json.loads(line)
            done[r["seed"]] = r
    for s in range(seed0, seed0 + nseeds):
        if s in done:
            r = done[s]
            cov["opcodes"] |= set(r["opcodes"])
            cov["delays"] |= set(r["delays"])
            cov["execs"] += r["execs"]
            cov["stalls"] += r["stalls"]
            cov["fifo_full"][0] += r["fifo_full"][0]
            cov["fifo_full"][1] += r["fifo_full"][1]
            cov["queue_full"] += r["queue_full"]
            cov["drops"] += r["drops"]
            cov["rx_words"] += r["rx_words"]
            cov["bank_switch"] += r["bank_switch"]
            if r["mismatch"]:
                mismatches.append((s, r["mismatch"]))
            print("seed %d: %s (checkpoint)" % (
                s, "OK" if not r["mismatch"] else "MISMATCH"), flush=True)
            continue
        nwin, progs, cfgs, capcfgs, tx, stim = gen_case(s)
        write_case(WORK, nwin, progs, cfgs, capcfgs, tx, stim)
        log = run_rtl(WORK)
        if "DONE" not in log:
            mismatches.append((s, "RTL run did not finish"))
            continue
        init, pins, ev, evdis, rx, drops, ovf = parse_log(log)
        minit, mchanges, mrx, mdrops, movf, blk = run_model(
            nwin, progs, cfgs, capcfgs, tx, stim, ev, evdis)
        bad = []
        if init != minit:
            bad.append("INIT rtl=%s model=%s" % (init, minit))
        if pins != mchanges:
            keys = sorted(set(pins) | set(mchanges))
            diff = [k for k in keys if pins.get(k) != mchanges.get(k)]
            bad.append("PIN trace differs at %d cycles, first %s rtl=%s model=%s"
                       % (len(diff), diff[:3],
                          [pins.get(k) for k in diff[:3]],
                          [mchanges.get(k) for k in diff[:3]]))
        if rx != mrx:
            bad.append("RX rtl=%s model=%s" % (rx, mrx))
        if drops != mdrops:
            bad.append("DROPS rtl=%s model=%s" % (drops, mdrops))
        if ovf != movf:
            bad.append("OVF rtl=%s model=%s" % (ovf, movf))
        if bad:
            mismatches.append((s, "; ".join(bad)))
        for sm in blk.sms:
            cov["opcodes"] |= sm.cov["opcodes"]
            cov["delays"] |= sm.cov["delays"]
            cov["execs"] += sm.cov["execs"]
            cov["stalls"] += sm.cov["stalls"]
        cov["fifo_full"][0] += blk.cov["fifo_full"][0]
        cov["fifo_full"][1] += blk.cov["fifo_full"][1]
        cov["queue_full"] += blk.cov["queue_full"]
        cov["drops"] += blk.cov["drops"]
        cov["rx_words"] += len(rx[0]) + len(rx[1])
        if cfgs[0]["bank"] != cfgs[1]["bank"]:
            cov["bank_switch"] += 1
        print("seed %d: %s (execs=%d rx=%d/%d drops=%s)" % (
            s, "OK" if not bad else "MISMATCH",
            blk.sms[0].cov["execs"] + blk.sms[1].cov["execs"],
            len(rx[0]), len(rx[1]), drops), flush=True)
        rec = dict(seed=s, mismatch="; ".join(bad),
                   opcodes=sorted(set().union(*[sm.cov["opcodes"] for sm in blk.sms])),
                   delays=sorted(set().union(*[sm.cov["delays"] for sm in blk.sms])),
                   execs=sum(sm.cov["execs"] for sm in blk.sms),
                   stalls=sum(sm.cov["stalls"] for sm in blk.sms),
                   fifo_full=list(blk.cov["fifo_full"]),
                   queue_full=blk.cov["queue_full"], drops=blk.cov["drops"],
                   rx_words=len(rx[0]) + len(rx[1]),
                   bank_switch=1 if cfgs[0]["bank"] != cfgs[1]["bank"] else 0)
        with open(ckpt, "a") as f:
            f.write(json.dumps(rec) + "\n")
    print("\n=== RANDOM VERIFICATION REPORT ===")
    print("seeds run: %d (seeds %d..%d)" % (nseeds, seed0, seed0 + nseeds - 1))
    print("instructions executed (model count): %d" % cov["execs"])
    print("stall cycles: %d" % cov["stalls"])
    print("opcodes covered: %s of 8" % sorted(cov["opcodes"]))
    print("delay values covered: %s" % sorted(cov["delays"]))
    print("RX FIFO full cycles: SM0=%d SM1=%d" % tuple(cov["fifo_full"]))
    print("capture queue full cycles: %d" % cov["queue_full"])
    print("capture drops (model count): %d" % cov["drops"])
    print("seeds with SMs on different banks: %d" % cov["bank_switch"])
    print("RX words compared: %d" % cov["rx_words"])
    print("mismatches: %d" % len(mismatches))
    for s, m in mismatches:
        print("  seed %d: %s" % (s, m))
    return 1 if mismatches else 0


if __name__ == "__main__":
    sys.exit(main())
