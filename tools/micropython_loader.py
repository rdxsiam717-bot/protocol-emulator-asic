# MicroPython loader for the Tiny Tapeout demo board (RP2350).
#
# STATUS: UNTESTED ON HARDWARE. Written against the documented demo
# board pin mapping and the chip's host protocol; no silicon or demo
# board was available to run it. The PC loader (tools/host.py) is the
# tested path (against simulation).
#
# Demo board (RP2350, v3.2) pin mapping used here:
#   ui_in[7:0]  = GPIO 17-24   (ui_in[0] = GPIO17 = chip UART RX)
#   uo_out[7:0] = GPIO 33-40   (uo_out[0] = GPIO33 = chip UART TX)
#   uio[7:0]    = GPIO 25-32
#   clk = GPIO16, rst_n = GPIO14, ena = GPIO15 (mux-controlled)
#
# GPIO17 and GPIO33 are not a hardware UART pair on the RP2350, so
# this loader bit-bangs the 115200 baud UART link with RP2350 PIO
# state machines (one TX, one RX), the standard MicroPython rp2
# UART approach. The chip clock (GPIO16) must be configured to
# 60 MHz by the demo board firmware before use; the chip's UART
# divider defaults to 521, which is 115200 baud at 60 MHz.
#
# Usage on the board REPL:
#   import micropython_loader as L
#   chip = L.Chip()
#   chip.ping()                      # -> b'OK'
#   chip.load_and_run(SPI_MASTER_WORDS, sm=0, clkdiv=1, wrap_top=13)
#   chip.reload_after_reset([(0, SPI_MASTER_WORDS, dict(clkdiv=1, wrap_top=13))])

from machine import Pin
import rp2
import time

BAUD = 115200
PIN_TX = 17   # RP2350 -> chip ui_in[0] (chip UART RX)
PIN_RX = 33   # chip uo_out[0] (chip UART TX) -> RP2350
PIN_RST = 14  # rst_n


@rp2.asm_pio(out_init=rp2.PIO.OUT_HIGH, sideset_init=rp2.PIO.OUT_HIGH)
def _uart_tx():
    # 8 cycles per bit at the PIO clock set below (baud * 8).
    pull()
    set(x, 7)            .side(0) [7]   # start bit, 8 cycles
    label("bitloop")
    out(pins, 1)         .side(1) [6]
    jmp(x_dec, "bitloop") .side(1) [0]
    nop()                .side(1) [7]   # stop bit


@rp2.asm_pio(in_shiftdir=rp2.PIO.SHIFT_RIGHT)
def _uart_rx():
    wait(0, pin, 0)
    set(x, 7)            [10]           # mid start bit + half bit
    label("bitloop")
    in_(pins, 1)         [6]
    jmp(x_dec, "bitloop")
    push()


class _Uart:
    def __init__(self, baud=BAUD):
        self.tx = rp2.StateMachine(0, _uart_tx, freq=baud * 8,
                                   out_base=Pin(PIN_TX), sideset_base=Pin(PIN_TX))
        self.rx = rp2.StateMachine(1, _uart_rx, freq=baud * 8,
                                   in_base=Pin(PIN_RX))
        Pin(PIN_TX, Pin.OUT, value=1)
        Pin(PIN_RX, Pin.IN, Pin.PULL_UP)
        self.tx.active(1)
        self.rx.active(1)

    def write(self, data):
        for b in data:
            self.tx.put(b)

    def read(self, n, timeout_ms=2000):
        out = bytearray()
        t0 = time.ticks_ms()
        while len(out) < n:
            if self.rx.rx_fifo():
                out.append(self.rx.get() >> 24)
            elif time.ticks_diff(time.ticks_ms(), t0) > timeout_ms:
                raise TimeoutError("UART read timeout: %d/%d bytes" % (len(out), n))
        return bytes(out)


