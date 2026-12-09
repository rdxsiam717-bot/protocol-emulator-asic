#!/usr/bin/env python3
"""Assembler for the protocol emulator programmable pin engine.

Syntax follows the RP2040 PIO assembly style:

    .program name
        set pindirs, 1
    .wrap_target
        set pins, 1 [15]
        set pins, 0 [15]
    .wrap

Instructions: jmp, wait, in, out, push, pull, mov, irq, set, nop.
A trailing [n] sets the delay field (0-31 extra state-machine cycles).
Labels end with a colon. Comments start with ; or //.

Usage:
    pioasm.py program.pio            print hex words, one per line
    pioasm.py program.pio --json     print JSON with words and wrap info
    pioasm.py program.pio -o out.hex write hex file for $readmemh
"""

import json
import re
import sys

OPCODES = {
    "jmp": 0b000,
    "wait": 0b001,
    "in": 0b010,
    "out": 0b011,
    "push": 0b100,
    "pull": 0b100,
    "mov": 0b101,
    "irq": 0b110,
    "set": 0b111,
    "nop": 0b101,  # encoded as mov x, x
}

JMP_COND = {
    "": 0, "always": 0, "!x": 1, "x--": 2, "!y": 3, "y--": 4,
    "x!=y": 5, "pin": 6, "!osre": 7,
}
IN_SRC = {"pins": 0, "x": 1, "y": 2, "null": 3, "isr": 4, "osr": 5}
OUT_DST = {"pins": 0, "x": 1, "y": 2, "pindirs": 3, "pc": 4, "exec": 5, "isr": 6}
MOV_DST = {"pins": 0, "x": 1, "y": 2, "pindirs": 3, "pc": 4, "exec": 5, "isr": 6, "osr": 7}
MOV_SRC = {"pins": 0, "x": 1, "y": 2, "null": 3, "status": 4, "isr": 5, "osr": 6}
SET_DST = {"pins": 0, "x": 1, "y": 2, "pindirs": 4}
WAIT_SRC = {"gpio": 0, "pin": 1, "irq": 2}


class AsmError(Exception):
    pass


def parse_int(tok, ctx):
    tok = tok.strip()
    try:
        return int(tok, 0)
    except ValueError:
        raise AsmError(f"{ctx}: expected a number, got '{tok}'")


