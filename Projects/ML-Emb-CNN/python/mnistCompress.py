"""
MNIST CNN for the Zybo Z7-10: train -> prune -> k-means -> fixed point -> export.

    pip install torch torchvision scikit-learn numpy
    python mnistCompress.py                 # full run, writes ./out/
    python mnistCompress.py --epochs 3      # quicker

Outputs (in --out, default ./out):
    modelFloat.pt, modelCompressed.pt   PyTorch checkpoints
    weights.bin                           compact packet (4-bit packed, documented below)
    hwWeights.bin                        what sendToBoard.py sends: weights in the FPGA's memory layout
    hwWrites.txt, vectors/img<N>Writes.txt  the same as AXI register writes, for the VHDL testbench
    quantLayers.pt                       integer layers, so --export-only can regenerate the files
    vectors/img<N>*.txt                  per-layer golden values for VHDL testbenches
    report.txt                            accuracies + memory report

Network (every op has a twin in the VHDL engine):
    28x28x1 -conv3x3-> 26x26x8 -pool2-> 13x13x8 -conv3x3-> 11x11x16 -pool2-> 5x5x16 -> FC 400->10

Hardware arithmetic the golden model reproduces exactly:
    input pixel        int16, raw 0..255 (real value = pixel / 256)
    weight             int16 codebook[index], index is 4 bits (index 0 == weight 0)
    accumulate         int32  sum(act * weight) + bias        (MAC.vhd / Nueron.vhd)
    ReLU               if acc < 0 then 0                       (skipped on the last FC layer)
    requantize         acc >>> shift (arithmetic), clip to 0..32767 (int16)
    max pool 2x2       stride 2, odd last row/col dropped      (Maxpool.vhd, vectorSize => 4)
    prediction         argmax of the last layer's int32 accumulators

Memory layouts:
    activations  [channel][row][col], addr = c*H*W + r*W + col
    conv weights [out_ch][in_ch][kr][kc]
    fc weights   [out][in], with `in` in the same [c][r][col] order as the activations
"""
import argparse
import os
import struct

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
import torch.nn.utils.prune as prune
from sklearn.cluster import KMeans
from torchvision import datasets, transforms

K = 16                # codebook entries per layer -> 4-bit indices
INT16_MAX = 32767
INT32_MAX = 2**31 - 1

# Engine limits agreed for the Z7-10 (used by the memory report)
MAX_LAYERS = 8
MAX_CH = 32
BUF_WORDS = 26 * 26 * MAX_CH        # each ping-pong activation buffer
WEIGHT_BRAM36 = 16                  # 16 x 8192 four-bit words = 131,072 weights
TOTAL_BRAM36 = 60

LAYER_CONV, LAYER_POOL, LAYER_FC = 1, 2, 3
FLAG_RELU = 1


# ----------------------------------------------------------------------------
# Data. Input is scaled by 1/256 (not 1/255) so the FPGA can use the raw byte
# with 8 fractional bits, no division or normalization in hardware.
# ----------------------------------------------------------------------------
def loaders(batch=128):
    tf = transforms.Compose([transforms.PILToTensor(),
                             transforms.Lambda(lambda x: x.float() / 256.0)])
    tr = datasets.MNIST("data", train=True, download=True, transform=tf)
    te = datasets.MNIST("data", train=False, download=True, transform=tf)
    return (torch.utils.data.DataLoader(tr, batch_size=batch, shuffle=True),
            torch.utils.data.DataLoader(te, batch_size=1000), tr, te)


class Net(nn.Module):
    def __init__(self):
        super().__init__()
        self.conv1 = nn.Conv2d(1, 8, 3)
        self.conv2 = nn.Conv2d(8, 16, 3)
        self.fc = nn.Linear(16 * 5 * 5, 10)

    def forward(self, x):
        x = F.max_pool2d(F.relu(self.conv1(x)), 2)
        x = F.max_pool2d(F.relu(self.conv2(x)), 2)
        return self.fc(x.flatten(1))   # flatten is [c][r][col], same as BRAM layout


def weighted_layers(model):
    return [("conv1", model.conv1), ("conv2", model.conv2), ("fc", model.fc)]


