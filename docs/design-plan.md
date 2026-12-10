# Protocol Emulator ASIC — design plan

> **Superseded, historical.** This document records an earlier
> stage of the project and is kept for the record. Current numbers
> and instructions are in `README.md` and `docs/verification.md`.


Entry for the Jane Street Protocol Emulator ASIC Competition. Deadline 18 January 2027, 11:59pm Anywhere on Earth. Target: IHP 130nm CMOS5L through Tiny Tapeout, 8x4 tiles. Open source under Apache 2.0. Build in public.

## Concept

One chip that speaks many wire protocols. A host computer sends short commands over UART. The chip turns each command into real bus activity on its pins: SPI transfers, I2C transactions, GPIO toggles. After fabrication the same silicon can be reprogrammed for new protocols through its register interface, and later revisions add bit-banged engines for JTAG, CAN and 10Mbit Ethernet.

## Version 1 scope (working today)

- UART host link at 115200 baud, 8N1, with a framed command protocol.
- SPI master with all four CPOL/CPHA modes and a programmable divider.
- I2C master with single-byte write and read, ACK detection and NACK reporting.
- Two GPIO outputs with mask-and-value set semantics.
- Register map for dividers, SPI mode, GPIO and status.
- Self-checking testbench with SPI and I2C slave models.

## Command protocol

Host to chip: [CMD][LEN][payload]. Chip to host: [CMD|0x80][LEN][payload]. Errors return [0xFF][code].

| CMD | Name | Payload | Reply payload |
| --- | --- | --- | --- |
| 0x01 | PING | none | 'O' 'K' |
| 0x02 | WRITE_REG | addr, data | none |
| 0x03 | READ_REG | addr | data |
| 0x04 | SPI_XFER | data | received byte |
| 0x05 | I2C_WRITE | addr7, data | ACK status |
| 0x06 | I2C_READ | addr7 | data |
| 0x07 | GPIO_SET | mask, value | none |

## Roadmap to the deadline

- Week 1 (9 to 15 Dec): repository from the Tiny Tapeout IHP template, v1 RTL and testbench green, hardening run in GitHub Actions.
- Week 2 (16 to 22 Dec): multi-byte SPI and I2C transfers, repeated START support, clock stretching tolerance.
- Week 3 (23 to 29 Dec): JTAG engine (TAP controller with shift and run-test-idle commands), UART baud register.
- Week 4 (30 Dec to 5 Jan): formal checks on the command FSM, cocotb regression, timing closure on the IHP flow.
- Week 5 (6 to 12 Jan): host Python tool, demo script, documentation, final hardening. Submit by 15 January.

Stretch goals if time holds: 1-Wire engine, CAN bit timing core, 10Mbit Ethernet Manchester encoder.

## Verification strategy

- Self-checking Verilog testbench with protocol slave models for every engine.
- cocotb regression mirroring the same tests for faster iteration.
- Formal properties: command FSM never wedges, every command produces a reply, SPI bit count is always eight, I2C STOP follows every NACK.
- Gate-level simulation from the Tiny Tapeout flow before submission.

## Repository steps for Hriduan

1. Open github.com/TinyTapeout/ttihp-verilog-template and choose "Use this template".
2. Name the repository protocol-emulator-asic. Set info.yaml tiles to 8x4.
3. Copy the src files from this folder into the repository src directory.
4. Push. GitHub Actions runs the hardening flow and reports timing and area.
5. Add the testbench and cocotb tests under test. Keep the repository public.
