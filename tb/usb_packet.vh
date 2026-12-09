// Golden vectors from tools/usb_golden.py (independent USB-spec
// implementation): DATA0 packet, payload 0x5A, eight symbols per word.
localparam int USB_SYMBOLS = 43;
localparam int USB_WORDS = 6;
localparam logic [31:0] USB_WORD0 = 32'h00005999;
localparam logic [31:0] USB_WORD1 = 32'h00005665;
localparam logic [31:0] USB_WORD2 = 32'h0000695a;
localparam logic [31:0] USB_WORD3 = 32'h00005666;
localparam logic [31:0] USB_WORD4 = 32'h00005996;
localparam logic [31:0] USB_WORD5 = 32'h00000020;
