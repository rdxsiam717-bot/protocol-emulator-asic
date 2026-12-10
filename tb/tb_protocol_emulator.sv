// Self-checking testbench for tt_um_hriduan_protocol_emulator.
// Clock 60 MHz (demo board). UART bit period = 521 clocks = 8683 ns.
// Tests: PING, register write/read, SPI transfer with slave model,
// I2C write and read with slave model, GPIO set, bad command.
`timescale 1ns/1ps
module tb_protocol_emulator;
    int BIT_NS = 8683;
    int t_scl1 = 0;
    int t_scl2 = 0;  // 521 clocks at 60 MHz; test changes it for the 50 MHz divider

    logic        clk = 0;
    logic        rst_n = 0;
    logic  [7:0] ui_in = 8'h01;   // UART RX idle high
    logic [7:0] uo_out;
    logic  [7:0] uio_in = 8'h00;
    logic [7:0] uio_out;
    logic [7:0] uio_oe;

    always #8.333 clk = ~clk;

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
    int       spi_mode = 0;
    // Mode 3 slave: SCK idles high, MOSI sampled on rising edge,
    // MISO changes on falling edge.
    always @(negedge spi_cs_n) begin
        if (spi_mode == 3) begin
            spi_slave_rx = 8'h00;
            for (spi_bit = 7; spi_bit >= 0; spi_bit = spi_bit - 1) begin
                @(negedge spi_sck);
                spi_miso = spi_slave_tx[spi_bit];
                @(posedge spi_sck);
                spi_slave_rx[spi_bit] = spi_mosi;
            end
        end else if (spi_mode == 1) begin
            // Mode 1: idle low, data changes on rising, sampled on falling.
            spi_slave_rx = 8'h00;
            for (spi_bit = 7; spi_bit >= 0; spi_bit = spi_bit - 1) begin
                @(posedge spi_sck);
                spi_miso = spi_slave_tx[spi_bit];
                @(negedge spi_sck);
                spi_slave_rx[spi_bit] = spi_mosi;
            end
        end else if (spi_mode == 2) begin
            // Mode 2: idle high, sampled on falling, changes on rising.
            spi_slave_rx = 8'h00;
            spi_miso = spi_slave_tx[7];
            for (spi_bit = 7; spi_bit >= 0; spi_bit = spi_bit - 1) begin
                @(negedge spi_sck);
                spi_slave_rx[spi_bit] = spi_mosi;
                @(posedge spi_sck);
                if (spi_bit > 0) spi_miso = spi_slave_tx[spi_bit - 1];
            end
        end
    end
    always @(negedge spi_cs_n) begin
        if (spi_mode == 0) begin
        spi_miso = spi_slave_tx[7];
        spi_slave_rx = 8'h00;
        for (spi_bit = 7; spi_bit >= 0; spi_bit = spi_bit - 1) begin
            @(posedge spi_sck);
            spi_slave_rx[spi_bit] = spi_mosi;
            @(negedge spi_sck);
            if (spi_bit > 0) spi_miso = spi_slave_tx[spi_bit - 1];
        end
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

        // SPI mode 3 (CPOL=1, CPHA=1): XFER 0xA5, slave returns 0x3C
        uart_send(8'h02); uart_send(8'h02); uart_send(8'h01); uart_send(8'h03);
        expect_byte(8'h82, "SPI_CFG mode3 resp");
        expect_byte(8'h00, "SPI_CFG mode3 len");
        spi_mode = 3;
        uart_send(8'h04); uart_send(8'h01); uart_send(8'hA5);
        expect_byte(8'h84, "SPI mode3 resp");
        expect_byte(8'h01, "SPI mode3 len");
        expect_byte(8'h3C, "SPI mode3 rx data");
        checks = checks + 1;
        if (spi_slave_rx !== 8'hA5) begin
            $display("FAIL: SPI mode3 slave saw %02x, expected a5", spi_slave_rx);
            errors = errors + 1;
        end else $display("PASS: SPI mode3 slave saw a5");
        spi_mode = 0;
        uart_send(8'h02); uart_send(8'h02); uart_send(8'h01); uart_send(8'h00);
        expect_byte(8'h82, "SPI_CFG mode0 resp");
        expect_byte(8'h00, "SPI_CFG mode0 len");

        // SPI mode 1 (CPOL=0, CPHA=1)
        uart_send(8'h02); uart_send(8'h02); uart_send(8'h01); uart_send(8'h02);
        expect_byte(8'h82, "SPI_CFG mode1 resp");
        expect_byte(8'h00, "SPI_CFG mode1 len");
        spi_mode = 1;
        uart_send(8'h04); uart_send(8'h01); uart_send(8'hA5);
        expect_byte(8'h84, "SPI mode1 resp");
        expect_byte(8'h01, "SPI mode1 len");
        expect_byte(8'h3C, "SPI mode1 rx data");
        checks = checks + 1;
        if (spi_slave_rx !== 8'hA5) begin
            $display("FAIL: SPI mode1 slave saw %02x, expected a5", spi_slave_rx);
            errors = errors + 1;
        end else $display("PASS: SPI mode1 slave saw a5");

        // SPI mode 2 (CPOL=1, CPHA=0)
        uart_send(8'h02); uart_send(8'h02); uart_send(8'h01); uart_send(8'h01);
        expect_byte(8'h82, "SPI_CFG mode2 resp");
        expect_byte(8'h00, "SPI_CFG mode2 len");
        spi_mode = 2;
        uart_send(8'h04); uart_send(8'h01); uart_send(8'hA5);
        expect_byte(8'h84, "SPI mode2 resp");
        expect_byte(8'h01, "SPI mode2 len");
        expect_byte(8'h3C, "SPI mode2 rx data");
        checks = checks + 1;
        if (spi_slave_rx !== 8'hA5) begin
            $display("FAIL: SPI mode2 slave saw %02x, expected a5", spi_slave_rx);
            errors = errors + 1;
        end else $display("PASS: SPI mode2 slave saw a5");
        spi_mode = 0;
        uart_send(8'h02); uart_send(8'h02); uart_send(8'h01); uart_send(8'h00);
        expect_byte(8'h82, "SPI_CFG restore resp");
        expect_byte(8'h00, "SPI_CFG restore len");

        // I2C at 400 kHz: divider 37 -> period 4*38 = 152 clocks = 2533 ns
        uart_send(8'h02); uart_send(8'h02); uart_send(8'h02); uart_send(8'd37);
        expect_byte(8'h82, "I2C_DIV 400k resp");
        expect_byte(8'h00, "I2C_DIV 400k len");
        i2c_got_write = 0;
        fork
            begin
                @(posedge scl); t_scl1 = $time;
                @(posedge scl); t_scl2 = $time;
            end
            begin
                uart_send(8'h05); uart_send(8'h02); uart_send(8'h50); uart_send(8'h99);
            end
        join
        expect_byte(8'h85, "I2C 400k resp");
        expect_byte(8'h01, "I2C 400k len");
        expect_byte(8'h00, "I2C 400k ack ok");
        checks = checks + 1;
        if (!i2c_got_write || i2c_written !== 8'h99) begin
            $display("FAIL: I2C 400k slave wrote %02x got=%0d", i2c_written, i2c_got_write);
            errors = errors + 1;
        end else $display("PASS: I2C 400k slave stored 99");
        checks = checks + 1;
        if (t_scl2 - t_scl1 < 2400 || t_scl2 - t_scl1 > 2700) begin
            $display("FAIL: I2C 400k SCL period %0d ns", t_scl2 - t_scl1);
            errors = errors + 1;
        end else $display("PASS: I2C 400k SCL period %0d ns", t_scl2 - t_scl1);
        uart_send(8'h02); uart_send(8'h02); uart_send(8'h02); uart_send(8'd149);
        expect_byte(8'h82, "I2C_DIV restore resp");
        expect_byte(8'h00, "I2C_DIV restore len");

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

        // Baud divider: switch to 434 (50 MHz / 115200) to prove the
        // host-programmable divider commits while idle.
        uart_send(8'h02); uart_send(8'h02); uart_send(8'h07); uart_send(8'hB2);
        expect_byte(8'h82, "BAUD_L write resp");
        expect_byte(8'h00, "BAUD_L write len");
        uart_send(8'h02); uart_send(8'h02); uart_send(8'h08); uart_send(8'h01);
        expect_byte(8'h82, "BAUD_H write resp");
        expect_byte(8'h00, "BAUD_H write len");
        #50000;  // let the divider commit while the link is idle
        BIT_NS = 7233;  // 434 clocks at 60 MHz
        uart_send(8'h01); uart_send(8'h00);
        expect_byte(8'h81, "PING at 434 divider resp");
        expect_byte(8'h02, "PING at 434 divider len");
        expect_byte(8'h4F, "PING at 434 divider O");
        expect_byte(8'h4B, "PING at 434 divider K");
        uart_send(8'h03); uart_send(8'h01); uart_send(8'h07);
        expect_byte(8'h83, "BAUD_L read resp");
        expect_byte(8'h01, "BAUD_L read len");
        expect_byte(8'hB2, "BAUD_L read value");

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
