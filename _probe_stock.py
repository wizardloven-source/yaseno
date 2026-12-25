"""Search every dill build for all copies of the stock-card source and report
which (if any) contains the missing _h / _zero declarations."""
import pathlib
import re

BUILD = pathlib.Path(r"E:\yaseeno\frontend\.dart_tool\flutter_build")
REL = r"presentation/screens/inventory/item_stock_card_screen.dart"
CAND = ("file:///E:/yaseeno/frontend/lib/" + REL).encode()
CAP = 1_200_000

for d in sorted(BUILD.rglob("app.dill"), key=lambda p: -p.stat().st_mtime):
    data = d.read_bytes()
    hits = [m.start() for m in re.finditer(re.escape(CAND), data)]
    print(f"\n=== {d.parent.name[:8]}  size={len(data):,}  hits={len(hits)} ===")
    for h in hits:
        start = h + len(CAND)
        txt = data[start: start + CAP].decode("utf-8", "replace")
        # measure up to the last clean top-level close
        chosen = None
        for m in re.finditer(r"\n\}", txt):
            if txt[: m.start() + 2].count("\ufffd") <= 6:
                chosen = m.start() + 2
        if chosen is None:
            print(f"  @{h}: no clean boundary")
            continue
        body = txt[:chosen]
        has_h = "_h =" in body or "get _h" in body or "_h  =" in body
        has_zero = "_zero =" in body
        print(f"  @{h}: len={len(body):,} lines={body.count(chr(10)):,} "
              f"_h_def={has_h} _zero_def={has_zero} head={body[:30]!r}")
        if not has_zero:
            # show what sits right before the first use of _h
            i = body.find("_h,")
            if i < 0:
                i = body.find("_h)")
            if i > 0:
                print("    ctx around first _h use:")
                print("     ", repr(body[max(0, i - 200): i + 30]))
