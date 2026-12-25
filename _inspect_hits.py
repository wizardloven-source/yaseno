"""Peek at bytes around each basename hit to locate the source-text payload."""
import pathlib
import re

DILL = pathlib.Path(
    r"E:\yaseeno\frontend\.dart_tool\flutter_build"
    r"\16fa6efb8e6642a436bbf2b627e60205\app.dill"
)
data = DILL.read_bytes()

name = "pdf_purchase_order_service.dart"
bn = name.encode()
idxs = [m.start() for m in re.finditer(re.escape(bn), data)]
print(f"hits for {name}: {idxs}")

for i, p in enumerate(idxs):
    print(f"\n--- hit {i} at {p} ---")
    lo = max(0, p - 60)
    hi = min(len(data), p + 200)
    chunk = data[lo:hi]
    # printable rendering
    pretty = "".join(chr(b) if 32 <= b < 127 else "." for b in chunk)
    print("ascii:", pretty)
    print("hex  :", chunk[:120].hex(" "))
