#!/usr/bin/env python3
"""Host tool for the protocol emulator ASIC demo board.

Talks to the chip over its UART host link (115200 8N1) through the demo
board microcontroller's serial port. Loads PIO programs assembled by
pioasm.py, configures state machines, and moves FIFO words.

Examples:
    host.py --port /dev/ttyACM0 ping
    host.py --port /dev/ttyACM0 load examples/uart_tx.pio --sm 0 \
        --clkdiv 31 --out-base 0 --set-base 0
    host.py --port /dev/ttyACM0 push --sm 0 0x41
    host.py --port /dev/ttyACM0 pop --sm 0
    host.py --port /dev/ttyACM0 i2c-write 0x50 0x77
    host.py --port /dev/ttyACM0 spi-xfer 0xA5

Requires pyserial: pip install pyserial
"""

import argparse
import sys
import time

try:
    import serial
except ImportError:
    serial = None

from pioasm import assemble

# PIO host register addresses (see src/pio_block.sv).
R_IMEM_ADDR = 0x00
R_IMEM_LO = 0x01
R_IMEM_HI = 0x02
R_SM_SELECT = 0x03
R_SM_CTRL = 0x04
R_CLKDIV_L = 0x05
R_CLKDIV_H = 0x06
R_WRAP_BOTTOM = 0x07
R_WRAP_TOP = 0x08
R_PIN_CFG = 0x09
R_SET_CFG = 0x0A
R_IN_CFG = 0x0B
R_SHIFT_CFG = 0x0C
R_THRESH = 0x0D
R_FIFO_DATA = 0x0E
R_FIFO_CTRL = 0x0F
R_IRQ = 0x10
R_STATUS = 0x11
R_PC = 0x12
R_START_ADDR = 0x14


