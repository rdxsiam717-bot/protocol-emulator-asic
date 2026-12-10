// Random constrained-verification harness. Loads one case from
// rand_case.txt + rand_stim.txt (written by tools/rand_verify),
// runs a fixed stimulus window, and logs pin changes, control
// event cycle offsets, RX FIFO contents and capture statistics
// for lockstep comparison against the Python reference model.
`timescale 1ns/1ps
module tb_rand;
    localparam BIT_NS = 8683;
    logic clk = 0;
    logic rst_n = 0;
    logic [7:0] ui_in = 8'h01;
    logic [7:0] uo_out;
    logic [7:0] uio_in = 8'h00;
    logic [7:0] uio_out;
    logic [7:0] uio_oe;
    always #8.333 clk = ~clk;

    tt_um_hriduan_protocol_emulator dut (
        .ui_in(ui_in), .uo_out(uo_out),
        .uio_in(uio_in), .uio_out(uio_out), .uio_oe(uio_oe),
        .ena(1'b1), .clk(clk), .rst_n(rst_n)
    );
    wire uart_tx_line = uo_out[0];

    longint cyc = 0;
    always @(posedge clk) if (rst_n) cyc <= cyc + 1;

    // Control-event probes (cycle when the signal is first seen high
    // or changes, sampled just after the posedge).
    longint ev_r0 = -1, ev_r1 = -1, ev_cap0 = -1, ev_cap1 = -1;
    longint ev_dis0 = -1, ev_dis1 = -1, ev_capdis0 = -1, ev_capdis1 = -1;
    logic p_r0=0,p_r1=0,p_c0=0,p_c1=0,p_e0=0,p_e1=0;
    always @(posedge clk) begin
        #1;
        if (dut.u_pio.sm_restart[0] && !p_r0) ev_r0 = cyc;
        if (dut.u_pio.sm_restart[1] && !p_r1) ev_r1 = cyc;
        if (dut.u_pio.cap_enable[0] && !p_c0) ev_cap0 = cyc;
        if (dut.u_pio.cap_enable[1] && !p_c1) ev_cap1 = cyc;
        if (!dut.u_pio.cap_enable[0] && p_c0) ev_capdis0 = cyc;
        if (!dut.u_pio.cap_enable[1] && p_c1) ev_capdis1 = cyc;
        if (!dut.u_pio.sm_enable[0] && p_e0) ev_dis0 = cyc;
        if (!dut.u_pio.sm_enable[1] && p_e1) ev_dis1 = cyc;
        p_r0 = dut.u_pio.sm_restart[0]; p_r1 = dut.u_pio.sm_restart[1];
        p_c0 = dut.u_pio.cap_enable[0]; p_c1 = dut.u_pio.cap_enable[1];
        p_e0 = dut.u_pio.sm_enable[0]; p_e1 = dut.u_pio.sm_enable[1];
    end

    logic [15:0] prog [0:1][0:31];

    task automatic uart_send(input logic [7:0] b);
        int i;
        begin
            ui_in[0] = 1'b0; #(BIT_NS);
            for (i = 0; i < 8; i++) begin ui_in[0] = b[i]; #(BIT_NS); end
            ui_in[0] = 1'b1; #(BIT_NS);
        end
    endtask

    task automatic uart_recv(output logic [7:0] b);
        int i;
        begin
            wait (uart_tx_line == 1'b0);
            #(BIT_NS/2);
            for (i = 0; i < 8; i++) begin #(BIT_NS); b[i] = uart_tx_line; end
            #(BIT_NS);
        end
    endtask

    task automatic cmd2(input logic [7:0] cmd, input logic [7:0] p0, input logic [7:0] p1);
        logic [7:0] r0, r1;
        begin
            uart_send(cmd); uart_send(8'd2); uart_send(p0); uart_send(p1);
            uart_recv(r0); uart_recv(r1);
        end
    endtask

    task automatic pio_write(input logic [7:0] a, input logic [7:0] d);
        cmd2(8'h08, a, d);
    endtask

    task automatic pio_read(input logic [7:0] a, output logic [7:0] d);
        logic [7:0] r0, r1;
        begin
            uart_send(8'h09); uart_send(8'd1); uart_send(a);
            uart_recv(r0); uart_recv(r1); uart_recv(d);
        end
    endtask

    task automatic fifo_push(input int sm, input logic [31:0] w);
        logic [7:0] r0, r1;
        begin
            pio_write(8'h03, sm[7:0]);
            uart_send(8'h0B); uart_send(8'd4);
            uart_send(w[7:0]); uart_send(w[15:8]); uart_send(w[23:16]); uart_send(w[31:24]);
            uart_recv(r0); uart_recv(r1);
        end
    endtask

    task automatic fifo_pop(input int sm, output logic [31:0] w, output logic ok);
        logic [7:0] r0, r1, b0, b1, b2, b3;
        begin
            uart_send(8'h0C); uart_send(8'd0);
            uart_recv(r0); uart_recv(r1);
            uart_recv(b0); uart_recv(b1); uart_recv(b2); uart_recv(b3);
            w = {b3, b2, b1, b0};
            ok = (r1 == 8'd4);
        end
    endtask

    task automatic load_bank(input int bank);
        int i, j, chunk;
        logic [7:0] r0, r1;
        begin
            i = 0;
            while (i < 32) begin
                chunk = (32 - i > 7) ? 7 : 32 - i;
                uart_send(8'h0A); uart_send(1 + 2*chunk); uart_send(bank*32 + i);
                for (j = 0; j < chunk; j++) begin
                    uart_send(prog[bank][i+j][7:0]); uart_send(prog[bank][i+j][15:8]);
                end
                uart_recv(r0); uart_recv(r1);
                i += chunk;
            end
        end
    endtask

    task automatic cfg_sm(input int sm, input int bank, input int clkdiv,
        input int wb, input int wt, input int ob, input int oc,
        input int sb, input int sc, input int ib, input int jp,
        input int apull, input int apush, input int osr, input int isr,
        input int start, input int thresh);
        begin
            pio_write(8'h03, sm[7:0]);
            pio_write(8'h05, clkdiv[7:0]);
            pio_write(8'h06, clkdiv[15:8]);
            pio_write(8'h07, wb[7:0]);
            pio_write(8'h08, wt[7:0]);
            pio_write(8'h09, (oc[3:0] << 3) | ob[2:0]);
            pio_write(8'h0A, (sc[3:0] << 3) | sb[2:0]);
            pio_write(8'h0B, (jp[2:0] << 3) | ib[2:0]);
            pio_write(8'h0C, (isr[0] << 3) | (osr[0] << 2) | (apush[0] << 1) | apull[0]);
            pio_write(8'h0D, thresh[7:0]);
            pio_write(8'h14, start[7:0]);
            pio_write(8'h15, bank[7:0]);
        end
    endtask

    int fd, code, nwin, i, j, tmpi;
    logic [31:0] tmpw;
    int smc [0:1][0:15];
    int capc [0:1][0:2];
    int txcnt [0:1];
    logic [31:0] txw [0:1][0:7];
    logic [7:0] stim [0:200000];
    logic [31:0] w;
    logic ok;
    logic [7:0] bv;
    longint w0, ts0;
    logic [7:0] last_out, last_oe;
    int guard;

    initial begin
        fd = $fopen("rand_case.txt", "r");
        code = $fscanf(fd, "%d\n", nwin);
        for (i = 0; i < 2; i++)
            for (j = 0; j < 16; j++) begin code = $fscanf(fd, "%d", tmpi); smc[i][j] = tmpi; end
        for (i = 0; i < 2; i++)
            for (j = 0; j < 3; j++) begin code = $fscanf(fd, "%d", tmpi); capc[i][j] = tmpi; end
        for (i = 0; i < 2; i++) begin
            code = $fscanf(fd, "%d", tmpi); txcnt[i] = tmpi;
            for (j = 0; j < txcnt[i]; j++) begin code = $fscanf(fd, "%h", tmpw); txw[i][j] = tmpw; end
        end
        for (i = 0; i < 2; i++)
            for (j = 0; j < 32; j++) begin code = $fscanf(fd, "%h", tmpw); prog[i][j] = tmpw[15:0]; end
        $fclose(fd);
        fd = $fopen("rand_stim.txt", "r");
        for (i = 0; i < nwin; i++) begin code = $fscanf(fd, "%h", tmpw); stim[i] = tmpw[7:0]; end
        $fclose(fd);

        repeat (10) @(posedge clk);
        rst_n = 1;
        repeat (50) @(posedge clk);
        cmd2(8'h02, 8'h06, 8'h01);  // PIN_MODE=1
        load_bank(0);
        load_bank(1);
        for (i = 0; i < 2; i++)
            cfg_sm(i, smc[i][0], smc[i][1], smc[i][2], smc[i][3], smc[i][4],
                   smc[i][5], smc[i][6], smc[i][7], smc[i][8], smc[i][9],
                   smc[i][10], smc[i][11], smc[i][12], smc[i][13], smc[i][14], smc[i][15]);
        for (i = 0; i < 2; i++)
            for (j = 0; j < txcnt[i]; j++) fifo_push(i, txw[i][j]);
        for (i = 0; i < 2; i++) begin
            pio_write(8'h03, i[7:0]);
            pio_write(8'h17, capc[i][1][7:0]);
            if (capc[i][0]) pio_write(8'h16, (capc[i][2][1:0] << 3) | 8'h01);
        end
        pio_write(8'h03, 8'd0); pio_write(8'h04, 8'h03);
        pio_write(8'h03, 8'd1); pio_write(8'h04, 8'h03);

        // Window: align to a posedge, then step cycles.
        @(posedge clk); #1;
        w0 = cyc; ts0 = dut.u_pio.ts_counter;
        last_out = uio_out; last_oe = uio_oe;
        $display("INIT %02x %02x", uio_out, uio_oe);
        for (i = 0; i < nwin; i++) begin
            @(negedge clk); uio_in = stim[i];
            @(posedge clk); #1;
            if (uio_out !== last_out || uio_oe !== last_oe) begin
                $display("PIN %0d %02x %02x", i, uio_out, uio_oe);
                last_out = uio_out; last_oe = uio_oe;
            end
        end
        $display("EV %0d %0d %0d %0d %0d", ev_r0 - w0, ev_r1 - w0, ev_cap0 - w0, ev_cap1 - w0, ts0);
        pio_write(8'h03, 8'd0); pio_write(8'h04, 8'h00); pio_write(8'h16, 8'h00);
        pio_write(8'h03, 8'd1); pio_write(8'h04, 8'h00); pio_write(8'h16, 8'h00);
        $display("EVDIS %0d %0d %0d %0d", ev_dis0 - w0, ev_dis1 - w0, ev_capdis0 - w0, ev_capdis1 - w0);
        for (i = 0; i < 2; i++) begin
            guard = 0;
            pio_write(8'h03, i[7:0]);
            pio_read(8'h11, bv);
            while (bv[3] == 1'b0 && guard < 64) begin
                fifo_pop(i, w, ok);
                $display("RX%0d %08x", i, w);
                guard++;
                pio_write(8'h03, i[7:0]);
                pio_read(8'h11, bv);
            end
        end
        for (i = 0; i < 2; i++) begin
            pio_write(8'h03, i[7:0]);
            pio_read(8'h18, bv);
            $display("DROPS%0d %0d", i, bv);
            pio_read(8'h16, bv);
            $display("OVF%0d %0d", i, bv[1]);
        end
        $display("DONE");
        $finish;
    end
endmodule
