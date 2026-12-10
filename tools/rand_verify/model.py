"""Cycle-accurate Python reference model for the PIO block.

Mirrors src/pio_sm.sv, src/pio_block.sv (pin resolution, capture
synchronizers, IRQ flags, FIFO wiring) and src/capture_unit.sv.
State is the set of register values during a cycle; step() computes
the next cycle from the current state and the external pin value
during the current cycle, matching the RTL's nonblocking semantics.
"""

M32 = 0xFFFFFFFF


def window_mask(base, count):
    m = 0
    for i in range(8):
        if i < count:
            m |= 1 << ((base + i) % 8)
    return m


def window_place(base, count, value):
    out = 0
    for i in range(8):
        if i < count and (value >> i) & 1:
            out |= 1 << ((base + i) % 8)
    return out


def window_read(base, pins):
    v = 0
    for i in range(8):
        if (pins >> ((base + i) % 8)) & 1:
            v |= 1 << i
    return v


def bit_reverse(v):
    r = 0
    for i in range(32):
        if (v >> (31 - i)) & 1:
            r |= 1 << i
    return r


class Fifo:
    def __init__(self):
        self.mem = [0, 0, 0, 0]
        self.wr = 0
        self.rd = 0
        self.cnt = 0

    @property
    def empty(self):
        return self.cnt == 0

    @property
    def full(self):
        return self.cnt == 4

    @property
    def head(self):
        return self.mem[self.rd]

    def step(self, push, push_data, pop):
        do_push = push and not self.full
        do_pop = pop and not self.empty
        if do_push:
            self.mem[self.wr] = push_data & M32
            self.wr = (self.wr + 1) % 4
        if do_pop:
            self.rd = (self.rd + 1) % 4
        if do_push and not do_pop:
            self.cnt += 1
        elif do_pop and not do_push:
            self.cnt -= 1

    def contents(self):
        return [self.mem[(self.rd + i) % 4] for i in range(self.cnt)]


class Capture:
    def __init__(self, mask=0xFF, polarity=0):
        self.mask = mask
        self.polarity = polarity
        self.prev = 0
        self.epoch = 0
        self.last_epoch = 0
        self.last_ts = 0
        self.enable_d = 0
        self.overflow = 0
        self.drops = 0
        self.q = []          # list of [epoch, ts, mask, dir]
        self.head_mask = 0

    def comb(self, enable, mon, ts, rx_full):
        rising = mon & ~self.prev & self.mask & 0xFF
        falling = ~mon & self.prev & self.mask & 0xFF
        if self.polarity == 1:
            edges = rising
        elif self.polarity == 2:
            edges = falling
        else:
            edges = rising | falling
        q_empty = len(self.q) == 0
        q_full = len(self.q) == 8
        if q_empty:
            h_epoch, h_ts, h_dir = 0, 0, 0
            gaps_due = 0
        else:
            h_epoch, h_ts, h_dir = self.q[0][0], self.q[0][1], self.q[0][3]
            gaps_due = (h_epoch - self.last_epoch - (1 if h_ts < self.last_ts else 0)) % 32
        emit_event = bool(enable) and not q_empty and gaps_due == 0 and not rx_full
        emit_gap = bool(enable) and not q_empty and gaps_due != 0 and not rx_full
        emit_pin = 0
        for i in range(7, -1, -1):
            if (self.head_mask >> i) & 1:
                emit_pin = i
        head_after = self.head_mask & ~(1 << emit_pin) & 0xFF
        pop_now = emit_event and head_after == 0
        push_now = bool(enable) and bool(self.enable_d) and edges != 0 and (not q_full or pop_now)
        drop_now = bool(enable) and bool(self.enable_d) and edges != 0 and q_full and not pop_now
        cap_push = emit_event or emit_gap
        if emit_gap:
            cap_data = (1 << 31) | gaps_due
        else:
            delta = (h_ts - self.last_ts) % 65536
            cap_data = (emit_pin << 28) | (((h_dir >> emit_pin) & 1) << 27) | delta
        return dict(edges=edges, rising=rising, emit_event=emit_event,
                    emit_gap=emit_gap, pop_now=pop_now, push_now=push_now,
                    drop_now=drop_now, cap_push=cap_push, cap_data=cap_data,
                    gaps_due=gaps_due, head_after=head_after,
                    h_epoch=h_epoch, h_ts=h_ts)

    def step(self, enable, mon, ts, ts_wrap, c):
        self.enable_d = 1 if enable else 0
        self.prev = mon
        if (not enable) or (enable and not self._prev_enable_d):
            self.q = []
            self.head_mask = 0
            self.epoch = 0
            self.last_epoch = 0
            if enable and not self._prev_enable_d:
                self.last_ts = ts
            return
        if ts_wrap:
            self.epoch = (self.epoch + 1) % 32
        if c["push_now"]:
            was_empty = len(self.q) == 0
            self.q.append([self.epoch if not ts_wrap else (self.epoch - 1) % 32,
                           ts, c["edges"], c["rising"]])
            # epoch stored is the pre-increment epoch register value
            self.q[-1][0] = self._epoch_pre
            if was_empty:
                self.head_mask = c["edges"]
        if c["drop_now"]:
            self.overflow = 1
            pc = bin(c["edges"]).count("1")
            self.drops = 255 if self.drops > 255 - pc else self.drops + pc
        if c["emit_gap"]:
            self.last_epoch = (self.last_epoch + c["gaps_due"]) % 32
        elif c["emit_event"]:
            self.last_ts = c["h_ts"]
            self.last_epoch = c["h_epoch"]
            self.head_mask = c["head_after"]
            if c["pop_now"]:
                qcount = len(self.q)
                self.q.pop(0)
                if qcount > 1:
                    self.head_mask = self.q[0][2]
                elif c["push_now"]:
                    self.head_mask = c["edges"]

    def begin_cycle(self):
        self._prev_enable_d = self.enable_d
        self._epoch_pre = self.epoch


