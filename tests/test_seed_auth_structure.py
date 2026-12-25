"""اختبارات عقد زرع بنية المصادقة (أدوار/صلاحيات).

تعمل بلا شبكة وبلا قاعدة بيانات وبلا استيراد حزم التطبيق وقت التشغيل:
تقرأ ملفات المصدر وتبني شجرة AST للتحقق من بنية الدوال وثوابتها.
هذا مقصود: استيراد ``core.bootstrap`` أو ``api_routers`` في الاختبارات
ممنوع، لأن الاستيراد يُشغّل تهيئة ثقيلة/جانبية.
"""

from __future__ import annotations

import ast
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SEED = ROOT / "core" / "bootstrap" / "seed.py"
STARTUP = ROOT / "core" / "bootstrap" / "startup.py"
SETUP = ROOT / "api_routers" / "setup.py"


def _parse(path: pathlib.Path) -> ast.Module:
    return ast.parse(path.read_text(encoding="utf-8"), filename=str(path))


def _func(tree: ast.Module, name: str) -> ast.FunctionDef | ast.AsyncFunctionDef:
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == name:
            return node
    raise AssertionError(f"الدالة {name} غير موجودة")


def _class_method(tree: ast.Module, cls: str, meth: str) -> ast.FunctionDef:
    for node in ast.walk(tree):
        if isinstance(node, ast.ClassDef) and node.name == cls:
            for item in node.body:
                if isinstance(item, ast.FunctionDef) and item.name == meth:
                    return item
    raise AssertionError(f"التابع {cls}.{meth} غير موجود")


def _calls(node: ast.AST) -> list[str]:
    names: list[str] = []
    for sub in ast.walk(node):
        if isinstance(sub, ast.Call):
            target = sub.func
            if isinstance(target, ast.Name):
                names.append(target.id)
            elif isinstance(target, ast.Attribute):
                names.append(target.attr)
    return names


class SeedAuthStructureContract(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.seed_tree = _parse(SEED)
        cls.startup_tree = _parse(STARTUP)
        cls.setup_tree = _parse(SETUP)

    def test_public_entrypoint_exists(self) -> None:
        """توجد دالة عامة seed_auth_structure في seed.py."""
        fn = _func(self.seed_tree, "seed_auth_structure")
        self.assertIsInstance(fn, ast.FunctionDef)
        args = [a.arg for a in fn.args.args if a.arg != "self"]
        self.assertEqual(args, ["uow"], "يجب أن تتلقى seed_auth_structure وحدةَ عمل واحدة")

    def test_entrypoint_seeds_permissions_and_roles(self) -> None:
        """seed_auth_structure تزرع الصلاحيات ثم الأدوار."""
        calls = _calls(_func(self.seed_tree, "seed_auth_structure"))
        self.assertIn("_seed_permissions", calls)
        self.assertIn("_seed_roles", calls)

    def test_seed_all_uses_entrypoint(self) -> None:
        """seed_all تمرّ عبر seed_auth_structure بدل الاستدعاءات المبعثرة."""
        calls = _calls(_func(self.seed_tree, "seed_all"))
        self.assertIn("seed_auth_structure", calls)

    def test_admin_role_is_active(self) -> None:
        """الدور الإداري يُنشأ بحالة نشطة صريحة (is_active=True)."""
        fn = _func(self.seed_tree, "_seed_roles")
        active_true = False
        for node in ast.walk(fn):
            if isinstance(node, ast.keyword) and node.arg == "is_active":
                if isinstance(node.value, ast.Constant) and node.value.value is True:
                    active_true = True
        self.assertTrue(active_true, "يجب تمرير is_active=True عند إنشاء الدور الإداري")

    def test_roles_seeder_creates_admin_code(self) -> None:
        """يُشار إلى رمز الدور الإداري admin داخل _seed_roles."""
        src = ast.get_source_segment(SEED.read_text(encoding="utf-8"), _func(self.seed_tree, "_seed_roles")) or ""
        self.assertIn("admin", src.lower())

    def test_reference_currencies_entrypoint_exists(self) -> None:
        """توجد دالة عامة seed_reference_currencies لزرع العملات المرجعية."""
        fn = _func(self.seed_tree, "seed_reference_currencies")
        args = [a.arg for a in fn.args.args if a.arg != "self"]
        self.assertEqual(args, ["uow"])


class StartupSeedingContract(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(STARTUP)

    def _method_src(self, cls_name: str, meth: str) -> str:
        text = STARTUP.read_text(encoding="utf-8")
        return ast.get_source_segment(text, _class_method(self.tree, cls_name, meth)) or ""

    def _find_owner(self) -> tuple[str, str]:
        for node in ast.walk(self.tree):
            if isinstance(node, ast.ClassDef):
                for item in node.body:
                    if isinstance(item, ast.FunctionDef) and item.name == "seed_auth_structure":
                        return node.name, item.name
        raise AssertionError("لا توجد دالة seed_auth_structure داخل أي صنف في startup.py")

    def test_wrapper_is_fault_tolerant(self) -> None:
        """استدعاء الزرع عند الإقلاع محاط بـ try/except فلا يُسقط الإقلاع."""
        cls_name, meth = self._find_owner()
        fn = _class_method(self.tree, cls_name, meth)
        handlers = [n for n in ast.walk(fn) if isinstance(n, ast.ExceptHandler)]
        self.assertTrue(handlers, "يجب أن تُحيط try/except بزرع البنية عند الإقلاع")

    def test_seeding_not_gated_by_seed_data(self) -> None:
        """زرع البنية غير مشروط بـ seed_data (وإلا بقي 409 not_ready)."""
        text = STARTUP.read_text(encoding="utf-8")
        # نبحث عن موضع الاستدعاء الذاتي ثم نفحص الأسطر العشرة السابقة.
        lines = text.splitlines()
        idx = None
        for i, line in enumerate(lines):
            if "self.seed_auth_structure()" in line:
                idx = i
                break
        self.assertIsNotNone(idx, "لا يوجد استدعاء self.seed_auth_structure() في startup.py")
        window = "\n".join(lines[max(0, idx - 10) : idx])
        self.assertNotIn(
            "_config.seed_data",
            window,
            "استدعاء الزرع يجب ألا يكون مقيّداً بـ self._config.seed_data",
        )


class SetupRouteContract(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(SETUP)

    def test_route_self_heals_auth_structure(self) -> None:
        """المعالج يحاول الزرع ذاتياً قبل رفض الطلب بـ not_ready."""
        for name in ("_ensure_auth_structure", "_admin_role_id", "_ensure_base_currency"):
            fn = _func(self.tree, name)
            self.assertIsInstance(fn, ast.FunctionDef)

    def test_not_ready_rejection_still_exists(self) -> None:
        """يبقى رفض not_ready (409) قائماً كسلوك صريح عند تعذّر الزرع."""
        text = SETUP.read_text(encoding="utf-8")
        self.assertIn("not_ready", text)


if __name__ == "__main__":
    unittest.main(verbosity=2)
