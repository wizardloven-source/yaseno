# tests/test_opening_balances_p1_contract.py
"""عقد حزمة P1 لأرصدة الافتتاح.

البند المُغطّى هنا ليس الأرصدة الافتتاحية للعملاء والموردين بل **الطرق
الأخرى التي كان يمكن أن تلد رصيداً افتتاحياً بلا قيد محاسبي**، وإقفال
السنة المالية الذي ينهي الدورة:

- **P1-4**: إنشاء الصندوق برصيد افتتاحي كان يُسجَّل حركةً صندوقية بلا قيد
  مقابل. الآن يمرّ عبر ``CreateFundCommand`` ⇒ معالج يُرحّل قيد
  ``fund_opening`` ذرّياً، مفروضاً بفهرس فريد جزئي ``ux_je_fund_opening``.
- **P1-5**: ``POST /api/accounts`` كان يقبل ``opening_balance`` ويُسقطه
  بصمت ⇒ الآن يُرفض بـ ``422`` والحقل أُزيل من نموذج الشاشة.
- **P1-6**: ``CloseYearRequest`` كان يُعرَّف مرتين باسمين مختلفين للحقل
  (``closing_account_code`` في النماذج المشتركة و``retained_earnings_code`` في
  الـ router) ⇒ استحالة قراءة الحقل. الآن تعريف واحد يقبل الاسمين، ومسار
  الإقفال يعمل في **معاملة واحدة** بلا ``force=True``.

**لماذا تحليل مصدري؟** ``api_routers.funds`` و``api_routers.settings``
يستوردان ``api_routers.shared`` الذي يُقلع قاعدة البيانات عند الاستيراد؛
لذلك تُقرأ أشجارها النحوية فقط. أما ``core.domain.funds`` و``pydantic``
فمجالٌ نقي يُستورد مباشرةً.
"""

from __future__ import annotations

import ast
import pathlib
import unittest
from typing import Optional

ROOT = pathlib.Path(__file__).resolve().parents[1]
SETTINGS_PATH = ROOT / "api_routers" / "settings.py"
FUNDS_PATH = ROOT / "api_routers" / "funds.py"
ACCOUNTING_PATH = ROOT / "api_routers" / "accounting.py"
MODELS_PATH = ROOT / "api_routers" / "shared" / "models.py"
FUND_HANDLER_PATH = (
    ROOT / "core" / "application" / "handlers" / "funds" / "create_fund_handler.py"
)
FUNDS_MODULE_PATH = ROOT / "core" / "bootstrap" / "modules" / "funds.py"
MODEL_PATH = ROOT / "core" / "infrastructure" / "db" / "models" / "account_model.py"
MIGRATION_PATH = (
    ROOT / "core" / "infrastructure" / "db" / "migrations"
    / "m505_fund_opening_unique.py"
)
STARTUP_PATH = ROOT / "core" / "bootstrap" / "startup.py"
ACCOUNT_FORM_PATH = next(
    (ROOT / "frontend").rglob("account_form_screen.dart"),
    None,
)


def _tree(path: pathlib.Path) -> ast.Module:
    return ast.parse(path.read_text(encoding="utf-8"), filename=str(path))


SETTINGS_SRC = SETTINGS_PATH.read_text(encoding="utf-8")
SETTINGS_TREE = ast.parse(SETTINGS_SRC, filename=str(SETTINGS_PATH))
FUNDS_SRC = FUNDS_PATH.read_text(encoding="utf-8")
FUNDS_TREE = ast.parse(FUNDS_SRC, filename=str(FUNDS_PATH))
ACCOUNTING_SRC = ACCOUNTING_PATH.read_text(encoding="utf-8")
ACCOUNTING_TREE = ast.parse(ACCOUNTING_SRC, filename=str(ACCOUNTING_PATH))
MODELS_SRC = MODELS_PATH.read_text(encoding="utf-8")
MODELS_TREE = ast.parse(MODELS_SRC, filename=str(MODELS_PATH))

_FUNCS = (ast.FunctionDef, ast.AsyncFunctionDef)


def _function(name: str, tree: ast.Module):
    for node in ast.walk(tree):
        if isinstance(node, _FUNCS) and node.name == name:
            return node
    raise AssertionError(f"الدالة {name} غير موجودة")


