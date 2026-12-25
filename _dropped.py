"""Show exactly which HEAD lines are absent from each recovered source."""
import difflib
import pathlib
import subprocess

OUT = pathlib.Path(r"E:\yaseeno\_recovered")
REPO = r"E:\yaseeno"

CASES = {
    "pos_cart_screen.dart": "frontend/lib/presentation/screens/pos/pos_cart_screen.dart",
    "general_ledger_screen.dart": "frontend/lib/presentation/screens/accounting/general_ledger_screen.dart",
    "trial_balance_screen.dart": "frontend/lib/presentation/screens/reports/trial_balance_screen.dart",
}

for name, rel in CASES.items():
    head = subprocess.run(["git", "show", f"HEAD:{rel}"], cwd=REPO,
                          capture_output=True).stdout
    ht = head.replace(b"\r\n", b"\n").decode("utf-8", "replace").splitlines()
    rt = (OUT / name).read_bytes().replace(b"\r\n", b"\n").decode(
        "utf-8", "replace").splitlines()
    sm = difflib.SequenceMatcher(None, ht, rt, autojunk=False)
    print("=" * 78)
    print(name)
    shown = 0
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag not in ("delete", "replace"):
            continue
        if i2 - i1 == 0:
            continue
        print(f"\n  HEAD[{i1}:{i2}] ({i2-i1} lines) replaced by REC[{j1}:{j2}] ({j2-j1})")
        for ln in ht[i1:i2][:8]:
            print("   -", ln[:105])
        if i2 - i1 > 8:
            print(f"   - ... {i2-i1-8} more")
        shown += 1
        if shown >= 14:
            print("\n  [truncated display]")
            break
