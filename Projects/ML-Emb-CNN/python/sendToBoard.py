"""
Talk to the Zybo over the micro-USB UART (needs: pip install pyserial pillow numpy).

    python sendToBoard.py COM5 weights                 # send out/hwWeights.bin (board in weight mode)
    python sendToBoard.py COM5 image --index 0         # send MNIST test image 0  (board in image mode)
    python sendToBoard.py COM5 image --png my7.png     # send your own picture
    python sendToBoard.py COM5 test --count 100        # send 100 test images, report accuracy

Press BTN0 on the board to switch between weight mode and image mode.
Find the port in Device Manager (Windows: COMx) or /dev/ttyUSB1 on Linux.
"""
import argparse
import struct
import sys
import time

import numpy as np
import serial


def read_until(ser, word, timeout=10.0):
    """Print what the board says until a line starting with `word`; return all lines."""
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


def mnist_test():
    from torchvision import datasets
    ds = datasets.MNIST("data", train=False, download=True)
    return ds.data.numpy(), ds.targets.numpy()


def load_png(path):
    from PIL import Image
    img = np.array(Image.open(path).convert("L").resize((28, 28)), dtype=np.uint8)
    if img.mean() > 127:          # MNIST is white digit on black
        img = 255 - img
    return img


def send_image(ser, img):
    ser.write(b"IMG0" + img.astype(np.uint8).tobytes())
    lines = read_until(ser, "DONE")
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
        read_until(ser, "WEIGHTS OK", timeout=30)
        print(f"sent {len(data)} bytes in {time.time() - t:.1f} s")
    elif a.cmd == "image":
        if a.png:
            img, label = load_png(a.png), None
        else:
            imgs, labels = mnist_test()
            img, label = imgs[a.index], int(labels[a.index])
        pred, probs = send_image(ser, img)
        print(f"predicted {pred}" + (f" (label {label})" if label is not None else ""))
        if probs:
            for k in sorted(probs, key=probs.get, reverse=True)[:3]:
                print(f"  {k}: {probs[k]:.1f}%")
    else:
        imgs, labels = mnist_test()
        correct = 0
        for i in range(a.count):
            pred, _ = send_image(ser, imgs[i])
            correct += pred == labels[i]
            print(f"\r{i + 1}/{a.count}  accuracy {correct / (i + 1):.2%}", end="")
        print()


if __name__ == "__main__":
    main()
