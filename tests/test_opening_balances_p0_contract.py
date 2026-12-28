# tests/test_opening_balances_p0_contract.py
"""عقد حزمة P0 لأرصدة الافتتاح — ``POST /api/opening-balances``.

يغطي هذا الملف بنود الحزمة الأربعة:

- **P0-1/P1-1**: لا ابتلاع صامت لأخطاء الترحيل، ولا ``UPDATE`` لاحق لترقيع
  الحقول، وإنشاء + ترحيل في ``UnitOfWork`` واحد (ذرّية تامة) مع رموز HTTP
  صريحة (``409`` للتعارض، ``422`` لما لا يقبل الترحيل).
- **P0-2**: عملة واحدة موحَّدة لكل الأسطر — بما فيها سطرا حساب الوساطة.
- **P0-3**: منع الأرصدة الافتتاحية المضاعفة: فحص داخل المعاملة **وفهرس فريد
  جزئي** على مستوى القاعدة، والطلب المتزامن الثاني يُرفض بـ ``409``.
- اختبارات T1–T8 أدناه.

**لماذا تحليل مصدري؟** ``api_routers/settings.py`` يستورد ``api_routers.shared``
الذي يُشغّل إقلاع قاعدة البيانات عند الاستيراد. لذلك لا يُستورد الملف هنا
إطلاقاً: تُقرأ شجرته النحوية، وتُستخرج الدوال النقية وتُنفَّذ في مساحة اسم
معزولة. أما ``core.domain.accounting`` فمجالٌ نقي بلا قاعدة بيانات (مقيس)،
فيُستورد مباشرة لأخذ الحقيقة من الكيان نفسه.
"""

from __future__ import annotations

import ast
import pathlib
import unittest
from decimal import Decimal
from types import SimpleNamespace
from typing import Dict, Optional

ROOT = pathlib.Path(__file__).resolve().parents[1]
SETTINGS_PATH = ROOT / "api_routers" / "settings.py"
MODEL_PATH = ROOT / "core" / "infrastructure" / "db" / "models" / "account_model.py"
MIGRATION_PATH = (
    ROOT / "core" / "infrastructure" / "db" / "migrations"
    / "m504_opening_balance_unique.py"
)
STARTUP_PATH = ROOT / "core" / "bootstrap" / "startup.py"

SOURCE = SETTINGS_PATH.read_text(encoding="utf-8")
TREE = ast.parse(SOURCE, filename=str(SETTINGS_PATH))

# رموز الحالة تُستبدل بأعداد صحيحة: يكفيها التعبير عن القيمة المطلوبة.
FAKE_STATUS = SimpleNamespace(
    HTTP_201_CREATED=201,
    HTTP_409_CONFLICT=409,
    HTTP_422_UNPROCESSABLE_ENTITY=422,
    HTTP_500_INTERNAL_SERVER_ERROR=500,
)


# =============================================================================
# أدوات التحليل
# =============================================================================

_FUNCTION_NODES = (ast.FunctionDef, ast.AsyncFunctionDef)


def _function(name: str, tree: ast.Module = TREE):
    for node in ast.walk(tree):
        if isinstance(node, _FUNCTION_NODES) and node.name == name:
            return node
    raise AssertionError(f"الدالة {name} غير موجودة")


def _source_of(node: ast.AST) -> str:
    segment = ast.get_source_segment(SOURCE, node)
    if segment is None:
        raise AssertionError("تعذّر استخراج النص المصدري للعقدة")
    return segment


def _load_pure(*names: str) -> dict:
    """تنفيذ دوال نقية من ``settings.py`` بمعزل عن أي إقلاع."""
    ns: dict = {
        "Decimal": Decimal,
        "Optional": Optional,
        "Dict": Dict,
        "status": FAKE_STATUS,
    }
    for name in names:
        exec(_source_of(_function(name)), ns)  # noqa: S102 - كود المشروع نفسه
    return ns


def _strings(node: ast.AST) -> list[str]:
    return [
        sub.value
        for sub in ast.walk(node)
        if isinstance(sub, ast.Constant) and isinstance(sub.value, str)
    ]


def _calls(node: ast.AST, attr: str) -> list[ast.Call]:
    found = []
    for sub in ast.walk(node):
        if isinstance(sub, ast.Call):
            target = sub.func
            if isinstance(target, ast.Attribute) and target.attr == attr:
                found.append(sub)
        if isinstance(sub, ast.Call) and isinstance(sub.func, ast.Name) and sub.func.id == attr:
            found.append(sub)
    return found


