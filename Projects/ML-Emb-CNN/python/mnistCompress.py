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

K = 16
int16Max = 32767
int32Max = 2**31 - 1

maxLayers = 8
maxCh = 32
bufWords = 26 * 26 * maxCh
weightBram36 = 16
totalBram36 = 60

layerConv, layerPool, layerFc = 1, 2, 3
flagRelu = 1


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
        return self.fc(x.flatten(1))


def weightedLayers(model):
    return [("conv1", model.conv1), ("conv2", model.conv2), ("fc", model.fc)]


def train(model, dl, epochs, lr=1e-3, afterStep=None, log=""):
    opt = torch.optim.Adam(model.parameters(), lr=lr)
    for ep in range(epochs):
        model.train()
        for x, y in dl:
            opt.zero_grad()
            F.cross_entropy(model(x), y).backward()
            opt.step()
            if afterStep:
                afterStep()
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


pruneTargets = {"conv1": 0.25, "conv2": 0.60, "fc": 0.80}
pruneSteps = 3


def pruneModel(model, trainDl, testDl, finetuneEpochs, report):
    for step in range(1, pruneSteps + 1):
        for name, mod in weightedLayers(model):
            total = pruneTargets[name] * step / pruneSteps
            prev = pruneTargets[name] * (step - 1) / pruneSteps
            prune.l1_unstructured(mod, "weight", amount=(total - prev) / (1 - prev))
        train(model, trainDl, finetuneEpochs, lr=5e-4, log=f"prune step {step}")
        acc = test(model, testDl)
        sparsity = {n: float((m.weight == 0).float().mean()) for n, m in weightedLayers(model)}
        report(f"prune step {step}: acc {acc:.4f}  zeros " +
               "  ".join(f"{n}={s:.0%}" for n, s in sparsity.items()))
    for _, mod in weightedLayers(model):
        prune.remove(mod, "weight")


def kmeansLayer(w):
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


def clusterModel(model):
    maps = {}
    for name, mod in weightedLayers(model):
        cb, idx = kmeansLayer(mod.weight.detach().numpy())
        maps[name] = (torch.tensor(idx), torch.tensor(cb, dtype=torch.float32))
        with torch.no_grad():
            mod.weight.copy_(maps[name][1][maps[name][0]])
    return maps


def makeSharedWeightHook(model, maps):
    mods = dict(weightedLayers(model))

    @torch.no_grad()
    def hook():
        for name, (idx, cb) in maps.items():
            w = mods[name].weight
            flatIdx = idx.ravel()
            sums = torch.zeros(K).index_add_(0, flatIdx, w.ravel())
            counts = torch.bincount(flatIdx, minlength=K).float().clamp(min=1)
            cb.copy_(sums / counts)
            cb[0] = 0.0
            w.copy_(cb[idx])
    return hook


def pickFw(codebook, bits=12):
    m = np.abs(codebook).max()
    return int(np.floor(np.log2((2 ** (bits - 1) - 1) / m)))


def buildQuantLayers(model, maps, calibImgs):
    fa = 8
    layers = []
    a = calibImgs.astype(np.int64)
    specs = [("conv1", model.conv1, True), ("pool",), ("conv2", model.conv2, True),
             ("pool",), ("fc", model.fc, False)]
    for spec in specs:
        if spec[0] == "pool":
            L = {"type": layerPool}
            a = runLayer(a, L)
            layers.append(L)
            continue
        name, mod, relu = spec
        idx, cb = maps[name]
        cb = cb.numpy().astype(np.float64)
        fw = pickFw(cb)
        cbQ = np.round(cb * 2 ** fw).astype(np.int64)
        biasQ = np.round(mod.bias.detach().numpy().astype(np.float64) * 2 ** (fa + fw)).astype(np.int64)
        L = {"type": layerConv if isinstance(mod, nn.Conv2d) else layerFc,
             "name": name, "idx": idx.numpy().astype(np.int64), "codebook": cbQ,
             "bias": biasQ, "relu": relu, "fa_in": fa, "fw": fw, "shift": 0}
        acc = runLayer(a, L, rawAcc=True)
        peak = int(np.abs(acc).max())
        assert peak < int32Max, f"{name}: accumulator overflow ({peak})"
        if relu:
            top = max(int(np.maximum(acc, 0).max()), 1)
            L["shift"] = max(0, int(np.ceil(np.log2(top * 2 / int16Max))))
            fa = fa + fw - L["shift"]
        L["fa_out"] = fa
        L["calib_peak_acc"] = peak
        a = runLayer(a, L)
        layers.append(L)
    return layers


