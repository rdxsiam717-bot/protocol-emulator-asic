# Build and run the demo against the final RTL, then render
# waveform PNGs from the VCD. Usage: python3 run_demo.py
# (needs iverilog, cocotb 1.9.2 and matplotlib)
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "..", "src")
SOURCES = [os.path.join(SRC, f) for f in sorted(os.listdir(SRC))
           if f.endswith(".sv")]


def main():
    build = subprocess.run(
        ["iverilog", "-g2012", "-o", "demo.vvp", "-s", "tb_demo"]
        + SOURCES + ["tb_demo.v"],
        cwd=HERE, capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stdout, build.stderr)
        sys.exit("iverilog build failed")
    env = dict(os.environ)
    env["MODULE"] = "test_demo"
    env["TOPLEVEL"] = "tb_demo"
    env["TOPLEVEL_LANG"] = "verilog"
    env["PYTHONPATH"] = HERE
    run = subprocess.run(
        ["vvp", "-M", subprocess.check_output(
            ["cocotb-config", "--lib-dir"], text=True).strip(),
         "-m", "libcocotbvpi_icarus", "demo.vvp"],
        cwd=HERE, env=env, capture_output=True, text=True)
    print(run.stdout[-4000:])
    if run.returncode != 0 or "DEMO" not in run.stdout:
        print(run.stderr[-2000:])
        sys.exit("demo simulation failed")
    plot = subprocess.run([sys.executable, "plot_waveforms.py"],
                          cwd=HERE, capture_output=True, text=True)
    print(plot.stdout, plot.stderr)
    if plot.returncode != 0:
        sys.exit("waveform plotting failed")
    print("demo done: demo.vcd + waveform PNGs in", HERE)


if __name__ == "__main__":
    main()
