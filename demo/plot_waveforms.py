# Render one waveform PNG per demo protocol from demo.vcd.
# The VCD holds four back-to-back tests; each test's window is
# found from its distinctive pin activity.
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt


def parse_vcd(path):
    ids = {}
    series = {}
    t = 0
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line.startswith("$var"):
                parts = line.split()
                ids[parts[3]] = parts[4]
                series[parts[4]] = []
            elif line.startswith("#"):
                t = int(line[1:])
            elif line and line[0] in "01xz" and not line.startswith("$"):
                v, i = line[0], line[1:]
                if i in ids:
                    series[ids[i]].append((t, 1 if v == "1" else 0))
            elif line.startswith("b"):
                bits, i = line[1:].split()
                if i in ids:
                    series[ids[i]].append((t, bits))
    return series


def bit_series(series, name, bit):
    out = []
    for t, v in series.get(name, []):
        if isinstance(v, str):
            b = v.rjust(8, "0")
            ch = b[7 - bit]
            out.append((t, int(ch) if ch in "01" else 0))
        else:
            out.append((t, v))
    return out


def step(ax, pts, t0, t1, label, color):
    xs, ys = [], []
    cur = 0
    for t, v in pts:
        if t <= t0:
            cur = v
            continue
        if t > t1:
            break
        xs += [t - t0, t - t0]
        ys += [cur, v]
        cur = v
    xs.append(t1 - t0)
    ys.append(cur)
    ax.step([x / 1e6 for x in xs], ys, where="post", label=label, color=color)


def main():
    s = parse_vcd("demo.vcd")
    pins = {
        "ui_in0": bit_series(s, "ui_in", 0),
        "uo_out0": bit_series(s, "uo_out", 0),
        "uio0": bit_series(s, "uio_out", 0),
        "uio1": bit_series(s, "uio_out", 1),
        "uio6": bit_series(s, "uio_out", 6),
        "uio_oe0": bit_series(s, "uio_oe", 0),
        "uio_in0": bit_series(s, "uio_in", 0),
        "uio_in2": bit_series(s, "uio_in", 2),
    }
    # test windows: split on rst_n falling edges (one per test)
    rst = s.get("rst_n", [])
    starts = [t for t, v in rst if v == 0]
    ends = starts[1:] + [max(t for pts in pins.values() for t, _ in pts)]
    plots = [
        ("waveform_uart.png", "UART TX program sends 0xA5 (pin 0)",
         [("uio0", "uio[0] TX", "tab:blue")]),
        ("waveform_spi.png", "SPI master: MOSI 0xA5, MISO 0x3C",
         [("uio0", "uio[0] SCK", "tab:blue"), ("uio1", "uio[1] MOSI", "tab:orange"),
          ("uio_in2", "uio_in[2] MISO", "tab:green")]),
        ("waveform_ws2812.png", "WS2812 GRB 0xA5C33C (pin 6, 800 kHz)",
         [("uio6", "uio[6] data", "tab:purple")]),
        ("waveform_onewire.png", "1-Wire reset, presence, write 0xCC, read slot",
         [("uio_oe0", "uio_oe[0] master drive", "tab:blue"),
          ("uio_in0", "uio_in[0] target", "tab:red")]),
    ]
    for (fname, title, traces), t0, t1 in zip(plots, starts, ends):
        # zoom to the protocol activity: first to last transition of
        # the primary trace inside the test window, padded 3%
        primary = pins[traces[0][0]]
        trans = [t for t, _ in primary if t0 < t < t1]
        if trans:
            # take the last burst: split at gaps over 1 ms (VCD is ps)
            burst = [trans[-1]]
            for t in reversed(trans[:-1]):
                if burst[-1] - t > 10**9:
                    break
                burst.append(t)
            lo, hi = min(burst), max(burst)
            pad = max((hi - lo) * 0.05, 1000)
            t0, t1 = lo - pad, hi + pad
        fig, ax = plt.subplots(figsize=(10, 2.6))
        for key, label, color in traces:
            step(ax, pins[key], t0, t1, label, color)
        ax.set_ylim(-0.2, 1.4)
        ax.set_yticks([0, 1])
        ax.set_xlabel("time from first pin activity (us)")
        ax.set_title(title)
        ax.legend(loc="upper right", fontsize=8)
        ax.grid(alpha=0.3)
        fig.tight_layout()
        fig.savefig(fname, dpi=140)
        plt.close(fig)
        print("wrote", fname)


if __name__ == "__main__":
    main()
