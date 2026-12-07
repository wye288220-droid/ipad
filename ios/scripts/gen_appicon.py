"""Generate a deterministic 1024x1024 RGB8 PNG AppIcon (Zinc-900 + crisp white pen glyph) using Python stdlib only."""
import math
import pathlib
import struct
import zlib


def make_chunk(tag: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(tag + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)


def dist_point_to_segment(px: float, py: float, x1: float, y1: float, x2: float, y2: float) -> float:
    dx, dy = x2 - x1, y2 - y1
    l2 = dx * dx + dy * dy
    if l2 == 0:
        return math.hypot(px - x1, py - y1)
    t = max(0.0, min(1.0, ((px - x1) * dx + (py - y1) * dy) / l2))
    return math.hypot(px - (x1 + t * dx), py - (y1 + t * dy))


def generate_icon(out_path: pathlib.Path) -> None:
    size = 1024
    bg = (24, 24, 27)        # Zinc-900 #18181B
    card = (39, 39, 42)      # Zinc-800 #27272A
    fg = (250, 250, 250)     # Zinc-50  #FAFAFA
    accent = (161, 161, 170) # Zinc-400 #A1A1AA

    # Pen stroke segments on 0..1024 grid (minimal geometric nib + signature wave)
    segments = [
        (280, 720, 420, 720, 22),
        (280, 720, 280, 580, 22),
        (280, 580, 620, 240, 22),
        (620, 240, 760, 380, 22),
        (760, 380, 420, 720, 22),
        (540, 320, 680, 460, 18),
    ]
    rule_line = (260, 810, 764, 810, 14)

    rows = bytearray()
    for y in range(size):
        rows.append(0)  # filter type 0
        in_frame_y = 140 <= y <= 884
        for x in range(size):
            r, g, b = bg
            if in_frame_y and 140 <= x <= 884:
                # Subtle inner card border
                edge = min(x - 140, 884 - x, y - 140, 884 - y)
                if edge < 8:
                    r, g, b = card
            # Check crisp white pen glyph
            hit_fg = False
            for x1, y1, x2, y2, rad in segments:
                if min(x1, x2) - rad <= x <= max(x1, x2) + rad and min(y1, y2) - rad <= y <= max(y1, y2) + rad:
                    if dist_point_to_segment(x, y, x1, y1, x2, y2) <= rad:
                        hit_fg = True
                        break
            if hit_fg:
                r, g, b = fg
            elif 796 <= y <= 824 and 246 <= x <= 778:
                if dist_point_to_segment(x, y, *rule_line[:4]) <= rule_line[4]:
                    r, g, b = accent
            rows.extend((r, g, b))

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n"
    png += make_chunk(b"IHDR", ihdr)
    png += make_chunk(b"IDAT", zlib.compress(bytes(rows), level=6))
    png += make_chunk(b"IEND", b"")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(png)


if __name__ == "__main__":
    target = pathlib.Path(__file__).resolve().parents[1] / "ExamPad/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
    generate_icon(target)
    print(f"Generated {target} ({target.stat().st_size} bytes)")