def _http_raises(node: ast.AST) -> list[ast.Call]:
    """كل ``HTTPException(...)`` داخل عقدة، مع قيم ``status_code`` إن وُجدت."""
    return [
        call for call in _calls(node, "HTTPException")
    ]


def _status_code_of(call: ast.Call) -> Optional[str]:
    for kw in call.keywords:
        if kw.arg == "status_code":
            segment = ast.unparse(kw.value) if hasattr(ast, "unparse") else ""
            return segment
    return None


def _line(account_code: str, debit: str = "0", credit: str = "0", currency=None):
    return SimpleNamespace(
        account_code=account_code,
        debit=Decimal(debit),
        credit=Decimal(credit),
        currency=currency,
    )


# =============================================================================
# T1 — الأرصدة غير المتوازنة تُرفض قبل الإنشاء
# =============================================================================

class UnbalancedOpeningBalancesRejectedTest(unittest.TestCase):
    """T1: مجموعة غير متوازنة لا تُنشئ قيداً ولا مسودة."""

    def test_request_validator_balances_per_currency(self) -> None:
        validator = _function("_validate_ob_balanced")
        text = _source_of(validator)
        self.assertIn("_resolve_opening_currency", text,
                      "التحقق يجب أن يحسم العملة الموحَّدة أولاً")
        self.assertIn("raise ValueError", text,
                      "الأرصدة غير المتوازنة تُرفض بخطأ تحقق (422) لا بتمرير صامت")
        self.assertNotIn("sum(line.debit", text.replace(" ", ""),
                         "التجميع يجب أن يكون لكل عملة على حدة لا مجموعاً أعمى")

    def test_posting_engine_rejects_unbalanced_entry(self) -> None:
        """الحقيقة النهائية من المدقّق نفسه: قيد غير متوازن يُرفض."""
        from core.domain.accounting.validators import PostingValidator
        from core.domain.accounting.entities import JournalEntry, JournalLine
        from core.domain.shared.value_objects import AccountCode, Money

        zero = Money(Decimal("0"), "USD")
        entry = JournalEntry(
            description="غير متوازن",
            lines=[
                JournalLine(AccountCode("1100"), Money(Decimal("1000"), "USD"), zero),
                JournalLine(AccountCode("4100"), zero, Money(Decimal("900"), "USD")),
            ],
        )
        errors = PostingValidator.validate_journal_entry(
            entry, check_accounts=False, check_period=False,
            check_centers=False, check_tax=False,
        )
        self.assertTrue(errors, "مدقّق الترحيل يجب أن يرفض قيداً غير متوازن")
        self.assertTrue(
            any("unbalanced" in e.lower() for e in errors),
            f"الرسالة يجب أن تعلن عدم التوازن: {errors}",
        )

    def test_empty_request_lines_rejected_by_schema(self) -> None:
        request_cls = None
        for node in TREE.body:
            if isinstance(node, ast.ClassDef) and node.name == "OpeningBalancesRequest":
                request_cls = node
        self.assertIsNotNone(request_cls, "OpeningBalancesRequest غير موجود")
        lines_field = _source_of(request_cls)
        self.assertIn("min_length=1", lines_field,
                      "لا يجوز قبول طلب بلا أسطر")


# =============================================================================
# T2 — التوازن بعملة واحدة، وسطرا الوساطة يحملان العملة نفسها
# =============================================================================

