"""Compare dill-recovered sources against their git HEAD versions.

Goal: prove that a recovered file is a genuine superset/most-recent revision of
the committed file, and not a truncated extraction.
"""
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


def head_bytes(relpath):
    r = subprocess.run(
        ["git", "show", f"HEAD:{relpath}"],
        cwd=REPO, capture_output=True,
    )
    if r.returncode != 0:
        return None
    return r.stdout


def norm(b):
    return b.replace(b"\r\n", b"\n")


print(f"{'file':<32}{'HEAD':>8}{'dill':>8}{'common':>8}  relation")
for name, rel in TRACKED.items():
    hb = head_bytes(rel)
    p = OUT / name
    if hb is None or not p.exists():
        print(f"{name:<32}  missing input")
        continue
    rec = p.read_bytes()
    h = norm(hb)
    r = norm(rec)
    # how many of HEAD's lines are present in the recovered version
    hlines = [ln for ln in h.splitlines() if ln.strip()]
    rtext = r.decode("utf-8", "replace")
    present = sum(1 for ln in hlines if ln.decode("utf-8", "replace") in rtext)
    pct = 100.0 * present / max(1, len(hlines))

    if r == h:
        rel_word = "IDENTICAL"
    elif r.startswith(h.rstrip()[:-2]):
        rel_word = "recovered extends HEAD"
    elif pct >= 95:
        rel_word = f"recovered contains {pct:.1f}% of HEAD lines (edited)"
    else:
        rel_word = f"LOW OVERLAP {pct:.1f}%  <-- investigate"

    print(f"{name:<32}{len(h):>8}{len(r):>8}{present:>8}  {rel_word}")
    print(f"{'':<32}{'':>8}{'':>8}{len(hlines):>8}  HEAD non-blank lines")
