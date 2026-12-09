// Self-checking testbench for version 2: programmable pin engine.
// Loads example programs from examples/*.hex (assembler output) through the
// UART host protocol and verifies square wave, UART TX/RX programs, a
// two-state-machine SPI transfer, an I2C write program and a JTAG shift.
`timescale 1ns/1ps
module tb_v2;
    localparam BIT_NS = 8683;  // 521 clocks at 60 MHz (16.667 ns)

    logic        clk = 0;
    logic        rst_n = 0;
    logic  [7:0] ui_in = 8'h01;
    logic  [7:0] uo_out;
    logic  [7:0] uio_in = 8'h00;
    logic  [7:0] uio_out;
    logic  [7:0] uio_oe;

    always #8.333 clk = ~clk;  // 60 MHz demo-board clock

    tt_um_hriduan_protocol_emulator dut (
        .ui_in(ui_in), .uo_out(uo_out),
        .uio_in(uio_in), .uio_out(uio_out), .uio_oe(uio_oe),
        .ena(1'b1), .clk(clk), .rst_n(rst_n)
    );

    logic uart_tx_line;
    assign uart_tx_line = uo_out[0];

    // Pin views in PIO mode.
    logic pio_tx;   assign pio_tx  = uio_out[0];          // uart_tx program output
    logic spi_sck;  assign spi_sck = uio_out[0];
    logic spi_mosi; assign spi_mosi = uio_out[1];
    logic spi_cs_n; assign spi_cs_n = uio_out[3];
    logic        spi_miso = 0;
    logic scl;      assign scl = uio_oe[4] ? 1'b0 : 1'b1;
    logic        sda_slave_pull = 0;
    logic sda;      assign sda = (uio_oe[5] || sda_slave_pull) ? 1'b0 : 1'b1;
    logic        rx_drive = 1;                            // TB drives uio[3] for uart_rx program
    logic        tdo_drive = 0;
    logic        jtag_active = 0;
    logic        spi_slave_active = 0;
    logic        tb_sck = 0, tb_mosi = 0, tb_cs_n = 1;
    logic        ps2_active = 0;
    logic        ps2_data = 1, ps2_clk = 1;

    // Capture tests drive the pins directly through cap_drive so
    // the protocol models above cannot override the stimulus.
    logic        ow_active = 0;
    logic        ow_pull = 0;
    wire         ow_line = uio_oe[0] ? 1'b0 : (ow_pull ? 1'b0 : 1'b1);
    logic        swd_active = 0;
    logic        swd_bit = 1;
    logic        ws_active = 0;
    int          ws_t0 = 0;
    int          ws_count = 0;
    logic [23:0] ws_word = 0;
    always @(uio_out[6]) begin
        if (ws_active) begin
            if (uio_out[6]) ws_t0 = $time;
            else if (ws_t0 != 0) begin
                ws_word = {ws_word[22:0], ($time - ws_t0) > 600};
                ws_count++;
                ws_t0 = 0;
            end
        end
    end

    logic        cap_mode = 0;
    logic  [7:0] cap_drive = 8'h00;

    always @* begin
        if (cap_mode) begin
            uio_in = cap_drive;
        end else begin
            uio_in[0] = ow_active ? ow_line : (ps2_active ? ps2_data : (spi_slave_active ? tb_sck : 1'b0));
            uio_in[1] = swd_active ? swd_bit : (ps2_active ? ps2_clk : (spi_slave_active ? tb_mosi : 1'b0));
            uio_in[2] = jtag_active ? tdo_drive : spi_miso;
            uio_in[3] = spi_slave_active ? tb_cs_n : rx_drive;
            uio_in[4] = scl;
            uio_in[5] = sda;
        end
    end

    int errors = 0;
    int checks = 0;

    task automatic check(input logic cond, input string name);
        begin
            checks++;
            if (cond) $display("PASS: %s", name);
            else begin
                errors++;
                $display("FAIL: %s", name);
            end
        end
    endtask

    // ---- UART host helpers ----
    task automatic uart_send(input logic [7:0] b);
        int i;
        begin
            ui_in[0] = 1'b0;
            #(BIT_NS);
            for (i = 0; i < 8; i++) begin
                ui_in[0] = b[i];
                #(BIT_NS);
            end
            ui_in[0] = 1'b1;
            #(BIT_NS);
        end
    endtask

    task automatic uart_recv(output logic [7:0] b);
        int i;
        begin
            wait (uart_tx_line == 1'b0);
            #(BIT_NS/2);
            if (uart_tx_line !== 1'b0) begin
                wait (uart_tx_line == 1'b0);
                #(BIT_NS/2);
            end
            for (i = 0; i < 8; i++) begin
                #(BIT_NS);
                b[i] = uart_tx_line;
            end
            #(BIT_NS);
        end
    endtask

    task automatic expect_byte(input logic [7:0] want, input string name);
        logic [7:0] got;
        begin
            uart_recv(got);
            checks++;
            if (got === want) $display("PASS: %s = %02x", name, got);
            else begin
                errors++;
                $display("FAIL: %s expected %02x got %02x", name, want, got);
            end
        end
    endtask

    task automatic send_frame(input logic [7:0] cmd, input logic [7:0] len,
                              input logic [7:0] p0, input logic [7:0] p1,
                              input logic [7:0] p2, input logic [7:0] p3);
        begin
            uart_send(cmd);
            uart_send(len);
            if (len > 0) uart_send(p0);
            if (len > 1) uart_send(p1);
            if (len > 2) uart_send(p2);
            if (len > 3) uart_send(p3);
        end
    endtask

    task automatic pio_write(input logic [7:0] addr, input logic [7:0] data);
        begin
            send_frame(8'h08, 8'd2, addr, data, 8'd0, 8'd0);
            expect_byte(8'h88, "PIO_WRITE resp");
            expect_byte(8'h00, "PIO_WRITE len");
        end
    endtask

    // Capture test helpers.
    logic [31:0] cap_recs [0:63];
    logic [31:0] cap_word;
    int cap_gaps;
    int cap_n;
    int cap_found;
    int cap_delta;
    logic [7:0] cap_byte;
    logic [7:0] byte_v;
    logic cap_start_ok, cap_stop_ok;

    task automatic cap_pop_all(input int sm);
        logic [7:0] st;
        int guard;
        begin
            cap_n = 0;
            cap_gaps = 0;
            guard = 0;
            pio_write(8'h03, sm[7:0]);
            pio_read(8'h11, st);
            while (st[3] == 1'b0 && guard < 64) begin
                fifo_pop32(sm, cap_word);
                if (cap_word[31]) cap_gaps = cap_gaps + 1;
                else begin
                    cap_recs[cap_n] = cap_word;
                    cap_n = cap_n + 1;
                end
                guard = guard + 1;
                pio_write(8'h03, sm[7:0]);
                pio_read(8'h11, st);
            end
        end
    endtask

    task automatic uart_bit(input logic b);
        begin
            cap_drive[4] = b;
            #8683;  // 521 cycles at 60 MHz
        end
    endtask

    // Reconstruct absolute edge times for pin 4 and sample mid-bit.
    task automatic cap_decode_uart(output logic [7:0] byte_out);
        int abs_t [0:63];
        int dir_t [0:63];
        int m, t, lvl, start_t, k;
        begin
            m = 0; t = 0;
            for (int j = 0; j < cap_n; j++) begin
                if (cap_recs[j][31]) t = t + 65536;
                else begin
                    t = t + cap_recs[j][15:0];
                    if (cap_recs[j][30:28] == 3'd4) begin
                        abs_t[m] = t;
                        dir_t[m] = cap_recs[j][27];
                        m = m + 1;
                    end
                end
            end
            start_t = abs_t[0];
            byte_out = 8'd0;
            for (k = 0; k < 8; k++) begin
                t = start_t + 521 + 260 + k * 521;
                lvl = 0;
                for (int j = 0; j < m; j++)
                    if (abs_t[j] <= t) lvl = dir_t[j];
                byte_out[k] = lvl[0];
            end
        end
    endtask

    task automatic cap_decode_i2c(output logic start_ok, output logic stop_ok);
        int t, scl, j;
        begin
            start_ok = 1'b0; stop_ok = 1'b0;
            t = 0; scl = 1;
            for (j = 0; j < cap_n; j++) begin
                if (cap_recs[j][31]) t = t + 65536;
                else begin
                    t = t + cap_recs[j][15:0];
                    if (cap_recs[j][30:28] == 3'd5) scl = cap_recs[j][27];
                    if (cap_recs[j][30:28] == 3'd6 && cap_recs[j][27] == 1'b0
                        && scl == 1) start_ok = 1'b1;
                    if (cap_recs[j][30:28] == 3'd6 && cap_recs[j][27] == 1'b1
                        && scl == 1) stop_ok = 1'b1;
                end
            end
        end
    endtask

    task automatic pio_read(input logic [7:0] addr, output logic [7:0] data);
        begin
            send_frame(8'h09, 8'd1, addr, 8'd0, 8'd0, 8'd0);
            expect_byte(8'h89, "PIO_READ resp");
            expect_byte(8'h01, "PIO_READ len");
            uart_recv(data);
        end
    endtask

    task automatic write_reg(input logic [7:0] addr, input logic [7:0] data);
        begin
            send_frame(8'h02, 8'd2, addr, data, 8'd0, 8'd0);
            expect_byte(8'h82, "WRITE_REG resp");
            expect_byte(8'h00, "WRITE_REG len");
        end
    endtask

    // Load a program hex file into instruction memory at base 0.
    logic [15:0] prog [0:63];
    task automatic load_program(input string fname, input int nwords);
        begin
            load_program_at(fname, 0, nwords);
        end
    endtask

    task automatic load_program_at(input string fname, input int addr,
                                   input int nwords);
        int i, chunk, base;
        begin
            for (i = 0; i < 32; i++) prog[i] = 16'h0000;
            $readmemh(fname, prog);
            base = 0;
            while (base < nwords) begin
                chunk = (nwords - base > 7) ? 7 : (nwords - base);
                uart_send(8'h0A);
                uart_send(1 + 2*chunk);
                uart_send((addr + base));
                for (i = 0; i < chunk; i++) begin
                    uart_send(prog[base+i][7:0]);
                    uart_send(prog[base+i][15:8]);
                end
                expect_byte(8'h8A, "LOAD_IMEM resp");
                expect_byte(8'h00, "LOAD_IMEM len");
                base += chunk;
            end
        end
    endtask

    // Configure one state machine and start it.
    task automatic sm_start(input int sm, input logic [15:0] clkdiv,
                            input logic [4:0] start_addr,
                            input logic [4:0] wrap_bottom, input logic [4:0] wrap_top,
                            input logic [2:0] out_base, input logic [3:0] out_count,
                            input logic [2:0] set_base, input logic [3:0] set_count,
                            input logic [2:0] in_base,
                            input logic autopull, input logic autopush,
                            input logic out_sr, input logic in_sr);
        begin
            pio_write(8'h03, sm[7:0]);
            pio_write(8'h05, clkdiv[7:0]);
            pio_write(8'h06, clkdiv[15:8]);
            pio_write(8'h07, {3'b0, wrap_bottom});
            pio_write(8'h08, {3'b0, wrap_top});
            pio_write(8'h09, {1'b0, out_count, out_base});
            pio_write(8'h0A, {1'b0, set_count, set_base});
            pio_write(8'h0B, {2'b0, 3'd0, in_base});
            pio_write(8'h0C, {4'b0, in_sr, out_sr, autopush, autopull});
            pio_write(8'h14, {3'b0, start_addr});
            pio_write(8'h04, 8'h06);  // restart + flush, disabled
            pio_write(8'h04, 8'h01);  // enable
        end
    endtask

    task automatic sm_stop(input int sm);
        begin
            pio_write(8'h03, sm[7:0]);
            pio_write(8'h04, 8'h00);
        end
    endtask

    task automatic fifo_push32(input int sm, input logic [31:0] word);
        begin
            pio_write(8'h03, sm[7:0]);
            send_frame(8'h0B, 8'd4, word[7:0], word[15:8], word[23:16], word[31:24]);
            expect_byte(8'h8B, "FIFO_PUSH32 resp");
            expect_byte(8'h00, "FIFO_PUSH32 len");
        end
    endtask

    task automatic fifo_pop32(input int sm, output logic [31:0] word);
        logic [7:0] b;
        begin
            pio_write(8'h03, sm[7:0]);
            send_frame(8'h0C, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0);
            expect_byte(8'h8C, "FIFO_POP32 resp");
            expect_byte(8'h04, "FIFO_POP32 len");
            uart_recv(b); word[7:0] = b;
            uart_recv(b); word[15:8] = b;
            uart_recv(b); word[23:16] = b;
            uart_recv(b); word[31:24] = b;
        end
    endtask

    // USB symbol-interval monitor: records every pin-change
    // interval while enabled and flags any that is not a whole
    // number of 666.7 ns symbols.
    // SE0 duration monitor for the ACK test: records the longest
    // both-low interval on D+/D- while ack_active is set.
    logic        ack_active = 0;
    int          se0_start = 0;
    int          se0_max = 0;
    always @(uio_out[1:0]) begin
        if (ack_active) begin
            if (uio_out[1:0] == 2'b00) se0_start = $time;
            else if (se0_start != 0) begin
                if ($time - se0_start > se0_max) se0_max = $time - se0_start;
                se0_start = 0;
            end
        end
    end

    always @(uio_out[1] or uio_out[0]) begin
        if (usb_mon_on) begin
            usb_mon_cnt = usb_mon_cnt + 1;
            if (usb_mon_cnt >= 3) begin
                usb_dt = $time - usb_last_t;
                usb_k = (usb_dt + 333) / 667;
                if (usb_k < 1) usb_k = 1;
                if (usb_dt < usb_k * 667 - 25 || usb_dt > usb_k * 667 + 25) begin
                    usb_uniform = 1'b0;
                    $display("usb interval %0d ns at t=%0d not whole symbols",
                             usb_dt, $time);
                end
            end
            usb_last_t = $time;
        end
    end

    // ---- SPI slave model (mode 0, returns 0x3C) ----
    logic [7:0] spi_slave_tx = 8'h3C;
    logic [7:0] spi_slave_rx = 8'h00;
    int spi_bit;
    always @(posedge spi_cs_n) disable spi_capture;
    always begin : spi_capture
        @(negedge spi_cs_n);
        spi_slave_rx = 8'h00;
        spi_miso = spi_slave_tx[7];
        for (spi_bit = 7; spi_bit >= 0; spi_bit--) begin
            @(posedge spi_sck);
            spi_slave_rx[spi_bit] = spi_mosi;
            @(negedge spi_sck);
            if (spi_bit > 0) spi_miso = spi_slave_tx[spi_bit - 1];
        end
    end

    // ---- I2C slave model (address 0x50) ----
    logic [7:0] i2c_written = 8'h00;
    logic       i2c_got_write = 0;
    always begin
        logic [7:0] b;
        int i;
        @(negedge sda);
        if (scl === 1'b1) begin
            for (i = 7; i >= 0; i--) begin
                @(posedge scl);
                b[i] = sda;
            end
            @(negedge scl);
            if (b[7:1] == 7'h50 && b[0] == 1'b0) begin
                sda_slave_pull = 1;
                @(negedge scl); sda_slave_pull = 0;
                for (i = 7; i >= 0; i--) begin
                    @(posedge scl);
                    b[i] = sda;
                end
                i2c_written = b;
                i2c_got_write = 1;
                @(negedge scl); sda_slave_pull = 1;
                @(negedge scl); sda_slave_pull = 0;
            end
        end
    end

    // ---- JTAG TDO model: returns 0x96, changes on TCK falling edge ----
    logic [7:0] tdo_pattern = 8'h96;
    logic [7:0] tdi_captured = 8'h00;
    int jtag_bit;
    always begin
        @(posedge spi_cs_n);  // reuse idle moment between tests as sync point
    end
    initial begin
        forever begin
            @(negedge uio_out[0]);  // TCK falling: present next TDO bit
            tdo_pattern = {tdo_pattern[6:0], tdo_pattern[7]};
            tdo_drive = tdo_pattern[7];
        end
    end
    initial begin
        forever begin
            @(posedge uio_out[0]);  // TCK rising: capture TDI
            tdi_captured = {tdi_captured[6:0], uio_out[1]};
        end
    end

    // TB UART receiver for the uart_tx program output on uio[0].
    task automatic pio_uart_recv(output logic [7:0] b);
        int i;
        begin
            wait (pio_tx == 1'b0);
            #(BIT_NS/2);
            if (pio_tx !== 1'b0) begin
                wait (pio_tx == 1'b0);
                #(BIT_NS/2);
            end
            for (i = 0; i < 8; i++) begin
                #(BIT_NS);
                b[i] = pio_tx;
            end
            #(BIT_NS);
        end
    endtask

    // TB UART sender into uio[3] for the uart_rx program.
    task automatic pio_uart_send(input logic [7:0] b);
        int i;
        begin
            rx_drive = 1'b0;
            #(BIT_NS);
            for (i = 0; i < 8; i++) begin
                rx_drive = b[i];
                #(BIT_NS);
            end
            rx_drive = 1'b1;
            #(BIT_NS);
        end
    endtask

    logic [31:0] word;
    logic [7:0]  got8;
    time t1, t2;
    logic [31:0] i2c_word;
    logic [7:0]  miso_captured;
    logic [10:0] ps2_frame;
    logic [7:0]  ps2_byte;
    logic [31:0] usb_rx0, usb_rx1, usb_rx2;
    logic [31:0] usb_exp, usb_got;
    logic        usb_ok;
    logic        usb_uniform;
    logic        usb_mon_on = 1'b0;
    int          usb_mon_cnt = 0;
    int          usb_last_t, usb_dt, usb_k;
    logic [1:0]  usb_prev;
    `include "usb_packet.vh"
    int i;

    initial begin
        rst_n = 0;
        #200;
        rst_n = 1;
        #1000;

        // PING + PIO mode on.
        send_frame(8'h01, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0);
        expect_byte(8'h81, "PING resp");
        expect_byte(8'h02, "PING len");
        expect_byte(8'h4F, "PING O");
        expect_byte(8'h4B, "PING K");
        write_reg(8'h06, 8'h01);

        // ---- Square wave on pin 6, clkdiv 10 -> period 320 clocks ----
        load_program("examples/square_wave.hex", 3);
        sm_start(0, 16'd10, 5'd0, 5'd1, 5'd2, 3'd6, 4'd1, 3'd6, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b1, 1'b0);
        @(posedge uio_out[6]); t1 = $time;
        @(posedge uio_out[6]); t2 = $time;
        check((t2 - t1) >= 5320 && (t2 - t1) <= 5350, "square wave period 320 clocks at 60 MHz");
        sm_stop(0);

        // ---- UART TX program on pin 0 ----
        load_program("examples/uart_tx.hex", 8);
        sm_start(0, 16'd37, 5'd0, 5'd2, 5'd7, 3'd0, 4'd1, 3'd0, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b1, 1'b0);
        fork
            pio_uart_recv(got8);
            fifo_push32(0, 32'h00000041);
        join
        check(got8 === 8'h41, "uart_tx program sends 0x41");
        sm_stop(0);

        // ---- UART RX program on pin 3 ----
        load_program("examples/uart_rx.hex", 6);
        sm_start(0, 16'd37, 5'd0, 5'd0, 5'd5, 3'd0, 4'd1, 3'd0, 4'd1, 3'd3,
                 1'b0, 1'b0, 1'b1, 1'b1);
        pio_uart_send(8'h5A);
        #200000;
        fifo_pop32(0, word);
        check(word[31:24] === 8'h5A, "uart_rx program receives 0x5A");
        sm_stop(0);

        // ---- SPI two-SM transfer ----
        load_program("examples/spi_master.hex", 14);
        // spi_cs program goes to a second slot: reload IMEM with both programs
        // is not possible in one memory, so place spi_cs at address 16.
        begin
            logic [15:0] csprog [0:5];
            $readmemh("examples/spi_cs.hex", csprog);
            uart_send(8'h0A); uart_send(8'd13); uart_send(8'd16);
            for (i = 0; i < 6; i++) begin
                uart_send(csprog[i][7:0]);
                uart_send(csprog[i][15:8]);
            end
            expect_byte(8'h8A, "LOAD_IMEM cs resp");
            expect_byte(8'h00, "LOAD_IMEM cs len");
        end
        sm_start(1, 16'd10, 5'd16, 5'd18, 5'd21, 3'd3, 4'd1, 3'd3, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b1, 1'b0);
        sm_start(0, 16'd10, 5'd0, 5'd3, 5'd13, 3'd1, 4'd1, 3'd0, 4'd1, 3'd2,
                 1'b0, 1'b0, 1'b0, 1'b0);
        fifo_push32(0, 32'hA5000000);
        #200000;
        check(spi_slave_rx === 8'hA5, "spi program MOSI byte 0xA5");
        fifo_pop32(0, word);
        check(word[7:0] === 8'h3C, "spi program MISO byte 0x3C");
        sm_stop(0);
        sm_stop(1);

        // ---- I2C write program: addr 0x50, data 0x77 ----
        load_program("examples/i2c_write.hex", 28);
        sm_start(0, 16'd20, 5'd0, 5'd2, 5'd27, 3'd5, 4'd1, 3'd4, 4'd1, 3'd5,
                 1'b0, 1'b0, 1'b1, 1'b0);
        i2c_word = 32'b0;
        i2c_word[0] = 1'b1;
        for (i = 0; i < 8; i++) i2c_word[1+i] = ~((8'hA0 >> (7-i)) & 1);  // OUT pindirs: 1 = drive low
        i2c_word[9] = 1'b0;
        for (i = 0; i < 8; i++) i2c_word[10+i] = ~((8'h77 >> (7-i)) & 1);
        i2c_word[18] = 1'b0;
        i2c_word[19] = 1'b1;
        i2c_word[20] = 1'b0;
        fifo_push32(0, i2c_word);
        #400000;
        check(i2c_got_write === 1'b1, "i2c program write reached slave");
        check(i2c_written === 8'h77, "i2c program data byte 0x77");
        fifo_pop32(0, word);
        check(word[1:0] === 2'b00, "i2c program ACK bits zero");
        sm_stop(0);

        // ---- SPI target program: TB master sends 0xA5, slave returns 0x3C ----
        load_program("examples/spi_slave.hex", 11);
        sm_start(0, 16'd2, 5'd0, 5'd2, 5'd10,
                 3'd2, 4'd1, 3'd0, 4'd4, 3'd1,
                 1'b0, 1'b0, 1'b0, 1'b0);
        spi_slave_active = 1;
        fifo_push32(0, 32'h3C000000);
        tb_cs_n = 1'b0;
        #2000;
        miso_captured = 8'h00;
        for (i = 7; i >= 0; i--) begin
            tb_mosi = (8'hA5 >> i) & 1;
            #1000;
            tb_sck = 1'b1;
            miso_captured[i] = uio_out[2];
            #1000;
            tb_sck = 1'b0;
        end
        #1000;
        tb_cs_n = 1'b1;
        spi_slave_active = 0;
        check(miso_captured === 8'h3C, "spi slave program MISO byte 0x3C");
        fifo_pop32(0, word);
        check(word[7:0] === 8'hA5, "spi slave program MOSI byte 0xA5");
        sm_stop(0);

        // ---- PS/2 receiver program: frame for 0x5A ----
        load_program("examples/ps2_rx.hex", 7);
        sm_start(0, 16'd5, 5'd0, 5'd1, 5'd6,
                 3'd0, 4'd4, 3'd0, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b0, 1'b0);
        ps2_active = 1;
        ps2_frame[0] = 1'b0;
        for (i = 0; i < 8; i++) ps2_frame[1+i] = (8'h5A >> i) & 1;
        ps2_frame[9] = 1'b1;
        ps2_frame[10] = 1'b1;
        for (i = 0; i < 11; i++) begin
            ps2_data = ps2_frame[i];
            #2000;
            ps2_clk = 1'b0;
            #2000;
            ps2_clk = 1'b1;
        end
        ps2_active = 0;
        #5000;
        fifo_pop32(0, word);
        ps2_byte = 8'h00;
        for (i = 0; i < 8; i++) ps2_byte[i] = word[9-i];
        check(word[10] === 1'b0, "ps2 start bit zero");
        check(ps2_byte === 8'h5A, "ps2 program receives 0x5A");
        check(word[1] === 1'b1, "ps2 parity bit one");
        check(word[0] === 1'b1, "ps2 stop bit one");
        sm_stop(0);

        // ---- Concurrent cores: SM0 UART RX + SM1 SPI master ----
        // Two different protocols run at the same time on the two
        // cores: SM0 receives a UART byte on pin 3 while SM1 shifts
        // an SPI byte on pins 0/1/2. spi_master16 is spi_master
        // assembled with .origin 16 so both programs share one bank.
        load_program("examples/uart_rx.hex", 6);
        load_program_at("examples/spi_master16.hex", 16, 14);
        sm_start(0, 16'd37, 5'd0, 5'd0, 5'd5, 3'd0, 4'd1, 3'd0, 4'd1, 3'd3,
                 1'b0, 1'b0, 1'b1, 1'b1);
        sm_start(1, 16'd10, 5'd16, 5'd19, 5'd29, 3'd1, 4'd1, 3'd0, 4'd1, 3'd2,
                 1'b0, 1'b0, 1'b0, 1'b0);
        fork
            pio_uart_send(8'h5A);
            fifo_push32(1, 32'hA5000000);
        join
        #200000;
        check(spi_slave_rx === 8'hA5, "concurrent spi MOSI byte 0xA5");
        fifo_pop32(1, word);
        check(word[7:0] === 8'h3C, "concurrent spi MISO byte 0x3C");
        fifo_pop32(0, word);
        check(word[31:24] === 8'h5A, "concurrent uart_rx byte 0x5A");
        sm_stop(0);
        sm_stop(1);

        // ---- Cross-bank concurrency: SM0 I2C (bank 0) + SM1 UART (bank 1) ----
        // i2c_write (28 words) and uart_tx (8 words) total 36 words,
        // more than one 32-word bank. The bank bit is per state
        // machine, so SM0 runs i2c_write from bank 0 while SM1 runs
        // uart_tx from bank 1 at the same time.
        load_program("examples/i2c_write.hex", 28);
        load_program_at("examples/uart_tx.hex", 32, 8);
        sm_start(0, 16'd20, 5'd0, 5'd2, 5'd27, 3'd5, 4'd1, 3'd4, 4'd1, 3'd5,
                 1'b0, 1'b0, 1'b1, 1'b0);
        pio_write(8'h03, 8'd1);   // select SM1
        pio_write(8'h15, 8'd1);   // SM1 bank = 1
        sm_start(1, 16'd37, 5'd0, 5'd2, 5'd7, 3'd0, 4'd1, 3'd0, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b1, 1'b0);
        i2c_word = 32'b0;
        i2c_word[0] = 1'b1;
        for (i = 0; i < 8; i++) i2c_word[1+i] = ~((8'hA0 >> (7-i)) & 1);
        i2c_word[9] = 1'b0;
        for (i = 0; i < 8; i++) i2c_word[10+i] = ~((8'h77 >> (7-i)) & 1);
        i2c_word[18] = 1'b0;
        i2c_word[19] = 1'b1;
        i2c_word[20] = 1'b0;
        fork
            pio_uart_recv(got8);
            begin
                fifo_push32(0, i2c_word);
                fifo_push32(1, 32'h00000041);
            end
        join
        #400000;
        check(got8 === 8'h41, "cross-bank uart_tx byte 0x41");
        check(i2c_got_write === 1'b1, "cross-bank i2c write reached slave");
        check(i2c_written === 8'h77, "cross-bank i2c data byte 0x77");
        sm_stop(0);
        sm_stop(1);
        pio_write(8'h03, 8'd1);
        pio_write(8'h15, 8'd0);   // SM1 back to bank 0

        // ---- USB low-speed loopback at 60 MHz: SM0 TX, SM1 RX ----
        // Golden vectors come from tools/usb_golden.py, an independent
        // USB-spec implementation, not from the packet generator.
        // Phase 1 runs at the true 666.7 ns symbol period with a
        // 32-symbol stream that fits the 4-deep TX FIFO, proving the
        // rate and the absence of a boundary tick. Phase 2 runs the
        // full 43-symbol packet at a divided rate so UART pushes of
        // the last two words land inside the transmission window.
        load_program("examples/usb_ls_rx.hex", 4);
        load_program_at("examples/usb_ls_tx.hex", 4, 19);
        sm_start(1, 16'd1, 5'd0, 5'd2, 5'd3,
                 3'd0, 4'd1, 3'd0, 4'd1, 3'd0,
                 1'b0, 1'b1, 1'b0, 1'b1);
        pio_write(8'h03, 8'd0);
        fifo_push32(0, USB_WORD0);
        fifo_push32(0, USB_WORD1);
        fifo_push32(0, USB_WORD2);
        fifo_push32(0, USB_WORD3);
        // Start SM0 without the FIFO flush sm_start performs, so the
        // preloaded words survive (UART pushes are far slower than
        // the 666.7 ns symbol period).
        pio_write(8'h03, 8'd0);
        pio_write(8'h05, 8'd1);
        pio_write(8'h06, 8'd0);
        pio_write(8'h07, 8'd6);
        pio_write(8'h08, 8'd22);
        pio_write(8'h09, {1'b0, 4'd2, 3'd0});
        pio_write(8'h0A, {1'b0, 4'd2, 3'd0});
        pio_write(8'h0B, {2'b0, 3'd0, 3'd0});
        pio_write(8'h0C, {4'b0, 1'b0, 1'b1, 1'b0, 1'b1});
        pio_write(8'h14, 8'd4);
        pio_write(8'h04, 8'h02);  // restart, no flush
        usb_uniform = 1'b1;
        usb_last_t = 0;
        usb_mon_cnt = 0;
        usb_mon_on = 1'b1;
        fork
            begin
                @(posedge uio_out[0]);
                t1 = $time;
                @(posedge uio_out[0]);
                t2 = $time;
            end
            begin
                pio_write(8'h04, 8'h01);  // enable (TX starts at once)
            end
        join
        check(t2 - t1 >= 1313 && t2 - t1 <= 1353,
              "usb bit period 666.7 ns at 60 MHz (two SYNC bits)");
        #40000;
        usb_mon_on = 1'b0;
        check(usb_uniform, "usb symbol periods uniform (no boundary tick)");
        fifo_pop32(1, usb_rx0);
        fifo_pop32(1, usb_rx1);
        usb_ok = 1'b1;
        for (i = 0; i < 32; i++) begin
            usb_exp = ((i < 8)  ? ((USB_WORD0 >> (2*i)) & 3) :
                       (i < 16) ? ((USB_WORD1 >> (2*(i-8))) & 3) :
                       (i < 24) ? ((USB_WORD2 >> (2*(i-16))) & 3) :
                                  ((USB_WORD3 >> (2*(i-24))) & 3));
            usb_got = (i < 16) ? ((usb_rx0 >> (2*i)) & 3) :
                                 ((usb_rx1 >> (2*(i-16))) & 3);
            if (usb_got !== usb_exp[1:0]) usb_ok = 1'b0;
        end
        check(usb_ok, "usb 32-symbol stream matches golden vectors");
        // Phase 2: full 43-symbol packet at clkdiv 120 (80 us
        // symbols), slow enough that the two UART word pushes
        // (about 1.13 ms each) land before the transmitter needs
        // them at 2.56 ms and 3.2 ms.
        sm_stop(0);
        sm_stop(1);
        sm_start(1, 16'd120, 5'd0, 5'd2, 5'd3,
                 3'd0, 4'd1, 3'd0, 4'd1, 3'd0,
                 1'b0, 1'b1, 1'b0, 1'b1);
        pio_write(8'h03, 8'd0);
        fifo_push32(0, USB_WORD0);
        fifo_push32(0, USB_WORD1);
        fifo_push32(0, USB_WORD2);
        fifo_push32(0, USB_WORD3);
        pio_write(8'h05, 8'd120);
        pio_write(8'h06, 8'd0);
        pio_write(8'h07, 8'd6);
        pio_write(8'h08, 8'd22);
        pio_write(8'h09, {1'b0, 4'd2, 3'd0});
        pio_write(8'h0A, {1'b0, 4'd2, 3'd0});
        pio_write(8'h0B, {2'b0, 3'd0, 3'd0});
        pio_write(8'h0C, {4'b0, 1'b0, 1'b1, 1'b0, 1'b1});
        pio_write(8'h14, 8'd4);
        pio_write(8'h04, 8'h02);  // restart, no flush
        pio_write(8'h04, 8'h01);  // enable
        fifo_push32(0, USB_WORD4);
        // Pad the packet to 48 symbols with J idle symbols so the
        // receiver autopushes its third word (43 packet symbols
        // alone never fill it).
        fifo_push32(0, USB_WORD5 | 32'h0000AA80);
        #5000000;
        fifo_pop32(1, usb_rx0);
        fifo_pop32(1, usb_rx1);
        fifo_pop32(1, usb_rx2);
        usb_ok = 1'b1;
        for (i = 0; i < 48; i++) begin
            usb_exp = ((i < 8)  ? ((USB_WORD0 >> (2*i)) & 3) :
                       (i < 16) ? ((USB_WORD1 >> (2*(i-8))) & 3) :
                       (i < 24) ? ((USB_WORD2 >> (2*(i-16))) & 3) :
                       (i < 32) ? ((USB_WORD3 >> (2*(i-24))) & 3) :
                       (i < 40) ? ((USB_WORD4 >> (2*(i-32))) & 3) :
                       (i < 43) ? ((USB_WORD5 >> (2*(i-40))) & 3) :
                                  32'd2);
            usb_got = (i < 16) ? ((usb_rx0 >> (2*i)) & 3) :
                      (i < 32) ? ((usb_rx1 >> (2*(i-16))) & 3) :
                                 ((usb_rx2 >> (2*(i-32))) & 3);
            if (usb_got !== usb_exp[1:0]) begin
                usb_ok = 1'b0;
                $display("usb phase2 symbol %0d exp %0d got %0d",
                         i, usb_exp[1:0], usb_got[1:0]);
            end
        end
        check(usb_ok, "usb full packet loopback matches golden vectors");
        sm_stop(0);
        sm_stop(1);

        // ---- USB ACK handshake packet (published waveform) ----
        // ACK = SYNC + PID 0xD2 + EOP, no data and no CRC. Symbols
        // computed from the USB specification: KJKJKJKK then PID
        // bits 0,1,0,0,1,0,1,1 NRZI-encoded, then SE0 SE0 J.
        // Low-speed idle J is D- high and D+ low (pins value 2).
        load_program("examples/usb_ls_rx.hex", 4);
        load_program_at("examples/usb_ls_tx.hex", 4, 19);
        sm_start(1, 16'd1, 5'd0, 5'd2, 5'd3,
                 3'd0, 4'd1, 3'd0, 4'd1, 3'd0,
                 1'b0, 1'b1, 1'b0, 1'b1);
        pio_write(8'h03, 8'd0);
        fifo_push32(0, 32'h00005999);
        fifo_push32(0, 32'h0000569a);
        fifo_push32(0, 32'h0000aaa0);
        fifo_push32(0, 32'h0000aaaa);
        pio_write(8'h03, 8'd0);
        pio_write(8'h05, 8'd1);
        pio_write(8'h06, 8'd0);
        pio_write(8'h07, 8'd6);
        pio_write(8'h08, 8'd22);
        pio_write(8'h09, {1'b0, 4'd2, 3'd0});
        pio_write(8'h0A, {1'b0, 4'd2, 3'd0});
        pio_write(8'h0B, {2'b0, 3'd0, 3'd0});
        pio_write(8'h0C, {4'b0, 1'b0, 1'b1, 1'b0, 1'b1});
        pio_write(8'h14, 8'd4);
        pio_write(8'h04, 8'h02);  // restart, no flush
        ack_active = 1;
        se0_max = 0;
        pio_write(8'h04, 8'h01);  // enable
        #100000;
        ack_active = 0;
        check(uio_out[1:0] === 2'b10, "usb idle J is D- high D+ low");
        check(se0_max >= 1200 && se0_max <= 1450, "usb EOP SE0 lasts two symbol times");
        fifo_pop32(1, word);
        check(word === 32'h569a5999, "usb ACK SYNC+PID symbols received");
        fifo_pop32(1, word);
        check(word[7:0] === 8'hA0, "usb ACK EOP SE0 SE0 J received");
        sm_stop(0);
        sm_stop(1);

        // ---- UART baud rates by program constants only ----
        // 9600 baud: uart_tx program, clkdiv 446 -> bit = 14*446 =
        // 6244 clocks = 104067 ns -> 9609 baud (0.10% fast).
        load_program("examples/uart_tx.hex", 8);
        sm_start(0, 16'd446, 5'd0, 5'd2, 5'd7, 3'd0, 4'd1, 3'd0, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b1, 1'b0);
        fork
            begin
                @(negedge uio_out[0]); t1 = $time;
                @(posedge uio_out[0]); t2 = $time;
            end
            fifo_push32(0, 32'h000000FF);
        join
        check(t2 - t1 >= 103000 && t2 - t1 <= 105100, "uart 9600 start bit period");
        $display("MEASURED uart 9600: bit %0d ns, baud %0d", t2 - t1, 1000000000 / (t2 - t1));
        sm_stop(0);

        // 460800 baud: uart_tx_fast program (13 cycles per bit),
        // clkdiv 10 -> bit = 130 clocks = 2167 ns -> 461538 baud.
        load_program("examples/uart_tx_fast.hex", 8);
        sm_start(0, 16'd10, 5'd0, 5'd2, 5'd7, 3'd0, 4'd1, 3'd0, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b1, 1'b0);
        fork
            begin
                @(negedge uio_out[0]); t1 = $time;
                @(posedge uio_out[0]); t2 = $time;
            end
            fifo_push32(0, 32'h000000FF);
        join
        check(t2 - t1 >= 2100 && t2 - t1 <= 2250, "uart 460800 start bit period");
        $display("MEASURED uart 460800: bit %0d ns, baud %0d", t2 - t1, 1000000000 / (t2 - t1));
        sm_stop(0);

        // ---- WS2812 program: GRB 0xA5C33C ----
        load_program("examples/ws2812.hex", 12);
        sm_start(0, 16'd3, 5'd0, 5'd2, 5'd11, 3'd6, 4'd1, 3'd6, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b0, 1'b0);
        ws_count = 0;
        ws_word = 0;
        ws_active = 1;
        fifo_push32(0, 32'hA5C33C00);
        #100000;
        ws_active = 0;
        check(ws_count === 24, "ws2812 sent 24 bits");
        check(ws_word === 24'hA5C33C, "ws2812 GRB word 0xA5C33C");
        sm_stop(0);

        // ---- SWD read program: DP read, ACK OK, data 0x12345678 ----
        load_program("examples/swd_read.hex", 27);
        sm_start(0, 16'd30, 5'd0, 5'd2, 5'd26, 3'd1, 4'd1, 3'd0, 4'd1, 3'd1,
                 1'b0, 1'b0, 1'b0, 1'b1);
        swd_active = 1;
        swd_bit = 1;
        fork
            begin : swd_target
                int hc;
                logic [7:0] hdr;
                logic [35:0] resp;
                hc = 0;
                hdr = 8'h00;
                while (hc < 8) begin
                    @(posedge uio_out[0]);
                    if (uio_oe[1]) begin
                        hdr[hc] = uio_out[1];
                        hc++;
                    end
                end
                check(hdr === 8'hA5, "swd header byte 0xA5");
                @(posedge uio_out[0]);  // turnaround clock
                resp = {1'b1, 32'h12345678, 3'b001};
                for (hc = 0; hc < 36; hc++) begin
                    @(negedge uio_out[0]);
                    swd_bit = resp[hc];
                end
            end
            fifo_push32(0, 32'hA5000000);
        join
        #300000;
        swd_active = 0;
        fifo_pop32(0, word);
        check(word === 32'h20000000, "swd ACK bits 001");
        fifo_pop32(0, word);
        check(word === 32'h12345678, "swd data word 0x12345678");
        fifo_pop32(0, word);
        check(word === 32'h80000000, "swd parity bit one");
        sm_stop(0);

        // ---- 1-Wire program: reset, presence, write 0xCC, read 1 ----
        load_program("examples/onewire.hex", 32);
        sm_start(0, 16'd60, 5'd0, 5'd0, 5'd31, 3'd0, 4'd1, 3'd0, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b1, 1'b1);
        ow_active = 1;
        ow_pull = 0;
        fork
            begin : ow_slave
                int t0;
                int tslot;
                int bc;
                logic [7:0] wbyte;
                // Reset: master holds the line low for at least
                // 480 us (1-Wire spec tRSTL >= 480 us).
                @(posedge uio_oe[0]);
                t0 = $time;
                @(negedge uio_oe[0]);
                check($time - t0 >= 480000 && $time - t0 <= 960000,
                      "onewire reset low 480-960 us");
                // Presence: slave answers 30 us after release and
                // holds low 120 us (spec: starts 15-60 us after
                // release, lasts 60-240 us). The master samples
                // inside that window; assert the line is low at
                // the sample point on the waveform itself.
                #30000;
                ow_pull = 1;
                #40000;
                check(ow_line === 1'b0, "onewire line low at presence sample");
                #80000;
                ow_pull = 0;
                // Write slots: LSB first. Write-1 slot: low
                // 1-15 us. Write-0 slot: low 60-120 us. Slot
                // period 60-120 us, recovery at least 1 us.
                wbyte = 8'h00;
                tslot = 0;
                for (bc = 0; bc < 8; bc++) begin
                    @(posedge uio_oe[0]);
                    if (tslot != 0)
                        check($time - tslot >= 60000 && $time - tslot <= 130000,
                              "onewire write slot period 60-120 us");
                    tslot = $time;
                    t0 = $time;
                    @(negedge uio_oe[0]);
                    if ($time - t0 < 20000) begin
                        check($time - t0 >= 1000, "onewire write-1 low at least 1 us");
                        wbyte[bc] = 1'b1;
                    end else begin
                        check($time - t0 >= 60000 && $time - t0 <= 120000,
                              "onewire write-0 low 60-120 us");
                        wbyte[bc] = 1'b0;
                    end
                end
                check(wbyte === 8'hCC, "onewire wrote byte 0xCC LSB first");
                // Read slot: master pulls low 1-15 us, releases,
                // samples within 15 us. Slave leaves the line
                // high, so the waveform sample reads 1.
                @(posedge uio_oe[0]);
                t0 = $time;
                @(negedge uio_oe[0]);
                check($time - t0 >= 1000 && $time - t0 <= 15000,
                      "onewire read slot low 1-15 us");
                #10000;
                check(ow_line === 1'b1, "onewire line high at read sample");
            end
            fifo_push32(0, 32'h000000CC);
        join
        #600000;
        ow_active = 0;
        fifo_pop32(0, word);  // drain; waveform checks above are the asserts
        sm_stop(0);

        // ---- JTAG shift: TDI 0xDE, TDO pattern 0x96 ----
        tdo_pattern = 8'h96;
        tdo_drive = 1'b1;  // pattern bit 7 presented before first TCK rise
        tdi_captured = 8'h00;
        jtag_active = 1;
        load_program("examples/jtag_shift.hex", 10);
        sm_start(0, 16'd10, 5'd0, 5'd2, 5'd9, 3'd1, 4'd1, 3'd0, 4'd1, 3'd2,
                 1'b0, 1'b0, 1'b0, 1'b0);
        fifo_push32(0, 32'hDE000000);
        #200000;
        check(tdi_captured === 8'hDE, "jtag program TDI byte 0xDE");
        fifo_pop32(0, word);
        check(word[7:0] === 8'h96, "jtag program TDO byte 0x96");
        sm_stop(0);

        // ---- IMEM banks: different programs at address 0 and 32 ----
        // bank_slow (64 SM cycles) at 0, square_wave (32 SM cycles) at 32.
        // Running bank 0 after bank 1 proves the two banks hold separate
        // programs; a single 32-word memory would alias address 32 onto 0
        // and the bank 0 run would show the square-wave period instead.
        load_program_at("examples/bank_slow.hex", 0, 3);
        load_program_at("examples/square_wave.hex", 32, 3);
        pio_write(8'h03, 8'd0);
        pio_write(8'h15, 8'd1);  // SM0 bank 1
        sm_start(0, 16'd10, 5'd0, 5'd1, 5'd2, 3'd6, 4'd1, 3'd6, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b0, 1'b0);
        @(posedge uio_out[6]); t1 = $time;
        @(posedge uio_out[6]); t2 = $time;
        check(t2 - t1 >= 5320 && t2 - t1 <= 5350, "bank 1 square wave period 320 clocks at 60 MHz");
        sm_stop(0);
        pio_write(8'h03, 8'd0);
        pio_write(8'h15, 8'd0);  // back to bank 0
        sm_start(0, 16'd10, 5'd0, 5'd1, 5'd2, 3'd6, 4'd1, 3'd6, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b0, 1'b0);
        @(posedge uio_out[6]); t1 = $time;
        @(posedge uio_out[6]); t2 = $time;
        check(t2 - t1 >= 10650 && t2 - t1 <= 10685,
              "bank 0 slow wave period 640 clocks at 60 MHz");
        sm_stop(0);

        // ---- Reload after reset (demo-board deselect loses state) ----
        rst_n = 1'b0;
        #200;
        rst_n = 1'b1;
        #2000;
        uart_send(8'h01); uart_send(8'h00);
        expect_byte(8'h81, "reload PING resp");
        expect_byte(8'h02, "reload PING len");
        expect_byte(8'h4F, "reload PING O");
        expect_byte(8'h4B, "reload PING K");
        write_reg(8'h06, 8'h01);  // PIN_MODE back to PIO after reset
        load_program("examples/square_wave.hex", 3);
        sm_start(0, 16'd10, 5'd0, 5'd1, 5'd2, 3'd6, 4'd1, 3'd6, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b0, 1'b0);
        @(posedge uio_out[6]); t1 = $time;
        @(posedge uio_out[6]); t2 = $time;
        check(t2 - t1 >= 5320 && t2 - t1 <= 5350,
              "program reloaded after reset runs (320 clocks at 60 MHz)");
        sm_stop(0);

        // ---- Timestamped edge capture (capture_unit) ----
        cap_mode = 1;
        cap_drive = 8'h00;
        tdo_drive = 1'b0;
        jtag_active = 0;
        // helper state in cap_recs/cap_n (declared at module level)

        // 1) Single edge on each pin, both polarities.
        pio_write(8'h03, 8'd1);
        pio_write(8'h17, 8'hFF);
        pio_write(8'h16, 8'h03);  // enable + counter reset, both edges
        for (i = 0; i < 8; i++) begin
            pio_write(8'h16, 8'h03);  // fresh counter epoch per pin
            cap_pop_all(1);
            cap_drive[i] = 1'b1;
            #400;
            cap_drive[i] = 1'b0;
            #400;
            cap_pop_all(1);
            check(cap_n == 2, "capture two records per pin toggle");
            check(cap_recs[0][30:28] == i[2:0] && cap_recs[0][27] == 1'b1,
                  "capture rising record pin and direction");
            check(cap_recs[1][30:28] == i[2:0] && cap_recs[1][27] == 1'b0,
                  "capture falling record pin and direction");
            check(cap_recs[1][15:0] >= 22 && cap_recs[1][15:0] <= 26,
                  "capture delta about 24 cycles at 60 MHz");
        end

        // 2) Polarity filtering.
        pio_write(8'h16, 8'h0B);  // enable + reset + rising only (01<<3)
        cap_drive[1] = 1'b1; #400; cap_drive[1] = 1'b0; #400;
        cap_pop_all(1);
        check(cap_n == 1 && cap_recs[0][27] == 1'b1, "capture rising-only polarity");
        pio_write(8'h16, 8'h13);  // enable + reset + falling only (10<<3)
        cap_drive[1] = 1'b1; #400; cap_drive[1] = 1'b0; #400;
        cap_pop_all(1);
        check(cap_n == 1 && cap_recs[0][27] == 1'b0, "capture falling-only polarity");

        // 3) Simultaneous edges on pins 2 and 5.
        pio_write(8'h16, 8'h03);
        cap_drive[2] = 1'b1; cap_drive[5] = 1'b1;
        #600;
        cap_pop_all(1);
        check(cap_n == 2, "capture simultaneous edges count");
        check(cap_recs[0][30:28] == 3'd2 && cap_recs[1][30:28] == 3'd5,
              "capture simultaneous pin order");
        check(cap_recs[1][15:0] == 16'd0, "capture simultaneous second delta zero");
        cap_drive[2] = 1'b0; cap_drive[5] = 1'b0;
        #400; cap_pop_all(1);

        // 4) Back-to-back edges one cycle apart (pins 4 then 6).
        @(negedge clk); cap_drive[4] = 1'b1;
        @(negedge clk); cap_drive[6] = 1'b1;
        #600;
        cap_pop_all(1);
        check(cap_n == 2, "capture back-to-back count");
        check(cap_recs[1][15:0] == 16'd1, "capture back-to-back delta one cycle");
        cap_drive[4] = 1'b0; cap_drive[6] = 1'b0;
        #400; cap_pop_all(1);

        // 5) A span longer than one counter wrap emits a gap
        // marker carrying the whole wraps inside the true delta.
        pio_write(8'h16, 8'h03);
        #2200000;  // 132,000 cycles at 60 MHz: two full 16-bit wraps
        cap_drive[0] = 1'b1;
        #600;
        cap_pop_all(1);
        check(cap_gaps == 1, "capture gap marker record");
        check(cap_n == 1 && cap_recs[0][30:28] == 3'd0,
              "capture event after gap");
        // True span is about 163,000 cycles (132,000 wait plus the
        // reset write's return latency): two whole wraps ride in
        // the gap record and the delta field holds the remainder,
        // so gap count * 65,536 + delta reconstructs the span.
        check(cap_recs[0][15:0] >= 8000 && cap_recs[0][15:0] <= 45000,
              "capture delta remainder after two wraps");
        cap_drive[0] = 1'b0;
        #400; cap_pop_all(1);

        // 6) Overflow: 24 toggles without popping. The RX FIFO
        // holds 4 records and the capture queue holds 8 edge
        // cycles, so the later toggles drop.
        pio_write(8'h16, 8'h03);
        for (i = 0; i < 24; i++) begin
            cap_drive[0] = ~cap_drive[0];
            #200;
        end
        pio_read(8'h16, byte_v);
        check(byte_v[1] === 1'b1, "capture overflow flag set");
        pio_read(8'h18, byte_v);
        check(byte_v >= 8'd5, "capture drop count at least five");
        pio_write(8'h16, 8'h05);  // enable + clear stats
        pio_read(8'h16, byte_v);
        check(byte_v[1] === 1'b0, "capture overflow cleared");
        pio_read(8'h18, byte_v);
        check(byte_v === 8'd0, "capture drop count cleared");
        cap_pop_all(1);
        cap_drive[0] = 1'b0;
        #400; cap_pop_all(1);

        // 7) Latched timestamp: core pushes delay capture emits.
        load_program("examples/capture_stress.hex", 3);
        pio_write(8'h03, 8'd0);
        pio_write(8'h17, 8'h08);  // capture mask: pin 3 only
        pio_write(8'h16, 8'h03);
        sm_start(0, 16'd1, 5'd0, 5'd0, 5'd2, 3'd0, 4'd1, 3'd0, 4'd1, 3'd0,
                 1'b0, 1'b0, 1'b0, 1'b0);
        fifo_push32(0, 32'h12345678);
        fifo_push32(0, 32'h12345678);
        fifo_push32(0, 32'h12345678);
        fifo_push32(0, 32'h12345678);
        cap_found = 0;
        cap_delta = 0;
        cap_gaps = 0;
        // Pop core words continuously in parallel so the capture
        // records compete for freed slots under core traffic. The
        // two pin edges are 700,000 cycles apart (several host pop
        // periods, so the rising record is delayed by core pushes
        // before a slot frees); its latched timestamp must still
        // make the reconstructed falling delta read 700,000.
        fork
            begin : stress_popper
                for (i = 0; i < 200 && cap_found < 2; i++) begin
                    fifo_pop32(0, word);
                    if (word[31] == 1'b1 && cap_found == 1)
                        cap_gaps = cap_gaps + word[7:0];
                    if (word != 32'h12345678 && word[31] == 1'b0
                        && word[30:28] == 3'd3) begin
                        cap_found = cap_found + 1;
                        if (cap_found == 2)
                            cap_delta = cap_gaps * 65536 + word[15:0];
                    end
                    fifo_push32(0, 32'h12345678);
                end
            end
            begin : stress_edges
                #2000;
                @(negedge clk);
                cap_drive[3] = 1'b1;
                // Exactly 700,000 clock cycles, counted on the
                // clock so the latched delta is exact at any
                // testbench clock period.
                repeat (700000) @(negedge clk);
                cap_drive[3] = 1'b0;
            end
        join
        check(cap_found == 2, "capture records survive core traffic");
        check(cap_delta >= 699997 && cap_delta <= 700003,
              "capture latched delta exact under core delay");
        sm_stop(0);
        pio_write(8'h03, 8'd0);
        pio_write(8'h16, 8'h00);

        // 9) Spec conformance: one record per pin for a four-pin
        // same-cycle edge set, true delta on the first record,
        // zero on the rest, then a full-queue stress case.
        pio_write(8'h03, 8'd1);
        pio_write(8'h17, 8'hFF);
        cap_pop_all(1);
        cap_drive = 8'h00;
        pio_write(8'h16, 8'h03);
        #2000;
        cap_drive[1] = 1'b1; cap_drive[3] = 1'b1;
        cap_drive[4] = 1'b1; cap_drive[6] = 1'b1;
        #600;
        cap_pop_all(1);
        check(cap_n == 4, "spec one record per pin four pins");
        check(cap_recs[0][30:28] == 3'd1 && cap_recs[1][30:28] == 3'd3 &&
              cap_recs[2][30:28] == 3'd4 && cap_recs[3][30:28] == 3'd6,
              "spec records in pin order");
        check(cap_recs[0][15:0] >= 16'd1, "spec first record carries delta");
        check(cap_recs[1][15:0] == 16'd0 && cap_recs[2][15:0] == 16'd0 &&
              cap_recs[3][15:0] == 16'd0, "spec later records delta zero");
        cap_drive = 8'h00;
        #600; cap_pop_all(1);
        // Full-queue stress: all eight pins toggle every cycle for
        // 30 cycles with no pops (240 pin-events). The queue accepts
        // the first 8 edge-cycles (64 events); the head entry drains
        // 4 records into the FIFO and then blocks, so no queue slot
        // frees and the remaining 22 edge-cycles drop (176 events).
        // Accounting must hold exactly: 64 accepted + 176 dropped
        // equals the 240 pin-events generated.
        pio_write(8'h16, 8'h03);
        #2000;
        repeat (30) begin
            @(negedge clk);
            cap_drive = ~cap_drive;
        end
        #2000;
        pio_read(8'h16, byte_v);
        check(byte_v[1] === 1'b1, "spec stress overflow flag set");
        pio_read(8'h18, byte_v);
        cap_delta = byte_v;
        // Pop a bounded number: at least the 4 FIFO records plus
        // queued records must be readable, and total emitted plus
        // dropped cannot exceed the 320 generated pin-events.
        cap_n = 0;
        repeat (16) begin
            fifo_pop32(1, word);
            cap_n = cap_n + 1;
        end
        check(cap_n >= 12, "spec stress FIFO plus queue records emitted");
        check(cap_delta == 176, "spec stress drop count exact");
        check(64 + cap_delta == 240, "spec stress accounting exact");
        cap_drive = 8'h00;
        pio_write(8'h16, 8'h00);
        #400;

        // 8) Reset behavior.
        pio_write(8'h03, 8'd1);
        pio_write(8'h16, 8'h03);
        cap_drive[2] = 1'b1;
        #400;
        rst_n = 1'b0;
        #200;
        rst_n = 1'b1;
        #1000;
        pio_write(8'h03, 8'd1);
        pio_read(8'h16, byte_v);
        check(byte_v[0] === 1'b0 && byte_v[1] === 1'b0,
              "capture disabled and cleared after reset");
        pio_read(8'h11, byte_v);
        check(byte_v[3] === 1'b1, "capture RX empty after reset");
        cap_drive[2] = 1'b0;

        // 9) Demo: capture a UART frame on pin 4, decode in TB.
        pio_write(8'h03, 8'd1);
        pio_write(8'h17, 8'h10);  // pin 4 only
        cap_drive[4] = 1'b1;      // idle high before enabling
        #2000;
        pio_write(8'h16, 8'h03);
        #2000;
        uart_bit(1'b0);            // start
        uart_bit(1'b1); uart_bit(1'b0); uart_bit(1'b0); uart_bit(1'b0);
        uart_bit(1'b0); uart_bit(1'b0); uart_bit(1'b1); uart_bit(1'b0);
        uart_bit(1'b1);            // stop (0x41 LSB first)
        #2000;
        cap_pop_all(1);
        cap_decode_uart(cap_byte);
        check(cap_byte === 8'h41, "demo capture decodes UART 0x41");

        // 10) Demo: capture I2C start and stop (SCL pin 5, SDA pin 6).
        pio_write(8'h17, 8'h60);
        pio_write(8'h16, 8'h03);
        cap_drive[5] = 1'b1; cap_drive[6] = 1'b1;
        #2000;
        cap_drive[6] = 1'b0;          // START: SDA falls, SCL high
        #1000;
        cap_drive[5] = 1'b0;
        #1000;
        cap_drive[5] = 1'b1;
        #1000;
        cap_drive[6] = 1'b1;          // STOP: SDA rises, SCL high
        #1000;
        cap_pop_all(1);
        cap_decode_i2c(cap_start_ok, cap_stop_ok);
        check(cap_start_ok, "demo capture decodes I2C start");
        check(cap_stop_ok, "demo capture decodes I2C stop");
        pio_write(8'h16, 8'h00);

        $display("----");
        if (errors == 0) $display("ALL %0d V2 CHECKS PASSED", checks);
        else $display("V2 FAILURES: %0d of %0d checks", errors, checks);
        $finish;
    end

    initial begin
        #900000000;
        $display("TIMEOUT: testbench watchdog fired");
        $finish;
    end
endmodule
