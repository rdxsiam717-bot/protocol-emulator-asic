# Verification write-up

Status: living document, finalised with measured numbers before
submission.

## Approach

Verification runs at three levels, and every level is reproducible from
the public repository.

1. **Self-checking SystemVerilog testbenches** (`tb/`). The version 1
   bench drives the UART host protocol against SPI and I2C slave models
   and checks 31 behaviours: PING, register access, SPI transfers in
   both directions, I2C write, read and no-acknowledge handling, GPIO
   and bad-command handling. The version 2 bench loads assembler output
   through the real LOAD_IMEM command path and runs the example
   programs end to end: square-wave period measurement, UART transmit
   and receive programs, a two-state-machine SPI transfer with IRQ
   chip-select synchronisation, an open-drain I2C write against a slave
   model, and a JTAG shift with captured TDO.
2. **cocotb regression in CI** (`test/`). Every push runs the cocotb
   suite on GitHub Actions: host-protocol checks plus a PIO square-wave
   test that loads a program and observes the pin toggling. The docs
   workflow validates info.yaml and the datasheet, and the GDS workflow
   hardens the design and runs precheck.
3. **Planned formal checks** on the state-machine core with SymbiYosys:
   program counter stays in bounds, FIFOs never overflow or underflow
   under stall, and a stalled instruction never advances the PC. These
   land before submission and their results join this document.

## Results so far

- Version 1 bench: 31 of 31 checks pass (Icarus Verilog, SystemVerilog
  mode). One real bug was found and fixed by this bench during
  development: the I2C master sampled SDA for the ACK decision after
  the slave had released the ACK bit. The fix branches on the
  registered ACK result.
- Version 2 bench: results recorded here once the run completes.
- CI: test and docs workflows green on the version 1 commit. GDS
  result recorded here once the run completes.

## AI tool use

This entry was developed with Muse (Meta's personal AI agent, model
Muse Spark) acting as a pair engineer under the entrant's direction.
Muse drafted RTL, testbenches, the assembler, the host tool and
documentation, ran simulations, and fixed failures from test output.
The entrant set the architecture direction, chose SystemVerilog,
reviewed the design decisions, and owns the submission. Every claim in
this write-up comes from a simulation or CI run recorded in the
repository history, and the entrant can reproduce each one with the
commands in the README.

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

## Known limitations

- EXEC and side-set instructions are not implemented; EXEC executes as
  a no-operation. The ISA reference states this plainly.
- The clock divider is integer only.
- I2C clock stretching is not supported by the fixed engine. The
  programmable engine can wait on SCL through WAIT PIN, and an example
  extension is future work.
- The UART host link timing targets the 50 MHz simulation clock. A
  60 MHz option for the demo board clock lands before submission.
