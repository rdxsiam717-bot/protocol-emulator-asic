# Verification write-up

Status: living document, finalised with measured numbers before
submission.

## Approach

Verification runs at four levels, and every level is reproducible
from the public repository with `bash scripts/run_benches.sh`.

1. **Self-checking SystemVerilog testbenches** (`tb/`). The version 1
   bench (`tb/tb_protocol_emulator.sv`, 73 checks) drives the UART
   host protocol against SPI and I2C slave models: PING, register
   access, SPI transfers in all four modes, I2C write, read,
   no-acknowledge and 400 kHz handling, GPIO, baud-divider switching
   and bad-command handling. The version 2 bench (`tb/tb_v2.sv`,
   2230 checks) loads assembler output through the real LOAD_IMEM
   command path and runs the example programs end to end: UART, SPI
   (master, slave, 16-bit), I2C, JTAG, PS/2, USB low-speed with ACK
   handshake, WS2812, SWD, 1-Wire, cross-bank concurrency, and the
   capture spec-conformance section.
2. **cocotb regression in CI** (`test/`). Three tests: host-protocol
   checks, a PIO square-wave test, and a protocol test that runs UART
   transmit and SPI master programs and decodes the pins. The same
   suite runs at gate level on the hardened netlist (gds #92:
   TESTS=3 PASS=3).
3. **Random constrained verification** (`tools/rand_verify/`): a
   cycle-accurate reference model against the RTL over 50 seeds,
   8,470,088 instructions, 0 mismatches. Its limits are stated in
   the random-verification section below.
4. **Formal checks** on the capture unit and the state-machine core:
   capture properties P1, P3 and P4 proved on the reduced model
   (TS_W=2 and TS_W=3), BMC bounded to depth 14 on the full harness,
   P2 and P5 inconclusive. Labels are exact in the claims table.

## Results

- Version 1 bench: ALL 73 CHECKS PASSED.
- Version 2 bench: ALL 2230 V2 CHECKS PASSED. Measured UART baud:
  9609 at the 9600 setting (+0.09 percent) and 461467 at the 460800
  setting (+0.14 percent).
- cocotb: TESTS=3 PASS=3 on RTL and at gate level (gds #92,
  simulation 32,040,634.99 ns).
- Hardening: the final-candidate evidence run is commit
  1c14d1f (tag `submission-candidate-3`, 11 Dec 2026): test
  run 48762178705, docs run 48762178769 and gds run
  48762178673 all success, precheck 10/10, gl_test
  TESTS=3 PASS=3 (simulation 32,040,634.99 ns). Timing
  +2.4682 ns slow-corner setup slack and +0.1000 ns
  fast-corner hold at CLOCK_PERIOD 16.667 ns, 0 violators,
  worst-corner fmax 73.7580 MHz, stdcell 38,041,
  utilisation 0.467616. gds #84 was the first all-green run
  (candidate-1); gds #92, #93 and #98 repeat the same timing
  and metrics on the unchanged RTL. This docs-only naming
  correction is tagged `submission-candidate-4` after its
  own all-green run and supersedes candidate-3 as the
  submission pointer.

## AI tool use

Two AI tools were used, in different roles.

