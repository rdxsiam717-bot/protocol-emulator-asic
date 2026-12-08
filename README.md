# Protocol Emulator ASIC

A programmable protocol emulator chip for the Jane Street Protocol Emulator ASIC Competition, built for Tiny Tapeout on the IHP 130nm CMOS5L process in an 8x4 tile allocation.

## What it does

A host computer talks to the chip over UART at 115200 baud using a small framed command protocol. The chip executes each command on real pins:

- SPI master transfers in all four CPOL/CPHA modes with a programmable clock divider
- I2C master writes and reads with ACK detection and NACK reporting
- GPIO outputs with mask-and-value set semantics
- A register map for dividers, modes, GPIO and live status

Later revisions add JTAG, 1-Wire and CAN engines behind the same command interface, so one fabricated chip keeps learning new protocols.

## Command protocol

Host to chip: `[CMD][LEN][payload]`. Chip to host: `[CMD|0x80][LEN][payload]`. Errors return `[0xFF][code]`.

| CMD | Name | Payload | Reply |
| --- | --- | --- | --- |
| 0x01 | PING | — | `81 02 'O' 'K'` |
| 0x02 | WRITE_REG | addr, data | `82 00` |
| 0x03 | READ_REG | addr | `83 01 data` |
| 0x04 | SPI_XFER | data | `84 01 rxdata` |
| 0x05 | I2C_WRITE | addr7, data | `85 01 ackstatus` |
| 0x06 | I2C_READ | addr7 | `86 01 data` |
| 0x07 | GPIO_SET | mask, value | `87 00` |

## Pins

| Pin | Signal |
| --- | --- |
| ui[0] | UART RX |
| uo[0] | UART TX |
| uo[1..3] | busy status |
| uio[0] | SPI SCK |
| uio[1] | SPI MOSI |
| uio[2] | SPI MISO |
| uio[3] | SPI CS_N |
| uio[4] | I2C SCL |
| uio[5] | I2C SDA |
| uio[6..7] | GPIO0, GPIO1 |

## Testing

The self-checking testbench in `tb/` exercises every command against SPI and I2C slave models:

```
iverilog -o sim tb/tb_protocol_emulator.v src/*.v && vvp sim
```

## License

Apache 2.0. Built in public for the Jane Street Protocol Emulator ASIC Competition.
