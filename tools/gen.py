"""Generate graphics and lookup tables for the CPC tank prototype.

Writes:
  build/gen/tables.asm   tables and tiles that live in main RAM (included by src/tank.asm)
  build/gen/sprites.bin  pre-rotated, pre-shifted masked sprites for extra RAM bank 5 (&4000):
                         enemies (16 directions), explosions, shots
  build/gen/sprites6.bin the player in 32 directions, for bank 6 (&4000)
  build/gen/sprites7.bin the scout tank (16 directions) and the power-up icons, for bank 7 (&4000)
  build/gen/preview.png  enlarged sheet of every sprite, for checking by eye
"""
import math
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build" / "gen"

# Inks: 0 floor grey, 1 black, 2 white, 3 red
T = -1          # transparent
SPR = 12        # sprite size in pixels (square)
SPR_W = 4       # bytes per sprite line (12 pixels + up to 3 pixels of shift)
SPR_BYTES = SPR * SPR_W * 2   # mask + data per line byte = 96

from levels import LEVELS, SPAWNS, check

# 3x5 letters, drawn twice as wide and twice as tall: 8x10 pixels with the gap, 2 bytes x 10 lines
FONT = {
    '0': ("111", "101", "101", "101", "111"), '1': ("010", "110", "010", "010", "111"),
    '2': ("111", "001", "111", "100", "111"), '3': ("111", "001", "011", "001", "111"),
    '4': ("101", "101", "111", "001", "001"), '5': ("111", "100", "111", "001", "111"),
    '6': ("111", "100", "111", "101", "111"), '7': ("111", "001", "001", "010", "010"),
    '8': ("111", "101", "111", "101", "111"), '9': ("111", "101", "111", "001", "111"),
    ' ': ("000", "000", "000", "000", "000"),
    'L': ("100", "100", "100", "100", "111"), 'E': ("111", "100", "110", "100", "111"),
    'V': ("101", "101", "101", "101", "010"), 'G': ("111", "100", "101", "101", "111"),
    'A': ("010", "101", "111", "101", "101"), 'M': ("101", "111", "111", "101", "101"),
    'O': ("010", "101", "101", "101", "010"), 'R': ("110", "101", "110", "101", "101"),
    'P': ("110", "101", "110", "100", "100"), 'U': ("101", "101", "101", "101", "111"),
    'S': ("111", "100", "111", "001", "111"), 'D': ("110", "101", "101", "101", "110"),
}
CHARS = "0123456789 LEVGAMORPUSD"


def glyph(ch):
    rows = []
    for r in FONT[ch]:
        px = []
        for bit in r:
            px += [2 if bit == "1" else 1] * 2
        px += [1, 1]
        rows += [px, px]
    return bytes(mode1_byte(row[x:x + 4]) for row in rows for x in (0, 4))


def text(s):
    return [CHARS.index(c) for c in s] + [255]


def mode1_byte(pix):
    """pix: 4 inks (0..3), left to right."""
    b = 0
    for n, ink in enumerate(pix):
        b |= (ink & 1) << (7 - n)
        b |= ((ink >> 1) & 1) << (3 - n)
    return b


def mask_byte(pix):
    """Mask bit set where the pixel is transparent (screen kept)."""
    b = 0
    for n, ink in enumerate(pix):
        if ink == T:
            b |= (1 << (7 - n)) | (1 << (3 - n))
    return b


def masked_rows(img, shift, width_bytes):
    """img: rows of inks / T. Returns interleaved mask,data bytes for the image moved right by shift pixels."""
    out = bytearray()
    for row in img:
        line = [T] * shift + list(row)
        line += [T] * (width_bytes * 4 - len(line))
        for x in range(0, width_bytes * 4, 4):
            p = line[x:x + 4]
            out.append(mask_byte(p))
            out.append(mode1_byte([0 if v == T else v for v in p]))
    return out


