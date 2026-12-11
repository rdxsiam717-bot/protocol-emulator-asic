# Jane Street Protocol Emulator ASIC Competition: compliance checklist

Checked against the competition page and FAQ on 9 Dec 2026, updated
10 Dec 2026 with measured results. Deadline: 18 Jan 2027, 23:59
Anywhere on Earth. Internal submit target: 15 Jan 2027.
RTL freeze: 14 Dec 2026; after that, docs, tests and README only,
unless a flow error forces a fix.

## Hard requirements

- [x] Open-source design in a public repository with RTL and tests.
  Repository: https://github.com/rdxsiam717-bot/protocol-emulator-asic
- [x] Tiny Tapeout IHP 130nm CMOS5L flow, 8x4 tiles set in info.yaml.
- [x] Passing GDS build and precheck at the 60 MHz target on the
  queue-capture RTL: gds #74 (run 48350064390) and gds #67 (run
  48348254048), applied CLOCK_PERIOD 16.667 ns quoted from the
  resolved config, slow-corner setup worst slack +2.4682 ns, TNS 0.0,
  0 violating endpoints, precheck 10/10 on both runs.
- [x] One final-candidate commit with gds, precheck 10/10 and
  gl_test green in the same CI run: commit
  1c14d1f5ce89e9a9e80b4e2293833c12444e4d48, tagged
  `submission-candidate-3` (11 Dec 2026), gds run
  48762178673, test run 48762178705, docs run 48762178769,
  all success. Applied CLOCK_PERIOD 16.667 ns; slow-corner
  setup worst slack +2.4682 ns, fast-corner hold
  +0.1000 ns, 0 violating endpoints, stdcell 38,041,
  utilisation 0.467616. gl_test green on the post-layout
  netlist: TESTS=3 PASS=3 FAIL=0 SKIP=0, simulation time
  32,040,634.99 ns. This docs-only naming correction is
  tagged `submission-candidate-4` after its own all-green
  run and supersedes candidate-3 as the submission pointer.
  The first all-green run was gds #84 (run 48478859119) on
  4913d3b, candidate-1, with TESTS=2 PASS=2, simulation
  time 10,007,999.66 ns, real time 888.33 s. The earlier gl_test
  failures were testbench faults (missing sg13cmos5l_udp.v
  primitives, then USE_POWER_PINS compiled against a netlist
  with no power connections, then VPWR/VGND ties to ports the
  netlist does not have), each root-caused and fixed; the RTL
  never changed.
- [x] Final-RTL decision taken 10 Dec 2026 from gds #76 versus
  #74: prefetch not measurably better overall (slow setup +0.1499
  ns against +2.4682 ns, fast hold −0.0034 ns against +0.1000 ns,
  fmax 65.3441 against 73.7580 MHz, stdcell 38,401 against 38,041,
  utilisation 0.470083 against 0.467616, wirelength 2,307,886 um
  against 2,173,475 um). Queue commit c36a6bf is final, prefetch
  reverted, decision recorded in docs/isa-reference.md and
  docs/verification.md. RTL hash
  0ddb6e5f9bcac8e5e35ce6d94dabb838a5ea3d3183ddb1eab50c9f94570919a7.
- [x] Reprogrammable after fabrication. Two PIO-style state machines
  execute programs loaded over UART at runtime; fixed SPI and I2C
  engines remain as a convenience mode. The 64-word instruction
  memory is two 32-word banks with a per-core bank bit, so the two
  cores can run different banks concurrently (verified in the V2
  bench).
- [x] Architecture and instruction set documentation:
  docs/isa-reference.md (instruction set, host protocol, register
  map, capture queue semantics including depth 8 edge-cycles,
  the prefetch build-and-revert record) and docs/design-plan.md.
- [x] Assembler and toolchain: tools/pioasm.py, tools/host.py
  (including reload-after-reset for the deselection case),
  tools/usb_golden.py and tools/usb_decode_check.py.