def assemble(text):
    labels = {}
    wrap_target = None
    wrap = None
    program_name = "program"
    raw = []  # (lineno, mnemonic, operand_text, delay)

    lines = text.splitlines()
    # Pass 1: collect labels and raw instructions.
    addr = 0
    origin = 0
    for lineno, line in enumerate(lines, 1):
        line = re.sub(r";.*$", "", line)
        line = re.sub(r"//.*$", "", line)
        line = line.strip()
        if not line:
            continue
        if line.startswith(".program"):
            program_name = line.split()[1]
            continue
        if line.startswith(".origin"):
            origin = parse_int(line.split()[1], f"line {lineno}")
            if not 0 <= origin <= 31:
                raise AsmError(f"line {lineno}: origin {origin} out of range")
            addr = origin
            continue
        if line == ".wrap_target":
            wrap_target = addr
            continue
        if line == ".wrap":
            wrap = addr - 1
            continue
        if line.startswith("."):
            continue
        m = re.match(r"^([A-Za-z_][\w]*):\s*(.*)$", line)
        if m:
            labels[m.group(1)] = addr
            line = m.group(2).strip()
            if not line:
                continue
        delay = 0
        dm = re.search(r"\[(\d+)\]\s*$", line)
        if dm:
            delay = int(dm.group(1))
            if delay > 31:
                raise AsmError(f"line {lineno}: delay {delay} exceeds 31")
            line = line[: dm.start()].strip()
        parts = line.split(None, 1)
        mnemonic = parts[0].lower()
        operand = parts[1] if len(parts) > 1 else ""
        if mnemonic not in OPCODES:
            raise AsmError(f"line {lineno}: unknown instruction '{mnemonic}'")
        raw.append((lineno, mnemonic, operand.strip(), delay))
        addr += 1
        if addr - origin > 32 or addr > 32:
            raise AsmError("program exceeds 32 instructions or crosses bank end")

    if wrap is None:
        wrap = addr - 1
    if wrap_target is None:
        wrap_target = origin

    # Pass 2: encode.
    words = []
    for lineno, mnemonic, operand, delay in raw:
        ctx = f"line {lineno}"
        op = OPCODES[mnemonic]
        oper = 0
        args = [a.strip() for a in operand.split(",")] if operand else []

        if mnemonic == "nop":
            oper = (MOV_DST["x"] << 5) | MOV_SRC["x"]
        elif mnemonic == "jmp":
            if len(args) == 1:
                cond, target = "", args[0]
            else:
                cond, target = args[0].lower(), args[1]
            if cond not in JMP_COND:
                raise AsmError(f"{ctx}: unknown jmp condition '{cond}'")
            if target in labels:
                taddr = labels[target]
            else:
                taddr = parse_int(target, ctx)
            if not 0 <= taddr <= 31:
                raise AsmError(f"{ctx}: jump target {taddr} out of range")
            oper = (JMP_COND[cond] << 5) | taddr
        elif mnemonic == "wait":
            toks = operand.split()
            if len(toks) != 3:
                raise AsmError(f"{ctx}: wait needs polarity, source, index")
            pol = parse_int(toks[0], ctx)
            src = toks[1].lower()
            if src not in WAIT_SRC:
                raise AsmError(f"{ctx}: unknown wait source '{src}'")
            idx = parse_int(toks[2], ctx)
            oper = ((pol & 1) << 7) | (WAIT_SRC[src] << 5) | (idx & 0x1F)
        elif mnemonic == "in":
            src = args[0].lower()
            if src not in IN_SRC:
                raise AsmError(f"{ctx}: unknown in source '{src}'")
            count = parse_int(args[1], ctx)
            if not 1 <= count <= 32:
                raise AsmError(f"{ctx}: in count {count} out of range")
            oper = (IN_SRC[src] << 5) | (count & 0x1F)
        elif mnemonic == "out":
            dst = args[0].lower()
            if dst not in OUT_DST:
                raise AsmError(f"{ctx}: unknown out destination '{dst}'")
            count = parse_int(args[1], ctx)
            if not 1 <= count <= 32:
                raise AsmError(f"{ctx}: out count {count} out of range")
            oper = (OUT_DST[dst] << 5) | (count & 0x1F)
        elif mnemonic in ("push", "pull"):
            toks = operand.lower().split()
            iffull = 1 if ("iffull" in toks or "ifempty" in toks) else 0
            block = 0 if "noblock" in toks else 1
            oper = ((1 if mnemonic == "pull" else 0) << 7) | (iffull << 6) | (block << 5)
        elif mnemonic == "mov":
            dst = args[0].lower()
            if dst not in MOV_DST:
                raise AsmError(f"{ctx}: unknown mov destination '{dst}'")
            src_toks = args[1].split()
            op_code = 0
            if len(src_toks) == 2:
                if src_toks[0] == "!":
                    op_code = 1
                elif src_toks[0] == "::":
                    op_code = 2
                else:
                    raise AsmError(f"{ctx}: unknown mov operation '{src_toks[0]}'")
                src = src_toks[1].lower()
            else:
                src = src_toks[0].lower()
                if src.startswith("!"):
                    op_code = 1
                    src = src[1:]
                elif src.startswith("::"):
                    op_code = 2
                    src = src[2:]
            if src not in MOV_SRC:
                raise AsmError(f"{ctx}: unknown mov source '{src}'")
            oper = (MOV_DST[dst] << 5) | (op_code << 3) | MOV_SRC[src]
        elif mnemonic == "irq":
            toks = operand.lower().split()
            clear = 1 if "clear" in toks else 0
            wait = 1 if "wait" in toks else 0
            nums = [t for t in toks if t not in ("clear", "wait")]
            idx = parse_int(nums[0], ctx)
            if not 0 <= idx <= 3:
                raise AsmError(f"{ctx}: irq index {idx} out of range")
            oper = (clear << 7) | (wait << 6) | idx
        elif mnemonic == "set":
            dst = args[0].lower()
            if dst not in SET_DST:
                raise AsmError(f"{ctx}: unknown set destination '{dst}'")
            imm = parse_int(args[1], ctx)
            if not 0 <= imm <= 31:
                raise AsmError(f"{ctx}: set value {imm} out of range")
            oper = (SET_DST[dst] << 5) | imm

        words.append((op << 13) | (delay << 8) | oper)

    return {
        "name": program_name,
        "words": words,
        "wrap_target": wrap_target,
        "wrap": wrap,
        "labels": labels,
    }


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 1
    path = argv[1]
    with open(path) as f:
        result = assemble(f.read())
    if "--json" in argv:
        print(json.dumps(result, indent=2))
        return 0
    hex_lines = [f"{w:04x}" for w in result["words"]]
    if "-o" in argv:
        out = argv[argv.index("-o") + 1]
        with open(out, "w") as f:
            f.write("\n".join(hex_lines) + "\n")
        print(f"{result['name']}: {len(hex_lines)} words, wrap {result['wrap_target']}..{result['wrap']} -> {out}")
    else:
        for h in hex_lines:
            print(h)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
