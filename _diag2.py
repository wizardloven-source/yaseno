import pathlib
import re

DILL = pathlib.Path(
    r"E:\yaseeno\frontend\.dart_tool\flutter_build"
    r"\16fa6efb8e6642a436bbf2b627e60205\app.dill"
)
data = DILL.read_bytes()

rel = r"presentation/screens/accounting/general_ledger_screen.dart"
cand = ("file:///E:/yaseeno/frontend/lib/" + rel).encode()
p = data.find(cand)
print("uri at", p, "len", len(cand))
start = p + len(cand)
print("32 bytes after uri:", data[start:start + 32].hex(" "))

win = data[start: start + 40000]
txt = win.decode("utf-8", "replace")
print("window decoded chars:", len(txt))
bad = txt.count("\ufffd")
print("replacement chars in window:", bad)

# where is the first replacement?
i = txt.find("\ufffd")
print("first replacement at char", i)
print("around:", repr(txt[max(0, i - 120): i + 60]))

# all "\n}" positions and their clean-prefix status
pos = [m.start() for m in re.finditer(r"\n\}", txt)]
print("\nnewline-brace positions:", pos[:10], "..." if len(pos) > 10 else "")
for q in pos[:10]:
    body = txt[: q + 2]
    print(f"  pos {q}: len={len(body)} repl={body.count(chr(0xFFFD))}")
