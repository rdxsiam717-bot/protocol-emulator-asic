// Programmable pin engine block: shared 32x16 instruction memory, two state
// machines, per-SM TX/RX FIFOs, four IRQ flags and pin combining.
// Host register interface is byte-wide with a simple write strobe; the top
// level maps UART commands onto it.
//
// Host registers (addr):
//   0x00 IMEM_ADDR   write: set instruction write pointer
//   0x01 IMEM_DATA_L write: low byte of instruction (latched)
//   0x02 IMEM_DATA_H write: high byte, commits instruction, pointer++
//   0x03 SM_SELECT   write: 0 or 1, selects SM for config and FIFO access
//   0x04 SM_CTRL     write: bit0 enable, bit1 restart pulse, bit2 fifo flush
//   0x05 CLKDIV_L    write: clock divider low byte
//   0x06 CLKDIV_H    write: clock divider high byte
//   0x07 WRAP        write: bits[4:0] wrap_bottom, bits[7:5] wrap_top high bits
//   0x08 WRAP_TOP    write: bits[4:0] wrap_top
//   0x09 PIN_CFG     write: bits[2:0] out_base, bits[6:3] out_count
//   0x0A SET_CFG     write: bits[2:0] set_base, bits[6:3] set_count
//   0x0B IN_CFG      write: bits[2:0] in_base, bits[5:3] jmp_pin
//   0x0C SHIFT_CFG   write: bit0 autopull, bit1 autopush, bit2 out_shift_right,
//                           bit3 in_shift_right
//   0x0D THRESH      write: bits[5:0] pull threshold (push threshold = 32)
//   0x0E FIFO_DATA   write: push byte into selected SM TX FIFO staging;
//                    read: pop byte from selected SM RX FIFO staging
//   0x0F FIFO_CTRL   write: bit0 commit staged TX word, bit1 load RX word
//   0x10 IRQ_FLAGS   read: flags; write: clear mask
//   0x11 STATUS      read: selected SM status (bit0 stalled, bit1 tx_empty,
//                           bit2 tx_full, bit3 rx_empty, bit4 rx_full,
//                           bits[7:5] pc low bits)
//   0x12 PC          read: selected SM program counter
//   0x14 START_ADDR  write: program counter loaded on restart
//   0x15 BANK        write: bit0 instruction-memory bank for selected SM
//                    (64-word memory = two 32-word banks; jump targets and
//                    wrap stay 5-bit within the selected bank)
//   0x16 CAPTURE_CFG write: bit0 capture enable, bit1 reset timestamp
//                    counter, bit2 clear overflow and drop count,
//                    bits[4:3] polarity (00 both, 01 rising, 10 falling)
//                    read: bit0 enable, bit1 overflow (sticky)
//   0x17 CAPTURE_MASK write: pins monitored by capture (1 = monitored)
//   0x18 CAPTURE_DROPS read: dropped-event count (saturates at 255)
// Edge capture (capture_unit.sv): records are [31]=gap flag,
// [30:28]=pin, [27]=direction (1=rising), [15:0]=delta cycles since
// the previous event; gap records mark one full 16-bit counter wrap
// (65,536 cycles). Timestamps latch at edge detection. External pins
// pass a 2-flop synchronizer; core-driven pins pass a matching 2-cycle
// delay, so every pin carries the same 2-cycle capture latency and
// relative timing between pins is exact.