def _source_of(node: ast.AST, source: str) -> str:
    segment = ast.get_source_segment(source, node)
    if segment is None:
        raise AssertionError("تعذّر استخراج النص المصدري للعقدة")
    return segment


def _class(name: str, tree: ast.Module):
    for node in ast.walk(tree):
        if isinstance(node, ast.ClassDef) and node.name == name:
            return node
    raise AssertionError(f"الصنف {name} غير موجود")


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


def _kw(call: ast.Call, name: str):
    for kw in call.keywords:
        if kw.arg == name:
            return kw.value
    return None


def _status_codes(node: ast.AST) -> set[str]:
    """قيم ``status_code`` المذكورة في ``HTTPException(...)`` داخل عقدة."""
    codes = set()
    for call in _calls(node, "HTTPException"):
        value = _kw(call, "status_code")
        if value is not None:
            codes.add(ast.unparse(value))
    return codes


# =============================================================================
# P1-4 — إنشاء الصندوق يمرّ عبر الأمر ومعالج الترحيل
# =============================================================================

class CreateFundGoesThroughCommandTest(unittest.TestCase):
    """P1-4: لا إنشاء مباشر لصندوق برصيد بلا قيد محاسبي."""

    def setUp(self) -> None:
        self.route = _function("create_fund", FUNDS_TREE)
        self.text = _source_of(self.route, FUNDS_SRC)

    def test_route_builds_command_and_dispatches(self) -> None:
        self.assertIn("CreateFundCommand", self.text,
                      "المسار يجب أن يبني CreateFundCommand")
        dispatch_calls = _calls(self.route, "dispatch")
        self.assertTrue(dispatch_calls, "المسار يجب أن يستدعي command_bus.dispatch")
        built = None
        for node in ast.walk(self.route):
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) \
                    and node.func.id == "CreateFundCommand":
                built = node
        self.assertIsNotNone(built, "يجب بناء CreateFundCommand استدعاءً صريحاً")
        kwargs = {kw.arg for kw in built.keywords}
        self.assertIn("opening_balance", kwargs,
                      "الرصيد الافتتاحي يجب أن يُمرَّر إلى الأمر (لا أن يُحذف)")
        self.assertIn("created_by", kwargs, "الأمر يجب أن يحمل مُنشئ الصندوق")

    def test_route_no_longer_constructs_aggregate_directly(self) -> None:
        for call in _calls(self.route, "create"):
            target = call.func
            if isinstance(target, ast.Attribute) and isinstance(target.value, ast.Name):
                self.assertNotEqual(
                    target.value.id, "Fund",
                    "Fund.create في المسار يعني صندوقاً بلا قيد محاسبي مقابل",
                )
        # ولا استيراداً لـ Fund في هذا المسار
        self.assertNotIn("from core.domain.funds.fund import Fund", self.text)

    def test_route_maps_errors_to_http_codes(self) -> None:
        codes = _status_codes(self.route)
        self.assertIn("status.HTTP_409_CONFLICT", codes,
                      "كود صندوق مكرر ⇒ 409")
        self.assertIn("status.HTTP_422_UNPROCESSABLE_ENTITY", codes,
                      "بيانات صندوق غير صالحة ⇒ 422")
        self.assertIn("status.HTTP_400_BAD_REQUEST", codes,
                      "خطأ مجال عام ⇒ 400")
        self.assertIn("except HTTPException:",
                      self.text,
                      "أخطاء HTTP الجاهزة تُمرَّر كما هي")
        self.assertTrue(_calls(self.route, "HTTPException"),
                        "المسار يجب أن يرفع HTTPException بأكواد صريحة")


