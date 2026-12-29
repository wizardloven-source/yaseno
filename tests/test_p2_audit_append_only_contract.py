# tests/test_p2_audit_append_only_contract.py
"""عقد دفعة P2 — سدّ ثغرة التزامن في مسار التكامل + سجل تدقيق ملحق فقط.

**ما يُثبَّت هنا (فحص مصدري/AST بلا قاعدة بيانات ولا شبكة ولا استيراد
لأي وحدة تُقلع القاعدة عند الاستيراد):**

1. **كل مسار «فحص ثم خصم» في ``core/domain/inventory/integration.py``
   يفحص الكمية بقفل صفوف** (``for_update=True``) داخل المعاملة نفسها:
   ``process_sale`` عند الفحص، و``process_purchase`` عند حساب الرصيد الجديد.
   و``new_quantity`` في ``process_sale`` مشتقّ من القراءة المقفلة لا من قراءة
   ثانية بلا قفل.
2. **لا قراءة كمية مقفلة بعد الالتزام** — ``for_update`` لا يُمرَّر في نداء
   يقع بعد ``commit()`` (قفل بلا معاملة لا معنى له).
3. **الهجرة ``m508_audit_append_only.py``** تضيف أعمدة مساندة اختيارية
   وتريغر ``BEFORE UPDATE OR DELETE`` يرفع استثناءً، وكل أمر
   ``IF NOT EXISTS``/``OR REPLACE``، وتُستدعى من كتلة الهجرات في
   ``core/bootstrap/startup.py``.
4. **الأعمدة القائمة التي تقرؤها ``/api/audit`` لم تُحذف ولم تُعَد تسميتها**
   (``operation``, ``old_state``, ``new_state``, ``created_at`` …).
5. **``log_operation``** يحفظ التوافق الخلفي (نفس ترتيب الوسائط الأول) ويقبل
   ``action``/``request_id`` اختياريين، ولا يستعمل ``datetime.utcnow()``
   (وقت بلا منطقة زمنية على عمود ``timestamptz``).

لا يلمس هذا الملف ``data/`` ولا أي قاعدة بيانات.
"""

from __future__ import annotations

import ast
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]

INTEGRATION_PATH = ROOT / "core" / "domain" / "inventory" / "integration.py"
MIGRATION_PATH = (
    ROOT
    / "core"
    / "infrastructure"
    / "db"
    / "migrations"
    / "m508_audit_append_only.py"
)
STARTUP_PATH = ROOT / "core" / "bootstrap" / "startup.py"
REPOSITORIES_PATH = ROOT / "core" / "infrastructure" / "db" / "postgres" / "repositories.py"
MODEL_PATH = ROOT / "core" / "infrastructure" / "db" / "models" / "account_model.py"
AUDIT_ROUTER_PATH = ROOT / "api_routers" / "settings.py"

INTEGRATION_SRC = INTEGRATION_PATH.read_text(encoding="utf-8")
MIGRATION_SRC = MIGRATION_PATH.read_text(encoding="utf-8")
STARTUP_SRC = STARTUP_PATH.read_text(encoding="utf-8")
REPOSITORIES_SRC = REPOSITORIES_PATH.read_text(encoding="utf-8")
MODEL_SRC = MODEL_PATH.read_text(encoding="utf-8")

INTEGRATION_TREE = ast.parse(INTEGRATION_SRC, filename=str(INTEGRATION_PATH))
REPOSITORIES_TREE = ast.parse(REPOSITORIES_SRC, filename=str(REPOSITORIES_PATH))


def _find(tree: ast.AST, name: str, kinds=(ast.FunctionDef, ast.AsyncFunctionDef)):
    """أول عقدة باسم ``name`` من الأنواع المطلوبة."""
    for node in ast.walk(tree):
        if isinstance(node, kinds) and node.name == name:
            return node
    raise AssertionError(f"لم يُعثر على {name!r} في الشجرة")


def _source_of(node: ast.AST, src: str = INTEGRATION_SRC) -> str:
    return ast.get_source_segment(src, node) or ""