def train(model, dl, epochs, lr=1e-3, after_step=None, log=""):
    opt = torch.optim.Adam(model.parameters(), lr=lr)
    for ep in range(epochs):
        model.train()
        for x, y in dl:
            opt.zero_grad()
            F.cross_entropy(model(x), y).backward()
            opt.step()
            if after_step:
                after_step()
        if log:
            print(f"  {log} epoch {ep + 1}/{epochs}")


@torch.no_grad()
def test(model, dl):
    model.eval()
    correct = total = 0
    for x, y in dl:
        correct += (model(x).argmax(1) == y).sum().item()
        total += len(y)
    return correct / total


# ----------------------------------------------------------------------------
# Pruning: gradual magnitude pruning with fine-tuning between steps.
# conv1 has only 72 weights and does the most work per weight, so prune it less.
# ----------------------------------------------------------------------------
PRUNE_TARGETS = {"conv1": 0.25, "conv2": 0.60, "fc": 0.80}
PRUNE_STEPS = 3


def prune_model(model, train_dl, test_dl, finetune_epochs, report):
    for step in range(1, PRUNE_STEPS + 1):
        for name, mod in weighted_layers(model):
            # l1_unstructured on an already-pruned module prunes a fraction of the
            # *remaining* weights, so convert the cumulative target into this step's share.
            total = PRUNE_TARGETS[name] * step / PRUNE_STEPS
            prev = PRUNE_TARGETS[name] * (step - 1) / PRUNE_STEPS
            prune.l1_unstructured(mod, "weight", amount=(total - prev) / (1 - prev))
        train(model, train_dl, finetune_epochs, lr=5e-4, log=f"prune step {step}")
        acc = test(model, test_dl)
        sparsity = {n: float((m.weight == 0).float().mean()) for n, m in weighted_layers(model)}
        report(f"prune step {step}: acc {acc:.4f}  zeros " +
               "  ".join(f"{n}={s:.0%}" for n, s in sparsity.items()))
    for _, mod in weighted_layers(model):
        prune.remove(mod, "weight")


# ----------------------------------------------------------------------------
# K-means weight sharing. Index 0 is reserved for exactly 0 (the pruned weights),
# the other K-1 centroids are fit to the nonzero weights with linear init.
# ----------------------------------------------------------------------------
def kmeans_layer(w):
    flat = w.ravel()
    nz = flat != 0
    vals = flat[nz].reshape(-1, 1)
    k = min(K - 1, len(np.unique(vals)))
    init = np.linspace(vals.min(), vals.max(), k).reshape(-1, 1)
    km = KMeans(n_clusters=k, init=init, n_init=1).fit(vals)
    codebook = np.zeros(K, dtype=np.float64)
    codebook[1:k + 1] = km.cluster_centers_.ravel()
    idx = np.zeros(flat.shape, dtype=np.int64)
    idx[nz] = km.labels_ + 1
    return codebook, idx.reshape(w.shape)


def cluster_model(model):
    maps = {}
    for name, mod in weighted_layers(model):
        cb, idx = kmeans_layer(mod.weight.detach().numpy())
        maps[name] = (torch.tensor(idx), torch.tensor(cb, dtype=torch.float32))
        with torch.no_grad():
            mod.weight.copy_(maps[name][1][maps[name][0]])
    return maps


def make_shared_weight_hook(model, maps):
    """After each optimizer step, snap every weight to its cluster's mean (index 0 stays 0).
    This is the 'trained quantization' step from Deep Compression: centroids move,
    cluster membership is fixed."""
    mods = dict(weighted_layers(model))

    @torch.no_grad()
    def hook():
        for name, (idx, cb) in maps.items():
            w = mods[name].weight
            flat_idx = idx.ravel()
            sums = torch.zeros(K).index_add_(0, flat_idx, w.ravel())
            counts = torch.bincount(flat_idx, minlength=K).float().clamp(min=1)
            cb.copy_(sums / counts)
            cb[0] = 0.0
            w.copy_(cb[idx])
    return hook


# ----------------------------------------------------------------------------
# Fixed point. Activations: real = q / 2**fa. Weights: real = q / 2**fw.
# A layer's accumulator has fa_in + fw fractional bits; `shift` brings it to fa_out.
# ----------------------------------------------------------------------------
def pick_fw(codebook, bits=12):
    """Largest fw such that every codebook value fits in `bits` signed bits."""
    m = np.abs(codebook).max()
    return int(np.floor(np.log2((2 ** (bits - 1) - 1) / m)))


