"""Determine whether a recovered file is a newer revision or a merged blob."""
import difflib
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
    ht = head.replace(b"\r\n", b"\n").decode("utf-8", "replace").splitlines()
    rt = (OUT / name).read_bytes().replace(b"\r\n", b"\n").decode(
        "utf-8", "replace").splitlines()

    print("=" * 78)
    print(name, f"HEAD={len(ht)} lines, REC={len(rt)} lines")

    sm = difflib.SequenceMatcher(None, ht, rt, autojunk=False)
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag == "equal":
            continue
        print(f"\n  [{tag}] HEAD[{i1}:{i2}] -> REC[{j1}:{j2}]"
              f"  ({i2-i1} -> {j2-j1} lines)")
        for ln in ht[i1:i2][:6]:
            print("   -", ln[:100])
        if i2 - i1 > 6:
            print(f"   - ... {i2-i1-6} more")
        for ln in rt[j1:j2][:20]:
            print("   +", ln[:100])
        if j2 - j1 > 20:
            print(f"   + ... {j2-j1-20} more")

    for marker in ("PrintDispatch", "print_dispatch", "class "):
        print(f"\n  REC contains {marker!r}: {sum(1 for l in rt if marker in l)} lines")
