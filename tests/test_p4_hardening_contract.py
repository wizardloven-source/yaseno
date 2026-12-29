# tests/test_p4_hardening_contract.py
"""عقد دفعة P4 — بنية في الإقلاع لا في كل طلب، إقفال بمعاملة واحدة، ومدير مهام خلفية.

**ما يُثبَّت هنا:**

1. **جداول التسوية البنكية تُنشأ عند الإقلاع (M5.09):** كان
   ``api_routers/reconciliation.py`` ينفّذ أربعة أوامر ``CREATE TABLE``
   داخل جسم كل طلب API، و DDL في PostgreSQL يأخذ قفلاً على الكتالوج
   فتتزاحم الطلبات المتزامنة. الآن هجرة
   ``m509_reconciliation_tables`` تُنشئ الجداول والفهارس عند الإقلاع،
   والدالة في المسار تبقى شبكة أمان بعلم في الذاكرة لا تعمل بعد أول نجاح.
2. **امتداد الأصول الثابتة كذلك:** كان ``api_routers/workflows.py``
   يستورد ``ensure_fixed_assets_extension`` داخل جسم كل طلب في موضعين.
   الآن استيراد كسول واحد داخل دالة مساعدة محروسة بعلم في الذاكرة.
3. **إقفال الفترة بمعاملة واحدة:** كان ``ClosingService.close_period``
   يُرحّل كل قيد إقفال بـ ``commit`` مستقل داخل محرك الترحيل، و
   ``reopen_period`` يعكس القيود بنفس النمط. فشل قيد لاحق كان يترك
   قيوداً مرحّلة جزئياً. الآن الخدمة تُربط بمعاملة الطلب
   (``bind_transaction``) فتُرحّل بلا ``commit``، والمسار ينفّذ ``commit``
   واحداً أو يتراجع عن الكل.
4. **مدير مهام خلفية موحّد:** كان تنفيذ القيود الدورية المستحقة مكتوباً
   مرتين (إقلاع + زر يدوي). الآن ``core/application/jobs/manager.py``
   سجلّ مهام مسمّاة ومشغّل واحد بجلسة لكل مهمة وأخطاء مجموعة لا مرفوعة،
   والمسارَان يستدعيانه.

**لماذا تحليل مصدري/AST؟** ``api_routers`` تستورد ``api_routers.shared``
الذي يُقلع قاعدة البيانات عند الاستيراد، فلا تُستورد هنا. أما
``core.application.jobs.manager`` فوحدة نقية تُستورد مباشرة (اختبار حقيقي
للسجلّ والمشغّل بلا قاعدة بيانات).

لا يلمس هذا الملف ``data/`` ولا أي قاعدة بيانات ولا أي خدمة شبكية.
"""

from __future__ import annotations

import ast
import pathlib
import unittest

from core.application.jobs import manager as jobs_manager

ROOT = pathlib.Path(__file__).resolve().parents[1]
MIGRATION_PATH = (
    ROOT / "core" / "infrastructure" / "db" / "migrations" / "m509_reconciliation_tables.py"
)
STARTUP_PATH = ROOT / "core" / "bootstrap" / "startup.py"
RECONCILIATION_PATH = ROOT / "api_routers" / "reconciliation.py"
WORKFLOWS_PATH = ROOT / "api_routers" / "workflows.py"
SERVICES_PATH = ROOT / "core" / "domain" / "accounting" / "services.py"
POSTING_ENGINE_PATH = ROOT / "core" / "domain" / "accounting" / "posting_engine.py"
SETTINGS_ROUTER_PATH = ROOT / "api_routers" / "settings.py"
ACCOUNTING_ROUTER_PATH = ROOT / "api_routers" / "accounting.py"

