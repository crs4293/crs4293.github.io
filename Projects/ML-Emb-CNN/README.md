# MNIST CNN accelerator on a Zybo Z7-10

![Handwritten digit goes into the FPGA CNN, which predicts 7](docs/images/cnnClipArt.png)

A convolutional neural network that recognises handwritten digits, running in the programmable logic of a Xilinx Zynq-7010 (Digilent Zybo Z7-10). I trained, pruned and k-means-compressed the network in PyTorch, then built a VHDL engine that runs it with bit-exact integer arithmetic. The ARM core loads the weights and images over UART and prints the softmax probabilities, and the board's LEDs show the predicted digit.

| | |
|---|---|
| **Accuracy** | 98.06% on the 10,000 MNIST test images (integer hardware model; the float model gets 98.49%) |
| **Speed** | 31,127 clock cycles per image, which is **0.16 ms at 200 MHz** |
| **Timing** | Meets 200 MHz: worst setup slack +0.025 ns, worst hold slack +0.023 ns |
| **Size** | 5,708 LUTs (32.4%), 8,957 flip-flops (25.4%), 50 BRAM tiles (83%), 16 DSPs (20%) |
| **Weights** | 5,224 weights stored as 4-bit codebook indices (about 21 kbit instead of 84 kbit) |
| **Verification** | GHDL testbenches for every key block, plus a full-system test where all 10 logits match the Python model exactly on 5 test images |

![Vivado block design](docs/screenshots/blockDesign.png)

## Demo

I draw a digit on the laptop, it is sent to the board over UART, and the FPGA classifies it. The laptop window shows the probabilities and the four LEDs on the Zybo show the predicted digit in binary.

<table>
<tr>
<td width="50%"><video src="docs/demo.mp4" controls muted playsinline width="100%"></video></td>
<td width="50%"><img src="docs/images/ledBinary.png" alt="The four LEDs show the predicted digit in binary: LD3 is worth 8, LD2 4, LD1 2 and LD0 1"></td>
</tr>
</table>

## How it works

```mermaid
flowchart LR
    PC["PC<br/>sendToBoard.py / drawToBoard.py"] -- "USB UART 115200" --> ARM["ARM Cortex-A9<br/>main.c"]
    ARM -- "AXI4-Lite (GP0)<br/>0x43C00000" --> REGS["cnn<br/>AXI registers"]
    subgraph PL["Programmable logic"]
        REGS --> RAMS["Block RAMs<br/>image / weights / biases<br/>codebooks / layer descriptors"]
        RAMS --> ENGINE["cnnEngine"]
        ENGINE --> LOGITS["10 logits + argmax"]
        BTN["BTN0"] --> DEB["debounce"] --> REGS
    end
    LOGITS --> LED["LD0-LD3<br/>digit in binary"]
    LOGITS -- "logits" --> ARM
    ARM -- "softmax %" --> PC
```

1. **Weight mode** (all LEDs on): the PC sends `hwWeights.bin`. The ARM writes every word into the accelerator's memories through the AXI registers.
2. Press **BTN0** to switch to **image mode**. The PC sends a 28x28 image, the ARM writes it into buffer A and starts the engine.
3. The engine runs every layer, writes the 10 logits, and the argmax drives the LEDs. The ARM reads the logits and prints the softmax probabilities. Softmax runs on the ARM because `exp()` in fabric would cost a lot of LUTs for something the ARM does in microseconds.

### The network

```mermaid
flowchart LR
    I["Input<br/>28x28x1"] --> C1["Conv 3x3<br/>26x26x8<br/>ReLU"] --> P1["Max pool 2x2<br/>13x13x8"] --> C2["Conv 3x3<br/>11x11x16<br/>ReLU"] --> P2["Max pool 2x2<br/>5x5x16"] --> F["Dense<br/>400 to 10"] --> A["ArgMax<br/>digit"]
```

Compression pipeline (`python/mnistCompress.py`): train in float, prune 25/60/80% of the conv1/conv2/dense weights, k-means cluster each layer to 16 values, fine-tune the centroids, then convert to fixed point. Every operation in the Python integer model has a twin in the VHDL, which is what makes bit-exact checking possible.

| Stage | Accuracy |
|---|---|
| Float | 98.49% |
| Pruned | 98.04% |
| k-means, 16 values per layer | 98.06% |
| Integer (what the FPGA computes) | **98.06%** |

### The engine

```mermaid
flowchart TB
    LC["LayerController<br/>steps through the fixed layer table,<br/>starts each block"]
    LC --> CONV["ConvLayer<br/>3x3 convolution"]
    LC --> POOL["PoolLayer<br/>2x2 max pool"]
    LC --> DENSE["DenseLayer<br/>fully connected"]
    CONV --> MAC["MacArray<br/>16 lanes: codebook lookup,<br/>multiply, accumulate"]
    DENSE --> MAC
    LC --> AM["ArgMax"]
    CONV & POOL & DENSE <--> BUF[("Feature map buffers A and B<br/>ping-pong between layers")]
```

