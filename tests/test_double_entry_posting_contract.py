"""اختبارات عقد القيد المزدوج وقفل الفترات (بدون قاعدة بيانات).

تعمل هذه الاختبارات على مستوى المجال فقط:

* لا تلمس ``data/`` ولا أي قاعدة بيانات ولا أي خدمة شبكية.
* لا تستورد ``core.bootstrap`` ولا ``api_routers`` وقت التشغيل (تهيئة ثقيلة/جانبية)؛
  ما يخصّ المسارات التطبيقية يُفحص بتحليل شجرة AST من المصدر.

ما تحرسه:

1. التوازن الصارم: مجموع المدين == مجموع الدائن بلا سماحية.
2. منع تعديل القيد المرحَّل ومنع ترحيله مرتين.
3. اعتماد العكس: قيد عكسي متوازن يُلغي أثر الأصل، ولا يُعكس مرتين.
4. ميزان مراجعة متوازن بعد دورة كاملة (ترحيل + عكس).
5. عدم إسقاط فشل الترحيل بصمت في مسارات ``m3_gl`` ومرتجع الفاتورة.
"""

from __future__ import annotations

import ast
import pathlib
import unittest
from datetime import datetime, timezone
from decimal import Decimal

from core.domain.accounting.entities import JournalEntry, JournalLine
from core.domain.accounting.exceptions import (
    AlreadyPostedError,
    AlreadyReversedError,
    CannotReverseUnpostedError,
    PostedEntryModificationError,
    UnbalancedEntryError,
)
from core.domain.accounting.posting_engine import PostingEngine
from core.domain.accounting.value_objects import AccountCode, Money

ROOT = pathlib.Path(__file__).resolve().parents[1]
M3_GL = ROOT / "core" / "application" / "m3_gl.py"
POSTING_ENGINE = ROOT / "core" / "domain" / "accounting" / "posting_engine.py"
RETURN_HANDLER = (
    ROOT / "core" / "application" / "handlers" / "invoicing" / "return_invoice_handler.py"
)
REPOSITORIES = ROOT / "core" / "infrastructure" / "db" / "postgres" / "repositories.py"
ACCOUNTING_HANDLERS = ROOT / "core" / "application" / "accounting" / "handlers.py"
ACCOUNTING_ROUTER = ROOT / "api_routers" / "accounting.py"
INVENTORY_INTEGRATION = ROOT / "core" / "domain" / "inventory" / "integration.py"
PAYMENTS_SERVICES = ROOT / "core" / "application" / "payments" / "services.py"
ALLOCATE_HANDLER = (
    ROOT / "core" / "application" / "handlers" / "payments" / "allocate_payment_handler.py"
)
POST_ALLOCATION_HANDLER = (
    ROOT / "core" / "application" / "handlers" / "centers" / "post_allocation_handler.py"
)
REVERSE_ALLOCATION_HANDLER = (
    ROOT / "core" / "application" / "handlers" / "payments" / "reverse_allocation_handler.py"
)
CENTERS_MODULE = ROOT / "core" / "bootstrap" / "modules" / "centers.py"
UPDATE_LINE_HANDLER = (
    ROOT / "core" / "application" / "handlers" / "invoicing" / "update_invoice_line_handler.py"
)
INVOICES_ROUTER = ROOT / "api_routers" / "invoices.py"

CASH = AccountCode("1010")
REVENUE = AccountCode("4010")


def _money(amount: str, currency: str = "USD") -> Money:
    return Money(Decimal(amount), currency)


def _line(account: AccountCode, debit: str = "0", credit: str = "0") -> JournalLine:
    return JournalLine(
        account_code=account,
        debit=_money(debit),
        credit=_money(credit),
    )


def _sale_entry(amount: str = "1000.00", currency: str = "USD") -> JournalEntry:
    return JournalEntry(
        description="بيع نقدي — اختبار عقد القيد المزدوج",
        lines=[
            JournalLine(
                account_code=CASH,
                debit=Money(Decimal(amount), currency),
                credit=Money.zero(currency),
            ),
            JournalLine(
                account_code=REVENUE,
                debit=Money.zero(currency),
                credit=Money(Decimal(amount), currency),
            ),
        ],
    )


def _currency_totals(entries) -> dict:
    """ميزان مراجعة يدوي: إجمالي المدين والدائن لكل عملة على حدة."""
    totals: dict = {}
    for entry in entries:
        for line in entry.lines:
            bucket = totals.setdefault(line.currency, {"debit": Decimal("0"), "credit": Decimal("0")})
            bucket["debit"] += line.debit.amount
            bucket["credit"] += line.credit.amount
    return totals