class FundOpeningEntryTest(unittest.TestCase):
    """P1-4: معالج إنشاء الصندوق يُرحّل قيد ``fund_opening`` بالمرجع = كود الصندوق."""

    def setUp(self) -> None:
        self.handler_src = FUND_HANDLER_PATH.read_text(encoding="utf-8")
        self.handler_tree = ast.parse(self.handler_src, filename=str(FUND_HANDLER_PATH))
        self.text = self.handler_src

    def test_transaction_type_is_fund_opening(self) -> None:
        self.assertIn('transaction_type="fund_opening"', self.text,
                      "نوع المعاملة يجب أن يكون fund_opening")

    def test_reference_is_fund_code(self) -> None:
        self.assertIn("reference = :ref", self.text)
        self.assertIn("WHERE transaction_type = 'fund_opening'", self.text)

    def test_entry_is_posted_inside_uow_transaction(self) -> None:
        post = _function("_post_opening_balance_entry", self.handler_tree)
        post_text = _source_of(post, self.handler_src)
        self.assertIn("engine.post(", post_text,
                      "القيد يُرحَّل بمحرّك الترحيل (لا يُحفظ مسودة)")
        self.assertIn("commit=False", post_text,
                      "الترحيل يجب أن ينضمّ إلى معاملة الـ UoW الحالية")
        self.assertIn("engine._uow = self._uow", post_text,
                      "المحرّك يجب أن يُربط بجلسة المعاملة نفسها")
        for repo_attr in ("_journal_repo", "_ledger_repo", "_period_repo", "_account_repo"):
            self.assertIn(repo_attr, post_text,
                          f"مستودع {repo_attr} يجب أن يُربط بجلسة الـ UoW")

    def test_opening_entry_requires_offset_account(self) -> None:
        post = _function("_post_opening_balance_entry", self.handler_tree)
        post_text = _source_of(post, self.handler_src)
        self.assertIn("_find_opening_offset_account", post_text,
                      "يجب تحديد حساب الطرف المقابل قبل الترحيل")
        self.assertIn("InvalidAccountError", post_text,
                      "غياب حساب المقابل ⇒ خطأ مجال صريح (لا قيد بلا طرف)")


class FundOpeningUniquenessTest(unittest.TestCase):
    """P1-4: فهرس فريد جزئي يمنع قيدَي افتتاح للصندوق نفسه."""

    def test_model_index_declared(self) -> None:
        text = MODEL_PATH.read_text(encoding="utf-8")
        self.assertIn("ux_je_fund_opening", text,
                      "الفهرس الفريد الجزئي يجب أن يُعرَّف على نموذج القيود")
        self.assertIn("transaction_type = 'fund_opening'", text,
                      "الفهرس جزئي على قيود افتتاح الصناديق فقط")

    def test_migration_creates_index(self) -> None:
        self.assertTrue(MIGRATION_PATH.exists(), "ترحيل m505 مفقود")
        text = MIGRATION_PATH.read_text(encoding="utf-8")
        self.assertIn("ensure_fund_opening_unique_schema", text)
        self.assertIn("CREATE UNIQUE INDEX IF NOT EXISTS ux_je_fund_opening", text)
        self.assertIn("IF NOT EXISTS", text)

    def test_startup_invokes_migration(self) -> None:
        text = STARTUP_PATH.read_text(encoding="utf-8")
        self.assertIn("ensure_fund_opening_unique_schema", text,
                      "الإقلاع يجب أن ينادي الترحيل")
        self.assertIn("m505_fund_opening_unique", text,
                      "الاستيراد يجب أن يشير إلى m505")


class FundHandlerWiringTest(unittest.TestCase):
    """P1-4: المعالج يُحقن بمحرّك الترحيل دون أن تُصبح الوحدة تابعة له."""

    def test_handler_dependencies_include_posting_engine(self) -> None:
        text = FUNDS_MODULE_PATH.read_text(encoding="utf-8")
        self.assertIn('"uow"', text)
        self.assertIn('"posting_engine"', text)
        self.assertIn('dependencies=["uow", "posting_engine"]', text,
                      "create_fund_handler يجب أن يُحقن بـ uow و posting_engine")

    def test_unit_dependencies_do_not_list_posting_engine(self) -> None:
        tree = _tree(FUNDS_MODULE_PATH)
        # الميثاق هنا على صنف الوحدة نفسه (dependencies = [...] في FundsModule)،
        # لا على تبعيات المعالجات المسجَّلة داخلها.
        module_class = next(
            (node for node in tree.body
             if isinstance(node, ast.ClassDef) and node.name == "FundsModule"),
            None,
        )
        self.assertIsNotNone(module_class, "صنف FundsModule مفقود")
        declared = None
        for node in module_class.body:
            if isinstance(node, ast.Assign) and any(
                isinstance(t, ast.Name) and t.id == "dependencies"
                for t in node.targets
            ):
                declared = [
                    e.value for e in getattr(node.value, "elts", [])
                    if isinstance(e, ast.Constant)
                ]
        self.assertIsNotNone(declared, "FundsModule يجب أن يعلن تبعياته")
        self.assertIn("accounting", declared,
                      "وحدة الصناديق تعتمد على وحدة المحاسبة")
        self.assertNotIn(
            "posting_engine", declared,
            "تبعيات الوحدة لا يجوز أن تضم posting_engine "
            "(تبعية على خدمة داخل وحدة أخرى، لا على وحدة)",
        )