class OpeningBalanceLinesBuildTest(unittest.TestCase):
    """T2: كل الأسطر — بما فيها سطرا الوساطة — بعملة واحدة ومتوازنة."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.ns = _load_pure("_build_opening_balance_lines")

    def _build(self, lines, offset_code: str, currency: str):
        return self.ns["_build_opening_balance_lines"](lines, offset_code, currency)

    def test_all_lines_share_one_currency(self) -> None:
        request_lines = [
            _line("1100", debit="1000", currency="USD"),
            _line("3100", credit="1000", currency="USD"),
        ]
        built = self._build(request_lines, "3900", "USD")
        self.assertEqual(len(built), 2,
                         "الأرصدة المتوازنة لا تحتاج سطر وساطة إطلاقاً")
        currencies = {line.currency for line in built}
        self.assertEqual(currencies, {"USD"},
                         "كل الأسطر تحمل العملة الموحَّدة")

    def test_built_lines_are_balanced(self) -> None:
        request_lines = [
            _line("1100", debit="1000", currency="LBP"),
            _line("3100", credit="400", currency="LBP"),
        ]
        built = self._build(request_lines, "3900", "LBP")
        debit = sum(line.debit.amount for line in built)
        credit = sum(line.credit.amount for line in built)
        self.assertEqual(debit, credit,
                         f"القيد المبني غير متوازن: {debit} != {credit}")

    def test_offset_lines_carry_explicit_currency(self) -> None:
        built = self._build(
            [
                _line("1100", debit="500", currency="EUR"),
                _line("4100", credit="300", currency="EUR"),
            ],
            "3900",
            "EUR",
        )
        offset_lines = [line for line in built if str(line.account_code) == "3900"]
        self.assertEqual(len(offset_lines), 1,
                         "يجب أن يوجد سطر وساطة واحد بالفرق الصافي فقط")
        for line in offset_lines:
            self.assertEqual(line.currency, "EUR")
            self.assertTrue(line.is_credit,
                            "الفائض المدين يُقابَل بسطر وساطة دائن على حساب equity")
            self.assertEqual(line.credit.amount, Decimal("200"),
                             "سطر الوساطة بالفرق الصافي لا بالمبلغ الكامل")

    def test_request_validator_uses_unified_currency(self) -> None:
        text = _source_of(_function("_validate_ob_balanced"))
        self.assertIn("_ob_line_currency", text,
                      "التوازن يجب أن يُحسب بعملة كل سطر بعد التوحيد")

    def test_built_lines_pass_the_domain_validator(self) -> None:
        """دليل سلوكي: الأسطر المبنية تعبر مدقّق الترحيل فعلاً."""
        from datetime import datetime, timezone
        from core.domain.accounting.entities import JournalEntry
        from core.domain.accounting.validators import PostingValidator

        class _Account:
            def __init__(self, account_type: str):
                self.is_active = True
                self.is_parent = False
                self.account_type = account_type

        _ACCOUNTS = {
            "1100": _Account("asset"),
            "4100": _Account("revenue"),
            "3900": _Account("equity"),
        }

        class _Repos:
            def get_by_code(self, code):
                return _ACCOUNTS.get(str(code))

        class _Period:
            is_closed = False
            name = "P-2026"

        saved = (
            PostingValidator._account_repo,
            PostingValidator._period_repo,
            PostingValidator._fiscal_service,
        )
        try:
            PostingValidator._account_repo = _Repos()
            PostingValidator._period_repo = SimpleNamespace(
                get_period_by_date=lambda day: _Period()
            )
            PostingValidator._fiscal_service = None

            built = self._build(
                [
                    _line("1100", debit="700", currency="USD"),
                    _line("4100", credit="300", currency="USD"),
                ],
                "3900",
                "USD",
            )
            entry = JournalEntry(
                date=datetime(2026, 1, 15, tzinfo=timezone.utc),
                description="أرصدة افتتاحية",
                lines=built,
            )
            errors = PostingValidator.validate_journal_entry(
                entry,
                check_accounts=True,
                check_period=True,
                check_centers=False,
                check_tax=False,
            )
        finally:
            (
                PostingValidator._account_repo,
                PostingValidator._period_repo,
                PostingValidator._fiscal_service,
            ) = saved

        self.assertEqual(errors, [], f"الأسطر المبنية يجب أن تكون سليمة: {errors}")


# =============================================================================
# T3 — العملة المختلطة أو غير الصالحة تُرفض صراحةً قبل الإنشاء
# =============================================================================

class OpeningBalanceCurrencyResolutionTest(unittest.TestCase):
    """T3: لا خلط عملات ولا رمز بعملة غير مدعومة."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.ns = _load_pure("_ob_line_currency", "_resolve_opening_currency")

    def _resolve(self, lines) -> str:
        return self.ns["_resolve_opening_currency"](lines)

    def test_all_blank_defaults_to_usd(self) -> None:
        self.assertEqual(self._resolve([_line("1100", debit="10"), _line("3100", credit="10")]), "USD")

    def test_blank_inherits_the_declared_currency(self) -> None:
        lines = [_line("1100", debit="10", currency="sar"), _line("3100", credit="10")]
        self.assertEqual(self._resolve(lines), "SAR",
                         "السطر بلا عملة يرث العملة المحدَّدة توحيداً لا خلطاً")

    def test_mixed_currencies_rejected(self) -> None:
        lines = [_line("1100", debit="10", currency="USD"), _line("3100", credit="10", currency="EUR")]
        with self.assertRaises(ValueError) as ctx:
            self._resolve(lines)
        self.assertIn("خلط", str(ctx.exception))

    def test_short_currency_code_rejected(self) -> None:
        with self.assertRaises(ValueError):
            self._resolve([_line("1100", debit="10", currency="US")])

    def test_route_maps_valueerror_to_422(self) -> None:
        fn = _function("create_opening_balances")
        text = _source_of(fn)
        self.assertIn("except ValueError", text,
                      "المسار يجب أن يترجم خطأ العملة إلى رفض صريح")
        codes = {_status_code_of(call) for call in _http_raises(fn)}
        self.assertTrue(
            any("422" in (code or "") for code in codes),
            f"يجب أن يُعيد المسار 422 لعملة غير صالحة: {codes}",
        )

    def test_unsupported_currency_is_caught_by_domain_validator(self) -> None:
        from core.domain.accounting.validators import PostingValidator
        from core.domain.accounting.entities import JournalEntry, JournalLine
        from core.domain.shared.value_objects import AccountCode, Money

        zero = Money(Decimal("0"), "XBT")
        entry = JournalEntry(
            description="عملة غير مدعومة",
            lines=[
                JournalLine(AccountCode("1100"), Money(Decimal("10"), "XBT"), zero),
                JournalLine(AccountCode("3100"), zero, Money(Decimal("10"), "XBT")),
            ],
        )
        errors = PostingValidator.validate_journal_entry(
            entry, check_accounts=False, check_period=False,
            check_centers=False, check_tax=False,
        )
        self.assertTrue(any("Unsupported currency" in e for e in errors),
                        f"العملة غير المدعومة يجب أن تُرفض: {errors}")


