# tests/test_p2_hardening_contract.py
"""عقد دفعة P2 — أربعة تحسينات متانة صغيرة (بلا تغيير في عقد أي واجهة).

**ما يُثبَّت هنا:**

1. **G4 — تراجع صريح عند فشل ``commit``:** في
   ``core/domain/accounting/posting_engine.py`` كانت ``_post_internal`` تلتقط
   استثناء ``self._uow.commit()`` وتُعيد ``PostingResult(success=False)``
   **بلا** ``rollback``. الجلسة تبقى في معاملة فاشلة (aborted) فتُفسد كل طلب
   لاحق يعيد استخدامها. الآن يُستدعى ``self._uow.rollback()`` صراحةً قبل
   إعادة الفشل. الاختبار يعمل على المحرّك الحقيقي بــ UoW مزيّف.
2. **حراسة تاريخ إقفال السنة:** ``close_fiscal_year`` في
   ``api_routers/settings.py`` ترفض (422) إقفال سنة مالية لم ينتهِ تاريخ
   نهايتها بعد — كان الإقفال المبكر يُرحّل قيد إقفال بتاريخ مستقبلي.
   الحراسة في مسار الإقفال وحده، لا في مسار المعاينة
   (``get_fiscal_year_closing_summary``).
3. **تحذير تكرار اسم المنتج (بلا رفض):** ``api_routers/imports.py`` تُنشئ
   منتجاً ثانياً بكود مولَّد حين يُستورد اسم منتج قائم بلا عمود كود، بلا أي
   إشعار. الآن تُضاف رسالة تحذير عربية إلى ``warnings`` في نتيجة الصف نفسه،
   ويبقى HTTP 200 و``ok: True`` وسائر مفاتيح الردّ كما هي.
4. **مواءمة عقد ``_calculate_cogs``:** الاستدعاء في ``process_sale``
   يفحص ``success is not True`` (لا صدق القيمة) ويتوقف إن غاب
   ``cogs_amount`` — فلا ``KeyError`` ولا تحويل فشل إلى نجاح، والعقد موثَّق
   في docstring الدالة.

**لماذا تحليل مصدري جزئياً؟** ``api_routers.settings`` و``api_routers.imports``
يستوردان ``api_routers.shared`` الذي يُقلع قاعدة البيانات عند الاستيراد؛ لذلك
تُقرأ أشجارهما النحوية فقط. أما ``core.domain.accounting`` و
``core.domain.inventory`` فمجالات نقية تُستورد مباشرةً (الاختبار الحقيقي لـ G4
يعمل على المحرّك نفسه بلا قاعدة بيانات).

لا يلمس هذا الملف ``data/`` ولا أي قاعدة بيانات ولا أي خدمة شبكية.
"""

from __future__ import annotations

import ast
import pathlib
import unittest
from decimal import Decimal

from core.domain.accounting.entities import JournalEntry, JournalLine
from core.domain.accounting.posting_engine import PostingEngine
from core.domain.accounting.validators import PostingValidator
from core.domain.accounting.value_objects import AccountCode, Money

ROOT = pathlib.Path(__file__).resolve().parents[1]
POSTING_ENGINE_PATH = ROOT / "core" / "domain" / "accounting" / "posting_engine.py"
SETTINGS_PATH = ROOT / "api_routers" / "settings.py"
IMPORTS_PATH = ROOT / "api_routers" / "imports.py"
INTEGRATION_PATH = ROOT / "core" / "domain" / "inventory" / "integration.py"

POSTING_SRC = POSTING_ENGINE_PATH.read_text(encoding="utf-8")
POSTING_TREE = ast.parse(POSTING_SRC, filename=str(POSTING_ENGINE_PATH))
SETTINGS_SRC = SETTINGS_PATH.read_text(encoding="utf-8")
SETTINGS_TREE = ast.parse(SETTINGS_SRC, filename=str(SETTINGS_PATH))
IMPORTS_SRC = IMPORTS_PATH.read_text(encoding="utf-8")
IMPORTS_TREE = ast.parse(IMPORTS_SRC, filename=str(IMPORTS_PATH))
INTEGRATION_SRC = INTEGRATION_PATH.read_text(encoding="utf-8")
INTEGRATION_TREE = ast.parse(INTEGRATION_SRC, filename=str(INTEGRATION_PATH))

_FUNCS = (ast.FunctionDef, ast.AsyncFunctionDef)


# =============================================================================
# أدوات مساعدة (تحليل نصّي/AST — بلا استيراد الوحدات التطبيقية)
# =============================================================================


