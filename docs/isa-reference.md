# Programmable pin engine: architecture and instruction set

The chip contains two programmable state machines modelled on the RP2040
PIO concept. Each state machine executes 16-bit instructions from a shared
32-entry instruction memory and drives the eight bidirectional pins through
programmable pin windows. New protocols load over the UART host link after
fabrication, with no fixed function burned in.

## Machine model

Per state machine:

- Program counter (5 bits) with wrap addresses: execution wraps from
  `wrap_top` back to `wrap_bottom`, which makes tight protocol loops free.
- Two 32-bit scratch registers, X and Y, used as counters and data holders.
- Output shift register (OSR) fed by a 4-deep 32-bit TX FIFO. OUT shifts
  bits from the OSR to pins or registers. Autopull refills the OSR when it
  empties.
- Input shift register (ISR) feeding a 4-deep 32-bit RX FIFO. IN shifts
  pin or register bits into the ISR. Autopush moves the ISR to the FIFO at
  a 32-bit threshold.
- Programmable clock divider, 1 to 65535 system clocks per state-machine
  cycle, so one design covers slow control buses and fast serial links.
- Pin windows: OUT and SET each drive a base pin plus a count of pins,
  IN reads from its own base pin, and JMP PIN tests a configured pin.
  Pin values wrap modulo 8, matching the eight physical pins.
- Four shared IRQ flags for synchronising the two state machines and the
  host. WAIT IRQ with polarity 1 clears the flag it waited on.
- Stall semantics: blocking PULL, PUSH and WAIT hold the program counter
  until their condition clears. A non-blocking PULL on an empty FIFO loads
  X into the OSR, which keeps free-running output programs simple.

Both state machines share the pins. Output enables combine with OR, and
where both drive one pin, SM1 wins. Reading pins returns the driven value
on enabled pins and the external level elsewhere, which supports
open-drain buses: hold the pin value at 0 and toggle its direction.

Fixed SPI and I2C engines from version 1 remain available when the
PIN_MODE register is 0. Setting PIN_MODE to 1 hands all eight pins to the
state machines.

## Instruction format

```
[15:13] opcode   [12:8] delay   [7:0] operand
```

The delay field adds 0 to 31 idle state-machine cycles after the
instruction, which gives cycle-accurate protocol timing without NOP
padding. Opcodes follow the RP2040 encoding.

| Opcode | Mnemonic | Operand layout |
| --- | --- | --- |
| 000 | JMP | condition [7:5], target [4:0] |
| 001 | WAIT | polarity [7], source [6:5], index [4:0] |
| 010 | IN | source [7:5], count [4:0] (0 means 32) |
| 011 | OUT | destination [7:5], count [4:0] (0 means 32) |
| 100 | PUSH/PULL | bit7: 0 PUSH, 1 PULL; bit6 iffull/ifempty; bit5 block |
| 101 | MOV | destination [7:5], operation [4:3], source [2:0] |
| 110 | IRQ | bit7 clear, bit6 wait, index [1:0] |
| 111 | SET | destination [7:5], immediate [4:0] |

### JMP conditions

0 always, 1 X is zero, 2 X-- (jump if X was non-zero, then decrement),
3 Y is zero, 4 Y--, 5 X != Y, 6 configured pin is high,
7 OSR is not empty.

### WAIT sources

0 GPIO: absolute pin index. 1 PIN: index relative to the IN base pin.
2 IRQ: flag index 0 to 3.

### IN sources

0 PINS, 1 X, 2 Y, 3 NULL (zero), 4 ISR, 5 OSR.

### OUT destinations

0 PINS, 1 X, 2 Y, 3 PINDIRS, 4 PC, 5 EXEC (not implemented, executes as
a no-operation), 6 ISR.

### MOV

Destinations: 0 PINS, 1 X, 2 Y, 3 PINDIRS, 4 PC, 5 EXEC (no-operation),
6 ISR, 7 OSR. Sources: 0 PINS, 1 X, 2 Y, 3 NULL, 4 STATUS, 5 ISR, 6 OSR.
Operations: 0 none, 1 bitwise invert, 2 bit-reverse. STATUS bits:
bit0 TX FIFO empty, bit1 TX FIFO full, bit2 RX FIFO empty, bit3 RX FIFO
full, for the executing state machine.

### SET destinations

0 PINS, 1 X, 2 Y, 4 PINDIRS. The immediate is 5 bits.

### Shift behaviour

OUT shifts right by default (least significant bit first) and IN shifts
left by default, matching RP2040 defaults. Both directions are
configurable per state machine. OUT to X or Y zero-extends the shifted
field. MOV to ISR or OSR marks the register full (32 bits).

## Host interface

The UART command protocol from version 1 gains four commands:

- `0x08 PIO_WRITE addr data` writes one engine register.
- `0x09 PIO_READ addr` reads one engine register.
- `0x0A LOAD_IMEM addr w0lo w0hi ...` loads up to seven instruction
  words per command.
- `0x0B FIFO_PUSH32` and `0x0C FIFO_POP32` move 32-bit words to and from
  the selected state machine.