class SM:
    def __init__(self, cfg):
        self.cfg = cfg
        self.pc = 0
        self.x = 0
        self.y = 0
        self.isr = 0
        self.osr = 0
        self.isr_cnt = 0
        self.osr_cnt = 0
        self.delay_cnt = 0
        self.div_cnt = 0
        self.pin_out = 0
        self.pin_oe = 0
        self.tx_pop = 0
        self.rx_push = 0
        self.rx_data = 0
        self.irq_set = 0
        self.irq_clear = 0
        self.irq_index = 0
        self.stalled = 0
        self.cov = dict(opcodes=set(), delays=set(), execs=0, stalls=0)

    def step(self, enable, restart, instr, pin_in, tx_data, tx_empty,
             tx_full, rx_full, rx_empty, irq_in):
        cfg = self.cfg
        nxt = dict(tx_pop=0, rx_push=0, irq_set=0, irq_clear=0)
        if restart:
            self.pc = cfg["start"]
            self.x = self.y = self.isr = self.osr = 0
            self.isr_cnt = self.osr_cnt = 0
            self.delay_cnt = 0
            self.div_cnt = 0
            self.stalled = 0
            self.pin_oe = 0
            self.pin_out = 0
            self._apply(nxt)
            return
        if not enable:
            self.pin_oe = 0
            self.pin_out = 0
            self._apply(nxt)
            return
        period = cfg["clkdiv"] if cfg["clkdiv"] != 0 else 1
        tick = self.div_cnt == 0
        self.div_cnt = 0 if self.div_cnt + 1 >= period else self.div_cnt + 1
        if not tick:
            self._apply(nxt)
            return
        if self.delay_cnt != 0:
            self.delay_cnt -= 1
            self.stalled = 0
            self._apply(nxt)
            return
        opcode = (instr >> 13) & 7
        delay = (instr >> 8) & 0x1F
        oper = instr & 0xFF
        self.cov["opcodes"].add(opcode)
        self.cov["delays"].add(delay)
        self.cov["execs"] += 1
        self.stalled = 0
        pc_next = cfg["wrap_bottom"] if self.pc == cfg["wrap_top"] else (self.pc + 1) % 32
        new_pc = pc_next
        new_delay = delay
        shift_n = 32 if (oper & 0x1F) == 0 else oper & 0x1F
        out_mask = window_mask(cfg["out_base"], cfg["out_count"])
        set_mask = window_mask(cfg["set_base"], cfg["set_count"])

        def stall():
            nonlocal new_pc, new_delay
            new_pc = self.pc
            new_delay = 0
            self.stalled = 1
            self.cov["stalls"] += 1

        if opcode == 0:  # JMP
            cond = (oper >> 5) & 7
            take = [True, self.x == 0, self.x != 0, self.y == 0,
                    self.y != 0, self.x != self.y,
                    bool((pin_in >> cfg["jmp_pin"]) & 1),
                    self.osr_cnt != 0][cond]
            if cond == 2:
                self.x = (self.x - 1) & M32
            if cond == 4:
                self.y = (self.y - 1) & M32
            if take:
                new_pc = oper & 0x1F
        elif opcode == 1:  # WAIT
            src = (oper >> 5) & 3
            pol = (oper >> 7) & 1
            if src == 0:
                done = ((pin_in >> (oper & 7)) & 1) == pol
            elif src == 1:
                done = ((pin_in >> ((cfg["in_base"] + (oper & 7)) % 8)) & 1) == pol
            elif src == 2:
                done = ((irq_in >> (oper & 3)) & 1) == pol
            else:
                done = True
            if not done:
                stall()
            elif src == 2 and pol:
                nxt["irq_clear"] = 1
                self.irq_index = oper & 3
        elif opcode == 2:  # IN
            push_thresh = 32
            if cfg["autopush"] and self.isr_cnt + shift_n >= push_thresh and rx_full:
                stall()
            else:
                src = (oper >> 5) & 7
                shifted = [window_read(cfg["in_base"], pin_in), self.x, self.y,
                           0, self.isr, self.osr, 0, 0][src]
                if cfg["in_sr"]:
                    new_isr = ((self.isr >> shift_n) |
                               ((shifted << (32 - shift_n)) & M32)) & M32
                else:
                    mask = M32 if shift_n == 32 else (1 << shift_n) - 1
                    new_isr = ((self.isr << shift_n) & M32) | (shifted & mask)
                if cfg["autopush"] and self.isr_cnt + shift_n >= push_thresh:
                    nxt["rx_push"] = 1
                    self.rx_data = new_isr
                    self.isr = 0
                    self.isr_cnt = 0
                else:
                    self.isr = new_isr
                    self.isr_cnt = (self.isr_cnt + shift_n) % 64
        elif opcode == 3:  # OUT
            if cfg["autopull"] and self.osr_cnt == 0 and tx_empty:
                stall()
            elif cfg["autopull"] and self.osr_cnt == 0:
                nxt["tx_pop"] = 1
                self.osr = tx_data
                self.osr_cnt = 32
                new_pc = self.pc
                new_delay = 0
            else:
                out_value = self.osr if cfg["out_sr"] else (self.osr >> (32 - shift_n)) & M32
                dest = (oper >> 5) & 7
                mask = M32 if shift_n == 32 else (1 << shift_n) - 1
                if dest == 0:
                    self.pin_out = (self.pin_out & ~out_mask) | \
                        (window_place(cfg["out_base"], cfg["out_count"], out_value) & out_mask)
                elif dest == 1:
                    self.x = out_value & mask
                elif dest == 2:
                    self.y = out_value & mask
                elif dest == 3:
                    self.pin_oe = (self.pin_oe & ~out_mask) | \
                        (window_place(cfg["out_base"], cfg["out_count"], out_value) & out_mask)
                elif dest == 4:
                    new_pc = out_value & 0x1F
                elif dest == 6:
                    self.isr = out_value
                    self.isr_cnt = shift_n
                self.osr = (self.osr >> shift_n) if cfg["out_sr"] else (self.osr << shift_n) & M32
                self.osr_cnt = self.osr_cnt - shift_n if self.osr_cnt > shift_n else 0
        elif opcode == 4:  # PUSH/PULL
            if not (oper >> 7) & 1:  # PUSH
                if (oper >> 6) & 1 and self.isr_cnt < 32:
                    pass
                elif rx_full and (oper >> 5) & 1:
                    stall()
                elif not rx_full:
                    nxt["rx_push"] = 1
                    self.rx_data = self.isr
                    self.isr = 0
                    self.isr_cnt = 0
            else:  # PULL
                if (oper >> 6) & 1 and self.osr_cnt != 0:
                    pass
                elif tx_empty and (oper >> 5) & 1:
                    stall()
                elif not tx_empty:
                    nxt["tx_pop"] = 1
                    self.osr = tx_data
                    self.osr_cnt = 32
                else:
                    self.osr = self.x
                    self.osr_cnt = 32
        elif opcode == 5:  # MOV
            src = oper & 7
            status = (int(rx_full) << 3) | (int(rx_empty) << 2) | \
                     (int(tx_full) << 1) | int(tx_empty)
            mov_src = [window_read(cfg["in_base"], pin_in), self.x, self.y,
                       0, status, self.isr, self.osr, 0][src]
            op = (oper >> 3) & 3
            if op == 1:
                mov_src = (~mov_src) & M32
            elif op == 2:
                mov_src = bit_reverse(mov_src)
            dest = (oper >> 5) & 7
            if dest == 0:
                self.pin_out = (self.pin_out & ~out_mask) | \
                    (window_place(cfg["out_base"], cfg["out_count"], mov_src) & out_mask)
            elif dest == 1:
                self.x = mov_src
            elif dest == 2:
                self.y = mov_src
            elif dest == 3:
                self.pin_oe = (self.pin_oe & ~out_mask) | \
                    (window_place(cfg["out_base"], cfg["out_count"], mov_src) & out_mask)
            elif dest == 4:
                new_pc = mov_src & 0x1F
            elif dest == 6:
                self.isr = mov_src
                self.isr_cnt = 32
            elif dest == 7:
                self.osr = mov_src
                self.osr_cnt = 32
        elif opcode == 6:  # IRQ
            self.irq_index = oper & 3
            if (oper >> 7) & 1:
                nxt["irq_clear"] = 1
            else:
                nxt["irq_set"] = 1
                if (oper >> 6) & 1 and (irq_in >> (oper & 3)) & 1:
                    stall()
        elif opcode == 7:  # SET
            dest = (oper >> 5) & 7
            val = oper & 0x1F
            if dest == 0:
                self.pin_out = (self.pin_out & ~set_mask) | \
                    (window_place(cfg["set_base"], cfg["set_count"], val) & set_mask)
            elif dest == 1:
                self.x = val
            elif dest == 2:
                self.y = val
            elif dest == 4:
                self.pin_oe = (self.pin_oe & ~set_mask) | \
                    (window_place(cfg["set_base"], cfg["set_count"], val) & set_mask)
        self.pc = new_pc
        self.delay_cnt = new_delay
        self._apply(nxt)

    def _apply(self, nxt):
        self.tx_pop = nxt["tx_pop"]
        self.rx_push = nxt["rx_push"]
        self.irq_set = nxt["irq_set"]
        self.irq_clear = nxt["irq_clear"]


