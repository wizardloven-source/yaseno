"""Insert a missing import into a Python file, after the last top-level import.

Idempotent: a file that already imports the name is left untouched.

Usage:  python scripts/ensure_import.py <file.py> <module> <name>
"""
import ast
import sys
from pathlib import Path


def main():
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)

    path = Path(sys.argv[1])
    module, name = sys.argv[2], sys.argv[3]
    source = path.read_text(encoding="utf-8")
    tree = ast.parse(source)

    if any(
        isinstance(n, ast.ImportFrom) and n.module == module
        and any(a.name == name for a in n.names)
        for n in ast.walk(tree)
    ):
        print("%s: already imports %s" % (path.name, name))
        return

    lines = source.splitlines(keepends=True)

    # Insert after the LAST top-level import statement.
    last = 0
    for node in tree.body:
        if isinstance(node, (ast.Import, ast.ImportFrom)):
            end = getattr(node, "end_lineno", node.lineno) or node.lineno
            last = max(last, end)

    if last == 0:
        raise SystemExit("%s has no top-level import to anchor to" % path)

    statement = "from %s import %s\n" % (module, name)
    lines.insert(last, statement)
    path.write_text("".join(lines), encoding="utf-8")
    print("%s: added `from %s import %s` after line %d"
          % (path.name, module, name, last))


if __name__ == "__main__":
    main()
