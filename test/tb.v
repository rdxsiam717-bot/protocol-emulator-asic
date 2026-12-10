`default_nettype none
`timescale 1ns / 1ps

/* Testbench for tt_um_hriduan_protocol_emulator (Tiny Tapeout template style).
   The cocotb test in test.py drives the UART host link and checks replies. */
module tb ();

  initial begin
    $dumpfile("tb.vcd");
    $dumpvars(0, tb);
    #1;
  end

  reg clk;
  reg rst_n;
  reg ena;
  reg [7:0] ui_in;
  reg [7:0] uio_in;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  // The hardened netlist carries no VPWR/VGND ports and no VDD/VSS
  // cell connections (measured: zero VPWR and zero VDD occurrences
  // in tt_submission/tt_um_hriduan_protocol_emulator.v). The GL
  // compile therefore does not define USE_POWER_PINS, so the
  // stdcell models do not gate flop outputs on power_good.
  tt_um_hriduan_protocol_emulator user_project (
      .ui_in  (ui_in),
      .uo_out (uo_out),
      .uio_in (uio_in),
      .uio_out(uio_out),
      .uio_oe (uio_oe),
      .ena    (ena),
      .clk    (clk),
      .rst_n  (rst_n)
  );

endmodule