* **Fixed network shape.** The layer sizes are constants in `CnnPkg.vhd` (conv 8, pool, conv 16, pool, dense 400 to 10), so the `LayerController` does not compute them at run time. The descriptors the ARM sends only supply each layer's shift, ReLU flag and weight/bias start address. Retraining the same shape needs no new bitstream. Layers ping-pong between buffers A and B.
* **Deep pipelines.** Every memory read goes through registers on both sides of the block RAM, and the MAC array has a 7-stage pipeline. Conv results are written while the next pixel is already computing, and the pool streams one read per clock. That is what lets it close timing at 200 MHz.
* **16 parallel lanes.** Each clock, one activation is read and multiplied by 16 weights at once (16 DSP slices). In a conv layer the lanes are output channels; in the dense layer they are neurons, so all 10 outputs run in parallel.
* **k-means weights in hardware.** The weight RAM stores 4-bit indices, 16 per 64-bit word. Each lane looks up its index in the layer's 16-entry codebook before multiplying.

## Testbenches

Every testbench checks its own results and prints `PASS`/`FAIL`, and the waveforms below are generated straight from those GHDL runs. The FSM state is drawn by name, so you can follow exactly what each block is doing. To rerun all of them and redraw the images:

```bash
./scripts/runTestbenches.sh
```

### debounce: one clean press from a bouncing button
The raw button bounces 8 times on press and 8 on release. The counter only reaches `stableCycles` once the synced input stops changing, so the output changes exactly once each way.

![debounce waveform](docs/waves/debounce.svg)

### MacArray: 16 multiply-accumulate lanes
Load the biases, then stream 3 activations through. `dataValid` and `productValid` mark the start and end of the pipeline (codebook lookup, multiply, register, accumulate). Every lane ends at bias + (2 + 3 - 1) x weight.

![MacArray waveform](docs/waves/macArray.svg)

### PoolLayer: 2x2 max pooling
The FSM stays in `PoolRead` and streams one read per clock. The 4 taps of each window arrive back to back through the read pipeline, `largest` keeps the maximum, and an output is written every 4 clocks: 5, 8, -1, 12. The test pools two 4x4 channels and checks all 8 outputs.

![PoolLayer waveform](docs/waves/poolLayer.svg)

### LayerController: running the whole network
With dummy layer blocks that finish after a few cycles, you can see the controller step through all 5 layers. It loads each layer's size from the fixed table (26, 13, 11, 5, 1), starts the right block, waits in `Flush` for the pipeline to empty, swaps buffers (`srcIsA`), and finishes with the argmax.

![LayerController waveform](docs/waves/layerController.svg)

### ArgMax: picking the digit
Walks the 10 logits, keeping the best so far. The test also covers all-negative logits and ties, where the first one wins.

![ArgMax waveform](docs/waves/argMax.svg)

### Full system: one image through the real design
`tbCnn` drives the AXI port exactly like the ARM does: it loads the weights, loads test image 0 (a 7) and writes CTRL = 1. After 31,127 clocks `done` rises, `pred` = 7, and all 10 logits match the Python integer model. The second picture zooms in on the first output pixels of conv1.

![Full system waveform](docs/waves/cnnOverview.svg)

![ConvLayer waveform](docs/waves/convLayer.svg)

## Performance and speedup

The timings below measure compute only, from the moment an image is in memory until the prediction is ready. Sending the image over UART is left out because it is the same for every option and would hide the difference. The FPGA and ARM numbers were measured on the Zybo over 200 test images, and the laptop numbers are the median of 25 passes over the same 200 images (batch size 1, on AC power); the first design's cycle count also matched the GHDL simulation exactly (43,990 cycles per image). The current 200 MHz design takes 31,127 cycles in simulation; its time is that count at the 200 MHz clock it closes timing at, and it has not been timed on the board yet.

| Where the network runs | Clock | Cycles per image | Time per image | vs. ARM |
|---|---|---:|---:|---:|
| **FPGA engine, current design** | 200 MHz | **31k** | **156 µs** | **8.8x faster** |
| FPGA engine, first design (measured on the board) | 100 MHz | 44k | 440 µs | 3.1x faster |
| ARM Cortex-A9 on the same chip, C at `-O2` | 667 MHz | 910k | 1,364 µs | 1.0x |
| Laptop Intel i7-12700H, PyTorch, 1 thread | up to 4.7 GHz | n/a | 79 µs | 17x faster |
| Laptop Intel i7-12700H, PyTorch, 14 threads | up to 4.7 GHz | n/a | 73 µs | 19x faster |

**What the numbers say**