def build_quant_layers(model, maps, calib_imgs):
    """Choose fw per layer and shift per layer from calibration images, then return
    the list of hardware layer descriptors (conv/pool/fc) with integer parameters."""
    fa = 8  # input: raw byte, 8 fractional bits
    layers = []
    a = calib_imgs.astype(np.int64)  # (N,1,28,28)
    specs = [("conv1", model.conv1, True), ("pool",), ("conv2", model.conv2, True),
             ("pool",), ("fc", model.fc, False)]
    for spec in specs:
        if spec[0] == "pool":
            L = {"type": LAYER_POOL}
            a = run_layer(a, L)
            layers.append(L)
            continue
        name, mod, relu = spec
        idx, cb = maps[name]
        cb = cb.numpy().astype(np.float64)
        fw = pick_fw(cb)
        cb_q = np.round(cb * 2 ** fw).astype(np.int64)
        bias_q = np.round(mod.bias.detach().numpy().astype(np.float64) * 2 ** (fa + fw)).astype(np.int64)
        L = {"type": LAYER_CONV if isinstance(mod, nn.Conv2d) else LAYER_FC,
             "name": name, "idx": idx.numpy().astype(np.int64), "codebook": cb_q,
             "bias": bias_q, "relu": relu, "fa_in": fa, "fw": fw, "shift": 0}
        acc = run_layer(a, L, raw_acc=True)
        peak = int(np.abs(acc).max())
        assert peak < INT32_MAX, f"{name}: accumulator overflow ({peak})"
        if relu:
            # leave ~2x headroom over the largest activation seen in calibration
            top = max(int(np.maximum(acc, 0).max()), 1)
            L["shift"] = max(0, int(np.ceil(np.log2(top * 2 / INT16_MAX))))
            fa = fa + fw - L["shift"]
        L["fa_out"] = fa
        L["calib_peak_acc"] = peak
        a = run_layer(a, L)
        layers.append(L)
    return layers


def conv_weights(L):
    return L["codebook"][L["idx"]]  # int weights, same shape as the PyTorch weight


def run_layer(a, L, raw_acc=False):
    """Integer reference for one hardware layer. a: (N,C,H,W) or (N,features) int64."""
    if L["type"] == LAYER_POOL:
        n, c, h, w = a.shape
        h2, w2 = h // 2, w // 2
        a = a[:, :, :h2 * 2, :w2 * 2].reshape(n, c, h2, 2, w2, 2)
        return a.max(axis=(3, 5))
    W = conv_weights(L)
    if L["type"] == LAYER_CONV:
        n, c, h, w = a.shape
        oh, ow = h - 2, w - 2
        # im2col: (N, C*9, oh*ow), ordered [in_ch][kr][kc] like the weights
        cols = np.stack([a[:, :, r:r + oh, s:s + ow] for r in range(3) for s in range(3)], axis=2)
        cols = cols.reshape(n, c * 9, oh * ow)
        acc = np.einsum("ok,nkp->nop", W.reshape(W.shape[0], -1), cols)
        acc = acc.reshape(n, W.shape[0], oh, ow) + L["bias"][None, :, None, None]
    else:
        acc = a.reshape(a.shape[0], -1) @ W.T + L["bias"][None, :]
    if raw_acc or not L["relu"]:
        return acc
    acc = np.maximum(acc, 0)
    return np.minimum(acc >> L["shift"], INT16_MAX)


def golden_inference(imgs_u8, layers, keep=False):
    """imgs_u8: (N,28,28) uint8. Returns int32 logits (and every layer output if keep)."""
    a = imgs_u8.astype(np.int64)[:, None]
    outs = []
    for L in layers:
        a = run_layer(a, L)
        outs.append(a)
    return (a, outs) if keep else a


# ----------------------------------------------------------------------------
# Memory report against the agreed engine limits
# ----------------------------------------------------------------------------
def memory_report(model, report, index_bits=None):
    total_w = 0
    report(f"{'layer':8s}{'weights':>9s}{'int16 bits':>12s}{'clustered bits':>16s}")
    for name, mod in weighted_layers(model):
        n = mod.weight.numel()
        total_w += n
        clustered = n * index_bits + K * 16 if index_bits else n * 16
        report(f"{name:8s}{n:9d}{n * 16:12d}{clustered:16d}")
    largest_map = 26 * 26 * 8
    # A BRAM36 is 2048 deep at 16 bits wide, 8192 deep at 4 bits wide
    buf_blocks = 2 * int(np.ceil(BUF_WORDS / 2048))
    w_blocks = int(np.ceil(total_w / (8192 if index_bits == 4 else 2048)))
    report(f"total weights {total_w}; this net's largest feature map {largest_map} words "
           f"(engine buffers sized for {BUF_WORDS})")
    report(f"BRAM36: activation buffers {buf_blocks} + weights needed {w_blocks} "
           f"(engine reserves {WEIGHT_BRAM36}) = {buf_blocks + WEIGHT_BRAM36} of {TOTAL_BRAM36}")