def raster(shapes, angle):
    """shapes: list of (ink, test(x, y)) in local coordinates (x forward), later shapes on top.
    4x4 supersampling; a pixel takes the topmost shape that covers at least 6 of its 16 samples."""
    ca, sa = math.cos(angle), math.sin(angle)
    img = []
    for py in range(SPR):
        row = []
        for px in range(SPR):
            best = T
            for ink, test in shapes:
                hits = 0
                for sy in range(4):
                    for sx in range(4):
                        wx = px + (sx + 0.5) / 4 - SPR / 2
                        wy = py + (sy + 0.5) / 4 - SPR / 2
                        lx = wx * ca + wy * sa      # rotate the sample back into tank space
                        ly = -wx * sa + wy * ca
                        hits += test(lx, ly)
                if hits >= 7:
                    best = ink
            row.append(best)
        img.append(row)
    return img


def box(x0, x1, y0, y1):
    return lambda x, y: x0 <= x <= x1 and y0 <= y <= y1


def disc(cx, cy, r):
    return lambda x, y: (x - cx) ** 2 + (y - cy) ** 2 <= r * r


def tank(hull):
    return [
        (1, box(-5.2, 3.2, -5.0, -2.2)),     # left tread
        (1, box(-5.2, 3.2, 2.2, 5.0)),       # right tread
        (hull, box(-4.2, 2.6, -3.4, 3.4)),  # hull
        (1, disc(-1.0, 0, 1.7)),             # turret
        (1, box(0, 6.6, -0.65, 0.65)),       # barrel
    ]


def heavy():
    """Armoured enemy: wider, with a white plate across the front and a big turret."""
    return [
        (1, box(-5.6, 3.6, -5.6, -2.0)),
        (1, box(-5.6, 3.6, 2.0, 5.6)),
        (3, box(-4.6, 3.0, -3.8, 3.8)),
        (2, box(1.4, 2.4, -3.2, 3.2)),
        (1, disc(-1.2, 0, 2.3)),
        (1, box(0, 6.2, -0.95, 0.95)),
    ]


def scout():
    """Fast enemy: narrow, light treads, small turret."""
    return [
        (1, box(-4.6, 2.6, -3.8, -2.0)),
        (1, box(-4.6, 2.6, 2.0, 3.8)),
        (3, box(-3.8, 3.4, -2.2, 2.2)),
        (1, disc(-1.2, 0, 1.2)),
        (1, box(0, 5.8, -0.5, 0.5)),
    ]


def icon(kind):
    """Power-up, smaller than a tank: a red cross (repair), a red pause sign (jammer), a target (homing)."""
    if kind == "repair":
        return [(1, box(-3.8, 3.8, -1.7, 1.7)), (1, box(-1.7, 1.7, -3.8, 3.8)),
                (3, box(-2.9, 2.9, -0.8, 0.8)), (3, box(-0.8, 0.8, -2.9, 2.9))]
    if kind == "jammer":
        return [(1, box(-3.9, 3.9, -3.6, 3.6)), (2, box(-3.0, 3.0, -2.8, 2.8)),
                (3, box(-2.4, -1.0, -2.2, 2.2)), (3, box(1.0, 2.4, -2.2, 2.2))]
    if kind == "homing":
        return [(1, disc(0, 0, 3.9)), (2, disc(0, 0, 3.1)),
                (1, lambda x, y: 1.3 <= (x * x + y * y) ** 0.5 <= 2.2), (3, disc(0, 0, 0.8))]
    return [(1, box(-3.9, 3.9, -3.6, 3.6)), (3, box(-3.0, 3.0, -2.8, 2.8)),     # ally: a little white tank on red
            (2, box(-2.4, 1.4, -1.9, 1.9)), (1, box(0, 2.9, -0.5, 0.5)), (1, disc(-0.6, 0, 0.9))]


POWERUPS = ["repair", "jammer", "homing", "ally"]      # kinds 0 to 3 in the game


def explosion(frame):
    import random
    rnd = random.Random(7 + frame)
    img = [[T] * SPR for _ in range(SPR)]
    c = SPR / 2 - 0.5
    for y in range(SPR):
        for x in range(SPR):
            d = math.hypot(x - c, y - c) + rnd.uniform(-0.6, 0.6)
            if frame == 0:
                img[y][x] = 2 if d < 2.2 else 3 if d < 3.4 else T
            elif frame == 1:
                img[y][x] = 2 if d < 1.8 else 3 if d < 4.4 else 1 if d < 5.0 and rnd.random() < 0.5 else T
            elif frame == 2:
                img[y][x] = 3 if 2.6 < d < 4.8 and rnd.random() < 0.75 else 1 if d < 5.6 and rnd.random() < 0.45 else T
            else:
                img[y][x] = 1 if 3.2 < d < 5.8 and rnd.random() < 0.35 else T
    return img


