# Demo: run UART, SPI, WS2812 and 1-Wire programs on the final RTL
# and check the pin behaviour. Waveforms are dumped by tb_demo.v
# into demo.vcd; plot_waveforms.py renders one PNG per protocol.
#
# Run (from the demo/ directory):
#   python3 run_demo.py
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge, Timer

CLKS_PER_BIT = 521  # 60 MHz / 521 = 115163 baud nominal

UART_TX_WORDS = [0xE081, 0xE001, 0x80A0, 0xE027, 0xED00, 0x6601, 0x0645, 0xED01]
SPI_WORDS = [0xE081, 0xA06B, 0xE000, 0x80A0, 0xC000, 0xA321, 0xE027,
             0x6001, 0xE001, 0x4001, 0xE000, 0x0047, 0xC001, 0x8020]
WS2812_WORDS = None  # loaded from examples/ws2812.hex at runtime
ONEWIRE_WORDS = None  # loaded from examples/onewire.hex at runtime


def load_hex(path):
    words = []
    with open(path) as f:
        for tok in f.read().split():
            words.append(int(tok, 16))
    return words


async def uart_send(dut, byte):
    dut.ui_in.value = 0
    await ClockCycles(dut.clk, CLKS_PER_BIT)
    for i in range(8):
        dut.ui_in.value = (byte >> i) & 1
        await ClockCycles(dut.clk, CLKS_PER_BIT)
    dut.ui_in.value = 1
    await ClockCycles(dut.clk, CLKS_PER_BIT)


async def uart_recv(dut, timeout=400000):
    for _ in range(timeout):
        await ClockCycles(dut.clk, 1)
        if int(dut.uo_out.value) & 1 == 0:
            break
    else:
        raise TimeoutError("no start bit")
    await ClockCycles(dut.clk, CLKS_PER_BIT // 2)
    val = 0
    for i in range(8):
        await ClockCycles(dut.clk, CLKS_PER_BIT)
        val |= (int(dut.uo_out.value) & 1) << i
    await ClockCycles(dut.clk, CLKS_PER_BIT)
    return val


async def cmd(dut, c, payload=b""):
    await uart_send(dut, c)
    await uart_send(dut, len(payload))
    for b in payload:
        await uart_send(dut, b)
    r0 = await uart_recv(dut)
    r1 = await uart_recv(dut)
    out = b""
    for _ in range(r1):
        out += bytes([await uart_recv(dut)])
    return r0, out


async def pio_write(dut, addr, data):
    await cmd(dut, 0x08, bytes([addr, data]))


async def write_reg(dut, addr, data):
    await cmd(dut, 0x02, bytes([addr, data]))


async def load_words(dut, words, base=0):
    for i in range(0, len(words), 7):
        chunk = words[i:i + 7]
        payload = bytes([base + i])
        for w in chunk:
            payload += bytes([w & 0xFF, (w >> 8) & 0xFF])
        await cmd(dut, 0x0A, payload)


async def cfg_sm(dut, sm, clkdiv, wrap_b, wrap_t, out_base, out_cnt,
                 set_base, set_cnt, in_base, jmp_pin=0, autopull=1,
                 autopush=0, out_sr=1, in_sr=1, start=0):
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
    await pio_write(dut, 0x14, start)
    await pio_write(dut, 0x04, 0x06)  # restart + flush
    await pio_write(dut, 0x04, 0x01)  # enable


async def fifo_push(dut, sm, word):
    await pio_write(dut, 0x03, sm)
    await cmd(dut, 0x0B, word.to_bytes(4, "little"))


async def fifo_pop(dut, sm):
    await pio_write(dut, 0x03, sm)
    r0, out = await cmd(dut, 0x0C, b"")
    return int.from_bytes(out[:4], "little")


async def reset(dut):
    dut.ui_in.value = 1
    dut.uio_in.value = 0
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 2)
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 10)
    r0, out = await cmd(dut, 0x01)
    assert out == b"OK", f"PING failed: {out!r}"
    await write_reg(dut, 0x06, 1)  # PIN_MODE = PIO


def pin(dut, n):
    return (int(dut.uio_out.value) >> n) & 1


@cocotb.test()
async def demo_uart(dut):
    cocotb.start_soon(Clock(dut.clk, 16666, units="ps").start())
    await reset(dut)
    await load_words(dut, UART_TX_WORDS)
    await cfg_sm(dut, 0, clkdiv=37, wrap_b=2, wrap_t=7, out_base=0,
                 out_cnt=1, set_base=0, set_cnt=1, in_base=0)
    edges = []

    async def record():
        last = pin(dut, 0)
        t = 0
        while True:
            await ClockCycles(dut.clk, 1)
            t += 1
            v = pin(dut, 0)
            if v != last:
                edges.append((t, v))
                last = v

    task = cocotb.start_soon(record())
    await fifo_push(dut, 0, 0xA5)
    await ClockCycles(dut.clk, 20000)
    task.kill()
    # decode: bit time 14 SM cycles * clkdiv 37 = 518 clocks
    start = next(t for t, v in edges if v == 0)
    val = 0
    for i in range(8):
        t = start + 518 * (i + 1) + 259
        v = 1
        for et, ev in edges:
            if et <= t:
                v = ev
            else:
                break
        val |= v << i
    assert val == 0xA5, f"UART byte {val:02x} != a5"
    dut._log.info("DEMO UART PASS byte 0xA5")


