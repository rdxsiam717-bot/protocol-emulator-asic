# Jane Street Protocol Emulator ASIC Competition: compliance checklist

Checked against the competition page on 9 Dec 2026. Deadline:
18 Jan 2027, 23:59 Anywhere on Earth. Internal submit target: 15 Jan 2027.

## Hard requirements

- [x] Open-source design in a public repository with RTL and tests.
  Repository: https://github.com/rdxsiam717-bot/protocol-emulator-asic
- [x] Tiny Tapeout IHP 130nm CMOS5L flow, 8x4 tiles set in info.yaml.
- [ ] Passing GDS build and precheck on the final commit. Version 1
  hardening run in progress at last check; version 2 must pass before
  submission.
- [x] Reprogrammable after fabrication. Two PIO-style state machines
  execute programs loaded over UART at runtime. Fixed SPI and I2C
  engines remain as a convenience mode, and the programmable engines
  cover UART, SPI, I2C and JTAG in the example programs.
- [x] Architecture and instruction set documentation:
  docs/isa-reference.md.
- [x] Assembler and toolchain: tools/pioasm.py plus tools/host.py.
- [x] Example programs: examples/ holds square wave, UART TX, UART RX,
  SPI master with chip-select companion, SPI target, I2C write,
  JTAG shift and a PS/2 receiver. Both controller and target roles
  are covered.
- [ ] Verification write-up: docs/verification.md, updated with final
  numbers before submission.
- [x] AI tool use described in the write-up, as the rules require.
- [ ] Sign-up form submitted (answers prepared 9 Dec 2026; submission
  sends no confirmation email, so Hriduan confirms by his own record).
- [ ] Final submission form sent with the repository link. Jane Street
  publishes the form closer to the deadline.

## Judging criteria alignment

- Unique functionality: two concurrent programmable pin engines with
  IRQ synchronisation, open-drain support through direction control,
  and a fixed-engine fallback mode, all behind one UART host link.
- Novel verification: self-checking SystemVerilog testbenches with SPI
  and I2C slave models, cocotb regression in CI, assembler-generated
  program images loaded through the real host protocol in tests, and
  formal proofs (Yosys SAT, depth 30) covering FIFO safety, stall
  behaviour, program counter bounds and pin release on stop. A
  generic Yosys synthesis of the full design gives about 17.6K
  cells, inside the 8x4 tile budget of roughly 32K cells, ahead of
  the real LibreLane run.
- Stretch protocols: JTAG shift ships as an example program. USB and
  10Mbit Ethernet stay out of scope for this entry; the pin engine
  timing headroom (single-cycle instructions at 50 MHz, integer clock
  division) leaves low-speed USB bit timing reachable in principle.

## Technical constraints from the competition page

- 24 digital pins: the design uses ui[0], uo[0..4] and uio[0..7].
- 1.2 V supply only for 8x4: no analogue or higher-voltage features.
- Demo board clock measured at 60 MHz from the RP2350. The UART
  divider is host-programmable (registers 0x07 and 0x08, reset
  default 434 for 50 MHz); the host tool sets 521 for the 60 MHz
  board clock, and the regression bench verifies a PING exchange
  at the 60 MHz divider. The divider commits only while the UART
  is idle, so the change never garbles its own reply.
- State is lost when the design is deselected. The host tool reloads
  programs on each connection, which matches the intended demo flow.
- External parts belong on a Pmod and must be documented. I2C examples
  need pull-up resistors on SCL and SDA; docs/info.md states this.
- SRAM macros are allowed but unused; instruction memory is 32x16
  registers, which keeps the design inside the standard flow.
- Sign-off means a clean Tiny Tapeout flow and precheck, with
  gate-level simulation strongly recommended. Gate-level simulation
  joins the verification plan once version 2 hardens.

## Remaining work before submission

1. Confirm version 2 GDS and precheck pass; fix any timing or area
   failures.
2. ~~Add the 60 MHz UART timing option~~ Done 9 Dec 2026: host
   programmable divider, verified at 521 in simulation.
3. ~~Formal verification pass~~ Done 9 Dec 2026: eight assertions
   proved with Yosys SAT at depth 30.
4. Gate-level simulation of the hardened netlist.
5. Host demo script run end to end in simulation, plus a short demo
   video if time allows (optional under the rules).
6. Final verification write-up with measured numbers.
7. Submit through the final form once Jane Street publishes it.