# ----------------------------------------------------------------------------
# Export: the UART packet + testbench vectors
#
# weights.bin (little-endian):
#   "CNN1"  magic (4 bytes)
#   u16     number of layers
#   per layer, a 16-byte descriptor of eight u16:
#       type (1 conv, 2 pool, 3 fc), in_h, in_w, in_ch, out_ch, shift, flags (bit0 relu), payload_words
#   then, for conv/fc only:
#       16 x i16   codebook
#       out_ch x i32 bias
#       weight indices, 4 bits each, two per byte (low nibble first), padded to a byte
#   payload_words = number of bytes after the descriptor / 2 (rounded up), so the ARM can skip it
# ----------------------------------------------------------------------------
def export(layers, out_dir, test_imgs, test_labels, logits, outs, n_vectors=5):
    shapes = [(28, 28, 1)]
    for L in layers:
        h, w, c = shapes[-1]
        if L["type"] == LAYER_CONV:
            shapes.append((h - 2, w - 2, L["idx"].shape[0]))
        elif L["type"] == LAYER_POOL:
            shapes.append((h // 2, w // 2, c))
        else:
            shapes.append((1, 1, L["idx"].shape[0]))

    blob = bytearray(b"CNN1") + struct.pack("<H", len(layers))
    for i, L in enumerate(layers):
        h, w, c = shapes[i]
        oc = shapes[i + 1][2]
        payload = b""
        if L["type"] != LAYER_POOL:
            assert L["codebook"].min() >= -32768 and L["codebook"].max() <= INT16_MAX
            payload += struct.pack(f"<{K}h", *L["codebook"].tolist())
            payload += struct.pack(f"<{oc}i", *L["bias"].tolist())
            idx = L["idx"].ravel().astype(np.uint8)
            if len(idx) % 2:
                idx = np.append(idx, 0)
            payload += bytes((idx[0::2] | (idx[1::2] << 4)).tolist())
        if len(payload) % 2:
            payload += b"\0"
        flags = FLAG_RELU if L.get("relu") else 0
        blob += struct.pack("<8H", L["type"], h, w, c, oc, L.get("shift", 0), flags, len(payload) // 2)
        blob += payload
    with open(os.path.join(out_dir, "weights.bin"), "wb") as f:
        f.write(blob)

    vdir = os.path.join(out_dir, "vectors")
    os.makedirs(vdir, exist_ok=True)
    names = [f"L{i}{L.get('name', 'pool').capitalize()}" for i, L in enumerate(layers)]
    for n in range(n_vectors):
        np.savetxt(os.path.join(vdir, f"img{n}Input.txt"), test_imgs[n].ravel(), fmt="%d")
        for li, nm in enumerate(names):
            np.savetxt(os.path.join(vdir, f"img{n}{nm}.txt"), outs[li][n].ravel(), fmt="%d")
        with open(os.path.join(vdir, f"img{n}Label.txt"), "w") as f:
            f.write(f"label {test_labels[n]} predicted {int(logits[n].argmax())}\n")
    return len(blob)


# ----------------------------------------------------------------------------
# Hardware image: the exact register writes the ARM performs, in the memory
# layout of hdl/cnn.vhd. Sent over UART by sendToBoard.py.
#
# hwWeights.bin (little-endian u32 words):
#   "CNNW"
#   records: cmd, count, data[count]
#       cmd = (sel << 24) | start_address     sel: 1 weights, 2 codebook, 3 bias, 4 descriptor
#       cmd = 0x0F000000                      write NUM_LAYERS = data[0]
#       cmd = 0x0E000000                      logit scale: logits are int / 2**data[0] (ARM softmax)
#       cmd = 0xFFFFFFFF                      end (count = 0)
# hwWrites.txt: the same as AXI writes "offset value" per line (value as signed int32),
# for the VHDL testbench.
# ----------------------------------------------------------------------------
LANES = 16
SEL_IMAGE, SEL_WEIGHT, SEL_CODEBOOK, SEL_BIAS, SEL_DESC, SEL_SCALE, SEL_NUMLAYERS = 0, 1, 2, 3, 4, 14, 15
REG_MEM_ADDR, REG_MEM_DATA, REG_NUM_LAYERS = 0x08, 0x0C, 0x10


def layer_shapes(layers):
    shapes = [(28, 28, 1)]
    for L in layers:
        h, w, c = shapes[-1]
        if L["type"] == LAYER_CONV:
            shapes.append((h - 2, w - 2, L["idx"].shape[0]))
        elif L["type"] == LAYER_POOL:
            shapes.append((h // 2, w // 2, c))
        else:
            shapes.append((1, 1, L["idx"].shape[0]))
    return shapes


def hw_records(layers):
    """Return a list of (sel, start_addr, [u32 words])."""
    shapes = layer_shapes(layers)
    recs = []
    wbase = bbase = 0
    for li, L in enumerate(layers):
        h, w, c = shapes[li]
        oc = shapes[li + 1][2]
        my_wbase = my_bbase = 0
        if L["type"] != LAYER_POOL:
            idx = L["idx"].reshape(oc, -1)          # [out][tap], tap order = [in_ch][kr][kc] or [c][r][col]
            taps = idx.shape[1]
            groups = (oc + LANES - 1) // LANES
            words = []
            for g in range(groups):
                for t in range(taps):
                    v = 0
                    for lane in range(LANES):
                        o = g * LANES + lane
                        if o < oc:
                            v |= int(idx[o, t]) << (4 * lane)
                    words += [v & 0xFFFFFFFF, v >> 32]   # low half, then high half
            my_wbase, my_bbase = wbase, bbase
            recs.append((SEL_WEIGHT, 2 * wbase, words))
            recs.append((SEL_CODEBOOK, li * 16, [int(x) & 0xFFFFFFFF for x in L["codebook"]]))
            recs.append((SEL_BIAS, bbase, [int(x) & 0xFFFFFFFF for x in L["bias"]]))
            wbase += groups * taps
            bbase += oc
        desc = [L["type"], h, w, c, oc, L.get("shift", 0), 1 if L.get("relu") else 0, my_wbase, my_bbase]
        recs.append((SEL_DESC, li * 16, desc))
    recs.append((SEL_NUMLAYERS, 0, [len(layers)]))
    last = layers[-1]
    recs.append((SEL_SCALE, 0, [int(last["fa_in"] + last["fw"])]))
    assert wbase <= 8192 and bbase <= 2048 and len(layers) <= MAX_LAYERS
    return recs


def export_hw(layers, out_dir, test_imgs, n_vectors=5):
    recs = hw_records(layers)
    blob = bytearray(b"CNNW")
    lines = []
    for sel, addr, data in recs:
        if sel == SEL_SCALE:      # only the ARM uses this, not the FPGA
            blob += struct.pack("<III", 0x0E000000, 1, data[0])
            continue
        if sel == SEL_NUMLAYERS:
            blob += struct.pack("<II", 0x0F000000, 1) + struct.pack("<I", data[0])
            lines.append(f"{REG_NUM_LAYERS} {data[0]}")
            continue
        blob += struct.pack("<II", (sel << 24) | addr, len(data))
        blob += struct.pack(f"<{len(data)}I", *data)
        lines.append(f"{REG_MEM_ADDR} {(sel << 24) | addr}")
        # signed 32-bit so VHDL textio can read it as an integer
        lines += [f"{REG_MEM_DATA} {d - (1 << 32) if d >= (1 << 31) else d}" for d in data]
    blob += struct.pack("<II", 0xFFFFFFFF, 0)
    with open(os.path.join(out_dir, "hwWeights.bin"), "wb") as f:
        f.write(blob)
    with open(os.path.join(out_dir, "hwWrites.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")
    vdir = os.path.join(out_dir, "vectors")
    for n in range(n_vectors):
        with open(os.path.join(vdir, f"img{n}Writes.txt"), "w") as f:
            f.write(f"{REG_MEM_ADDR} {SEL_IMAGE << 24}\n")
            f.write("\n".join(f"{REG_MEM_DATA} {int(p)}" for p in test_imgs[n].ravel()) + "\n")
    return len(blob)


# ----------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--epochs", type=int, default=10, help="baseline training epochs")
    ap.add_argument("--finetune", type=int, default=2, help="epochs after each prune step / clustering")
    ap.add_argument("--out", default="out")
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--export-only", action="store_true",
                    help="skip training: reload out/quantLayers.pt and rewrite the export files")
    args = ap.parse_args()
    torch.manual_seed(args.seed)
    os.makedirs(args.out, exist_ok=True)
    log_lines = []

    def report(s):
        print(s)
        log_lines.append(s)

    train_dl, test_dl, train_ds, test_ds = loaders()
    test_imgs = test_ds.data.numpy()              # uint8 (10000,28,28)
    test_labels = test_ds.targets.numpy()
    if args.export_only:
        layers = torch.load(os.path.join(args.out, "quantLayers.pt"), weights_only=False)
        logits, outs = golden_inference(test_imgs, layers, keep=True)
        print(f"integer (hardware) accuracy {float((logits.argmax(1) == test_labels).mean()):.4f}")
        export(layers, args.out, test_imgs, test_labels, logits, outs)
        print(f"hwWeights.bin: {export_hw(layers, args.out, test_imgs)} bytes")
        return
    calib = train_ds.data.numpy()[:2000][:, None]  # calibration images for shifts

    model = Net()
    report("== 1. float baseline")
    train(model, train_dl, args.epochs, log="baseline")
    acc_float = test(model, test_dl)
    report(f"float accuracy {acc_float:.4f}")
    memory_report(model, report)
    torch.save(model.state_dict(), os.path.join(args.out, "modelFloat.pt"))

    report("== 2. pruning")
    prune_model(model, train_dl, test_dl, args.finetune, report)
    acc_pruned = test(model, test_dl)

    report("== 3. k-means clustering")
    maps = cluster_model(model)
    acc_clustered = test(model, test_dl)
    report(f"right after clustering: acc {acc_clustered:.4f}")
    train(model, train_dl, args.finetune, lr=2e-4,
          after_step=make_shared_weight_hook(model, maps), log="centroid fine-tune")
    acc_ft = test(model, test_dl)
    for name, mod in weighted_layers(model):
        u = np.unique(mod.weight.detach().numpy())
        report(f"  {name}: {mod.weight.numel()} weights, {len(u)} unique values, "
               f"{float((mod.weight == 0).float().mean()):.0%} zero")
    report(f"after centroid fine-tune: acc {acc_ft:.4f}")
    memory_report(model, report, index_bits=4)
    torch.save({"state": model.state_dict(),
                "maps": {k: (v[0], v[1]) for k, v in maps.items()}},
               os.path.join(args.out, "modelCompressed.pt"))

    report("== 4. fixed point (bit-exact hardware model)")
    layers = build_quant_layers(model, maps, calib)
    for L in layers:
        if L["type"] != LAYER_POOL:
            report(f"  {L['name']}: fw={L['fw']} fa_in={L['fa_in']} shift={L['shift']} "
                   f"fa_out={L['fa_out']} peak|acc|={L['calib_peak_acc']} "
                   f"codebook range {L['codebook'].min()}..{L['codebook'].max()}")
    logits, outs = golden_inference(test_imgs, layers, keep=True)
    acc_int = float((logits.argmax(1) == test_labels).mean())
    report(f"integer (hardware) accuracy {acc_int:.4f}")
    peak = max(int(np.abs(o).max()) for o in outs)
    report(f"largest value anywhere on the test set: {peak} (int32 limit {INT32_MAX})")

    torch.save(layers, os.path.join(args.out, "quantLayers.pt"))
    size = export(layers, args.out, test_imgs, test_labels, logits, outs)
    hw_size = export_hw(layers, args.out, test_imgs)
    report(f"== 5. exported weights.bin ({size} bytes), hwWeights.bin ({hw_size} bytes) "
           f"and test vectors to {args.out}/")
    report("")
    report(f"SUMMARY  float {acc_float:.2%} | pruned {acc_pruned:.2%} | "
           f"clustered {acc_ft:.2%} | integer hardware {acc_int:.2%}")
    with open(os.path.join(args.out, "report.txt"), "w") as f:
        f.write("\n".join(log_lines) + "\n")


if __name__ == "__main__":
    main()
