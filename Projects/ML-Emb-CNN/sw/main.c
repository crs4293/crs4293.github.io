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

/* Wait for a 4-byte marker such as "CNNW". Returns -1 on button press. */
static int wait_magic(const char *m)
{
    int matched = 0;
    while (matched < 4) {
        int b = get_byte();
        if (b < 0) return -1;
        if (b == m[matched]) matched++;
        else matched = (b == m[0]) ? 1 : 0;
    }
    return 0;
}

static int load_weights(void)
{
    u32 cmd, count, v, words = 0;
    if (wait_magic("CNNW") < 0) return -1;
    for (;;) {
        if (get_u32(&cmd) < 0 || get_u32(&count) < 0) return -1;
        if (cmd == 0xFFFFFFFFu) break;
        if (cmd == 0x0F000000u || cmd == 0x0E000000u) {
            if (get_u32(&v) < 0) return -1;
            if (cmd == 0x0F000000u) wr(REG_NUM_LAYERS, v);
            else logit_shift = (int)v;
            continue;
        }
        wr(REG_MEM_ADDR, cmd);                 /* sel << 24 | start address */
        for (u32 i = 0; i < count; i++) {
            if (get_u32(&v) < 0) return -1;
            wr(REG_MEM_DATA, v);               /* address auto-increments */
            words++;
        }
    }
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
    int b;
    if (wait_magic("IMG0") < 0) return -1;
    wr(REG_MEM_ADDR, 0);                       /* select 0 = image buffer, address 0 */
    for (int i = 0; i < IMG_PIXELS; i++) {
        if ((b = get_byte()) < 0) return -1;
        wr(REG_MEM_DATA, (u32)b);
    }
    if (!weights_loaded) {
        xil_printf("ERROR no weights loaded\r\n");
        return 0;
    }
    wr(REG_CTRL, 1);
    while ((rd(REG_STATUS) & 2) == 0) { }

    u32 status = rd(REG_STATUS);
    int pred = (int)((status >> 4) & 0xF);

    /* softmax on the ARM: logits are int32 with logit_shift fractional bits */
    float z[NUM_CLASSES], p[NUM_CLASSES], mx, sum = 0.0f;
    float scale = 1.0f / (float)(1u << logit_shift);
    for (int i = 0; i < NUM_CLASSES; i++) z[i] = (float)(s32)rd(REG_LOGITS + 4 * i) * scale;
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
        image_mode = !image_mode;              /* we only get here on a button press */
    }
}
