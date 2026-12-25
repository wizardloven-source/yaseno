"""Locate structural gaps in the recovered stock-card source."""
import pathlib
import re

p = pathlib.Path(r"E:\yaseeno\_recovered\item_stock_card_screen.dart")
t = p.read_text(encoding="utf-8")
lines = t.splitlines()

print("replacement chars:", t.count("\ufffd"))
print("total lines:", len(lines))

# print top of the state class
print("\n--- lines 28..80 ---")
for i in range(27, min(80, len(lines))):
    print(f"{i+1:>4}: {lines[i][:110]}")

# look for method declarations and indentation anomalies
print("\n--- method/widget declarations (depth-2) ---")
for i, ln in enumerate(lines):
    if re.match(r"^  [A-Za-z_<].*\b(\w+)\s*\(", ln) and not ln.strip().startswith("//"):
        print(f"{i+1:>4}: {ln[:100]}")
