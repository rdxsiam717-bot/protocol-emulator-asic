// I2C master, single-byte write and read transactions.
// Open-drain style outputs: scl_pull / sda_pull = 1 pulls the line low.
// The top level maps these to output enables with the output value held at 0.
// Bit period = 4 * (div + 1) clocks. Clock stretching is not supported in v1.
// Pulse start with addr, rw and tx_data set. done pulses with rx_data and ack_err.
module i2c_master (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       start,
    input  logic [6:0] addr,
    input  logic       rw,          // 0 = write, 1 = read
    input  logic [7:0] tx_data,
    input  logic [7:0] div,
    input  logic       sda_in,
    output logic        scl_pull,
    output logic        sda_pull,
    output logic  [7:0] rx_data,
    output logic        ack_err,     // 1 = NACK received
    output logic        busy,
    output logic        done
);
    localparam S_IDLE      = 4'd0;
    localparam S_START_A   = 4'd1;
    localparam S_START_B   = 4'd2;
    localparam S_SEND_ADDR = 4'd3;
    localparam S_ADDR_ACK  = 4'd4;
    localparam S_SEND_DATA = 4'd5;
    localparam S_DATA_ACK  = 4'd6;
    localparam S_RECV_DATA = 4'd7;
    localparam S_SEND_NACK = 4'd8;
    localparam S_STOP_A    = 4'd9;
    localparam S_STOP_B    = 4'd10;
    localparam S_DONE      = 4'd11;

    logic [3:0] state;
    logic [7:0] cnt;
    logic [1:0] phase;       // 0..3 quarter phases within one bit
    logic [2:0] bit_idx;
    logic [7:0] shift;
    logic       rw_r;
    logic [7:0] tx_r;

    logic phase_done;
    assign phase_done = (cnt == div);

    // Helper: advance phase, returns 1 when a full bit period elapsed.
    // Implemented inline in each state for clarity.

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state    <= S_IDLE;
            cnt      <= 8'd0;
            phase    <= 2'd0;
            bit_idx  <= 3'd0;
            shift    <= 8'd0;
            rw_r     <= 1'b0;
            tx_r     <= 8'd0;
            rx_data  <= 8'd0;
            ack_err  <= 1'b0;
            scl_pull <= 1'b0;
            sda_pull <= 1'b0;
            busy     <= 1'b0;
            done     <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                S_IDLE: begin
                    scl_pull <= 1'b0;
                    sda_pull <= 1'b0;
                    busy     <= 1'b0;
                    cnt      <= 8'd0;
                    phase    <= 2'd0;
                    if (start) begin
                        rw_r    <= rw;
                        tx_r    <= tx_data;
                        shift   <= {addr, rw};
                        ack_err <= 1'b0;
                        busy    <= 1'b1;
                        state   <= S_START_A;
                    end
                end
                // START: SDA falls while SCL high, then SCL falls.
                S_START_A: begin
                    sda_pull <= 1'b1;
                    scl_pull <= 1'b0;
                    if (phase_done) begin
                        cnt   <= 8'd0;
                        state <= S_START_B;
                    end else cnt <= cnt + 8'd1;
                end
                S_START_B: begin
                    scl_pull <= 1'b1;
                    if (phase_done) begin
                        cnt     <= 8'd0;
                        phase   <= 2'd0;
                        bit_idx <= 3'd7;
                        state   <= S_SEND_ADDR;
                    end else cnt <= cnt + 8'd1;
                end
                // Send 8 bits of shift (address + rw), MSB first.
                S_SEND_ADDR: begin
                    case (phase)
                        2'd0: begin scl_pull <= 1'b1; sda_pull <= ~shift[bit_idx]; end
                        2'd1: begin scl_pull <= 1'b0; end
                        2'd2: begin scl_pull <= 1'b0; end
                        2'd3: begin scl_pull <= 1'b1; end
                    endcase
                    if (phase_done) begin
                        cnt <= 8'd0;
                        if (phase == 2'd3) begin
                            phase <= 2'd0;
                            if (bit_idx == 3'd0) state <= S_ADDR_ACK;
                            else bit_idx <= bit_idx - 3'd1;
                        end else phase <= phase + 2'd1;
                    end else cnt <= cnt + 8'd1;
                end
                // Release SDA, sample ACK while SCL high.
                S_ADDR_ACK: begin
                    case (phase)
                        2'd0: begin scl_pull <= 1'b1; sda_pull <= 1'b0; end
                        2'd1: begin scl_pull <= 1'b0; end
                        2'd2: begin scl_pull <= 1'b0; end
                        2'd3: begin scl_pull <= 1'b1; end
                    endcase
                    if (phase_done) begin
                        cnt <= 8'd0;
                        if (phase == 2'd2) ack_err <= sda_in;
                        if (phase == 2'd3) begin
                            phase   <= 2'd0;
                            bit_idx <= 3'd7;
                            shift   <= tx_r;
                            if (ack_err) state <= S_STOP_A;     // NACK: stop
                            else state <= rw_r ? S_RECV_DATA : S_SEND_DATA;
                        end else phase <= phase + 2'd1;
                    end else cnt <= cnt + 8'd1;
                end
                // Send data byte.
                S_SEND_DATA: begin
                    case (phase)
                        2'd0: begin scl_pull <= 1'b1; sda_pull <= ~shift[bit_idx]; end
                        2'd1: begin scl_pull <= 1'b0; end
                        2'd2: begin scl_pull <= 1'b0; end
                        2'd3: begin scl_pull <= 1'b1; end
                    endcase
                    if (phase_done) begin
                        cnt <= 8'd0;
                        if (phase == 2'd3) begin
                            phase <= 2'd0;
                            if (bit_idx == 3'd0) state <= S_DATA_ACK;
                            else bit_idx <= bit_idx - 3'd1;
                        end else phase <= phase + 2'd1;
                    end else cnt <= cnt + 8'd1;
                end
                S_DATA_ACK: begin
                    case (phase)
                        2'd0: begin scl_pull <= 1'b1; sda_pull <= 1'b0; end
                        2'd1: begin scl_pull <= 1'b0; end
                        2'd2: begin scl_pull <= 1'b0; end
                        2'd3: begin scl_pull <= 1'b1; end
                    endcase
                    if (phase_done) begin
                        cnt <= 8'd0;
                        if (phase == 2'd2) ack_err <= sda_in;
                        if (phase == 2'd3) begin
                            phase <= 2'd0;
                            state <= S_STOP_A;
                        end else phase <= phase + 2'd1;
                    end else cnt <= cnt + 8'd1;
                end
                // Receive data byte, sample while SCL high.
                S_RECV_DATA: begin
                    case (phase)
                        2'd0: begin scl_pull <= 1'b1; sda_pull <= 1'b0; end
                        2'd1: begin scl_pull <= 1'b0; end
                        2'd2: begin scl_pull <= 1'b0; end
                        2'd3: begin scl_pull <= 1'b1; end
                    endcase
                    if (phase_done) begin
                        cnt <= 8'd0;
                        if (phase == 2'd2) shift[bit_idx] <= sda_in;
                        if (phase == 2'd3) begin
                            phase <= 2'd0;
                            if (bit_idx == 3'd0) begin
                                rx_data <= shift;
                                state   <= S_SEND_NACK;
                            end else bit_idx <= bit_idx - 3'd1;
                        end else phase <= phase + 2'd1;
                    end else cnt <= cnt + 8'd1;
                end
                // Send NACK (SDA released) to end the read.
                S_SEND_NACK: begin
                    case (phase)
                        2'd0: begin scl_pull <= 1'b1; sda_pull <= 1'b0; end
                        2'd1: begin scl_pull <= 1'b0; end
                        2'd2: begin scl_pull <= 1'b0; end
                        2'd3: begin scl_pull <= 1'b1; end
                    endcase
                    if (phase_done) begin
                        cnt <= 8'd0;
                        if (phase == 2'd3) begin
                            phase <= 2'd0;
                            state <= S_STOP_A;
                        end else phase <= phase + 2'd1;
                    end else cnt <= cnt + 8'd1;
                end
                // STOP: SDA rises while SCL high.
                S_STOP_A: begin
                    scl_pull <= 1'b1;
                    sda_pull <= 1'b1;
                    if (phase_done) begin
                        cnt   <= 8'd0;
                        state <= S_STOP_B;
                    end else cnt <= cnt + 8'd1;
                end
                S_STOP_B: begin
                    scl_pull <= 1'b0;
                    if (phase_done) begin
                        cnt   <= 8'd0;
                        state <= S_DONE;
                    end else cnt <= cnt + 8'd1;
                end
                S_DONE: begin
                    sda_pull <= 1'b0;
                    scl_pull <= 1'b0;
                    busy     <= 1'b0;
                    done     <= 1'b1;
                    state    <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