def convWeights(L):
    return L["codebook"][L["idx"]]


def runLayer(a, L, rawAcc=False):
    if L["type"] == layerPool:
        n, c, h, w = a.shape
        h2, w2 = h // 2, w // 2
        a = a[:, :, :h2 * 2, :w2 * 2].reshape(n, c, h2, 2, w2, 2)
        return a.max(axis=(3, 5))
    W = convWeights(L)
    if L["type"] == layerConv:
        n, c, h, w = a.shape
        oh, ow = h - 2, w - 2
        cols = np.stack([a[:, :, r:r + oh, s:s + ow] for r in range(3) for s in range(3)], axis=2)
        cols = cols.reshape(n, c * 9, oh * ow)
        acc = np.einsum("ok,nkp->nop", W.reshape(W.shape[0], -1), cols)
        acc = acc.reshape(n, W.shape[0], oh, ow) + L["bias"][None, :, None, None]
    else:
        acc = a.reshape(a.shape[0], -1) @ W.T + L["bias"][None, :]
    if rawAcc or not L["relu"]:
        return acc
    acc = np.maximum(acc, 0)
    return np.minimum(acc >> L["shift"], int16Max)


def goldenInference(imgsU8, layers, keep=False):
    a = imgsU8.astype(np.int64)[:, None]
    outs = []
    for L in layers:
        a = runLayer(a, L)
        outs.append(a)
    return (a, outs) if keep else a


def memoryReport(model, report, indexBits=None):
    totalW = 0
    report(f"{'layer':8s}{'weights':>9s}{'int16 bits':>12s}{'clustered bits':>16s}")
    for name, mod in weightedLayers(model):
        n = mod.weight.numel()
        totalW += n
        clustered = n * indexBits + K * 16 if indexBits else n * 16
        report(f"{name:8s}{n:9d}{n * 16:12d}{clustered:16d}")
    largestMap = 26 * 26 * 8
    bufBlocks = 2 * int(np.ceil(bufWords / 2048))
    wBlocks = int(np.ceil(totalW / (8192 if indexBits == 4 else 2048)))
    report(f"total weights {totalW}; this net's largest feature map {largestMap} words "
           f"(engine buffers sized for {bufWords})")
    report(f"BRAM36: activation buffers {bufBlocks} + weights needed {wBlocks} "
           f"(engine reserves {weightBram36}) = {bufBlocks + weightBram36} of {totalBram36}")