class Chip:
    def __init__(self, port, baud=115200):
        if serial is None:
            raise SystemExit("pyserial is required: pip install pyserial")
        self.ser = serial.Serial(port, baud, timeout=2)

    def _read_exact(self, n):
        data = b""
        while len(data) < n:
            chunk = self.ser.read(n - len(data))
            if not chunk:
                raise TimeoutError(f"timed out reading {n} bytes, got {len(data)}")
            data += chunk
        return data

    def command(self, cmd, payload=b""):
        self.ser.write(bytes([cmd, len(payload)]) + payload)
        head = self._read_exact(2)
        if head[0] == 0xFF:
            raise RuntimeError(f"chip error code {head[1]}")
        if head[0] != (cmd | 0x80):
            raise RuntimeError(f"unexpected reply {head[0]:02x} for command {cmd:02x}")
        return self._read_exact(head[1])

    def ping(self):
        return self.command(0x01)

    def write_reg(self, addr, value):
        self.command(0x02, bytes([addr, value]))

    def read_reg(self, addr):
        return self.command(0x03, bytes([addr]))[0]

    def pio_write(self, addr, value):
        self.command(0x08, bytes([addr, value]))

    def pio_read(self, addr):
        return self.command(0x09, bytes([addr]))[0]

    def set_pin_mode(self, pio_mode):
        self.write_reg(0x06, 1 if pio_mode else 0)

    def load_program(self, words, base=0):
        i = 0
        while i < len(words):
            chunk = words[i:i + 7]
            payload = bytes([base + i])
            for w in chunk:
                payload += bytes([w & 0xFF, (w >> 8) & 0xFF])
            self.command(0x0A, payload)
            i += len(chunk)

    def select_sm(self, sm):
        self.pio_write(R_SM_SELECT, sm)

    def configure_sm(self, sm, clkdiv=1, wrap_bottom=0, wrap_top=31,
                     out_base=0, out_count=1, set_base=0, set_count=1,
                     in_base=0, jmp_pin=0, autopull=False, autopush=False,
                     out_shift_right=True, in_shift_right=False,
                     start_addr=0):
        self.select_sm(sm)
        self.pio_write(R_CLKDIV_L, clkdiv & 0xFF)
        self.pio_write(R_CLKDIV_H, (clkdiv >> 8) & 0xFF)
        self.pio_write(R_WRAP_BOTTOM, wrap_bottom)
        self.pio_write(R_WRAP_TOP, wrap_top)
        self.pio_write(R_PIN_CFG, (out_count << 3) | out_base)
        self.pio_write(R_SET_CFG, (set_count << 3) | set_base)
        self.pio_write(R_IN_CFG, (jmp_pin << 3) | in_base)
        shift = ((1 if in_shift_right else 0) << 3) | \
                ((1 if out_shift_right else 0) << 2) | \
                ((1 if autopush else 0) << 1) | (1 if autopull else 0)
        self.pio_write(R_SHIFT_CFG, shift)
        self.pio_write(R_START_ADDR, start_addr)
        self.pio_write(R_SM_CTRL, 0x06)  # restart + flush FIFOs
        self.pio_write(R_SM_CTRL, 0x01)  # enable

    def stop_sm(self, sm):
        self.select_sm(sm)
        self.pio_write(R_SM_CTRL, 0x00)

    def fifo_push(self, sm, word):
        self.select_sm(sm)
        self.command(0x0B, (word & 0xFFFFFFFF).to_bytes(4, "little"))

    def fifo_pop(self, sm):
        self.select_sm(sm)
        data = self.command(0x0C)
        return int.from_bytes(data, "little")

    def reload_after_reset(self, programs):
        """Restore PIO state after reset or deselection.

        The chip keeps no state across reset or deselection:
        PIN_MODE returns to the fixed engines and instruction
        memory and state-machine configuration are lost. This
        replays the full bring-up: PING, PIN_MODE to PIO, load
        each program, configure and start its state machine.

        programs: list of dicts with keys words (list of ints),
        base (load address, default 0), sm (0 or 1), bank
        (default 0), and configure_sm keyword arguments.
        """
        self.ping()
        self.set_pin_mode(True)
        for prog in programs:
            self.load_program(prog["words"], base=prog.get("base", 0))
        for prog in programs:
            sm = prog.get("sm", 0)
            self.select_sm(sm)
            self.pio_write(0x15, prog.get("bank", 0))
            cfg = {k: v for k, v in prog.items()
                   if k not in ("words", "base", "sm", "bank")}
            self.configure_sm(sm, **cfg)

    def sm_status(self, sm):
        self.select_sm(sm)
        return self.pio_read(R_STATUS)


