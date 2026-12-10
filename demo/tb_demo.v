// Demo testbench wrapper: instantiates the final RTL and dumps a
// small VCD with only the signals the waveform plots need.
`timescale 1ns/1ps
module tb_demo;
    reg clk = 0;
    reg rst_n = 0;
    reg ena = 1;
    reg [7:0] ui_in = 0;
    reg [7:0] uio_in = 0;
    wire [7:0] uo_out;
    wire [7:0] uio_out;
    wire [7:0] uio_oe;

    tt_um_hriduan_protocol_emulator dut (
        .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
        .uio_out(uio_out), .uio_oe(uio_oe), .ena(ena),
        .clk(clk), .rst_n(rst_n)
    );

    always #8.333 clk = ~clk;

    initial begin
        $dumpfile("demo.vcd");
        $dumpvars(0, clk, rst_n, ui_in, uo_out, uio_in, uio_out, uio_oe);
    end
endmodule
