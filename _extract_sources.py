"""Extract Dart source texts embedded in the Flutter kernel (.dill) files.

Layout: file:///<abs path>.dart  <binary header>  <utf8 source text>  <binary>

The trailing binary section may accidentally contain valid UTF-8, so we do NOT
trim at the last brace.  Instead the source is taken as everything up to the
first UTF-8 replacement character, then trimmed back to the last complete line.

Read-only for the project (writes only into _recovered/).
"""
import pathlib
import re

BUILD = pathlib.Path(r"E:\yaseeno\frontend\.dart_tool\flutter_build")
OUT = pathlib.Path(r"E:\yaseeno\_recovered")
OUT.mkdir(exist_ok=True)

TARGETS = {
    "general_ledger_screen.dart": r"presentation/screens/accounting/general_ledger_screen.dart",
    "item_stock_card_screen.dart": r"presentation/screens/inventory/item_stock_card_screen.dart",
    "invoice_detail_screen.dart": r"presentation/screens/invoicing/invoice_detail_screen.dart",
    "payroll_run_detail_screen.dart": r"presentation/screens/payroll/payroll_run_detail_screen.dart",
    "pos_cart_screen.dart": r"presentation/screens/pos/pos_cart_screen.dart",
    "trial_balance_screen.dart": r"presentation/screens/reports/trial_balance_screen.dart",
    "pdf_purchase_order_service.dart": r"services/pdf_purchase_order_service.dart",
}

DILLS = sorted(BUILD.rglob("app.dill"), key=lambda p: -p.stat().st_mtime)
CAP = 1_200_000
STARTS = ("import '", "// ====", "// =", "///", "//")


def extract(window_text):
    """Cut a decoded window down to exactly the Dart source it contains."""
    starts = [i for i in (window_text.find(s) for s in STARTS) if i >= 0]
    if not starts:
        return None
    body = window_text[min(starts):]

    bad = body.find("\ufffd")
    if bad >= 0:
        body = body[:bad]

    cut = body.rfind("\n")
    if cut < 0:
        return None
    body = body[: cut + 1]

    # a usable Dart source has imports/classes and balanced braces
    if body.count("{") != body.count("}"):
        return None
    if body.count("\n") < 10:
        return None
    return body


summary = []
for name, rel in TARGETS.items():
    cand = ("file:///E:/yaseeno/frontend/lib/" + rel).encode()
    best = None
    best_src = None
    for d in DILLS:
        data = d.read_bytes()
        for m in re.finditer(re.escape(cand), data):
            body = extract(data[m.start() + len(cand): m.start() + len(cand) + CAP]
                           .decode("utf-8", "replace"))
            if body and (best is None or len(body) > len(best)):
                best, best_src = body, d.parent.name[:8]

    if best is None:
        summary.append(f"MISS  {name}")
        continue
    (OUT / name).write_text(best, encoding="utf-8", newline="\n")
    summary.append(
        f"OK    {name}: {len(best.encode('utf-8')):>7} B / {best.count(chr(10)):>5}"
        f" lines / from={best_src} / repl={best.count(chr(0xFFFD))}"
        f" / last={best.rstrip().splitlines()[-1][:40]!r}"
    )

print("\n".join(summary))
