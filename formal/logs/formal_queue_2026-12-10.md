# Queue capture formal results, 2026-12-10

Model: reduced harness (TS_W=2, 2 pins, mon[7:2]==0, mask[7:2]==0),
fixed sdffe_gate.v techmap (reset priority), setundef replaced 0 bits.
AIGER via formal/scripts/make_variants.py variants; ABC classic pdr and
bmc3 after fold. Labels: "proved" means unbounded PDR proof;
"bounded to depth N" means no counterexample in frames 0..N.

## P1, P3, P4 (from 2026-12-09 run, formal/logs/pdr_queue_2026-12-09.log)
- TS_W=2: proved. Invariant 3,734 clauses over 248 of 275 flops, 431.74 s.
- TS_W=3: proved. Invariant 3,433 clauses over 250 of 285 flops, 238.34 s.

## BMC on the queue model (nocov variant, all properties)
- ABC bmc3 -F 30 -v, timeout 600 s: depth actually reached 14
  (frame 14 completed at 402.41 s; frame 15 still solving at timeout).
  No counterexample in frames 0..14. Label: bounded to depth 14.
  Earlier attempts (2026-12-09): bmc3 timeout 1200 s, Yosys sat seq-30
  timeout 1200 s (250,943 variables, 675,610 clauses), no counterexample.

## P2 (accounting identity) PDR retry, reduced p2only variant
- ABC pdr -v, timeout 900 s: no verdict. Last completed frame 11
  (260.13 s); frame 12 still solving at timeout. No counterexample.
  Label: inconclusive; bounded to depth 14 by the BMC run above
  (the nocov BMC includes P2).

## P5 (delta chain) PDR retry, reduced p5only variant
- ABC pdr -v, timeout 900 s: no verdict. Last completed frame 13
  (411.95 s); frame 14 still solving at timeout. No counterexample.
  Label: inconclusive; bounded to depth 14 by the BMC run above.

## Covers re-run 2026-12-10 (single-cover variants, bmc3 -F 20)
All 5 reachable:
- gap record emitted: frame 8
- a drop occurred: frame 13
- P5 check fires: frame 6
- two pins pending: frame 5
- three emits: frame 8