def export(layers, outDir, testImgs, testLabels, logits, outs, nVectors=5):
    shapes = [(28, 28, 1)]
    for L in layers:
        h, w, c = shapes[-1]
        if L["type"] == layerConv:
            shapes.append((h - 2, w - 2, L["idx"].shape[0]))
        elif L["type"] == layerPool:
            shapes.append((h // 2, w // 2, c))
        else:
            shapes.append((1, 1, L["idx"].shape[0]))

    blob = bytearray(b"CNN1") + struct.pack("<H", len(layers))
    for i, L in enumerate(layers):
        h, w, c = shapes[i]
        oc = shapes[i + 1][2]
        payload = b""
        if L["type"] != layerPool:
            assert L["codebook"].min() >= -32768 and L["codebook"].max() <= int16Max
            payload += struct.pack(f"<{K}h", *L["codebook"].tolist())
            payload += struct.pack(f"<{oc}i", *L["bias"].tolist())
            idx = L["idx"].ravel().astype(np.uint8)
            if len(idx) % 2:
                idx = np.append(idx, 0)
            payload += bytes((idx[0::2] | (idx[1::2] << 4)).tolist())
        if len(payload) % 2:
            payload += b"\0"
        flags = flagRelu if L.get("relu") else 0
        blob += struct.pack("<8H", L["type"], h, w, c, oc, L.get("shift", 0), flags, len(payload) // 2)
        blob += payload
    with open(os.path.join(outDir, "weights.bin"), "wb") as f:
        f.write(blob)

    vdir = os.path.join(outDir, "vectors")
    os.makedirs(vdir, exist_ok=True)
    names = [f"L{i}{L.get('name', 'pool').capitalize()}" for i, L in enumerate(layers)]
    for n in range(nVectors):
        np.savetxt(os.path.join(vdir, f"img{n}Input.txt"), testImgs[n].ravel(), fmt="%d")
        for li, nm in enumerate(names):
            np.savetxt(os.path.join(vdir, f"img{n}{nm}.txt"), outs[li][n].ravel(), fmt="%d")
        with open(os.path.join(vdir, f"img{n}Label.txt"), "w") as f:
            f.write(f"label {testLabels[n]} predicted {int(logits[n].argmax())}\n")
    return len(blob)


LANES = 16
selImage, selWeight, selCodebook, selBias, selDesc, selScale, selNumlayers = 0, 1, 2, 3, 4, 14, 15
regMemAddr, regMemData, regNumLayers = 0x08, 0x0C, 0x10


def layerShapes(layers):
    shapes = [(28, 28, 1)]
    for L in layers:
        h, w, c = shapes[-1]
        if L["type"] == layerConv:
            shapes.append((h - 2, w - 2, L["idx"].shape[0]))
        elif L["type"] == layerPool:
            shapes.append((h // 2, w // 2, c))
        else:
            shapes.append((1, 1, L["idx"].shape[0]))
    return shapes


def hwRecords(layers):
    shapes = layerShapes(layers)
    recs = []
    wbase = bbase = 0
    for li, L in enumerate(layers):
        h, w, c = shapes[li]
        oc = shapes[li + 1][2]
        myWbase = myBbase = 0
        if L["type"] != layerPool:
            idx = L["idx"].reshape(oc, -1)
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
                    words += [v & 0xFFFFFFFF, v >> 32]
            myWbase, myBbase = wbase, bbase
            recs.append((selWeight, 2 * wbase, words))
            recs.append((selCodebook, li * 16, [int(x) & 0xFFFFFFFF for x in L["codebook"]]))
            recs.append((selBias, bbase, [int(x) & 0xFFFFFFFF for x in L["bias"]]))
            wbase += groups * taps
            bbase += oc
        desc = [L["type"], h, w, c, oc, L.get("shift", 0), 1 if L.get("relu") else 0, myWbase, myBbase]
        recs.append((selDesc, li * 16, desc))
    recs.append((selNumlayers, 0, [len(layers)]))
    last = layers[-1]
    recs.append((selScale, 0, [int(last["fa_in"] + last["fw"])]))
    assert wbase <= 8192 and bbase <= 2048 and len(layers) <= maxLayers
    return recs


def exportHw(layers, outDir, testImgs, nVectors=5):
    recs = hwRecords(layers)
    blob = bytearray(b"CNNW")
    lines = []
    for sel, addr, data in recs:
        if sel == selScale:
            blob += struct.pack("<III", 0x0E000000, 1, data[0])
            continue
        if sel == selNumlayers:
            blob += struct.pack("<II", 0x0F000000, 1) + struct.pack("<I", data[0])
            lines.append(f"{regNumLayers} {data[0]}")
            continue
        blob += struct.pack("<II", (sel << 24) | addr, len(data))
        blob += struct.pack(f"<{len(data)}I", *data)
        lines.append(f"{regMemAddr} {(sel << 24) | addr}")
        lines += [f"{regMemData} {d - (1 << 32) if d >= (1 << 31) else d}" for d in data]
    blob += struct.pack("<II", 0xFFFFFFFF, 0)
    with open(os.path.join(outDir, "hwWeights.bin"), "wb") as f:
        f.write(blob)
    with open(os.path.join(outDir, "hwWrites.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")
    vdir = os.path.join(outDir, "vectors")
    for n in range(nVectors):
        with open(os.path.join(vdir, f"img{n}Writes.txt"), "w") as f:
            f.write(f"{regMemAddr} {selImage << 24}\n")
            f.write("\n".join(f"{regMemData} {int(p)}" for p in testImgs[n].ravel()) + "\n")
    return len(blob)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--epochs", type=int, default=10, help="baseline training epochs")
    ap.add_argument("--finetune", type=int, default=2, help="epochs after each prune step / clustering")
    ap.add_argument("--out", default="out")
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--export-only", dest="exportOnly", action="store_true",
                    help="skip training: reload out/quantLayers.pt and rewrite the export files")
    args = ap.parse_args()
    torch.manual_seed(args.seed)
    os.makedirs(args.out, exist_ok=True)
    logLines = []

    def report(s):
        print(s)
        logLines.append(s)

    trainDl, testDl, trainDs, testDs = loaders()
    testImgs = testDs.data.numpy()
    testLabels = testDs.targets.numpy()
    if args.exportOnly:
        layers = torch.load(os.path.join(args.out, "quantLayers.pt"), weights_only=False)
        logits, outs = goldenInference(testImgs, layers, keep=True)
        print(f"integer (hardware) accuracy {float((logits.argmax(1) == testLabels).mean()):.4f}")
        export(layers, args.out, testImgs, testLabels, logits, outs)
        print(f"hwWeights.bin: {exportHw(layers, args.out, testImgs)} bytes")
        return
    calib = trainDs.data.numpy()[:2000][:, None]

    model = Net()
    report("== 1. float baseline")
    train(model, trainDl, args.epochs, log="baseline")
    accFloat = test(model, testDl)
    report(f"float accuracy {accFloat:.4f}")
    memoryReport(model, report)
    torch.save(model.state_dict(), os.path.join(args.out, "modelFloat.pt"))

    report("== 2. pruning")
    pruneModel(model, trainDl, testDl, args.finetune, report)
    accPruned = test(model, testDl)

    report("== 3. k-means clustering")
    maps = clusterModel(model)
    accClustered = test(model, testDl)
    report(f"right after clustering: acc {accClustered:.4f}")
    train(model, trainDl, args.finetune, lr=2e-4,
          afterStep=makeSharedWeightHook(model, maps), log="centroid fine-tune")
    accFt = test(model, testDl)
    for name, mod in weightedLayers(model):
        u = np.unique(mod.weight.detach().numpy())
        report(f"  {name}: {mod.weight.numel()} weights, {len(u)} unique values, "
               f"{float((mod.weight == 0).float().mean()):.0%} zero")
    report(f"after centroid fine-tune: acc {accFt:.4f}")
    memoryReport(model, report, indexBits=4)
    torch.save({"state": model.state_dict(),
                "maps": {k: (v[0], v[1]) for k, v in maps.items()}},
               os.path.join(args.out, "modelCompressed.pt"))

    report("== 4. fixed point (bit-exact hardware model)")
    layers = buildQuantLayers(model, maps, calib)
    for L in layers:
        if L["type"] != layerPool:
            report(f"  {L['name']}: fw={L['fw']} fa_in={L['fa_in']} shift={L['shift']} "
                   f"fa_out={L['fa_out']} peak|acc|={L['calib_peak_acc']} "
                   f"codebook range {L['codebook'].min()}..{L['codebook'].max()}")
    logits, outs = goldenInference(testImgs, layers, keep=True)
    accInt = float((logits.argmax(1) == testLabels).mean())
    report(f"integer (hardware) accuracy {accInt:.4f}")
    peak = max(int(np.abs(o).max()) for o in outs)
    report(f"largest value anywhere on the test set: {peak} (int32 limit {int32Max})")

    torch.save(layers, os.path.join(args.out, "quantLayers.pt"))
    size = export(layers, args.out, testImgs, testLabels, logits, outs)
    hwSize = exportHw(layers, args.out, testImgs)
    report(f"== 5. exported weights.bin ({size} bytes), hwWeights.bin ({hwSize} bytes) "
           f"and test vectors to {args.out}/")
    report("")
    report(f"SUMMARY  float {accFloat:.2%} | pruned {accPruned:.2%} | "
           f"clustered {accFt:.2%} | integer hardware {accInt:.2%}")
    with open(os.path.join(args.out, "report.txt"), "w") as f:
        f.write("\n".join(logLines) + "\n")


if __name__ == "__main__":
    main()
