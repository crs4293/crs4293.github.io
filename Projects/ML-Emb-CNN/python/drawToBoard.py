"""
Draw a digit with the mouse and have the Zybo predict it.

    PYTHONPATH=.deps python3 drawToBoard.py /dev/ttyUSB1

Board must already have weights loaded and be in image mode (BTN0).
Mouse: left = draw, right = erase.  Keys: Enter/Space = predict, C = clear, Esc = quit.
Auto-predicts when you release the mouse.
"""
import argparse
import time

import numpy as np
import pygame
import serial

from sendToBoard import send_image

GRID = 280           # drawing area (10x the 28x28 MNIST size)
PANEL = 220
BRUSH = 11


def to_mnist(surface):
    """Canvas -> 28x28 uint8 the way MNIST was built: fit in 20x20 box, center by mass."""
    a = pygame.surfarray.array3d(surface)[:, :, 0].T.astype(np.float32)  # (H, W), white digit on black
    ys, xs = np.nonzero(a > 30)
    if len(xs) == 0:
        return None
    crop = a[ys.min():ys.max() + 1, xs.min():xs.max() + 1]
    h, w = crop.shape
    s = 20.0 / max(h, w)
    nh, nw = max(1, round(h * s)), max(1, round(w * s))
    small = pygame.transform.smoothscale(
        pygame.surfarray.make_surface(np.stack([crop.T] * 3, -1).astype(np.uint8)), (nw, nh))
    small = pygame.surfarray.array3d(small)[:, :, 0].T.astype(np.float32)
    img = np.zeros((28, 28), np.float32)
    top, left = (28 - nh) // 2, (28 - nw) // 2
    img[top:top + nh, left:left + nw] = small
    # shift so center of mass is at (14, 14)
    m = img.sum()
    cy, cx = (np.arange(28) @ img.sum(1)) / m, (np.arange(28) @ img.sum(0)) / m
    img = np.roll(img, (int(round(14 - cy)), int(round(14 - cx))), axis=(0, 1))
    return np.clip(img, 0, 255).astype(np.uint8)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("port", nargs="?", default="/dev/ttyUSB1")
    ap.add_argument("--baud", type=int, default=115200)
    a = ap.parse_args()

    ser = serial.Serial(a.port, a.baud, timeout=0.5)
    time.sleep(0.2)
    ser.reset_input_buffer()

    pygame.init()
    screen = pygame.display.set_mode((GRID + PANEL, GRID))
    pygame.display.set_caption("Zybo MNIST - draw a digit")
    canvas = pygame.Surface((GRID, GRID))
    font_big, font = pygame.font.SysFont(None, 120), pygame.font.SysFont(None, 26)
    pred, probs, img, status = None, None, None, "draw a digit"
    last = None

    def predict():
        nonlocal pred, probs, img, status
        img = to_mnist(canvas)
        if img is None:
            return
        status = "asking board..."
        draw()
        t = time.time()
        try:
            pred, probs = send_image(ser, img)
        except SystemExit:          # sendToBoard exits on timeout; keep the window open instead
            pred, probs = None, None
            status = "no answer - press BTN0?"
            ser.reset_input_buffer()
            return
        if pred is None:
            status = "board error (weights loaded?)"
            return
        status = f"board answered in {(time.time() - t) * 1000:.0f} ms"
        print(f"predicted {pred}", probs)

    def draw():
        screen.fill((30, 30, 30))
        screen.blit(canvas, (0, 0))
        x0 = GRID + 15
        if img is not None:  # what the board actually sees
            prev = pygame.surfarray.make_surface(np.stack([img.T] * 3, -1))
            screen.blit(pygame.transform.scale(prev, (56, 56)), (GRID + PANEL - 71, 15))
        if pred is not None:
            screen.blit(font_big.render(str(pred), True, (120, 220, 120)), (x0, 5))
        if probs:
            for i, k in enumerate(sorted(probs, key=probs.get, reverse=True)[:5]):
                y = 100 + i * 24
                pygame.draw.rect(screen, (70, 110, 180), (x0 + 30, y + 3, int(probs[k] * 1.4), 14))
                screen.blit(font.render(f"{k}  {probs[k]:.1f}%", True, (230, 230, 230)), (x0, y))
        screen.blit(font.render(status, True, (180, 180, 180)), (x0, GRID - 50))
        screen.blit(font.render("C clear  Enter predict", True, (130, 130, 130)), (x0, GRID - 25))
        pygame.display.flip()

    clock = pygame.time.Clock()
    running = True
    while running:
        for e in pygame.event.get():
            if e.type == pygame.QUIT or (e.type == pygame.KEYDOWN and e.key == pygame.K_ESCAPE):
                running = False
            elif e.type == pygame.KEYDOWN and e.key == pygame.K_c:
                canvas.fill((0, 0, 0))
                pred, probs, img, status = None, None, None, "draw a digit"
            elif e.type == pygame.KEYDOWN and e.key in (pygame.K_RETURN, pygame.K_SPACE):
                predict()
            elif e.type == pygame.MOUSEBUTTONUP and e.button in (1, 3):
                last = None
                predict()
        buttons = pygame.mouse.get_pressed()
        pos = pygame.mouse.get_pos()
        if (buttons[0] or buttons[2]) and pos[0] < GRID:
            color, r = ((255, 255, 255), BRUSH) if buttons[0] else ((0, 0, 0), BRUSH * 2)
            if last:
                pygame.draw.line(canvas, color, last, pos, r * 2)
            pygame.draw.circle(canvas, color, pos, r)
            last = pos
        else:
            last = None
        draw()
        clock.tick(60)
    pygame.quit()


if __name__ == "__main__":
    main()
