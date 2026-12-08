// Formal harness for the PIO state machine and FIFO.
// Run with: yosys -p 'read_verilog -sv src/pio_sm.sv src/fifo_sync.sv formal/formal_pio.sv; prep -top formal_pio; sat -seq 30 -set-assumes -verify -prove-asserts'
module formal_pio (
    input logic clk,
    input logic rst_n
);
    // Free stimulus
    (* anyseq *) logic        enable;
    (* anyseq *) logic        restart;
    (* anyseq *) logic [15:0] instr;
    (* anyseq *) logic [7:0]  pin_in;
    (* anyseq *) logic [31:0] tx_data;
    (* anyseq *) logic        tx_empty;
    (* anyseq *) logic        rx_full;
    (* anyseq *) logic [3:0]  irq_in;
    (* anyseq *) logic        fifo_push;
    (* anyseq *) logic        fifo_pop;
    (* anyseq *) logic        fifo_flush;

    logic [4:0]  pc;
    logic        tx_pop, rx_push, stalled;
    logic [31:0] rx_data;
    logic [7:0]  pin_out, pin_oe;
    logic        irq_set, irq_clear;
    logic [1:0]  irq_index;

    logic [4:0] imem_addr;
    pio_sm sm (
        .clk(clk), .rst_n(rst_n),
        .enable(enable), .restart(restart), .start_addr(5'd0),
        .clkdiv(16'd3),
        .wrap_top(5'd20), .wrap_bottom(5'd2),
        .out_base(3'd0), .out_count(4'd2),
        .set_base(3'd0), .set_count(4'd1),
        .in_base(3'd0), .jmp_pin(3'd0),
        .autopull(1'b0), .autopush(1'b0),
        .pull_thresh(6'd0), .push_thresh(6'd0),
        .out_shift_right(1'b1), .in_shift_right(1'b1),
        .imem_addr(imem_addr), .imem_data(instr),
        .pin_in(pin_in), .pin_out(pin_out), .pin_oe(pin_oe),
        .tx_data(tx_data), .tx_empty(tx_empty), .tx_full(1'b0),
        .tx_pop(tx_pop),
        .rx_data(rx_data), .rx_push(rx_push),
        .rx_full(rx_full), .rx_empty(1'b0),
        .irq_in(irq_in), .irq_set(irq_set), .irq_clear(irq_clear),
        .irq_index(irq_index), .pc_out(pc), .stalled(stalled)
    );

    logic [31:0] fifo_out;
    logic        fifo_empty, fifo_full;
    logic [2:0]  fifo_count;
    fifo_sync fifo (
        .clk(clk), .rst_n(rst_n), .flush(fifo_flush),
        .push(fifo_push), .push_data(tx_data),
        .pop(fifo_pop), .pop_data(fifo_out),
        .empty(fifo_empty), .full(fifo_full), .count(fifo_count)
    );

    // Force a two-cycle reset at startup so proofs start from the
    // reset state instead of arbitrary register values.
    logic [1:0] init_cnt = 2'd0;
    always @(posedge clk) begin
        if (init_cnt < 2'd2) begin
            assume (!rst_n);
            init_cnt <= init_cnt + 2'd1;
        end
    end

    // Previous-cycle copies for temporal assertions
    logic [4:0] pc_prev;
    logic       stalled_prev, tick_prev, enable_prev, restart_prev, rst_prev;
    logic [2:0] count_prev;
    logic       push_prev, pop_prev, flush_prev;

    always @(posedge clk) begin
        pc_prev      <= pc;
        stalled_prev <= stalled;
        enable_prev  <= enable;
        restart_prev <= restart;
        rst_prev     <= rst_n;
        count_prev   <= fifo_count;
        push_prev    <= fifo_push;
        pop_prev     <= fifo_pop;
        flush_prev   <= fifo_flush;
    end

    always @(posedge clk) begin
        if (rst_n && rst_prev) begin
            // FIFO occupancy stays inside its depth
            assert (fifo_count <= 3'd4);
            assert (fifo_empty == (fifo_count == 3'd0));
            assert (fifo_full == (fifo_count == 3'd4));
            // A push into a full FIFO (without a pop) keeps occupancy
            if (count_prev == 3'd4 && push_prev && !pop_prev && !flush_prev)
                assert (fifo_count == 3'd4);
            // A pop from an empty FIFO keeps occupancy at zero
            if (count_prev == 3'd0 && pop_prev && !push_prev && !flush_prev)
                assert (fifo_count == 3'd0);
            // While stalled, the program counter holds
            if (stalled && stalled_prev && enable_prev && !restart_prev)
                assert (pc == pc_prev);
            // A disabled state machine drives no pins
            if (!enable_prev)
                assert (pin_oe == 8'b0);
            // The program counter stays inside the 32-word memory
            assert (pc <= 5'd31);
        end
    end
endmodule
