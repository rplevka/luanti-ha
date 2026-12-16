"""Generate the 16x16 PNG textures for bridge-owned Luanti block nodes."""

import struct
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUTPUT_DIR = ROOT / "mod" / "luantibridge" / "textures"
SIZE = 16


def rgba(color):
    if len(color) == 4:
        return tuple(color)
    return (color[0], color[1], color[2], 255)


def blank(color):
    return [[rgba(color) for _ in range(SIZE)] for _ in range(SIZE)]


def fill_rect(pixels, left, top, width, height, color):
    color = rgba(color)
    for y in range(top, min(top + height, SIZE)):
        for x in range(left, min(left + width, SIZE)):
            pixels[y][x] = color


def put_pixel(pixels, x, y, color):
    color = rgba(color)
    if 0 <= x < SIZE and 0 <= y < SIZE:
        pixels[y][x] = color


def frame(pixels, color):
    for i in range(SIZE):
        put_pixel(pixels, i, 0, color)
        put_pixel(pixels, i, SIZE - 1, color)
        put_pixel(pixels, 0, i, color)
        put_pixel(pixels, SIZE - 1, i, color)


def lever_texture(indicator):
    pixels = blank((72, 74, 80))
    frame(pixels, (118, 122, 132))
    fill_rect(pixels, 2, 2, 12, 12, (92, 95, 103))
    fill_rect(pixels, 6, 3, 4, 9, (150, 154, 162))
    fill_rect(pixels, 7, 4, 2, 7, (210, 214, 220))
    fill_rect(pixels, 5, 11, 6, 2, (60, 62, 68))
    fill_rect(pixels, 6, 12, 4, 2, indicator)
    put_pixel(pixels, 6, 12, (255, 255, 255) if indicator[0] < 200 else (255, 210, 200))
    return pixels


def lamp_texture(on):
    pixels = blank((38, 40, 46))
    frame(pixels, (76, 80, 90))
    if on:
        fill_rect(pixels, 2, 2, 12, 12, (250, 196, 70))
        fill_rect(pixels, 4, 4, 8, 8, (255, 228, 120))
        fill_rect(pixels, 6, 6, 4, 4, (255, 252, 210))
        for x, y in ((7, 7), (8, 7), (7, 8), (8, 8)):
            put_pixel(pixels, x, y, (255, 255, 245))
    else:
        fill_rect(pixels, 2, 2, 12, 12, (52, 58, 70))
        fill_rect(pixels, 4, 4, 8, 8, (74, 82, 98))
        for i in range(4, 12):
            put_pixel(pixels, i, 4, (96, 106, 124))
            put_pixel(pixels, i, 11, (64, 72, 86))
        for i in range(4, 12):
            put_pixel(pixels, 4, i, (92, 100, 116))
            put_pixel(pixels, 11, i, (60, 68, 82))
        put_pixel(pixels, 7, 7, (120, 130, 148))
        put_pixel(pixels, 8, 8, (120, 130, 148))
    return pixels


def blinds_texture(open_state):
    if open_state:
        pixels = blank((0, 0, 0, 0))
        frame(pixels, (86, 90, 100, 255))
        fill_rect(pixels, 2, 2, 12, 3, (70, 76, 88, 255))
        fill_rect(pixels, 2, 11, 12, 3, (70, 76, 88, 255))
        return pixels
    pixels = blank((58, 62, 70))
    frame(pixels, (86, 90, 100))
    for y in range(2, 14):
        slat = (122, 136, 156) if (y - 2) % 3 == 0 else (76, 86, 104)
        if (y - 2) % 3 == 2:
            slat = (46, 52, 64)
        fill_rect(pixels, 2, y, 12, 1, slat)
    return pixels


def button_texture(on):
    pixels = blank((72, 74, 80))
    frame(pixels, (116, 120, 130))
    fill_rect(pixels, 2, 2, 12, 12, (98, 102, 112))
    colors = {
        4: (150, 40, 40),
        5: (190, 55, 55),
        6: (215, 75, 70),
    }
    if on:
        colors = {
            4: (30, 150, 70),
            5: (50, 210, 100),
            6: (120, 255, 150),
        }
    for y in range(4, 12):
        for x in range(4, 12):
            dx = x - 7.5
            dy = y - 7.5
            if dx * dx + dy * dy <= 18:
                shade = (150, 40, 40) if not on else (40, 170, 80)
                if x + y <= 15:
                    shade = colors[5]
                if x + y <= 11:
                    shade = colors[6]
                pixels[y][x] = shade
    put_pixel(pixels, 6, 6, (255, 235, 235) if not on else (220, 255, 230))
    return pixels


def png_chunk(tag, data):
    return (
        struct.pack(">I", len(data))
        + tag
        + data
        + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    )


def write_png(path, pixels):
    raw = bytearray()
    for row in pixels:
        raw.append(0)
        for pixel in row:
            if len(pixel) == 4:
                red, green, blue, alpha = pixel
            else:
                red, green, blue = pixel
                alpha = 255
            raw.extend((red, green, blue, alpha))
    header = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0)
    payload = (
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", header)
        + png_chunk(b"IDAT", zlib.compress(bytes(raw), 9))
        + png_chunk(b"IEND", b"")
    )
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(payload)


def main():
    textures = {
        "lever_off": lever_texture((235, 65, 55)),
        "lever_on": lever_texture((20, 190, 90)),
        "lamp_off": lamp_texture(False),
        "lamp_on": lamp_texture(True),
        "blinds_closed": blinds_texture(False),
        "blinds_open": blinds_texture(True),
        "button_off": button_texture(False),
        "button_on": button_texture(True),
    }
    for name, pixels in textures.items():
        write_png(OUTPUT_DIR / f"{name}.png", pixels)


if __name__ == "__main__":
    main()
