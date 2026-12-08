// SPI master, 8-bit transfers, all four CPOL/CPHA modes.
// SCK frequency = clk / (2 * (div + 1)).
// Pulse start with tx_data set. done pulses for one clock with rx_data valid.
module spi_master (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       start,
    input  logic [7:0] tx_data,
    input  logic [7:0] div,
    input  logic       cpol,
    input  logic       cpha,
    input  logic       miso,
    output logic        sck,
    output logic        mosi,
    output logic        cs_n,
    output logic  [7:0] rx_data,
    output logic        busy,
    output logic        done
);
    localparam S_IDLE = 2'd0;
    localparam S_RUN  = 2'd1;
    localparam S_END  = 2'd2;

    logic [1:0] state;
    logic [7:0] cnt;
    logic [2:0] bit_idx;
    logic       half;        // 0 = leading half, 1 = trailing half
    logic [7:0] tx_shift;
    logic [7:0] rx_shift;

    logic half_done;
    assign half_done = (cnt == div);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state    <= S_IDLE;
            cnt      <= 8'd0;
            bit_idx  <= 3'd0;
            half     <= 1'b0;
            tx_shift <= 8'd0;
            rx_shift <= 8'd0;
            rx_data  <= 8'd0;
            sck      <= 1'b0;
            mosi     <= 1'b0;
            cs_n     <= 1'b1;
            busy     <= 1'b0;
            done     <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                S_IDLE: begin
                    sck  <= cpol;
                    cs_n <= 1'b1;
                    busy <= 1'b0;
                    cnt  <= 8'd0;
                    half <= 1'b0;
                    if (start) begin
                        tx_shift <= tx_data;
                        rx_shift <= 8'd0;
                        bit_idx  <= 3'd7;
                        cs_n     <= 1'b0;
                        busy     <= 1'b1;
                        mosi     <= tx_data[7];
                        state    <= S_RUN;
                    end
                end
                S_RUN: begin
                    if (half_done) begin
                        cnt <= 8'd0;
                        if (half == 1'b0) begin
                            // Leading edge.
                            sck  <= ~cpol;
                            half <= 1'b1;
                            if (cpha == 1'b0) begin
                                rx_shift[bit_idx] <= miso;
                            end else begin
                                mosi <= tx_shift[bit_idx];
                            end
                        end else begin
                            // Trailing edge.
                            sck  <= cpol;
                            half <= 1'b0;
                            if (cpha == 1'b0) begin
                                if (bit_idx != 3'd0)
                                    mosi <= tx_shift[bit_idx - 3'd1];
                            end else begin
                                rx_shift[bit_idx] <= miso;
                            end
                            if (bit_idx == 3'd0) begin
                                state <= S_END;
                            end else begin
                                bit_idx <= bit_idx - 3'd1;
                            end
                        end
                    end else begin
                        cnt <= cnt + 8'd1;
                    end
                end
                S_END: begin
                    sck     <= cpol;
                    cs_n    <= 1'b1;
                    rx_data <= rx_shift;
                    busy    <= 1'b0;
                    done    <= 1'b1;
                    state   <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