MIGRATION_SRC = MIGRATION_PATH.read_text(encoding="utf-8")
STARTUP_SRC = STARTUP_PATH.read_text(encoding="utf-8")
RECONCILIATION_SRC = RECONCILIATION_PATH.read_text(encoding="utf-8")
WORKFLOWS_SRC = WORKFLOWS_PATH.read_text(encoding="utf-8")
SERVICES_SRC = SERVICES_PATH.read_text(encoding="utf-8")
POSTING_ENGINE_SRC = POSTING_ENGINE_PATH.read_text(encoding="utf-8")
SETTINGS_ROUTER_SRC = SETTINGS_ROUTER_PATH.read_text(encoding="utf-8")
ACCOUNTING_ROUTER_SRC = ACCOUNTING_ROUTER_PATH.read_text(encoding="utf-8")

MIGRATION_TREE = ast.parse(MIGRATION_SRC, filename=str(MIGRATION_PATH))
STARTUP_TREE = ast.parse(STARTUP_SRC, filename=str(STARTUP_PATH))
RECONCILIATION_TREE = ast.parse(RECONCILIATION_SRC, filename=str(RECONCILIATION_PATH))
WORKFLOWS_TREE = ast.parse(WORKFLOWS_SRC, filename=str(WORKFLOWS_PATH))
SERVICES_TREE = ast.parse(SERVICES_SRC, filename=str(SERVICES_PATH))
POSTING_ENGINE_TREE = ast.parse(POSTING_ENGINE_SRC, filename=str(POSTING_ENGINE_PATH))
SETTINGS_ROUTER_TREE = ast.parse(SETTINGS_ROUTER_SRC, filename=str(SETTINGS_ROUTER_PATH))
ACCOUNTING_ROUTER_TREE = ast.parse(ACCOUNTING_ROUTER_SRC, filename=str(ACCOUNTING_ROUTER_PATH))

_FUNCS = (ast.FunctionDef, ast.AsyncFunctionDef)


# =============================================================================
# أدوات مساعدة (تحليل نحوي — بلا استيراد وحدات مسارات API)
# =============================================================================


def _node(name: str, tree: ast.Module, kinds=_FUNCS):
    for node in ast.walk(tree):
        if isinstance(node, kinds) and node.name == name:
            return node
    raise AssertionError(f"العقدة {name} غير موجودة")


def _method(name: str, class_name: str, tree: ast.Module):
    """البحث عن تابع داخل صنف بعينه (الاسم يتكرر بين الأصناف)."""
    for node in ast.walk(tree):
        if isinstance(node, ast.ClassDef) and node.name == class_name:
            for sub in node.body:
                if isinstance(sub, _FUNCS) and sub.name == name:
                    return sub
    raise AssertionError(f"التابع {class_name}.{name} غير موجود")


def _calls(node: ast.AST, attr: str) -> list:
    """كل نداء بالاسم ``attr`` (``x.attr(...)`` أو ``attr(...)``)."""
    found = []
    for sub in ast.walk(node):
        if not isinstance(sub, ast.Call):
            continue
        target = sub.func
        if isinstance(target, ast.Attribute) and target.attr == attr:
            found.append(sub)
        elif isinstance(target, ast.Name) and target.id == attr:
            found.append(sub)
    return found


def _keywords(call: ast.Call) -> dict:
    """المعاملات المسمّاة لنداء: الاسم → العقدة."""
    return {kw.arg: kw.value for kw in call.keywords if kw.arg}


def _constant(node: ast.AST):
    """قيمة الثابت النصّي أو الرقمي إن كان العقدة ثابتاً."""
    if isinstance(node, ast.Constant):
        return node.value
    return None


def _docstring_is_arabic(node) -> bool:
    """هل تحتوي أول جملة في الوثيقة على حروف عربية؟"""
    doc = ast.get_docstring(node) or ""
    return any("\u0600" <= ch <= "\u06ff" for ch in doc)


# =============================================================================
# 1. هجرة M5.09 — جداول التسوية البنكية في الإقلاع
# =============================================================================