def tiles():
    wall = [[1] * 12 for _ in range(12)]
    for i in range(12):
        wall[0][i] = 2
        wall[i][0] = 2
    for y in range(2, 11, 3):                     # faint brick seams
        for x in range(1, 12):
            if (x + (y // 3) * 3) % 6 == 0:
                wall[y][x] = 0
    floor = [[0] * 12 for _ in range(12)]
    speck = [row[:] for row in floor]
    for x, y in ((3, 4), (8, 9), (9, 2)):
        speck[y][x] = 1
    return wall, floor, speck


def solid_rows(img):
    return bytes(mode1_byte(row[x:x + 4]) for row in img for x in range(0, len(row), 4))


def db_lines(name, data, per=16):
    lines = [f"{name}:"]
    for i in range(0, len(data), per):
        lines.append("  db " + ",".join(str(v & 0xFF) for v in data[i:i + per]))
    return lines


def dw_lines(name, data, per=8):
    lines = [f"{name}:"]
    for i in range(0, len(data), per):
        lines.append("  dw " + ",".join(f"#{v:04X}" for v in data[i:i + per]))
    return lines


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    for name, rows in LEVELS:
        check(name, rows)
    MAP = LEVELS[0][1]
    blob = bytearray()
    BANK = 0x4000
    ptr = {}
    previews = []

    blob6 = bytearray()
    blob7 = bytearray()
    ptr["spr_player"] = []
    for d in range(32):
        img = raster(tank(2), d * math.pi / 16)
        if d % 2 == 0:
            previews.append(img)
        for s in range(4):
            ptr["spr_player"].append(BANK + len(blob6))
            blob6 += masked_rows(img, s, SPR_W)
    assert len(blob6) <= 0x4000
    (OUT / "sprites6.bin").write_bytes(blob6)
    for name, shape, dest in (("spr_enemy", tank(3), "5"), ("spr_heavy", heavy(), "5"), ("spr_scout", scout(), "7"),
                              ("spr_ally", tank(2), "7")):
        ptr[name] = []
        for d in range(16):
            img = raster(shape, d * math.pi / 8)
            previews.append(img)
            for s in range(4):
                if dest == "5":
                    ptr[name].append(BANK + len(blob))
                    blob += masked_rows(img, s, SPR_W)
                else:
                    ptr[name].append(BANK + len(blob7))
                    blob7 += masked_rows(img, s, SPR_W)
    ptr["spr_power"] = []
    for kind in POWERUPS:
        img = raster(icon(kind), 0)
        previews.append(img)
        for s in range(4):
            ptr["spr_power"].append(BANK + len(blob7))
            blob7 += masked_rows(img, s, SPR_W)
    ptr["spr_boom"] = []
    for f in range(4):
        img = explosion(f)
        previews.append(img)
        for s in range(4):
            ptr["spr_boom"].append(BANK + len(blob))
            blob += masked_rows(img, s, SPR_W)
    for name, ink in (("spr_pshot", 2), ("spr_eshot", 3)):
        ptr[name] = []
        for s in range(4):
            ptr[name].append(BANK + len(blob))
            blob += masked_rows([[ink, ink], [ink, ink]], s, 2)
    assert len(blob) <= 0x4000 and len(blob7) <= 0x4000
    (OUT / "sprites7.bin").write_bytes(blob7)
    (OUT / "sprites.bin").write_bytes(blob)

    L = ["; generated by tools/gen.py - do not edit", ""]
    L.append(f"SPRITES_LEN equ {len(blob)}")
    for k, v in ptr.items():
        L += dw_lines(k, v)

    # 256-angle tables: angle 0 = right, 64 = down (screen y grows downwards)
    sin = [round(127 * math.sin(a * math.pi / 128)) for a in range(256)]
    acc = [round(24 * math.sin(a * math.pi / 128)) for a in range(256)]
    # first-quadrant atan: index = ay * 32 + ax, both 0..31, result 0..64
    atan = []
    for ay in range(32):
        for ax in range(32):
            atan.append(0 if ax == ay == 0 else round(math.atan2(ay, ax) * 128 / math.pi))
    div12 = [min(x // 12, 15) for x in range(256)]
    yoff = [(y >> 3) * 80 + (y & 7) * 2048 for y in range(200)] + [0] * 56
    L.append("  align 256")
    L += db_lines("sin_tab", sin)
    L += db_lines("acc_tab", acc)
    L += db_lines("atan_tab", atan)
    L += db_lines("div12_tab", div12)
    L += db_lines("ylo_tab", [v & 0xFF for v in yoff])
    L += db_lines("yhi_tab", [v >> 8 for v in yoff])
    mapw = [1 if MAP[y][x] == "#" else 0 for y in range(16) for x in range(16)]
    L += db_lines("map_tab", mapw)
    # floor speckles: a fixed scatter, never next to each other
    deco = [1 if (not mapw[i] and (i * 37 + (i >> 4) * 11) % 7 == 0) else 0 for i in range(256)]
    L += db_lines("deco_tab", deco)
    # every arena: 32 bytes of wall bits, then 32 bytes of floor-speckle bits
    lvl = bytearray()
    for name, rows in LEVELS:
        w = [1 if rows[y][x] == "#" else 0 for y in range(16) for x in range(16)]
        d = [1 if (not w[i] and (i * 37 + (i >> 4) * 11) % 7 == 0) else 0 for i in range(256)]
        for bits in (w, d):
            lvl += bytes(sum(bits[i + k] << (7 - k) for k in range(8)) for i in range(0, 256, 8))
    L.append(f"LEVEL_COUNT equ {len(LEVELS)}")
    L += db_lines("level_data", lvl)
    L.append(f"CH_SP equ {CHARS.index(' ')}")
    L += db_lines("font_tab", b"".join(glyph(c) for c in CHARS), 20)
    L += db_lines("txt_level", text("LEVEL"))
    L += db_lines("txt_gameover", text("GAME OVER"))
    L += db_lines("txt_paused", text("PAUSED"))
    wall, floor, speck = tiles()
    L += db_lines("tile_wall", solid_rows(wall), 3)
    L += db_lines("tile_floor", solid_rows(floor), 3)
    L += db_lines("tile_speck", solid_rows(speck), 3)
    L.append("spawn_tab:")
    for x, y in SPAWNS:
        L.append(f"  db {x * 12 + 6},{y * 12 + 6}")
    (OUT / "tables.asm").write_text("\n".join(L) + "\n")

    try:
        from PIL import Image
        pal = {T: (60, 120, 60), 0: (128, 128, 128), 1: (0, 0, 0), 2: (255, 255, 255), 3: (255, 0, 0)}
        rows = (len(previews) + 15) // 16
        sheet = Image.new("RGB", (16 * 14, rows * 14), pal[T])
        for i, img in enumerate(previews):
            ox, oy = (i % 16) * 14, (i // 16) * 14
            for y, row in enumerate(img):
                for x, v in enumerate(row):
                    sheet.putpixel((ox + x, oy + y), pal[v])
        tile_img = [wall, floor, speck]
        sheet2 = Image.new("RGB", (16 * 14, 14), pal[T])
        for i, img in enumerate(tile_img):
            for y, row in enumerate(img):
                for x, v in enumerate(row):
                    sheet2.putpixel((i * 14 + x, y), pal[v])
        full = Image.new("RGB", (16 * 14, (rows + 1) * 14))
        full.paste(sheet, (0, 0))
        full.paste(sheet2, (0, rows * 14))
        full.resize((full.width * 6, full.height * 6), Image.NEAREST).save(OUT / "preview.png")
    except ImportError:
        pass
    print(f"gen: sprites {len(blob)} bytes for bank 5, {len(blob6)} for bank 6, {len(blob7)} for bank 7")


if __name__ == "__main__":
    sys.exit(main())
