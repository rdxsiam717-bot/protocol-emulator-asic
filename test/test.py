"""cocotb tests for the protocol emulator ASIC.

Drives the UART host link (115200 baud at the 60 MHz demo-board clock,
521 clocks per bit)
and checks framed command replies. All pin handling goes through plain
integers so the tests run on cocotb 1.x and 2.x alike.
"""

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge

CLKS_PER_BIT = 521
CLK_PS = 16666  # 60 MHz period in picoseconds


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
    # Wait for the start bit, bounded so a silent DUT fails the
    # test instead of hanging the CI job.
    waited = 0
    while get_bit(dut.uo_out.value, 0):
        await RisingEdge(dut.clk)
        waited += 1
        assert waited < 200000, "timeout waiting for UART start bit (DUT silent)"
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
    clock = Clock(dut.clk, CLK_PS, units="ps")
    cocotb.start_soon(clock.start())

    dut.ena.value = 1
    dut.ui_in.value = 1  # UART RX idle high
    dut.uio_in.value = 0b00110000  # I2C pullups: SCL and SDA high
    # Drive a clean 1 -> 0 -> 1 reset pulse: gate-level UDP flop
    # models need a real RESET_B falling edge to leave X.
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 2)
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

    # VERSION register reads 0x20
    await send_cmd(dut, (0x03, 0x01, 0x05))
    await expect(dut, 0x83, "VERSION cmd")
    await expect(dut, 0x01, "VERSION len")
    await expect(dut, 0x20, "VERSION value")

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


async def pio_write(dut, addr, data):
    await send_cmd(dut, (0x08, 0x02, addr, data))
    await expect(dut, 0x88, "PIO_WRITE cmd")
    await expect(dut, 0x00, "PIO_WRITE len")


@cocotb.test()
async def test_pio_square_wave(dut):
    """Load the square-wave PIO program and check pin 6 toggles."""
    clock = Clock(dut.clk, CLK_PS, units="ps")
    cocotb.start_soon(clock.start())

    dut.ena.value = 1
    dut.ui_in.value = 1
    dut.uio_in.value = 0
    # Drive a clean 1 -> 0 -> 1 reset pulse: gate-level UDP flop
    # models need a real RESET_B falling edge to leave X.
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 2)
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 50)

    # PIO pin mode on.
    await send_cmd(dut, (0x02, 0x02, 0x06, 0x01))
    await expect(dut, 0x82, "PIN_MODE cmd")
    await expect(dut, 0x00, "PIN_MODE len")

    # square_wave program: set pindirs,1 / set pins,1 [15] / set pins,0 [15]
    words = (0xE081, 0xEF01, 0xEF00)
    payload = [0x00]
    for w in words:
        payload += [w & 0xFF, (w >> 8) & 0xFF]
    await send_cmd(dut, (0x0A, len(payload), *payload))
    await expect(dut, 0x8A, "LOAD_IMEM cmd")
    await expect(dut, 0x00, "LOAD_IMEM len")

    # Configure SM0: clkdiv 10, wrap 1..2, OUT/SET base pin 6 count 1.
    await pio_write(dut, 0x03, 0x00)
    await pio_write(dut, 0x05, 10)
    await pio_write(dut, 0x06, 0)
    await pio_write(dut, 0x07, 1)
    await pio_write(dut, 0x08, 2)
    await pio_write(dut, 0x09, (1 << 3) | 6)
    await pio_write(dut, 0x0A, (1 << 3) | 6)
    await pio_write(dut, 0x0B, 0)
    await pio_write(dut, 0x0C, 0b0100)
    await pio_write(dut, 0x04, 0x06)  # restart + flush
    await pio_write(dut, 0x04, 0x01)  # enable

    # Period is 32 SM cycles * 10 clocks = 320 clocks. Sample pin 6.
    await ClockCycles(dut.clk, 100)
    assert get_bit(dut.uio_oe.value, 6) == 1, "pin 6 should be an output"
    seen = set()
    for _ in range(400):
        await RisingEdge(dut.clk)
        seen.add(get_bit(dut.uio_out.value, 6))
    assert seen == {0, 1}, f"pin 6 should toggle, saw {seen}"
    dut._log.info("PASS PIO square wave toggles pin 6")


async def load_words(dut, words, base=0):
    i = 0
    while i < len(words):
        chunk = words[i:i + 7]
        payload = [base + i]
        for w in chunk:
            payload += [w & 0xFF, (w >> 8) & 0xFF]
        await send_cmd(dut, (0x0A, len(payload), *payload))
        await expect(dut, 0x8A, "LOAD_IMEM cmd")
        await expect(dut, 0x00, "LOAD_IMEM len")
        i += len(chunk)


async def fifo_push(dut, sm, word):
    await pio_write(dut, 0x03, sm)
    await send_cmd(dut, (0x0B, 0x04,
                         word & 0xFF, (word >> 8) & 0xFF,
                         (word >> 16) & 0xFF, (word >> 24) & 0xFF))
    await expect(dut, 0x8B, "FIFO_PUSH cmd")
    await expect(dut, 0x00, "FIFO_PUSH len")


async def fifo_pop(dut, sm):
    await pio_write(dut, 0x03, sm)
    await send_cmd(dut, (0x0C, 0x00))
    await expect(dut, 0x8C, "FIFO_POP cmd")
    await expect(dut, 0x04, "FIFO_POP len")
    word = 0
    for i in range(4):
        word |= await uart_recv(dut) << (8 * i)
    return word