- The FPGA engine needs **29x fewer clock cycles** than the ARM core to classify a digit. It runs at a clock more than 3 times slower and still finishes 8.8 times sooner, because 16 multiply-accumulate lanes work in parallel every cycle and the weights sit in on-chip block RAM next to them.
- The ARM core runs one multiply at a time and has to fetch every weight through its cache, which is where most of its 910k cycles go.
- A desktop-class laptop CPU is still faster in raw time. It runs at a far higher clock, with wide vector units and a large cache, and draws tens of watts. The FPGA does the job in about a sixth of a millisecond on a board that draws a couple of watts.

**How it got from 3.1x to 8.8x.** The first design took 43,990 cycles at 100 MHz. Fixing the network shape in hardware removed the run-time size calculations, and pipelining every memory access and the MAC array cut it to 31,127 cycles while letting the clock double to 200 MHz.

## Implementation

| Elaborated design | Synthesized netlist |
|---|---|
| ![Elaborated schematic](docs/screenshots/elaboratedSchematic.png) | ![Synthesized schematic](docs/screenshots/synthesizedSchematic.png) |

| Device before placement | Device after place and route |
|---|---|
| ![Device before placement](docs/screenshots/deviceBeforePlacement.png) | ![Device after placement](docs/screenshots/deviceAfterPlacement.png) |

Full reports: [timing](docs/reports/timing.txt) and [utilization](docs/reports/utilization.txt).

## Repository layout

| Folder | Contents |
|---|---|
| `hdl/` | VHDL: `cnn` (AXI top level), `cnnEngine`, `LayerController`, `ConvLayer`, `PoolLayer`, `DenseLayer`, `MacArray`, `ArgMax`, `Ram`, `debounce`, `CnnPkg` |
| `sim/` | Testbenches (`tbCnn`, `tbLayerController`, `tbPoolLayer`, `tbMacArray`, `tbArgMax`, `tbDebounce`), waveform configs, and the trace tools |
| `constraints/` | Zybo Z7-10 pins (BTN0, LD0-LD3) |
| `scripts/` | `createProject.tcl`, `build.tcl`, `createVitis.py`, `runOnBoard.tcl`, `simulate.sh`, `runTestbenches.sh` |
| `sw/` | `main.c`, the ARM program (UART protocol, AXI writes, softmax) |
| `python/` | Training and compression (`mnistCompress.py`), board link (`sendToBoard.py`), draw-a-digit demo (`drawToBoard.py`), and the exported weights and test vectors |
| `docs/` | Waveforms, screenshots and reports |

## Build it

Tools: Vivado and Vitis 2026.1 (with Zynq-7000 device support), GHDL, Python 3 with PyTorch.

```bash
./scripts/simulate.sh                                     # full-system test on 5 images
vivado -mode batch -source scripts/createProject.tcl      # project + block design in vivado/
vivado -mode batch -source scripts/build.tcl              # bitstream + vivado/system.xsa
vitis -s scripts/createVitis.py                           # platform + ARM app in vitis/
```

Then program the board from Vitis and talk to it from the PC:

```bash
python3 python/sendToBoard.py /dev/ttyUSB1 weights        # board prints WEIGHTS OK
# press BTN0 for image mode
python3 python/sendToBoard.py /dev/ttyUSB1 image --index 0
python3 python/sendToBoard.py /dev/ttyUSB1 test --count 200
python3 python/drawToBoard.py /dev/ttyUSB1                # draw your own digit
```

### AXI register map (base `0x43C00000`)

| Offset | Register | Use |
|---|---|---|
| 0x00 | CTRL | write 1 to start |
| 0x04 | STATUS | bit 0 busy, bit 1 done, bits 7:4 digit, bit 8 button, bits 31:16 button presses |
| 0x08 | MEM_ADDR | bits 27:24 memory select (0 image, 1 weights, 2 codebook, 3 bias, 4 descriptors), bits 19:0 address |
| 0x0C | MEM_DATA | write a word; the address auto-increments |
| 0x10 | NUM_LAYERS | ignored (the layer count is fixed in `CnnPkg.vhd`) |
| 0x14 | LED_CTRL | bit 4 override, bits 3:0 value |
| 0x18 | ID | reads `0x434E4E31` ("CNN1") |
| 0x40-0x7C | LOGITS | 16 x int32 |


<script type="module">
import mermaid from 'https://cdn.jsdelivr.net/npm/mermaid@11/dist/mermaid.esm.min.mjs';
document.querySelectorAll('code.language-mermaid').forEach(code => {
  const d = document.createElement('div');
  d.className = 'mermaid';
  d.textContent = code.textContent;
  (code.closest('div.language-mermaid') || code.closest('pre')).replaceWith(d);
});
mermaid.initialize({ startOnLoad: false, theme: 'neutral' });
mermaid.run();
</script>