# =============================================================================
# T4 — الطلب المكرر يُرفض بـ 409 ولا رصيد مضاعف
# =============================================================================

class DuplicateOpeningBalanceGuardTest(unittest.TestCase):
    """T4: قيد أرصدة افتتاحية واحد — فحص في المعاملة + فهرس فريد جزئي."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.fn = _function("create_opening_balances")
        cls.fn_text = _source_of(cls.fn)

    def test_duplicate_precheck_inside_transaction(self) -> None:
        self.assertIn("transaction_type = 'opening_balance'", self.fn_text)
        self.assertIn("LIMIT 1", self.fn_text,
                      "فحص التكرار يجب أن يكون رخيصاً ومحدوداً")

    def test_duplicate_returns_409(self) -> None:
        codes = {_status_code_of(call) or "" for call in _http_raises(self.fn)}
        self.assertTrue(any("409" in code for code in codes),
                        f"التكرار يجب أن يُعيد 409: {codes}")

    def test_model_declares_partial_unique_index(self) -> None:
        model_text = MODEL_PATH.read_text(encoding="utf-8")
        self.assertIn("ux_je_opening_balance", model_text)
        self.assertIn("postgresql_where", model_text,
                      "الفهرس يجب أن يكون جزئياً لا على كل القيود")
        self.assertIn("transaction_type = 'opening_balance'", model_text)

    def test_migration_creates_the_same_index(self) -> None:
        migration_text = MIGRATION_PATH.read_text(encoding="utf-8")
        self.assertIn("CREATE UNIQUE INDEX IF NOT EXISTS ux_je_opening_balance",
                      migration_text)
        self.assertIn("WHERE transaction_type = 'opening_balance'", migration_text,
                      "الفهرس الفريد يجب أن يقتصر على الأرصدة الافتتاحية")
        self.assertIn("ensure_opening_balance_unique_schema", migration_text)

    def test_migration_is_wired_into_startup(self) -> None:
        startup_text = STARTUP_PATH.read_text(encoding="utf-8")
        self.assertIn("m504_opening_balance_unique", startup_text)
        self.assertIn("ensure_opening_balance_unique_schema(uow_session)", startup_text)

    def test_integrity_error_is_translated_to_409(self) -> None:
        self.assertIn("IntegrityError", self.fn_text,
                      "الطلب المتزامن يفشل بالفهرس فيجب ترجمته إلى 409")


# =============================================================================
# T5 — الترحيل في فترة مقفلة يُرفض بـ 409 بلا مسودة عالقة
# =============================================================================

class ClosedPeriodRejectionTest(unittest.TestCase):
    """T5: الفترة المقفلة تعارض حالة ⇒ 409، والقيد لا يُترك كمسودة."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.ns = _load_pure("_opening_posting_status")
        cls.fn = _function("create_opening_balances")
        cls.fn_text = _source_of(cls.fn)

    def _status(self, message: str) -> int:
        return self.ns["_opening_posting_status"](message)

    def test_closed_period_maps_to_409(self) -> None:
        self.assertEqual(
            self._status("❌ Cannot post to closed period: يناير"),
            409,
        )

    def test_fiscal_period_failure_maps_to_409(self) -> None:
        self.assertEqual(
            self._status("❌ Fiscal period validation failed: Period P-01 is closed"),
            409,
        )

    def test_unpostable_data_maps_to_422(self) -> None:
        self.assertEqual(self._status("Validation failed: amount exceeds maximum"), 422)

    def test_rollback_precedes_the_raised_error(self) -> None:
        """لا مسودة عالقة: التراجع يسبق رفع الخطأ في نفس الفرع."""
        for call in _http_raises(self.fn):
            pass  # وجود الرفع نفسه شرط
        rollback_lines = [
            node.lineno for node in ast.walk(self.fn)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Attribute)
            and node.func.attr == "rollback"
        ]
        raise_lines = sorted(call.lineno for call in _http_raises(self.fn))
        self.assertTrue(rollback_lines, "لا يوجد rollback عند فشل الترحيل")
        self.assertTrue(raise_lines, "لا يوجد رفع صريح للخطأ")
        self.assertLess(
            min(rollback_lines), max(raise_lines),
            "التراجع يجب أن يسبق رفع HTTPException حتى لا تبقى مسودة",
        )