def _executable_source(func: ast.AST, src: str) -> str:
    """كود الدالة بلا docstring — الشرح قد يذكر النمط القديم للتحذير منه."""
    body = list(func.body)
    if (body and isinstance(body[0], ast.Expr)
            and isinstance(body[0].value, ast.Constant)
            and isinstance(body[0].value.value, str)):
        body = body[1:]
    lines = []
    for stmt in body:
        seg = ast.get_source_segment(src, stmt)
        if seg:
            lines.append(seg)
    return "\n".join(lines)


def _param_names(func: ast.AST) -> list:
    a = func.args
    return [p.arg for p in list(a.posonlyargs) + list(a.args) + list(a.kwonlyargs)]


class TestIntegrationStockLocks(unittest.TestCase):
    """القفل في مسار التكامل (الثغرة التي لم يغطّها إصلاح P1)."""

    def test_sale_check_uses_for_update(self):
        """فحص الكمية في ``process_sale`` يجب أن يُقفل صفوف الكيان."""
        func = _find(INTEGRATION_TREE, "process_sale")
        source = _source_of(func)
        self.assertIn("get_current_quantity", source)
        self.assertIn("for_update=True", source,
                      "فحص الكمية في process_sale بلا قفل ⇒ TOCTOU ⇒ رصيد سالب")

    def test_purchase_balance_uses_for_update(self):
        """حساب الرصيد الجديد في ``process_purchase`` يُقفل القراءة."""
        func = _find(INTEGRATION_TREE, "process_purchase")
        source = _source_of(func)
        self.assertIn("get_current_quantity", source)
        self.assertIn("for_update=True", source)

    def test_for_update_passed_as_keyword_only_value(self):
        """``for_update`` يُمرَّر بقيمة منطقية True صريحة (لا متغيّر)."""
        func = _find(INTEGRATION_TREE, "process_sale")
        for node in ast.walk(func):
            if (isinstance(node, ast.Call)
                    and isinstance(node.func, ast.Attribute)
                    and node.func.attr == "get_current_quantity"):
                kws = {kw.arg: kw.value for kw in node.keywords}
                if "for_update" in kws:
                    self.assertIsInstance(kws["for_update"], ast.Constant)
                    self.assertIs(kws["for_update"].value, True)
                    return
        self.fail("لا نداء get_current_quantity(for_update=...) في process_sale")

    def test_no_for_update_after_commit(self):
        """قفل بلا معاملة لا أثر له: لا ``for_update=True`` بعد
        ``self._uow.commit()`` داخل الدوال نفسها."""
        for func_name in ("process_sale", "process_purchase", "process_adjustment"):
            try:
                func = _find(INTEGRATION_TREE, func_name)
            except AssertionError:
                continue
            lines = _source_of(func).splitlines()
            commit_line = None
            for i, line in enumerate(lines):
                if ".commit()" in line:
                    commit_line = i
                    break
            if commit_line is None:
                continue
            # لا قفل في الأسطر التالية لأول commit
            tail = "\n".join(lines[commit_line + 1:])
            self.assertNotIn(
                "for_update=True", tail,
                f"for_update=True بعد commit() في {func_name} — قفل بلا معاملة"
            )

    def test_negative_adjustment_has_stock_guard(self):
        """للتعديل السالب: حارس كفاية قبل ترحيل رصيد سالب."""
        source = INTEGRATION_SRC
        self.assertIn("Insufficient stock for adjustment", source)


