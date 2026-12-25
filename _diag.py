import codecs
import pathlib
import re

BUILD = pathlib.Path(r"E:\yaseeno\frontend\.dart_tool\flutter_build")
DILLS = sorted(BUILD.rglob("app.dill"), key=lambda p: -p.stat().st_mtime)

REL = r"frontend/lib/services/pdf_purchase_order_service.dart"
URI = ("file:///E:/yaseeno/" + REL).encode()


def read_varint(buf, pos):
    val = 0
    shift = 0
    while True:
        b = buf[pos]
        val |= (b & 0x7F) << shift
        pos += 1
        if not (b & 0x80):
            return val, pos
        shift += 7
        if shift > 35:
            return None, pos


for d in DILLS[:3]:
    data = d.read_bytes()
    p = data.find(URI)
    if p < 0:
        print(f"{d.parent.name[:8]}: no uri")
        continue
    nchars, sp = read_varint(data, p + len(URI))
    print(f"\n=== {d.parent.name[:8]}  nchars={nchars} sp={sp} ===")
    # decode with replace to see how far it gets and what breaks
    raw = data[sp:sp + nchars]
    try:
        t = raw.decode("utf-8")
        print(f"  clean decode: {len(t)} chars, lines={t.count(chr(10))}, "
              f"tail={t.rstrip()[-20:]!r}")
    except UnicodeDecodeError as e:
        print(f"  ERROR at byte {e.start}: {e.reason}")
        lo = max(0, e.start - 80)
        print("  context:", data[sp + lo: sp + e.start + 40].hex(" "))
        print("  as text:", raw[lo:e.start + 40].decode("utf-8", "replace"))
