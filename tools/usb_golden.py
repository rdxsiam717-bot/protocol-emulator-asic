#!/usr/bin/env python3
"""Independent golden reference for USB low-speed DATA packets.

Written directly from the USB specification (bit order, CRC16
polynomial x^16+x^15+x^2+1, NRZI, bit stuffing after six ones,
SYNC and EOP) as a second implementation, separate from host.py.
Used to generate golden vectors that the RTL testbench checks
against, so a bug shared by the packet generator cannot hide.
Symbol encoding: J = 2 (D- high), K = 1 (D+ high), SE0 = 0.
"""
def crc16_usb(data):
    crc = 0xFFFF
    for byte in data:
        for i in range(8):
            fb = (crc & 1) ^ ((byte >> i) & 1)
            crc >>= 1
            if fb:
                crc ^= 0xA001
    return crc ^ 0xFFFF

def golden_symbols(payload, pid=0xC3):
    bits = []
    for byte in [pid] + list(payload):
        bits += [(byte >> i) & 1 for i in range(8)]
    c = crc16_usb(payload)
    for byte in (c & 0xFF, c >> 8):
        bits += [(byte >> i) & 1 for i in range(8)]
    syms, state, ones = [], 2, 0
    def emit(b):
        nonlocal state, ones
        if b == 0:
            state = 1 if state == 2 else 2
        syms.append(state)
        if b == 1:
            ones += 1
            if ones == 6:
                state = 1 if state == 2 else 2
                syms.append(state)
                ones = 0
        else:
            ones = 0
    for b in (0, 0, 0, 0, 0, 0, 0, 1):
        emit(b)
    for b in bits:
        emit(b)
    return syms + [0, 0, 2]

def golden_words(payload, per_word=8):
    syms = golden_symbols(payload)
    words = []
    for i in range(0, len(syms), per_word):
        w = 0
        for j, s in enumerate(syms[i:i + per_word]):
            w |= s << (2 * j)
        words.append(w)
    return syms, words

if __name__ == "__main__":
    for name, p in [("5A", [0x5A]), ("00FFA5", [0, 0xFF, 0xA5]), ("empty", [])]:
        syms, words = golden_words(p)
        print(name, "symbols", len(syms), "words", [hex(w) for w in words])