def _node(name: str, tree: ast.Module, kinds=_FUNCS):
    for node in ast.walk(tree):
        if isinstance(node, kinds) and node.name == name:
            return node
    raise AssertionError(f"العقدة {name} غير موجودة")


def _source_of(node: ast.AST, source: str) -> str:
    segment = ast.get_source_segment(source, node)
    if segment is None:
        raise AssertionError("تعذّر استخراج النص المصدري للعقدة")
    return segment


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


def _guarded_handlers(node: ast.AST, call_attr: str) -> list:
    """مقابض ``except`` لكتل ``try`` التي تستدعي ``call_attr`` داخل جسمها."""
    out = []
    for sub in ast.walk(node):
        if not isinstance(sub, ast.Try):
            continue
        calls_in_body = any(_calls(stmt, call_attr) for stmt in sub.body)
        if calls_in_body:
            out.extend(sub.handlers)
    return out


# =============================================================================
# 1. G4 — تراجع صريح بعد فشل commit (اختبار سلوكي على المحرّك الحقيقي)
# =============================================================================


class _FakeSession:
    """جلسة مزيّفة: UoW الحقيقي يحتاج ``is_active`` فقط عند الخروج."""

    is_active = False


class _FakeUoW:
    """UoW مزيّف يسجّل نداءاته ويفشل عند ``commit``.

    بعد فشل الـ commit تبقى ``is_active = False`` كي لا يُعيد ``__exit__``
    الـ commit من تلقاء نفسه (كما تفعل جلسة SQLAlchemy بعد الفشل)؛ وبذلك
    يكون أي ``rollback`` مسجَّل ناتجاً عن الشيفرة الجديدة لا عن UoW.
    """

    def __init__(self) -> None:
        self.calls: list[str] = []
        self._session = _FakeSession()

    def __enter__(self):
        self.calls.append("enter")
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        self.calls.append("exit")
        if exc_type is not None:
            self.rollback()
        return False

    def commit(self):
        self.calls.append("commit")
        raise RuntimeError("simulated commit failure")

    def rollback(self):
        self.calls.append("rollback")


class PostingEngineRollbackOnCommitFailureTest(unittest.TestCase):
    """G4: فشل ``commit`` يجب أن يُتبَع بتراجع صريح لا بجلسة معلَّقة."""

    @classmethod
    def setUpClass(cls) -> None:
        # ضمان عدم تسرّب حالة مدقّق مُهيّأ من اختبارات أخرى (لا مستودعات ⇒ لا فحص
        # حسابات ولا فترة، فيُقبل القيد المتوازن حتى نصل إلى الـ commit الفاشل).
        PostingValidator.configure(
            account_repo=None,
            period_repo=None,
            fiscal_service=None,
            center_repo=None,
            tax_repo=None,
        )

    def _entry(self) -> JournalEntry:
        return JournalEntry(
            description="قيد متوازن — اختبار تراجع فشل الـ commit (G4)",
            lines=[
                JournalLine(
                    account_code=AccountCode("1100"),
                    debit=Money(Decimal("10"), "USD"),
                    credit=Money(Decimal("0"), "USD"),
                ),
                JournalLine(
                    account_code=AccountCode("3100"),
                    debit=Money(Decimal("0"), "USD"),
                    credit=Money(Decimal("10"), "USD"),
                ),
            ],
        )

    def test_commit_failure_returns_failed_result(self) -> None:
        uow = _FakeUoW()
        engine = PostingEngine(uow=uow)
        result = engine.post(self._entry(), "tester", skip_save=True)

        self.assertFalse(result.success, "فشل الـ commit يجب أن يُنتج نتيجة فاشلة")
        self.assertIn("Commit failed", result.message or "",
                      "الرسالة يجب أن تُبلّغ المستخدم بفشل الـ commit")

    def test_rollback_is_called_after_failed_commit(self) -> None:
        uow = _FakeUoW()
        engine = PostingEngine(uow=uow)
        engine.post(self._entry(), "tester", skip_save=True)

        self.assertIn("commit", uow.calls, "المحرّك يجب أن يحاول الـ commit")
        commits = [i for i, call in enumerate(uow.calls) if call == "commit"]
        rollbacks = [i for i, call in enumerate(uow.calls) if call == "rollback"]
        self.assertTrue(rollbacks,
                        "G4: فشل الـ commit بلا rollback يترك الجلسة في معاملة "
                        "فاشلة تُفسد كل طلب لاحق يعيد استخدامها")
        self.assertLess(min(commits), min(rollbacks),
                        "التراجع يجب أن يأتي بعد فشل الـ commit")

    def test_failed_posting_does_not_mark_entry_posted_twice(self) -> None:
        """القيد يُعلَّم مرحَّلاً قبل الـ commit؛ إعادة محاولة عليه تُرفض."""
        uow = _FakeUoW()
        engine = PostingEngine(uow=uow)
        entry = self._entry()
        engine.post(entry, "tester", skip_save=True)

        second = engine.post(entry, "tester", skip_save=True)
        self.assertFalse(second.success, "لا يجوز ترحيل القيد نفسه مرتين")
        self.assertEqual(uow.calls.count("commit"), 1,
                         "المحاولة الثانية تُرفض قبل الـ commit")


