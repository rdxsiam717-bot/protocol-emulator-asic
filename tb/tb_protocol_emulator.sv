// Self-checking testbench for tt_um_hriduan_protocol_emulator.
// Clock 50 MHz. UART bit period = 434 clocks = 8680 ns.
// Tests: PING, register write/read, SPI transfer with slave model,
// I2C write and read with slave model, GPIO set, bad command.
`timescale 1ns/1ps
module tb_protocol_emulator;
    int BIT_NS = 8680;  // 434 clocks at 50 MHz; test changes it for the 60 MHz divider

    logic        clk = 0;
    logic        rst_n = 0;
    logic  [7:0] ui_in = 8'h01;   // UART RX idle high
    logic [7:0] uo_out;
    logic  [7:0] uio_in = 8'h00;
    logic [7:0] uio_out;
    logic [7:0] uio_oe;

    always #10 clk = ~clk;

    tt_um_hriduan_protocol_emulator dut (
        .ui_in(ui_in), .uo_out(uo_out),
        .uio_in(uio_in), .uio_out(uio_out), .uio_oe(uio_oe),
        .ena(1'b1), .clk(clk), .rst_n(rst_n)
    );

    logic uart_tx_line;
    assign uart_tx_line = uo_out[0];
    logic spi_sck;
    assign spi_sck = uio_out[0];
    logic spi_mosi;
    assign spi_mosi = uio_out[1];
    logic spi_cs_n;
    assign spi_cs_n = uio_out[3];
    logic  spi_miso = 0;

    // I2C wired-AND bus with pullups.
    logic scl;
    assign scl = uio_oe[4] ? 1'b0 : 1'b1;
    logic  sda_slave_pull = 0;
    logic sda;
    assign sda = (uio_oe[5] || sda_slave_pull) ? 1'b0 : 1'b1;

    always @* begin
        uio_in[2] = spi_miso;
        uio_in[4] = scl;
        uio_in[5] = sda;
    end

    integer errors = 0;
    integer checks = 0;

    // ---------- UART tasks ----------
    task uart_send(input [7:0] b);
        integer i;
        begin
            ui_in[0] = 1'b0; #(BIT_NS);
            for (i = 0; i < 8; i = i + 1) begin
                ui_in[0] = b[i]; #(BIT_NS);
            end
            ui_in[0] = 1'b1; #(BIT_NS);
        end
    endtask

    task uart_recv(output [7:0] b);
        integer i;
        begin
            wait (uart_tx_line == 1'b0);
            #(BIT_NS/2);
            if (uart_tx_line !== 1'b0) begin
                $display("FAIL: false start bit");
                errors = errors + 1;
            end
            for (i = 0; i < 8; i = i + 1) begin
                #(BIT_NS);
                b[i] = uart_tx_line;
            end
            #(BIT_NS);
            if (uart_tx_line !== 1'b1) begin
                $display("FAIL: missing stop bit");
                errors = errors + 1;
            end
        end
    endtask

    task expect_byte(input [7:0] want, input [255:0] name);
        logic [7:0] got;
        begin
            uart_recv(got);
            checks = checks + 1;
            if (got !== want) begin
                $display("FAIL: %0s expected %02x got %02x", name, want, got);
                errors = errors + 1;
            end else begin
                $display("PASS: %0s = %02x", name, got);
            end
        end
    endtask

    // ---------- SPI slave model (mode 0, returns 0x3C) ----------
    logic [7:0] spi_slave_tx = 8'h3C;
    logic [7:0] spi_slave_rx = 8'h00;
    integer   spi_bit;
    always @(negedge spi_cs_n) begin
        spi_miso = spi_slave_tx[7];
        spi_slave_rx = 8'h00;
        for (spi_bit = 7; spi_bit >= 0; spi_bit = spi_bit - 1) begin
            @(posedge spi_sck);
            spi_slave_rx[spi_bit] = spi_mosi;
            @(negedge spi_sck);
            if (spi_bit > 0) spi_miso = spi_slave_tx[spi_bit - 1];
        end
    end

    // ---------- I2C slave model (address 0x50) ----------
    // ACKs its address, stores one written byte, returns 0x5A on read.
    logic [7:0] i2c_written = 8'h00;
    logic       i2c_got_write = 0;
    initial begin : i2c_slave
        logic [7:0] b;
        integer i;
        forever begin
            // Wait for START: SDA falls while SCL high.
            @(negedge sda);
            if (scl === 1'b1) begin
                // Read address byte.
                b = 8'h00;
                for (i = 7; i >= 0; i = i - 1) begin
                    @(posedge scl);
                    b[i] = sda;
                end
                if (b[7:1] == 7'h50) begin
                    // ACK.
                    @(negedge scl); sda_slave_pull = 1;
                    @(negedge scl); sda_slave_pull = 0;
                    if (b[0] == 1'b0) begin
                        // Write: read data byte, then ACK.
                        b = 8'h00;
                        for (i = 7; i >= 0; i = i - 1) begin
                            @(posedge scl);
                            b[i] = sda;
                        end
                        i2c_written = b;
                        i2c_got_write = 1;
                        @(negedge scl); sda_slave_pull = 1;
                        @(negedge scl); sda_slave_pull = 0;
                    end else begin
                        // Read: send 0x5A, then release for master NACK.
                        b = 8'h5A;
                        for (i = 7; i >= 0; i = i - 1) begin
                            sda_slave_pull = ~b[i];
                            @(posedge scl);
                            @(negedge scl);
                        end
                        sda_slave_pull = 0;
                        @(posedge scl);   // NACK clock
                        @(negedge scl);
                    end
                end
            end
        end
    end

    // ---------- Test sequence ----------
    initial begin
        #100 rst_n = 1;
        #1000;

        // PING
        uart_send(8'h01); uart_send(8'h00);
        expect_byte(8'h81, "PING resp cmd");
        expect_byte(8'h02, "PING resp len");
        expect_byte(8'h4F, "PING 'O'");
        expect_byte(8'h4B, "PING 'K'");

        // WRITE_REG SPI_DIV = 4, then READ_REG
        uart_send(8'h02); uart_send(8'h02); uart_send(8'h00); uart_send(8'h04);
        expect_byte(8'h82, "WRITE_REG resp");
        expect_byte(8'h00, "WRITE_REG len");
        uart_send(8'h03); uart_send(8'h01); uart_send(8'h00);
        expect_byte(8'h83, "READ_REG resp");
        expect_byte(8'h01, "READ_REG len");
        expect_byte(8'h04, "READ_REG SPI_DIV");

        // READ VERSION
        uart_send(8'h03); uart_send(8'h01); uart_send(8'h05);
        expect_byte(8'h83, "VERSION resp");
        expect_byte(8'h01, "VERSION len");
        expect_byte(8'h20, "VERSION value");

        // SPI_XFER 0xA5, slave returns 0x3C
        uart_send(8'h04); uart_send(8'h01); uart_send(8'hA5);
        expect_byte(8'h84, "SPI resp");
        expect_byte(8'h01, "SPI len");
        expect_byte(8'h3C, "SPI rx data");
        checks = checks + 1;
        if (spi_slave_rx !== 8'hA5) begin
            $display("FAIL: SPI slave saw %02x, expected a5", spi_slave_rx);
            errors = errors + 1;
        end else $display("PASS: SPI slave saw a5");

        // I2C_WRITE addr 0x50 data 0x77
        uart_send(8'h05); uart_send(8'h02); uart_send(8'h50); uart_send(8'h77);
        expect_byte(8'h85, "I2C_WRITE resp");
        expect_byte(8'h01, "I2C_WRITE len");
        expect_byte(8'h00, "I2C_WRITE ack ok");
        checks = checks + 1;
        if (!i2c_got_write || i2c_written !== 8'h77) begin
            $display("FAIL: I2C slave wrote %02x got=%0d", i2c_written, i2c_got_write);
            errors = errors + 1;
        end else $display("PASS: I2C slave stored 77");

        // I2C_READ addr 0x50 -> 0x5A
        uart_send(8'h06); uart_send(8'h01); uart_send(8'h50);
        expect_byte(8'h86, "I2C_READ resp");
        expect_byte(8'h01, "I2C_READ len");
        expect_byte(8'h5A, "I2C_READ data");

        // I2C_WRITE to absent address 0x51 -> NACK status 1
        uart_send(8'h05); uart_send(8'h02); uart_send(8'h51); uart_send(8'h00);
        expect_byte(8'h85, "I2C NACK resp");
        expect_byte(8'h01, "I2C NACK len");
        expect_byte(8'h01, "I2C NACK status");

        // GPIO_SET mask=0x03 value=0x02 -> uio[7]=1, uio[6]=0
        uart_send(8'h07); uart_send(8'h02); uart_send(8'h03); uart_send(8'h02);
        expect_byte(8'h87, "GPIO resp");
        expect_byte(8'h00, "GPIO len");
        #1000;
        checks = checks + 1;
        if (uio_out[7] !== 1'b1 || uio_out[6] !== 1'b0) begin
            $display("FAIL: GPIO pins %b%b", uio_out[7], uio_out[6]);
            errors = errors + 1;
        end else $display("PASS: GPIO pins");

        // Bad command -> FF 01
        uart_send(8'h42); uart_send(8'h00);
        expect_byte(8'hFF, "BAD resp");
        expect_byte(8'h01, "BAD code");

        // Baud divider: switch to 521 (60 MHz / 115200 on the demo board)
        uart_send(8'h02); uart_send(8'h02); uart_send(8'h07); uart_send(8'h09);
        expect_byte(8'h82, "BAUD_L write resp");
        expect_byte(8'h00, "BAUD_L write len");
        uart_send(8'h02); uart_send(8'h02); uart_send(8'h08); uart_send(8'h02);
        expect_byte(8'h82, "BAUD_H write resp");
        expect_byte(8'h00, "BAUD_H write len");
        BIT_NS = 521 * 20;
        uart_send(8'h01); uart_send(8'h00);
        expect_byte(8'h81, "PING at 60 MHz divider resp");
        expect_byte(8'h02, "PING at 60 MHz divider len");
        expect_byte(8'h4F, "PING at 60 MHz divider O");
        expect_byte(8'h4B, "PING at 60 MHz divider K");
        uart_send(8'h03); uart_send(8'h01); uart_send(8'h07);
        expect_byte(8'h83, "BAUD_L read resp");
        expect_byte(8'h01, "BAUD_L read len");
        expect_byte(8'h09, "BAUD_L read value");

        $display("----");
        if (errors == 0) $display("ALL %0d CHECKS PASSED", checks);
        else $display("%0d ERRORS in %0d checks", errors, checks);
        $finish;
    end

    initial begin
        #200000000;
        $display("FAIL: global timeout");
        $finish;
    end
endmodule
