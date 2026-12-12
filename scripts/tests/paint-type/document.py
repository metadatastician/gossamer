# SPDX-License-Identifier: MPL-2.0
"""Check the pinned paint.type client's saved PTYPE v1 drawing independently."""
import struct
import sys
from pathlib import Path

data = Path(sys.argv[1]).read_bytes()
assert data[:8] == b"\x89PTYPE\r\n"
version, _, pixel_format, width, height = struct.unpack_from("<HHIII", data, 8)
tile_edge, channels, layers = struct.unpack_from("<III", data, 40)
assert (version, pixel_format, width, height) == (1, 0, 1024, 768)
assert (tile_edge, channels, layers) == (64, 4, 2)

offset = 52
tile_bytes = tile_edge * tile_edge * channels * 2  # RGBA half-floats
for layer in range(1, layers + 1):
    name_bytes, = struct.unpack_from("<I", data, offset)
    offset += 4
    name = data[offset:offset + name_bytes].decode()
    assert name == f"Layer {layer}"
    offset += name_bytes
    _, _, _, tiles = struct.unpack_from("<BdII", data, offset)
    offset += struct.calcsize("<BdII")
    red_pixels = 0
    for _ in range(tiles):
        offset += 8  # tile coordinates
        pixels = data[offset:offset + tile_bytes]
        assert len(pixels) == tile_bytes
        red_pixels += sum(
            red > green and red > blue and alpha > 0
            for red, green, blue, alpha in struct.iter_unpack("<4e", pixels)
        )
        offset += tile_bytes
    print(f"{name}: {tiles} tiles, {red_pixels} painted red pixels")
    if layer == 2:
        assert red_pixels > 0
