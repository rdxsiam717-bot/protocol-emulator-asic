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
