import pathlib
import re

DILL = pathlib.Path(
    r"E:\yaseeno\frontend\.dart_tool\flutter_build"
    r"\16fa6efb8e6642a436bbf2b627e60205\app.dill"
)
data = DILL.read_bytes()

rel = r"frontend/lib/services/pdf_purchase_order_service.dart"
uri = ("file:///E:/yaseeno/" + rel).encode()
p = data.find(uri)
print("uri at", p, "uri len", len(uri))
after = p + len(uri)
print("bytes after uri:", data[after:after + 16].hex(" "))

# decode varint(s)
pos = after
for k in range(3):
    val = 0
    shift = 0
    start = pos
    while True:
        b = data[pos]
        val |= (b & 0x7F) << shift
        pos += 1
        if not (b & 0x80):
            break
        shift += 7
    print(f"varint#{k}: {val}  (bytes {pos-start})")

print()
print("--- raw UTF-8 at after+2 for 300 bytes ---")
try:
    print(data[after + 2:after + 302].decode("utf-8", "replace"))
except Exception as e:
    print("err", e)