module pio_block (
    input  logic        clk,
    input  logic        rst_n,
    // host register interface
    input  logic [4:0]  h_addr,
    input  logic [7:0]  h_wdata,
    input  logic        h_write,
    output logic  [7:0]  h_rdata,
    // pins
    input  logic [7:0]  pin_in_ext,
    output logic [7:0]  pin_out,
    output logic [7:0]  pin_oe
);
    // Instruction memory: 64 words in two 32-word banks.
    logic [15:0] imem [0:63];
    logic [5:0]  imem_ptr;
    logic [7:0]  imem_lo;

    logic        sm_sel;
    logic [3:0]  irq_flags;

    // Per-SM configuration.
    logic        sm_enable [0:1];
    logic        sm_restart [0:1];
    logic [15:0] sm_clkdiv [0:1];
    logic [4:0]  sm_wrap_top [0:1];
    logic [4:0]  sm_start_addr [0:1];
    logic [4:0]  sm_wrap_bottom [0:1];
    logic [2:0]  sm_out_base [0:1];
    logic [3:0]  sm_out_count [0:1];
    logic [2:0]  sm_set_base [0:1];
    logic [3:0]  sm_set_count [0:1];
    logic [2:0]  sm_in_base [0:1];
    logic [2:0]  sm_jmp_pin [0:1];
    logic        sm_autopull [0:1];
    logic        sm_autopush [0:1];
    logic        sm_out_sr [0:1];
    logic        sm_in_sr [0:1];
    logic [5:0]  sm_pull_thresh [0:1];
    logic        sm_bank [0:1];
    logic        cap_enable [0:1];
    logic [7:0]  cap_mask [0:1];
    logic [1:0]  cap_polarity [0:1];
    logic        cap_clear [0:1];
    logic        cap_ctr_reset;
    logic        cap_overflow [0:1];
    logic [7:0]  cap_drops [0:1];

    // FIFO staging registers for byte-wide host access.
    logic [31:0] tx_stage;
    logic [1:0]  tx_stage_cnt;
    logic [31:0] rx_stage;
    logic [1:0]  rx_stage_cnt;

    logic [4:0]  imem_addr0, imem_addr1;
    logic [15:0] imem_data0;
    assign imem_data0 = imem[{sm_bank[0], imem_addr0}];
    logic [15:0] imem_data1;
    assign imem_data1 = imem[{sm_bank[1], imem_addr1}];

    logic [7:0] sm_pin_out [0:1];
    logic [7:0] sm_pin_oe [0:1];
    logic [4:0] sm_pc [0:1];
    logic       sm_stalled [0:1];

    // Resolved pin state: driven value where enabled, external input else.
    assign pin_oe  = sm_pin_oe[0] | sm_pin_oe[1];
    assign pin_out = (sm_pin_out[0] & sm_pin_oe[0]) | (sm_pin_out[1] & sm_pin_oe[1]);
    logic [7:0] pin_state;
    assign pin_state = (pin_out & pin_oe) | (pin_in_ext & ~pin_oe);

    // FIFOs.
    logic [31:0] tx_pop_data [0:1];
    logic        tx_empty [0:1];
    logic        tx_full [0:1];
    logic [2:0]  tx_count [0:1];
    logic [31:0] rx_pop_data [0:1];
    logic        rx_empty [0:1];
    logic        rx_full [0:1];
    logic [2:0]  rx_count [0:1];

    logic        sm_tx_pop [0:1];
    logic        sm_rx_push [0:1];
    logic [31:0] sm_rx_data [0:1];
    logic        sm_irq_set [0:1];
    logic        sm_irq_clear [0:1];
    logic [1:0]  sm_irq_index [0:1];

    logic fifo_flush [0:1];
    logic host_tx_push;
    logic host_rx_pop;

    fifo_sync tx_fifo0 (.clk(clk), .rst_n(rst_n), .flush(fifo_flush[0]),
        .push(host_tx_push && !sm_sel), .push_data(tx_stage),
        .pop(sm_tx_pop[0]), .pop_data(tx_pop_data[0]),
        .empty(tx_empty[0]), .full(tx_full[0]), .count(tx_count[0]));
    fifo_sync tx_fifo1 (.clk(clk), .rst_n(rst_n), .flush(fifo_flush[1]),
        .push(host_tx_push && sm_sel), .push_data(tx_stage),
        .pop(sm_tx_pop[1]), .pop_data(tx_pop_data[1]),
        .empty(tx_empty[1]), .full(tx_full[1]), .count(tx_count[1]));
    // Timestamped edge capture: 16-bit free-running counter, 2-flop
    // synchronizer for external pins, matching 2-cycle delay for
    // core-driven pins so all pins share one capture latency.
    logic [15:0] ts_counter;
    logic        ts_wrap;
    assign ts_wrap = (ts_counter == 16'hFFFF);
    logic [7:0] ext_s1, ext_s2, drv_d1, drv_d2, oe_d1, oe_d2;
    logic [7:0] mon_pins;
    assign mon_pins = drv_d2 | (ext_s2 & ~oe_d2);
    logic        cap_push [0:1];
    logic [31:0] cap_data [0:1];

    capture_unit cap0 (
        .clk(clk), .rst_n(rst_n), .enable(cap_enable[0]),
        .mask(cap_mask[0]), .polarity(cap_polarity[0]),
        .clear_stats(cap_clear[0]), .ctr_reset(cap_ctr_reset), .mon(mon_pins),
        .ts(ts_counter), .ts_wrap(ts_wrap),
        .rx_full(rx_full[0]),
        .cap_push(cap_push[0]), .cap_data(cap_data[0]),
        .overflow(cap_overflow[0]), .drop_count(cap_drops[0])
    );
    capture_unit cap1 (
        .clk(clk), .rst_n(rst_n), .enable(cap_enable[1]),
        .mask(cap_mask[1]), .polarity(cap_polarity[1]),
        .clear_stats(cap_clear[1]), .ctr_reset(cap_ctr_reset), .mon(mon_pins),
        .ts(ts_counter), .ts_wrap(ts_wrap),
        .rx_full(rx_full[1]),
        .cap_push(cap_push[1]), .cap_data(cap_data[1]),
        .overflow(cap_overflow[1]), .drop_count(cap_drops[1])
    );

    fifo_sync rx_fifo0 (.clk(clk), .rst_n(rst_n), .flush(fifo_flush[0]),
        .push(sm_rx_push[0] || cap_push[0]),
        .push_data(cap_push[0] ? cap_data[0] : sm_rx_data[0]),
        .pop(host_rx_pop && !sm_sel), .pop_data(rx_pop_data[0]),
        .empty(rx_empty[0]), .full(rx_full[0]), .count(rx_count[0]));
    fifo_sync rx_fifo1 (.clk(clk), .rst_n(rst_n), .flush(fifo_flush[1]),
        .push(sm_rx_push[1] || cap_push[1]),
        .push_data(cap_push[1] ? cap_data[1] : sm_rx_data[1]),
        .pop(host_rx_pop && sm_sel), .pop_data(rx_pop_data[1]),
        .empty(rx_empty[1]), .full(rx_full[1]), .count(rx_count[1]));

    pio_sm sm0 (
        .clk(clk), .rst_n(rst_n),
        .enable(sm_enable[0]), .restart(sm_restart[0]), .start_addr(sm_start_addr[0]),
        .clkdiv(sm_clkdiv[0]),
        .wrap_top(sm_wrap_top[0]), .wrap_bottom(sm_wrap_bottom[0]),
        .out_base(sm_out_base[0]), .out_count(sm_out_count[0]),
        .set_base(sm_set_base[0]), .set_count(sm_set_count[0]),
        .in_base(sm_in_base[0]), .jmp_pin(sm_jmp_pin[0]),
        .autopull(sm_autopull[0]), .autopush(sm_autopush[0]),
        .pull_thresh(sm_pull_thresh[0]), .push_thresh(6'd32),
        .out_shift_right(sm_out_sr[0]), .in_shift_right(sm_in_sr[0]),
        .imem_addr(imem_addr0), .imem_data(imem_data0),
        .pin_in(pin_state), .pin_out(sm_pin_out[0]), .pin_oe(sm_pin_oe[0]),
        .tx_data(tx_pop_data[0]), .tx_empty(tx_empty[0]), .tx_full(tx_full[0]),
        .tx_pop(sm_tx_pop[0]),
        .rx_data(sm_rx_data[0]), .rx_push(sm_rx_push[0]),
        .rx_full(rx_full[0] || cap_push[0]), .rx_empty(rx_empty[0]),
        .irq_in(irq_flags), .irq_set(sm_irq_set[0]), .irq_clear(sm_irq_clear[0]),
        .irq_index(sm_irq_index[0]),
        .pc_out(sm_pc[0]), .stalled(sm_stalled[0])
    );

    pio_sm sm1 (
        .clk(clk), .rst_n(rst_n),
        .enable(sm_enable[1]), .restart(sm_restart[1]), .start_addr(sm_start_addr[1]),
        .clkdiv(sm_clkdiv[1]),
        .wrap_top(sm_wrap_top[1]), .wrap_bottom(sm_wrap_bottom[1]),
        .out_base(sm_out_base[1]), .out_count(sm_out_count[1]),
        .set_base(sm_set_base[1]), .set_count(sm_set_count[1]),
        .in_base(sm_in_base[1]), .jmp_pin(sm_jmp_pin[1]),
        .autopull(sm_autopull[1]), .autopush(sm_autopush[1]),
        .pull_thresh(sm_pull_thresh[1]), .push_thresh(6'd32),
        .out_shift_right(sm_out_sr[1]), .in_shift_right(sm_in_sr[1]),
        .imem_addr(imem_addr1), .imem_data(imem_data1),
        .pin_in(pin_state), .pin_out(sm_pin_out[1]), .pin_oe(sm_pin_oe[1]),
        .tx_data(tx_pop_data[1]), .tx_empty(tx_empty[1]), .tx_full(tx_full[1]),
        .tx_pop(sm_tx_pop[1]),
        .rx_data(sm_rx_data[1]), .rx_push(sm_rx_push[1]),
        .rx_full(rx_full[1] || cap_push[1]), .rx_empty(rx_empty[1]),
        .irq_in(irq_flags), .irq_set(sm_irq_set[1]), .irq_clear(sm_irq_clear[1]),
        .irq_index(sm_irq_index[1]),
        .pc_out(sm_pc[1]), .stalled(sm_stalled[1])
    );

    integer i;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            imem_ptr <= 6'd0;
            ts_counter <= 16'd0;
            ext_s1 <= 8'd0; ext_s2 <= 8'd0;
            drv_d1 <= 8'd0; drv_d2 <= 8'd0;
            oe_d1 <= 8'd0; oe_d2 <= 8'd0;
            imem_lo <= 8'd0;
            sm_sel <= 1'b0;
            irq_flags <= 4'b0;
            tx_stage <= 32'b0; tx_stage_cnt <= 2'd0;
            rx_stage <= 32'b0; rx_stage_cnt <= 2'd0;
            host_tx_push <= 1'b0; host_rx_pop <= 1'b0;
            for (i = 0; i < 2; i = i + 1) begin
                sm_enable[i] <= 1'b0;
                sm_restart[i] <= 1'b0;
                sm_clkdiv[i] <= 16'd1;
                sm_wrap_top[i] <= 5'd31;
                sm_start_addr[i] <= 5'd0;
                sm_wrap_bottom[i] <= 5'd0;
                sm_out_base[i] <= 3'd0;
                sm_out_count[i] <= 4'd1;
                sm_set_base[i] <= 3'd0;
                sm_set_count[i] <= 4'd1;
                sm_in_base[i] <= 3'd0;
                sm_jmp_pin[i] <= 3'd0;
                sm_autopull[i] <= 1'b0;
                sm_autopush[i] <= 1'b0;
                sm_out_sr[i] <= 1'b1;
                sm_in_sr[i] <= 1'b0;
                sm_pull_thresh[i] <= 6'd32;
                sm_bank[i] <= 1'b0;
                cap_enable[i] <= 1'b0;
                cap_mask[i] <= 8'hFF;
                cap_polarity[i] <= 2'b00;
                cap_clear[i] <= 1'b0;
                fifo_flush[i] <= 1'b0;
            end
        end else begin
            host_tx_push <= 1'b0;
            host_rx_pop <= 1'b0;
            ts_counter <= ts_counter + 16'd1;
            ext_s1 <= pin_in_ext; ext_s2 <= ext_s1;
            drv_d1 <= pin_out & pin_oe; drv_d2 <= drv_d1;
            oe_d1 <= pin_oe; oe_d2 <= oe_d1;
            cap_clear[0] <= 1'b0;
            cap_ctr_reset <= 1'b0;
            cap_clear[1] <= 1'b0;
            sm_restart[0] <= 1'b0;
            sm_restart[1] <= 1'b0;
            fifo_flush[0] <= 1'b0;
            fifo_flush[1] <= 1'b0;

            // IRQ flag updates from state machines.
            if (sm_irq_set[0]) irq_flags[sm_irq_index[0]] <= 1'b1;
            if (sm_irq_set[1]) irq_flags[sm_irq_index[1]] <= 1'b1;
            if (sm_irq_clear[0]) irq_flags[sm_irq_index[0]] <= 1'b0;
            if (sm_irq_clear[1]) irq_flags[sm_irq_index[1]] <= 1'b0;

            if (h_write) begin
                case (h_addr)
                    5'h00: imem_ptr <= h_wdata[5:0];
                    5'h01: imem_lo <= h_wdata;
                    5'h02: begin
                        imem[imem_ptr] <= {h_wdata, imem_lo};
                        imem_ptr <= imem_ptr + 6'd1;
                    end
                    5'h03: sm_sel <= h_wdata[0];
                    5'h04: begin
                        sm_enable[sm_sel] <= h_wdata[0];
                        if (h_wdata[1]) sm_restart[sm_sel] <= 1'b1;
                        if (h_wdata[2]) fifo_flush[sm_sel] <= 1'b1;
                    end
                    5'h05: sm_clkdiv[sm_sel][7:0] <= h_wdata;
                    5'h06: sm_clkdiv[sm_sel][15:8] <= h_wdata;
                    5'h07: sm_wrap_bottom[sm_sel] <= h_wdata[4:0];
                    5'h08: sm_wrap_top[sm_sel] <= h_wdata[4:0];
                    5'h09: begin
                        sm_out_base[sm_sel] <= h_wdata[2:0];
                        sm_out_count[sm_sel] <= h_wdata[6:3];
                    end
                    5'h0A: begin
                        sm_set_base[sm_sel] <= h_wdata[2:0];
                        sm_set_count[sm_sel] <= h_wdata[6:3];
                    end
                    5'h0B: begin
                        sm_in_base[sm_sel] <= h_wdata[2:0];
                        sm_jmp_pin[sm_sel] <= h_wdata[5:3];
                    end
                    5'h0C: begin
                        sm_autopull[sm_sel] <= h_wdata[0];
                        sm_autopush[sm_sel] <= h_wdata[1];
                        sm_out_sr[sm_sel] <= h_wdata[2];
                        sm_in_sr[sm_sel] <= h_wdata[3];
                    end
                    5'h0D: sm_pull_thresh[sm_sel] <= h_wdata[5:0];
                    5'h0E: begin
                        case (tx_stage_cnt)
                            2'd0: tx_stage[7:0] <= h_wdata;
                            2'd1: tx_stage[15:8] <= h_wdata;
                            2'd2: tx_stage[23:16] <= h_wdata;
                            2'd3: tx_stage[31:24] <= h_wdata;
                        endcase
                        tx_stage_cnt <= tx_stage_cnt + 2'd1;
                    end
                    5'h0F: begin
                        if (h_wdata[0]) begin
                            host_tx_push <= 1'b1;
                            tx_stage_cnt <= 2'd0;
                        end
                        if (h_wdata[1]) begin
                            rx_stage <= rx_pop_data[sm_sel];
                            host_rx_pop <= 1'b1;
                            rx_stage_cnt <= 2'd0;
                        end
                    end
                    5'h10: irq_flags <= irq_flags & ~h_wdata[3:0];
                    5'h14: sm_start_addr[sm_sel] <= h_wdata[4:0];
                    5'h15: sm_bank[sm_sel] <= h_wdata[0];
                    5'h16: begin
                        cap_enable[sm_sel] <= h_wdata[0];
                        cap_polarity[sm_sel] <= h_wdata[4:3];
                        if (h_wdata[1]) begin
                            ts_counter <= 16'd0;
                            cap_ctr_reset <= 1'b1;
                        end
                        if (h_wdata[2]) cap_clear[sm_sel] <= 1'b1;
                    end
                    5'h17: cap_mask[sm_sel] <= h_wdata;
                    default: begin end
                endcase
            end

            // RX staging byte readout advances on FIFO_DATA reads, handled
            // by the top level through h_addr reads; stage counter moves
            // when the top level pulses a read of address 0x0E. The top
            // level uses h_write=0 with h_addr=0x0E and a separate read
            // strobe encoded as h_addr 0x13.
            if (h_addr == 5'h13 && h_write) begin
                rx_stage_cnt <= rx_stage_cnt + 2'd1;
            end
        end
    end

    always_comb begin
        case (h_addr)
            5'h0E: begin
                case (rx_stage_cnt)
                    2'd0: h_rdata = rx_stage[7:0];
                    2'd1: h_rdata = rx_stage[15:8];
                    2'd2: h_rdata = rx_stage[23:16];
                    2'd3: h_rdata = rx_stage[31:24];
                endcase
            end
            5'h10: h_rdata = {4'b0, irq_flags};
            5'h11: h_rdata = {sm_pc[sm_sel][2:0], rx_full[sm_sel], rx_empty[sm_sel],
                              tx_full[sm_sel], tx_empty[sm_sel], sm_stalled[sm_sel]};
            5'h12: h_rdata = {3'b0, sm_pc[sm_sel]};
            5'h16: h_rdata = {6'b0, cap_overflow[sm_sel], cap_enable[sm_sel]};
            5'h18: h_rdata = cap_drops[sm_sel];
            default: h_rdata = 8'd0;
        endcase
    end
endmodule