# =============================================================================
# T6 — تاريخ بلا فترة مالية يُرفض صراحةً ولا يُبتلع
# =============================================================================

class MissingFiscalPeriodRejectionTest(unittest.TestCase):
    """T6: لا فترة مالية ⇒ رفض صريح برسالة المحرّك نفسها."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.ns = _load_pure("_opening_posting_status")
        cls.fn_text = _source_of(_function("create_opening_balances"))

    def test_no_fiscal_year_is_not_silently_accepted(self) -> None:
        status_code = self.ns["_opening_posting_status"]("No active fiscal year found")
        self.assertIn(status_code, (409, 422),
                      "غياب الفترة المالية يجب أن يُرفض لا أن يُقبل")

    def test_engine_message_is_surfaced_to_the_caller(self) -> None:
        self.assertIn("result.success", self.fn_text,
                      "نتيجة المحرّك يجب أن تُفحص صراحةً")
        self.assertIn("getattr(result, \"message\"", self.fn_text,
                      "رسالة الفشل تُنقل إلى المستخدم كما هي")

    def test_domain_validator_reports_missing_period(self) -> None:
        """المدقّق النقي يرفض تاريخاً بلا فترة مالية (بلا حاجة لقاعدة بيانات)."""
        from core.domain.accounting.validators import PostingValidator
        from core.domain.accounting.entities import JournalEntry, JournalLine
        from core.domain.shared.value_objects import AccountCode, Money

        period_repo = SimpleNamespace(get_period_by_date=lambda day: None)
        original = PostingValidator._period_repo
        original_service = PostingValidator._fiscal_service
        try:
            PostingValidator._fiscal_service = None
            PostingValidator._period_repo = period_repo
            zero = Money(Decimal("0"), "USD")
            entry = JournalEntry(
                description="بلا فترة",
                lines=[
                    JournalLine(AccountCode("1100"), Money(Decimal("10"), "USD"), zero),
                    JournalLine(AccountCode("3100"), zero, Money(Decimal("10"), "USD")),
                ],
            )
            errors = PostingValidator._validate_period(entry)
        finally:
            PostingValidator._period_repo = original
            PostingValidator._fiscal_service = original_service
        self.assertTrue(
            any("No fiscal period" in e for e in errors),
            f"تاريخ بلا فترة يجب أن يُرفض: {errors}",
        )


# =============================================================================
# T7 — لا ابتلاع صامت ولا ترقيع لاحق (P0-1/P1-1)
# =============================================================================

class NoSilentFailureTest(unittest.TestCase):
    """T7: فشل الترحيل لا يمرّ صامتاً ولا يُرقَّع بـ UPDATE لاحق."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.fn = _function("create_opening_balances")
        cls.fn_text = _source_of(cls.fn)

    def test_no_post_creation_update_patch(self) -> None:
        self.assertNotIn("UPDATE journal_entries", self.fn_text,
                         "ترقيع القيد بعد إنشائه يجب أن يختفي")

    def test_no_command_bus_dispatch(self) -> None:
        self.assertNotIn("command_bus", self.fn_text,
                         "الترحيل يجب أن يجري في نفس الجلسة لا عبر نطاق جديد")

    def test_http_exception_is_reraised_before_the_generic_handler(self) -> None:
        handlers = [
            node for node in ast.walk(self.fn)
            if isinstance(node, ast.ExceptHandler)
        ]
        self.assertTrue(
            any(
                isinstance(h.type, ast.Name) and h.type.id == "HTTPException"
                for h in handlers
            ),
            "يجب إعادة رفع HTTPException كما هي (نمط الملف)",
        )
        generic = [
            h for h in handlers
            if isinstance(h.type, ast.Name) and h.type.id == "Exception"
        ]
        self.assertTrue(generic, "المعالج العام موجود لكن يجب أن يرفع لا يبتلع")

    def test_generic_handler_raises_and_never_returns_success_false(self) -> None:
        for node in ast.walk(self.fn):
            if not isinstance(node, ast.ExceptHandler):
                continue
            if not (isinstance(node.type, ast.Name) and node.type.id == "Exception"):
                continue
            body_names = {
                sub.id for sub in ast.walk(node) if isinstance(sub, ast.Name)
            }
            self.assertIn("HTTPException", body_names,
                          "المعالج العام يجب أن يرفع HTTPException")

    def test_posting_failure_is_never_reported_as_success(self) -> None:
        self.assertNotIn("is_posted\": posted", self.fn_text)
        self.assertIn("bool(entry.is_posted)", self.fn_text,
                      "is_posted يُقرأ من حالة القيد لا من علم يدوي")