class DoubleEntryContractTest(unittest.TestCase):
    """دورة كاملة على مستوى الكيان: ترحيل، منع التعديل، عكس، ميزان مراجعة."""

    # ---------------------------------------------------------------- التوازن
    def test_balanced_entry_posts_and_marks_posted(self) -> None:
        entry = _sale_entry("1000.00")
        entry.post(posted_by="tester")

        self.assertTrue(entry.is_posted)
        self.assertIsNotNone(entry.posted_at)
        self.assertEqual(entry.total_debit, Decimal("1000.00"))
        self.assertEqual(entry.total_credit, Decimal("1000.00"))
        self.assertTrue(entry.is_balanced)

    def test_single_cent_imbalance_is_rejected(self) -> None:
        """فرق سنت واحد يجب أن يُرفض: لا سماحية 0.01."""
        entry = JournalEntry(
            description="قيد غير متوازن بفارق سنت",
            lines=[
                _line(CASH, debit="100.00"),
                _line(REVENUE, credit="99.99"),
            ],
        )
        self.assertFalse(entry.is_balanced)
        with self.assertRaises(UnbalancedEntryError):
            entry.post(posted_by="tester")
        self.assertFalse(entry.is_posted, "القيد غير المتوازن يجب ألا يُعلَّم مرحَّلاً")

    # ----------------------------------------------------- منع تعديل المرحَّل
    def test_posted_entry_cannot_be_modified(self) -> None:
        entry = _sale_entry()
        entry.post(posted_by="tester")
        snapshot = list(entry.lines)

        with self.assertRaises(PostedEntryModificationError):
            entry.add_line(_line(CASH, debit="1.00"))
        self.assertEqual(entry.lines, snapshot, "سطور القيد المرحَّل يجب ألا تتغير")

    def test_posting_twice_is_rejected(self) -> None:
        entry = _sale_entry()
        entry.post(posted_by="tester")
        with self.assertRaises(AlreadyPostedError):
            entry.post(posted_by="tester")

    # --------------------------------------------------------------- اعتماد العكس
    def test_reversal_is_balanced_and_mirrors_original(self) -> None:
        entry = _sale_entry("250.00")
        entry.post(posted_by="tester")

        reversal = entry.reverse("إلغاء البيع")

        self.assertEqual(reversal.reverses_entry_id, entry.id)
        self.assertEqual(entry.reversed_entry_id, reversal.id)
        self.assertTrue(reversal.is_balanced, "القيد العكسي يجب أن يكون متوازناً")
        self.assertEqual(reversal.total_debit, entry.total_debit)
        self.assertEqual(reversal.total_credit, entry.total_credit)

        # الطرف المدين في الأصل يصبح دائناً في العكس والعكس بالعكس
        by_account = {line.account_code.code: line for line in reversal.lines}
        self.assertEqual(by_account["1010"].credit.amount, Decimal("250.00"))
        self.assertEqual(by_account["1010"].debit.amount, Decimal("0"))
        self.assertEqual(by_account["4010"].debit.amount, Decimal("250.00"))
        self.assertEqual(by_account["4010"].credit.amount, Decimal("0"))

    def test_same_entry_cannot_be_reversed_twice(self) -> None:
        entry = _sale_entry()
        entry.post(posted_by="tester")
        entry.reverse("مرة أولى")
        with self.assertRaises(AlreadyReversedError):
            entry.reverse("مرة ثانية")

    def test_unposted_entry_cannot_be_reversed(self) -> None:
        entry = _sale_entry()
        with self.assertRaises(CannotReverseUnpostedError):
            entry.reverse("محاولة على مسودة")

    # ------------------------------------------------------------ ميزان المراجعة
    def test_trial_balance_after_full_cycle_is_balanced(self) -> None:
        sale = _sale_entry("1000.00")
        sale.post(posted_by="tester")

        reversal = sale.reverse("إلغاء كامل")
        reversal.post(posted_by="tester")

        totals = _currency_totals([sale, reversal])
        self.assertEqual(set(totals), {"USD"})
        self.assertEqual(totals["USD"]["debit"], totals["USD"]["credit"])
        self.assertEqual(totals["USD"]["debit"], Decimal("2000.00"))

        # بعد العكس: صافي أثر كل حساب = صفر
        net: dict = {}
        for entry in (sale, reversal):
            for line in entry.lines:
                key = line.account_code.code
                net[key] = net.get(key, Decimal("0")) + line.debit.amount - line.credit.amount
        self.assertEqual(net["1010"], Decimal("0"))
        self.assertEqual(net["4010"], Decimal("0"))

    def test_trial_balance_is_balanced_per_currency(self) -> None:
        usd = _sale_entry("300.00", "USD")
        usd.post(posted_by="tester")
        eur = _sale_entry("120.50", "EUR")
        eur.post(posted_by="tester")

        totals = _currency_totals([usd, eur])
        self.assertEqual(totals["USD"]["debit"], totals["USD"]["credit"])
        self.assertEqual(totals["EUR"]["debit"], totals["EUR"]["credit"])
        self.assertEqual(totals["EUR"]["debit"], Decimal("120.50"))


