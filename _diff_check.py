"""Inspect why recovered files are larger than git HEAD."""
import pathlib
import subprocess

OUT = pathlib.Path(r"E:\yaseeno\_recovered")
REPO = r"E:\yaseeno"

CASES = {
    "general_ledger_screen.dart": "frontend/lib/presentation/screens/accounting/general_ledger_screen.dart",
    "trial_balance_screen.dart": "frontend/lib/presentation/screens/reports/trial_balance_screen.dart",
}

for name, rel in CASES.items():
    head = subprocess.run(["git", "show", f"HEAD:{rel}"], cwd=REPO,
                          capture_output=True).stdout
    rec = (OUT / name).read_bytes()
    ht = head.replace(b"\r\n", b"\n").decode("utf-8", "replace")
    rt = rec.replace(b"\r\n", b"\n").decode("utf-8", "replace")

    print("=" * 70)
    print(name)
    print(f"  HEAD: {len(ht)} chars, {ht.count(chr(10))} newlines")
    print(f"  REC : {len(rt)} chars, {rt.count(chr(10))} newlines")

    hl = ht.splitlines()
    rl = rt.splitlines()
    print(f"  HEAD lines={len(hl)}  REC lines={len(rl)}")

    # print HEAD tail and REC tail
    print("\n  --- HEAD last 12 lines ---")
    for ln in hl[-12:]:
        print("   |", ln[:110])
    print("\n  --- REC last 12 lines ---")
    for ln in rl[-12:]:
        print("   |", ln[:110])

    # find the longest common suffix length in lines
    k = 0
    while k < min(len(hl), len(rl)) and hl[len(hl) - 1 - k] == rl[len(rl) - 1 - k]:
        k += 1
    print(f"\n  common trailing lines: {k}")
    print(f"  REC extra leading lines: {len(rl) - k - (len(hl) - k)}")
