# How to simulate the design yourself

> **Superseded, historical.** This document records an earlier
> stage of the project and is kept for the record. Current numbers
> and instructions are in `README.md` and `docs/verification.md`.


Three routes, from easiest to most hands-on. All free.

## Route 1 — GitHub Actions (no install)

Every push to the repository runs the cocotb test suite on GitHub's machines.

1. Open https://github.com/rdxsiam717-bot/protocol-emulator-asic/actions
2. Click the latest **test** run. Green means every check passed.
3. Open the run log to read each check result line by line.

This is the same test Jane Street judges can re-run, since the repository is public.

## Route 2 — Icarus Verilog on your own machine

The design has a self-checking Verilog testbench at `tb/tb_protocol_emulator.sv`.
It models an SPI slave and an I2C slave and prints PASS or FAIL for 31 checks.

Install once:

- Linux or WSL: `sudo apt install iverilog`
- Windows: install WSL with Ubuntu, then the same command inside WSL.

Run from the project folder:

```
iverilog -o sim tb/tb_protocol_emulator.sv src/*.v
vvp sim
```

A healthy run ends with `ALL 31 CHECKS PASSED`. Any failure prints the check
name, the expected byte and the received byte, so you can see exactly which
command broke.

## Route 3 — cocotb tests with waveforms

The `test` folder holds the cocotb suite used by GitHub Actions.

```
cd test
pip install -r requirements.txt
make
```

The run writes `tb.vcd`, a waveform file. Open it with GTKWave
(`sudo apt install gtkwave`, then `gtkwave tb.vcd`) to inspect every pin
cycle by cycle. The waveform picture in this docs folder was rendered from
exactly such a run.

## What language is the design written in?

Plain Verilog, in the synthesizable subset that every open-source tool
accepts. The Tiny Tapeout IHP template, Icarus Verilog, Verilator and the
LibreLane hardening flow all handle it without friction. SystemVerilog adds
nicer testbench features, and version 2 can use SystemVerilog testbenches
with Verilator where it helps. The RTL itself stays in the common subset so
the flow never breaks on a language feature.

## Is it working?

Evidence so far, all from 9 Dec 2026:

- Verilog testbench: 31 of 31 checks passed, covering PING, register
  write and read, the VERSION register, an SPI transfer in both directions,
  I2C write, I2C read, I2C no-acknowledge handling, GPIO pins and a bad
  command.
- GitHub cocotb suite: passed on the public repository.
- Datasheet workflow: passed.
- Hardening to chip layout with precheck: run in progress at the time of
  writing. A clean pass is the competition sign-off.

Simulation proves the logic behaves as specified. It does not prove timing
on silicon. Timing closure comes from the hardening run, and final proof
comes from gate-level simulation, which version 2 adds.

## Can Muse carry the full process to a win?

Jane Street allows AI tools and asks entrants to describe their use in the
write-up. The judges state their interests plainly: unique functionality,
novel approaches to design and verification, and a chip that stays
reprogrammable after fabrication. AI-assisted verification is named as
something they are excited to see.

What Muse can carry: RTL writing, testbenches, formal checks, hardening
fixes, documentation, the assembler and example programs. That is most of
the labour.

What still decides the result: the architecture choice, the verification
depth, the demo quality and the honesty of the write-up. Those improve when
you can read the design, question it and steer it. A strong entry pairs
Muse's speed with your judgement.

## What to learn, in order

1. **Verilog basics** — modules, always blocks, state machines, blocking
   versus non-blocking assignment. Free practice: HDLBits.
2. **Read our own RTL** — walk `uart_rx.v` first, then `spi_master.v`.
   Ask Muse to explain any line. This is the fastest route to ownership.
3. **cocotb** — write one small test of your own, for example a GPIO check.
4. **Timing and hardening** — what setup time, clock period and precheck
   mean, using our gds run reports as the textbook.
5. **Formal verification** — SymbiYosys with simple assertions, the
   technique Jane Street highlights.
6. **PIO-style architecture** — the RP2040 PIO model, since version 2 of
   our chip follows that idea.

Two hours a week on this path, alongside the build, puts you in real
control of the entry by January.
