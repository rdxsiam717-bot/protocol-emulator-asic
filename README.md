# Protocol Emulator ASIC

A programmable protocol emulator for the Jane Street Protocol Emulator ASIC
Competition, built on Tiny Tapeout's IHP 130 nm CMOS5L flow (8x4 tiles).

The chip is a small programmable pin engine. A host talks to it over a
115200 baud UART link and can:

- drive two PIO-style state machines that run 16-bit pin programs loaded
  at runtime, so new serial protocols can be supported after fabrication
- use built-in SPI and I2C master engines plus GPIO for the common cases
- exchange 32-bit words with the state machines through TX and RX FIFOs

Example programs in `examples/` implement a UART transmitter, a UART
receiver, an SPI master with a chip-select companion program, an I2C
write transaction and a JTAG shift register. Each one is assembled with
`tools/pioasm.py` and loaded over the UART link by `tools/host.py`.

## Repository layout

| Path | Contents |
| --- | --- |
| `src/` | SystemVerilog RTL: top level, UART, SPI and I2C engines, PIO block |
| `tb/` | Self-checking SystemVerilog testbenches (v1 engines and v2 PIO) |
| `test/` | cocotb regression run by GitHub Actions |
| `tools/` | `pioasm.py` assembler and `host.py` UART host tool |
| `examples/` | Example pin programs (`.pio` source and assembled `.hex`) |
| `docs/` | ISA reference, verification write-up, compliance checklist |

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
| 0x0B | FIFO_PUSH32 | sm, four bytes little-endian | none |
| 0x0C | FIFO_POP32 | sm | four bytes little-endian |

Registers: 0x00 SPI_DIV, 0x01 SPI_CFG, 0x02 I2C_DIV, 0x03 GPIO_OUT,
0x04 STATUS (read-only), 0x05 VERSION (read-only, 0x20),
0x06 PIN_MODE, 0x07 BAUD_L, 0x08 BAUD_H (0 = built-in engines own the pins, 1 = state machines).

The full state machine instruction set and register map are documented
in `docs/isa-reference.md`.

## Pins

| Pin | Engine mode (PIN_MODE 0) | PIO mode (PIN_MODE 1) |
| --- | --- | --- |
| ui_in[0] | UART RX | UART RX |
| uo_out[0] | UART TX | UART TX |
| uo_out[4] | pin mode mirror | pin mode mirror |
| uio[0] | SPI SCK | SM pin 0 |
| uio[1] | SPI MOSI | SM pin 1 |
| uio[2] | SPI MISO | SM pin 2 |
| uio[3] | SPI CS_N | SM pin 3 |
| uio[4] | I2C SCL (open drain) | SM pin 4 |
| uio[5] | I2C SDA (open drain) | SM pin 5 |
| uio[6] | GPIO0 | SM pin 6 |
| uio[7] | GPIO1 | SM pin 7 |

## Simulate it yourself

With Icarus Verilog installed:

```sh
# built-in engines regression (31 checks)
iverilog -g2012 -o sim_v1 tb/tb_protocol_emulator.sv src/*.sv && vvp sim_v1

# programmable engine regression (270 checks, loads the example programs)
iverilog -g2012 -o sim_v2 tb/tb_v2.sv src/*.sv && vvp sim_v2
```

Assemble an example program:

```sh
python3 tools/pioasm.py examples/spi_master.pio
```

## Status

- RTL and testbenches pass locally: 42 engine checks and 350 PIO checks.
- Hardening runs through the Tiny Tapeout GitHub Actions flow; see the
  Actions tab for the current GDS and precheck status.
- Verification approach and results: `docs/verification.md`.
- Competition requirement checklist: `docs/competition-compliance.md`.

Licence: Apache 2.0 (see `LICENSE`).