- **Muse** (Meta's personal AI agent, model Muse Spark) wrote the
  RTL, the assembler, the testbenches, the host tools and this
  documentation, ran the simulations and hardening flows, and
  reported the measured numbers quoted here.

CLAUDE (Anthropic's chat assistant, used by the author through the chat interface; no access to the repository, CI or tools):
- Read the Jane Street announcement and FAQ and summarised the rules and judging criteria.
- Proposed an initial architecture sketch and the timestamped edge-capture idea. Muse compared the sketch with its own design; Muse's design was kept and the edge-capture idea was adopted.
- Wrote the specification and review prompts the author gave to Muse, including the rule to report only measured numbers.
- Reviewed Muse's reports for inconsistencies and unsupported claims (stale numbers, bounded versus proved formal labels, timing analysis after the failed gds runs) and suggested the arrival-ordered capture queue that replaced the age-key logic. Muse measured, built and verified it.
- Some of its advice was overridden by measurement: it advised keeping the instruction memory at 32 words unless a program needed more, and Muse kept the 64-word banked memory; it proposed a 20,000-cell limit that was not a competition rule and was dropped.
- Claude did not write, run or change any RTL, testbench, flow run or repository file. Every number in this repository comes from Muse's runs, relayed by the author.

AUTHOR (Hriduan Omor Siam):
- I chose to enter this competition and read the announcement and FAQ.
- I directed the project and used two AI tools: Muse to build and verify the design and Claude as a chat assistant for planning and review. I passed prompts and reports between them.
- I decided to keep Muse's two-core design instead of Claude's one-core sketch, to add the timestamped edge capture, and to keep the design as built instead of cutting it to 25K cells.
- Claude wrote most of the prompts I sent to Muse, including the rules to report only measured numbers and to label formal results as proved or bounded. I sent them and asked Muse for measured results.
- I approved the freeze plan, the queue capture design over the prefetch variant after Muse measured both, and the tagging rule for the final commit. Claude proposed the freeze and the tagging rule.
- I asked for a final audit of the repository against the competition rules and told Muse which findings to fix.
- I read Muse's reports, the README, the ISA document and the verification write-up.
- I submitted the Jane Street sign-up form.
- I did not write the RTL, the assembler or the testbenches. Muse did.

Every claim in this write-up comes from a simulation or CI run
recorded in the repository history, and each one can be reproduced
with the commands in the README.

## Bugs the benches caught and the permanent fixes

- **Baud change garbled its own reply.** Writing the low divider
  byte first produced a transient divider, and the reply left at
  the wrong rate. The divider now sits in a shadow register and
  commits only while the UART and command logic are idle, so a
  baud change can never corrupt the reply that requested it.
  Implausible dividers below 16 are ignored.
- **A stopped state machine masked the next program's inputs.**
  Pin directions from an earlier program persisted through the
  combined pin state, so an SPI target program waited forever on
  a chip-select pin that a stopped companion machine still drove.
  A disabled or restarted state machine now releases all of its
  pins, and the formal harness proves a disabled machine drives
  no pins.

## USB low-speed loopback

The USB transmitter and receiver programs were verified in a
loopback test: a DATA0 packet with payload 0x5A, generated by the
host tool with correct CRC5 and CRC16, is transmitted by one state
machine and sampled by the other. The original test checked the
660 ns bit period at 50 MHz and compared all 43 sampled symbols
against the expected stream; both checks passed as part of the
440-check version 2 bench. The current test runs at 60 MHz,
checks the 666.7 ns symbol period and symbol uniformity, and
compares the stream against independent golden vectors (see the
boundary-tick section below).

## Known limitations

- EXEC and side-set instructions are not implemented; EXEC executes as
  a no-operation. The ISA reference states this plainly.
- The clock divider is integer only.
- I2C clock stretching is not supported by the fixed engine. The
  programmable engine can wait on SCL through WAIT PIN, and an example
  extension is future work.
- The design targets the 60 MHz demo-board clock. A 50 MHz clock would need divider values 434 (UART), 24 (SPI)
  and 124 (I2C) by arithmetic; no 50 MHz run of the final RTL was
  measured, and the USB programs' 40-clock symbols do not divide
  evenly at 50 MHz. This retarget is unmeasured (see What was NOT
  verified).

## Instruction-memory banks

The bank section of `tb/tb_v2.sv` loads two different programs: a slow
square wave (`examples/bank_slow`, 64 state-machine cycles) at address 0
and the fast square wave (32 cycles) at address 32. It runs bank 1 and
checks the 320-clock period, then runs bank 0 and checks the 640-clock
period. Running bank 0 after bank 1 is what makes the test distinguishing:
a single 32-word memory would alias the address 32 load onto address 0,
overwrite the slow program, and the bank 0 run would show the fast period.
That failure was confirmed on a no-bank variant built for the cell-cap
comparison (1 failure in a 76-check distinguishing bench, exactly the
bank 0 check), while the banked design passes.

## Timestamped edge capture

The capture section of `tb/tb_v2.sv` runs 50 checks: per-pin single
edges in both directions with deltas of 18 to 22 cycles, polarity
filtering, simultaneous edges on two pins (pin order, second delta
zero), back-to-back edges one cycle apart, a span of about 165,000
cycles reconstructed from one gap record plus its delta remainder,
overflow behaviour (12 toggles without popping set the overflow
flag with at least five counted drops, and clearing works), reset
behaviour, and two decode demonstrations: a UART frame captured on
one pin decodes to 0x41, and I2C start and stop conditions decode
from two pins. The latched-timestamp test runs a core program that
pushes 0x12345678 continuously while pin 3 edges 700,000 cycles
apart; both records survive the core traffic and the reconstructed
delta reads 700,000 cycles within 3, proving the timestamp is taken
at detection and not at emit.

`formal/formal_capture.sv` checks capture properties with Yosys SAT
bounded to depth 30 on a reduced-counter instance (a bounded
result, not a proof): capture never pushes into
a full FIFO, the overflow flag tracks counted drops, and every
emitted record's pin was pending. The accounting identity (edges
equal emitted plus dropped plus pending) and the reconstruction
identity (host time from gap records and deltas equals true
detection time) found no counterexample in any trace run; their
full proofs exceeded the solver time budget on this machine and
are reported as inconclusive rather than proved. The trace runs
did expose three real design flaws, each fixed and retested:
pin-order emission could produce negative deltas, gap records
double-counted one wrap when the pending timestamp was below the
previous one, and a full FIFO could starve capture records behind
core pushes.

## Clock retarget to 60 MHz

The Tiny Tapeout demo board clock is 60 MHz, so the design targets
60 MHz: `clock_hz` in info.yaml is 60000000 and the synthesis clock
period is 16.667 ns. Defaults at 60 MHz: UART divider 521
(115200 baud), SPI_DIV 29 (SCK 1 MHz), I2C_DIV 149 (SCL 100 kHz).
USB low-speed symbol time is 40 clocks = 666.7 ns exactly. The
capture 31-wrap pending limit is 31 x 65,536 = 2,031,616 cycles,
33.9 ms at 60 MHz; the host drains the 12-record buffer in about
15 ms at 115200 baud, inside that limit. Both benches were rerun
at a 60 MHz testbench clock after the retarget.

## USB boundary tick: quantified and removed

The first transmitter program used autopull. At each 16-symbol
word boundary the boundary symbol lasted 34 clocks instead of 33
at 50 MHz: a worst symbol-period error of +20 ns (+3.0 percent)
on boundary symbols, and +40 ns total drift over a 43-symbol
packet (0.14 percent average rate error). Low-speed USB allows a
bit-rate tolerance of 1.5 percent, so the per-symbol error at
boundaries exceeded the tolerance even though the packet-average
error did not. The transmitter was rewritten to pull explicitly
once per 8-symbol word with the pull clock counted inside the
symbol timing. Every symbol now lasts exactly 40 clocks at
60 MHz. The testbench measures every pin-change interval during
the packet and checks each is a whole number of 666.7 ns symbols
within one clock, and the received stream is checked against
golden vectors from `tools/usb_golden.py`, an independent
USB-specification implementation (NRZI, bit stuffing, CRC16)
separate from the packet generator in `tools/host.py`. The two
implementations agree on all tested payloads.

## Bugs found, and the technique that found each

| Bug | Found by | Fix |
|---|---|---|
| Response buffer uninitialised; synthesis check reported undriven bits and hardening failed | Yosys `check -assert` in the pre-push gate | Reset-initialise the response buffer |
| UART baud divider changed mid-frame and corrupted transfers | Testbench divider-switch test | Shadow divider commits only while the link is idle; values below 16 ignored |
| Disabled or restarted state machine kept driving pins | Formal assertion (pin release) | Clear pin output and enable on disable and restart |
| I2C master sampled ACK on the wrong phase | Self-checking I2C testbench model | Sample ACK during the SCL high phase |
| USB transmitter starved mid-packet (UART pushes slower than symbols) | Loopback bench waveform comparison against the Python model | Preload packet words, restart without FIFO flush |
| USB test armed its edge capture after the enable write and missed the packet | Waveform inspection (first divergence cycle) | Arm capture in a parallel fork |
| Testbench wrote FIFO_DATA staging intending a threshold, rotating staged words by one byte (the 3,300 ns reading) | OSR value inspection in simulation | Remove the stray write; the assertion was correct |
| USB receiver lost phase at each 16-symbol word boundary | Cycle-by-cycle symbol comparison (divergence at symbol 16) | Continuous sampling with autopush, no re-wait per word |
| USB boundary symbol one clock long (autopull) | Symbol-interval measurement in the bench | Explicit pull counted inside symbol timing; 8 symbols per word |
| Capture emitted in pin order, producing negative deltas | Capture stress test with out-of-order pending edges | Oldest-first emission by sequence number |
| Capture gap accounting missed the modulo borrow | Wrap reconstruction test | Gap count = epoch difference minus borrow |
| Capture records starved behind core pushes and dropped | Latched-timestamp test under core traffic | Capture-priority arbitration; core PUSH stalls one cycle |
| Stale capture timestamp base after re-enable produced negative deltas | Reset behaviour test | Counter-reset pulse in CAPTURE_CFG |
| Formal harness shadow counters wrapped at 64 edges (false violations) | Counterexample inspection | Widen shadow counters; fix harness reset sequencing |
| Capture sequence-number ordering wrapped under dense edges, breaking oldest-first emission | Formal counterexample at TS_W=2 (P5 reconstruction) | Emit by timestamp age key {epoch difference, timestamp}; sequence registers removed |
| Capture age-key selection was the timing limiter at 20 ns (gds #62 slow setup −5.7793 ns, 119 logic cells) | Post-route STA on gds #62 | Replaced the age-key tree with an arrival-ordered queue (depth-8 entries of epoch, timestamp, pin mask and direction mask; head drains in pin order; timestamps still latched at detection). Standalone synthesis: 967 cells and 122 logic levels against 1,600 cells and 191 levels for the age-key design. Behaviour differences: a pin may edge again while queued (the age-key design dropped that edge), and the pending limit is 8 edge-cycles (up to 64 events) instead of 8 pins; the 31-wrap epoch limit is unchanged |
| 1-Wire program looped forever after the eighth write bit | V2 waveform trace (Y decrementing past zero, write slots repeating) | The write-1 path fell through into the write-0 body, whose Y-- jump looped back. Added an explicit jump to the read slot after the write-1 loop exit and folded one nop into a delayed mov to stay inside 32 words |
| ABC mapped a buffer to sg13cmos5l_IOPadOut4mA; OpenROAD GlobalPlacement failed with GRT-0010 "Instance _31316_ is not placed" (gds #51/#53/#54, identical error) | CI gds log + synthesized netlist inspection | IO pad cells excluded from synthesis mapping via EXTRA_EXCLUDED_CELLS in src/config.json; the IO liberty is in the synthesis library set and its pad cells were not in the default exclusion list |
| AIGER formal model disagreed with RTL on reset behaviour (P2 counterexample that RTL replay does not reproduce) | Counterexample replay on RTL in iverilog | My SDFFE techmap applied the enable mux after the reset gate, so an inactive enable blocked synchronous reset; real $_SDFFE_ semantics give reset priority. Techmap regenerated (enable mux first, reset override second); P1/P3/P4, TS_W=3 and covers re-proved on the fixed model, P2 bounded clean |
| Stale generated USB hex files (truncated, delay fields dropped) hung the bench | Hierarchical PC trace against expected program flow | Regenerate hex from assembler; preflight checks hex freshness |
| Reload-after-reset test hung because PIN_MODE resets to the fixed engines | Bench hang localisation after reset | Host rewrites PIN_MODE to PIO after reset or deselect |

## How AI tools were used

Two AI tools were used, under human direction and review.

Muse (Meta's personal agent, running as the author's assistant
"Faw") did the implementation work in this repository: it drafted
and iterated the SystemVerilog RTL, the testbenches, the
assembler, the host tool and the documentation; ran the
simulations, formal checks, synthesis and GitHub pushes; and
diagnosed failures from waveforms, logs and counterexamples.

Claude (Anthropic) acted as reviewer and design critic through
the author: it proposed the timestamped edge-capture feature and
its constraints, set the acceptance criteria at each stage
(measured numbers only, failures reported as plainly as passes,
no timeout counted as a pass), and reviewed the measured results
before each stage was pushed.

Every design decision, requirement and acceptance call was made
by the human author. No result in this write-up was accepted
from an AI claim: each number comes from a simulation, formal or
synthesis run whose output was inspected, and failures and
inconclusive proofs are reported as such. The repository history
shows the sequence of changes and the checks that gated each
push (`scripts/preflight.sh`).


## Verification claims and their bounds

Every claim below states its bound. A bounded result is never
called a proof.

**Host protocol**
- Method: V1 bench
- Bound / status: Fixed SPI/I2C engines and GPIO: 73/73 checks PASS at 60 MHz (simulation)

**PIO cores and capture**
- Method: V2 bench
- Bound / status: Cores, bank, capture, USB loopback, reload after reset, concurrent cores: ALL 2230 V2 CHECKS PASSED at 60 MHz on the final queue capture RTL (simulation, preflight gate 2026-12-10; the bench now includes the capture spec-conformance section: four-pin same-cycle edge set with one record per pin, true delta on the first record and zero on the rest, plus a full-queue stress case with exact accounting, 64 accepted + 176 dropped = 240 pin-events). Measured baud: 9600 measured 9609 (bit 104062 ns, +0.09%), 460800 measured 461467 (bit 2167 ns, +0.14%). Demo programs rerun on the final RTL in this bench: UART, SPI modes 0-3, I2C read and write at 100 and 400 kHz, PS/2, JTAG, USB, WS2812, SWD, 1-Wire

**PIO pin behaviour**
- Method: Formal (Yosys sat, 8 assertions: pin release, FIFO, wrap)
- Bound / status: Bounded to depth 30, no counterexample

**Capture P1 arbitration**
- Method: Formal (ABC PDR, AIGER from reduced harness)
- Bound / status: Proved on the reduced model (TS_W=2 and TS_W=3, 2 pins), bounded to depth 14 by BMC on the full harness

**Capture P3 overflow tracks drops**
- Method: Formal (ABC PDR)
- Bound / status: Proved on the reduced model (TS_W=2 and TS_W=3, 2 pins), bounded to depth 14 by BMC on the full harness

**Capture P4 emitted pin was pending**
- Method: Formal (ABC PDR)
- Bound / status: Proved on the reduced model (TS_W=2 and TS_W=3, 2 pins), bounded to depth 14 by BMC on the full harness

**Capture P2 accounting identity**
- Method: Formal (ABC BMC/PDR on AIGER, fixed techmap)
- Bound / status: INCONCLUSIVE: PDR reached frame 11 at 260.13 s with a 900 s timeout and no counterexample; bounded to depth 14 by BMC (frame 14 at 402.41 s, 600 s timeout, no counterexample). A PDR counterexample on the earlier AIGER model was traced to a bug in my SDFFE techmap (enable applied before synchronous reset, so reset was blocked while enable was low); replaying that trace on the RTL holds the identity every cycle. Techmap fixed (reset priority over enable) and all AIGER results re-run

**Capture P5 time reconstruction**
- Method: Formal (Yosys sat, ABC BMC)
- Bound / status: INCONCLUSIVE: one counterexample against the pre-fix RTL (sequence-order wrap, fixed). A later mismatch traced to harness modelling, not RTL: the DUT fresh-enable cycle latches no edges by design, while the harness counted that cycle's edge; harness counting gate corrected to the cycle after reset release with the reason documented. Re-verification on the corrected harness: PDR reached frame 13 at 411.95 s with a 900 s timeout and no counterexample; bounded to depth 14 by BMC. No counterexample against the fixed RTL with the corrected harness

**Capture covers**
- Method: Cover checks (negated-assert reachability, fixed techmap)
- Bound / status: 5 covers reachable within depth 20 on the 2-pin reduced harness, re-run 2026-12-10 on the queue model: gap record emitted (frame 8), drop occurred (frame 13), P5 check fires (frame 6), two pins pending (frame 5), three emits (frame 8)

**ABC PDR engine**
- Method: ABC classic `pdr` on Yosys AIGER
- Bound / status: `&pdr`/`&iprove` absent in this ABC build, but classic `pdr` exists. AIGER export needed gate-level SDFF/SDFFE techmaps and `setundef -zero`; constraints folded with `fold` (unfolded PDR reports a frame-0 assertion artifact). Initial state is the post-reset state: every latch zero-initialises, all design registers reset to zero, and the harness holds reset asserted for its first two cycles. `setundef -zero` replaces x/z constants with 0; measured replacement count is 0 bits (0 $undef cells, 0 x/z literals in the pre-setundef design), so it is a no-op safeguard in this flow. K-induction with helper invariants timed out at 900 s. P1/P3/P4 re-proved on the fixed techmap for the age-key RTL: invariant 37 clauses, 46 of 124 flops (TS_W=2); TS_W=3: 43 clauses, 52 of 134 flops. Queue capture RTL re-proved 2026-12-09: invariant 3,734 clauses, 248 of 275 flops (TS_W=2, 431.74 s); TS_W=3: 3,433 clauses, 250 of 285 flops (238.34 s); covers 5/5 reachable (frames 8/13/6/5/8); BMC on the queue model bounded to depth 14 (ABC bmc3 -F 30 -v reached frame 14 at 402.41 s, frame 15 unsolved at the 600 s timeout, no counterexample in frames 0..14; earlier bmc3 and Yosys sat attempts timed out at 1200 s); P2 PDR retry on the reduced p2only variant inconclusive (900 s timeout, last completed frame 11 at 260.13 s, no counterexample); P5 PDR retry on the reduced p5only variant inconclusive (900 s timeout, last completed frame 13 at 411.95 s, no counterexample); covers re-run 2026-12-10, 5/5 reachable (frames 8/13/6/5/8). Full log: formal/logs/formal_queue_2026-12-10.md

**USB CRC correctness**
- Method: Published CRC-16/USB catalogue check value
- Bound / status: Golden CRC reproduces 0xB4C8 for "123456789" and matches the catalogue function on 6 payloads

**USB packet format**
- Method: Independent bit-level decoder
- Bound / status: SYNC, stuffing, PID complement and CRC residue 0xB001 verified on 6 payloads (`tools/usb_decode_check.py`)

**USB symbol timing**
- Method: Bench interval monitor at 60 MHz
- Bound / status: Every symbol 40 clocks = 666.7 ns; no boundary tick

**GDS and gate-level sim**
- Method: Tiny Tapeout flow on GitHub Actions
- Bound / status: Stage A gds #36 and Stage B gds #39 Success (precheck 10/10, gl_test 2/2). Stage C pre-fix gds #50: gds job Success 2h 07m 43s, precheck 10/10 passed, gl_test failed on a stale sg13g2 path in our test Makefile (runner provides the sg13cmos5l tree); overall run Failure from gl_test alone. All hardening runs (#36/#39/#50/#53) used PDK ihp-sg13cmos5l, library sg13cmos5l_stdcell, LibreLane 3.1.0rc1, so cell and timing numbers are comparable across runs. The flow fails the gds job on setup violations at any corner in TIMING_VIOLATION_CORNERS (all corners here), as gds #62 showed; it also fails on DRC, LVS, XOR, PDN, linter and synthesis-check errors. The applied CLOCK_PERIOD comes from src/config.json; info.yaml clock_hz does not override it in this flow. Runs before b8ed030 used 20 ns; CLOCK_PERIOD 16.667 was set in commit b8ed030 (2026-12-09) and gds #66 is the 16.667 baseline run on the age-key RTL. gds #62 (fixed capture RTL, pad exclusion, 20 ns): setup worst slack −5.7793 ns slow corner (596 endpoints, TNS −2205.46 ns), hold +0.1039/+0.6113/+0.2868 ns fast/slow/typ; worst paths are the capture age-key selection (119 logic cells, arrival 26.3828 ns), then instruction fetch (+0.2531 ns). gds #66 (age-key RTL, applied CLOCK_PERIOD 16.667 ns from the resolved config): Failure at Checker.SetupViolations; slow setup WS −9.4518 ns, TNS −4533.3396 ns, 783 violating endpoints, worst-corner fmax 38.2865 MHz, typ setup WS +0.0500 ns; hold closes at every corner; IOPad instances 0 of 33,604. gds #74 (queue capture, 16.667 ns): gds job Success (1h 51m), precheck passed 10/10, setup closes at every corner (slow WS +2.4682 ns, TNS 0.0, 0 violating endpoints, worst-corner fmax 73.7580 MHz; typ +6.4118 ns; fast +8.8445 ns), hold closes at every corner, IOPad instances 0 of 32,820, tt_submission present. Its gl_test failed at elaboration (6,486 errors, missing ihp_dff_r/ihp_mux2/ihp_mux4 UDP primitives); sg13cmos5l_udp.v is now in the test Makefile compile list. gds #67 (same queue RTL): gds job Success 2h 18m 26s, precheck passed 10/10 in 1h 9m 44s, timing identical to #74 (slow WS +2.4682 ns, 0 violators), gl_test failed the same way; run Failure from gl_test alone. gds #76 (queue + prefetch register, applied CLOCK_PERIOD 16.667 ns): Failure at Checker.HoldViolations after 1h 46m 35s; setup closes at every corner (slow WS +0.1499 ns, TNS 0.0, 0 violators; typ +5.0895; fast +7.9668) but fast-corner hold WS is −0.0034 ns with 1 violating endpoint (sm0.enable to sm0.div_cnt[10]); no tt_submission, precheck and gl_test skipped. Final-RTL decision, 10 Dec 2026: prefetch is not measurably better overall than the queue RTL of #74 (slow setup margin +0.1499 ns against +2.4682 ns, fast hold −0.0034 ns against +0.1000 ns, worst-corner fmax 65.3441 MHz against 73.7580 MHz, stdcell instances 38,401 against 38,041, utilisation 0.470083 against 0.467616, routed wirelength 2,307,886 um against 2,173,475 um; only worst reg-to-reg slack improved, +4.9172 ns against +3.1091 ns, because the limiter moved to the pin-input fetch-address path uio_in[4] to sm1.instr[1]). The queue commit c36a6bf is final and the prefetch register is reverted; RTL hash 0ddb6e5f9bcac8e5e35ce6d94dabb838a5ea3d3183ddb1eab50c9f94570919a7. RTL freeze 14 Dec 2026. Per-commit RTL hashes recomputed from git (SHA-256 of src/*.sv concatenated in filename order at each commit): 3f7f2f7 7db87f5bcab4ffefdcdb3d5f4917222b9e29fc135e88c05cc615da4691533d27; 9410853, a2101fb, 5bd6a9e, dc4f224, 240913c and b8ed030 all 6d56790c5f60c20fc4eeeba2bb8262ec026fc118b32c58ed96796173df43d085 (config, test and docs commits, RTL unchanged); c36a6bf 0ddb6e5f9bcac8e5e35ce6d94dabb838a5ea3d3183ddb1eab50c9f94570919a7 (queue, final); a1687e2 eb7c1c32b46705b25b83afde55c8abad023ba2b9d1768228f8d7412b1d0e3448 (prefetch, reverted).

**60 MHz timing**
- Method: Hardening timing report
- Bound / status: Closed: gds #74/#84 slow-corner setup slack +2.4682 ns at CLOCK_PERIOD 16.667 ns, 0 violators, worst-corner fmax 73.7580 MHz

**Instruction fetch**
- Method: A prefetch-register variant was built (16-bit instruction register per core, next fetch address computed during execution, one fetch per core per cycle, no bubble, instruction timing semantics unchanged) and verified in simulation (V1 73 checks, V2 2,028 checks, PIO formal clean to depth 30). Its hardening run gds #76 failed hold by 0.0034 ns at the fast corner and cut the slow-corner setup margin to +0.1499 ns, because the limiter moved to the pin-sampled fetch-address path into the prefetch register. Decision 10 Dec 2026: prefetch reverted, queue commit c36a6bf final. The final RTL fetches combinationally from the pc register through the 64-word instruction-memory mux; its worst reg-to-reg path in gds #74 is imem[11][0] to sm1.isr[26] at +3.1091 ns. RTL hash 0ddb6e5f9bcac8e5e35ce6d94dabb838a5ea3d3183ddb1eab50c9f94570919a7.
- Bound / status: 16.667 ns closure with at least 1 ns margin met by the queue RTL in gds #74 (+2.4682 ns slow-corner margin), ahead of the 20 December 2026 checkpoint.

## Cell-count definition

One definition is used everywhere in these documents: **cells =
standard-cell instances excluding fill cells**
(`design__instance__count__stdcell` in the LibreLane
`metrics.csv`). The tap-cell count is 0 (see the reconciliation
below); the
metrics file does not report them separately.

Reconciliation for the two hardened stages (metrics.csv):

| Run | Total instances | Fill cells | Cells (stdcell, excl. fill) | Run-page figure (also excl. tie and antenna) |
|---|---|---|---|---|
| gds #36 Stage A | 102,284 | 80,031 | 22,253 | 20,362 |
| gds #39 Stage B | 103,146 | 76,972 | 26,174 | 23,650 |

The last column is the Tiny Tapeout run-page figure. Its
difference from the stdcell column (1,891 in #36; 2,524 in
#39) was originally read as a tap-cell count; the gds #50
reconciliation in the final-candidate section below shows
that the run-page figure subtracts tie cells and antenna
cells as well as fill, so these differences are tie-plus-
antenna counts on that definition, not tap cells. The final
netlists measured for #50 and #84 contain zero tap-cell
instances. Earlier text quoting 20,362 and 23,650 used the
run-page definition; those figures are superseded by 22,253
and 26,174 under the definition above. Synthesis-only cell counts (17,590 /
19,188 / 24,320) are Yosys `stat` counts before hardening and
are labelled as synthesis counts where used.

Hold buffers (2,668 in #36; 3,077 in #39) are inserted by
timing repair to fix hold violations: paths so short that data
arrives before the capturing clock edge at the fast corner.
They grow with flop count and with short flop-to-flop paths
(the instruction memory and FIFO pointers here). They are a
normal cost of a flop-heavy design, not a defect; the count is
reported at every gds run.

Final design reconciliation (gds #82, same numbers in #74 and
#67): the synthesis netlist carries 32,820 sg13cmos5l instances
(0 of them IO pad cells). The hardened design reports 38,041
cells under the definition above (total instances 109,634,
including 71,593 fill cells), at utilisation 0.467616. The
difference of 5,221 cells is accounted for exactly by
place-and-route additions: 4,489 timing-repair buffers, 536
clock-tree buffers and inverters (533 + 3) and 196 antenna
cells (4,489 + 536 + 196 = 5,221). The hardened breakdown by
class: 3,516 sequential, 19,653 multi-input combinational,
8,999 buffers, 652 inverters, 4,489 timing-repair buffers
(the 3,746 hold buffers are a sub-count of the buffer
classes), 536 clock cells and 196 antenna cells; these sum to
38,041. **The final count is 38,041 cells at utilisation
0.467616. The design occupies 8x4 = 32 tiles, so at the
organizers' rough guideline of about 1K cells per tile (about
32,000 cells) the final design is above that guideline**; it
fits the 8x4 tile area with clean GDS and precheck 10/10,
which is the binding limit.

### Final candidate cell and area table

Final candidate: queue design, RTL commit c36a6bf (RTL hash
0ddb6e5f9bcac8e5e35ce6d94dabb838a5ea3d3183ddb1eab50c9f94570919a7).
The final-candidate evidence commit is
1c14d1f5ce89e9a9e80b4e2293833c12444e4d48 (docs only; RTL
unchanged), tagged `submission-candidate-3` on 11 Dec 2026.
Its run set is test 48762178705, docs 48762178769 and gds
48762178673: all success, precheck 10/10, gl_test
TESTS=3 PASS=3 FAIL=0 SKIP=0 on the post-layout netlist
(simulation 32,040,634.99 ns). This naming-correction commit
changes docs only, is tagged `submission-candidate-4` after
its own all-green run, and supersedes candidate-3 as the
submission pointer with identical RTL and metrics. The
first all-green run was gds #84 (run 48478859119) on commit
4913d3bb277d759dc28077dae4e663185a27b6de, tagged
`submission-candidate-1`: gds job success, precheck 10/10,
and gl_test green in the same run —
TESTS=2 PASS=2 FAIL=0 SKIP=0 on the post-layout netlist
(`test/gate_level_netlist.v` copied from `tt_submission/*.v`),
compiled with sg13cmos5l_io.v, sg13cmos5l_stdcell.v and
sg13cmos5l_udp.v and without USE_POWER_PINS; simulation time
10,007,999.66 ns, real time 888.33 s. Applied CLOCK_PERIOD
16.667 ns (resolved config; every corner SDC confirms
`create_clock -name clk -period 16.6670`). Timing: slow-corner
setup worst slack +2.4682 ns, fast-corner hold +0.1000 ns, 0
setup and 0 hold violating endpoints, fmax 73.7580 MHz —
identical to gds #67, #74, #82 and #83, as expected for a
deterministic flow on unchanged RTL. The two earlier gl_test
failures were testbench faults, root-caused and fixed: #82
compiled with USE_POWER_PINS while the hardened netlist carries
no VDD/VSS connections, so the power-aware cell models forced
every flop output to X; #83 tied VPWR/VGND ports the netlist
does not have and failed at elaboration. Dropping
USE_POWER_PINS (4913d3b) is the correct fix, verified locally on
the post-layout netlist before pushing. A third gate-level test
was then added (commit 2ecfd8d): it loads and runs real protocol
programs on the hardened netlist — a UART TX program whose 0xA5
byte is decoded from pin edges, and an SPI master program checked
against a cocotb SPI slave (MOSI 0xA5, MISO 0x3C). Run gds #92
(run 48523067739) passed all three gate-level tests:
TESTS=3 PASS=3 FAIL=0 SKIP=0, simulation time 32,040,634.99 ns,
real time 2,895.47 s (protocol test 1,992.340 s of it), precheck
10/10, timing identical to #84. Sources for the table
below: `tt_submission/stats/metrics.csv`
and `tt_submission/stats/synthesis-stats.txt` from that run,
the post-PnR state report (`55-openroad-stapostpnr`), and
standalone Yosys synthesis for the per-module rows (slow
corner liberty sg13cmos5l_stdcell_slow_1p08V_125C, default ABC
script; the flow synthesis uses DELAY 4, so standalone counts
are smaller and are labelled as standalone).

| Number | Value | Definition and source |
|---|---|---|
| Flow synthesis cells | 32,820 | Instances in the Yosys synthesis netlist (`design__instance__count`, 06-yosys-synthesis state; synthesis-stats.txt "32820 cells", area 483,298.9 um2) |
| Standalone synthesis, whole design | 13,079 cells, 126,722.7 um2 | Yosys `stat` on the flat top module, slow liberty, default ABC script (not the flow's DELAY 4) |
| PIO state machine core (each) | 2,946 cells, 29,454.5 um2 | Standalone `stat`, module pio_sm (x2 in the design) |
| Capture queue unit (each) | 967 cells, 8,145.6 um2 | Standalone `stat`, module capture_unit (x2) |
| FIFO (each) | 198 cells, 1,507.8 um2 | Standalone `stat`, module fifo_sync (x4) |
| Instruction memory, fetch, host registers and PIO glue | 2,622 cells, 32,100.7 um2 | By subtraction: pio_block standalone (11,240 cells, 113,332.1 um2) minus 2 cores, 2 capture units and 4 FIFOs |
| UART host link (TX + RX) | 423 cells, 3,619.6 um2 | Standalone `stat`: uart_tx 168 cells / 1,404.3 um2, uart_rx 255 / 2,215.3 um2 |
| SPI engine | 151 cells, 1,101.3 um2 | Standalone `stat`, module spi_master |
| I2C engine | 204 cells, 1,565.1 um2 | Standalone `stat`, module i2c_master |
| Top level (host protocol, pin mux, registers) | 1,061 cells, 7,104.6 um2 | By subtraction: flat standalone total minus pio_block and the four engines |
| Hardened cells, excluding fill | 38,041 | `design__instance__count__stdcell` (metrics.csv): standard-cell instances excluding fill cells |
| Hardened cells, excluding fill and tap | 38,041 | Tap-cell count is 0: the final netlist contains no sg13cmos5l tap-cell instances (fill is 71,593 = fill_1 11,403 + fill_2 10,544 + decap_4 8,503 + decap_8 41,143, counted in the final netlist) |
| Cells excluding fill, tie and antenna | 34,689 | 109,634 − 71,593 fill − 3,156 tie cells (tiehi 3,153 + tielo 3, counted in the final netlist) − 196 antenna cells (`design__instance__count__class:antenna_cell`); the Tiny Tapeout run-page definition |
| Sequential cells | 3,516 | `design__instance__count__class:sequential_cell` |
| Multi-input combinational cells | 19,653 | `design__instance__count__class:multi_input_combinational_cell` |
| Inverters | 652 | `design__instance__count__class:inverter` |
| Buffers (plain) | 8,999 | `design__instance__count__class:buffer` |
| Timing-repair buffers | 4,489 | `design__instance__count__class:timing_repair_buffer` |
| Hold buffers | 3,746 | `design__instance__count__hold_buffer`; a sub-count inside the buffer classes above (it overlaps them and must not be added again) |
| Clock buffers and inverters | 533 + 3 = 536 | `design__instance__count__class:clock_buffer` and `clock_inverter` |
| Antenna cells | 196 | `design__instance__count__class:antenna_cell` |
| Tap cells | 0 | Counted in the final netlist; none present |
| Fill cells | 71,593 | `design__instance__count__class:fill_cell` (excluded from the 38,041) |
| Total instances | 109,634 | `design__instance__count` = 38,041 + 71,593 |
| Standard-cell area | 564,961 um2 | `design__instance__area__stdcell` |
| Core area | 1,208,170 um2 | `design__core__area` (core 1718.40 x 703.08 um) |
| Die area | 1,225,260 um2 | `design__die__area` (1724.16 x 710.64 um) |
| Instance utilisation | 0.467616 | `design__instance__utilization`: standard-cell area over core area |
| Routed wirelength | 2,173,475 um | `route__wirelength`; the flow reports no routing-utilisation percentage in metrics.csv |

The class counts 3,516 + 19,653 + 652 + 8,999 + 4,489 + 536 +
196 sum to 38,041 exactly. The hold-buffer count (3,746) is
the one overlapping class: those buffers are already counted
inside the buffer classes. The synthesis-to-hardened growth
of 5,221 cells (38,041 - 32,820) is exactly the physical
additions: 4,489 timing-repair buffers + 536 clock cells +
196 antenna cells.

Area, final wording. The authoritative numbers are the
measured values from the final run's resolved config and
metrics.csv:

- Die: `DIE_AREA [0, 0, 1724.16, 710.64]` um in the resolved
  config (`tt_submission/resolved.json`, written by the Tiny
  Tapeout support tools from the 8x4 tile selection in
  info.yaml); `design__die__area` = 1,225,260 um2.
- Tile: 1724.16 / 8 = 215.52 um wide and 710.64 / 4 = 177.66
  um high (38,292 um2 per tile), from the same `DIE_AREA`
  value. The support tools' 6x4 rectangle, 1289.28 x 710.64
  um, gives the same pitch (1289.28 / 6 = 215.52 um).
- Core: `design__core__area` = 1,208,170 um2 (1718.40 x
  703.08 um, the die minus the IO-ring margins).
- Standard cells: `design__instance__area__stdcell` =
  564,961 um2; `design__instance__utilization` = 0.467616
  (564,961 / 1,208,170 = 0.46762).

Alongside those, the organizers' figures, labelled as their
approximate guideline: the Jane Street announcement gives
"approximately 202um x 155um per tile", "about 1.0 mm2 of
nominal tile area" for 8x4, and about 1K logic cells per tile
(about 32K for 8x4). The measured die area, 1,225,260 um2, is
about 20 percent larger than that nominal 1,001,920 um2
(1,225,260 / 1,001,920 = 1.22), because the flow's actual
tile pitch is 215.52 x 177.66 um. The design fits the 8x4
slot at 46.76 percent utilisation and passes precheck 10/10,
which are the binding limits.

Tap cells, reconciled. metrics.csv carries no tap key, and
the final netlists contain zero `sg13cmos5l_tap` instances —
measured in both the gds #50 tt_submission netlist and the
gds #84 final netlist. The tap count is therefore 0 in both
runs, and `design__instance__count__stdcell` (38,041) already
excludes fill (`design__instance__count__class:fill_cell` =
71,593) with nothing further to subtract for taps. The roughly
3,000 "tap" cells implied by gds #50 came from the Tiny
Tapeout run page figure of 33,681 cells "excluding fill and
tap cells" against `design__instance__count__stdcell` =
36,750. That page figure subtracts more than fill: 109,358
total instances − 72,608 fill − 2,950 tie cells (tiehi 2,947
+ tielo 3, counted in the #50 netlist) − 119 antenna cells
(`design__instance__count__class:antenna_cell`) = 33,681
exactly. The implied 3,069 was tie plus antenna cells, not
tap cells. The two hardened cell definitions, clearly
labelled:

- **34,689** — cells excluding fill, tie and antenna cells:
  109,634 total instances (`design__instance__count`) −
  71,593 fill (`design__instance__count__class:fill_cell`) −
  3,156 tie cells (tiehi 3,153 + tielo 3, counted in the
  final netlist) − 196 antenna cells
  (`design__instance__count__class:antenna_cell`).
- **38,041** — standard-cell count excluding fill:
  `design__instance__count__stdcell` (tap count 0, so
  excluding fill and tap gives the same number).

The organizers' about-32K guideline is a logic-cell
guideline, so the number to compare with it is the
synthesised logic count, 32,820 cells
(`design__instance__count` at the synthesis step), because
both hardened definitions include physical cells that carry
no logic. Of the two hardened definitions, 34,689 is the
closer comparator: it removes the 3,156 tie cells and 196
antenna cells, which are not logic at all, while 38,041
includes them; both still contain timing-repair and clock
buffers (4,489 + 536) that synthesis does not. Stated
plainly: **the design is above the about-32K guideline on
every definition — 32,820 synthesis cells, 34,689 excluding
fill, tie and antenna, and 38,041 standard cells excluding
fill — and it fits the 8x4 slot (46.76 percent utilisation)
and passes precheck 10/10, which are the binding limits.**

## Random constrained verification

A cycle-accurate Python reference model of the two state machines,
the instruction-memory banks, the FIFOs and the capture units
(`tools/rand_verify/model.py`) runs in lockstep with the RTL bench
(`tb/tb_rand.sv`). Each seed generates two random programs (weighted
opcodes, delays from {0, 1, 2, 3, 5, 8, 15, 31}, clock dividers
1–4, random pin windows, wrap ranges, shift settings and pull
thresholds), random TX preloads, random capture masks and
polarities, and a random pin-stimulus window of 1,500–4,000 cycles
with dense toggle bursts. The bench loads the design over the real
UART host protocol, records every pin change in the window, and
reads back the RX FIFO contents, drop counters and overflow flags.
The model predicts the initial pin state, the full pin trace, the
RX contents, the drop counters and the overflow flags; any
difference is a mismatch. Control-event timing (restart, capture
enable and disable) is taken from probes in the bench, so the model
runs the same number of pre-window cycles as the RTL.

Measured result, 50 seeds (seeds 1–50), final RTL
`0ddb6e5f9bcac8e5e35ce6d94dabb838a5ea3d3183ddb1eab50c9f94570919a7`,
run 2026-12-10:

- Instructions executed (model count): 8,470,088
- Stall cycles: 8,146,805
- Opcodes covered: all 8 of 8
- Delay values covered: 0, 1, 2, 3, 5, 8, 15, 31
- RX FIFO full cycles: SM0 6,717,909; SM1 6,390,710
- Capture queue full cycles: 6,716,690
- Capture drops (model count): 79,439 pin-events
- Seeds with the two SMs on different instruction-memory banks: 33
- RX words compared: 296
- Mismatches: 0

The first 50-seed run reported 27 mismatches, all traced to two
testbench frame bugs (a 5-byte FIFO_PUSH32 frame with an SM byte
that never committed, and a FIFO_POP32 frame with a wrong length
byte), not to RTL behaviour. Both frames now match the host
protocol (SM_SELECT first, 4-byte push payload, zero-length pop),
and the rerun above is clean. Reproduce with
`python3 tools/rand_verify/run_rand.py 50 1`.

What this test does and does not establish. The reference model
was written by the same AI agent that wrote the RTL (see the
AI-use disclosure below), working from the same understanding
of the intended behaviour. A clean run therefore establishes
that the RTL and the model agree cycle-for-cycle over 8.47
million randomly generated instructions, which catches
implementation slips where the RTL diverges from the behaviour
its author intended: wrong bit packing, off-by-one timing,
stall handling, queue accounting. It does not establish that
the intended behaviour is itself correct. A misunderstanding
shared by the model and the RTL passes silently, and the
model's control-event timing comes from probes in the bench,
so host-protocol sequencing around restart and capture enable
is taken from the RTL run rather than independently predicted.
The directed benches (V1, V2) and the formal properties are
the checks that anchor behaviour to the specification; this
test is breadth, not an independent oracle.

A human reviewer checking the shared assumptions should start
from `docs/isa-reference.md`, in this order: the Machine model
section (state machine state, tick and delay semantics), the
Instruction format section with its JMP conditions, WAIT
sources, IN sources, OUT destinations, MOV, SET destinations
and Shift behaviour subsections (the exact semantics the model
encodes), the Host interface section (register map and the
FIFO_PUSH32/FIFO_POP32 frame forms), and the Timestamped edge
capture section (queue order, delta and gap record packing).
The model code in `tools/rand_verify/model.py` mirrors those
sections; any place where the model and the ISA document
disagree is a finding against one of them.

## Programmability evidence

Protocols written with only the assembler (`tools/pioasm.py`),
no RTL change. RTL hash is the SHA-256 of `src/*.sv`
concatenated in filename order. These demos were rerun on the
final RTL (hash 0ddb6e5f) in the V2 bench.

| Protocol | Program | Words | Tested rate | RTL hash |
|---|---|---|---|---|
| WS2812 LED | ws2812.pio | 12 | 800 kHz bits, GRB 0xA5C33C decoded from pulse widths | 0ddb6e5f9bcac8e5e35ce6d94dabb838a5ea3d3183ddb1eab50c9f94570919a7 |
| SWD read | swd_read.pio | 27 | SWCLK period 3 us derived (6 state-machine cycles per bit x 500 ns at clkdiv 30), unmeasured; header 0xA5, ACK 001, data 0x12345678, parity | 0ddb6e5f9bcac8e5e35ce6d94dabb838a5ea3d3183ddb1eab50c9f94570919a7 |
| 1-Wire | onewire.pio | 32 | 1 us slots (clkdiv 60), reset over 400 us, presence, write 0xCC, read slot | 0ddb6e5f9bcac8e5e35ce6d94dabb838a5ea3d3183ddb1eab50c9f94570919a7 |
| USB low-speed | usb_ls_tx/rx.pio | 19 + 4 | 1.5 Mbps, 666.7 ns symbols, ACK handshake | 0ddb6e5f9bcac8e5e35ce6d94dabb838a5ea3d3183ddb1eab50c9f94570919a7 |
| PS/2 receive | ps2_rx.pio | 7 | frame 0x5A with parity | 0ddb6e5f9bcac8e5e35ce6d94dabb838a5ea3d3183ddb1eab50c9f94570919a7 |

## Limits

- **Instruction words:** 64 words total in two 32-word banks.
  Jump targets and wrap addresses are 5-bit within the selected
  bank, so one program is at most 32 words and a program cannot
  jump across banks. The bank bit is per state machine, so the
  two cores can run programs from different banks at once.
- **Timing granularity:** one state-machine cycle is
  `clkdiv` system clocks (clkdiv 1 at 60 MHz = 16.7 ns).
  Delays are 5-bit (0–31 extra cycles per instruction). Pin
  timing finer than one system clock is not possible.
- **No hardware CRC or bit-stuffing:** USB NRZI encoding, bit
  stuffing and CRC16 are computed by the host tool and pushed
  as symbols. The chip has no CRC unit and no stuffing logic;
  a protocol needing cycle-level CRC must do it in software on
  the host or spend program words on it.
- **Program reload after deselect:** the chip holds no state
  across deselection or reset. After either, the host must
  rewrite PIN_MODE, reload programs into instruction memory,
  reconfigure the state machines and restart them. The bench
  tests this reload path; the host tool exposes it as
  `reload_after_reset`.
- **FIFO depth:** 4 words per direction per core. Protocols
  whose host feed rate over the 115200 baud UART is slower
  than the wire rate must preload (the USB transmitter does).
- **Capture window:** timestamp deltas wrap every 65,536
  clocks; gap records extend the window to 31 wraps
  (33.9 ms at 60 MHz). The host must drain capture records
  inside that window or records drop (counted in
  CAPTURE_DROPS).
- **Capture queue depth:** 8 edge-cycles per state machine
  (up to 64 pin events). Edges arriving while the queue is
  full are dropped and counted (saturating 8-bit counter) with
  a sticky overflow flag; the host must drain records through
  the RX FIFO to keep up.
- **Pad and mux delay:** the state machines sample pins
  through two-flop synchronizers and drive them through the
  pin mux, so a pin change is visible to a program two system
  clocks after it happens, and program outputs reach the pins
  one clock after the executing cycle. The capture unit
  compensates its own 2-cycle input latency in the timestamps,
  but protocols that sample and respond within one state
  machine cycle (for example a fast acknowledge) must budget
  these fixed delays.
- **Clock accuracy:** all rates derive from the demo board's
  60 MHz clock. The UART divider gives 115163 baud nominal at
  60 MHz (521 divider); other baud settings measured 9609 at
  9600 (+0.09 percent) and 461467 at 460800 (+0.14 percent).
  If the board clock is off, every protocol rate is off by
  the same ratio; the dividers are host-programmable to
  retarget.

## What was NOT verified

- **No silicon.** Nothing here was measured on fabricated
  hardware. All timing numbers are signoff STA from the
  hardening flow (LibreLane/OpenROAD, three corners), and all
  functional numbers are simulation results.
- **No post-layout timing beyond the flow.** The only
  post-layout evidence is the flow's own STA, DRC, LVS and
  antenna checks plus the gate-level cocotb test on the
  hardened netlist. No extracted-parasitic simulation, no
  IR-drop or electromigration analysis, and no clock-jitter
  analysis were done.
- **Formal bounds.** Capture properties P1, P3 and P4 are
  proved on the reduced model (TS_W=2 and TS_W=3, 2 pins) and
  bounded to depth 14 by BMC on the full harness. P2 and P5
  are inconclusive under PDR (no counterexample, no proof);
  they are bounded to depth 14. The PIO core has bounded
  formal checks to depth 30 only. Nothing labelled bounded
  in this document is a proof.
- **Demo board and loaders.** The MicroPython loader is
  untested on hardware. The demo board pinout was checked
  against board documentation, not against a physical board.
- **Protocols not exercised:** 10Mbit Ethernet (out of scope),
  USB host enumeration against a real host stack (loopback
  and ACK handshake only, in simulation), and any protocol
  needing pins beyond the eight uio lines.
- **Power and area signoff** beyond the flow's utilisation
  and cell counts was not measured.
- **50 MHz retarget.** The divider values for a 50 MHz clock
  (434 UART, 24 SPI, 124 I2C) are arithmetic only; no 50 MHz
  simulation or hardening run of the final RTL was measured.
- **SWD clock period.** The 3 us SWCLK period is derived from
  the program (6 state-machine cycles per bit at clkdiv 30);
  the bench checks header, ACK, data and parity, not the period.
