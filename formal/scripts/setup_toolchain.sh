#!/bin/bash
# Toolchain setup for simulation and formal runs (Ubuntu/Debian).
# Installs Icarus Verilog, Yosys (with yosys-abc) and cocotb 1.9.2 in a
# venv. Versions used for the recorded results: iverilog 12.0,
# Yosys 0.33, cocotb 1.9.2. The ABC build in Yosys 0.33 has the classic
# `pdr` command; `&pdr`/`&iprove` are absent. sby is not required.
set -e
sudo apt-get update
sudo apt-get install -y iverilog yosys python3-venv
python3 -m venv /tmp/cocotb-venv
/tmp/cocotb-venv/bin/pip install cocotb==1.9.2
iverilog -V | head -1
yosys -V
/tmp/cocotb-venv/bin/python -c "import cocotb; print('cocotb', cocotb.__version__)"
