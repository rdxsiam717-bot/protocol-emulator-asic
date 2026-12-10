# Host guide: demo board, loaders and reload procedure

## Demo board pinout check

The Tiny Tapeout demo board (RP2350, v3.2) maps the project pins to
RP2350 GPIOs as follows (board documentation):

| Chip signal | RP2350 GPIO |
| --- | --- |
| ui_in[7:0] | GPIO 17-24 |
| uo_out[7:0] | GPIO 33-40 |
| uio[7:0] | GPIO 25-32 |
| clk | GPIO 16 |
| rst_n | GPIO 14 |
| ena | GPIO 15 (set by the project mux) |

This design's host link uses ui_in[0] (chip UART RX) and uo_out[0]
(chip UART TX), so on the demo board:

- RP2350 GPIO17 drives the chip's UART RX.
- RP2350 GPIO33 reads the chip's UART TX.
- The board clock on GPIO16 must be set to 60 MHz. The chip's UART
  divider defaults to 521, which gives 60 MHz / 521 = 115163 baud
  nominal (0.03 percent below 115200; the 9600 and 460800 settings
  measured 9609 and 461467 baud in simulation).
- GPIO17 and GPIO33 are not a hardware UART pair on the RP2350, so
  the MicroPython loader bit-bangs the link with RP2350 PIO state
  machines. The PC loader instead talks to a USB-to-UART adapter
  wired to the same two pins (or to the board's exposed Pmod pins).

Pin check result: the host link pins exist on the demo board and are
reachable from the RP2350; no pin conflict with clk (GPIO16), rst_n
(GPIO14) or the uio protocol pins (GPIO25-32). The uio pins are
shared between the built-in SPI/I2C engines and the state machines
through PIN_MODE, as documented in the README pin table.

## Loaders

- PC: `tools/host.py` (pyserial). Example:
  `python3 tools/host.py --port /dev/ttyUSB0 ping`
  This is the tested path (exercised against simulation in the
  benches through the same protocol code paths).
- Demo board: `tools/micropython_loader.py`. **Untested on
  hardware** — no silicon or demo board was available. It implements
  the same framed protocol over a PIO-bit-banged UART and mirrors
  the PC loader's API (ping, load_program, configure_sm, fifo_push,
  fifo_pop, reload_after_reset).

## Reload-after-reset procedure

The chip keeps no state across reset or project deselection. On
reset, instruction memory contents, state machine configuration,
FIFOs, capture setup, divider registers and PIN_MODE all return to
their reset values (PIN_MODE 0, built-in engines own the pins).
After every reset, power cycle or re-selection of the project on
the demo board, the host must reload:

1. Hold rst_n low for at least a few clock cycles, then release it.
2. Send PING (01 00) and require the reply 81 02 4F 4B. If PING
   fails, check the 60 MHz clock first; a wrong clock gives a wrong
   baud rate and no reply.
3. Write PIN_MODE (register 0x06) = 1 if state machines will drive
   the pins.
4. Reload every program with LOAD_IMEM (command 0x0A), in chunks of
   up to seven words per frame.
5. Re-apply each state machine's configuration (SM_SELECT, CLKDIV,
   WRAP, PIN_CFG, SET_CFG, IN_CFG, SHIFT_CFG, THRESH, START_ADDR,
   BANK) and re-apply capture configuration (CAPTURE_CFG,
   CAPTURE_MASK) if used.
6. Restart each state machine (SM_CTRL restart + enable). FIFOs
   start empty; push fresh data words as needed.

`reload_after_reset()` in both loaders performs steps 1-6 from a
list of (sm, words, config) tuples. The PC loader's version is
exercised in simulation; the MicroPython version follows the same
sequence and is marked untested on hardware.

## Clock notes

- Design target: 60 MHz (CLOCK_PERIOD 16.667 ns in the hardening
  flow; worst-corner fmax 73.7580 MHz measured in signoff STA).
- If the board clock differs, retarget the UART divider first
  (BAUD_L/BAUD_H, commits only while the UART is idle; values below
  16 are ignored), then the SPI and I2C dividers and any
  clock-dependent program constants (USB uses 40 clocks per symbol
  at 60 MHz, 20 at 30 MHz).
