"""One-off codemod: convert fail-OPEN permission guards to fail-closed.

    if _ctx and not _ctx.has_permission(X):   # FAIL-OPEN: None context slips through
 -> if not (_ctx and _ctx.has_permission(X)): # FAIL-CLOSED: None context is denied

Only matches a standalone `if` line (comments/docstrings are untouched).
Safe to re-run: the rewritten form does not match the pattern.
"""
import pathlib
import re

PAT = re.compile(
    r"^(?P<i>\s*)if _ctx and not _ctx\.has_permission\((?P<a>.*)\):\s*$"
)


def build_replacement(match: re.Match) -> str:
    indent = match.group("i")
    args = match.group("a")
    return f"{indent}if not (_ctx and _ctx.has_permission({args})):"


def main() -> None:
    root = pathlib.Path("api_routers")
    total = 0
    per_file = []

    for path in sorted(root.rglob("*.py")):
        text = path.read_text(encoding="utf-8")
        lines = text.splitlines(keepends=True)
        out = []
        count = 0
        for line in lines:
            match = PAT.match(line.rstrip("\n"))
            if match:
                eol = "\n" if line.endswith("\n") else ""
                out.append(build_replacement(match) + eol)
                count += 1
            else:
                out.append(line)
        if count:
            path.write_text("".join(out), encoding="utf-8")
            total += count
            per_file.append((path.name, count))

    print("REWRITTEN:", total, "occurrences in", len(per_file), "files")
    for name, count in per_file:
        print("  %-24s %d" % (name, count))


if __name__ == "__main__":
    main()
