"""cocotb tests for the protocol emulator ASIC.

Drives the UART host link (115200 baud at a 50 MHz clock, 434 clocks per bit)
and checks framed command replies. All pin handling goes through plain
integers so the tests run on cocotb 1.x and 2.x alike.
"""

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge

CLKS_PER_BIT = 434
CLK_NS = 20


def get_bit(value, bit):
    return (int(value) >> bit) & 1


async def uart_send(dut, byte):
    ui = int(dut.ui_in.value)
    dut.ui_in.value = ui & ~1  # start bit
    await ClockCycles(dut.clk, CLKS_PER_BIT)
    for i in range(8):
        ui = int(dut.ui_in.value)
        if (byte >> i) & 1:
            dut.ui_in.value = ui | 1
        else:
            dut.ui_in.value = ui & ~1
        await ClockCycles(dut.clk, CLKS_PER_BIT)
    ui = int(dut.ui_in.value)
    dut.ui_in.value = ui | 1  # stop bit
    await ClockCycles(dut.clk, CLKS_PER_BIT)


async def uart_recv(dut):
    # Wait for the start bit.
    while get_bit(dut.uo_out.value, 0):
        await RisingEdge(dut.clk)
    await ClockCycles(dut.clk, CLKS_PER_BIT // 2)
    assert get_bit(dut.uo_out.value, 0) == 0, "false start bit"
    byte = 0
    for i in range(8):
        await ClockCycles(dut.clk, CLKS_PER_BIT)
        byte |= get_bit(dut.uo_out.value, 0) << i
    await ClockCycles(dut.clk, CLKS_PER_BIT)
    assert get_bit(dut.uo_out.value, 0) == 1, "missing stop bit"
    return byte


async def expect(dut, want, name):
    got = await uart_recv(dut)
    assert got == want, f"{name}: expected {want:#04x}, got {got:#04x}"
    dut._log.info(f"PASS {name} = {got:#04x}")


async def send_cmd(dut, frame):
    for b in frame:
        await uart_send(dut, b)


@cocotb.test()
async def test_protocol_emulator(dut):
    clock = Clock(dut.clk, CLK_NS, units="ns")
    cocotb.start_soon(clock.start())

    dut.ena.value = 1
    dut.ui_in.value = 1  # UART RX idle high
    dut.uio_in.value = 0b00110000  # I2C pullups: SCL and SDA high
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 50)

    # PING -> 81 02 'O' 'K'
    await send_cmd(dut, (0x01, 0x00))
    await expect(dut, 0x81, "PING cmd")
    await expect(dut, 0x02, "PING len")
    await expect(dut, 0x4F, "PING O")
    await expect(dut, 0x4B, "PING K")

    # WRITE_REG SPI_DIV = 4, then READ_REG back
    await send_cmd(dut, (0x02, 0x02, 0x00, 0x04))
    await expect(dut, 0x82, "WRITE_REG cmd")
    await expect(dut, 0x00, "WRITE_REG len")
    await send_cmd(dut, (0x03, 0x01, 0x00))
    await expect(dut, 0x83, "READ_REG cmd")
    await expect(dut, 0x01, "READ_REG len")
    await expect(dut, 0x04, "READ_REG value")

    # VERSION register reads 0x10
    await send_cmd(dut, (0x03, 0x01, 0x05))
    await expect(dut, 0x83, "VERSION cmd")
    await expect(dut, 0x01, "VERSION len")
    await expect(dut, 0x10, "VERSION value")

    # GPIO_SET mask 0x03 value 0x01 -> uio[6] high, uio[7] low
    await send_cmd(dut, (0x07, 0x02, 0x03, 0x01))
    await expect(dut, 0x87, "GPIO_SET cmd")
    await expect(dut, 0x00, "GPIO_SET len")
    await ClockCycles(dut.clk, 5)
    assert get_bit(dut.uio_out.value, 6) == 1, "GPIO0 should be high"
    assert get_bit(dut.uio_out.value, 7) == 0, "GPIO1 should be low"
    dut._log.info("PASS GPIO pins")

    # Bad command -> FF 01
    await send_cmd(dut, (0x42, 0x00))
    await expect(dut, 0xFF, "BAD cmd")
    await expect(dut, 0x01, "BAD code")

    dut._log.info("All cocotb checks passed")
