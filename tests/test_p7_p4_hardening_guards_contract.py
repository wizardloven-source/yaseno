# tests/test_p7_p4_hardening_guards_contract.py
"""عقد دفعة P7 — حراسة نتائج مراجعة P4 وتوافق SQLAlchemy 2.x.

**ما يُثبَّت هنا:**

1. **استيراد ``StaleDataError`` من مكانه الصحيح:** في SQLAlchemy 2.x يسكن
   ``StaleDataError`` في ``sqlalchemy.orm.exc`` وحُذف من ``sqlalchemy.exc``.
   المُستودع ``journal_entry_repository`` كان يستورده من ``sqlalchemy.exc``
   فكان تحميل الوحدة يفشل كلياً على 2.x (كل مسار قيود اليومية يسقط).
   الاختبار يتحقق من الاستيراد الصحيح **ويستورد الوحدة فعلاً**.
2. **ذرّية الإقفال/إعادة الفتح على مسار ناقل الأوامر:** مسارا
   ``api_routers/settings.py`` كانا يربطان الخدمة بالمعاملة
   (``bind_transaction``)، أما معالجَا ناقل الأوامر ``ClosePeriodHandler``
   و``OpenPeriodHandler`` فلم يكونا يربطانها، فتعود ``_own_commit()`` صحيحة
   ويُرحَّل كل قيد إقفال بـ ``commit`` مستقل — إقفال غير ذرّي. الاختبار يفرض
   أن يربط المعالجان الخدمة داخل نطاق المعاملة وقبل النداء.
3. **القيود الدورية بعد تهيئة السنة المالية:** كانت تُنفَّذ قبل
   ``_initialize_fiscal_service`` الذي يُنشئ السنة المالية تلقائياً، فتُرحَّل
   قيود دورية قبل وجود سنة/فترة نشطة. الاختبار يقارن موضعي النداء في نص
   ``Bootstrap.init`` ويفرض الترتيب: الأمان ← السنة المالية ← القيود الدورية.
4. **سلامة مدير المهام الخلفية:** يُجمِّع الأخطاء ولا يرفعها، ويُرجع الصفوف
   (rollback) في حال الفشل، وتظل استدعاءات الإقلاع محروسة بـ ``try/except``
   فلا يُسقط فشل مهمة واحدة إقلاع الخادم.

**لماذا تحليل مصدري/AST؟** ``core.application.jobs.manager`` و
``core.infrastructure...journal_entry_repository`` يُستوردان فعلاً (لا قاعدة
بيانات ولا شبكة عند الاستيراد)، أما المعالجات و``startup.py`` فيُقرآن نصّاً
ويُحلَّلان نحويّاً لأن استيرادهما يجرّ الحاوية والإقلاع.

لا يلمس هذا الملف ``data/`` ولا أي قاعدة بيانات ولا أي خدمة شبكية.
"""

from __future__ import annotations

import ast
import pathlib
import unittest

from core.application.jobs import manager as jobs_manager

ROOT = pathlib.Path(__file__).resolve().parents[1]

JOURNAL_REPO_PATH = (
    ROOT / "core" / "infrastructure" / "db" / "postgres" / "journal_entry_repository.py"
)
HANDLERS_PATH = ROOT / "core" / "application" / "accounting" / "handlers.py"
SERVICES_PATH = ROOT / "core" / "domain" / "accounting" / "services.py"
STARTUP_PATH = ROOT / "core" / "bootstrap" / "startup.py"
MANAGER_PATH = ROOT / "core" / "application" / "jobs" / "manager.py"

JOURNAL_REPO_SRC = JOURNAL_REPO_PATH.read_text(encoding="utf-8")
HANDLERS_SRC = HANDLERS_PATH.read_text(encoding="utf-8")
SERVICES_SRC = SERVICES_PATH.read_text(encoding="utf-8")
STARTUP_SRC = STARTUP_PATH.read_text(encoding="utf-8")
MANAGER_SRC = MANAGER_PATH.read_text(encoding="utf-8")

