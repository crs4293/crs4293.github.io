import argparse
import os
import struct
import sys
import time

import numpy as np
import serial


def readUntil(ser, word, timeout=10.0):
    lines, end = [], time.time() + timeout
    while time.time() < end:
        ln = ser.readline().decode(errors="replace").strip()
        if ln:
            lines.append(ln)
            if not word.startswith("DONE") or not ln.startswith(("PRED", "PROBS", "DONE", "BENCH")):
                print("board:", ln)
            if ln.startswith(word) or ln.startswith("ERROR"):
                return lines
    sys.exit(f"timed out waiting for '{word}'. Is the board in the right mode (BTN0)?")


def mnistTest():
    from torchvision import datasets
    ds = datasets.MNIST(os.path.join(os.path.dirname(os.path.abspath(__file__)), "data"),train=False, download=True)
    return ds.data.numpy(), ds.targets.numpy()


def toMnist(gray):
    from PIL import Image
    a = np.asarray(gray, dtype=np.float32)
    ys, xs = np.nonzero(a > 30)
    if len(xs) == 0:
        return np.zeros((28, 28), np.uint8)
    a = a[ys.min():ys.max() + 1, xs.min():xs.max() + 1]
    h, w = a.shape
    s = 20.0 / max(h, w)
    nh, nw = max(1, round(h * s)), max(1, round(w * s))
    small = np.asarray(Image.fromarray(a.astype(np.uint8)).resize((nw, nh), Image.LANCZOS), np.float32)
    out = np.zeros((28, 28), np.float32)
    total = small.sum()
    cy = (small.sum(1) * np.arange(nh)).sum() / total
    cx = (small.sum(0) * np.arange(nw)).sum() / total
    top = int(np.clip(round(14 - cy), 0, 28 - nh))
    left = int(np.clip(round(14 - cx), 0, 28 - nw))
    out[top:top + nh, left:left + nw] = small
    return np.clip(out, 0, 255).astype(np.uint8)


def loadPng(path):
    from PIL import Image
    img = np.array(Image.open(path).convert("L"), dtype=np.uint8)
    if img.mean() > 127:
        img = 255 - img
    return toMnist(img)


def sendImage(ser, img, bench=None):
    ser.write(b"IMG0" + img.astype(np.uint8).tobytes())
    lines = readUntil(ser, "DONE")
    pred = probs = None
    for ln in lines:
        if ln.startswith("BENCH") and bench is not None:
            bench.append({k: int(v) for k, v in (x.split("=") for x in ln.split()[1:])})
        if ln.startswith("PRED"):
            pred = int(ln.split()[1])
        if ln.startswith("PROBS"):
            probs = {int(k): float(v) for k, v in (x.split(":") for x in ln.split()[1:])}
    return pred, probs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("port")
    ap.add_argument("cmd", choices=["weights", "image", "test", "bench", "goimage", "goweights"])
    ap.add_argument("--file", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "out", "hwWeights.bin"))
    ap.add_argument("--index", type=int, default=0)
    ap.add_argument("--png")
    ap.add_argument("--count", type=int, default=100)
    ap.add_argument("--fabric", type=float, default=200, help="FPGA fabric clock in MHz")
    ap.add_argument("--baud", type=int, default=115200)
    a = ap.parse_args()

    ser = serial.Serial(a.port, a.baud, timeout=0.5)
    time.sleep(0.2)
    ser.reset_input_buffer()

    if a.cmd == "weights":
        data = open(a.file, "rb").read()
        assert data[:4] == b"CNNW", "not a hwWeights.bin file"
        t = time.time()
        ser.write(data)
        readUntil(ser, "WEIGHTS OK", timeout=30)
        print(f"sent {len(data)} bytes in {time.time() - t:.1f} s")
    elif a.cmd == "image":
        if a.png:
            img, label = loadPng(a.png), None
        else:
            imgs, labels = mnistTest()
            img, label = imgs[a.index], int(labels[a.index])
        pred, probs = sendImage(ser, img)
        print(f"predicted {pred}" + (f" (label {label})" if label is not None else ""))
        if probs:
            for k in sorted(probs, key=probs.get, reverse=True)[:3]:
                print(f"  {k}: {probs[k]:.1f}%")
    elif a.cmd == "goimage":
        ser.write(b"GOIM")
        readUntil(ser, "MODE IMAGE")
    elif a.cmd == "goweights":
        ser.write(b"GOWT")
        readUntil(ser, "MODE WEIGHTS")
    elif a.cmd == "bench":
        imgs, labels = mnistTest()
        rows, correct, uart = [], 0, []
        for i in range(a.count):
            t = time.perf_counter()
            pred, _ = sendImage(ser, imgs[i], rows)
            uart.append(time.perf_counter() - t)
            correct += pred == labels[i]
        hz = rows[0]["hz"]
        avg = {k: sum(r[k] for r in rows) / len(rows) for k in ("load", "fpga", "read", "arm")}
        us = {k: v / hz * 1e6 for k, v in avg.items()}
        fpgaClk = avg["fpga"] / hz * a.fabric * 1e6
        e2e = us["load"] + us["fpga"] + us["read"]
        print(f"{len(rows)} images, accuracy {correct / len(rows):.2%}, "
              f"ARM == FPGA logits on {sum(r['match'] for r in rows)}/{len(rows)}")
        print(f"ARM clock {hz / 1e6:.0f} MHz, FPGA fabric clock {a.fabric:.0f} MHz")
        print(f"FPGA compute          {us['fpga']:9.1f} us  ({fpgaClk:,.0f} fabric cycles, "
              f"{avg['fpga']:,.0f} ARM cycles)  {1e6 / us['fpga']:8.0f} img/s")
        print(f"FPGA + AXI load/read  {e2e:9.1f} us  (load {us['load']:.1f}, read {us['read']:.1f})"
              f"  {1e6 / e2e:8.0f} img/s")
        print(f"ARM Cortex-A9 (C -O2) {us['arm']:9.1f} us  ({avg['arm']:,.0f} ARM cycles)"
              f"  {1e6 / us['arm']:8.0f} img/s")
        print(f"speedup: {us['arm'] / us['fpga']:.1f}x compute only, {us['arm'] / e2e:.1f}x incl. AXI")
        print(f"over UART from this PC: {1e3 * np.mean(uart):.1f} ms per image round trip")
    else:
        imgs, labels = mnistTest()
        correct = 0
        for i in range(a.count):
            pred, _ = sendImage(ser, imgs[i])
            correct += pred == labels[i]
            print(f"\r{i + 1}/{a.count}  accuracy {correct / (i + 1):.2%}", end="")
        print()


if __name__ == "__main__":
    main()