async def cfg_sm(dut, sm, clkdiv, wrap_b, wrap_t, out_base, out_cnt,
                 set_base, set_cnt, in_base, jmp_pin, autopull, autopush,
                 out_sr, in_sr):
    await pio_write(dut, 0x03, sm)
    await pio_write(dut, 0x05, clkdiv & 0xFF)
    await pio_write(dut, 0x06, (clkdiv >> 8) & 0xFF)
    await pio_write(dut, 0x07, wrap_b)
    await pio_write(dut, 0x08, wrap_t)
    await pio_write(dut, 0x09, (out_cnt << 3) | out_base)
    await pio_write(dut, 0x0A, (set_cnt << 3) | set_base)
    await pio_write(dut, 0x0B, (jmp_pin << 3) | in_base)
    await pio_write(dut, 0x0C, (in_sr << 3) | (out_sr << 2) |
                    (autopush << 1) | autopull)
    await pio_write(dut, 0x04, 0x06)  # restart + flush
    await pio_write(dut, 0x04, 0x01)  # enable


@cocotb.test()
async def test_pio_protocols(dut):
    """Run real protocol programs (UART TX, SPI master) and check pins.

    Runs identically on RTL and on the hardened gate-level netlist
    (GL_TEST), so the gate-level run proves the programs execute on
    the final netlist with pin-level checks.
    """
    clock = Clock(dut.clk, CLK_PS, units="ps")
    cocotb.start_soon(clock.start())
    dut.ena.value = 1
    dut.ui_in.value = 1
    dut.uio_in.value = 0
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 2)
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 50)

    await send_cmd(dut, (0x02, 0x02, 0x06, 0x01))  # PIN_MODE=1
    await expect(dut, 0x82, "PIN_MODE cmd")
    await expect(dut, 0x00, "PIN_MODE len")

    # ---- UART TX program on pin 0 (examples/uart_tx.hex) ----
    uart_words = (0xE081, 0xE001, 0x80A0, 0xE027, 0xED00, 0x6601,
                  0x0645, 0xED01)
    await load_words(dut, uart_words)
    await cfg_sm(dut, 0, 37, 2, 7, 0, 1, 0, 1, 0, 0, 0, 0, 1, 0)
    # Record pin 0 edges before pushing: the SM starts sending as
    # soon as the FIFO commit lands, before the push response is
    # read back. 14 SM cycles per bit * 37 clocks = 518 clocks.
    edges = []
    cycle = [0]

    async def watch_pin0():
        last = get_bit(dut.uio_out.value, 0)
        while True:
            await RisingEdge(dut.clk)
            cycle[0] += 1
            v = get_bit(dut.uio_out.value, 0)
            if v != last:
                edges.append((cycle[0], v))
                last = v

    watcher = cocotb.start_soon(watch_pin0())
    await fifo_push(dut, 0, 0xA5)
    waited = 0
    while not any(v == 0 for _, v in edges):
        await RisingEdge(dut.clk)
        waited += 1
        assert waited < 200000, "UART TX start bit never came"
    await ClockCycles(dut.clk, 6000)
    watcher.kill()
    start = next(t for t, v in edges if v == 0)

    def pin_at(t):
        v = 1
        for et, ev in edges:
            if et <= t:
                v = ev
            else:
                break
        return v

    assert pin_at(start + 259) == 0, "UART TX start bit"
    byte = 0
    for i in range(8):
        byte |= pin_at(start + 259 + 518 * (i + 1)) << i
    assert pin_at(start + 259 + 518 * 9) == 1, "UART TX stop bit"
    assert byte == 0xA5, f"UART TX program sent {byte:#04x}, expected 0xa5"
    dut._log.info("PASS UART TX program sends 0xA5 on pin 0")

    await pio_write(dut, 0x03, 0x00)
    await pio_write(dut, 0x04, 0x00)  # stop SM0

    # ---- SPI master program (examples/spi_master.hex) ----
    spi_words = (0xE081, 0xA06B, 0xE000, 0x80A0, 0xC000, 0xA321, 0xE027,
                 0x6001, 0xE001, 0x4001, 0xE000, 0x0047, 0xC001, 0x8020)
    await load_words(dut, spi_words)
    await cfg_sm(dut, 0, 10, 3, 13, 1, 1, 0, 1, 2, 0, 0, 0, 0, 0)

    miso_byte = 0x3C
    mosi_byte = 0

    async def spi_slave():
        nonlocal mosi_byte
        # Mode 0: MISO changes on falling SCK, MOSI sampled on rising.
        ui = int(dut.uio_in.value)
        dut.uio_in.value = (ui | (1 << 2)) if (miso_byte >> 7) & 1 else (ui & ~(1 << 2))
        for i in range(8):
            # wait rising SCK
            while get_bit(dut.uio_out.value, 0) == 0:
                await RisingEdge(dut.clk)
            mosi_byte = (mosi_byte << 1) | get_bit(dut.uio_out.value, 1)
            # wait falling SCK, then drive next MISO bit
            while get_bit(dut.uio_out.value, 0) == 1:
                await RisingEdge(dut.clk)
            if i < 7:
                bit = (miso_byte >> (6 - i)) & 1
                ui = int(dut.uio_in.value)
                dut.uio_in.value = (ui | (1 << 2)) if bit else (ui & ~(1 << 2))

    slave = cocotb.start_soon(spi_slave())
    await fifo_push(dut, 0, 0xA5000000)
    await slave
    assert mosi_byte == 0xA5, f"SPI MOSI {mosi_byte:#04x}, expected 0xa5"
    word = await fifo_pop(dut, 0)
    assert (word & 0xFF) == 0x3C, f"SPI MISO word {word:#010x}, expected ..3c"
    dut._log.info("PASS SPI master program: MOSI 0xA5, MISO 0x3C")
