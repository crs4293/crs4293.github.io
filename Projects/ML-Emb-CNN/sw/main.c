/*
 * ARM (PS) program for the CNN accelerator on the Zybo Z7-10. Vitis, standalone.
 *
 * UART (micro-USB, 115200 8N1) protocol, driven by python/sendToBoard.py:
 *   Weight mode (at start-up, LEDs all on):
 *       host sends hwWeights.bin ("CNNW" + records); every word is written into the
 *       accelerator's memories through its AXI registers.
 *   Image mode (press BTN0 to switch, press again to go back):
 *       host sends "IMG0" + 784 pixel bytes; the image is written into buffer A,
 *       the FPGA runs every layer, the LEDs show the digit, and the ARM prints
 *       the softmax probabilities.
 */
#include "xil_io.h"
#include "xil_printf.h"
#include "xparameters.h"
#include "xuartps_hw.h"

#define CNN_BASE        0x43C00000u   /* from the block design's Address Editor */
#define REG_CTRL        0x00
#define REG_STATUS      0x04
#define REG_MEM_ADDR    0x08
#define REG_MEM_DATA    0x0C
#define REG_NUM_LAYERS  0x10
#define REG_LED_CTRL    0x14
#define REG_ID          0x18
#define REG_LOGITS      0x40

#define UART_BASE       STDIN_BASEADDRESS
#define NUM_CLASSES     10
#define IMG_PIXELS      784

static u32 rd(u32 off) { return Xil_In32(CNN_BASE + off); }
static void wr(u32 off, u32 v) { Xil_Out32(CNN_BASE + off, v); }

static u16 last_press;
static int weights_loaded = 0;
static int logit_shift = 21;

/* ---- ARM cycle counter (PMU CCNT, counts every CPU clock, 667 MHz on the Zybo) ---- */
static void ccnt_init(void)
{
    __asm__ volatile("mcr p15, 0, %0, c9, c12, 0" :: "r"(1 | 4));          /* enable, reset CCNT */
    __asm__ volatile("mcr p15, 0, %0, c9, c12, 1" :: "r"(0x80000000u));    /* enable CCNT */
}
static inline u32 ccnt(void)
{
    u32 v;
    __asm__ volatile("mrc p15, 0, %0, c9, c13, 0" : "=r"(v));
    return v;
}

/* ---- copy of everything written to the accelerator, for the ARM software model ---- */
#define MAX_LAYERS 8
#define W_WORDS    8192
#define BIAS_N     2048
#define ACT_N      21632
static u32 sh_w32[2 * W_WORDS];               /* weight RAM as 32-bit halves (low, high) */
static s16 sh_cb[MAX_LAYERS * 16];
static s32 sh_bias[BIAS_N];
static u32 sh_desc[MAX_LAYERS * 16];
static u32 sh_layers;

static void shadow_write(u32 sel, u32 addr, u32 v)
{
    switch (sel) {
    case 1: if (addr < 2 * W_WORDS) sh_w32[addr] = v; break;
    case 2: if (addr < MAX_LAYERS * 16) sh_cb[addr] = (s16)(v & 0xFFFF); break;
    case 3: if (addr < BIAS_N) sh_bias[addr] = (s32)v; break;
    case 4: if (addr < MAX_LAYERS * 16) sh_desc[addr] = v; break;
    default: break;
    }
}

/* Weights decoded once to plain int16 arrays [out][tap], the way a CPU program would
 * hold them (no 4-bit lookups in the inner loop). */
static s16 sw_w[131072];
static u32 sw_woff[MAX_LAYERS];

static void sw_prepare(void)
{
    u32 pos = 0;
    for (u32 l = 0; l < sh_layers; l++) {
        const u32 *d = &sh_desc[l * 16];
        u32 typ = d[0], H = d[1], W = d[2], C = d[3], O = d[4], wbase = d[7];
        sw_woff[l] = pos;
        if (typ == 2) continue;
        u32 taps = (typ == 1) ? C * 9 : C * H * W;
        for (u32 o = 0; o < O; o++) {
            u32 grp = o / 16, lane = o % 16;
            for (u32 t = 0; t < taps; t++) {
                u32 word = wbase + grp * taps + t;
                u32 half = sh_w32[2 * word + (lane >= 8)];
                u32 nib = (half >> (4 * (lane & 7))) & 0xF;
                if (pos < sizeof sw_w / sizeof sw_w[0]) sw_w[pos++] = sh_cb[l * 16 + nib];
            }
        }
    }
}

static inline s16 requant(s32 a, u32 sh, u32 relu)
{
    if (relu && a < 0) a = 0;
    a >>= sh;
    if (a > 32767) return 32767;
    if (a < -32768) return -32768;
    return (s16)a;
}

static s16 act_a[ACT_N], act_b[ACT_N];

