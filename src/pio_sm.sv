// Programmable pin state machine, modelled on the RP2040 PIO concept.
// 16-bit instructions: opcode[15:13], delay[12:8], operand[7:0].
// Opcodes follow the RP2040 encoding: JMP 000, WAIT 001, IN 010, OUT 011,
// PUSH/PULL 100, MOV 101, IRQ 110, SET 111.
//
// Each state machine has X and Y scratch registers, an input shift register
// (ISR) feeding the RX FIFO, an output shift register (OSR) fed by the TX
// FIFO, a programmable clock divider, wrap addresses, pin windows for IN,
// OUT and SET, autopush/autopull with thresholds, and stall behaviour for
// blocking FIFO and WAIT operations.

module pio_sm (
    input  logic        clk,
    input  logic        rst_n,
    // host control
    input  logic        enable,
    input  logic        restart,
    input  logic [4:0]  start_addr,
    input  logic [15:0] clkdiv,
    input  logic [4:0]  wrap_top,
    input  logic [4:0]  wrap_bottom,
    input  logic [2:0]  out_base,
    input  logic [3:0]  out_count,
    input  logic [2:0]  set_base,
    input  logic [3:0]  set_count,
    input  logic [2:0]  in_base,
    input  logic [2:0]  jmp_pin,
    input  logic        autopull,
    input  logic        autopush,
    input  logic [5:0]  pull_thresh,
    input  logic [5:0]  push_thresh,
    input  logic        out_shift_right,
    input  logic        in_shift_right,
    // instruction memory
    output logic [4:0]  imem_addr,
    input  logic [15:0] imem_data,
    // pins
    input  logic [7:0]  pin_in,
    output logic  [7:0]  pin_out,
    output logic  [7:0]  pin_oe,
    // TX FIFO (host to SM)
    input  logic [31:0] tx_data,
    input  logic        tx_empty,
    input  logic        tx_full,
    output logic         tx_pop,
    // RX FIFO (SM to host)
    output logic  [31:0] rx_data,
    output logic         rx_push,
    input  logic        rx_full,
    input  logic        rx_empty,
    // IRQ flags
    input  logic [3:0]  irq_in,
    output logic         irq_set,
    output logic         irq_clear,
    output logic  [1:0]  irq_index,
    // status
    output logic [4:0]  pc_out,
    output logic        stalled
);
    logic [4:0]  pc;
    logic [15:0] instr_reg;
    logic [31:0] x_reg, y_reg;
    logic [31:0] isr, osr;
    logic [5:0]  isr_cnt, osr_cnt;
    logic [4:0]  delay_cnt;
    logic [15:0] div_cnt;
    logic        stall_r;

    assign pc_out = pc;
    assign stalled = stall_r;

    // Prefetch register: instr_reg holds the instruction at pc,
    // fetched during the previous cycle. Execution decodes
    // instr_reg while the fetch address for the next instruction
    // is computed from it, so the fetch path (condition, next-pc
    // select, instruction-memory mux, instr_reg) and the execute
    // path (decode, datapath, registers) no longer chain through
    // each other. One fetch per cycle, no bubble: a jump target
    // comes from instr_reg itself, and only the taken select
    // waits for a pin sampled this cycle. Instruction timing is
    // unchanged; each instruction still executes in one cycle.
    // A host write to the already-prefetched next instruction
    // takes effect one cycle later than a combinational fetch.
    logic [15:0] instr;
    assign instr = instr_reg;
    logic [2:0]  opcode;
    assign opcode = instr[15:13];
    logic [4:0]  delay;
    assign delay = instr[12:8];
    logic [7:0]  oper;
    assign oper = instr[7:0];

    // Clock divider tick.
    logic tick;
    assign tick = enable && (div_cnt == 16'd0);
    logic [15:0] div_period;
    assign div_period = (clkdiv == 16'd0) ? 16'd1 : clkdiv;

    // Pin window helpers.
    function [7:0] window_mask;
        input [2:0] base;
        input [3:0] count;
        integer i;
        begin
            window_mask = 8'b0;
            for (i = 0; i < 8; i = i + 1)
                if (i < count) window_mask[(base + i) % 8] = 1'b1;
        end
    endfunction

    function [7:0] window_place;
        input [2:0] base;
        input [3:0] count;
        input [31:0] value;
        integer i;
        begin
            window_place = 8'b0;
            for (i = 0; i < 8; i = i + 1)
                if (i < count) window_place[(base + i) % 8] = value[i];
        end
    endfunction

    function [31:0] window_read;
        input [2:0] base;
        input [7:0] pins;
        integer i;
        begin
            window_read = 32'b0;
            for (i = 0; i < 8; i = i + 1)
                window_read[i] = pins[(base + i) % 8];
        end
    endfunction

    function [31:0] bit_reverse;
        input [31:0] v;
        integer i;
        begin
            for (i = 0; i < 32; i = i + 1) bit_reverse[i] = v[31 - i];
        end
    endfunction

    logic [7:0] out_mask;
    assign out_mask = window_mask(out_base, out_count);
    logic [7:0] set_mask;
    assign set_mask = window_mask(set_base, set_count);

    // Shift counts: operand 0 means 32.
    logic [5:0] shift_n;
    assign shift_n = (oper[4:0] == 5'd0) ? 6'd32 : {1'b0, oper[4:0]};

    // OUT value extraction.
    logic [31:0] out_value;
    always_comb begin
        if (out_shift_right)
            out_value = osr >> 0; // low bits used by caller via mask of count
        else
            out_value = osr >> (6'd32 - shift_n);
    end

    // MOV source value.
    logic [31:0] mov_src;
    always_comb begin
        case (oper[2:0])
            3'd0: mov_src = window_read(in_base, pin_in);
            3'd1: mov_src = x_reg;
            3'd2: mov_src = y_reg;
            3'd3: mov_src = 32'b0;
            3'd4: mov_src = {28'b0, rx_full, rx_empty, tx_full, tx_empty};
            3'd5: mov_src = isr;
            3'd6: mov_src = osr;
            default: mov_src = 32'b0;
        endcase
        case (oper[4:3])
            2'd1: mov_src = ~mov_src;
            2'd2: mov_src = bit_reverse(mov_src);
            default: mov_src = mov_src;
        endcase
    end

    // JMP condition.
    logic jmp_take;
    always_comb begin
        case (oper[7:5])
            3'd0: jmp_take = 1'b1;
            3'd1: jmp_take = (x_reg == 32'b0);
            3'd2: jmp_take = (x_reg != 32'b0);
            3'd3: jmp_take = (y_reg == 32'b0);
            3'd4: jmp_take = (y_reg != 32'b0);
            3'd5: jmp_take = (x_reg != y_reg);
            3'd6: jmp_take = pin_in[jmp_pin];
            3'd7: jmp_take = (osr_cnt != 6'd0);
            default: jmp_take = 1'b0;
        endcase
    end

    // WAIT condition.
    logic wait_done;
    always_comb begin
        case (oper[6:5])
            2'd0: wait_done = (pin_in[oper[2:0]] == oper[7]);
            2'd1: wait_done = (pin_in[(in_base + oper[2:0]) % 8] == oper[7]);
            2'd2: wait_done = (irq_in[oper[1:0]] == oper[7]);
            default: wait_done = 1'b1;
        endcase
    end

    logic [4:0] pc_next_wrap;
    assign pc_next_wrap = (pc == wrap_top) ? wrap_bottom : (pc + 5'd1);

    // Next-pc computation for the fetch address. Mirrors the
    // pc assignments in the execute block below: a stalling
    // instruction refetches itself, a taken jump fetches its
    // target, OUT/MOV to PC fetch the loaded address, and
    // everything else fetches the wrap successor.
    logic stall_next;
    always_comb begin
        case (opcode)
            3'b001: stall_next = !wait_done;
            3'b011: stall_next = autopull && osr_cnt == 6'd0;
            3'b010: stall_next = autopush &&
                        (isr_cnt + shift_n >= push_thresh) && rx_full;
            3'b100: stall_next = oper[7] ? (tx_empty && oper[5] &&
                           !(oper[6] && osr_cnt != 6'd0))
                        : (rx_full && oper[5]);
            3'b110: stall_next = !oper[7] && oper[6] && irq_in[oper[1:0]];
            default: stall_next = 1'b0;
        endcase
    end

    logic [4:0] pc_next_exec;
    always_comb begin
        if (stall_next)
            pc_next_exec = pc;
        else if (opcode == 3'b000 && jmp_take)
            pc_next_exec = oper[4:0];
        else if (opcode == 3'b011 && oper[7:5] == 3'd4)
            pc_next_exec = out_value[4:0];
        else if (opcode == 3'b101 && oper[7:5] == 3'd4)
            pc_next_exec = mov_src[4:0];
        else
            pc_next_exec = pc_next_wrap;
    end

    assign imem_addr = restart ? start_addr
                     : ((tick && delay_cnt == 5'd0) ? pc_next_exec : pc);

    integer k;
    logic [31:0] shifted;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            pc <= 5'd0;
            instr_reg <= 16'b0;
            x_reg <= 32'b0; y_reg <= 32'b0;
            isr <= 32'b0; osr <= 32'b0;
            isr_cnt <= 6'd0; osr_cnt <= 6'd0;
            delay_cnt <= 5'd0;
            div_cnt <= 16'd0;
            pin_out <= 8'b0; pin_oe <= 8'b0;
            tx_pop <= 1'b0; rx_push <= 1'b0; rx_data <= 32'b0;
            irq_set <= 1'b0; irq_clear <= 1'b0; irq_index <= 2'b0;
            stall_r <= 1'b0;
        end else begin
            tx_pop <= 1'b0;
            rx_push <= 1'b0;
            irq_set <= 1'b0;
            irq_clear <= 1'b0;

            if (restart) begin
                pc <= start_addr;
                instr_reg <= imem_data;
                x_reg <= 32'b0; y_reg <= 32'b0;
                isr <= 32'b0; osr <= 32'b0;
                isr_cnt <= 6'd0; osr_cnt <= 6'd0;
                delay_cnt <= 5'd0;
                div_cnt <= 16'd0;
                stall_r <= 1'b0;
                pin_oe  <= 8'b0;
                pin_out <= 8'b0;
            end else if (!enable) begin
                // A stopped state machine releases its pins, so a
                // program that ran earlier cannot mask the inputs of
                // the next one through the combined pin state. The
                // prefetch register tracks imem[pc] while stopped,
                // so a host rewrite during the stop is honoured.
                instr_reg <= imem_data;
                pin_oe  <= 8'b0;
                pin_out <= 8'b0;
            end else if (enable) begin
                if (div_cnt + 16'd1 >= div_period)
                    div_cnt <= 16'd0;
                else
                    div_cnt <= div_cnt + 16'd1;

                if (tick) begin
                    instr_reg <= imem_data;
                    if (delay_cnt != 5'd0) begin
                        delay_cnt <= delay_cnt - 5'd1;
                        stall_r <= 1'b0;
                    end else begin
                        // Default: advance unless stalled or jumping.
                        stall_r <= 1'b0;
                        pc <= pc_next_wrap;
                        delay_cnt <= delay;

                        case (opcode)
                            // JMP
                            3'b000: begin
                                if (oper[7:5] == 3'd2) x_reg <= x_reg - 32'd1;
                                if (oper[7:5] == 3'd4) y_reg <= y_reg - 32'd1;
                                if (jmp_take) pc <= oper[4:0];
                            end
                            // WAIT
                            3'b001: begin
                                if (!wait_done) begin
                                    pc <= pc;
                                    delay_cnt <= 5'd0;
                                    stall_r <= 1'b1;
                                end else if (oper[6:5] == 2'd2 && oper[7]) begin
                                    irq_clear <= 1'b1;
                                    irq_index <= oper[1:0];
                                end
                            end
                            // IN
                            3'b010: begin
                                if (autopush && (isr_cnt + shift_n >= push_thresh) && rx_full) begin
                                    pc <= pc;
                                    delay_cnt <= 5'd0;
                                    stall_r <= 1'b1;
                                end else begin
                                    case (oper[7:5])
                                        3'd0: shifted = window_read(in_base, pin_in);
                                        3'd1: shifted = x_reg;
                                        3'd2: shifted = y_reg;
                                        3'd3: shifted = 32'b0;
                                        3'd4: shifted = isr;
                                        3'd5: shifted = osr;
                                        default: shifted = 32'b0;
                                    endcase
                                    if (in_shift_right) begin
                                        isr <= (isr >> shift_n) | (shifted << (6'd32 - shift_n));
                                    end else begin
                                        isr <= (isr << shift_n) | (shifted & ((shift_n == 6'd32) ? 32'hFFFFFFFF : ((32'd1 << shift_n) - 32'd1)));
                                    end
                                    if (autopush && (isr_cnt + shift_n >= push_thresh)) begin
                                        rx_push <= 1'b1;
                                        if (in_shift_right)
                                            rx_data <= (isr >> shift_n) | (shifted << (6'd32 - shift_n));
                                        else
                                            rx_data <= (isr << shift_n) | (shifted & ((shift_n == 6'd32) ? 32'hFFFFFFFF : ((32'd1 << shift_n) - 32'd1)));
                                        isr <= 32'b0;
                                        isr_cnt <= 6'd0;
                                    end else begin
                                        isr_cnt <= isr_cnt + shift_n;
                                    end
                                end
                            end
                            // OUT
                            3'b011: begin
                                if (autopull && osr_cnt == 6'd0 && tx_empty) begin
                                    pc <= pc;
                                    delay_cnt <= 5'd0;
                                    stall_r <= 1'b1;
                                end else begin
                                    if (autopull && osr_cnt == 6'd0) begin
                                        tx_pop <= 1'b1;
                                        osr <= tx_data;
                                        osr_cnt <= 6'd32;
                                        // execute OUT against fresh data next tick
                                        pc <= pc;
                                        delay_cnt <= 5'd0;
                                    end else begin
                                        case (oper[7:5])
                                            3'd0: pin_out <= (pin_out & ~out_mask) | (window_place(out_base, out_count, out_value) & out_mask);
                                            3'd1: x_reg <= out_value & ((shift_n == 6'd32) ? 32'hFFFFFFFF : ((32'd1 << shift_n) - 32'd1));
                                            3'd2: y_reg <= out_value & ((shift_n == 6'd32) ? 32'hFFFFFFFF : ((32'd1 << shift_n) - 32'd1));
                                            3'd3: pin_oe <= (pin_oe & ~out_mask) | (window_place(out_base, out_count, out_value) & out_mask);
                                            3'd4: pc <= out_value[4:0];
                                            3'd5: begin end // EXEC not implemented
                                            3'd6: begin isr <= out_value; isr_cnt <= shift_n; end
                                            default: begin end
                                        endcase
                                        if (out_shift_right)
                                            osr <= osr >> shift_n;
                                        else
                                            osr <= osr << shift_n;
                                        osr_cnt <= (osr_cnt > shift_n) ? (osr_cnt - shift_n) : 6'd0;
                                    end
                                end
                            end
                            // PUSH / PULL
                            3'b100: begin
                                if (!oper[7]) begin // PUSH
                                    if (oper[6] && isr_cnt < push_thresh) begin
                                        // iffull and not full: no operation
                                    end else if (rx_full && oper[5]) begin
                                        pc <= pc;
                                        delay_cnt <= 5'd0;
                                        stall_r <= 1'b1;
                                    end else if (!rx_full) begin
                                        rx_push <= 1'b1;
                                        rx_data <= isr;
                                        isr <= 32'b0;
                                        isr_cnt <= 6'd0;
                                    end
                                end else begin // PULL
                                    if (oper[6] && osr_cnt != 6'd0) begin
                                        // ifempty and not empty: no operation
                                    end else if (tx_empty && oper[5]) begin
                                        pc <= pc;
                                        delay_cnt <= 5'd0;
                                        stall_r <= 1'b1;
                                    end else if (!tx_empty) begin
                                        tx_pop <= 1'b1;
                                        osr <= tx_data;
                                        osr_cnt <= 6'd32;
                                    end else begin
                                        osr <= x_reg;
                                        osr_cnt <= 6'd32;
                                    end
                                end
                            end
                            // MOV
                            3'b101: begin
                                case (oper[7:5])
                                    3'd0: pin_out <= (pin_out & ~out_mask) | (window_place(out_base, out_count, mov_src) & out_mask);
                                    3'd1: x_reg <= mov_src;
                                    3'd2: y_reg <= mov_src;
                                    3'd3: pin_oe <= (pin_oe & ~out_mask) | (window_place(out_base, out_count, mov_src) & out_mask);
                                    3'd4: pc <= mov_src[4:0];
                                    3'd5: begin end // EXEC not implemented
                                    3'd6: begin isr <= mov_src; isr_cnt <= 6'd32; end
                                    3'd7: begin osr <= mov_src; osr_cnt <= 6'd32; end
                                    default: begin end
                                endcase
                            end
                            // IRQ
                            3'b110: begin
                                irq_index <= oper[1:0];
                                if (oper[7]) begin
                                    irq_clear <= 1'b1;
                                end else begin
                                    irq_set <= 1'b1;
                                    if (oper[6] && irq_in[oper[1:0]]) begin
                                        pc <= pc;
                                        delay_cnt <= 5'd0;
                                        stall_r <= 1'b1;
                                    end
                                end
                            end
                            // SET
                            3'b111: begin
                                case (oper[7:5])
                                    3'd0: pin_out <= (pin_out & ~set_mask) | (window_place(set_base, set_count, {27'b0, oper[4:0]}) & set_mask);
                                    3'd1: x_reg <= {27'b0, oper[4:0]};
                                    3'd2: y_reg <= {27'b0, oper[4:0]};
                                    3'd4: pin_oe <= (pin_oe & ~set_mask) | (window_place(set_base, set_count, {27'b0, oper[4:0]}) & set_mask);
                                    default: begin end
                                endcase
                            end
                            default: begin end
                        endcase
                    end
                end
            end else begin
                stall_r <= 1'b0;
            end
        end
    end
endmodule
