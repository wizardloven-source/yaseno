"""Repair signatures mangled by an earlier version of add_route_permission.py.

The bug: when the last parameter of a def contained a nested call, the tool
located the parameter list's closing paren with a substring search and found
the INNER paren instead, producing

    current_user: dict = Depends(get_current_user, _auth: object = require_permission("x")),

instead of the intended two parameters.

This rewrites each such line back into a correct pair of parameters. It is a
one-time cleanup; once run, add_route_permission.py no longer misbehaves
because it now scans paren depth.

Usage:  python scripts/repair_spliced_permission.py <file.py> [...]
"""
import re
import sys
from pathlib import Path

BROKEN = re.compile(
    r'^(?P<indent>\s*)current_user: dict = Depends\(get_current_user, '
    r'_auth: object = require_permission\("(?P<perm>[^"]+)"\)\),$'
)


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)

    for name in sys.argv[1:]:
        path = Path(name)
        lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
        out = []
        fixed = 0

        for line in lines:
            match = BROKEN.match(line.rstrip("\n"))
            if not match:
                out.append(line)
                continue
            indent = match.group("indent")
            perm = match.group("perm")
            eol = "\n" if line.endswith("\n") else ""
            out.append("%scurrent_user: dict = Depends(get_current_user),%s"
                       % (indent, eol))
            out.append('%s_auth: object = require_permission("%s"),%s'
                       % (indent, perm, eol))
            fixed += 1

        if fixed:
            path.write_text("".join(out), encoding="utf-8")
        print("%s: repaired %d signature(s)" % (path.name, fixed))


if __name__ == "__main__":
    main()
