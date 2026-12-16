from pathlib import Path
import struct

ROOT = Path(__file__).resolve().parents[1]
NAMES = ["lever_off", "lever_on", "lamp_off", "lamp_on", "blinds_closed", "blinds_open", "button_off", "button_on"]


def test_texture_files_are_distinct_16x16_pngs():
    blobs = []
    for name in NAMES:
        path = ROOT / "mod/luantibridge/textures" / f"{name}.png"
        data = path.read_bytes()
        assert data[:8] == b"\x89PNG\r\n\x1a\n"
        width, height = struct.unpack(">II", data[16:24])
        assert (width, height) == (16, 16)
        blobs.append(data)
    assert len(set(blobs)) == 8
