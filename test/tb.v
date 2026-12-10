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

`ifdef GL_TEST
  // The gate-level netlist has VPWR/VGND ports and the stdcell
  // models gate every flop output with power_good (VDD===1 &&
  // VSS===0). Floating power pins force all outputs to X, so tie
  // them here (standard Tiny Tapeout GL testbench pattern).
  wire VPWR = 1'b1;
  wire VGND = 1'b0;
`endif

  tt_um_hriduan_protocol_emulator user_project (
`ifdef GL_TEST
      .VPWR   (VPWR),
      .VGND   (VGND),
`endif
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
