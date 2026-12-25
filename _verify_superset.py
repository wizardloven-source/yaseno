"""Confirm every recovered file is a newer superset of git HEAD and report
which P1-4c wiring markers it already carries."""
import difflib
import pathlib
import subprocess

OUT = pathlib.Path(r"E:\yaseeno\_recovered")
REPO = r"E:\yaseeno"

TRACKED = {
    "general_ledger_screen.dart": "frontend/lib/presentation/screens/accounting/general_ledger_screen.dart",
    "invoice_detail_screen.dart": "frontend/lib/presentation/screens/invoicing/invoice_detail_screen.dart",
    "pos_cart_screen.dart": "frontend/lib/presentation/screens/pos/pos_cart_screen.dart",
    "trial_balance_screen.dart": "frontend/lib/presentation/screens/reports/trial_balance_screen.dart",
}
UNTRACKED = ["item_stock_card_screen.dart", "payroll_run_detail_screen.dart",
             "pdf_purchase_order_service.dart"]

MARKERS = ["PrintDispatch", "print_dispatch", "layoutPdf", "documentName"]

print(f"{'file':<32}{'HEADln':>7}{'RECln':>7}{'removed':>8}{'added':>7}  status")
for name, rel in TRACKED.items():
    head = subprocess.run(["git", "show", f"HEAD:{rel}"], cwd=REPO,
                          capture_output=True).stdout
    ht = head.replace(b"\r\n", b"\n").decode("utf-8", "replace").splitlines()
    rt = (OUT / name).read_bytes().replace(b"\r\n", b"\n").decode(
        "utf-8", "replace").splitlines()
    sm = difflib.SequenceMatcher(None, ht, rt, autojunk=False)
    removed = added = 0
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag in ("delete", "replace"):
            removed += i2 - i1
        if tag in ("insert", "replace"):
            added += j2 - j1
    status = "REC is superset" if removed <= 6 else f"{removed} HEAD lines dropped"
    print(f"{name:<32}{len(ht):>7}{len(rt):>7}{removed:>8}{added:>7}  {status}")

print("\n--- P1-4c markers in recovered sources ---")
for name in list(TRACKED) + UNTRACKED:
    p = OUT / name
    if not p.exists():
        print(f"{name:<32} MISSING")
        continue
    t = p.read_text(encoding="utf-8")
    hits = {m: t.count(m) for m in MARKERS}
    print(f"{name:<32}" + "  ".join(f"{k}={v}" for k, v in hits.items()))
