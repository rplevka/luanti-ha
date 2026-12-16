from pathlib import Path
import struct
import zlib

ROOT = Path(__file__).resolve().parents[1]
NAMES = ["lever_off", "lever_on", "lamp_off", "lamp_on", "blinds_closed", "blinds_open", "button_off", "button_on"]


def _read_png(path):
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    pos = 8
    idat = b""
    width = height = bit_depth = color_type = None
    while pos < len(data):
        length = struct.unpack(">I", data[pos : pos + 4])[0]
        tag = data[pos + 4 : pos + 8]
        chunk = data[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if tag == b"IHDR":
            width, height, bit_depth, color_type, _, _, _ = struct.unpack(
                ">IIBBBBB", chunk
            )
        elif tag == b"IDAT":
            idat += chunk
    assert width == 16 and height == 16
    assert bit_depth == 8
    channels = {2: 3, 6: 4}[color_type]
    stride = width * channels
    raw = zlib.decompress(idat)
    rows = []
    offset = 0
    for _ in range(height):
        assert raw[offset] == 0
        offset += 1
        rows.append(raw[offset : offset + stride])
        offset += stride
    return color_type, rows


def _rgba(rows, x, y):
    offset = x * 4
    return tuple(rows[y][offset : offset + 4])


def test_texture_files_are_distinct_16x16_rgba_pngs():
    blobs = []
    for name in NAMES:
        path = ROOT / "mod/luantibridge/textures" / f"{name}.png"
        color_type, rows = _read_png(path)
        assert color_type == 6, f"{name}.png must be RGBA (color type 6)"
        blobs.append(b"".join(rows))
    assert len(set(blobs)) == 8


def test_blinds_open_has_transparent_panes_and_closed_is_opaque():
    _, open_rows = _read_png(ROOT / "mod/luantibridge/textures/blinds_open.png")
    assert _rgba(open_rows, 0, 0)[3] == 255, "open frame must stay opaque"
    assert _rgba(open_rows, 8, 2)[3] == 255, "open top slat must stay opaque"
    assert _rgba(open_rows, 8, 7)[3] == 0, "open pane must be transparent"
    assert _rgba(open_rows, 8, 12)[3] == 255, "open bottom slat must stay opaque"
    hidden = set()
    for y, row in enumerate(open_rows):
        for x in range(16):
            if _rgba(open_rows, x, y)[3] == 255:
                hidden.add((x, y))
    assert len(hidden) > 40, "open blinds must retain frame and slats"

    _, closed_rows = _read_png(ROOT / "mod/luantibridge/textures/blinds_closed.png")
    for y in range(16):
        for x in range(16):
            assert _rgba(closed_rows, x, y)[3] == 255, "closed blinds must be opaque"


def test_lever_off_is_red_indicator_and_lever_on_is_green():
    _, off_rows = _read_png(ROOT / "mod/luantibridge/textures/lever_off.png")
    _, on_rows = _read_png(ROOT / "mod/luantibridge/textures/lever_on.png")
    off_indicator = _rgba(off_rows, 8, 13)
    on_indicator = _rgba(on_rows, 8, 13)
    assert off_indicator[0] > off_indicator[1], "lever_off indicator must be red-ish"
    assert on_indicator[1] > on_indicator[0], "lever_on indicator must be green-ish"