class Block:
    def __init__(self, imem, cfgs, capcfgs, tx_preload, ts0):
        self.imem = imem  # 64 words
        self.sms = [SM(cfgs[0]), SM(cfgs[1])]
        self.tx = [Fifo(), Fifo()]
        self.rx = [Fifo(), Fifo()]
        for i in range(2):
            for w in tx_preload[i]:
                self.tx[i].step(True, w, False)
        self.caps = [Capture(capcfgs[0][1], capcfgs[0][2]),
                     Capture(capcfgs[1][1], capcfgs[1][2])]
        self.cap_en = [capcfgs[0][0], capcfgs[1][0]]
        self.irq_flags = 0
        self.ts = ts0
        self.ext_s1 = self.ext_s2 = 0
        self.drv_d1 = self.drv_d2 = 0
        self.oe_d1 = self.oe_d2 = 0
        self.pin_trace = []
        self.cov = dict(fifo_full=[0, 0], fifo_empty_stall=0, queue_full=0,
                        drops=0, bank_switch=0)

    def pin_out_oe(self):
        oe = self.sms[0].pin_oe | self.sms[1].pin_oe
        out = (self.sms[0].pin_out & self.sms[0].pin_oe) | \
              (self.sms[1].pin_out & self.sms[1].pin_oe)
        return out & 0xFF, oe & 0xFF

    def step(self, ext, enables, restarts, cap_enables):
        self.snapshot_outputs()
        out, oe = self.pin_out_oe()
        pin_state = (out & oe) | (ext & ~oe & 0xFF)
        mon = self.drv_d2 | (self.ext_s2 & ~self.oe_d2 & 0xFF)
        ts_wrap = self.ts == 0xFFFF
        # capture combinational (uses current rx_full)
        ccomb = []
        for i in range(2):
            self.caps[i].begin_cycle()
            ccomb.append(self.caps[i].comb(cap_enables[i], mon, self.ts,
                                           self.rx[i].full))
        # SM steps (rx_full input includes cap_push)
        for i in range(2):
            sm = self.sms[i]
            instr = self.imem[(sm.cfg["bank"] << 5) | sm.pc]
            rx_full_in = self.rx[i].full or ccomb[i]["cap_push"]
            sm.step(enables[i], restarts[i], instr, pin_state,
                    self.tx[i].head, self.tx[i].empty, self.tx[i].full,
                    rx_full_in, self.rx[i].empty, self.irq_flags)
        # IRQ flag updates from registered SM outputs of previous cycle
        # (values now in sm.irq_set are this cycle's registered outputs;
        #  RTL updates flags from the outputs present during the cycle,
        #  so apply the ones captured before the SM step)
        # NOTE: handled by caller ordering below via prev snapshot.
        # FIFO steps
        for i in range(2):
            self.tx[i].step(False, 0, bool(self._prev_tx_pop[i]))
            push = bool(self._prev_rx_push[i]) or ccomb[i]["cap_push"]
            data = ccomb[i]["cap_data"] if ccomb[i]["cap_push"] else self._prev_rx_data[i]
            self.rx[i].step(push, data, False)
            if self.rx[i].full:
                self.cov["fifo_full"][i] += 1
            if ccomb[i]["drop_now"]:
                self.cov["drops"] += bin(ccomb[i]["edges"]).count("1")
            if len(self.caps[i].q) == 8:
                self.cov["queue_full"] += 1
        # capture steps
        for i in range(2):
            self.caps[i].step(cap_enables[i], mon, self.ts, ts_wrap, ccomb[i])
        # synchronizers and timestamp
        self.ext_s2 = self.ext_s1
        self.ext_s1 = ext
        self.drv_d2 = self.drv_d1
        self.drv_d1 = out & oe
        self.oe_d2 = self.oe_d1
        self.oe_d1 = oe
        self.ts = (self.ts + 1) % 65536
        # IRQ flags from this cycle's registered SM outputs take
        # effect next cycle in the RTL (flags update at the edge
        # from outputs present during the cycle); snapshot now.
        self._irq_next()

    def _irq_next(self):
        for i in range(2):
            if self._prev_irq_set[i]:
                self.irq_flags |= 1 << self._prev_irq_index[i]
        for i in range(2):
            if self._prev_irq_clear[i]:
                self.irq_flags &= ~(1 << self._prev_irq_index[i])

    def snapshot_outputs(self):
        self._prev_tx_pop = [self.sms[0].tx_pop, self.sms[1].tx_pop]
        self._prev_rx_push = [self.sms[0].rx_push, self.sms[1].rx_push]
        self._prev_rx_data = [self.sms[0].rx_data, self.sms[1].rx_data]
        self._prev_irq_set = [self.sms[0].irq_set, self.sms[1].irq_set]
        self._prev_irq_clear = [self.sms[0].irq_clear, self.sms[1].irq_clear]
        self._prev_irq_index = [self.sms[0].irq_index, self.sms[1].irq_index]
