## How it works

The protocol emulator is a small programmable pin engine that lets a
host computer drive hardware protocols over a single UART link. The
host sends framed commands at 115200 baud and the chip answers on the
same link.

Two PIO-style state machines run 16-bit pin programs from a shared
64-word instruction memory in two 32-word banks; each state machine
has its own bank bit, so the two can run programs from different
banks at once. The host loads programs at runtime, so new serial
protocols can be supported after fabrication. Each state machine has
a clock divider, input and output shift registers, X and Y scratch
registers, OUT, SET and IN pin windows, wrap addresses and its own
TX and RX FIFOs. Four IRQ flags let the two state machines
synchronise, for example a chip-select program running beside an SPI
program.

Each state machine also has a timestamped edge-capture unit: it
records pin edges into a depth-8 arrival-ordered queue and emits
delta records (pin, direction, time since the previous record) plus
coalesced gap records, so the host can reconstruct pin activity with
cycle accuracy. Drops on a full queue are counted.

Built-in SPI (all four CPOL/CPHA modes) and I2C master engines plus
two GPIO pins cover the common cases without programming. A PIN_MODE
register selects whether the built-in engines or the state machines
drive the eight bidirectional pins. The host protocol also loads
instruction memory and moves 32-bit words to and from the state
machine FIFOs.

Example programs implement UART transmit and receive, SPI master and
slave, an I2C write transaction, PS/2 receive, a JTAG shift
register, USB low-speed transmit and receive with ACK handshake,
WS2812 LED data, SWD read and 1-Wire. The instruction set is
documented in docs/isa-reference.md, the verification write-up is
docs/verification.md, and host setup is docs/host-guide.md.

## How to test

Connect a USB to UART adapter to the UART RX and TX pins and open a
serial terminal at 115200 baud, 8 data bits, no parity, 1 stop bit.
Send the PING frame 01 00 and expect the reply 81 02 4F 4B.

For the built-in engines, write register 0x00 to change the SPI clock
divider, then run an SPI transfer with command 0x04 and watch SCK,
MOSI and CS_N on the bidirectional pins. Run an I2C write with
command 0x05 to a device on the SCL and SDA pins, which need
external pull-up resistors.

For the programmable engines, use tools/host.py: it assembles a
program from the examples folder, sets PIN_MODE to 1, loads the
program, configures a state machine and exchanges FIFO words with
it. On the demo board, tools/micropython_loader.py does the same
from the RP2350 (untested on hardware).

In simulation, run `bash scripts/run_benches.sh` from the repo
root: it runs the engine bench (73 checks), the programmable engine
bench (2230 checks) and the cocotb regression.

## External hardware

A USB to UART adapter for the host link, or the Tiny Tapeout demo
board's RP2350 (host link on GPIO17 and GPIO33; see
docs/host-guide.md). Pull-up resistors of about 4.7 kOhm on the I2C
SCL and SDA lines when I2C is used. Any SPI, I2C or JTAG peripheral,
or a logic analyser for observing transfers. The design runs from
the demo board's 60 MHz clock.
