"""cocotb tests for the protocol emulator ASIC.

Drives the UART host link (115200 baud at a 50 MHz clock, 434 clocks per bit)
and checks framed command replies. SPI and I2C slave behaviour is modelled
in Python coroutines.
"""

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge, FallingEdge, Timer

CLKS_PER_BIT = 434
CLK_NS = 20


async def uart_send(dut, byte):
    dut.ui_in.value = dut.ui_in.value & ~1  # start bit
    await ClockCycles(dut.clk, CLKS_PER_BIT)
    for i in range(8):
        if (byte >> i) & 1:
            dut.ui_in.value = dut.ui_in.value | 1
        else:
            dut.ui_in.value = dut.ui_in.value & ~1
        await ClockCycles(dut.clk, CLKS_PER_BIT)
    dut.ui_in.value = dut.ui_in.value | 1  # stop bit
    await ClockCycles(dut.clk, CLKS_PER_BIT)


async def uart_recv(dut):
    # Wait for start bit.
    while int(dut.uo_out.value) & 1:
        await RisingEdge(dut.clk)
    await ClockCycles(dut.clk, CLKS_PER_BIT // 2)
    assert (int(dut.uo_out.value) & 1) == 0, "false start bit"
    byte = 0
    for i in range(8):
        await ClockCycles(dut.clk, CLKS_PER_BIT)
        byte |= (int(dut.uo_out.value) & 1) << i
    await ClockCycles(dut.clk, CLKS_PER_BIT)
    assert (int(dut.uo_out.value) & 1) == 1, "missing stop bit"
    return byte


async def expect(dut, want, name):
    got = await uart_recv(dut)
    assert got == want, f"{name}: expected {want:#04x}, got {got:#04x}"
    dut._log.info(f"PASS {name} = {got:#04x}")


async def spi_slave(dut, reply=0x3C):
    """Mode 0 slave: capture MOSI, return reply byte."""
    await FallingEdge(dut.uio_out)  # CS_N falls (bit3 changes with others; refined below)
    # Drive MISO bit by bit on SCK edges.
    tx = reply
    rx = 0
    dut.uio_in.value = (int(dut.uio_in.value) & ~0x04) | (((tx >> 7) & 1) << 2)
    for bit in range(7, -1, -1):
        # wait SCK rising
        while not (int(dut.uio_out.value) & 0x01):
            await RisingEdge(dut.clk)
        rx |= ((int(dut.uio_out.value) >> 1) & 1) << bit
        while int(dut.uio_out.value) & 0x01:
            await RisingEdge(dut.clk)
        if bit > 0:
            dut.uio_in.value = (int(dut.uio_in.value) & ~0x04) | (((tx >> (bit - 1)) & 1) << 2)
    return rx


@cocotb.test()
async def test_protocol_emulator(dut):
    clock = Clock(dut.clk, CLK_NS, units="ns")
    cocotb.start_soon(clock.start())

    dut.ena.value = 1
    dut.ui_in.value = 1  # UART RX idle high
    dut.uio_in.value = 0b00110000  # I2C pullups: SCL/SDA high
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 50)

    # PING
    await uart_send(dut, 0x01)
    await uart_send(dut, 0x00)
    await expect(dut, 0x81, "PING cmd")
    await expect(dut, 0x02, "PING len")
    await expect(dut, 0x4F, "PING O")
    await expect(dut, 0x4B, "PING K")

    # WRITE_REG SPI_DIV = 4, READ_REG back
    for b in (0x02, 0x02, 0x00, 0x04):
        await uart_send(dut, b)
    await expect(dut, 0x82, "WRITE_REG cmd")
    await expect(dut, 0x00, "WRITE_REG len")
    for b in (0x03, 0x01, 0x00):
        await uart_send(dut, b)
    await expect(dut, 0x83, "READ_REG cmd")
    await expect(dut, 0x01, "READ_REG len")
    await expect(dut, 0x04, "READ_REG value")

    # VERSION register
    for b in (0x03, 0x01, 0x05):
        await uart_send(dut, b)
    await expect(dut, 0x83, "VERSION cmd")
    await expect(dut, 0x01, "VERSION len")
    await expect(dut, 0x10, "VERSION value")

    # Bad command
    await uart_send(dut, 0x42)
    await uart_send(dut, 0x00)
    await expect(dut, 0xFF, "BAD cmd")
    await expect(dut, 0x01, "BAD code")

    dut._log.info("All cocotb checks passed")
