"""فحص سريع لعقود مزوّدي الذكاء الاصطناعي في المصدر بلا استيراد التطبيق."""
from __future__ import annotations

import ast
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent
AI = ROOT / "api_routers" / "ai_assistant.py"
REMOTE = ROOT / "core" / "services" / "ai" / "remote_provider.py"


def tree(path: pathlib.Path) -> ast.Module:
    return ast.parse(path.read_text(encoding="utf-8"), filename=str(path))


def dep_name(node: ast.AST) -> str:
    for child in ast.walk(node):
        if isinstance(child, ast.Call):
            fn = child.func
            if isinstance(fn, ast.Name):
                return fn.id
            if isinstance(fn, ast.Attribute):
                return fn.attr
    return ""


def main() -> int:
    ok = True
    ai_tree = tree(AI)
    routes = []
    for node in ai_tree.body:
        if not isinstance(node, ast.FunctionDef):
            continue
        for dec in node.decorator_list:
            if not isinstance(dec, ast.Call):
                continue
            fn = dec.func
            if not isinstance(fn, ast.Attribute) or fn.attr not in ("get", "post", "put", "delete"):
                continue
            path = dec.args[0].value if dec.args and isinstance(dec.args[0], ast.Constant) else "?"
            guard = ""
            for default in node.args.defaults:
                name = dep_name(default)
                if name:
                    guard = name
                else:
                    # Depends(_require_wizard_admin()) -> call nested
                    guard = name or guard
            # guard extraction: look at Depends(...) calls in defaults
            guards = []
            for default in list(node.args.defaults) + [d for d in node.args.kw_defaults if d]:
                if isinstance(default, ast.Call) and getattr(default.func, "id", "") == "Depends":
                    arg = default.args[0] if default.args else None
                    if isinstance(arg, ast.Name):
                        guards.append(arg.id)
                    elif isinstance(arg, ast.Call):
                        if isinstance(arg.func, ast.Name):
                            guards.append(arg.func.id)
            routes.append((fn.attr.upper(), path, node.name, ",".join(guards)))
    print(f"routes={len(routes)}")
    for method, path, name, guard in routes:
        print(f"  {method:5} {path:42} {name:24} guard={guard}")
        if not guard:
            print("    !! no dependency guard")
            ok = False

    # adapter families
    remote_tree = tree(REMOTE)
    env: dict = {}
    for node in remote_tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            try:
                env[node.targets[0].id] = ast.literal_eval(node.value)
            except Exception:
                pass
        elif isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name) and node.value is not None:
            try:
                env[node.target.id] = ast.literal_eval(node.value)
            except Exception:
                pass
    fams = env.get("ADAPTER_FAMILY_BY_PROVIDER", {})
    cat = env.get("PROVIDER_CATALOGUE", [])
    cat_fams = {item["provider_id"]: item["adapter_family"] for item in cat}
    print("adapter_families   =", fams)
    print("catalogue_families =", cat_fams)
    for pid, fam in cat_fams.items():
        declared = fams.get(pid)
        if declared is not None and declared != fam:
            print(f"  !! mismatch {pid}: map={declared} catalogue={fam}")
            ok = False
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
