"""Audit the READ surface (GET routes), which the mutating-route guard ignores.

test_phase1_authorization_guard.py only walks POST/PUT/PATCH/DELETE. Reads are
equally capable of exfiltrating data -- a customer financial statement, the
audit log, or a bank reconciliation is a GET.

This script reports, per GET route, whether it carries a permission gate, and
flags paths whose names suggest sensitive content, so the gaps can be triaged
before anything is changed.

Usage:  python scripts/audit_read_surface.py [--sensitive-only]
"""
import ast
import re
import sys
from pathlib import Path

ROUTERS = Path("api_routers")

# Same idioms the mutating guard recognises as "gated".
GATE_TOKENS = (
    "has_permission(",
    "_require(",
    "require_permission(",
    "_check_perm(",
)

# Path fragments that suggest financially or personally sensitive output.
SENSITIVE = re.compile(
    r"statement|audit|export|balance|profit|loss|salary|credential|financial"
    r"|reconcil|journal|ledger|tax|report|download|backup|token|secret",
    re.I,
)


def read_routes():
    """Yield (file, path, node) for every GET route."""
    for file in sorted(ROUTERS.rglob("*.py")):
        try:
            tree = ast.parse(file.read_text(encoding="utf-8", errors="replace"))
        except SyntaxError:
            continue
        for node in ast.walk(tree):
            if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                continue
            for dec in node.decorator_list:
                if not isinstance(dec, ast.Call):
                    continue
                func = dec.func
                if not (isinstance(func, ast.Attribute)
                        and isinstance(func.value, ast.Name)
                        and func.value.id == "router"):
                    continue
                if func.attr.upper() != "GET":
                    continue
                if not dec.args or not isinstance(dec.args[0], ast.Constant):
                    continue
                path = dec.args[0].value
                if isinstance(path, str):
                    yield file, path.strip(), node


def is_gated(file: Path, node) -> bool:
    try:
        lines = file.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return False
    first = node.decorator_list[-1].lineno if node.decorator_list else node.lineno
    end = min(len(lines), (node.end_lineno or node.lineno))
    body = "\n".join(lines[first - 1:end])
    return any(token in body for token in GATE_TOKENS)


def main():
    sensitive_only = "--sensitive-only" in sys.argv

    total = gated = 0
    sensitive_unlocked = []

    for file, path, node in read_routes():
        total += 1
        has_gate = is_gated(file, node)
        if has_gate:
            gated += 1
        if SENSITIVE.search(path):
            if not has_gate:
                sensitive_unlocked.append((file.name, node.lineno, path))
            if not sensitive_only:
                state = "gated  " if has_gate else "UNGATED"
                print("%s %-22s L%-5d %s" % (state, file.name, node.lineno, path))

    print()
    print("GET routes total          : %d" % total)
    print("GET routes with a gate    : %d" % gated)
    print("GET routes without a gate : %d" % (total - gated))
    print()
    print("Sensitive-looking GET paths with NO gate: %d" % len(sensitive_unlocked))
    for name, lineno, path in sensitive_unlocked:
        print("   %-22s L%-5d %s" % (name, lineno, path))


if __name__ == "__main__":
    main()