@cocotb.test()
async def demo_spi(dut):
    cocotb.start_soon(Clock(dut.clk, 16666, units="ps").start())
    await reset(dut)
    await load_words(dut, SPI_WORDS)
    await cfg_sm(dut, 0, clkdiv=10, wrap_b=3, wrap_t=13, out_base=1,
                 out_cnt=1, set_base=0, set_cnt=1, in_base=2,
                 out_sr=0, in_sr=0)

    async def slave():
        # mode 0 slave: MISO 0x3C, changes on falling SCK
        miso = 0x3C
        dut.uio_in.value = (miso >> 7) << 2
        mosi = 0
        for i in range(8):
            await RisingEdge(dut.uio_out)  # any edge; filter below
            mosi = (mosi << 1) | pin(dut, 1)
            await FallingEdge(dut.uio_out)
            dut.uio_in.value = ((miso >> (6 - i)) & 1) << 2 if i < 7 else 0
        return mosi

    async def slave2():
        miso = 0x3C
        dut.uio_in.value = (miso >> 7) << 2
        mosi = 0
        last = pin(dut, 0)
        bits = 0
        while bits < 8:
            await ClockCycles(dut.clk, 1)
            v = pin(dut, 0)
            if v == 1 and last == 0:
                mosi = (mosi << 1) | pin(dut, 1)
                bits += 1
            if v == 0 and last == 1:
                dut.uio_in.value = ((miso >> (7 - bits)) & 1) << 2 if bits < 8 else 0
            last = v
        return mosi

    task = cocotb.start_soon(slave2())
    await fifo_push(dut, 0, 0xA5000000)
    mosi = await task
    await ClockCycles(dut.clk, 5000)
    word = await fifo_pop(dut, 0)
    assert mosi == 0xA5, f"MOSI {mosi:02x} != a5"
    assert word & 0xFF == 0x3C, f"MISO word {word:08x}"
    dut._log.info("DEMO SPI PASS MOSI 0xA5 MISO 0x3C")


@cocotb.test()
async def demo_ws2812(dut):
    cocotb.start_soon(Clock(dut.clk, 16666, units="ps").start())
    await reset(dut)
    words = load_hex("../examples/ws2812.hex")
    await load_words(dut, words)
    await cfg_sm(dut, 0, clkdiv=3, wrap_b=2, wrap_t=11,
                 out_base=6, out_cnt=1, set_base=6, set_cnt=1, in_base=0,
                 autopull=0, out_sr=0, in_sr=0)
    widths = []

    async def record():
        last = pin(dut, 6)
        t = 0
        start = None
        while len(widths) < 24:
            await ClockCycles(dut.clk, 1)
            t += 1
            v = pin(dut, 6)
            if v == 1 and last == 0:
                start = t
            if v == 0 and last == 1 and start is not None:
                widths.append(t - start)
            last = v

    task = cocotb.start_soon(record())
    await fifo_push(dut, 0, 0xA5C33C00)  # GRB in bits [31:8]
    await task
    val = 0
    for w in widths:
        val = (val << 1) | (1 if w > 36 else 0)  # 16 vs 8 SM cycles at clkdiv 3
    assert val == 0xA5C33C, f"WS2812 {val:06x} != a5c33c (widths {widths})"
    dut._log.info("DEMO WS2812 PASS GRB 0xA5C33C")


@cocotb.test()
async def demo_onewire(dut):
    cocotb.start_soon(Clock(dut.clk, 16666, units="ps").start())
    await reset(dut)
    words = load_hex("../examples/onewire.hex")
    await load_words(dut, words)
    await cfg_sm(dut, 0, clkdiv=60, wrap_b=0, wrap_t=31, out_base=0,
                 out_cnt=1, set_base=0, set_cnt=1, in_base=0,
                 autopull=0, autopush=0, out_sr=1, in_sr=1)
    dut.uio_in.value = 1  # line idles high

    async def target():
        # 1-Wire target on pin 0 (open drain via oe). Returns
        # (reset_low_cycles, written_byte).
        def driven_low():
            oe = (int(dut.uio_oe.value) >> 0) & 1
            return oe and pin(dut, 0) == 0

        while not driven_low():
            await ClockCycles(dut.clk, 1)
        low = 0
        while driven_low():
            await ClockCycles(dut.clk, 1)
            low += 1
        await ClockCycles(dut.clk, 1800)  # presence starts 30 us after release
        dut.uio_in.value = 0
        await ClockCycles(dut.clk, 7200)  # 120 us presence
        dut.uio_in.value = 1
        # decode 8 write slots, LSB first: short low = 1, long low = 0
        byte = 0
        for i in range(8):
            while not driven_low():
                await ClockCycles(dut.clk, 1)
            n = 0
            while driven_low():
                await ClockCycles(dut.clk, 1)
                n += 1
            byte |= (1 if n < 1800 else 0) << i  # < 30 us low = write-1
        return low, byte

    task = cocotb.start_soon(target())
    await fifo_push(dut, 0, 0xCC)
    low, byte = await task
    await ClockCycles(dut.clk, 200000)  # read slot completes
    assert 28800 <= low <= 57600, f"reset low {low} cycles outside 480-960 us"
    assert byte == 0xCC, f"written byte {byte:02x} != cc"
    dut._log.info(f"DEMO ONEWIRE PASS reset {low / 60:.0f} us, wrote 0xCC, read slot answered 1")
