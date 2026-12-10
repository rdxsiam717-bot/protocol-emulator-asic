#!/usr/bin/env bash
# One-command bench run for judges: engine bench (V1), programmable
# engine bench (V2) and the cocotb regression. Needs iverilog and
# python3; cocotb runs only when available (pip install cocotb==1.9.2).
# Exit code 0 means every bench that ran passed.
set -u
cd "$(dirname "$0")/.."
fail=0

echo "== V1 engine bench (73 checks) =="
iverilog -g2012 -o /tmp/sim_v1 tb/tb_protocol_emulator.sv src/*.sv || fail=1
out=$(vvp /tmp/sim_v1)
echo "$out" | tail -2
echo "$out" | grep -q "ALL 73 CHECKS PASSED" || fail=1

echo "== V2 programmable engine bench (2230 checks) =="
iverilog -g2012 -I tb -o /tmp/sim_v2 tb/tb_v2.sv src/*.sv || fail=1
out=$(vvp /tmp/sim_v2)
echo "$out" | grep -E "ALL 2230|FAILURES|MEASURED"
echo "$out" | grep -q "ALL 2230 V2 CHECKS PASSED" || fail=1

if python3 -c "import cocotb" 2>/dev/null; then
  echo "== cocotb regression (3 tests) =="
  (cd test && make) 2>&1 | grep -E "TESTS=3 PASS=3" || fail=1
else
  echo "cocotb not installed; skipping cocotb regression (pip install cocotb==1.9.2)"
fi

if [ "$fail" -eq 0 ]; then echo "ALL BENCHES PASSED"; else echo "SOME BENCHES FAILED"; fi
exit "$fail"
