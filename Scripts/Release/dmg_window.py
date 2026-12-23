#!/usr/bin/env python3
"""Richtet das Finder-Fenster eines eingehängten DMG ein (Hintergrund, Symbole).

Schreibt die .DS_Store selbst. Der übliche Weg über AppleScript braucht eine
Freigabe zum Steuern des Finders und klappt dabei Fenster auf.

  dmg_window.py <Volume> <Hintergrund relativ zum Volume> <Name=x,y> …
"""
import ctypes
import plistlib
import struct
import sys
from pathlib import Path

WINDOW = (640, 436)
TITLE_BAR = 28


def alias_record(path: str) -> bytes:
    """Alias-Datensatz auf das Hintergrundbild, wie ihn der Finder speichert."""
    cs = ctypes.CDLL("/System/Library/Frameworks/CoreServices.framework/CoreServices")
    cs.FSPathMakeRef.argtypes = [ctypes.c_char_p, ctypes.c_void_p, ctypes.c_void_p]
    cs.FSNewAlias.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p)]
    cs.GetAliasSize.argtypes = [ctypes.c_void_p]
    cs.GetAliasSize.restype = ctypes.c_long
    target, volume = (ctypes.create_string_buffer(80) for _ in range(2))
    root = str(Path(path).parents[1])
    for name, ref in ((path, target), (root, volume)):
        if cs.FSPathMakeRef(name.encode(), ref, None) != 0:
            raise OSError(f"Kein Dateiverweis auf {name}")
    handle = ctypes.c_void_p()
    if cs.FSNewAlias(volume, target, ctypes.byref(handle)) != 0 or not handle.value:
        raise OSError("Alias konnte nicht erzeugt werden")
    pointer = ctypes.cast(handle, ctypes.POINTER(ctypes.c_void_p))[0]
    return ctypes.string_at(pointer, cs.GetAliasSize(handle))


def record(name: str, code: bytes, kind: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(name)) + name.encode("utf-16-be") + code + kind + data


def blob(data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + data


def ds_store(records: list[bytes]) -> bytes:
    """Kleinste gültige .DS_Store: ein B-Baum mit genau einem Blatt."""
    leaf = struct.pack(">II", 0, len(records)) + b"".join(records)
    if len(leaf) > 0x2000:
        raise ValueError("Zu viele Einträge für ein Blatt")
    # Blöcke (Lage, log2 der Größe): 0 Verwaltung, 1 Baumkopf, 2 Blatt.
    blocks = [(0x800, 11), (0x20, 5), (0x2000, 13)]
    root = struct.pack(">II", len(blocks), 0)
    root += b"".join(struct.pack(">I", offset | power) for offset, power in blocks).ljust(1024, b"\0")
    root += struct.pack(">I", 1) + b"\x04DSDB" + struct.pack(">I", 1)
    free = {6: 0x40, 7: 0x80, 8: 0x100, 9: 0x200, 10: 0x400, 12: 0x1000} | {p: 1 << p for p in range(14, 31)}
    for power in range(32):
        root += struct.pack(">II", 1, free[power]) if power in free else struct.pack(">I", 0)
    body = bytearray(0x4000)
    body[0:32] = b"Bud1" + struct.pack(">III", 0x800, 0x800, 0x800) + bytes(16)
    body[0x20:0x34] = struct.pack(">IIIII", 2, 0, len(records), 1, 0x1000)
    body[0x800:0x800 + len(root)] = root
    body[0x2000:0x2000 + len(leaf)] = leaf
    return struct.pack(">I", 1) + bytes(body)


def main() -> int:
    volume, background = Path(sys.argv[1]), sys.argv[2]
    window = {
        "WindowBounds": f"{{{{240, 240}}, {{{WINDOW[0]}, {WINDOW[1] + TITLE_BAR}}}}}",
        "ShowSidebar": False, "ShowToolbar": False, "ShowStatusBar": False,
        "ShowPathbar": False, "ShowTabView": False, "ContainerShowSidebar": False, "SidebarWidth": 0,
    }
    icons = {
        "viewOptionsVersion": 1, "backgroundType": 2,
        "backgroundImageAlias": alias_record(str(volume / background)),
        "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
        "iconSize": 112.0, "textSize": 12.0, "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0,
        "arrangeBy": "none", "labelOnBottom": True, "showIconPreview": True, "showItemInfo": False,
        "scrollPositionX": 0.0, "scrollPositionY": 0.0,
    }
    binary = lambda value: blob(plistlib.dumps(value, fmt=plistlib.FMT_BINARY))
    records = [(".", b"bwsp", b"blob", binary(window)), (".", b"icvp", b"blob", binary(icons)),
               (".", b"vSrn", b"long", struct.pack(">I", 1))]
    for item in sys.argv[3:]:
        name, position = item.rsplit("=", 1)
        if not (volume / name).is_symlink() and not (volume / name).exists():
            raise FileNotFoundError(volume / name)
        x, y = map(int, position.split(","))
        records.append((name, b"Iloc", b"blob", blob(struct.pack(">IIII", x, y, 0xFFFFFFFF, 0xFFFF0000))))
    # Der Baum ist nach Name (ohne Groß/Klein) und Kürzel sortiert.
    records.sort(key=lambda r: (r[0].lower(), r[1]))
    (volume / ".DS_Store").write_bytes(ds_store([record(*r) for r in records]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