/* The same network as cnn_engine.vhd, on the ARM. Returns the predicted digit. */
static int sw_infer(const u8 *img, s32 *logits)
{
    s16 *in = act_a, *out = act_b, *tmp;
    for (int i = 0; i < IMG_PIXELS; i++) in[i] = img[i];
    for (u32 l = 0; l < sh_layers; l++) {
        const u32 *d = &sh_desc[l * 16];
        u32 typ = d[0], H = d[1], W = d[2], C = d[3], O = d[4], sh = d[5], relu = d[6] & 1;
        const s32 *bias = &sh_bias[d[8]];
        const s16 *w = &sw_w[sw_woff[l]];
        int last = (l + 1 == sh_layers);
        u32 HW = H * W;
        if (typ == 2) {                                  /* 2x2 max pool */
            u32 OH = H / 2, OW = W / 2, k = 0;
            for (u32 c = 0; c < C; c++)
                for (u32 r = 0; r < OH; r++)
                    for (u32 q = 0; q < OW; q++) {
                        const s16 *p = &in[c * HW + 2 * r * W + 2 * q];
                        s16 m = p[0];
                        if (p[1] > m) m = p[1];
                        if (p[W] > m) m = p[W];
                        if (p[W + 1] > m) m = p[W + 1];
                        out[k++] = m;
                    }
        } else if (typ == 1) {                           /* 3x3 conv, valid */
            u32 OH = H - 2, OW = W - 2, taps = C * 9;
            for (u32 o = 0; o < O; o++) {
                const s16 *wo = &w[o * taps];
                for (u32 r = 0; r < OH; r++)
                    for (u32 q = 0; q < OW; q++) {
                        s32 acc = bias[o];
                        const s16 *wp = wo;
                        for (u32 ic = 0; ic < C; ic++) {
                            const s16 *p = &in[ic * HW + r * W + q];
                            acc += p[0] * wp[0] + p[1] * wp[1] + p[2] * wp[2]
                                 + p[W] * wp[3] + p[W + 1] * wp[4] + p[W + 2] * wp[5]
                                 + p[2 * W] * wp[6] + p[2 * W + 1] * wp[7] + p[2 * W + 2] * wp[8];
                            wp += 9;
                        }
                        if (last) { if (o < 16) logits[o] = acc; }
                        else out[o * OH * OW + r * OW + q] = requant(acc, sh, relu);
                    }
            }
        } else {                                         /* fully connected */
            u32 taps = C * HW;
            for (u32 o = 0; o < O; o++) {
                const s16 *wo = &w[o * taps];
                s32 acc = bias[o];
                for (u32 t = 0; t < taps; t++) acc += in[t] * wo[t];
                if (last) { if (o < 16) logits[o] = acc; }
                else out[o] = requant(acc, sh, relu);
            }
        }
        tmp = in; in = out; out = tmp;
    }
    u32 O = sh_desc[(sh_layers - 1) * 16 + 4];
    int best = 0;
    for (u32 i = 1; i < O && i < 16; i++) if (logits[i] > logits[best]) best = (int)i;
    return best;
}

/* The FPGA counts debounced BTN0 presses; a change in the count means a press. */
static int button_pressed(void)
{
    u16 c = (u16)(rd(REG_STATUS) >> 16);
    if (c != last_press) { last_press = c; return 1; }
    return 0;
}

/* Next UART byte, or -1 if BTN0 was pressed while waiting. */
static int get_byte(void)
{
    while (!XUartPs_IsReceiveData(UART_BASE)) {
        if (button_pressed()) return -1;
    }
    return (int)(XUartPs_ReadReg(UART_BASE, XUARTPS_FIFO_OFFSET) & 0xFF);
}

static int get_u32(u32 *v)
{
    u32 x = 0;
    for (int i = 0; i < 4; i++) {
        int b = get_byte();
        if (b < 0) return -1;
        x |= (u32)b << (8 * i);
    }
    *v = x;
    return 0;
}

/* Wait for one of two 4-byte markers (e.g. "CNNW" or the mode switch "GOIM").
 * Returns 0 for the first, 1 for the second, -1 on a button press. */
static int wait_magic2(const char *m0, const char *m1)
{
    int k0 = 0, k1 = 0;
    for (;;) {
        int b = get_byte();
        if (b < 0) return -1;
        k0 = (b == m0[k0]) ? k0 + 1 : (b == m0[0]);
        k1 = (b == m1[k1]) ? k1 + 1 : (b == m1[0]);
        if (k0 == 4) return 0;
        if (k1 == 4) return 1;
    }
}

/* 0 = weights loaded, -1 = switch to image mode (BTN0 or "GOIM" over UART) */
static int load_weights(void)
{
    u32 cmd, count, v, words = 0;
    if (wait_magic2("CNNW", "GOIM") != 0) return -1;
    for (;;) {
        if (get_u32(&cmd) < 0 || get_u32(&count) < 0) return -1;
        if (cmd == 0xFFFFFFFFu) break;
        if (cmd == 0x0F000000u || cmd == 0x0E000000u) {
            if (get_u32(&v) < 0) return -1;
            if (cmd == 0x0F000000u) { wr(REG_NUM_LAYERS, v); sh_layers = v; }
            else logit_shift = (int)v;
            continue;
        }
        wr(REG_MEM_ADDR, cmd);                 /* sel << 24 | start address */
        u32 sel = (cmd >> 24) & 0xF, addr = cmd & 0xFFFFF;
        for (u32 i = 0; i < count; i++) {
            if (get_u32(&v) < 0) return -1;
            wr(REG_MEM_DATA, v);               /* address auto-increments */
            shadow_write(sel, addr + i, v);
            words++;
        }
    }
    sw_prepare();
    weights_loaded = 1;
    xil_printf("WEIGHTS OK %d words, %d layers\r\n", (int)words, (int)rd(REG_NUM_LAYERS));
    return 0;
}