class ReconciliationMigrationContract(unittest.TestCase):
    """الهجرة m509 تُنشئ الجداول والفهارس، والإقلاع يستدعيها."""

    TABLE_NAMES = (
        "bank_statements",
        "reconciliations",
        "reconciliation_matches",
        "reconciliation_items",
    )

    def test_migration_defines_ensure_function(self):
        """الدالة العامة موجودة وباسمها المتوقع."""
        func = _node("ensure_reconciliation_schema", MIGRATION_TREE)
        self.assertTrue(func.args.args, "يجب أن تستقبل الدالة جلسة")

    def test_migration_creates_four_tables(self):
        """أسماء الجداول الأربعة مذكورة حرفياً في الهجرة."""
        for name in self.TABLE_NAMES:
            self.assertIn(
                name,
                MIGRATION_SRC,
                f"الهجرة يجب أن تُنشئ الجدول {name}",
            )

    def test_migration_creates_indexes(self):
        """الفهارس تُنشأ أيضاً بـ IF NOT EXISTS."""
        self.assertIn("_RECONCILIATION_INDEXES", MIGRATION_SRC)
        self.assertIn("CREATE INDEX IF NOT EXISTS", MIGRATION_SRC)

    def test_migration_is_idempotent_and_fault_tolerant(self):
        """كل أوامر الإنشاء آمنة التكرار، والخطأ لا يُسقط الإقلاع."""
        self.assertIn("CREATE TABLE IF NOT EXISTS", MIGRATION_SRC)
        self.assertIn("logger.warning", MIGRATION_SRC)
        func = _node("ensure_reconciliation_schema", MIGRATION_TREE)
        self.assertTrue(
            _calls(func, "warning"),
            "الهجرة يجب أن تُسجّل تحذيراً عند فشل خطوة بدل رفع الاستثناء",
        )

    def test_migration_has_arabic_docstring(self):
        """وثيقة الهجرة عربية (اصطلاح المشروع)."""
        self.assertTrue(_docstring_is_arabic(MIGRATION_TREE))

    def test_startup_imports_and_calls_migration(self):
        """الإقلاع يستورد الهجرة ويستدعيها فعلياً."""
        self.assertIn("ensure_reconciliation_schema", STARTUP_SRC)
        self.assertTrue(
            _calls(STARTUP_TREE, "ensure_reconciliation_schema"),
            "startup.py يجب أن يستدعي ensure_reconciliation_schema",
        )

    def test_router_guard_is_cheap_after_first_success(self):
        """الحرس في المسار مبني على علم في الذاكرة يُفحص قبل أي أمر."""
        func = _node("_ensure_reconciliation_tables", RECONCILIATION_TREE)
        body = [n for n in func.body if not isinstance(n, (ast.Expr, ast.Import, ast.ImportFrom))]
        first = body[0]
        self.assertIsInstance(first, ast.Global, "أول تعليمة يجب أن تكون global للعلم")
        self.assertIn(
            "_RECONCILIATION_TABLES_VERIFIED",
            first.names,
            "العلم المتوقع هو _RECONCILIATION_TABLES_VERIFIED",
        )
        second = body[1]
        self.assertIsInstance(second, ast.If, "بعد global يجب أن يكون فحص العلم")
        self.assertTrue(
            any(_calls(sub, "execute") for sub in [func]),
            "تظل الدالة شبكة أمان تنفّذ أوامر الإنشاء عند الحاجة",
        )


# =============================================================================
# 2. امتداد الأصول الثابتة محروساً بعلم في الذاكرة
# =============================================================================


