# Creating the GitHub repository — step by step

> **Superseded, historical.** This document records an earlier
> stage of the project and is kept for the record. Current numbers
> and instructions are in `README.md` and `docs/verification.md`.


Time needed: about 15 minutes. Everything you will paste is already prepared in this folder.

## Before you start

- Sign in to GitHub as **Hriduan** (github.com/Hriduan). The competition entry and your CV both benefit from the design living under your name.
- Keep this folder open: `jane-street-asic` with `src`, `test`, `info.yaml` and `README.md`.

## Step 1 — Sign up for competition updates (2 minutes)

Open the Jane Street competition page and fill the sign-up form linked there:
https://blog.janestreet.com/protocol-emulator-asic-competition/

The form sends template updates and the final submission link. It is not a commitment. No confirmation email arrives; submitting once is enough.

## Step 2 — Create the repository from the template (3 minutes)

1. Open https://github.com/TinyTapeout/ttihp-verilog-template
2. Click the green **Use this template** button, then **Create a new repository**.
3. Owner: Hriduan. Repository name: `protocol-emulator-asic`.
4. Visibility: **Public**. The competition requires a public repository.
5. Click **Create repository**.

## Step 3 — Replace the design files (5 minutes)

In the new repository, open the `src` folder.

1. Delete `project.v` (open it, click the trash icon, commit).
2. Click **Add file → Upload files** and upload these five files from the prepared `src` folder:
   - `tt_um_hriduan_protocol_emulator.v`
   - `uart_rx.v`
   - `uart_tx.v`
   - `spi_master.v`
   - `i2c_master.v`
3. Commit with the message: `Add protocol emulator v1 RTL`.

Keep `src/config.json` from the template unchanged for now.

## Step 4 — Update info.yaml (2 minutes)

Open `info.yaml` in the repository root, click the pencil icon, and replace the whole content with the prepared `info.yaml` from this folder. Key values already set: title, author, clock 50000000, tiles `8x4`, top module `tt_um_hriduan_protocol_emulator`, the five source files, and the pinout. Commit.

## Step 5 — Update the tests (3 minutes)

1. Open `test/Makefile` and set the `PROJECT_SOURCES` line to:
   `PROJECT_SOURCES = tt_um_hriduan_protocol_emulator.v uart_rx.v uart_tx.v spi_master.v i2c_master.v`
2. Replace `test/tb.v` and `test/test.py` with the prepared versions from this folder's `test` directory.
3. Replace the root `README.md` with the prepared README. Commit each change.

## Step 6 — Watch the flows run

Open the **Actions** tab. Three workflows start on every push:

- **test** runs the cocotb tests.
- **gds** runs the full hardening flow to GDS and the precheck. This one takes a while.
- **docs** builds the datasheet.

Green ticks on test and gds mean the design hardens cleanly. Red ticks carry logs; send me the failing log and I will fix the RTL with you.

## Step 7 — Tell me the repository is live

Share the repository link in this chat. I will verify the flows, record the entry, and start version 2: the programmable pin engine that Jane Street actually rewards.

## Important architecture note

Jane Street states the goal plainly: the chip must be reprogrammable enough to support new protocols after fabrication, like the PIO state machines on the RP2040. Fixed UART, SPI and I2C blocks alone will not win. Version 1 proves the host link and pin plumbing. Version 2 adds programmable state machine engines with an instruction memory loaded over UART, a Python assembler, and example programs for UART, SPI, I2C and JTAG. The submission also needs architecture and instruction set documentation, the assembler with examples, and a verification write-up that describes AI tool use honestly.
