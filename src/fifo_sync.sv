// Small synchronous FIFO, 32 bits wide, 4 entries deep.

module fifo_sync (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        flush,
    input  logic        push,
    input  logic [31:0] push_data,
    input  logic        pop,
    output logic [31:0] pop_data,
    output logic        empty,
    output logic        full,
    output logic [2:0]  count
);
    logic [31:0] mem [0:3];
    logic [1:0]  wr_ptr, rd_ptr;
    logic [2:0]  cnt;

    assign pop_data = mem[rd_ptr];
    assign empty = (cnt == 3'd0);
    assign full  = (cnt == 3'd4);
    assign count = cnt;

    always_ff @(posedge clk) begin
        if (!rst_n || flush) begin
            wr_ptr <= 2'd0;
            rd_ptr <= 2'd0;
            cnt <= 3'd0;
        end else begin
            if (push && !full) begin
                mem[wr_ptr] <= push_data;
                wr_ptr <= wr_ptr + 2'd1;
            end
            if (pop && !empty)
                rd_ptr <= rd_ptr + 2'd1;
            case ({push && !full, pop && !empty})
                2'b10: cnt <= cnt + 3'd1;
                2'b01: cnt <= cnt - 3'd1;
                default: cnt <= cnt;
            endcase
        end
    end
endmodule