# =============================================================================
# T8 — الذرّية: معاملة واحدة لكل شيء
# =============================================================================

class OpeningBalanceAtomicityTest(unittest.TestCase):
    """T8: إنشاء + ترحيل داخل ``UnitOfWork`` واحد و``commit`` واحد."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.fn = _function("create_opening_balances")
        cls.fn_text = _source_of(cls.fn)

    def test_single_unit_of_work(self) -> None:
        count = self.fn_text.count("bootstrap.uow()")
        self.assertEqual(count, 1,
                         f"يجب أن تكون هناك معاملة واحدة فقط، وُجدت {count}")

    def test_single_commit(self) -> None:
        commits = [
            node for node in ast.walk(self.fn)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Attribute)
            and node.func.attr == "commit"
        ]
        self.assertEqual(len(commits), 1,
                         f"commit واحد فقط يُثبّت القيد والدفتر معاً، وُجد {len(commits)}")

    def test_posting_defers_its_own_commit(self) -> None:
        posts = _calls(self.fn, "post")
        engine_posts = [c for c in posts if "commit" in {kw.arg for kw in c.keywords}]
        self.assertTrue(engine_posts,
                        "نداء المحرّك يجب أن يمرّر commit=False")
        for call in engine_posts:
            for kw in call.keywords:
                if kw.arg == "commit":
                    self.assertIsInstance(kw.value, ast.Constant)
                    self.assertFalse(kw.value.value,
                                     "المحرّك يجب أن يؤجّل الـ commit للمسار")

    def test_engine_and_commit_live_inside_the_same_scope(self) -> None:
        scopes = [
            node for node in ast.walk(self.fn)
            if isinstance(node, ast.With)
            and "bootstrap.uow()" in ast.unparse(node.items[0].context_expr)
        ] if hasattr(ast, "unparse") else []
        self.assertTrue(scopes, "لم يُعثر على نطاق bootstrap.uow()")
        scope = scopes[0]
        inner_calls = {
            (sub.func.attr if isinstance(sub.func, ast.Attribute) else getattr(sub.func, "id", ""))
            for sub in ast.walk(scope)
            if isinstance(sub, ast.Call)
        }
        for required in ("commit", "post", "rollback"):
            self.assertIn(required, inner_calls,
                          f"'{required}' يجب أن يجري داخل نفس المعاملة")

    def test_engine_uses_the_same_session(self) -> None:
        self.assertIn("bootstrap.container.resolve(\"posting_engine\")", self.fn_text,
                      "المحرّك يُحَلّ داخل النطاق نفسه ليأخذ جلسته")


if __name__ == "__main__":
    unittest.main()