JOURNAL_REPO_TREE = ast.parse(JOURNAL_REPO_SRC, filename=str(JOURNAL_REPO_PATH))
HANDLERS_TREE = ast.parse(HANDLERS_SRC, filename=str(HANDLERS_PATH))
SERVICES_TREE = ast.parse(SERVICES_SRC, filename=str(SERVICES_PATH))
STARTUP_TREE = ast.parse(STARTUP_SRC, filename=str(STARTUP_PATH))
MANAGER_TREE = ast.parse(MANAGER_SRC, filename=str(MANAGER_PATH))

_FUNCS = (ast.FunctionDef, ast.AsyncFunctionDef)


# =============================================================================
# أدوات مساعدة (تحليل نحوي — بلا استيراد وحدات مسارات API ولا قاعدة بيانات)
# =============================================================================


def _method(name: str, class_name: str, tree: ast.Module):
    """البحث عن تابع داخل صنف بعينه (الاسم يتكرر بين الأصناف)."""
    for node in ast.walk(tree):
        if isinstance(node, ast.ClassDef) and node.name == class_name:
            for sub in node.body:
                if isinstance(sub, _FUNCS) and sub.name == name:
                    return sub
    raise AssertionError(f"التابع {class_name}.{name} غير موجود")


def _function(name: str, tree: ast.Module):
    """البحث عن دالة عامة بالاسم."""
    for node in ast.walk(tree):
        if isinstance(node, _FUNCS) and node.name == name:
            return node
    raise AssertionError(f"الدالة {name} غير موجودة")


def _calls(node: ast.AST, attr: str) -> list:
    """كل نداء بالاسم ``attr`` (``x.attr(...)`` أو ``attr(...)``) داخل العقدة."""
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


def _call_lines(node: ast.AST, attr: str) -> list:
    """أرقام أسطر نداءات ``attr`` داخل العقدة (للمقارنة الترتيبية)."""
    return sorted(call.lineno for call in _calls(node, attr))


def _imports_from(tree: ast.Module, module: str) -> list:
    """كل الأسماء المستوردة من الوحدة ``module``."""
    names = []
    for node in ast.walk(tree):
        if isinstance(node, ast.ImportFrom) and node.module == module:
            names.extend(alias.name for alias in node.names)
    return names


# =============================================================================
# 1. توافق SQLAlchemy 2.x — موضع StaleDataError
# =============================================================================


class StaleDataErrorImportContract(unittest.TestCase):
    """استيراد StaleDataError من مكانه الصحيح في SQLAlchemy 2.x."""

    def test_imported_from_orm_exc(self):
        """الاستيراد من ``sqlalchemy.orm.exc`` (موضعه في 2.x)."""
        self.assertIn(
            "StaleDataError",
            _imports_from(JOURNAL_REPO_TREE, "sqlalchemy.orm.exc"),
            "StaleDataError يجب أن يُستورد من sqlalchemy.orm.exc",
        )

    def test_not_imported_from_sqlalchemy_exc(self):
        """لا استيراد من ``sqlalchemy.exc`` (حُذف منها في 2.x)."""
        self.assertNotIn(
            "StaleDataError",
            _imports_from(JOURNAL_REPO_TREE, "sqlalchemy.exc"),
            "sqlalchemy.exc لم يعد يحمل StaleDataError في 2.x",
        )

    def test_no_legacy_import_text(self):
        """النص الخام خالٍ من الاستيراد القديم."""
        self.assertNotIn("from sqlalchemy.exc import StaleDataError", JOURNAL_REPO_SRC)

    def test_module_actually_imports(self):
        """استيراد الوحدة ينجح فعلاً (كان يفشل بـ ImportError على 2.x)."""
        import core.infrastructure.db.postgres.journal_entry_repository as mod

        self.assertTrue(
            hasattr(mod, "StaleDataError"),
            "الوحدة يجب أن تعرّف StaleDataError بعد الاستيراد",
        )

    def test_stale_data_error_is_the_orm_class(self):
        """الصنف المستورد هو صنف SQLAlchemy نفسه لا نسخة بديلة."""
        from sqlalchemy.orm.exc import StaleDataError as genuine

        import core.infrastructure.db.postgres.journal_entry_repository as mod

        self.assertIs(mod.StaleDataError, genuine)


# =============================================================================
# 2. ذرّية الإقفال على مسار ناقل الأوامر
# =============================================================================


