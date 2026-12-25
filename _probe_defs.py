"""Search the dill binary globally for the definition tokens of _h and _zero."""
import pathlib
import re

DILL = pathlib.Path(
    r"E:\yaseeno\frontend\.dart_tool\flutter_build"
    r"\16fa6efb8e6642a436bbf2b627e60205\app.dill"
)
BASE = 49826739
data = DILL.read_bytes()

for tok in (b"_zero", b"_h", b"TextStyle(", b"Decimal.zero"):
    offs = [m.start() for m in re.finditer(re.escape(tok), data)]
    near = [o for o in offs if abs(o - BASE) < 60000]
    print(f"{tok!r:>16}: total={len(offs):,}  near_stock_region={len(near)}")
    for o in near[:12]:
        ctx = data[max(0, o - 60): o + 60]
        print(f"    @{o} (d={o-BASE:+6d}) {ctx.decode('utf-8','replace')!r}"[:190])

# Also check whether the stored text has a gap: look for the sequence right
# around the End of the class declarations region.
print("\n--- bytes 27,948..28,060 past the extraction start ---")
start = BASE + 90
print(data[start + 27900: start + 28080].hex(" "))