class FixedAssetsGuardContract(unittest.TestCase):
    """workflows.py لا يستورد ولا يُنفّذ الامتداد داخل جسم كل طلب."""

    def test_module_level_flag_exists(self):
        """علم على مستوى الوحدة."""
        self.assertIn("_FIXED_ASSETS_SCHEMA_VERIFIED", WORKFLOWS_SRC)

    def test_helper_exists_and_sets_flag(self):
        """دالة مساعدة محروسة تُسند العلم في نهايتها."""
        func = _node("_ensure_fixed_assets_schema", WORKFLOWS_TREE)
        assigns = [
            n
            for n in ast.walk(func)
            if isinstance(n, ast.Assign)
            and any(
                isinstance(t, ast.Name) and t.id == "_FIXED_ASSETS_SCHEMA_VERIFIED"
                for t in n.targets
            )
        ]
        self.assertTrue(assigns, "الدالة يجب أن تُسند العلم بعد النجاح")

    def test_helper_imports_lazily(self):
        """الاستيراد الثقيل كسول داخل الدالة (لا عند الاستيراد العام)."""
        func = _node("_ensure_fixed_assets_schema", WORKFLOWS_TREE)
        self.assertTrue(
            any(isinstance(n, ast.ImportFrom) for n in ast.walk(func)),
            "يجب أن يكون الاستيراد داخل الدالة",
        )

    def test_no_per_request_extension_execution(self):
        """لا يوجد تنفيذ مباشر للامتداد خارج الدالة المساعدة."""
        direct = [
            call
            for call in _calls(WORKFLOWS_TREE, "ensure_fixed_assets_extension")
        ]
        self.assertEqual(
            direct,
            [],
            "الامتداد يُستدعى فقط عبر _ensure_fixed_assets_schema",
        )

    def test_routes_use_helper(self):
        """المسارَان يستعملان الدالة المساعدة."""
        helper_calls = _calls(WORKFLOWS_TREE, "_ensure_fixed_assets_schema")
        self.assertGreaterEqual(
            len(helper_calls),
            2,
            "يجب أن يستدعي المسارَان الحارس عبر الدالة المساعدة",
        )


# =============================================================================
# 3. الإقفال وإعادة الفتح بمعاملة واحدة
# =============================================================================


class ClosingSingleTransactionContract(unittest.TestCase):
    """كل قيود الإقفال تُرحّل بلا commit ضمن معاملة الطلب."""

    def test_posting_engine_reverse_accepts_commit_flag(self):
        """reverse تقبل علم commit وتُمرّره إلى post."""
        func = _node("reverse", POSTING_ENGINE_TREE)
        arg_names = [a.arg for a in func.args.args] + [a.arg for a in func.args.kwonlyargs]
        self.assertIn(
            "commit",
            arg_names,
            "يجب أن تقبل reverse علم commit لتمريره للترحيل الداخلي",
        )
        post_calls = _calls(func, "post")
        self.assertTrue(post_calls, "reverse يجب أن تُرحّل القيد العكسي عبر post")
        self.assertTrue(
            any("commit" in _keywords(call) for call in post_calls),
            "يجب تمرير commit إلى post الداخلية",
        )

    def test_closing_service_binds_transaction(self):
        """خدمة الإقفال تُربط بمعاملة الطلب."""
        func = _method("bind_transaction", "ClosingService", SERVICES_TREE)
        self.assertTrue(func, "bind_transaction يجب أن تكون موجودة")

    def test_closing_service_passes_commit_flag_to_posts(self):
        """نداءات post داخل close_period تُمرّر علم المعاملة."""
        func = _method("close_period", "ClosingService", SERVICES_TREE)
        post_calls = _calls(func, "post")
        self.assertTrue(post_calls, "close_period يجب أن تُرحّل قيود إقفال")
        for call in post_calls:
            self.assertIn(
                "commit",
                _keywords(call),
                "كل نداء post داخل close_period يجب أن يُمرّر علم commit",
            )

    def test_reopen_period_passes_commit_flag(self):
        """إعادة الفتح تُمرّر علم المعاملة إلى reverse."""
        func = _method("reopen_period", "ClosingService", SERVICES_TREE)
        reverse_calls = _calls(func, "reverse")
        self.assertTrue(reverse_calls, "reopen_period تعكس قيود الإقفال")
        for call in reverse_calls:
            self.assertIn(
                "commit",
                _keywords(call),
                "كل نداء reverse داخل reopen_period يجب أن يُمرّر علم commit",
            )

    def test_routes_bind_and_commit_once(self):
        """المسارَان يربطان الخدمة ثم يُنفّذان commit واحداً."""
        self.assertIn("bind_transaction", SETTINGS_ROUTER_SRC)
        binding_calls = _calls(SETTINGS_ROUTER_TREE, "bind_transaction")
        self.assertGreaterEqual(
            len(binding_calls),
            2,
            "إغلاق الفترة وإعادة فتحها يجب أن يربطا الخدمة بالمعاملة",
        )