class Chip:
    """Host protocol client: frames [CMD][LEN][payload]."""

    def __init__(self, baud=BAUD):
        self.uart = _Uart(baud)
        self.rst = Pin(PIN_RST, Pin.OUT, value=1)

    def reset(self, hold_ms=5):
        self.rst.value(0)
        time.sleep_ms(hold_ms)
        self.rst.value(1)
        time.sleep_ms(2)

    def command(self, cmd, payload=b""):
        self.uart.write(bytes([cmd, len(payload)]) + payload)
        head = self.uart.read(2)
        if head[0] == 0xFF:
            raise RuntimeError("chip error frame, code %d" % head[1])
        if head[0] != (cmd | 0x80):
            raise RuntimeError("bad reply cmd %02x" % head[0])
        return self.uart.read(head[1]) if head[1] else b""

    def ping(self):
        return self.command(0x01)

    def write_reg(self, addr, value):
        self.command(0x02, bytes([addr, value]))

    def read_reg(self, addr):
        return self.command(0x03, bytes([addr]))[0]

    def pio_write(self, addr, value):
        self.command(0x08, bytes([addr, value]))

    def load_program(self, words, base=0):
        # LOAD_IMEM: addr, up to seven 16-bit words little-endian.
        i = 0
        while i < len(words):
            chunk = words[i:i + 7]
            payload = bytearray([base + i])
            for w in chunk:
                payload += bytes([w & 0xFF, (w >> 8) & 0xFF])
            self.command(0x0A, bytes(payload))
            i += len(chunk)

    def configure_sm(self, sm, clkdiv=1, wrap_bottom=0, wrap_top=31,
                     out_base=0, out_count=1, set_base=0, set_count=1,
                     in_base=0, jmp_pin=0, autopull=False, autopush=False,
                     out_shift_right=True, in_shift_right=True, start_addr=0):
        self.pio_write(0x03, sm)                      # SM_SELECT
        self.pio_write(0x05, clkdiv & 0xFF)           # CLKDIV lo
        self.pio_write(0x06, (clkdiv >> 8) & 0xFF)    # CLKDIV hi
        self.pio_write(0x07, wrap_bottom)             # WRAP_BOTTOM
        self.pio_write(0x08, wrap_top)                # WRAP_TOP
        self.pio_write(0x09, out_base | (out_count << 3))   # PIN_CFG
        self.pio_write(0x0A, set_base | (set_count << 3))   # SET_CFG
        self.pio_write(0x0B, in_base | (jmp_pin << 3))      # IN_CFG
        shift = (1 if autopull else 0) | (2 if autopush else 0)
        if out_shift_right:
            shift |= 4
        if in_shift_right:
            shift |= 8
        self.pio_write(0x0C, shift)                   # SHIFT_CFG
        self.pio_write(0x14, start_addr)              # START_ADDR

    def start_sm(self, sm):
        self.pio_write(0x03, sm)
        self.pio_write(0x04, 0x03)   # SM_CTRL: restart + enable

    def stop_sm(self, sm):
        self.pio_write(0x03, sm)
        self.pio_write(0x04, 0x00)

    def fifo_push(self, sm, word):
        self.command(0x0B, bytes([sm]) + word.to_bytes(4, "little"))

    def fifo_pop(self, sm):
        return int.from_bytes(self.command(0x0C, bytes([sm])), "little")

    def load_and_run(self, words, sm=0, base=0, **cfg):
        self.write_reg(0x06, 1)      # PIN_MODE = PIO
        self.load_program(words, base)
        self.configure_sm(sm, **cfg)
        self.start_sm(sm)

    def reload_after_reset(self, programs):
        """Re-apply all volatile state after reset or deselect.

        The chip keeps no state across reset or project deselection:
        instruction memory, SM configuration, FIFOs, capture setup
        and pin mode all return to reset values. Call this after
        every reset and after the demo board re-selects the project.
        programs: list of (sm, words, cfg-dict) tuples.
        """
        self.reset()
        if self.ping() != b"OK":
            raise RuntimeError("PING failed after reset")
        self.write_reg(0x06, 1)      # PIN_MODE = PIO
        for sm, words, cfg in programs:
            self.load_program(words, cfg.pop("base", 0))
            self.configure_sm(sm, **cfg)
            self.start_sm(sm)


# Example: SPI master program words (examples/spi_master.hex).
SPI_MASTER_WORDS = [
    0xE081, 0xA06B, 0xE000, 0x80A0, 0xC000, 0xA321, 0xE027, 0x6001,
    0xE001, 0x4001, 0xE000, 0x0047, 0xC001, 0x8020,
]
