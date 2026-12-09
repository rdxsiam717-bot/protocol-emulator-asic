// Programmable protocol emulator ASIC for Tiny Tapeout (IHP 130nm CMOS5L).
// Written in SystemVerilog (synthesizable subset).
//
// Host interface: UART 115200 8N1 on ui_in[0] (RX) and uo_out[0] (TX).
// Packet format host -> chip: [CMD][LEN][payload...]
// Packet format chip -> host: [CMD|0x80][LEN][payload...], errors: [0xFF][code]
//
// Commands:
//   0x01 PING        -> 81 02 'O' 'K'
//   0x02 WRITE_REG   addr data        -> 82 00
//   0x03 READ_REG    addr             -> 83 01 data
//   0x04 SPI_XFER    data             -> 84 01 rxdata
//   0x05 I2C_WRITE   addr7 data       -> 85 01 ackstatus (0 = ACK, 1 = NACK)
//   0x06 I2C_READ    addr7            -> 86 01 data
//   0x07 GPIO_SET    mask value       -> 87 00
//   0x08 PIO_WRITE   addr data        -> 88 00
//   0x09 PIO_READ    addr             -> 89 01 data
//   0x0A LOAD_IMEM   addr w0lo w0hi [w1lo w1hi ...] -> 8A 00 (up to 7 words)
//   0x0B FIFO_PUSH32 b0 b1 b2 b3     -> 8B 00
//   0x0C FIFO_POP32                   -> 8C 04 b0 b1 b2 b3
//
// Registers:
//   0x00 SPI_DIV   SCK = clk / (2 * (div + 1)), default 29 (1 MHz at 60 MHz)
//   0x01 SPI_CFG   bit1 = CPHA, bit0 = CPOL, default 0
//   0x02 I2C_DIV   bit period = 4 * (div + 1) clocks, default 149 (100 kHz at 60 MHz)
//   0x03 GPIO_OUT  bit1 -> uio[7], bit0 -> uio[6]
//   0x04 STATUS    read-only: bit3 = PIO pin mode, bit2 = I2C busy,
//                  bit1 = SPI busy, bit0 = UART TX busy
//   0x05 VERSION   read-only: 0x20
//   0x06 PIN_MODE  0 = fixed SPI/I2C engines own uio pins,
//                  1 = programmable state machines own uio pins
//
// Pins in engine mode:
//   uio[0] SPI SCK (out)    uio[1] SPI MOSI (out)
//   uio[2] SPI MISO (in)    uio[3] SPI CS_N (out)
//   uio[4] I2C SCL (open drain)  uio[5] I2C SDA (open drain)
//   uio[6] GPIO0 (out)      uio[7] GPIO1 (out)
// Pins in PIO mode: all eight uio pins belong to the state machines.
//   uo_out[7:1] status mirrors for LEDs
module tt_um_hriduan_protocol_emulator (
    input  logic [7:0] ui_in,
    output logic [7:0] uo_out,
    input  logic [7:0] uio_in,
    output logic [7:0] uio_out,
    output logic [7:0] uio_oe,
    input  logic       ena,
    input  logic       clk,
    input  logic       rst_n
);
    // UART divider registers: 521 = 60 MHz / 115200 (reset default,
    // the Tiny Tapeout demo board clock); 434 suits a 50 MHz clock.
    // Writes land in a shadow register; the new divider commits only
    // when the UART and command logic are idle, so a divider change
    // never garbles the reply to the write that requested it.
    logic [15:0] reg_baud;
    logic [15:0] reg_baud_shadow;
    logic        baud_pending;

    // ---- UART ----
    logic [7:0] rx_data;
    logic       rx_valid;
    logic       tx_start;
    logic [7:0] tx_data;
    logic       tx_busy;
    logic       rx_idle;
    logic       tx_line;

    uart_rx u_rx (
        .clk(clk), .rst_n(rst_n), .clks_per_bit(reg_baud), .rx(ui_in[0]),
        .data(rx_data), .valid(rx_valid), .idle(rx_idle)
    );
    uart_tx u_tx (
        .clk(clk), .rst_n(rst_n), .clks_per_bit(reg_baud), .start(tx_start), .data(tx_data),
        .tx(tx_line), .busy(tx_busy)
    );

    // ---- Registers ----
    logic [7:0] reg_spi_div;
    logic [7:0] reg_spi_cfg;
    logic [7:0] reg_i2c_div;
    logic [7:0] reg_gpio;
    logic       reg_pin_mode;

    // ---- SPI ----
    logic       spi_start;
    logic [7:0] spi_tx;
    logic [7:0] spi_rx;
    logic       spi_busy, spi_done;
    logic       spi_sck, spi_mosi, spi_cs_n;

    spi_master u_spi (
        .clk(clk), .rst_n(rst_n), .start(spi_start), .tx_data(spi_tx),
        .div(reg_spi_div), .cpol(reg_spi_cfg[0]), .cpha(reg_spi_cfg[1]),
        .miso(uio_in[2]), .sck(spi_sck), .mosi(spi_mosi), .cs_n(spi_cs_n),
        .rx_data(spi_rx), .busy(spi_busy), .done(spi_done)
    );

    // ---- I2C ----
    logic       i2c_start;
    logic [6:0] i2c_addr;
    logic       i2c_rw;
    logic [7:0] i2c_tx;
    logic [7:0] i2c_rx;
    logic       i2c_ack_err, i2c_busy, i2c_done;
    logic       i2c_scl_pull, i2c_sda_pull;

    i2c_master u_i2c (
        .clk(clk), .rst_n(rst_n), .start(i2c_start), .addr(i2c_addr),
        .rw(i2c_rw), .tx_data(i2c_tx), .div(reg_i2c_div), .sda_in(uio_in[5]),
        .scl_pull(i2c_scl_pull), .sda_pull(i2c_sda_pull),
        .rx_data(i2c_rx), .ack_err(i2c_ack_err), .busy(i2c_busy), .done(i2c_done)
    );

    // ---- Programmable pin engine ----
    logic [4:0] pio_addr;
    logic [7:0] pio_wdata;
    logic       pio_write;
    logic [7:0] pio_rdata;
    logic [7:0] pio_pin_out;
    logic [7:0] pio_pin_oe;

    pio_block u_pio (
        .clk(clk), .rst_n(rst_n),
        .h_addr(pio_addr), .h_wdata(pio_wdata), .h_write(pio_write),
        .h_rdata(pio_rdata),
        .pin_in_ext(uio_in), .pin_out(pio_pin_out), .pin_oe(pio_pin_oe)
    );

    // ---- Command FSM ----
    typedef enum logic [2:0] {
        C_IDLE, C_LEN, C_PAYLOAD, C_EXEC, C_WAIT, C_PIOSEQ, C_RESP
    } cstate_t;

    cstate_t    cstate;
    logic [7:0] cmd;
    logic [7:0] plen;
    logic [7:0] pcount;
    logic [7:0] payload [0:15];
    logic [7:0] resp [0:7];
    logic [3:0] resp_len;
    logic [3:0] resp_idx;
    logic       resp_active;
    logic [4:0] seq_step;

    logic [7:0] status_reg;
    assign status_reg = {4'b0, reg_pin_mode, i2c_busy, spi_busy, tx_busy};

    function automatic logic [7:0] read_reg(input logic [7:0] addr);
        case (addr)
            8'h00: read_reg = reg_spi_div;
            8'h01: read_reg = reg_spi_cfg;
            8'h02: read_reg = reg_i2c_div;
            8'h03: read_reg = reg_gpio;
            8'h04: read_reg = status_reg;
            8'h05: read_reg = 8'h20;
            8'h06: read_reg = {7'b0, reg_pin_mode};
            8'h07: read_reg = reg_baud_shadow[7:0];
            8'h08: read_reg = reg_baud_shadow[15:8];
            default: read_reg = 8'h00;
        endcase
    endfunction

    // PIO sequencer combinational drive.
    // LOAD_IMEM steps: 0: write ptr; then per word i: step 1+2i write lo,
    // step 2+2i write hi. Words = (plen-1)/2, at most 7.
    // FIFO_PUSH32 steps: 0-3 write stage bytes, 4 commit.
    // FIFO_POP32 steps: 0 load RX word, 1 capture b0, 2 advance, 3 capture
    // b1, 4 advance, 5 capture b2, 6 advance, 7 capture b3.
    logic [3:0] imem_words;
    assign imem_words = (plen >= 8'd3) ? ((plen - 8'd1) >> 1) : 4'd0;

    always_comb begin
        pio_addr  = 5'd0;
        pio_wdata = 8'd0;
        pio_write = 1'b0;
        if (cstate == C_PIOSEQ) begin
            case (cmd)
                8'h0A: begin
                    if (seq_step == 5'd0) begin
                        pio_addr = 5'h00; pio_wdata = payload[0]; pio_write = 1'b1;
                    end else if (seq_step[0]) begin
                        pio_addr = 5'h01; pio_wdata = payload[seq_step]; pio_write = 1'b1;
                    end else begin
                        pio_addr = 5'h02; pio_wdata = payload[seq_step]; pio_write = 1'b1;
                    end
                end
                8'h0B: begin
                    if (seq_step < 5'd4) begin
                        pio_addr = 5'h0E; pio_wdata = payload[seq_step[1:0]]; pio_write = 1'b1;
                    end else begin
                        pio_addr = 5'h0F; pio_wdata = 8'h01; pio_write = 1'b1;
                    end
                end
                8'h0C: begin
                    case (seq_step)
                        5'd0: begin pio_addr = 5'h0F; pio_wdata = 8'h02; pio_write = 1'b1; end
                        5'd1: pio_addr = 5'h0E;
                        5'd2: begin pio_addr = 5'h13; pio_write = 1'b1; end
                        5'd3: pio_addr = 5'h0E;
                        5'd4: begin pio_addr = 5'h13; pio_write = 1'b1; end
                        5'd5: pio_addr = 5'h0E;
                        5'd6: begin pio_addr = 5'h13; pio_write = 1'b1; end
                        5'd7: pio_addr = 5'h0E;
                        default: begin end
                    endcase
                end
                default: begin end
            endcase
        end else if (cstate == C_EXEC && cmd == 8'h08) begin
            pio_addr = payload[0][4:0]; pio_wdata = payload[1]; pio_write = 1'b1;
        end else if (cstate == C_EXEC && cmd == 8'h09) begin
            pio_addr = payload[0][4:0];
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cstate       <= C_IDLE;
            cmd          <= 8'd0;
            plen         <= 8'd0;
            pcount       <= 8'd0;
            resp_len     <= 4'd0;
            resp_idx     <= 4'd0;
            resp_active  <= 1'b0;
            seq_step     <= 5'd0;
            tx_start     <= 1'b0;
            tx_data      <= 8'd0;
            spi_start    <= 1'b0;
            spi_tx       <= 8'd0;
            i2c_start    <= 1'b0;
            i2c_addr     <= 7'd0;
            i2c_rw       <= 1'b0;
            i2c_tx       <= 8'd0;
            reg_spi_div  <= 8'd29;
            reg_spi_cfg  <= 8'd0;
            reg_i2c_div  <= 8'd149;
            reg_gpio     <= 8'd0;
            reg_pin_mode <= 1'b0;
            for (int i = 0; i < 8; i++) resp[i] <= 8'd0;
            reg_baud <= 16'd521;
            reg_baud_shadow <= 16'd521;
            baud_pending <= 1'b0;
        end else begin
            tx_start  <= 1'b0;
            spi_start <= 1'b0;
            i2c_start <= 1'b0;

            // Deferred baud commit: apply only while fully idle, and
            // ignore implausible dividers that would break the UART.
            if (baud_pending && !tx_busy && !tx_start && !resp_active
                    && rx_idle && cstate == C_IDLE) begin
                if (reg_baud_shadow >= 16'd16)
                    reg_baud <= reg_baud_shadow;
                baud_pending <= 1'b0;
            end

            case (cstate)
                C_IDLE: begin
                    if (rx_valid) begin
                        cmd    <= rx_data;
                        cstate <= C_LEN;
                    end
                end
                C_LEN: begin
                    if (rx_valid) begin
                        plen   <= rx_data;
                        pcount <= 8'd0;
                        cstate <= (rx_data == 8'd0) ? C_EXEC : C_PAYLOAD;
                    end
                end
                C_PAYLOAD: begin
                    if (rx_valid) begin
                        if (pcount < 8'd16) payload[pcount[3:0]] <= rx_data;
                        if (pcount == plen - 8'd1) cstate <= C_EXEC;
                        else pcount <= pcount + 8'd1;
                    end
                end
                C_EXEC: begin
                    resp_active <= 1'b1;
                    resp_idx    <= 4'd0;
                    case (cmd)
                        8'h01: begin  // PING
                            resp[0] <= 8'h81; resp[1] <= 8'd2;
                            resp[2] <= 8'h4F; resp[3] <= 8'h4B;
                            resp_len <= 4'd4;
                            cstate   <= C_RESP;
                        end
                        8'h02: begin  // WRITE_REG
                            case (payload[0])
                                8'h00: reg_spi_div  <= payload[1];
                                8'h01: reg_spi_cfg  <= payload[1];
                                8'h02: reg_i2c_div  <= payload[1];
                                8'h03: reg_gpio     <= payload[1];
                                8'h06: reg_pin_mode <= payload[1][0];
                            8'h07: reg_baud_shadow[7:0] <= payload[1];
                            8'h08: begin
                                reg_baud_shadow[15:8] <= payload[1];
                                baud_pending <= 1'b1;
                            end
                                default: begin end
                            endcase
                            resp[0] <= 8'h82; resp[1] <= 8'd0;
                            resp_len <= 4'd2;
                            cstate   <= C_RESP;
                        end
                        8'h03: begin  // READ_REG
                            resp[0] <= 8'h83; resp[1] <= 8'd1;
                            resp[2] <= read_reg(payload[0]);
                            resp_len <= 4'd3;
                            cstate   <= C_RESP;
                        end
                        8'h04: begin  // SPI_XFER
                            spi_tx    <= payload[0];
                            spi_start <= 1'b1;
                            cstate    <= C_WAIT;
                        end
                        8'h05: begin  // I2C_WRITE
                            i2c_addr  <= payload[0][6:0];
                            i2c_rw    <= 1'b0;
                            i2c_tx    <= payload[1];
                            i2c_start <= 1'b1;
                            cstate    <= C_WAIT;
                        end
                        8'h06: begin  // I2C_READ
                            i2c_addr  <= payload[0][6:0];
                            i2c_rw    <= 1'b1;
                            i2c_tx    <= 8'd0;
                            i2c_start <= 1'b1;
                            cstate    <= C_WAIT;
                        end
                        8'h07: begin  // GPIO_SET
                            reg_gpio <= (reg_gpio & ~payload[0]) | (payload[1] & payload[0]);
                            resp[0] <= 8'h87; resp[1] <= 8'd0;
                            resp_len <= 4'd2;
                            cstate   <= C_RESP;
                        end
                        8'h08: begin  // PIO_WRITE (write strobe driven combinationally)
                            resp[0] <= 8'h88; resp[1] <= 8'd0;
                            resp_len <= 4'd2;
                            cstate   <= C_RESP;
                        end
                        8'h09: begin  // PIO_READ
                            resp[0] <= 8'h89; resp[1] <= 8'd1;
                            resp[2] <= pio_rdata;
                            resp_len <= 4'd3;
                            cstate   <= C_RESP;
                        end
                        8'h0A, 8'h0B: begin  // LOAD_IMEM / FIFO_PUSH32
                            seq_step <= 5'd0;
                            cstate   <= C_PIOSEQ;
                        end
                        8'h0C: begin  // FIFO_POP32
                            resp[0] <= 8'h8C; resp[1] <= 8'd4;
                            seq_step <= 5'd0;
                            cstate   <= C_PIOSEQ;
                        end
                        default: begin
                            resp[0] <= 8'hFF; resp[1] <= 8'h01;
                            resp_len <= 4'd2;
                            cstate   <= C_RESP;
                        end
                    endcase
                end
                C_PIOSEQ: begin
                    case (cmd)
                        8'h0A: begin
                            if (seq_step == {1'b0, imem_words, 1'b0}) begin
                                resp[0] <= 8'h8A; resp[1] <= 8'd0;
                                resp_len <= 4'd2;
                                cstate   <= C_RESP;
                            end else begin
                                seq_step <= seq_step + 5'd1;
                            end
                        end
                        8'h0B: begin
                            if (seq_step == 5'd4) begin
                                resp[0] <= 8'h8B; resp[1] <= 8'd0;
                                resp_len <= 4'd2;
                                cstate   <= C_RESP;
                            end else begin
                                seq_step <= seq_step + 5'd1;
                            end
                        end
                        8'h0C: begin
                            case (seq_step)
                                5'd1: resp[2] <= pio_rdata;
                                5'd3: resp[3] <= pio_rdata;
                                5'd5: resp[4] <= pio_rdata;
                                5'd7: resp[5] <= pio_rdata;
                                default: begin end
                            endcase
                            if (seq_step == 5'd7) begin
                                resp_len <= 4'd6;
                                cstate   <= C_RESP;
                            end else begin
                                seq_step <= seq_step + 5'd1;
                            end
                        end
                        default: cstate <= C_IDLE;
                    endcase
                end
                C_WAIT: begin
                    if (cmd == 8'h04 && spi_done) begin
                        resp[0] <= 8'h84; resp[1] <= 8'd1; resp[2] <= spi_rx;
                        resp_len <= 4'd3;
                        cstate   <= C_RESP;
                    end else if (cmd == 8'h05 && i2c_done) begin
                        resp[0] <= 8'h85; resp[1] <= 8'd1;
                        resp[2] <= {7'b0, i2c_ack_err};
                        resp_len <= 4'd3;
                        cstate   <= C_RESP;
                    end else if (cmd == 8'h06 && i2c_done) begin
                        resp[0] <= 8'h86; resp[1] <= 8'd1; resp[2] <= i2c_rx;
                        resp_len <= 4'd3;
                        cstate   <= C_RESP;
                    end
                end
                C_RESP: begin
                    if (resp_active) begin
                        if (!tx_busy && !tx_start) begin
                            tx_data  <= resp[resp_idx[2:0]];
                            tx_start <= 1'b1;
                            if (resp_idx == resp_len - 4'd1) begin
                                resp_active <= 1'b0;
                                cstate      <= C_IDLE;
                            end else begin
                                resp_idx <= resp_idx + 4'd1;
                            end
                        end
                    end else begin
                        cstate <= C_IDLE;
                    end
                end
                default: cstate <= C_IDLE;
            endcase
        end
    end

    // ---- Pin mapping ----
    assign uo_out[0]   = tx_line;
    assign uo_out[7:1] = {3'b0, reg_pin_mode, i2c_busy, spi_busy, tx_busy};

    always_comb begin
        if (reg_pin_mode) begin
            uio_out = pio_pin_out;
            uio_oe  = pio_pin_oe;
        end else begin
            uio_out = {reg_gpio[1], reg_gpio[0], 2'b00, spi_cs_n, 1'b0, spi_mosi, spi_sck};
            uio_oe  = {2'b11, i2c_sda_pull, i2c_scl_pull, 1'b1, 1'b0, 2'b11};
        end
    end

    logic _unused;
    assign _unused = &{ena, ui_in[7:1], 1'b0};
endmodule