class PostingEngineContractTest(unittest.TestCase):
    """المحرّك هو المصدر الوحيد للحقيقة: يرفض الفارق ولو سنتاً، ولا يرفع استثناءً بل يُبلّغ."""

    @staticmethod
    def _imbalanced_entry() -> JournalEntry:
        return JournalEntry(
            description="قيد غير متوازن بفارق سنت",
            lines=[
                _line(CASH, debit="100.00"),
                _line(REVENUE, credit="99.99"),
            ],
        )

    def test_engine_validate_rejects_one_cent_imbalance(self) -> None:
        engine = PostingEngine()
        ok, errors = engine.validate(self._imbalanced_entry(), check_period=False)
        self.assertFalse(ok, "المحرّك يجب أن يرفض فارق السنت الواحد")
        self.assertTrue(
            any("unbalanced" in e for e in errors),
            f"سبب الرفض يجب أن يذكر عدم التوازن: {errors}",
        )

    def test_engine_post_reports_failure_without_raising(self) -> None:
        """⚠️ الفشل يُعاد ككائن، لا كاستثناء — لذا إهمال ``success`` = فقدان قيد بصمت."""
        engine = PostingEngine()
        result = engine.post(self._imbalanced_entry(), "tester", skip_save=True)
        self.assertFalse(result.success)
        self.assertTrue(result.has_errors)
        self.assertEqual(
            result.ledger_entries_created,
            0,
            "الترحيل الفاشل يجب ألا ينشئ أي سطر دفتر أستاذ",
        )

    def test_engine_accepts_balanced_entry(self) -> None:
        engine = PostingEngine()
        ok, errors = engine.validate(_sale_entry("1000.00"), check_period=False)
        self.assertTrue(ok, f"القيد المتوازن يجب أن يُقبل: {errors}")

    def test_engine_blocks_posting_into_closed_period(self) -> None:
        """قفل الفترات: فحص الفترة مُفعَّل في المسار العادي (لا ``force``)."""
        tree = _parse(POSTING_ENGINE)
        fn = _function(tree, "validate")
        self.assertTrue(
            any(
                isinstance(node, ast.Attribute) and node.attr == "is_closed"
                for node in ast.walk(fn)
            ),
            "validate يجب أن يفحص is_closed للفترة المالية",
        )
        self.assertTrue(
            any(
                isinstance(node, ast.Attribute)
                and node.attr == "validate_date_for_posting"
                for node in ast.walk(fn)
            ),
            "validate يجب أن يستشير خدمة الفترات المالية",
        )

    def test_engine_strict_balance_comparison_in_source(self) -> None:
        """مقارنة التوازن في المحرّك صارمة (``!=``) بلا سماحية."""
        tree = _parse(POSTING_ENGINE)
        fn = _function(tree, "validate")
        strict_compares = [
            node
            for node in ast.walk(fn)
            if isinstance(node, ast.Compare)
            and any(isinstance(op, ast.NotEq) for op in node.ops)
        ]
        self.assertTrue(
            strict_compares,
            "لا توجد مقارنة صارمة (!=) للتوازن داخل PostingEngine.validate",
        )


def _parse(path: pathlib.Path) -> ast.Module:
    return ast.parse(path.read_text(encoding="utf-8"), filename=str(path))


def _function(tree: ast.Module, name: str) -> ast.FunctionDef:
    for node in ast.walk(tree):
        if isinstance(node, ast.FunctionDef) and node.name == name:
            return node
    raise AssertionError(f"الدالة {name} غير موجودة")


def _strings(node: ast.AST) -> list[str]:
    return [
        sub.value
        for sub in ast.walk(node)
        if isinstance(sub, ast.Constant) and isinstance(sub.value, str)
    ]