class PostingEngineRollbackSourceTest(unittest.TestCase):
    """حراسة بنيوية: الـ rollback صريح داخل مقبض فشل الـ commit."""

    def setUp(self) -> None:
        self.internal = _node("_post_internal", POSTING_TREE)
        self.text = _source_of(self.internal, POSTING_SRC)

    def test_commit_is_guarded_by_try_except(self) -> None:
        handlers = _guarded_handlers(self.internal, "commit")
        self.assertTrue(handlers,
                        "يجب أن يكون self._uow.commit() داخل try/except")

    def test_rollback_inside_the_except_body(self) -> None:
        handlers = _guarded_handlers(self.internal, "commit")
        self.assertTrue(handlers,
                        "لم يُعثر على try/except حول نداء الـ commit")
        rollback_in_handler = any(_calls(handler, "rollback") for handler in handlers)
        self.assertTrue(rollback_in_handler,
                        "G4: جسم except حول الـ commit يجب أن يستدعي rollback صراحةً")

    def test_failure_message_is_explicit(self) -> None:
        self.assertIn("Commit failed", self.text,
                      "فشل الـ commit يُبلَّغ برسالة صريحة لا برسالة عامة")


# =============================================================================
# 2. حراسة تاريخ إقفال السنة المالية
# =============================================================================


class FiscalYearClosingDateGuardTest(unittest.TestCase):
    """لا تُقفل سنة مالية قبل انتهاء تاريخ نهايتها (422)."""

    def setUp(self) -> None:
        self.route = _node("close_fiscal_year", SETTINGS_TREE)
        self.route_text = _source_of(self.route, SETTINGS_SRC)

    def test_guard_exists_in_closing_route(self) -> None:
        self.assertIn("year_end > today", self.route_text,
                      "الحراسة يجب أن تمنع إقفال سنة لم ينتهِ تاريخ نهايتها")
        self.assertIn("HTTP_422_UNPROCESSABLE_ENTITY", self.route_text,
                      "الإقفال المبكر ⇒ 422 لا 500")

    def test_guard_uses_year_end_not_start(self) -> None:
        self.assertNotIn("year_start > today", self.route_text,
                         "المقارنة تكون بتاريخ النهاية لا البداية")

    def test_guard_message_names_the_blocked_year(self) -> None:
        self.assertIn("قبل انتهاء تاريخ نهايتها", self.route_text,
                      "الرسالة يجب أن تشرح سبب الرفض للمستخدم")
        self.assertIn("year_end.isoformat()", self.route_text,
                      "الرسالة تحمل تاريخ النهاية المانع")

    def test_guard_precedes_the_posting_work(self) -> None:
        text = self.route_text.replace("\r\n", "\n")
        guard = text.find("year_end > today")
        empty = text.find("if not lines:")
        self.assertNotEqual(empty, -1, "فحص «لا توجد بيانات» مفقود")
        self.assertLess(guard, empty,
                        "الرفض يجب أن يسبق بناء القيد وترحيله")

    def test_preview_route_has_no_guard(self) -> None:
        summary_text = _source_of(
            _node("get_fiscal_year_closing_summary", SETTINGS_TREE), SETTINGS_SRC
        )
        self.assertNotIn("year_end > today", summary_text,
                         "المعاينة تُقرأ دائماً؛ الحراسة على الإقفال وحده")


# =============================================================================
# 3. تحذير تكرار اسم المنتج في الاستيراد (تحذير لا رفض)
# =============================================================================


