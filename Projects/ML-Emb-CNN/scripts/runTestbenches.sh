#!/bin/bash
# Runs every module testbench in GHDL, records its signals (including FSM states)
# through sim/tools/traceVpi.so, and draws the waveforms into docs/waves/*.svg.
#     ./scripts/runTestbenches.sh
set -e
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$root/sim/work"
mkdir -p "$work" && cd "$work"
vpiLib=/usr/lib/ghdl/mcode
gcc -O2 -shared -fPIC -I/usr/lib/ghdl/include/ghdl -o traceVpi.so "$root/sim/tools/traceVpi.c" -L$vpiLib -lghdlvpi

ghdl -a --std=08 "$root"/hdl/{CnnPkg,Ram,debounce,MacArray,ArgMax,PoolLayer,ConvLayer,DenseLayer,LayerController,cnnEngine,cnn}.vhd
for tb in tbDebounce tbArgMax tbMacArray tbPoolLayer tbLayerController tbCnn; do
    ghdl -a --std=08 "$root/sim/$tb.vhd"
    ghdl -e --std=08 "$tb"
done

run() {
    local tb=$1 trace=$2; shift 2
    echo "== $tb"
    TRACE_FILE="$trace" LD_LIBRARY_PATH=$vpiLib ghdl -r --std=08 "$tb" --vpi=./traceVpi.so "$@" 2>&1 \
        | grep -E "report|error" | sed 's/.*(report note): /    /;s/.*(report error): /    ERROR /'
}
run tbDebounce debounce.trace
run tbArgMax argMax.trace
run tbMacArray macArray.trace
run tbPoolLayer poolLayer.trace
run tbLayerController layerController.trace
out="$root/python/out"
TRACE_SIGNALS=layercontroller1.currentstate,layercontroller1.layer,convlayer1.currentstate,cnn1.startpulse,cnnengine1.busy,cnnengine1.done,cnnengine1.pred,tbcnn.clk,macarray1.pipebusy,macarray1.load,macarray1.readissued,cnnengine1.actwe \
    run tbCnn cnn.trace "-gweightsFile=$out/hwWrites.txt" "-gimageFile=$out/vectors/img0Writes.txt" "-ggoldenFile=$out/vectors/img0L4Fc.txt"

cd "$root/sim"
for cfg in waves/*.json; do
    python3 tools/wavePlot.py "$cfg" > /dev/null
done
echo "waveforms written to docs/waves/"