Engine registers: 0x00 instruction pointer, 0x01/0x02 instruction data
low/high (high commits and advances), 0x03 state-machine select,
0x04 control (bit0 enable, bit1 restart, bit2 FIFO flush),
0x05/0x06 clock divider, 0x07 wrap bottom, 0x08 wrap top,
0x09 OUT pin window, 0x0A SET pin window, 0x0B IN base and JMP pin,
0x0C shift configuration, 0x0D pull threshold, 0x0E FIFO byte staging,
0x0F FIFO commit/load, 0x10 IRQ flags (write clears), 0x11 status,
0x12 program counter (read), 0x13 RX stage advance (write),
0x14 start address. Restart loads the program counter from the start
address register, so pin setup instructions placed at the start
address run again on every restart before the wrap loop takes over.
0x15 instruction-memory bank (bit0, per state machine): program
memory holds 64 words in two 32-word banks. Jumps and wrap stay
inside the selected bank. LOAD_IMEM addresses 0 to 63 write either
bank.
0x16 capture configuration, 0x17 capture pin mask, 0x18 capture drop
count (read). See the capture section below.

Instruction timing is one instruction per state-machine cycle,
including taken jumps whose condition depends on a pin sampled
that cycle. LOAD_IMEM writes take effect for the next fetch of
that address, including writes made while a state machine is
stopped or restarted, which take effect before its first executed
instruction. A prefetch-register variant was built and hardened
(gds #76) but reverted on 10 Dec 2026: it improved worst
reg-to-reg slack yet moved the limiter to the pin-input
fetch-address path, cutting the slow-corner margin from
+2.4682 ns to +0.1499 ns and failing hold by 0.0034 ns at the
fast corner. The queue-capture RTL (commit c36a6bf) is final.

`tools/host.py` wraps this protocol. `tools/pioasm.py` assembles
programs. Example programs in `examples/` cover a square wave, UART
transmit, UART receive, SPI with a chip-select companion state machine,
an open-drain I2C write, a JTAG shift, SPI target, PS/2 receive, USB
low-speed transmit and receive, and a capture stress program.

## Timestamped edge capture

Each state machine owns a capture unit that watches the eight pins
and writes timestamped edge records into that state machine's RX
FIFO, interleaved with core pushes. A shared 16-bit counter at the
system clock timestamps every edge. The timestamp is latched at
edge detection, so a record delayed by core traffic or a full FIFO
still reports the true detection time.

Records are 32-bit words. An event record has bit31 = 0, bits
[30:28] = pin number, bit27 = direction (1 rising, 0 falling), and
bits [15:0] = cycles since the previous event's detection time,
modulo 65,536. A gap record has bit31 = 1 and bits [7:0] = a wrap
count of at least 1; it appears ahead of an event when whole
counter wraps fall inside that event's true delta. Host time
advances by gap count * 65,536 + delta for each event, which
reconstructs exact detection times across wraps. Records emit in
detection-time order, lowest pin winning ties, so deltas never go
negative. Pending edges wait in an arrival-ordered queue of depth
8 edge-cycles (up to 64 pin events): each queue entry holds one
cycle's pin mask with its latched timestamp, and the head entry
drains one pin per record, lowest pin first. The first record of
an entry carries the true delta since the previous event; the
remaining records of that entry carry delta zero. A pin may edge
again while its earlier entry is still queued, and each such edge
queues as its own entry. When the queue is full, a new edge-cycle
is dropped: the drop count grows by the number of pins edging that
cycle and the overflow flag sets.

Capture registers, per state machine (selected by 0x03):
0x16 configuration. Write bit0 enable, bit1 counter reset (also
clears pending records and epoch state in both units), bit2 clear
drop statistics, bits [4:3] polarity (00 both edges, 01 rising
only, 10 falling only). Read bit0 enable, bit1 overflow flag.
0x17 pin mask: bit per pin, 1 captures that pin.
0x18 drop count (read): saturating 8-bit count of dropped edges.
An edge-cycle is dropped only when the queue already holds 8
edge-cycles and no slot frees that cycle. A pending record waits
while the FIFO is full, and it takes a freed FIFO slot ahead of a
core PUSH, which stalls for that one cycle and loses nothing.
Drops set the sticky overflow flag.

All pins share one capture latency of two system-clock cycles.
External pins pass a two-flop synchronizer; core-driven pins are
delayed by the same two cycles before the capture units see them,
so timestamps from driven pins and external pins stay directly
comparable with no offset correction on the host.

`tools/host.py` provides `capture_configure`, `capture_disable`,
`capture_status` and `capture_decode` for this feature.
One limit applies: a pending edge must be emitted within 31 counter
wraps of its detection, 2,031,616 cycles or 33.9 ms at 60 MHz,
for its gap count to stay exact. The host drains the 12-record
buffer in about 15 ms at 115200 baud, inside that limit.

## Design limits

- EXEC is not implemented. MOV or OUT to EXEC executes as a no-operation.
- Side-set is not implemented. Pin timing uses the delay field and SET
  instructions instead.
- The clock divider is integer only. Fractional division is future work.
- State is lost when the design is deselected, as with every Tiny Tapeout
  design. The host reloads programs after each selection, which the host
  tool does in one command.
