import argparse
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
            if not word.startswith("DONE") or not ln.startswith(("PRED", "PROBS", "DONE")):
                print("board:", ln)
            if ln.startswith(word) or ln.startswith("ERROR"):
                return lines
    sys.exit(f"timed out waiting for '{word}'. Is the board in the right mode (BTN0)?")


def mnistTest():
    from torchvision import datasets
    ds = datasets.MNIST("data", train=False, download=True)
    return ds.data.numpy(), ds.targets.numpy()


def loadPng(path):
    from PIL import Image
    img = np.array(Image.open(path).convert("L").resize((28, 28)), dtype=np.uint8)
    if img.mean() > 127:
        img = 255 - img
    return img


def sendImage(ser, img):
    ser.write(b"IMG0" + img.astype(np.uint8).tobytes())
    lines = readUntil(ser, "DONE")
    pred = probs = None
    for ln in lines:
        if ln.startswith("PRED"):
            pred = int(ln.split()[1])
        if ln.startswith("PROBS"):
            probs = {int(k): float(v) for k, v in (x.split(":") for x in ln.split()[1:])}
    return pred, probs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("port")
    ap.add_argument("cmd", choices=["weights", "image", "test"])
    ap.add_argument("--file", default="out/hwWeights.bin")
    ap.add_argument("--index", type=int, default=0)
    ap.add_argument("--png")
    ap.add_argument("--count", type=int, default=100)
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
