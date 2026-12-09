# Final draft for asic-competition@janestreet.com (Hriduan to send)

Subject: Protocol Emulator ASIC Competition: demo board clock options

Hello,

I am building an entry for the Protocol Emulator ASIC Competition: a programmable pin engine with fixed UART, SPI and I2C engines, hardened on the IHP 130 nm flow through Tiny Tapeout. The competition page states the demo board clock is 60 MHz. My entry is public at https://github.com/rdxsiam717-bot/protocol-emulator-asic and I have already submitted the sign-up form.

Can the demo board also supply a lower clock such as 30 MHz or 40 MHz, for example through the RP2350 clock configuration, or is 60 MHz the only clock the board will provide to the ASIC?

My design targets 60 MHz. I am asking so I can decide how much timing margin to build in at the slow corner, and a lower-clock option would also let me test the chip at reduced speed during bring-up.

Thank you for running the competition.

Hriduan Omor Siam