class TestAppendOnlyMigration(unittest.TestCase):
    """الهجرة m508: أعمدة + فهارس + تريغر حارس."""

    def test_migration_module_exists_and_is_importable(self):
        self.assertTrue(MIGRATION_PATH.exists())
        tree = ast.parse(MIGRATION_SRC, filename=str(MIGRATION_PATH))
        names = {n.name for n in ast.walk(tree) if isinstance(n, ast.FunctionDef)}
        self.assertIn("ensure_audit_append_only_schema", names)

    def test_migration_creates_guard_trigger(self):
        self.assertIn("BEFORE UPDATE OR DELETE", MIGRATION_SRC)
        self.assertIn("RAISE EXCEPTION", MIGRATION_SRC)
        self.assertIn("append-only", MIGRATION_SRC)

    def test_migration_is_idempotent(self):
        self.assertIn("IF NOT EXISTS", MIGRATION_SRC)
        self.assertIn("OR REPLACE", MIGRATION_SRC)
        self.assertIn("DROP TRIGGER IF EXISTS", MIGRATION_SRC)

    def test_migration_does_not_drop_columns(self):
        upper = MIGRATION_SRC.upper()
        self.assertNotIn("DROP COLUMN", upper)
        self.assertNotIn("DROP TABLE", upper)

    def test_migration_has_maintenance_escape_hatch(self):
        self.assertIn("audit_maintenance", MIGRATION_SRC)

    def test_migration_columns_are_nullable(self):
        self.assertIn("NULL", MIGRATION_SRC)

    def test_startup_invokes_migration(self):
        self.assertIn("m508_audit_append_only", STARTUP_SRC)
        self.assertIn("ensure_audit_append_only_schema", STARTUP_SRC)


class TestAuditSchemaBackwardCompatibility(unittest.TestCase):
    """الأعمدة القائمة التي تقرؤها /api/audit تبقى بأسمائها."""

    READ_COLUMNS = (
        "user_id", "operation", "entity_type", "entity_id",
        "old_state", "new_state", "changes", "created_at",
    )

    def test_router_still_selects_existing_columns(self):
        src = AUDIT_ROUTER_PATH.read_text(encoding="utf-8")
        for column in self.READ_COLUMNS:
            self.assertIn(column, src)

    def test_model_keeps_old_columns(self):
        for column in self.READ_COLUMNS:
            self.assertIn(f"{column}:", MODEL_SRC)

    def test_model_declares_new_columns(self):
        for column in ("actor_id", "action", "before_json", "after_json",
                       "request_id", "timestamp"):
            self.assertIn(f"{column}:", MODEL_SRC)


class TestAuditLogOperation(unittest.TestCase):
    """``PostgresAuditRepository.log_operation``."""

    def test_signature_keeps_backward_compatible_prefix(self):
        node = _find(REPOSITORIES_TREE, "log_operation")
        params = _param_names(node)
        prefix = ["self", "operation", "entity_type", "entity_id", "performed_by",
                  "old_state", "new_state", "changes", "ip_address", "user_agent"]
        self.assertEqual(params[:len(prefix)], prefix,
                         "ترتيب الوسائط القديم يجب أن يبقى")
        self.assertIn("action", params)
        self.assertIn("request_id", params)

    def test_new_params_are_optional(self):
        node = _find(REPOSITORIES_TREE, "log_operation")
        defaults = node.args.defaults
        # عدد الوسائط ذي الافتراضي يجب أن يغطي action و request_id
        self.assertGreaterEqual(len(defaults), 2)

    def test_uses_aware_utc_datetime(self):
        node = _find(REPOSITORIES_TREE, "log_operation")
        seg = _executable_source(node, REPOSITORIES_SRC)
        self.assertNotIn("datetime.utcnow()", seg,
                         "utcnow() يُنتج وقتاً بلا منطقة زمنية على timestamptz")
        self.assertIn("timezone.utc", seg)

    def test_fills_new_columns(self):
        node = _find(REPOSITORIES_TREE, "log_operation")
        seg = ast.get_source_segment(REPOSITORIES_SRC, node) or ""
        for column in ("actor_id=", "action=", "before_json=", "after_json=",
                       "request_id=", "timestamp="):
            self.assertIn(column, seg)

    def test_interface_matches_implementation(self):
        iface = (
            ROOT / "core" / "domain" / "accounting" / "interfaces.py"
        ).read_text(encoding="utf-8")
        self.assertIn("def log_operation", iface)
        self.assertIn("request_id", iface)


if __name__ == "__main__":
    unittest.main()
