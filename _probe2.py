import pathlib
import re

BUILD = pathlib.Path(r"E:\yaseeno\frontend\.dart_tool\flutter_build")
DILLS = sorted(BUILD.rglob("app.dill"), key=lambda p: -p.stat().st_mtime)

TARGETS = {
    "general_ledger_screen.dart": r"presentation/screens/accounting/general_ledger_screen.dart",
    "item_stock_card_screen.dart": r"presentation/screens/inventory/item_stock_card_screen.dart",
    "invoice_detail_screen.dart": r"presentation/screens/invoicing/invoice_detail_screen.dart",
    "payroll_run_detail_screen.dart": r"presentation/screens/payroll/payroll_run_detail_screen.dart",
    "pos_cart_screen.dart": r"presentation/screens/pos/pos_cart_screen.dart",
}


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


for d in DILLS[:1]:
    data = d.read_bytes()
    print(f"### dill {d.parent.name[:8]}  {len(data):,} B")
    for name, rel in TARGETS.items():
        print(f"\n--- {name} ---")
        for label, pat in (
            ("file", ("file:///E:/yaseeno/frontend/lib/" + rel).encode()),
            ("pkg ", ("package:ya_seen_erp_flutter/" + rel).encode()),
        ):
            hits = [m.start() for m in re.finditer(re.escape(pat), data)]
            print(f"  {label}: {len(hits)} hits {hits[:6]}")
            for p in hits[:3]:
                nc, sp = read_varint(data, p + len(pat))
                head = data[sp:sp + 70].decode("utf-8", "replace")
                head = head.replace("\n", "\\n")[:60]
                print(f"     at {p} nchars={nc} head={head!r}")
