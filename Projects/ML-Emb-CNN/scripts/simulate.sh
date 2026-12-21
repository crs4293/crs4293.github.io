#!/bin/bash
# Runs tbCnn in GHDL for each golden test image and checks every logit.
#     ./scripts/simulate.sh          (images 0-4)
set -e
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$root/sim/work"
rm -rf "$work" && mkdir -p "$work" && cd "$work"
ghdl -a --std=08 "$root"/hdl/{CnnPkg,Ram,debounce,MacArray,ArgMax,PoolLayer,ConvLayer,DenseLayer,LayerController,cnnEngine,cnn}.vhd "$root/sim/tbCnn.vhd"
ghdl -e --std=08 tbCnn
out="$root/python/out"
pass=0
for i in ${@:-0 1 2 3 4}; do
    ghdl -r --std=08 tbCnn \
        "-gweightsFile=$out/hwWrites.txt" \
        "-gimageFile=$out/vectors/img${i}Writes.txt" \
        "-ggoldenFile=$out/vectors/img${i}L4Fc.txt" > "sim$i.log" 2>&1 || true
    echo "image $i ($(cat "$out/vectors/img${i}Label.txt")):"
    grep -E "inference took|predicted digit|PASS|FAIL|error" "sim$i.log" | sed 's/^.*(report note): /    /;s/^.*(report error): /    ERROR /'
    grep -q "PASS: all logits" "sim$i.log" && pass=$((pass + 1))
done
echo "$pass of ${#} image(s) passed" | sed "s/of 0 /of 5 /"
