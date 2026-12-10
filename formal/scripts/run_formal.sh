#!/bin/bash
# Formal verification runs for the capture unit and PIO state machine.
# Results are labelled exactly: "proved" only for unbounded PDR proofs,
# otherwise "bounded to depth N" or "inconclusive".
#
# Usage: bash formal/scripts/run_formal.sh [bmc|pdr|covers|all]
set -u
cd "$(dirname "$0")/../.."
mkdir -p formal/logs /tmp/formal-work
W=/tmp/formal-work

aiger() {  # $1 = harness file, $2 = output .aig
  yosys -q -p "read_verilog -sv src/capture_unit.sv $1; hierarchy -top formal_capture; proc; flatten; opt; memory; opt; simplemap; opt; techmap; opt; techmap -map formal/scripts/sdffe_gate.v; setundef -zero; aigmap; write_aiger -zinit $2"
}

run_bmc() {
  echo "== capture BMC depth 30, full harness (bounded) =="
  timeout 1200 yosys -q -p "read_verilog -sv src/capture_unit.sv formal/formal_capture.sv; hierarchy -top formal_capture; flatten; prep; sat -seq 30 -set-assumes -set-init-zero -verify -prove-asserts" 2>&1 | tee formal/logs/bmc_full_d30.log | tail -3
  echo "== PIO formal depth 30 (bounded) =="
  timeout 600 yosys -q -p "read_verilog -sv src/pio_sm.sv src/fifo_sync.sv formal/formal_pio.sv; hierarchy -top formal_pio; flatten; prep; sat -seq 30 -set-assumes -verify -prove-asserts" 2>&1 | tee formal/logs/bmc_pio_d30.log | tail -3
}

run_pdr() {
  echo "== AIGER: reduced harness, P1/P3/P4 =="
  python3 formal/scripts/make_variants.py
  aiger $W/fcap_red_p134.sv $W/cap134.aig
  echo "== ABC PDR (folded constraints), P1/P3/P4 =="
  timeout 1800 yosys-abc -c "read_aiger $W/cap134.aig; fold; pdr -v" 2>&1 | tee formal/logs/pdr_p134.log | grep -iE "proved|asserted|invariant" | head -5
  echo "== ABC PDR, full reduced harness P1-P5 =="
  aiger $W/fcap_red_nocov.sv $W/cap.aig
  timeout 1800 yosys-abc -c "read_aiger $W/cap.aig; fold; pdr -v" 2>&1 | tee formal/logs/pdr_full.log | grep -iE "proved|asserted|invariant" | head -5
  echo "== ABC PDR, TS_W=3 scaling check =="
  aiger $W/fcap_red_p134_ts3.sv $W/cap134_ts3.aig
  timeout 1800 yosys-abc -c "read_aiger $W/cap134_ts3.aig; fold; pdr -v" 2>&1 | tee formal/logs/pdr_p134_ts3.log | grep -iE "proved|asserted|invariant" | head -5
}

run_covers() {
  echo "== cover reachability on the folded-constraint AIGER =="
  python3 formal/scripts/make_variants.py
  aiger $W/fcap_red_covers.sv $W/cap_covers.aig
  timeout 900 yosys-abc -c "read_aiger $W/cap_covers.aig; fold; bmc3 -v" 2>&1 | tee formal/logs/covers_aiger.log | grep -iE "asserted|proved|cex" | head -8
}

case "${1:-all}" in
  bmc) run_bmc ;;
  pdr) run_pdr ;;
  covers) run_covers ;;
  all) run_bmc; run_pdr; run_covers ;;
esac
