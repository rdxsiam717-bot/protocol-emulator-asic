## How it works

The protocol emulator is a small programmable pin engine that lets a host
computer drive hardware protocols over a single UART link. The host sends
framed commands at 115200 baud and the chip answers on the same link.

Two PIO-style state machines run 16-bit pin programs from a shared
32-word instruction memory. The host loads programs at runtime, so new
serial protocols can be supported after fabrication. Each state machine
has a clock divider, input and output shift registers, X and Y scratch
registers, OUT, SET and IN pin windows, wrap addresses and its own TX
and RX FIFOs. Four IRQ flags let the two state machines synchronise,
for example a chip-select program running beside an SPI program.

Built-in SPI and I2C master engines plus two GPIO pins cover the common
cases without programming. A PIN_MODE register selects whether the
built-in engines or the state machines drive the eight bidirectional
pins. The host protocol also loads instruction memory and moves 32-bit
words to and from the state machine FIFOs.

Example programs implement a UART transmitter, a UART receiver, an SPI
master, an I2C write transaction and a JTAG shift register. The
instruction set is documented in docs/isa-reference.md.

## How to test

Connect a USB to UART adapter to the UART RX and TX pins and open a
serial terminal at 115200 baud, 8 data bits, no parity, 1 stop bit.
Send the PING frame 01 00 and expect the reply 81 02 4F 4B.

For the built-in engines, write register 0x00 to change the SPI clock
divider, then run an SPI transfer with command 0x04 and watch SCK, MOSI
and CS_N on the bidirectional pins. Run an I2C write with command 0x05
to a device on the SCL and SDA pins, which need external pull-up
resistors.

For the programmable engines, use tools/host.py: it assembles a program
from the examples folder, sets PIN_MODE to 1, loads the program,
configures a state machine and exchanges FIFO words with it. The
self-checking testbenches in the tb folder and the cocotb tests in the
test folder cover both modes.

## External hardware

A USB to UART adapter for the host link. Pull-up resistors of about
4.7 kOhm on the I2C SCL and SDA lines when I2C is used. Any SPI, I2C or
JTAG peripheral, or a logic analyser for observing transfers.
