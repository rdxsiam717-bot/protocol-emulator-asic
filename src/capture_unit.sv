// Timestamped edge-capture unit (mini logic-analyzer mode).
//
// One unit per state machine. While enabled it watches the monitored pin
// byte (already synchronized and latency-compensated by the parent block),
// detects rising and falling edges on masked pins, and emits one 32-bit
// record per event into the SM RX FIFO:
//
//   event record: [31]=0, [30:28]=pin index, [27]=direction (1=rising),
//                 [26:16]=0, [15:0]=delta cycles since previous event
//   gap record:   [31]=1, [30:0]=0  (one full counter wrap elapsed)
//
// The timestamp is latched at edge detection, never at emit time, so a
// record delayed by core FIFO traffic still carries the true delta.
// Simultaneous edges emit in pin order; the first carries the true delta
// and the rest carry zero. An edge that cannot be stored (same pin still
// pending, or FIFO full at emit time) increments the drop counter and
// sets the sticky overflow flag. Capture never stalls the core: it only
// emits in cycles where the core is not pushing.

module capture_unit #(
    parameter int TS_W = 16
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        enable,
    input  logic [7:0]  mask,
    input  logic [1:0]  polarity,   // 00 both, 01 rising, 10 falling, 11 both
    input  logic        clear_stats,
    input  logic        ctr_reset,
    input  logic [7:0]  mon,        // monitored pins (synchronized)
    input  logic [TS_W-1:0] ts,     // free-running timestamp counter
    input  logic        ts_wrap,    // pulse on counter wrap
    input  logic        core_push,  // core pushes RX FIFO this cycle
    input  logic        rx_full,
    output logic        cap_push,
    output logic [31:0] cap_data,
    output logic        overflow,
    output logic [7:0]  drop_count
);
    logic [7:0] prev;
    logic [7:0] pend_mask;
    logic [7:0] pend_dir;
    logic [TS_W-1:0] pend_ts [0:7];
    logic [TS_W-1:0] last_ts;
    logic [4:0] epoch;        // increments on every counter wrap
    logic [4:0] last_epoch;   // epoch of last_ts
    logic [4:0] pend_epoch [0:7];
    // Detection order: each latched edge takes the next sequence
    // number, so emit order is a 3-bit sequence comparison instead
    // of a wide timestamp comparison. At most eight records can be
    // pending, so sequence differences stay unambiguous. A pending
    // record can wait at most 31 counter wraps (about 40 ms at
    // 50 MHz) before its epoch difference wraps; the host drains
    // twelve records in about 15 ms at 115200 baud, inside that.
    logic [2:0] pend_seq [0:7];
    logic [2:0] seq_ctr;
    logic [2:0] emit_seq;
    logic       enable_d;

    // Edge detection on masked pins.
    logic [7:0] rising, falling, edges;
    assign rising  =  mon & ~prev & mask;
    assign falling = ~mon &  prev & mask;
    always_comb begin
        case (polarity)
            2'b01:   edges = rising;
            2'b10:   edges = falling;
            default: edges = rising | falling;
        endcase
    end

    // Emit order: the pending record with the oldest detection
    // timestamp first, lowest pin winning ties. Emitting in pin
    // order alone would break delta reconstruction whenever a
    // lower pin's edge is detected after a higher pin's edge is
    // already pending, because its delta would go negative.
    logic [2:0] emit_pin;
    logic       have_pend;
    always_comb begin
        logic [2:0] best_age;
        have_pend = |pend_mask;
        emit_pin = 3'd0;
        best_age = 3'd7;
        for (int i = 7; i >= 0; i--) begin
            if (pend_mask[i]
                && ((pend_seq[i] - emit_seq) <= best_age)) begin
                best_age = pend_seq[i] - emit_seq;
                emit_pin = i[2:0];
            end
        end
    end

    // Arbitration: a pending capture record takes a freed FIFO
    // slot ahead of a core push. The core's PUSH instruction stalls
    // for that one cycle (the block feeds capture priority into the
    // core's full signal), so neither side loses data: the core is
    // delayed, never dropped, and the capture record keeps its
    // detection-time timestamp however long the wait.
    logic emit_event, emit_gap;
    assign emit_event = enable && have_pend && (gaps_due == 5'd0)
                        && !rx_full;
    // Gap records carry the whole wraps inside the pending event's
    // true delta. The delta field holds (pend_ts - last_ts) modulo
    // 2^TS_W, which already counts one wrap when pend_ts < last_ts,
    // so the gap count is the epoch difference minus that borrow:
    // host time advances by gaps * 2^TS_W + delta, exactly the true
    // detection-time difference. Wraps that pass while nothing is
    // pending emit nothing; the next event's epoch difference
    // covers them, so an idle capture never floods the FIFO.
    logic [4:0] gaps_due;
    assign gaps_due = have_pend
        ? (pend_epoch[emit_pin] - last_epoch
           - ((pend_ts[emit_pin] < last_ts) ? 5'd1 : 5'd0))
        : 5'd0;
    assign emit_gap   = enable && (gaps_due != 5'd0) && !rx_full;

    assign cap_push = emit_event || emit_gap;
    // Gap records coalesce consecutive wraps: bits [15:0] hold the
    // wrap count (at least 1), so one record covers any idle span
    // and gap records can never flood the FIFO ahead of events.
    assign cap_data = emit_gap ? {1'b1, 15'b0, 11'b0, gaps_due}
                      : {1'b0, emit_pin, pend_dir[emit_pin], 11'b0,
                         {(16-TS_W){1'b0}}, pend_ts[emit_pin] - last_ts};

    integer i;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            prev <= 8'd0;
            pend_mask <= 8'd0;
            pend_dir <= 8'd0;
            last_ts <= '0;
            epoch <= 5'd0;
            last_epoch <= 5'd0;
            seq_ctr <= 3'd0;
            emit_seq <= 3'd0;
            overflow <= 1'b0;
            drop_count <= 8'd0;
            enable_d <= 1'b0;
            for (i = 0; i < 8; i++) begin pend_ts[i] <= '0; pend_epoch[i] <= 5'd0; end
        end else begin
            enable_d <= enable;
            prev <= mon;
            if (clear_stats) begin
                overflow <= 1'b0;
                drop_count <= 8'd0;
            end
            if (!enable) begin
                pend_mask <= 8'd0;
                epoch <= 5'd0;
                last_epoch <= 5'd0;
            end else if (ctr_reset) begin
                // Counter reset: the shared timestamp counter restarts
                // at zero, so epoch state restarts with it.
                pend_mask <= 8'd0;
                epoch <= 5'd0;
                last_epoch <= 5'd0;
                last_ts <= '0;
            end else if (enable && !enable_d) begin
                // Fresh enable: start clean, no spurious first edge.
                pend_mask <= 8'd0;
                epoch <= 5'd0;
            last_epoch <= 5'd0;
            seq_ctr <= 3'd0;
            emit_seq <= 3'd0;
                last_ts <= ts;
            end else begin
                // Latch new edges with the detection-time timestamp.
                begin : latch_edges
                    logic [3:0] drops_now;
                    drops_now = 4'd0;
                    for (i = 0; i < 8; i++) begin
                        if (edges[i]) begin
                            if (pend_mask[i] && !(emit_event && emit_pin == i[2:0])) begin
                                drops_now = drops_now + 4'd1;
                            end else begin
                                pend_mask[i] <= 1'b1;
                                pend_dir[i] <= rising[i];
                                pend_ts[i] <= ts;
                                pend_epoch[i] <= epoch;
                                pend_seq[i] <= seq_ctr;
                            end
                        end
                    end
                    if (drops_now != 4'd0) begin
                        overflow <= 1'b1;
                        if (drop_count > (8'hFF - {4'd0, drops_now}))
                            drop_count <= 8'hFF;
                        else
                            drop_count <= drop_count + {4'd0, drops_now};
                    end
                end
                // Emit one event per cycle, core traffic permitting. A
                // fresh edge on the emitted pin in the same cycle
                // keeps the pin pending with its new timestamp.
                if (emit_event) begin
                    if (!edges[emit_pin]) pend_mask[emit_pin] <= 1'b0;
                    last_ts <= pend_ts[emit_pin];
                    last_epoch <= pend_epoch[emit_pin];
                    emit_seq <= pend_seq[emit_pin];
                end
                if (|edges) seq_ctr <= seq_ctr + 3'd1;
                // While the FIFO is full the pending record simply
                // waits. Drops happen only when a new edge arrives
                // on a pin whose previous edge is still pending.
                // Epoch accounting: one gap record per counter wrap,
                // emitted ahead of the first event from a later epoch.
                if (ts_wrap) epoch <= epoch + 5'd1;
                if (emit_gap) begin
                    last_epoch <= pend_epoch[emit_pin]
                        - ((pend_ts[emit_pin] < last_ts) ? 5'd1 : 5'd0);
                end
            end
        end
    end
endmodule