# =============================================================================
# P1-5 — الرصيد الافتتاحي للحساب يُرفض بصراحة
# =============================================================================

class CreateAccountRejectsOpeningBalanceTest(unittest.TestCase):
    """P1-5: لا إسقاط صامت لرصيد افتتاحي عند إنشاء حساب."""

    def test_request_model_carries_the_field(self) -> None:
        model = _class("CreateAccountRequest", MODELS_TREE)
        fields = {
            node.target.id
            for node in model.body
            if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name)
        }
        self.assertIn("opening_balance", fields,
                      "الحقل يجب أن يُعرَّف صراحةً ليتعرّف على الطلبات القديمة")

    def test_route_raises_422_when_non_zero(self) -> None:
        route = _function("create_account", ACCOUNTING_TREE)
        text = _source_of(route, ACCOUNTING_SRC)
        self.assertIn("request.opening_balance", text,
                      "المسار يجب أن يفحص الحقل")
        self.assertIn("status.HTTP_422_UNPROCESSABLE_ENTITY", text)
        self.assertIn("HTTPException", text)
        self.assertIn("/api/opening-balances", text,
                      "الرسالة تُحيل إلى المسار الصحيح للأرصدة الافتتاحية")

    def test_field_removed_from_account_form_screen(self) -> None:
        if ACCOUNT_FORM_PATH is None:
            self.skipTest("ملف شاشة نموذج الحساب غير موجود في هذا الإصدار")
        screen = ACCOUNT_FORM_PATH.read_text(encoding="utf-8")
        self.assertNotIn("opening_balance", screen,
                         "حقل الرصيد الافتتاحي يجب أن يُزال من نموذج الحساب")


# =============================================================================
# P1-6 — إقفال السنة المالية
# =============================================================================

class CloseYearRequestShapeTest(unittest.TestCase):
    """P1-6: تعريف واحد للنموذج يقبل الاسمين القديم والجديد."""

    def test_single_definition_in_models(self) -> None:
        definitions = [
            node for node in ast.walk(MODELS_TREE)
            if isinstance(node, ast.ClassDef) and node.name == "CloseYearRequest"
        ]
        self.assertEqual(len(definitions), 1, "تعريف واحد فقط للنموذج")

    def test_settings_router_imports_model(self) -> None:
        self.assertIn(
            "from api_routers.shared import bootstrap, logger, ApiResponse, "
            "get_current_user, CloseYearRequest",
            SETTINGS_SRC,
            "الـ router يجب أن يستورد النموذج المشترك بدل تعريفه محلياً",
        )
        duplicates = [
            node for node in ast.walk(SETTINGS_TREE)
            if isinstance(node, ast.ClassDef) and node.name == "CloseYearRequest"
        ]
        self.assertEqual(duplicates, [],
                         "لا تعريف مكرر للنموذج داخل settings.py")

    def test_model_accepts_both_field_names(self) -> None:
        try:
            from pydantic import BaseModel, model_validator  # noqa: F401
        except Exception:
            self.skipTest("pydantic غير متاح في هذه البيئة")

        model = _class("CloseYearRequest", MODELS_TREE)
        fields = {
            node.target.id
            for node in model.body
            if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name)
        }
        self.assertIn("closing_account_code", fields)
        self.assertIn("retained_earnings_code", fields,
                      "الاسم القديم يُقبل كي لا تُكسر الشاشة الحالية")

    def test_model_validator_normalises_fields(self) -> None:
        source = _source_of(_class("CloseYearRequest", MODELS_TREE), MODELS_SRC)
        self.assertIn("model_validator", source)
        self.assertIn("self.closing_account_code = code", source)
        self.assertIn("self.retained_earnings_code = code", source,
                      "الحقلان يجب أن يُوحَّدا كي يقرأ المسار اسماً واحداً")