def _mentions_success(node: ast.AST) -> bool:
    """هل يذكر تعبيرٌ ما علم ``success`` (سواء كسمة أو كاسم ثابت)؟"""
    for sub in ast.walk(node):
        if isinstance(sub, ast.Attribute) and sub.attr == "success":
            return True
        if isinstance(sub, ast.Constant) and sub.value == "success":
            return True
    return False


def _has_success_check(fn: ast.AST) -> bool:
    return any(
        isinstance(node, ast.If) and _mentions_success(node.test)
        for node in ast.walk(fn)
    )


class SilentPostingFailureContractTest(unittest.TestCase):
    """تحليل مصدري: لا يُسقَط فشل الترحيل بصمت في المسارات التطبيقية."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.m3_tree = _parse(M3_GL)
        cls.return_tree = _parse(RETURN_HANDLER)

    def test_post_journal_raises_when_posting_fails(self) -> None:
        fn = _function(self.m3_tree, "post_journal")
        self.assertTrue(
            _has_success_check(fn),
            "post_journal يجب أن يفحص نتيجة الترحيل (success)",
        )
        self.assertTrue(
            any(isinstance(node, ast.Raise) for node in ast.walk(fn)),
            "post_journal يجب أن يرفع استثناءً عند فشل الترحيل",
        )

    def test_post_journal_commits_only_after_success_check(self) -> None:
        fn = _function(self.m3_tree, "post_journal")
        check_lines = [
            node.lineno
            for node in ast.walk(fn)
            if isinstance(node, ast.If) and _mentions_success(node.test)
        ]
        commit_lines = [
            node.lineno
            for node in ast.walk(fn)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Attribute)
            and node.func.attr == "commit"
        ]
        self.assertTrue(check_lines, "لا يوجد فحص success في post_journal")
        self.assertTrue(commit_lines, "لا يوجد commit في post_journal")
        self.assertLess(
            min(check_lines),
            min(commit_lines),
            "فحص success يجب أن يسبق commit حتى لا يُثبَّت قيد فاشل",
        )

    def test_return_handler_checks_posting_result(self) -> None:
        tree = self.return_tree
        handles = [
            node
            for node in ast.walk(tree)
            if isinstance(node, ast.FunctionDef) and node.name == "handle"
        ]
        self.assertTrue(handles, "ReturnInvoiceHandler.handle غير موجودة")
        body = handles[0]
        assigns_result = any(
            isinstance(node, ast.Assign)
            and any(
                isinstance(sub, ast.Attribute) and sub.attr == "post"
                for sub in ast.walk(node.value)
            )
            for node in ast.walk(body)
        )
        self.assertTrue(assigns_result, "نتيجة engine.post() يجب أن تُحفظ في متغير")
        checks_success = any(
            isinstance(node, ast.If) and _mentions_success(node.test)
            for node in ast.walk(body)
        )
        self.assertTrue(checks_success, "يجب فحص success بعد engine.post()")
        self.assertTrue(
            any("القيد العكسي" in s for s in _strings(body)),
            "رسالة فشل ترحيل القيد العكسي يجب أن تظهر للمستخدم",
        )
        self.assertTrue(
            any(isinstance(node, ast.Raise) for node in ast.walk(body)),
            "فشل ترحيل القيد العكسي يجب أن يرفع استثناءً يُلغي العملية",
        )


class PostedEntryGuardContractTest(unittest.TestCase):
    """P0-1: المستودع يرفض إعادة كتابة قيد مُرحَّل بصمت."""

    def setUp(self) -> None:
        from core.infrastructure.db.postgres.repositories import (
            PostgresJournalEntryRepository,
        )

        repo = PostgresJournalEntryRepository.__new__(PostgresJournalEntryRepository)
        self.line = ("1010", Decimal("100.000"), Decimal("0.000"), "USD", 0)
        self.line2 = ("4010", Decimal("0.000"), Decimal("100.000"), "USD", 1)
        repo._persisted_lines = lambda entry_id: [self.line, self.line2]
        self.repo = repo
        self.entry_date = datetime(2026, 1, 15, tzinfo=timezone.utc)

    def _entry(self, **overrides) -> JournalEntry:
        lines = [
            JournalLine(
                account_code=AccountCode("1010"),
                debit=Money(Decimal("100.00"), "USD"),
                credit=Money(Decimal("0"), "USD"),
            ),
            JournalLine(
                account_code=AccountCode("4010"),
                debit=Money(Decimal("0"), "USD"),
                credit=Money(Decimal("100.00"), "USD"),
            ),
        ]
        params = dict(
            date=self.entry_date,
            description="قيد اختبار",
            lines=lines,
            is_posted=True,
        )
        params.update(overrides)
        return JournalEntry(**params)

    def _model(self, entry: JournalEntry):
        class _M:
            pass

        model = _M()
        model.id = "entry-1"
        model.is_posted = True
        model.entry_date = entry.date
        model.description = entry.description
        return model

    def test_matching_entry_passes_guard(self) -> None:
        """قيد مُرحَّل بأسطر مطابقة ⇒ يمرّ (لا إنذار كاذب)."""
        entry = self._entry()
        self.repo._guard_posted_entry(self._model(entry), entry)

    def test_changed_lines_are_rejected(self) -> None:
        entry = self._entry()
        entry.lines[0] = JournalLine(
            account_code=AccountCode("1010"),
            debit=Money(Decimal("999.00"), "USD"),
            credit=Money(Decimal("0"), "USD"),
        )
        with self.assertRaises(PostedEntryModificationError):
            self.repo._guard_posted_entry(self._model(entry), entry)

    def test_changed_date_is_rejected(self) -> None:
        entry = self._entry()
        model = self._model(entry)
        model.entry_date = datetime(2025, 12, 31, tzinfo=timezone.utc)
        with self.assertRaises(PostedEntryModificationError):
            self.repo._guard_posted_entry(model, entry)

    def test_unposting_is_rejected(self) -> None:
        entry = self._entry(is_posted=False)
        with self.assertRaises(PostedEntryModificationError):
            self.repo._guard_posted_entry(self._model(entry), entry)

    def test_first_posting_is_allowed(self) -> None:
        """ترحيل مسودة (False ⇒ True) يمرّ: الحرس للمُرحَّل فقط."""
        entry = self._entry()
        model = self._model(entry)
        model.is_posted = False
        self.repo._guard_posted_entry(model, entry)


class ClosedPeriodGuardContractTest(unittest.TestCase):
    """البند 2 + P0-2: فحص الفترة المغلقة موحّد وداخل المعاملة."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.accounting_tree = _parse(ACCOUNTING_HANDLERS)
        cls.router_source = ACCOUNTING_ROUTER.read_text(encoding="utf-8")
        cls.update_tree = _parse(UPDATE_LINE_HANDLER)
        cls.invoices_source = INVOICES_ROUTER.read_text(encoding="utf-8")

    def _handler_class(self, name: str) -> ast.ClassDef:
        for node in ast.walk(self.accounting_tree):
            if isinstance(node, ast.ClassDef) and node.name == name:
                return node
        raise AssertionError(f"الصنف {name} غير موجود")

    def test_assert_period_open_is_strict_and_raises_closed_period(self) -> None:
        fn = _function(self.accounting_tree, "_assert_period_open")
        strict = [
            node
            for node in ast.walk(fn)
            if isinstance(node, ast.Compare)
            and any(isinstance(op, (ast.Is, ast.IsNot)) for op in node.ops)
            and any(
                isinstance(c, ast.Constant) and c.value is True for c in node.comparators
            )
        ]
        self.assertTrue(
            strict,
            "is_closed يجب أن يُفحص صراحةً (is True) لا بالصدق العام",
        )
        self.assertTrue(
            any(
                "ClosedPeriodError" in ast.dump(node)
                for node in ast.walk(fn)
                if isinstance(node, ast.Raise)
            ),
            "_assert_period_open يجب أن يرفع ClosedPeriodError",
        )

    def test_period_check_runs_inside_uow_transaction(self) -> None:
        cls = self._handler_class("PostJournalEntryHandler")
        handle = None
        for node in cls.body:
            if isinstance(node, ast.FunctionDef) and node.name == "handle":
                handle = node
                break
        self.assertIsNotNone(handle, "PostJournalEntryHandler.handle غير موجودة")

        calls = [
            node.lineno
            for node in ast.walk(handle)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Attribute)
            and node.func.attr == "_assert_period_open"
        ]
        self.assertTrue(calls, "handle يجب أن تنادي _assert_period_open")

        with_lines = [
            node.lineno
            for node in ast.walk(handle)
            if isinstance(node, ast.With)
        ]
        self.assertTrue(with_lines, "handle يجب أن تفتح نطاق with self._uow")
        # أقرب `with` يسبق النداء ⇒ الفحص داخل المعاملة لا خارجها
        self.assertLess(min(with_lines), min(calls), "الفحص يجب أن يقع داخل with self._uow")

        commits = [
            node.lineno
            for node in ast.walk(handle)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Attribute)
            and node.func.attr == "commit"
        ]
        if commits:
            self.assertLess(min(calls), min(commits), "الفحص يجب أن يسبق الحفظ/الالتزام")

    def test_router_does_not_check_period_outside_transaction(self) -> None:
        self.assertNotIn(
            "fiscal_periods",
            self.router_source,
            "الراوتر يجب ألا يفحص قفل الفترة خارج معاملة المعالج (TOCTOU)",
        )

    def test_invoice_line_handler_uses_closed_period_error(self) -> None:
        fn = _function(self.update_tree, "_assert_period_open")
        self.assertTrue(
            any(
                "ClosedPeriodError" in ast.dump(node)
                for node in ast.walk(fn)
                if isinstance(node, ast.Raise)
            ),
            "حرس الفترة في تعديل سطر الفاتورة يجب أن يرفع ClosedPeriodError",
        )
        self.assertTrue(
            any(
                isinstance(node, ast.Compare)
                and any(isinstance(op, (ast.Is, ast.IsNot)) for op in node.ops)
                and any(
                    isinstance(c, ast.Constant) and c.value is True
                    for c in node.comparators
                )
                for node in ast.walk(fn)
            ),
            "is_closed يجب أن يُفحص صراحةً (is True)",
        )
        self.assertIn(
            "ClosedPeriodError",
            self.invoices_source,
            "الراوتر يجب أن يعالج ClosedPeriodError صريحاً (لا 200 مع success=False)",
        )


