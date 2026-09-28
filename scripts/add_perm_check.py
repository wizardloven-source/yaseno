"""Insert a permission-check call as the first statement of a handler body.

Unlike add_route_permission.py (which adds a FastAPI dependency to the
signature), this writes a call into the body, for routers that already own a
fail-closed helper such as `_check_perm(...)` in api_routers/sales_cycle/.

A leading docstring is preserved: the call is inserted after it.

Idempotent: a handler that already calls the helper is skipped.

Usage:  python scripts/add_perm_check.py <file.py> <fn>=<expr> [<fn>=<expr> ...]

Example:
    python scripts/add_perm_check.py api_routers/sales_cycle/orders_router.py \
        create_order_endpoint='PERM["create"]' cancel_order='PERM["cancel"]'
"""
import ast
import sys
from pathlib import Path

HELPER = "_check_perm("


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)

    path = Path(sys.argv[1])
    mapping = dict(arg.split("=", 1) for arg in sys.argv[2:])
    source = path.read_text(encoding="utf-8")
    lines = source.splitlines(keepends=True)
    tree = ast.parse(source)

    targets = [
        node for node in ast.walk(tree)
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
        and node.name in mapping
    ]
    # Bottom-up: an insertion shifts every later line number.
    targets.sort(key=lambda n: n.lineno, reverse=True)

    added, skipped = [], []
    for node in targets:
        if not node.body:
            raise SystemExit("%s has an empty body" % node.name)

        # First executable statement (skip a module/function docstring).
        first = node.body[0]
        if (isinstance(first, ast.Expr)
                and isinstance(first.value, ast.Constant)
                and isinstance(first.value.value, str)):
            if len(node.body) == 1:
                raise SystemExit("%s has only a docstring" % node.name)
            first = node.body[1]

        insert_at = first.lineno - 1
        existing = "".join(lines[node.lineno - 1:(node.end_lineno or node.lineno)])
        if HELPER in existing:
            skipped.append(node.name)
            continue

        indent = " " * (len(lines[insert_at]) - len(lines[insert_at].lstrip()) + 4)
        lines.insert(insert_at, "%s%s(%s)\n" % (indent, HELPER, mapping[node.name]))
        added.append("%s -> %s" % (node.name, mapping[node.name]))

    path.write_text("".join(lines), encoding="utf-8")
    print("ADDED %d check(s):" % len(added))
    for item in sorted(added):
        print("  " + item)
    if skipped:
        print("SKIPPED (already gated): %s" % ", ".join(sorted(skipped)))


if __name__ == "__main__":
    main()
