"""Draws a waveform SVG from a trace written by traceVpi.so.

    python3 wavePlot.py config.json

The config names the trace file, the time window, and the signals to draw:
    kind "clock" | "bit" | "bus" | "state"
    fmt  "u" (unsigned), "s" (signed), "h" (hex)      for buses
    states: ["Idle", "Searching"]                     for state signals
"""
import json
import os
import sys
from html import escape

FS_PER_NS = 1_000_000

PALETTE = ["#dbeafe", "#dcfce7", "#fef3c7", "#fce7f3", "#ede9fe", "#ccfbf1", "#ffedd5", "#e5e7eb"]
EDGE = ["#2563eb", "#16a34a", "#d97706", "#db2777", "#7c3aed", "#0d9488", "#ea580c", "#374151"]


def load_trace(path, names):
    changes = {n: [] for n in names}
    with open(path) as f:
        for line in f:
            parts = line.split()
            if len(parts) != 3:
                continue
            t, name, val = parts
            if name in changes:
                lst = changes[name]
                t = int(t) / FS_PER_NS
                if lst and lst[-1][0] == t:
                    lst[-1] = (t, val)
                elif not lst or lst[-1][1] != val:
                    lst.append((t, val))
    return changes


def to_int(bits, signed=False):
    if any(c not in "01" for c in bits):
        return None
    v = int(bits, 2)
    if signed and bits[0] == "1":
        v -= 1 << len(bits)
    return v


def text_for(bits, sig):
    kind = sig["kind"]
    if kind == "state":
        v = to_int(bits)
        states = sig["states"]
        return (states[v] if v is not None and v < len(states) else "?"), v
    v = to_int(bits, sig.get("fmt") == "s")
    if v is None:
        return ("U" if "U" in bits else "X"), None
    if sig.get("fmt") == "h":
        return "0x%X" % v, v
    return str(v), v


def segments(changes, t0, t1):
    segs = []
    prev = None
    for i, (t, v) in enumerate(changes):
        nt = changes[i + 1][0] if i + 1 < len(changes) else float("inf")
        a, b = max(t, t0), min(nt, t1)
        if a < b:
            segs.append((a, b, v))
    return segs


