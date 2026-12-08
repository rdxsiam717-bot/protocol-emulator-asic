// Programmable protocol emulator ASIC for Tiny Tapeout (IHP 130nm).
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
//
// Registers:
//   0x00 SPI_DIV   SCK = clk / (2 * (div + 1)), default 24
//   0x01 SPI_CFG   bit1 = CPHA, bit0 = CPOL, default 0
//   0x02 I2C_DIV   bit period = 4 * (div + 1) clocks, default 124 (~100 kHz at 50 MHz)
//   0x03 GPIO_OUT  bit1 -> uio[7], bit0 -> uio[6]
//   0x04 STATUS    read-only: bit2 = I2C busy, bit1 = SPI busy, bit0 = UART TX busy
//   0x05 VERSION   read-only: 0x10
//
// Pins:
//   uio[0] SPI SCK (out)    uio[1] SPI MOSI (out)
//   uio[2] SPI MISO (in)    uio[3] SPI CS_N (out)
//   uio[4] I2C SCL (open drain)  uio[5] I2C SDA (open drain)
//   uio[6] GPIO0 (out)      uio[7] GPIO1 (out)
//   uo_out[7:1] status mirrors for LEDs
module tt_um_hriduan_protocol_emulator (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);
    localparam CLKS_PER_BIT = 434;  // 50 MHz / 115200

    // ---- UART ----
    wire [7:0] rx_data;
    wire       rx_valid;
    reg        tx_start;
    reg  [7:0] tx_data;
    wire       tx_busy;
    wire       tx_line;

    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_rx (
        .clk(clk), .rst_n(rst_n), .rx(ui_in[0]),
        .data(rx_data), .valid(rx_valid)
    );
    uart_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_tx (
        .clk(clk), .rst_n(rst_n), .start(tx_start), .data(tx_data),
        .tx(tx_line), .busy(tx_busy)
    );

    // ---- Registers ----
    reg [7:0] reg_spi_div;
    reg [7:0] reg_spi_cfg;
    reg [7:0] reg_i2c_div;
    reg [7:0] reg_gpio;

    // ---- SPI ----
    reg        spi_start;
    reg  [7:0] spi_tx;
    wire [7:0] spi_rx;
    wire       spi_busy, spi_done;
    wire       spi_sck, spi_mosi, spi_cs_n;

    spi_master u_spi (
        .clk(clk), .rst_n(rst_n), .start(spi_start), .tx_data(spi_tx),
        .div(reg_spi_div), .cpol(reg_spi_cfg[0]), .cpha(reg_spi_cfg[1]),
        .miso(uio_in[2]), .sck(spi_sck), .mosi(spi_mosi), .cs_n(spi_cs_n),
        .rx_data(spi_rx), .busy(spi_busy), .done(spi_done)
    );

    // ---- I2C ----
    reg        i2c_start;
    reg  [6:0] i2c_addr;
    reg        i2c_rw;
    reg  [7:0] i2c_tx;
    wire [7:0] i2c_rx;
    wire       i2c_ack_err, i2c_busy, i2c_done;
    wire       i2c_scl_pull, i2c_sda_pull;

    i2c_master u_i2c (
        .clk(clk), .rst_n(rst_n), .start(i2c_start), .addr(i2c_addr),
        .rw(i2c_rw), .tx_data(i2c_tx), .div(reg_i2c_div), .sda_in(uio_in[5]),
        .scl_pull(i2c_scl_pull), .sda_pull(i2c_sda_pull),
        .rx_data(i2c_rx), .ack_err(i2c_ack_err), .busy(i2c_busy), .done(i2c_done)
    );

    // ---- Command FSM ----
    localparam C_IDLE    = 4'd0;
    localparam C_LEN     = 4'd1;
    localparam C_PAYLOAD = 4'd2;
    localparam C_EXEC    = 4'd3;
    localparam C_WAIT    = 4'd4;
    localparam C_RESP    = 4'd5;

    reg [3:0] cstate;
    reg [7:0] cmd;
    reg [7:0] plen;
    reg [7:0] pcount;
    reg [7:0] payload0, payload1;
    reg [7:0] resp [0:3];
    reg [2:0] resp_len;
    reg [2:0] resp_idx;
    reg       resp_active;

    wire [7:0] status_reg = {5'b0, i2c_busy, spi_busy, tx_busy};

    function [7:0] read_reg;
        input [7:0] addr;
        begin
            case (addr)
                8'h00: read_reg = reg_spi_div;
                8'h01: read_reg = reg_spi_cfg;
                8'h02: read_reg = reg_i2c_div;
                8'h03: read_reg = reg_gpio;
                8'h04: read_reg = status_reg;
                8'h05: read_reg = 8'h10;
                default: read_reg = 8'h00;
            endcase
        end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cstate      <= C_IDLE;
            cmd         <= 8'd0;
            plen        <= 8'd0;
            pcount      <= 8'd0;
            payload0    <= 8'd0;
            payload1    <= 8'd0;
            resp_len    <= 3'd0;
            resp_idx    <= 3'd0;
            resp_active <= 1'b0;
            tx_start    <= 1'b0;
            tx_data     <= 8'd0;
            spi_start   <= 1'b0;
            spi_tx      <= 8'd0;
            i2c_start   <= 1'b0;
            i2c_addr    <= 7'd0;
            i2c_rw      <= 1'b0;
            i2c_tx      <= 8'd0;
            reg_spi_div <= 8'd24;
            reg_spi_cfg <= 8'd0;
            reg_i2c_div <= 8'd124;
            reg_gpio    <= 8'd0;
        end else begin
            tx_start  <= 1'b0;
            spi_start <= 1'b0;
            i2c_start <= 1'b0;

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
                        if (pcount == 8'd0) payload0 <= rx_data;
                        else if (pcount == 8'd1) payload1 <= rx_data;
                        if (pcount == plen - 8'd1) cstate <= C_EXEC;
                        else pcount <= pcount + 8'd1;
                    end
                end
                C_EXEC: begin
                    resp_active <= 1'b1;
                    resp_idx    <= 3'd0;
                    case (cmd)
                        8'h01: begin  // PING
                            resp[0] <= 8'h81; resp[1] <= 8'd2;
                            resp[2] <= 8'h4F; resp[3] <= 8'h4B;
                            resp_len <= 3'd4;
                            cstate   <= C_RESP;
                        end
                        8'h02: begin  // WRITE_REG
                            case (payload0)
                                8'h00: reg_spi_div <= payload1;
                                8'h01: reg_spi_cfg <= payload1;
                                8'h02: reg_i2c_div <= payload1;
                                8'h03: reg_gpio    <= payload1;
                                default: begin end
                            endcase
                            resp[0] <= 8'h82; resp[1] <= 8'd0;
                            resp_len <= 3'd2;
                            cstate   <= C_RESP;
                        end
                        8'h03: begin  // READ_REG
                            resp[0] <= 8'h83; resp[1] <= 8'd1;
                            resp[2] <= read_reg(payload0);
                            resp_len <= 3'd3;
                            cstate   <= C_RESP;
                        end
                        8'h04: begin  // SPI_XFER
                            spi_tx    <= payload0;
                            spi_start <= 1'b1;
                            cstate    <= C_WAIT;
                        end
                        8'h05: begin  // I2C_WRITE
                            i2c_addr  <= payload0[6:0];
                            i2c_rw    <= 1'b0;
                            i2c_tx    <= payload1;
                            i2c_start <= 1'b1;
                            cstate    <= C_WAIT;
                        end
                        8'h06: begin  // I2C_READ
                            i2c_addr  <= payload0[6:0];
                            i2c_rw    <= 1'b1;
                            i2c_tx    <= 8'd0;
                            i2c_start <= 1'b1;
                            cstate    <= C_WAIT;
                        end
                        8'h07: begin  // GPIO_SET
                            reg_gpio <= (reg_gpio & ~payload0) | (payload1 & payload0);
                            resp[0] <= 8'h87; resp[1] <= 8'd0;
                            resp_len <= 3'd2;
                            cstate   <= C_RESP;
                        end
                        default: begin
                            resp[0] <= 8'hFF; resp[1] <= 8'h01;
                            resp_len <= 3'd2;
                            cstate   <= C_RESP;
                        end
                    endcase
                end
                C_WAIT: begin
                    if (cmd == 8'h04 && spi_done) begin
                        resp[0] <= 8'h84; resp[1] <= 8'd1; resp[2] <= spi_rx;
                        resp_len <= 3'd3;
                        cstate   <= C_RESP;
                    end else if (cmd == 8'h05 && i2c_done) begin
                        resp[0] <= 8'h85; resp[1] <= 8'd1;
                        resp[2] <= {7'b0, i2c_ack_err};
                        resp_len <= 3'd3;
                        cstate   <= C_RESP;
                    end else if (cmd == 8'h06 && i2c_done) begin
                        resp[0] <= 8'h86; resp[1] <= 8'd1; resp[2] <= i2c_rx;
                        resp_len <= 3'd3;
                        cstate   <= C_RESP;
                    end
                end
                C_RESP: begin
                    if (resp_active) begin
                        if (!tx_busy && !tx_start) begin
                            tx_data  <= resp[resp_idx];
                            tx_start <= 1'b1;
                            if (resp_idx == resp_len - 3'd1) begin
                                resp_active <= 1'b0;
                                cstate      <= C_IDLE;
                            end else begin
                                resp_idx <= resp_idx + 3'd1;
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
    assign uo_out[7:1] = {4'b0, i2c_busy, spi_busy, tx_busy};

    assign uio_out[0] = spi_sck;
    assign uio_out[1] = spi_mosi;
    assign uio_out[2] = 1'b0;
    assign uio_out[3] = spi_cs_n;
    assign uio_out[4] = 1'b0;
    assign uio_out[5] = 1'b0;
    assign uio_out[6] = reg_gpio[0];
    assign uio_out[7] = reg_gpio[1];

    assign uio_oe[0] = 1'b1;
    assign uio_oe[1] = 1'b1;
    assign uio_oe[2] = 1'b0;
    assign uio_oe[3] = 1'b1;
    assign uio_oe[4] = i2c_scl_pull;
    assign uio_oe[5] = i2c_sda_pull;
    assign uio_oe[6] = 1'b1;
    assign uio_oe[7] = 1'b1;

    wire _unused = &{ena, ui_in[7:1], uio_in[7:6], uio_in[4:3], uio_in[1:0], 1'b0};
endmodule
