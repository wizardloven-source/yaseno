"""Validate recovered Dart sources before restoring them into the project."""
import pathlib
import re

OUT = pathlib.Path(r"E:\yaseeno\_recovered")

EXPECT = {
    "general_ledger_screen.dart": ["class ", "GeneralLedger"],
    "item_stock_card_screen.dart": ["class ", "StockCard"],
    "invoice_detail_screen.dart": ["class ", "InvoiceDetail"],
    "payroll_run_detail_screen.dart": ["class ", "PayrollRunDetail"],
    "pos_cart_screen.dart": ["class ", "PosCart"],
    "trial_balance_screen.dart": ["class ", "TrialBalance"],
    "pdf_purchase_order_service.dart": ["class PdfPurchaseOrderService"],
}

print(f"{'file':<34}{'bytes':>8}{'lines':>7}{'braces':>8}{'paren':>7}  verdict")
for name, probes in EXPECT.items():
    p = OUT / name
    if not p.exists():
        print(f"{name:<34}  MISSING")
        continue
    t = p.read_text(encoding="utf-8")
    # brace balance ignoring strings/comments is hard; do a rough count
    b = t.count("{") - t.count("}")
    par = t.count("(") - t.count(")")
    miss = [x for x in probes if x not in t]
    ok = (b == 0 and abs(par) <= 2 and not miss and t.rstrip().endswith("}"))
    print(
        f"{name:<34}{len(t.encode('utf-8')):>8}{t.count(chr(10)):>7}"
        f"{b:>8}{par:>7}  {'OK' if ok else 'CHECK'}"
        + (f"  missing={miss}" if miss else "")
    )

print("\n--- first 3 lines of each ---")
for name in EXPECT:
    p = OUT / name
    if not p.exists():
        continue
    lines = p.read_text(encoding="utf-8").splitlines()
    print(f"\n[{name}]")
    for ln in lines[:3]:
        print("   ", ln[:100])
    print("    ... last:", lines[-1][:80] if lines else "")
