## How it works

The protocol emulator is a small ASIC that lets a host computer drive hardware
protocols over a single UART link. The host sends framed commands at 115200
baud and the chip answers on the same link. Version 1 provides a UART host
interface with SPI and I2C engines plus two GPIO pins. A register map controls
SPI clock division and mode, I2C clock division and GPIO output. The next
version adds programmable state machine engines so new protocols can be loaded
after fabrication.

## How to test

Connect a USB to UART adapter to the UART RX and TX pins and open a serial
terminal at 115200 baud, 8 data bits, no parity, 1 stop bit. Send the PING
frame 01 00 and expect the reply 81 02 4F 4B. Write register 0x00 to change
the SPI clock divider, then run an SPI transfer with command 0x04 and watch
SCK, MOSI and CS_N on the bidirectional pins. Run an I2C write with command
0x05 to a device on the SCL and SDA pins, which need external pull-up
resistors. The cocotb tests in the test folder cover the command protocol.

## External hardware

A USB to UART adapter for the host link. Pull-up resistors of about 4.7 kOhm
on the I2C SCL and SDA lines. Any SPI or I2C peripheral or a logic analyser
for observing transfers.