/* e^x for x <= 0, good to about 1e-6, without libm */
static float exp_neg(float x)
{
    if (x < -80.0f) return 0.0f;
    float y = x * 1.44269504f;            /* x * log2(e) */
    int k = (int)y;
    if ((float)k > y) k--;                /* floor */
    float f = (y - (float)k) * 0.69314718f;   /* 0 <= f < ln 2 */
    float p = 1.0f + f * (1.0f + f * (0.5f + f * (1.0f / 6 + f * (1.0f / 24 + f * (1.0f / 120)))));
    while (k++ < 0) p *= 0.5f;
    return p;
}

static int classify_image(void)
{
    static u8 img[IMG_PIXELS];
    int b;
    if (wait_magic2("IMG0", "GOWT") != 0) return -1;
    for (int i = 0; i < IMG_PIXELS; i++) {     /* receive the whole image first */
        if ((b = get_byte()) < 0) return -1;
        img[i] = (u8)b;
    }
    if (!weights_loaded) {
        xil_printf("ERROR no weights loaded\r\n");
        return 0;
    }

    /* FPGA: load image over AXI, run, read logits. Timed in ARM cycles. */
    s32 hw_logits[16];
    u32 t0 = ccnt();
    wr(REG_MEM_ADDR, 0);                       /* select 0 = image buffer, address 0 */
    for (int i = 0; i < IMG_PIXELS; i++) wr(REG_MEM_DATA, img[i]);
    u32 t1 = ccnt();
    wr(REG_CTRL, 1);
    while ((rd(REG_STATUS) & 2) == 0) { }
    u32 t2 = ccnt();
    u32 status = rd(REG_STATUS);
    for (int i = 0; i < NUM_CLASSES; i++) hw_logits[i] = (s32)rd(REG_LOGITS + 4 * i);
    u32 t3 = ccnt();
    int pred = (int)((status >> 4) & 0xF);

    /* the same network in software on this ARM core */
    s32 sw_logits[16];
    u32 t4 = ccnt();
    int sw_pred = sw_infer(img, sw_logits);
    u32 t5 = ccnt();
    int match = (sw_pred == pred);
    for (int i = 0; i < NUM_CLASSES; i++) if (sw_logits[i] != hw_logits[i]) match = 0;
    xil_printf("BENCH load=%d fpga=%d read=%d arm=%d match=%d hz=%d\r\n",
               (int)(t1 - t0), (int)(t2 - t1), (int)(t3 - t2), (int)(t5 - t4), match,
               (int)XPAR_CPU_CORE_CLOCK_FREQ_HZ);

    /* softmax on the ARM: logits are int32 with logit_shift fractional bits */
    float z[NUM_CLASSES], p[NUM_CLASSES], mx, sum = 0.0f;
    float scale = 1.0f / (float)(1u << logit_shift);
    for (int i = 0; i < NUM_CLASSES; i++) z[i] = (float)hw_logits[i] * scale;
    mx = z[0];
    for (int i = 1; i < NUM_CLASSES; i++) if (z[i] > mx) mx = z[i];
    for (int i = 0; i < NUM_CLASSES; i++) { p[i] = exp_neg(z[i] - mx); sum += p[i]; }

    xil_printf("PRED %d\r\nPROBS", pred);
    for (int i = 0; i < NUM_CLASSES; i++) {
        int tenths = (int)(1000.0f * p[i] / sum + 0.5f);   /* percent x10 */
        xil_printf(" %d:%d.%d", i, tenths / 10, tenths % 10);
    }
    xil_printf("\r\nDONE\r\n");
    return 0;
}

int main(void)
{
    if (rd(REG_ID) != 0x434E4E31u) {
        xil_printf("CNN accelerator not found at 0x%08x, check the bitstream\r\n", CNN_BASE);
        return 1;
    }
    last_press = (u16)(rd(REG_STATUS) >> 16);
    ccnt_init();
    int image_mode = 0;

    for (;;) {
        if (image_mode) {
            wr(REG_LED_CTRL, 0x00);            /* LEDs show the prediction */
            xil_printf("MODE IMAGE (send images, BTN0 = back to weights)\r\n");
            while (classify_image() == 0) { }
        } else {
            wr(REG_LED_CTRL, 0x1F);            /* all LEDs on = waiting for weights */
            xil_printf("MODE WEIGHTS (send hwWeights.bin, BTN0 = image mode)\r\n");
            while (load_weights() == 0) { }
        }
        image_mode = !image_mode;              /* BTN0, or "GOIM" / "GOWT" over UART */
    }
}