- [x] Example programs in examples/: UART TX and RX, SPI master
  (modes 0-3), SPI with chip-select, SPI target, I2C write, JTAG
  shift, PS/2 receiver, USB low-speed TX and RX with ACK, WS2812,
  SWD read, 1-Wire. All rerun on the final RTL in the V2 bench.
- [x] Verification write-up: docs/verification.md, with the
  claims-and-bounds table (proved versus bounded to depth N labels),
  the bugs table, the cell-count definition and reconciliation, and
  the limits section.
- [x] AI tool use described in the write-up, as the rules require
  (Muse for implementation, Claude as reviewer; all decisions by
  the author).
- [x] Sign-up form submitted by Hriduan on 9 Dec 2026 (the form
  sends no confirmation email).
- [ ] Final submission form sent with the repository link. Jane
  Street publishes the form closer to the deadline.
- [x] Gate-level simulation green on the final netlist: the
  1c14d1f run (gds 48762178673) gl_test TESTS=3 PASS=3
  (simulation 32,040,634.99 ns); gds #92 first reached
  TESTS=3 PASS=3 (real 2,895.47 s) and gds #84 had
  TESTS=2 PASS=2 in the first all-green run.

## Judging criteria alignment

- Unique functionality: two concurrent programmable pin engines with
  IRQ synchronisation and open-drain support through direction
  control, a timestamped edge-capture unit (depth-8 arrival-ordered
  queue, one delta record per pin, coalesced gap records), and a
  fixed-engine fallback mode, all behind one UART host link.
- Verification: self-checking SystemVerilog benches (73 engine
  checks; V2 bench with assembler-generated programs loaded through
  the real host protocol), cocotb regression in CI, and formal
  proofs on the capture unit (P1, P3, P4 proved by ABC PDR on the
  reduced model; P2 and P5 inconclusive, bounded to depth 14 by
  BMC; covers 5/5 reachable). Full bounds table in
  docs/verification.md and formal/logs/formal_queue_2026-12-10.md.
- Stretch protocols: low-speed USB is implemented as example
  programs (TX, RX, ACK handshake, CRC-16/USB check value 0xB4C8
  verified against the catalogue value). 10Mbit Ethernet is out of
  scope for this entry.

## Technical constraints from the competition page

- 24 digital pins: the design uses ui[0], uo[0..4] and uio[0..7].
- 1.2 V supply only for 8x4: no analogue or higher-voltage features.
- Demo board clock 60 MHz from the RP2350. The design closes timing
  at CLOCK_PERIOD 16.667 ns with +2.4682 ns slow-corner margin
  (gds #74). UART divider defaults to 521 (115200 baud at 60 MHz)
  and is host-programmable through registers 0x07 and 0x08,
  committing only while the UART is idle. Measured baud errors from
  the V2 bench: 9600 baud measured 9609 (+0.09%), 460800 measured
  461467 (+0.14%).
- State is lost when the design is deselected. tools/host.py
  reload_after_reset reloads programs on each connection.
- External parts belong on a Pmod and must be documented. I2C
  examples need pull-up resistors on SCL and SDA; docs/info.md
  states this.
- SRAM macros are allowed but unused; instruction memory is 64x16
  registers in two banks, inside the standard flow.
- Sign-off means a clean Tiny Tapeout flow and precheck, with
  gate-level simulation strongly recommended. Precheck passes 10/10
  on the queue RTL; gate-level simulation closes with the gl_test
  fix above.

## Remaining work before submission

1. ~~Final-RTL decision from gds #76 versus #74~~ Done 10 Dec
   2026: queue commit c36a6bf final, prefetch reverted.
2. gl_test green in the same run as a passing gds and precheck;
   record the final-candidate hash, run IDs, applied clock period,
   per-corner slack, utilisation and cell count.
3. RTL freeze on 14 Dec 2026.
4. Final verification numbers in docs/verification.md; README pass.
5. Optional short demo video.
6. Submit through the final form once Jane Street publishes it,
   by the internal target of 15 Jan 2027.
