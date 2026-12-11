# Protocol Emulator ASIC

## Judge's guide (one page)

**What the chip is.** A programmable protocol emulator: two
PIO-style pin engines run 16-bit pin programs loaded at runtime
over a UART host link, so new serial protocols can be supported
after fabrication. Built-in SPI and I2C master engines cover the
common cases, and a per-engine capture unit timestamps pin edges
into 32-bit records. The design is SystemVerilog, hardened on
Tiny Tapeout's IHP 130 nm CMOS5L flow at 8x4 tiles and a 60 MHz
demo-board clock. Final candidate evidence: commit `1c14d1f`,
tag `submission-candidate-3` — test, docs, gds, precheck 10/10
and gl_test TESTS=3 PASS=3 green in one CI run set on
11 Dec 2026 (gds run 48762178673, test run 48762178705, docs
run 48762178769; applied CLOCK_PERIOD 16.667 ns). This
correction commit changes docs only and is tagged
`submission-candidate-4` after its own all-green run,
superseding candidate-3 as the submission pointer with
identical RTL and metrics. Earlier milestones: gds #84 was
the first all-green run (candidate-1) and gds #92 first
passed all three gate-level tests.

**Run the tests (one command).** Install Icarus Verilog and
Python 3, then from the repo root:

```sh
bash scripts/run_benches.sh
```

It runs the engine bench (73 checks), the programmable-engine
bench (2,230 checks, loads every example program) and, when
cocotb is installed, the cocotb regression (3 tests). It prints
`ALL BENCHES PASSED` and exits 0 when everything passes.

**Where things are.**

| Looking for | Path |
| --- | --- |
| Instruction set and architecture | `docs/isa-reference.md` |
| Assembler | `tools/pioasm.py` (`python3 tools/pioasm.py examples/spi_master.pio -o examples/spi_master.hex`) |
| Example programs | `examples/` (UART, SPI, I2C, USB, WS2812, SWD, 1-Wire, PS/2, JTAG) |
| Verification write-up | `docs/verification.md` (measured results, formal bounds, limits, what was not verified) |
| Host tools and demo-board guide | `tools/host.py`, `tools/micropython_loader.py`, `docs/host-guide.md` |
| RTL | `src/` (9 SystemVerilog files) |
| Formal harnesses and logs | `formal/` |

**Status.** RTL frozen; timing closed at 60 MHz (+2.4682 ns
slow-corner setup slack, 0 violating endpoints); random
constrained verification clean over 50 seeds and 8,470,088
instructions with 0 mismatches. Known limits are stated in
`docs/verification.md`, including that the design sits above
the organisers' roughly 1K-cells-per-tile guideline while
fitting the 8x4 area and passing precheck 10/10.

A programmable protocol emulator for the Jane Street Protocol Emulator
ASIC Competition, built on Tiny Tapeout's IHP 130 nm CMOS5L flow
(8x4 tiles, 60 MHz demo-board clock).

The chip is a small programmable pin engine. A host talks to it over a
115200 baud UART link and can:

- drive two PIO-style state machines that run 16-bit pin programs loaded
  at runtime, so new serial protocols can be supported after fabrication
- use built-in SPI and I2C master engines plus GPIO for the common cases
- exchange 32-bit words with the state machines through TX and RX FIFOs
- timestamp pin edges with a per-state-machine capture unit (depth-8
  arrival-ordered queue, delta records plus gap records)

## Quickstart (10 minutes)

Needs Icarus Verilog (`iverilog`) and Python 3. On Debian/Ubuntu:
`sudo apt install iverilog python3`. On macOS: `brew install
icarus-verilog`. The cocotb regression is optional and needs
`pip install cocotb==1.9.2`; without it the script runs the two
SystemVerilog benches and says so. From the repo root:

```sh
bash scripts/run_benches.sh
```

That one command runs the engine bench (73 checks), the programmable
engine bench (2230 checks, loads every example program) and, when
cocotb is installed (`pip install cocotb==1.9.2`), the cocotb
regression (3 tests). It prints `ALL BENCHES PASSED` and exits 0 when
everything passes.

Assemble an example program (writes the hex file next to the source):

```sh
python3 tools/pioasm.py examples/spi_master.pio -o examples/spi_master.hex
```

## Repository layout

