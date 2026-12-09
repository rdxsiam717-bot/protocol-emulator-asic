// Timestamped edge-capture unit, arrival-ordered queue variant.
//
// Same interface and record format as capture_unit.sv. Edges are
// stored in detection order: one queue entry per cycle with edges,
// holding {epoch, timestamp, pin mask, direction mask}. The head
// entry drains in pin order, one record per cycle; the first record
// of an entry carries the true delta from the previous event and
// the rest carry zero, exactly as the age-key design. Gap records
// coalesce whole counter wraps ahead of the head entry's events.
//
// Differences from the age-key design: a pin may edge again while
// an earlier edge is still queued (the queue keeps both, the
// age-key design dropped the second), and the pending limit is
// eight edge-cycles (up to 64 pin events) instead of eight pins.
// The 31-wrap epoch limit is unchanged: entries must drain within
// 31 counter wraps (33.9 ms at 60 MHz) for epoch differences to
// stay exact, and the host drains twelve records in about 15 ms.

module capture_unit #(
    parameter int TS_W = 16,
    parameter int QDEPTH = 8
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        enable,
    input  logic [7:0]  mask,
    input  logic [1:0]  polarity,
    input  logic        clear_stats,
    input  logic        ctr_reset,
    input  logic [7:0]  mon,
    input  logic [TS_W-1:0] ts,
    input  logic        ts_wrap,
    input  logic        core_push,
    input  logic        rx_full,
    output logic        cap_push,
    output logic [31:0] cap_data,
    output logic        overflow,
    output logic [7:0]  drop_count
);
    localparam int QW = 3;  // log2(QDEPTH)

    logic [7:0] prev;
    logic [4:0] epoch;
    logic [4:0] last_epoch;
    logic [TS_W-1:0] last_ts;
    logic enable_d;

    // Queue storage: one entry per edge cycle.
    logic [4:0]        q_epoch [0:QDEPTH-1];
    logic [TS_W-1:0]   q_ts    [0:QDEPTH-1];
    logic [7:0]        q_mask  [0:QDEPTH-1];
    logic [7:0]        q_dir   [0:QDEPTH-1];
    logic [QW-1:0]     q_head, q_tail;
    logic [QW:0]       q_count;
    logic [7:0]        head_mask;   // remaining pins of head entry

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

    wire q_empty = (q_count == '0);
    wire q_full  = (q_count == QDEPTH[QW:0]);

    // Head entry view.
    logic [4:0]      h_epoch;
    logic [TS_W-1:0] h_ts;
    logic [7:0]      h_dir;
    assign h_epoch = q_epoch[q_head];
    assign h_ts    = q_ts[q_head];
    assign h_dir   = q_dir[q_head];

    // Lowest set bit of the head mask drains first (pin order).
    logic [2:0] emit_pin;
    always_comb begin
        emit_pin = 3'd0;
        for (int i = 7; i >= 0; i--)
            if (head_mask[i]) emit_pin = i[2:0];
    end

    logic [4:0] gaps_due;
    assign gaps_due = !q_empty
        ? (h_epoch - last_epoch - ((h_ts < last_ts) ? 5'd1 : 5'd0))
        : 5'd0;

    logic emit_event, emit_gap;
    assign emit_event = enable && !q_empty && (gaps_due == 5'd0) && !rx_full;
    assign emit_gap   = enable && !q_empty && (gaps_due != 5'd0) && !rx_full;

    assign cap_push = emit_event || emit_gap;
    assign cap_data = emit_gap ? {1'b1, 15'b0, 11'b0, gaps_due}
                      : {1'b0, emit_pin, h_dir[emit_pin], 11'b0,
                         {(16-TS_W){1'b0}}, h_ts - last_ts};

    // Pop when the head mask empties after this cycle's emit.
    wire [7:0] head_mask_after = head_mask & ~(8'd1 << emit_pin);
    wire pop_now = emit_event && (head_mask_after == 8'd0);
    wire push_now = enable && enable_d && !ctr_reset && (edges != 8'd0)
                    && (!q_full || pop_now);
    wire drop_now = enable && enable_d && !ctr_reset && (edges != 8'd0)
                    && q_full && !pop_now;

    function automatic [3:0] popcount8(input logic [7:0] v);
        popcount8 = v[0]+v[1]+v[2]+v[3]+v[4]+v[5]+v[6]+v[7];
    endfunction

    integer i;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            prev <= 8'd0;
            epoch <= 5'd0;
            last_epoch <= 5'd0;
            last_ts <= '0;
            overflow <= 1'b0;
            drop_count <= 8'd0;
            enable_d <= 1'b0;
            q_head <= '0;
            q_tail <= '0;
            q_count <= '0;
            head_mask <= 8'd0;
            for (i = 0; i < QDEPTH; i++) begin
                q_epoch[i] <= 5'd0; q_ts[i] <= '0;
                q_mask[i] <= 8'd0; q_dir[i] <= 8'd0;
            end
        end else begin
            enable_d <= enable;
            prev <= mon;
            if (clear_stats) begin
                overflow <= 1'b0;
                drop_count <= 8'd0;
            end
            if (!enable || ctr_reset || (enable && !enable_d)) begin
                q_head <= '0;
                q_tail <= '0;
                q_count <= '0;
                head_mask <= 8'd0;
                epoch <= 5'd0;
                last_epoch <= 5'd0;
                if (ctr_reset || (enable && !enable_d))
                    last_ts <= (enable && !enable_d) ? ts : '0;
            end else begin
                if (ts_wrap) epoch <= epoch + 5'd1;

                // Push this cycle's edges as one entry.
                if (push_now) begin
                    q_epoch[q_tail] <= epoch;
                    q_ts[q_tail] <= ts;
                    q_mask[q_tail] <= edges;
                    q_dir[q_tail] <= rising;
                    q_tail <= q_tail + 1'b1;
                    if (q_empty) head_mask <= edges;
                end
                if (drop_now) begin
                    overflow <= 1'b1;
                    if (drop_count > (8'hFF - {4'd0, popcount8(edges)}))
                        drop_count <= 8'hFF;
                    else
                        drop_count <= drop_count + {4'd0, popcount8(edges)};
                end

                // Drain the head entry.
                if (emit_gap) begin
                    last_epoch <= last_epoch + gaps_due;
                end else if (emit_event) begin
                    last_ts <= h_ts;
                    last_epoch <= h_epoch;
                    head_mask <= head_mask_after;
                    if (pop_now) begin
                        q_head <= q_head + 1'b1;
                        // Next head's mask, or the entry pushed
                        // this cycle when the queue held one entry.
                        if (q_count > 1)
                            head_mask <= q_mask[q_head + 1'b1];
                        else if (push_now)
                            head_mask <= edges;
                    end
                end

                case ({push_now, pop_now})
                    2'b10: q_count <= q_count + 1'b1;
                    2'b01: q_count <= q_count - 1'b1;
                    default: q_count <= q_count;
                endcase
            end
        end
    end
endmodule