def render(cfg, base):
    signals = cfg["signals"]
    t0, t1 = cfg["start_ns"], cfg["end_ns"]
    changes = load_trace(os.path.join(base, cfg["trace"]), [s["name"] for s in signals])

    label_w, right_pad, top, row_h, wave_h = 190, 24, 92, 34, 20
    width = cfg.get("width", 1200)
    plot_w = width - label_w - right_pad
    markers = cfg.get("markers", [])
    legends = [sg for sg in signals if sg["kind"] == "state" and sg.get("legend", True)]
    height = top + row_h * len(signals) + 30 + 26 * len(legends)

    def x(t):
        return label_w + (t - t0) / (t1 - t0) * plot_w

    out = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" '
           f'viewBox="0 0 {width} {height}" font-family="Segoe UI, Helvetica, Arial, sans-serif">',
           f'<rect width="{width}" height="{height}" fill="#ffffff" rx="10"/>',
           f'<text x="20" y="32" font-size="19" font-weight="600" fill="#111827">{escape(cfg["title"])}</text>']
    if cfg.get("subtitle"):
        out.append(f'<text x="20" y="54" font-size="13" fill="#4b5563">{escape(cfg["subtitle"])}</text>')

    span = t1 - t0
    step = next(s for s in [1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000, 50000,
                            100000, 200000, 500000] if span / s <= 14)
    first = (int(t0 // step) + 1) * step if t0 % step else t0
    t = first
    while t <= t1:
        xx = x(t)
        out.append(f'<line x1="{xx:.1f}" y1="{top - 14}" x2="{xx:.1f}" y2="{top + row_h * len(signals)}" stroke="#eef0f3"/>')
        lab = f"{t / 1000:g} µs" if step >= 1000 else f"{t:g} ns"
        out.append(f'<text x="{xx:.1f}" y="{top - 20}" font-size="11" fill="#6b7280" text-anchor="middle">{lab}</text>')
        t += step

    for m in markers:
        xx = x(m["t_ns"])
        out.append(f'<line x1="{xx:.1f}" y1="{top - 10}" x2="{xx:.1f}" y2="{top + row_h * len(signals)}" stroke="#ef4444" '
                   f'stroke-dasharray="4 3" stroke-width="1.2"/>')
        near_end = xx > label_w + plot_w * 0.7
        tx = xx - 4 if near_end else xx + 4
        anchor = "end" if near_end else "start"
        out.append(f'<text x="{tx:.1f}" y="{top + row_h * len(signals) + 16}" font-size="11.5" fill="#b91c1c" '
                   f'text-anchor="{anchor}">{escape(m["text"])}</text>')

    for i, sig in enumerate(signals):
        y0 = top + i * row_h
        ylo, yhi = y0 + (row_h + wave_h) / 2, y0 + (row_h - wave_h) / 2
        ymid = (ylo + yhi) / 2
        if i % 2 == 0:
            out.append(f'<rect x="0" y="{y0}" width="{width}" height="{row_h}" fill="#f9fafb"/>')
        out.append(f'<text x="{label_w - 12}" y="{ymid + 4:.1f}" font-size="13" fill="#111827" '
                   f'text-anchor="end" font-family="Consolas, Menlo, monospace">{escape(sig["label"])}</text>')
        segs = segments(changes[sig["name"]], t0, t1)
        kind = sig["kind"]
        if kind in ("clock", "bit"):
            color = "#16a34a" if kind == "bit" else "#2563eb"
            pts = []
            for a, b, v in segs:
                if v in ("1", "0"):
                    yy = yhi if v == "1" else ylo
                    pts += [(x(a), yy), (x(b), yy)]
                else:
                    if pts:
                        out.append('<polyline fill="none" stroke="%s" stroke-width="1.6" points="%s"/>'
                                   % (color, " ".join(f"{p:.1f},{q:.1f}" for p, q in pts)))
                        pts = []
                    out.append(f'<rect x="{x(a):.1f}" y="{yhi}" width="{x(b) - x(a):.1f}" height="{wave_h}" '
                               f'fill="#fee2e2" stroke="#fca5a5"/>')
            if pts:
                out.append('<polyline fill="none" stroke="%s" stroke-width="1.6" points="%s"/>'
                           % (color, " ".join(f"{p:.1f},{q:.1f}" for p, q in pts)))
        else:
            for a, b, v in segs:
                txt, num = text_for(v, sig)
                xa, xb = x(a), x(b)
                s = min(4, (xb - xa) / 2)
                if kind == "state" and num is not None:
                    fill, edge = PALETTE[num % len(PALETTE)], EDGE[num % len(EDGE)]
                elif num is None:
                    fill, edge = "#fee2e2", "#f87171"
                else:
                    fill, edge = "#ffffff", "#6b7280"
                out.append(f'<polygon points="{xa:.1f},{ymid:.1f} {xa + s:.1f},{yhi} {xb - s:.1f},{yhi} '
                           f'{xb:.1f},{ymid:.1f} {xb - s:.1f},{ylo} {xa + s:.1f},{ylo}" fill="{fill}" '
                           f'stroke="{edge}" stroke-width="1.1"/>')
                size = 11.5 if kind == "state" else 11
                if len(txt) * size * 0.6 + 6 < xb - xa:
                    weight = ' font-weight="600"' if kind == "state" else ""
                    out.append(f'<text x="{(xa + xb) / 2:.1f}" y="{ymid + 4:.1f}" font-size="{size}"{weight} '
                               f'fill="#111827" text-anchor="middle">{escape(txt)}</text>')
    ly = top + row_h * len(signals) + 30
    for sig in legends:
        lx = 20
        out.append(f'<text x="{lx}" y="{ly + 14}" font-size="12" fill="#374151" font-weight="600">{escape(sig["label"])} colors:</text>')
        lx += 10 + len(sig["label"] + " colors:") * 7.2
        for k, name in enumerate(sig["states"]):
            if name == "-":
                continue
            out.append(f'<rect x="{lx:.1f}" y="{ly + 3}" width="14" height="14" rx="3" fill="{PALETTE[k % len(PALETTE)]}" '
                       f'stroke="{EDGE[k % len(EDGE)]}"/>')
            out.append(f'<text x="{lx + 19:.1f}" y="{ly + 14}" font-size="12" fill="#111827">{escape(name)}</text>')
            lx += 32 + len(name) * 7
        ly += 26
    out.append("</svg>")
    return "\n".join(out)


def main():
    path = sys.argv[1]
    cfg = json.load(open(path))
    svg = render(cfg, os.path.dirname(os.path.abspath(path)))
    dest = os.path.join(os.path.dirname(os.path.abspath(path)), cfg["output"])
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    with open(dest, "w") as f:
        f.write(svg)
    print("wrote", dest)


if __name__ == "__main__":
    main()