class ClosingHandlerBindingContract(unittest.TestCase):
    """معالجَا الإقفال/الفتح يربطان خدمة الإقفال بمعاملة الطلب."""

    CLASSES = (
        ("ClosePeriodHandler", "close_period"),
        ("OpenPeriodHandler", "reopen_period"),
    )

    def test_handlers_bind_transaction(self):
        """كل معالج ينادي ``bind_transaction``."""
        for class_name, service_method in self.CLASSES:
            with self.subTest(handler=class_name):
                func = _method("handle", class_name, HANDLERS_TREE)
                self.assertTrue(
                    _calls(func, "bind_transaction"),
                    f"{class_name}.handle يجب أن يربط الخدمة بالمعاملة",
                )
                self.assertTrue(
                    _calls(func, service_method),
                    f"{class_name}.handle يجب أن ينادي {service_method}",
                )

    def test_binding_precedes_the_service_call(self):
        """الربط يسبق نداء الإقفال/الفتح (لو تأخّر لكان الربط بلا أثر)."""
        for class_name, service_method in self.CLASSES:
            with self.subTest(handler=class_name):
                func = _method("handle", class_name, HANDLERS_TREE)
                bind_line = _call_lines(func, "bind_transaction")[0]
                service_line = _call_lines(func, service_method)[0]
                self.assertLess(
                    bind_line,
                    service_line,
                    f"{class_name}: bind_transaction يجب أن يسبق {service_method}",
                )

    def test_binding_uses_the_handler_uow(self):
        """الربط يُمرَّر إليه ``self._uow`` — لا كائن آخر."""
        for class_name, _ in self.CLASSES:
            with self.subTest(handler=class_name):
                func = _method("handle", class_name, HANDLERS_TREE)
                call = _calls(func, "bind_transaction")[0]
                self.assertTrue(call.args, "bind_transaction يجب أن تستقبل معاملة")
                argument = call.args[0]
                self.assertIsInstance(argument, ast.Attribute)
                self.assertEqual(argument.attr, "_uow")

    def test_service_exposes_bind_and_own_commit(self):
        """الخدمة تُعرِّف الربط وتُعيد ``_own_commit`` للربط."""
        bind = _method("bind_transaction", "ClosingService", SERVICES_TREE)
        own = _method("_own_commit", "ClosingService", SERVICES_TREE)
        self.assertTrue(bind.args.args, "bind_transaction يجب أن تستقبل uow")
        self.assertTrue(own.args.args, "_own_commit يجب أن تكون تابعاً للصنف")

    def test_own_commit_reads_the_bound_uow(self):
        """``_own_commit`` تُعيد ``self._uow is None`` — أي الربط يُلغي الـ commit الذاتي."""
        own = _method("_own_commit", "ClosingService", SERVICES_TREE)
        source = ast.unparse(own)
        self.assertIn("self._uow is None", source)


# =============================================================================
# 3. ترتيب الإقلاع — القيود الدورية بعد تهيئة السنة المالية
# =============================================================================