class InventoryPostingRollbackContractTest(unittest.TestCase):
    """P0-4: فشل الترحيل في تكامل المخزون يتراجع صراحةً قبل الخروج."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.source = INVENTORY_INTEGRATION.read_text(encoding="utf-8")
        cls.tree = _parse(INVENTORY_INTEGRATION)

    def test_every_failed_posting_rolls_back(self) -> None:
        failures = [
            node
            for node in ast.walk(self.tree)
            if isinstance(node, ast.If)
            and _mentions_success(node.test)
            and any(isinstance(op, ast.Not) for op in ast.walk(node.test))
            and "post_result" in ast.dump(node.test)
        ]
        self.assertGreaterEqual(
            len(failures), 4, "يجب أن توجد أربعة فروع فشل ترحيل على الأقل"
        )
        for node in failures:
            self.assertIn(
                "rollback",
                ast.dump(node),
                f"الفرع الفاشل عند السطر {node.lineno} يجب أن يتراجع (rollback)",
            )


class AllocationBalanceContractTest(unittest.TestCase):
    """P0-5: لا اعتماد على حقل `allocated_amount` غير المخزَّن."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.services_source = PAYMENTS_SERVICES.read_text(encoding="utf-8")
        cls.allocate_source = ALLOCATE_HANDLER.read_text(encoding="utf-8")

    def test_services_use_real_allocation_totals(self) -> None:
        self.assertIn("_allocated_total", self.services_source)
        self.assertIn("already_allocated", self.services_source)
        self.assertNotIn(
            "payment.allocated_amount",
            self.services_source,
            "services.py يجب ألا يقرأ حقل allocated_amount غير الموجود على الكيان",
        )

    def test_allocate_handler_guards_unallocated_balance(self) -> None:
        tree = _parse(ALLOCATE_HANDLER)
        fn = _function(tree, "handle")
        raises = [node for node in ast.walk(fn) if isinstance(node, ast.Raise)]
        self.assertTrue(raises, "handle يجب أن ترفع عند تجاوز الرصيد")
        self.assertTrue(
            any("exceeds unallocated" in s for s in _strings(fn)),
            "رسالة التجاوز يجب أن تذكر الرصيد المتاح (unallocated)",
        )
        self.assertTrue(
            any(
                isinstance(sub, ast.Name) and sub.id == "available"
                for node in ast.walk(fn)
                if isinstance(node, ast.FormattedValue)
                for sub in ast.walk(node)
            ),
            "المتاح يجب أن يكون محسوباً في المتغير available ويُعرض في الرسالة",
        )
        self.assertIn(
            "PaymentStatus",
            self.allocate_source,
            "الحالة يجب أن تُعيَّن عبر PaymentStatus لا بنصوص",
        )