class DuplicateProductNameWarningTest(unittest.TestCase):
    """اسم منتج قائم بلا كود صريح ⇒ تحذير في نتيجة الصف، والصف ينجح."""

    def setUp(self) -> None:
        self.import_entity = _node("import_entity", IMPORTS_TREE)
        self.entity_text = _source_of(self.import_entity, IMPORTS_SRC)
        self.create_product = _node("_create_product", IMPORTS_TREE)
        self.create_text = _source_of(self.create_product, IMPORTS_SRC)

    def test_warning_channel_is_defined(self) -> None:
        self.assertIn("_ROW_WARNINGS", IMPORTS_SRC,
                      "قناة تحذيرات الصف يجب أن تكون معرّفة على مستوى الوحدة")
        assigned = [
            node for node in ast.walk(IMPORTS_TREE)
            if isinstance(node, ast.AnnAssign)
            and isinstance(node.target, ast.Name)
            and node.target.id == "_ROW_WARNINGS"
        ] or [
            node for node in ast.walk(IMPORTS_TREE)
            if isinstance(node, ast.Assign)
            and any(isinstance(t, ast.Name) and t.id == "_ROW_WARNINGS"
                    for t in node.targets)
        ]
        self.assertTrue(assigned, "_ROW_WARNINGS يجب أن تُهيَّأ كقائمة")

    def test_duplicate_lookup_exists_and_is_failure_safe(self) -> None:
        lookup = _node("_existing_product_by_name", IMPORTS_TREE)
        text = _source_of(lookup, IMPORTS_SRC)
        self.assertIn("try:", text,
                      "فشل القراءة لا يجوز أن يُسقط صف استيراد كان ينجح سابقاً")
        self.assertIn("return None", text, "الفشل يعيد None فيتخطّى التحذير")

    def test_warning_only_when_code_is_not_explicit(self) -> None:
        self.assertIn("explicit_code", self.create_text,
                      "التحذير مشروط بغياب الكود الصريح")
        self.assertIn("if not explicit_code:", self.create_text)
        self.assertIn("_ROW_WARNINGS.append(", self.create_text,
                      "التحذير يُكتب في قناة الصف")

    def test_row_still_succeeds_with_warning(self) -> None:
        self.assertIn('"ok": True', self.entity_text,
                      "التحذير لا يرفض الصف: العقد السابق يبقى كما هو")
        self.assertIn('row_result["warnings"]', self.entity_text,
                      "التحذير يُرفق بنتيجة الصف نفسه")
        self.assertIn("if warnings:", self.entity_text,
                      "المفتاح يُضاف فقط عند وجود تحذير (لا ضجيج في الرد)")

    def test_warning_channel_is_cleared_per_row(self) -> None:
        self.assertIn("_ROW_WARNINGS.clear()", self.entity_text,
                      "لا يجوز تسرّب تحذير صف إلى الصف التالي")

    def test_response_contract_unchanged(self) -> None:
        for key in ('"entity"', '"total"', '"success"', '"failed"',
                    '"durationMs"', '"results"'):
            self.assertIn(key, self.entity_text,
                          f"مفتاح الرد {key} يجب أن يبقى كما هو")


# =============================================================================
# 4. مواءمة عقد _calculate_cogs
# =============================================================================


class CogsContractAlignmentTest(unittest.TestCase):
    """الاستدعاء يفحص ``success is not True`` ويحمي ``cogs_amount``."""

    def setUp(self) -> None:
        self.stock_out = _node("process_sale", INTEGRATION_TREE)
        self.stock_out_text = _source_of(self.stock_out, INTEGRATION_SRC)
        self.cogs = _node("_calculate_cogs", INTEGRATION_TREE)
        self.cogs_text = _source_of(self.cogs, INTEGRATION_SRC)

    def test_success_checked_by_identity(self) -> None:
        self.assertIn("is not True", self.stock_out_text,
                      "أي قيمة ليست True صريحة تُعدّ فشلاً")

    def test_missing_cogs_amount_is_treated_as_failure(self) -> None:
        self.assertIn("cogs_amount", self.stock_out_text)
        self.assertIn("cogs_amount missing", self.stock_out_text,
                      "غياب المبلغ يُفشل العملية برسالة صريحة لا بـ KeyError")

    def test_no_default_silent_success(self) -> None:
        self.assertNotIn("get('success', False)", self.stock_out_text,
                         "القيمة الافتراضية الصامتة أُزيلت لصالح الفحص بالهوية")

    def test_result_contract_is_documented(self) -> None:
        self.assertIn("عقد النتيجة", self.cogs_text,
                      "عقد النتيجة موثَّق في docstring الدالة")
        self.assertIn('"success": True', self.cogs_text,
                      "مسار النجاح يحمل success: True")
        self.assertIn('"cogs_amount"', self.cogs_text,
                      "مسار النجاح يحمل cogs_amount")


if __name__ == "__main__":
    unittest.main()