| Path | Contents |
| --- | --- |
| `src/` | SystemVerilog RTL: top level, UART, SPI and I2C engines, PIO block, capture unit |
| `tb/` | Self-checking SystemVerilog testbenches (V1 engines, V2 PIO and capture) |
| `test/` | cocotb regression run by GitHub Actions (RTL and gate-level) |
| `tools/` | `pioasm.py` assembler, `host.py` PC UART host tool, `micropython_loader.py` RP2350 loader |
| `examples/` | Example pin programs (`.pio` source and assembled `.hex`) |
| `formal/` | Formal harnesses, scripts and proof logs |
| `docs/` | ISA reference, verification write-up, compliance checklist, host guide |
| `scripts/` | `run_benches.sh` quickstart, `preflight.sh` full local gate |

## Host protocol

Frames are `[CMD][LEN][payload]` from host to chip. Replies are
`[CMD|0x80][LEN][payload]`, or `[0xFF][code]` on error.

| CMD | Name | Payload | Reply payload |
| --- | --- | --- | --- |
| 0x01 | PING | none | `OK` |
| 0x02 | WRITE_REG | addr, data | none |
| 0x03 | READ_REG | addr | data |
| 0x04 | SPI_XFER | data | received byte |
| 0x05 | I2C_WRITE | addr7, data | ACK status (0 = ACK) |
| 0x06 | I2C_READ | addr7 | data |
| 0x07 | GPIO_SET | mask, value | none |
| 0x08 | PIO_WRITE | addr, data | none |
| 0x09 | PIO_READ | addr | data |
| 0x0A | LOAD_IMEM | addr, up to seven 16-bit words (lo, hi pairs) | none |
| 0x0B | FIFO_PUSH32 | four bytes little-endian (state machine chosen by PIO_WRITE to SM_SELECT 0x03 first) | none |
| 0x0C | FIFO_POP32 | none, length 0 (state machine chosen by SM_SELECT first) | four bytes little-endian |

Top-level registers: 0x00 SPI_DIV (29, SCK 1 MHz), 0x01 SPI_CFG
(bit1 CPHA, bit0 CPOL), 0x02 I2C_DIV (149, SCL 100 kHz),
0x03 GPIO_OUT, 0x04 STATUS (read-only), 0x05 VERSION (read-only,
0x20), 0x06 PIN_MODE (0 = built-in engines own the pins, 1 = state
machines), 0x07 BAUD_L, 0x08 BAUD_H (UART divider, default 521 =
115200 baud at 60 MHz; commits only while the UART is idle).

The full state machine instruction set, register map and capture
record format are documented in `docs/isa-reference.md`. Host setup,
the demo-board pinout and the reload-after-reset procedure are in
`docs/host-guide.md`.

## Pins

| Pin | Engine mode (PIN_MODE 0) | PIO mode (PIN_MODE 1) |
| --- | --- | --- |
| ui_in[0] | UART RX | UART RX |
| uo_out[0] | UART TX | UART TX |
| uo_out[1] | UART TX busy | UART TX busy |
| uo_out[2] | SPI busy | SPI busy |
| uo_out[3] | I2C busy | I2C busy |
| uo_out[4] | pin mode mirror | pin mode mirror |
| uio[0] | SPI SCK | SM pin 0 |
| uio[1] | SPI MOSI | SM pin 1 |
| uio[2] | SPI MISO | SM pin 2 |
| uio[3] | SPI CS_N | SM pin 3 |
| uio[4] | I2C SCL (open drain) | SM pin 4 |
| uio[5] | I2C SDA (open drain) | SM pin 5 |
| uio[6] | GPIO0 | SM pin 6 |
| uio[7] | GPIO1 | SM pin 7 |

## Example programs

All programs are assembled with `tools/pioasm.py` and run in the V2
bench against RTL hash
`0ddb6e5f9bcac8e5e35ce6d94dabb838a5ea3d3183ddb1eab50c9f94570919a7`
(SHA-256 of `src/*.sv` concatenated in filename order). Rates are the
measured or bench-checked rates at the 60 MHz clock.