class ReversalAllocationContractTest(unittest.TestCase):
    """P0-7: القيد العكسي يُبنى من أسطر حقيقية ويُرحَّل فعلياً."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.source = REVERSE_ALLOCATION_HANDLER.read_text(encoding="utf-8")
        cls.tree = _parse(REVERSE_ALLOCATION_HANDLER)

    def test_no_unstored_allocated_amount_reference(self) -> None:
        self.assertNotIn(
            "payment.allocated_amount",
            self.source,
            "لا يجوز الاعتماد على `allocated_amount` غير المخزَّن",
        )

    def test_payment_status_uses_enum(self) -> None:
        self.assertIn("PaymentStatus.DRAFT", self.source)
        self.assertIn("PaymentStatus.PENDING", self.source)
        self.assertNotIn('payment.status = "draft"', self.source)

    def test_reversal_entry_rejects_empty_lines(self) -> None:
        fn = _function(self.tree, "_create_reversal_entry")
        self.assertTrue(
            any(isinstance(node, ast.Raise) for node in ast.walk(fn)),
            "_create_reversal_entry يجب أن ترفع عند غياب الأسطر",
        )
        checks_lines = any(
            isinstance(node, ast.If)
            and any(
                isinstance(sub, ast.Name) and sub.id == "lines"
                for sub in ast.walk(node.test)
            )
            for node in ast.walk(fn)
        )
        self.assertTrue(checks_lines, "يجب فحص `lines` قبل الترحيل")

    def test_reversal_entry_posts_with_commit_false(self) -> None:
        fn = _function(self.tree, "_create_reversal_entry")
        posts = [
            node
            for node in ast.walk(fn)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Attribute)
            and node.func.attr == "post"
        ]
        self.assertTrue(posts, "يجب استدعاء posting_engine.post")
        self.assertTrue(
            _has_success_check(fn),
            "يجب فحص نتيجة الترحيل (success)",
        )
        self.assertTrue(
            any(
                kw.arg == "commit"
                and isinstance(kw.value, ast.Constant)
                and kw.value.value is False
                for node in posts
                for kw in node.keywords
            ),
            "الترحيل يجب أن يكون commit=False ليشارك معاملة المعالج",
        )

    def test_no_dependency_on_missing_journal_lines_key(self) -> None:
        self.assertNotIn(
            "allocation.get('journal_lines'",
            self.source,
            "get_allocation لا يُعيد journal_lines ⇒ لا يُبنى القيد عليها",
        )


class CenterPostingContractTest(unittest.TestCase):
    """P0-6: ترحيل توزيع المراكز يمرّر محرك الترحيل ويفحص نتيجته."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.handler_source = POST_ALLOCATION_HANDLER.read_text(encoding="utf-8")
        cls.handler_tree = _parse(POST_ALLOCATION_HANDLER)
        cls.module_source = CENTERS_MODULE.read_text(encoding="utf-8")

    def test_handler_requires_posting_engine(self) -> None:
        self.assertIn("posting_engine", self.handler_source)
        init = _function(self.handler_tree, "__init__")
        args = [a.arg for a in init.args.args]
        self.assertIn("posting_engine", args, "__init__ يجب أن يستقبل posting_engine")
        fn = _function(self.handler_tree, "handle")
        self.assertTrue(
            any(
                isinstance(node, ast.Raise) for node in ast.walk(fn)
            ),
            "handle يجب أن ترفض غياب محرك الترحيل",
        )

    def test_journal_entry_is_actually_posted(self) -> None:
        fn = _function(self.handler_tree, "_create_journal_entry")
        posts = [
            node
            for node in ast.walk(fn)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Attribute)
            and node.func.attr == "post"
        ]
        self.assertTrue(posts, "_create_journal_entry يجب أن ترحّل القيد فعلياً")
        self.assertTrue(_has_success_check(fn), "يجب فحص success بعد الترحيل")
        self.assertTrue(
            any(isinstance(node, ast.Raise) for node in ast.walk(fn)),
            "فشل الترحيل يجب أن يرفع استثناءً",
        )

    def test_container_registers_posting_engine_dependency(self) -> None:
        self.assertIn(
            '"posting_engine"',
            self.module_source,
            "تسجيل post_allocation_handler يجب أن يتضمن posting_engine",
        )
        self.assertNotIn(
            'dependencies=["uow"]  # ✅ معامل واحد فقط',
            self.module_source,
            "التسجيل القديم (uow فقط) كان يُنتج قيداً مسودة بلا ترحيل",
        )