class CloseFiscalYearRouteTest(unittest.TestCase):
    """P1-6: الإقفال في معاملة واحدة، بلا force=True، وبرد يحمل معرّف القيد."""

    def setUp(self) -> None:
        self.route = _function("close_fiscal_year", SETTINGS_TREE)
        self.route_text = _source_of(self.route, SETTINGS_SRC)

    def test_single_unit_of_work(self) -> None:
        self.assertEqual(
            self.route_text.count("bootstrap.uow()"), 1,
            "ثلاث معاملات منفصلة = إقفال جزئي يمكن أن يترك السنةَ نصفَ مقفلة (P1-15)",
        )
        self.assertEqual(self.route_text.count("uow.commit()"), 1,
                         "commit واحد فقط: القيد والدفتر والإقفال معاً أو لا شيء")

    def test_no_force_posting(self) -> None:
        for call in _calls(self.route, "post"):
            force = _kw(call, "force")
            if force is not None:
                self.assertNotEqual(ast.unparse(force), "True",
                                    "force=True يتجاوز فحص الفترة المالية (P0-10)")
        self.assertNotIn("force=True", self.route_text)
        self.assertNotIn("PostJournalEntryCommand", self.route_text,
                         "الإقفال يجب أن يُرحَّل بالمحرّك داخل المعاملة، "
                         "لا بأمر مستقل يفتح معاملة ثانية")

    def test_route_reads_the_unified_field(self) -> None:
        self.assertIn("closing_account_code", self.route_text,
                      "الحقل المعتمد هو closing_account_code")
        self.assertNotIn("request.retained_earnings_code", self.route_text,
                         "لا قراءة مباشرة للاسم القديم بعد التوحيد")

    def test_posting_failure_is_not_swallowed(self) -> None:
        self.assertIn("result.success", self.route_text,
                      "فشل الترحيل يجب أن يُفحص")
        self.assertIn("uow.rollback()", self.route_text,
                      "عند فشل الترحيل يُتراجع عن كل شيء")
        self.assertIn("_opening_posting_status", self.route_text,
                      "تصنيف الفشل 409/422 حسب رسالة المحرّك")

    def test_http_exception_reraised_before_generic_handler(self) -> None:
        text = self.route_text.replace("\r\n", "\n")
        first = text.find("except HTTPException:")
        second = text.find("except Exception as e:")
        self.assertNotEqual(first, -1, "HTTPException يجب أن تُمرَّر كما هي")
        self.assertNotEqual(second, -1, "معالج الأخطاء العام مفقود")
        self.assertLess(first, second,
                        "except HTTPException يجب أن يسبق except Exception")

    def test_response_exposes_entry_identifiers(self) -> None:
        for key in ('"entry_id"', '"journal_entry_id"', '"entry_number"',
                    '"is_posted"', '"net_income"', '"entries_created"'):
            self.assertIn(key, self.route_text,
                          f"الرد يجب أن يحمل المفتاح {key}")

    def test_closing_parameters_are_validated_before_posting(self) -> None:
        self.assertIn("404", self.route_text, "فترة/سنة غير موجودة ⇒ 404")
        self.assertIn("HTTP_409_CONFLICT", self.route_text,
                      "سنة مقفلة أو قيد إقفال قائم ⇒ 409")
        self.assertIn("year_end_closing", self.route_text,
                      "نوع المعاملة يجب أن يكون year_end_closing")

    def test_idempotence_guarded_inside_transaction(self) -> None:
        self.assertIn("SELECT id FROM journal_entries WHERE transaction_type", self.route_text,
                      "فحص وجود قيد إقفال سابق يجب أن يجري داخل المعاملة")


if __name__ == "__main__":
    unittest.main()
