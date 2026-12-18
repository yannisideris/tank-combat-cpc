"""Build the CPC 6128 tank prototype: graphics -> RASM -> build/tank.dsk and build/Tank.html.

usage: python tools/build.py            the game
       python tools/build.py --raster   build/tank_raster.dsk: the border turns red while
                                        each frame is being computed (to measure frame time)
"""
import struct
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
RASM = ROOT / "tools" / "rasm" / "rasm_w64.exe"
LOAD = 0x4000

TRACKS, SECTS, SSZ, BLOCK = 40, 9, 512, 1024


def amsdos_header(name, ext, data, load, entry):
    h = bytearray(128)
    h[1:9] = name.ljust(8).encode()
    h[9:12] = ext.ljust(3).encode()
    h[18] = 2                                                   # binary
    struct.pack_into("<HHH", h, 21, load, len(data), entry)
    h[64:67] = struct.pack("<I", len(data))[:3]
    struct.pack_into("<H", h, 67, sum(h[:67]) & 0xFFFF)
    return bytes(h)


def make_dsk(files, label):
    """Standard (not extended) DSK, AMSDOS DATA format: 40 tracks, 9 sectors &C1-&C9, no system tracks.
    files: list of (name, ext, bytes as stored on disc, header included)."""
    disk = bytearray(TRACKS * SECTS * SSZ)
    disk[0:4 * SSZ] = b"\xE5" * (4 * SSZ)                       # empty directory
    nb, ne = 2, 0                                                # blocks 0-1 hold the directory
    for name, ext, raw in files:
        blocks = []
        for o in range(0, len(raw), BLOCK):
            chunk = raw[o:o + BLOCK].ljust(BLOCK, b"\x1A")
            disk[nb * BLOCK:(nb + 1) * BLOCK] = chunk
            blocks.append(nb)
            nb += 1
        recs = (len(raw) + 127) // 128
        for x in range(0, len(blocks), 16):                      # one directory entry per 16 blocks
            part = blocks[x:x + 16]
            e = bytearray(32)
            e[1:9] = name.ljust(8).encode()
            e[9:12] = ext.ljust(3).encode()
            e[12] = x // 16
            e[15] = min(128, recs - x * 8)
            e[16:16 + len(part)] = bytes(part)
            disk[ne * 32:ne * 32 + 32] = e
            ne += 1
    assert nb <= 180, "disc full"
    out = bytearray(256)
    out[0:34] = b"MV - CPCEMU Disk-File\r\nDisk-Info\r\n"
    out[34:48] = label.ljust(14).encode()
    out[48], out[49] = TRACKS, 1
    struct.pack_into("<H", out, 50, 256 + SECTS * SSZ)
    order = [0, 5, 1, 6, 2, 7, 3, 8, 4]                         # 2:1 interleave, as FORMAT writes it
    for t in range(TRACKS):
        ti = bytearray(256)
        ti[0:12] = b"Track-Info\r\n"
        ti[16], ti[17] = t, 0
        ti[20], ti[21], ti[22], ti[23] = 2, SECTS, 0x4E, 0xE5
        for n, s in enumerate(order):
            ti[24 + n * 8:32 + n * 8] = bytes([t, 0, 0xC1 + s, 2, 0, 0, 0, 0])
        out += ti
        for s in order:
            ls = t * SECTS + s
            out += disk[ls * SSZ:(ls + 1) * SSZ]
    return bytes(out)


def main():
    raster = "--raster" in sys.argv[1:]
    subprocess.run([sys.executable, str(ROOT / "tools" / "gen.py")], check=True)
    cmd = [str(RASM), "tank.asm", "-o", str(BUILD / "tank"), "-s"]
    if raster:
        cmd.append("-DRASTER=1")
    r = subprocess.run(cmd, cwd=ROOT / "src", capture_output=True, text=True)
    log = (r.stdout + r.stderr).strip()
    if r.returncode or "Error" in log:
        print(log)
        sys.exit("assembly failed")
    data = (BUILD / "tank.bin").read_bytes()
    data6 = (BUILD / "gen" / "sprites6.bin").read_bytes()
    data7 = (BUILD / "gen" / "sprites7.bin").read_bytes()
    assert LOAD + len(data) <= 0xA600, "file would load over AMSDOS work space"
    # RUN"TANK" finds TANK.BAS: it loads the sprites into banks 6 and 7, then the game, and starts it
    basic = ("10 MODE 1:BORDER 0:INK 0,0:INK 1,0:MEMORY &3FFF\r\n"
             "20 OUT &7F00,&C6:LOAD\"TANK6\",&4000\r\n"
             "25 OUT &7F00,&C7:LOAD\"TANK7\",&4000\r\n"
             "30 OUT &7F00,&C0:LOAD\"TANK0\",&4000:CALL &4000\r\n").encode() + b"\x1a"
    dsk = make_dsk([("TANK", "BAS", basic),
                    ("TANK6", "BIN", amsdos_header("TANK6", "BIN", data6, LOAD, LOAD) + data6),
                    ("TANK7", "BIN", amsdos_header("TANK7", "BIN", data7, LOAD, LOAD) + data7),
                    ("TANK0", "BIN", amsdos_header("TANK0", "BIN", data, LOAD, LOAD) + data)], "TANK")
    name = "tank_raster.dsk" if raster else "tank.dsk"
    (BUILD / name).write_bytes(dsk)
    print(f"TANK0.BIN {len(data)} bytes, TANK6.BIN {len(data6)} (bank 6), TANK7.BIN {len(data7)} (bank 7) -> build/{name}")
    if not raster:
        make_player(data, data6, data7, dsk)


def make_player(data, data6, data7, dsk):
    """build/Tank.html: the game, the small CPC emulator from tools/emu and the disc image in one page."""
    import base64
    t = (ROOT / "tools" / "player.html").read_text(encoding="utf-8")
    emu = ROOT / "tools" / "emu"
    t = t.replace("<script>/*Z80*/</script>", "<script>" + (emu / "z80.js").read_text(encoding="utf-8") + "</script>")
    t = t.replace("<script>/*CPC*/</script>", "<script>" + (emu / "cpc.js").read_text(encoding="utf-8") + "</script>")
    t = t.replace("/*BIN6*/", base64.b64encode(data6).decode()).replace("/*BIN7*/", base64.b64encode(data7).decode())
    t = t.replace("/*BIN*/", base64.b64encode(data).decode()).replace("/*DSK*/", base64.b64encode(dsk).decode())
    (BUILD / "Tank.html").write_text(t, encoding="utf-8")
    docs = ROOT / "docs"                     # the web page (GitHub Pages) and the disc to download
    docs.mkdir(exist_ok=True)
    (docs / "index.html").write_text(t, encoding="utf-8")
    (docs / "TANK.DSK").write_bytes(dsk)
    (docs / ".nojekyll").write_text("")
    print(f"build/Tank.html {len(t) // 1024} KB (play in a browser)")


if __name__ == "__main__":
    main()