class CenterAllocationAccountsTest(unittest.TestCase):
    """P0-8: قيد توزيع المراكز لا يستخدم نفس الحساب على الطرفين."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.source = POST_ALLOCATION_HANDLER.read_text(encoding="utf-8")
        cls.tree = _parse(POST_ALLOCATION_HANDLER)

    def test_clearing_account_is_declared(self) -> None:
        self.assertIn("ALLOCATION_CLEARING_ACCOUNT", self.source)
        self.assertTrue(
            any(
                isinstance(node, ast.Constant)
                and isinstance(node.value, str)
                and node.value == "5190"
                for node in ast.walk(self.tree)
            ),
            "يجب إعلان حساب وساطة صريح (5190) لطرف الدائن",
        )

    def test_debit_and_credit_accounts_are_resolved_separately(self) -> None:
        fn = _function(self.tree, "_resolve_center_account")
        self.assertTrue(
            any(
                isinstance(node, ast.Compare) for node in ast.walk(fn)
            ),
            "_resolve_center_account يجب أن تميّز الطرف (مدين/دائن)",
        )
        create = _function(self.tree, "_create_journal_entry")
        self.assertTrue(
            any(
                isinstance(node, ast.Raise) for node in ast.walk(create)
            ),
            "التوزيع يجب أن يرفض تكرار الحساب على الطرفين",
        )

    def test_allocation_entry_is_balanced_and_uses_distinct_accounts(self) -> None:
        from types import SimpleNamespace

        from core.application.handlers.centers.post_allocation_handler import (
            PostAllocationHandler,
        )

        saved: list = []

        class _Centers:
            def get_by_code(self, code):
                return SimpleNamespace(code=str(code), center_metadata=None)

        uow = SimpleNamespace(
            centers=_Centers(),
            journal_entries=SimpleNamespace(save=lambda entry: saved.append(entry)),
            flush=lambda: None,
            commit=lambda: None,
        )

        class _Engine:
            def post(self, entry, posted_by, commit=False):
                return SimpleNamespace(success=True, message="ok")

        handler = PostAllocationHandler(uow=uow, posting_engine=_Engine())
        allocation = SimpleNamespace(
            id="alloc-1",
            source_center_code="C-SRC",
            allocations={"C-A": Decimal("60.00"), "C-B": Decimal("40.00")},
            total_amount=Decimal("100.00"),
            description="اختبار توزيع",
        )
        user_context = SimpleNamespace(user_id="tester")

        entry_id = handler._create_journal_entry(allocation, user_context)

        self.assertTrue(entry_id)
        self.assertEqual(len(saved), 1, "يجب حفظ قيد واحد للتوزيع")
        entry = saved[0]

        debits = [line for line in entry.lines if line.debit.amount > 0]
        credits = [line for line in entry.lines if line.credit.amount > 0]
        self.assertEqual(len(debits), 2, "سطر مدين لكل مركز مستهدف")
        self.assertEqual(len(credits), 1, "سطر دائن واحد للمصدر")

        debit_accounts = {line.account_code.code for line in debits}
        credit_accounts = {line.account_code.code for line in credits}
        self.assertEqual(credit_accounts, {"5190"})
        self.assertFalse(
            debit_accounts & credit_accounts,
            "لا يجوز أن يظهر الحساب نفسه مديناً ودائناً في قيد التوزيع",
        )

        total_debit = sum(line.debit.amount for line in entry.lines)
        total_credit = sum(line.credit.amount for line in entry.lines)
        self.assertEqual(total_debit, total_credit)
        self.assertEqual(total_debit, Decimal("100.00"))

    def test_unknown_center_is_rejected(self) -> None:
        from types import SimpleNamespace

        from core.application.handlers.centers.post_allocation_handler import (
            PostAllocationHandler,
        )

        uow = SimpleNamespace(
            centers=SimpleNamespace(get_by_code=lambda code: None),
            journal_entries=SimpleNamespace(save=lambda entry: None),
            flush=lambda: None,
            commit=lambda: None,
        )
        handler = PostAllocationHandler(
            uow=uow, posting_engine=SimpleNamespace(post=lambda *a, **k: None)
        )
        allocation = SimpleNamespace(
            id="alloc-2",
            source_center_code="C-SRC",
            allocations={"C-MISSING": Decimal("10.00")},
            total_amount=Decimal("10.00"),
            description="",
        )
        with self.assertRaises(ValueError):
            handler._create_journal_entry(
                allocation, SimpleNamespace(user_id="tester")
            )


if __name__ == "__main__":
    unittest.main()
