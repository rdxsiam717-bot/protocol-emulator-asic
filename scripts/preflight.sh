#!/bin/bash
# Pre-push gate: every check GitHub will run, run locally first.
# Push only when this script exits 0.
#
# Usage: bash scripts/preflight.sh [staging-dir]
# With a staging dir, the gate runs inside that exact snapshot, so the
# files checked are byte-identical to the files uploaded. Without one
# it runs in the working tree. The cocotb stage runs the same test CI
# runs (test/ make SIM=icarus) under a timeout, so a hung test fails
# the gate instead of hanging it.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="${1:-$ROOT}"
cd "$TARGET"
echo "== gate target: $TARGET =="
echo "== 1/5 engine bench =="
iverilog -g2012 -o /tmp/pf_v1 tb/tb_protocol_emulator.sv src/*.sv
vvp /tmp/pf_v1 | grep -qE "ALL [0-9]+ CHECKS PASSED"
echo "== 2/5 PIO bench =="
iverilog -g2012 -I tb -o /tmp/pf_v2 tb/tb_v2.sv src/*.sv
vvp /tmp/pf_v2 | grep -qE "ALL [0-9]+ V2 CHECKS PASSED"
echo "== 3/5 synthesis check (the GitHub gds gate) =="
yosys -q -p 'read_verilog -sv src/*.sv; hierarchy -top tt_um_hriduan_protocol_emulator; proc; check -assert'
yosys -q -p 'read_verilog -sv src/*.sv; hierarchy -top tt_um_hriduan_protocol_emulator; synth -top tt_um_hriduan_protocol_emulator; check -assert'
echo "== 4/5 formal proofs =="
yosys -q -p 'read_verilog -sv src/pio_sm.sv src/fifo_sync.sv formal/formal_pio.sv; hierarchy -top formal_pio; flatten; prep; sat -seq 30 -set-assumes -verify -prove-asserts'
echo "== 5/5 cocotb CI test (same test as GitHub test workflow) =="
cd test && timeout 1200 env PATH=/tmp/cocotb-venv/bin:$PATH make SIM=icarus 2>&1 | grep -qE "TESTS=[0-9]+ PASS=[0-9]+ FAIL=0"
cd ..
echo "PREFLIGHT PASSED"
