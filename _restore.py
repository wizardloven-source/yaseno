"""Restore the seven truncated Dart files from dill-recovered sources.

Safety:
  * takes a byte-level backup of every current file before writing;
  * refuses to write a source that is smaller than 8 KB or unbalanced;
  * prints SHA-256 before/after for the audit trail.
"""
import hashlib
import pathlib
import shutil

REC = pathlib.Path(r"E:\yaseeno\_recovered")
ROOT = pathlib.Path(r"E:\yaseeno\frontend\lib")
BAK = REC / "corrupted_backup"
BAK.mkdir(exist_ok=True)

TARGETS = {
    "general_ledger_screen.dart": r"presentation/screens/accounting/general_ledger_screen.dart",
    "item_stock_card_screen.dart": r"presentation/screens/inventory/item_stock_card_screen.dart",
    "invoice_detail_screen.dart": r"presentation/screens/invoicing/invoice_detail_screen.dart",
    "payroll_run_detail_screen.dart": r"presentation/screens/payroll/payroll_run_detail_screen.dart",
    "pos_cart_screen.dart": r"presentation/screens/pos/pos_cart_screen.dart",
    "trial_balance_screen.dart": r"presentation/screens/reports/trial_balance_screen.dart",
    "pdf_purchase_order_service.dart": r"services/pdf_purchase_order_service.dart",
}


def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()[:16].upper()


print(f"{'file':<34}{'before':>9}{'after':>9}  sha256 before -> after")
restored = 0
for name, rel in TARGETS.items():
    src = REC / name
    dst = ROOT / rel
    body = src.read_bytes()
    if len(body) < 8000:
        print(f"{name:<34}  REFUSED: recovered body only {len(body)} B")
        continue
    text = body.decode("utf-8")
    if text.count("{") != text.count("}"):
        print(f"{name:<34}  REFUSED: unbalanced braces")
        continue
    # a source may legitimately end with a top-level declaration after the class
    if not text.rstrip().endswith(("}", ";")):
        print(f"{name:<34}  REFUSED: truncated tail")
        continue
    if "class " not in text:
        print(f"{name:<34}  REFUSED: no class declaration")
        continue

    before = dst.stat().st_size if dst.exists() else 0
    sha_before = sha(dst) if dst.exists() else "-"
    if dst.exists():
        shutil.copy2(dst, BAK / f"{name}.corrupted")

    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(body)
    restored += 1
    print(f"{name:<34}{before:>9}{len(body):>9}  {sha_before} -> {sha(dst)}")

print(f"\nrestored {restored}/7")
