#!/usr/bin/env python3
"""Independent USB low-speed packet check.

Two independent anchors, neither sharing code with the packet
generator in host.py:

1. The CRC-16/USB catalogue check value: the CRC of the ASCII
   string "123456789" is 0xB4C8 (polynomial 0x8005 reflected as
   0xA001, init 0xFFFF, refin/refout true, xorout 0xFFFF). The
   golden reference in usb_golden.py must reproduce it.

2. A bit-level decoder written as a state machine over the symbol
   stream (NRZI decode, SYNC check, stuff-bit removal, PID
   complement check, CRC residue check against the USB magic
   residue 0xB001). It validates the golden symbol stream, which
   is what the RTL transmitter emits and the testbench compares
   against.

Symbol encoding: J = 2 (D- high), K = 1 (D+ high), SE0 = 0.
"""
import sys

sys.path.insert(0, "tools")
import usb_golden as g


def crc16_usb_catalogue(data):
    crc = 0xFFFF
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
    return crc ^ 0xFFFF


def decode_packet(symbols):
    i = 0
    while i < len(symbols) and symbols[i] == 2:  # skip idle J
        i += 1
    symbols = symbols[i:]
    bits, level = [], 2
    for s in symbols:
        if s == 0:  # EOP SE0
            break
        bits.append(1 if s == level else 0)
        level = s
    assert bits[:8] == [0, 0, 0, 0, 0, 0, 0, 1], f"SYNC mismatch {bits[:8]}"
    out, run, i = [], 0, 8
    while i < len(bits):
        b = bits[i]
        i += 1
        if run == 6:
            assert b == 0, "stuff bit must be 0"
            run = 0
            continue
        out.append(b)
        run = run + 1 if b == 1 else 0
    byts = []
    for j in range(0, len(out) - 7, 8):
        v = 0
        for k in range(8):
            v |= out[j + k] << k
        byts.append(v)
    pid = byts[0]
    assert (pid & 0x0F) == (~(pid >> 4) & 0x0F), "PID complement"
    payload = bytes(byts[1:-2])
    crc = 0xFFFF
    for b in byts[1:]:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
    return pid, payload, crc


def main():
    check = crc16_usb_catalogue(b"123456789")
    assert check == 0xB4C8, f"catalogue check {check:#x}"
    for p in [b"\x5a", b"\x00\xff\xa5", bytes(range(8)),
              b"\xff\xff\xff", b"", b"\xff" * 9]:
        assert g.crc16_usb(p) == crc16_usb_catalogue(p), p.hex()
        pid, payload, residue = decode_packet(g.golden_symbols(p))
        assert payload == p and residue == 0xB001 and pid == 0xC3, p.hex()
    print("USB independent check PASS: catalogue CRC 0xB4C8, "
          "decoder residue 0xB001 on 6 payloads")


if __name__ == "__main__":
    main()