class StartupOrderContract(unittest.TestCase):
    """الإقلاع يهيّئ السنة المالية قبل تنفيذ القيود الدورية المستحقة."""

    def test_recurring_runs_after_fiscal_init(self):
        """موضع نداء القيود الدورية بعد نداء تهيئة خدمة السنة المالية."""
        init = _method("initialize", "Bootstrap", STARTUP_TREE)
        fiscal_lines = _call_lines(init, "_initialize_fiscal_service")
        recurring_lines = _call_lines(init, "_run_due_recurring_entries")
        self.assertTrue(fiscal_lines, "الإقلاع يهيّئ خدمة السنة المالية")
        self.assertTrue(recurring_lines, "الإقلاع ينفّذ القيود الدورية المستحقة")
        self.assertLess(
            fiscal_lines[0],
            recurring_lines[0],
            "القيود الدورية تُرحَّل قبل تهيئة السنة المالية — ترتيب خاطئ",
        )

    def test_recurring_runs_after_security_init(self):
        """الأمان يُهيّأ قبل القيود الدورية أيضاً."""
        init = _method("initialize", "Bootstrap", STARTUP_TREE)
        security_lines = _call_lines(init, "_initialize_security")
        recurring_lines = _call_lines(init, "_run_due_recurring_entries")
        self.assertTrue(security_lines, "الإقلاع يهيّئ الأمان")
        self.assertLess(security_lines[0], recurring_lines[0])

    def test_recurring_runs_before_seeding(self):
        """القيود الدورية تسبق زرع البيانات الافتراضية."""
        init = _method("initialize", "Bootstrap", STARTUP_TREE)
        recurring_lines = _call_lines(init, "_run_due_recurring_entries")
        seed_lines = _call_lines(init, "seed_default_data")
        self.assertTrue(seed_lines, "الإقلاع يزرع البيانات الافتراضية")
        self.assertLess(recurring_lines[0], seed_lines[0])

    def test_recurring_is_called_exactly_once(self):
        """نداء واحد لا أكثر (لا تكرار للقيود الدورية في الإقلاع)."""
        init = _method("initialize", "Bootstrap", STARTUP_TREE)
        self.assertEqual(len(_call_lines(init, "_run_due_recurring_entries")), 1)

    def test_startup_call_is_guarded_by_try(self):
        """فشل القيود الدورية لا يُسقط الإقلاع (محروس بـ try/except)."""
        func = _method("_run_due_recurring_entries", "Bootstrap", STARTUP_TREE)
        handlers = [node for node in ast.walk(func) if isinstance(node, ast.ExceptHandler)]
        self.assertTrue(handlers, "نداء القيود الدورية يجب أن يكون داخل try/except")


# =============================================================================
# 4. سلامة مدير المهام الخلفية
# =============================================================================


class JobRunnerSafetyContract(unittest.TestCase):
    """المشغّل يجمع الأخطاء، يُرجع الصفوف، ولا يرفع استثناءً للخارج."""

    def test_run_job_has_try_except(self):
        """``run_job`` يلتقط الاستثناءات."""
        func = _function("run_job", MANAGER_TREE)
        handlers = [node for node in ast.walk(func) if isinstance(node, ast.ExceptHandler)]
        self.assertTrue(handlers, "run_job يجب أن يلتقط الاستثناءات")

    def test_run_job_rolls_back_on_failure(self):
        """التراجع يُنفَّذ عند الفشل."""
        func = _function("run_job", MANAGER_TREE)
        self.assertTrue(_calls(func, "rollback"), "run_job يجب أن يتراجع عند الفشل")

    def test_run_job_closes_session_in_finally(self):
        """الجلسة تُغلق في ``finally`` لا في المسار الناجح وحده."""
        func = _function("run_job", MANAGER_TREE)
        for node in ast.walk(func):
            if isinstance(node, ast.Try) and node.finalbody:
                body = ast.unparse(ast.Module(body=node.finalbody, type_ignores=[]))
                if "close" in body:
                    return
        self.fail("run_job يجب أن يُغلق الجلسة في finally")

    def test_unknown_job_does_not_raise(self):
        """المهمة المجهولة تُعيد نتيجة فاشلة لا استثناءً."""
        result = jobs_manager.run_job("no_such_job_at_all", session_factory=None)
        self.assertFalse(result.success)
        self.assertTrue(result.error)

    def test_runner_failure_is_captured(self):
        """انهيار المصنع يُلتقط في النتيجة."""

        class _BrokenFactory:
            def create_session(self):
                raise RuntimeError("المصنع معطّل")

        result = jobs_manager.run_job(
            "due_recurring_entries", session_factory=_BrokenFactory()
        )
        self.assertFalse(result.success)
        self.assertIn("معطّل", result.error or "")

    def test_run_all_jobs_never_raises(self):
        """المشغّل العام يُلخّص الفشل ولا يُسقط العملية."""

        class _BrokenFactory:
            def create_session(self):
                raise RuntimeError("لا اتصال")

        summary = jobs_manager.run_all_jobs(session_factory=_BrokenFactory())
        self.assertEqual(summary["ran"], len(jobs_manager.job_names()))
        self.assertEqual(summary["failed"], summary["ran"])

    def test_manager_docstring_is_arabic(self):
        """وثيقة المدير عربية (قاعدة المشروع)."""
        doc = ast.get_docstring(MANAGER_TREE) or ""
        self.assertTrue(any("\u0600" <= ch <= "\u06ff" for ch in doc))


if __name__ == "__main__":  # pragma: no cover
    unittest.main()