def pack_i2c_write(addr7, data):
    """Pack one I2C write transaction into the 32-bit FIFO word.

    OUT pindirs drives SDA low for a 1 bit and releases it for a 0 bit,
    so address and data bits are packed inverted (1 = drive = logical 0).
    """
    word = 1  # bit 0: START, drive SDA low
    addr_byte = (addr7 << 1) | 0
    for i in range(8):
        bit = (addr_byte >> (7 - i)) & 1
        word |= (bit ^ 1) << (1 + i)
    # bit 9: ACK slot, 0 = release SDA
    for i in range(8):
        bit = (data >> (7 - i)) & 1
        word |= (bit ^ 1) << (10 + i)
    # bit 18: ACK slot, 0 = release SDA
    word |= 1 << 19  # STOP setup: drive SDA low while SCL low
    # bit 20: STOP release, 0 = release SDA
    return word


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--port", required=True, help="serial port, e.g. /dev/ttyACM0")
    sub = ap.add_subparsers(dest="action", required=True)

    sub.add_parser("ping")

    p_load = sub.add_parser("load")
    p_load.add_argument("program")
    p_load.add_argument("--sm", type=int, default=0)
    p_load.add_argument("--base", type=int, default=0)
    p_load.add_argument("--clkdiv", type=int, default=1)
    p_load.add_argument("--out-base", type=int, default=0)
    p_load.add_argument("--out-count", type=int, default=1)
    p_load.add_argument("--set-base", type=int, default=0)
    p_load.add_argument("--set-count", type=int, default=1)
    p_load.add_argument("--in-base", type=int, default=0)
    p_load.add_argument("--jmp-pin", type=int, default=0)
    p_load.add_argument("--autopull", action="store_true")
    p_load.add_argument("--autopush", action="store_true")
    p_load.add_argument("--out-shift-left", action="store_true")
    p_load.add_argument("--in-shift-right", action="store_true")

    p_push = sub.add_parser("push")
    p_push.add_argument("--sm", type=int, default=0)
    p_push.add_argument("word")

    p_pop = sub.add_parser("pop")
    p_pop.add_argument("--sm", type=int, default=0)

    p_stop = sub.add_parser("stop")
    p_stop.add_argument("--sm", type=int, default=0)

    p_i2c = sub.add_parser("i2c-write")
    p_i2c.add_argument("addr")
    p_i2c.add_argument("data")

    p_spi = sub.add_parser("spi-xfer")
    p_spi.add_argument("byte")

    args = ap.parse_args(argv)
    chip = Chip(args.port)

    if args.action == "ping":
        print("PING reply:", chip.ping())
    elif args.action == "load":
        with open(args.program) as f:
            prog = assemble(f.read())
        chip.set_pin_mode(True)
        chip.load_program(prog["words"], base=args.base)
        chip.configure_sm(
            args.sm, clkdiv=args.clkdiv,
            wrap_bottom=prog["wrap_target"] + args.base,
            wrap_top=prog["wrap"] + args.base,
            out_base=args.out_base, out_count=args.out_count,
            set_base=args.set_base, set_count=args.set_count,
            in_base=args.in_base, jmp_pin=args.jmp_pin,
            autopull=args.autopull, autopush=args.autopush,
            out_shift_right=not args.out_shift_left,
            in_shift_right=args.in_shift_right)
        print(f"loaded {prog['name']} ({len(prog['words'])} words) on SM{args.sm}")
    elif args.action == "push":
        chip.fifo_push(args.sm, int(args.word, 0))
        print("pushed")
    elif args.action == "pop":
        print(f"0x{chip.fifo_pop(args.sm):08x}")
    elif args.action == "stop":
        chip.stop_sm(args.sm)
        print("stopped")
    elif args.action == "i2c-write":
        word = pack_i2c_write_word(int(args.addr, 0), int(args.data, 0))
        chip.fifo_push(0, word)
        time.sleep(0.05)
        ack = chip.fifo_pop(0)
        print(f"ACK bits: {ack & 0b11:02b} (00 means both ACKed)")
    elif args.action == "spi-xfer":
        chip.fifo_push(0, (int(args.byte, 0) & 0xFF) << 24)
        time.sleep(0.05)
        print(f"received 0x{chip.fifo_pop(0) & 0xFF:02x}")
    return 0


if __name__ == "__main__":
    sys.exit(main())


# ---- USB low-speed packet helpers -------------------------------------
# Line symbols: J = 2 (D- high, D+ low), K = 1, SE0 = 0.
USB_J, USB_K, USB_SE0 = 2, 1, 0


def usb_crc16(data):
    crc = 0xFFFF
    for byte in data:
        for i in range(8):
            bit = (byte >> i) & 1
            top = (crc >> 15) & 1
            crc = ((crc << 1) & 0xFFFF)
            if bit ^ top:
                crc ^= 0x8005
    return crc ^ 0xFFFF


def usb_crc5(token_bits):
    crc = 0x1F
    for bit in token_bits:
        top = (crc >> 4) & 1
        crc = ((crc << 1) & 0x1F)
        if bit ^ top:
            crc ^= 0x05
    return crc ^ 0x1F