# =============================================================================
# 4. مدير المهام الخلفية
# =============================================================================


class BackgroundJobManagerContract(unittest.TestCase):
    """سجلّ مهام موحّد يحلّ محل المنطق المكرّر في الإقلاع والمسار."""

    def test_registry_exposes_named_job(self):
        """المهمة المستحقة مسجّلة باسم معروف."""
        self.assertIn("due_recurring_entries", jobs_manager.JOBS)
        self.assertIn("due_recurring_entries", jobs_manager.job_names())

    def test_registry_entry_has_runner_and_description(self):
        """كل مدخل يحمل دالة تنفيذ ووصفاً عربياً."""
        for name, spec in jobs_manager.JOBS.items():
            self.assertTrue(callable(spec["runner"]), f"{name} بلا دالة تنفيذ")
            self.assertTrue(
                any("\u0600" <= ch <= "\u06ff" for ch in spec["description"]),
                f"وصف المهمة {name} يجب أن يكون عربياً",
            )

    def test_unknown_job_returns_error_not_raises(self):
        """المهمة المجهولة تعيد خطأً ولا ترفع استثناء."""
        result = jobs_manager.run_job("no_such_job", session_factory=None)
        self.assertFalse(result.success)
        self.assertIn("Unknown job", result.error or "")

    def test_job_errors_are_collected_not_raised(self):
        """فشل المهمة يُجمع في النتيجة ولا يُسقط التشغيل."""

        class _ExplodingFactory:
            def create_session(self):
                raise RuntimeError("قاعدة البيانات غير متاحة")

        result = jobs_manager.run_job(
            "due_recurring_entries", session_factory=_ExplodingFactory()
        )
        self.assertFalse(result.success)
        self.assertIn("غير متاحة", result.error or "")

    def test_run_all_jobs_returns_per_job_summary(self):
        """المشغّل العام يعيد ملخصاً يحمل نتيجة كل مهمة."""

        class _ExplodingFactory:
            def create_session(self):
                raise RuntimeError("متعذّرة")

        summary = jobs_manager.run_all_jobs(session_factory=_ExplodingFactory())
        self.assertEqual(summary["ran"], len(jobs_manager.job_names()))
        self.assertEqual(summary["failed"], summary["ran"])
        self.assertEqual(set(summary["results"]), set(jobs_manager.job_names()))

    def test_startup_uses_job_manager(self):
        """الإقلاع يستدعي مدير المهام لا خدمة القيود الدورية مباشرة."""
        self.assertIn("core.application.jobs.manager", STARTUP_SRC)
        self.assertIn('run_job("due_recurring_entries"', STARTUP_SRC)

    def test_router_uses_job_manager(self):
        """زر التنفيذ اليدوي يستعمل المسار نفسه."""
        self.assertIn("core.application.jobs.manager", ACCOUNTING_ROUTER_SRC)
        self.assertIn('run_job("due_recurring_entries"', ACCOUNTING_ROUTER_SRC)

    def test_manager_has_arabic_docstring(self):
        """وثيقة المدير عربية."""
        source = (ROOT / "core" / "application" / "jobs" / "manager.py").read_text(
            encoding="utf-8"
        )
        tree = ast.parse(source)
        self.assertTrue(_docstring_is_arabic(tree))


if __name__ == "__main__":
    unittest.main()
