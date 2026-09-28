"""Add a permission dependency to named route handlers in a router file.

Inserts `_auth: object = require_permission("<perm>")` as the last parameter
of each listed handler, matching the pattern already used by the roles routes
in api_routers/settings.py.

Handles both signature styles present in this codebase:
  * multi-line, closing `):` on its own line
  * single-line `async def f(a, b=Depends(x)):`

Idempotent: a handler that already has a gate is skipped.

Usage:  python scripts/add_route_permission.py <file.py> <fn>=<perm> [<fn>=<perm> ...]
"""
import ast
import sys
from pathlib import Path

MARKER = "require_permission("


def parse_args(argv):
    if len(argv) < 3:
        raise SystemExit(__doc__)
    # CLI form is <function>=<permission>. Function names are unique, so this
    # cannot collapse duplicate entries the way a permission-keyed form does.
    return Path(argv[1]), dict(arg.split("=", 1) for arg in argv[2:])


def signature_end_line(node) -> int:
    """1-based line on which the def's parameter list ends (last parameter).

    Derived from the AST, not from scanning for ')'. Scanning is wrong: a
    handler body often opens a call spanning several lines, e.g.

        command = RejectPaymentCommand(
            payment_id=payment_id,
            reason=request.reason,
        )

    Searching forward from the def line lands on THAT closing paren and
    inserts the dependency into the constructor call instead of the signature.
    """
    ends = []
    for arg in (list(node.args.posonlyargs) + list(node.args.args)
                + list(node.args.kwonlyargs)):
        ends.append(getattr(arg, "end_lineno", arg.lineno) or arg.lineno)
    for default in list(node.args.defaults) + [d for d in node.args.kw_defaults if d]:
        ends.append(getattr(default, "end_lineno", default.lineno) or default.lineno)
    for extra in (node.args.vararg, node.args.kwarg):
        if extra is not None:
            ends.append(getattr(extra, "end_lineno", extra.lineno) or extra.lineno)
    return max(ends) if ends else node.lineno


def find_closing_line(lines, node):
    """Locate the ')' that closes the def's parameter list.

    Returns (line_index, col). col is None when that ')' is the first
    non-space character on its own line (the usual multi-line style), in which
    case the new parameter is inserted as a new line above it. Otherwise the
    new parameter is spliced in just before that ')'.

    A depth scan is required, not a substring search: the last parameter
    frequently contains a nested call,

        current_user: dict = Depends(get_current_user)

    so rindex(")") on that line returns the INNER paren and splices the
    dependency into the middle of Depends(...).
    """
    def_idx = node.lineno - 1
    last_param_idx = signature_end_line(node) - 1

    depth = 0
    for idx in range(def_idx, last_param_idx + 1):
        line = lines[idx]
        for col, char in enumerate(line):
            if char == "(":
                depth += 1
            elif char == ")":
                depth -= 1
                if depth == 0:
                    lead = len(line) - len(line.lstrip())
                    if col == lead:
                        return idx, None      # ')' owns its line
                    return idx, col
        if idx == def_idx and depth == 0:
            return def_idx, line.index("(") if "(" in line else None

    for idx in range(last_param_idx + 1, len(lines)):
        if lines[idx].lstrip().startswith(")"):
            return idx, None

    raise SystemExit("no closing paren for def at line %d" % (def_idx + 1))


def main():
    path, mapping = parse_args(sys.argv)
    source = path.read_text(encoding="utf-8")
    lines = source.splitlines(keepends=True)
    tree = ast.parse(source)

    added, skipped = [], []
    targets = [
        node for node in ast.walk(tree)
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
        and node.name in mapping
    ]
    # CRITICAL: process bottom-up. We mutate `lines` while editing, so an
    # insertion shifts every later line number. ast.walk() is breadth-first,
    # not source-ordered, and the AST line numbers are from the pre-edit
    # text, so editing top-down silently corrupts the following handlers.
    targets.sort(key=lambda n: n.lineno, reverse=True)

    for node in targets:
        permission = mapping[node.name]

        end_idx, inline_col = find_closing_line(lines, node)
        closing = lines[end_idx]
        if MARKER in "".join(lines[node.lineno - 1:end_idx + 1]):
            skipped.append(node.name)
            continue

        dependency = '_auth: object = require_permission("%s")' % permission
        if inline_col is not None:
            body = closing.rstrip("\n")
            tail = ")" + body[inline_col + 1:]
            lines[end_idx] = (
                body[:inline_col].rstrip().rstrip(",")
                + ", " + dependency
                + tail
                + ("\n" if closing.endswith("\n") else "")
            )
        else:
            # The previous parameter may or may not carry a trailing comma.
            # Styles differ across this codebase: settings.py has one,
            # centers.py does not. Normalise before inserting.
            previous = lines[end_idx - 1]
            body = previous.rstrip("\n")
            had_newline = previous.endswith("\n")
            if not body.rstrip().endswith(","):
                body = body.rstrip() + ","
            lines[end_idx - 1] = body + ("\n" if had_newline else "")
            indent = " " * (len(closing) - len(closing.lstrip()) + 4)
            lines.insert(end_idx, "%s%s,\n" % (indent, dependency))
        added.append("%s -> %s" % (node.name, permission))

    path.write_text("".join(lines), encoding="utf-8")
    print("ADDED %d gate(s):" % len(added))
    for item in sorted(added):
        print("  " + item)
    if skipped:
        print("SKIPPED (already gated): %s" % ", ".join(sorted(skipped)))


if __name__ == "__main__":
    main()