def usb_encode_packet(pid, payload):
    """Return the symbol list for one packet: SYNC, PID, payload, CRC, EOP."""
    bits = []
    for byte in [pid] + list(payload):
        bits += [(byte >> i) & 1 for i in range(8)]
    crc = usb_crc16(payload)
    bits += [(crc >> (15 - i)) & 1 for i in range(16)]
    symbols = [USB_K, USB_J, USB_K, USB_J, USB_K, USB_J, USB_K, USB_K]
    state = USB_K
    ones = 0
    for bit in bits:
        if bit == 1:
            ones += 1
        else:
            state = USB_J if state == USB_K else USB_K
            ones = 0
        symbols.append(state)
        if ones == 6:
            state = USB_J if state == USB_K else USB_K
            symbols.append(state)
            ones = 0
    symbols += [USB_SE0, USB_SE0, USB_J]
    return symbols


def usb_pack_symbols(symbols):
    # Eight symbols per word: the transmitter program pulls once per
    # word and the pull tick is part of the symbol timing, so every
    # symbol lasts exactly 40 clocks at 60 MHz with no boundary tick.
    words = []
    for i in range(0, len(symbols), 8):
        word = 0
        for j, sym in enumerate(symbols[i:i + 8]):
            word |= sym << (2 * j)
        words.append(word)
    return words


def usb_decode_samples(samples):
    """samples: list of 2-bit line symbols (J = 2, K = 1, SE0 = 0),
    one per bit time, as pushed by the receiver program.
    Returns (pid, payload, crc_ok) or None when no SYNC is found."""
    states = list(samples)
    sync = [USB_K, USB_J, USB_K, USB_J, USB_K, USB_J, USB_K, USB_K]
    start = None
    for i in range(len(states) - 8):
        if states[i:i + 8] == sync:
            start = i + 8
            break
    if start is None:
        return None
    bits = []
    prev = USB_K
    ones = 0
    for state in states[start:]:
        if state == USB_SE0:
            break
        bit = 1 if state == prev else 0
        prev = state
        if ones == 6:
            ones = 0
            continue
        bits.append(bit)
        ones = ones + 1 if bit == 1 else 0
    if len(bits) < 24:
        return None
    pid = sum(b << j for j, b in enumerate(bits[0:8]))
    payload = bytes(
        sum(b << j for j, b in enumerate(bits[i:i + 8]))
        for i in range(8, len(bits) - 16, 8))
    crc_bits = bits[len(bits) - 16:]
    crc_rx = sum(b << (15 - j) for j, b in enumerate(crc_bits))
    return pid, payload, crc_rx == usb_crc16(payload)


# ---- Timestamped edge capture helpers ----

CAP_CFG = 0x16
CAP_MASK = 0x17
CAP_DROPS = 0x18


def capture_configure(dev, sm, mask=0xFF, polarity=0, enable=True,
                      reset_counter=True):
    """polarity: 0 both edges, 1 rising only, 2 falling only."""
    dev.pio_write(0x03, sm)
    dev.pio_write(CAP_MASK, mask & 0xFF)
    cfg = (1 if enable else 0) | (2 if reset_counter else 0) | ((polarity & 3) << 3)
    dev.pio_write(CAP_CFG, cfg)


def capture_disable(dev, sm):
    dev.pio_write(0x03, sm)
    dev.pio_write(CAP_CFG, 0)


def capture_status(dev, sm):
    dev.pio_write(0x03, sm)
    cfg = dev.pio_read(CAP_CFG)
    drops = dev.pio_read(CAP_DROPS)
    return {"enabled": bool(cfg & 1), "overflow": bool(cfg & 2),
            "drops": drops}


def capture_decode(records):
    """Turn raw RX FIFO words into (absolute_cycle, pin, rising) events.

    Gap records add 65536 cycles times their coalesced wrap count. Deltas are modular 16-bit values, so
    absolute time is exact while gaps are present in the stream.
    """
    events = []
    t = 0
    for w in records:
        if w & 0x80000000:
            t += 65536 * max(1, w & 0xFF)
        else:
            t += w & 0xFFFF
            events.append((t, (w >> 28) & 0x7, bool(w & 0x08000000)))
    return events