| Program | Protocol | Words | Tested rate |
| --- | --- | --- | --- |
| uart_tx | UART transmit | 8 | 115200 baud; 9609 and 461467 measured at the 9600 and 460800 settings |
| uart_tx_fast | UART transmit | 8 | 460800 baud setting |
| uart_rx | UART receive | 6 | 115200 baud |
| spi_master | SPI master | 14 | modes 0-3 checked; SCK 1 MHz at divider 29 |
| spi_master16 | SPI master, 16-bit words | 14 | functional check in V2 |
| spi_cs | SPI chip-select companion | 6 | functional check in V2 |
| spi_slave | SPI slave receive | 11 | functional check in V2 |
| i2c_write | I2C write transaction | 28 | 100 kHz and 400 kHz (SCL 2533 ns measured at 400 kHz) |
| ps2_rx | PS/2 receive | 7 | functional check in V2 |
| jtag_shift | JTAG shift | 10 | functional check in V2 |
| usb_ls_tx | USB low-speed transmit | 19 | 1.5 Mbit/s, 40 clocks per symbol |
| usb_ls_rx | USB low-speed receive | 4 | 1.5 Mbit/s; ACK handshake checked |
| ws2812 | WS2812 LED data | 12 | 800 kHz bit rate |
| swd_read | SWD read | 27 | SWCLK period 3 us derived from the program (6 state-machine cycles per bit x 500 ns at clkdiv 30), unmeasured |
| onewire | 1-Wire reset, write, read | 32 | 1 us cycle; slot timings checked |
| square_wave | Pin toggle demo | 3 | functional check in V2 |
| capture_stress | Capture exerciser | 3 | functional check in V2 |
| bank_slow | Bank-switch demo | 3 | functional check in V2 |

Instruction memory is 64 words in two 32-word banks; each state
machine has its own bank bit, so the two machines can run programs
from different banks at the same time (cross-bank concurrency is
checked in the V2 bench).

## Flexibility: protocols added as programs

The state machines were designed before most of these programs
existed. Each protocol below was added after the design by writing
a program, with no RTL change:

| Program | Protocol | Words | How it is checked |
| --- | --- | --- | --- |
| ws2812 | WS2812 LED data, 800 kHz | 12 | pulse widths decoded in V2 and in the demo |
| onewire | 1-Wire reset, write, read | 32 | slot timings checked in V2 and in the demo |
| swd_read | SWD read | 27 | header, ACK, data and parity checked in V2 |
| ps2_rx | PS/2 receive | 7 | functional check in V2 |
| jtag_shift | JTAG shift | 10 | functional check in V2 |
| usb_ls_tx / usb_ls_rx | USB low-speed 1.5 Mbit/s | 19 / 4 | symbol stream and ACK handshake checked in V2 |

The timestamped edge-capture unit is the feature with no direct
equivalent in the inspiration design: it records pin edges with
cycle timestamps into the receive FIFO while a program runs, so a
host can reconstruct an unknown waveform after the fact. The
RP2040 datasheet describes its PIO state machines as 32-entry
shared instruction memory with per-machine clock dividers and
shift registers (RP2040 datasheet, PIO chapter); this design uses
64 words in two 32-word banks instead, and adds the capture unit.
Any finer comparison against RP2040 PIO timing is unverified here.

## Demo

`demo/` holds a cocotb demo that drives four programs on the RTL
and plots the pin waveforms: UART transmit, SPI master, WS2812
and 1-Wire (TESTS=4 PASS=4, simulation 55,829,750.05 ns). The
rendered waveforms are `demo/waveform_uart.png`,
`demo/waveform_spi.png`, `demo/waveform_ws2812.png` and
`demo/waveform_onewire.png`. Reproduce with
`bash -c "cd demo && python3 run_demo.py"` (needs iverilog and
cocotb 1.9.2). The demo is simulation only; nothing was run on
hardware.

## Status

- Final RTL: queue capture design, hash above. RTL freeze 14 Dec 2026.
- Hardening (LibreLane, IHP SG13CMOS5L, CLOCK_PERIOD 16.667 ns):
  slow-corner setup slack +2.4682 ns, 0 setup and 0 hold violators,
  worst-corner fmax 73.7580 MHz, precheck 10/10. Cell count
  definition and reconciliation: `docs/verification.md`.
- Verification: V1 73/73, V2 2230/2230, cocotb 3/3 (gate-level
  TESTS=3 PASS=3 in gds #92), formal proofs and bounds in
  `docs/verification.md`.
- Competition requirement checklist: `docs/competition-compliance.md`.

Licence: Apache 2.0 (see `LICENSE`).
