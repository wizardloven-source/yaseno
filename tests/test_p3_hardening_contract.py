# tests/test_p3_hardening_contract.py
"""عقد دفعة P3 — تقرير الضرائب الحقيقي، تقييم العملات بمعاملة واحدة، وسعر صرف الصناديق.

**ما يُثبَّت هنا:**

1. **مالك واحد لمعالج تقرير الضرائب:** كان في
   ``core/bootstrap/modules/tax.py`` تسجيل ميت باسم
   ``get_tax_report_handler`` يشير إلى صنف غير موجود
   (``GetTaxReportQueryHandler``)، وربطٌ مكرر لـ ``GetTaxReportQuery``؛
   والحاوية تُخفي التسجيلات المكررة بصمت. الآن التقارير
   (``modules/reports.py``) هي المالك الوحيد، والتسجيل المكرر محذوف.
2. **تقرير الضرائب يقرأ أرقاماً حقيقية:** كان
   ``GetTaxReportHandler`` يُرجع أصفاراً ثابتة، ويضع ``Decimal('100')``
   كرقم وهمي لكل قاعدة ضريبية في ``by_type``. الآن يقرأ المبيعات
   الخاضعة والضريبة المحصّلة من ``invoices`` بحالة ``posted``، والضريبة
   المدفوعة من ``supplier_invoices``، وصافي الضريبة = المحصّلة − المدفوعة.
   العقد الخارجي (المفاتيح والأنواع) لم يتغير، وتفصيل ``by_type`` يُنسب
   إلى نوع القاعدة المطبَّقة بدل رقم وهمي.
3. **تقييم العملات في معاملة واحدة:** مسار
   ``POST /api/currency/revaluation`` كان يُنشئ القيد عبر ``command_bus``
   (نطاق جلسة مستقل)، ثم يفتح ``uow`` ثانية لتحديث
   ``transaction_type``/``reference``، ثم يُرحّل عبر ``command_bus`` مرة
   أخرى، ويبتلع فشل الترحيل فيُعيد ``success=True`` مع ``is_posted=False``.
   الآن: ``posting_engine.post(..., commit=False)`` على نفس الجلسة،
   ``commit`` واحد، والفشل صريح بـ ``success=False`` مع ``rollback``.
4. **سعر صرف حقيقي للتحويل بين الصناديق:** كان
   ``FundService.transfer`` يستخدم ``Decimal('1')`` دائماً حتى بين عملتين
   مختلفتين، وكان ``FundTransfer.create`` يفرض ``to_currency =
   from_currency``. الآن يُقرأ السعر من ``exchange_rates`` ثم من حقل
   JSONB، ويُرفض التحويل إن لم يوجد سعر.

**لماذا تحليل مصدري جزئياً؟** ``api_routers`` تستورد
``api_routers.shared`` الذي يُقلع قاعدة البيانات عند الاستيراد؛ لذلك
تُقرأ أشجاره النحوية فقط. أما ``core.domain.funds`` فمجال نقي يُستورد
مباشرةً (اختبار حقيقي لسلوك ``FundTransfer.create``).

لا يلمس هذا الملف ``data/`` ولا أي قاعدة بيانات ولا أي خدمة شبكية.
"""

from __future__ import annotations

import ast
import pathlib
import unittest
from decimal import Decimal

from core.domain.funds.entities import FundTransfer
from core.domain.funds.value_objects import FundId, Money

ROOT = pathlib.Path(__file__).resolve().parents[1]
TAX_MODULE_PATH = ROOT / "core" / "bootstrap" / "modules" / "tax.py"
REPORTS_MODULE_PATH = ROOT / "core" / "bootstrap" / "modules" / "reports.py"
TAX_HANDLER_PATH = (
    ROOT / "core" / "application" / "handlers" / "reports" / "get_tax_report_handler.py"
)
REPORTS_ROUTER_PATH = ROOT / "api_routers" / "reports.py"
RECONCILIATION_PATH = ROOT / "api_routers" / "reconciliation.py"
FUNDS_SERVICE_PATH = ROOT / "core" / "application" / "funds" / "services.py"

TAX_MODULE_SRC = TAX_MODULE_PATH.read_text(encoding="utf-8")
REPORTS_MODULE_SRC = REPORTS_MODULE_PATH.read_text(encoding="utf-8")
TAX_HANDLER_SRC = TAX_HANDLER_PATH.read_text(encoding="utf-8")
REPORTS_ROUTER_SRC = REPORTS_ROUTER_PATH.read_text(encoding="utf-8")
RECONCILIATION_SRC = RECONCILIATION_PATH.read_text(encoding="utf-8")
FUNDS_SERVICE_SRC = FUNDS_SERVICE_PATH.read_text(encoding="utf-8")

TAX_MODULE_TREE = ast.parse(TAX_MODULE_SRC, filename=str(TAX_MODULE_PATH))
REPORTS_MODULE_TREE = ast.parse(REPORTS_MODULE_SRC, filename=str(REPORTS_MODULE_PATH))
TAX_HANDLER_TREE = ast.parse(TAX_HANDLER_SRC, filename=str(TAX_HANDLER_PATH))
REPORTS_ROUTER_TREE = ast.parse(REPORTS_ROUTER_SRC, filename=str(REPORTS_ROUTER_PATH))
RECONCILIATION_TREE = ast.parse(RECONCILIATION_SRC, filename=str(RECONCILIATION_PATH))
FUNDS_SERVICE_TREE = ast.parse(FUNDS_SERVICE_SRC, filename=str(FUNDS_SERVICE_PATH))

_FUNCS = (ast.FunctionDef, ast.AsyncFunctionDef)


# =============================================================================
# أدوات مساعدة (تحليل نصّي/AST — بلا استيراد وحدات مسارات API)
# =============================================================================


def _node(name: str, tree: ast.Module, kinds=_FUNCS):
    for node in ast.walk(tree):
        if isinstance(node, kinds) and node.name == name:
            return node
    raise AssertionError(f"العقدة {name} غير موجودة")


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


def _registered_names(tree: ast.Module) -> list:
    """أسماء كل التسجيلات في الحاوية (المعامل الأول لـ ``container.register``)."""
    names = []
    for call in _calls(tree, "register"):
        if not call.args:
            continue
        first = call.args[0]
        if isinstance(first, ast.Constant) and isinstance(first.value, str):
            names.append(first.value)
    return names


# =============================================================================
# 1. مالك واحد لمعالج تقرير الضرائب
# =============================================================================


class TaxHandlerOwnershipContract(unittest.TestCase):
    """التسجيل المكرر والميت لمعالج تقرير الضرائب أُزيل."""

    def test_tax_module_does_not_register_tax_report_handler(self):
        """وحدة الضرائب لم تعد تُسجّل get_tax_report_handler."""
        self.assertNotIn(
            "get_tax_report_handler",
            _registered_names(TAX_MODULE_TREE),
            "وحدة tax.py يجب ألّا تُسجّل get_tax_report_handler — المالك الوحيد هو reports.py",
        )

    def test_tax_module_does_not_reference_missing_class(self):
        """لا إشارة تنفيذية إلى الصنف غير الموجود GetTaxReportQueryHandler.

        نفحص شجرة AST لا النصّ: التعليق التوضيحي يذكر الاسم القديم ليشرح حذفه.
        """
        literals = [
            node.value
            for node in ast.walk(TAX_MODULE_TREE)
            if isinstance(node, ast.Constant) and isinstance(node.value, str)
        ]
        self.assertFalse(
            any("GetTaxReportQueryHandler" in value for value in literals),
            "لا يجوز أن يبقى مسار نصّي يشير إلى GetTaxReportQueryHandler في الكود",
        )
        self.assertFalse(
            any(
                node.id == "GetTaxReportQueryHandler"
                for node in ast.walk(TAX_MODULE_TREE)
                if isinstance(node, ast.Name)
            ),
            "لا يجوز أن يبقى اسم GetTaxReportQueryHandler كمعرّف في الكود",
        )

    def test_tax_module_registers_get_tax_report_query_once(self):
        """ربط GetTaxReportQuery لا يتكرر في وحدة الضرائب."""
        self.assertNotIn(
            'query_bus.register("GetTaxReportQuery"',
            TAX_MODULE_SRC,
            "ربط GetTaxReportQuery يجب أن يبقى في وحدة التقارير فقط",
        )

    def test_reports_module_is_single_owner(self):
        """وحدة التقارير تُسجّل المعالج مرة واحدة وتربط الاستعلام."""
        names = _registered_names(REPORTS_MODULE_TREE)
        self.assertEqual(
            names.count("get_tax_report_handler"),
            1,
            "يجب أن يُسجَّل get_tax_report_handler مرة واحدة في reports.py",
        )
        self.assertIn('query_bus.register("GetTaxReportQuery"', REPORTS_MODULE_SRC)

    def test_reports_module_registration_includes_uow(self):
        """التسجيل الحيّ يمرّر uow إلى المعالج (لقراءة الأرقام الحقيقية)."""
        for call in _calls(REPORTS_MODULE_TREE, "register"):
            if not call.args:
                continue
            first = call.args[0]
            if not (isinstance(first, ast.Constant) and first.value == "get_tax_report_handler"):
                continue
            deps = None
            for kw in call.keywords:
                if kw.arg == "dependencies":
                    deps = [elt.value for elt in kw.value.elts
                            if isinstance(elt, ast.Constant)]
            self.assertIsNotNone(deps, "تسجيل get_tax_report_handler بلا dependencies")
            self.assertIn("uow", deps, "uow مفقود من اعتماديات get_tax_report_handler")
            return
        self.fail("لم يُعثر على تسجيل get_tax_report_handler في reports.py")


# =============================================================================
# 2. تقرير الضرائب يقرأ أرقاماً حقيقية
# =============================================================================


class TaxReportRealNumbersContract(unittest.TestCase):
    """المعالج يقرأ من المستندات المرحّلة بدل الأصفار والرقم الوهمي 100."""

    def test_handler_no_longer_uses_placeholder_100(self):
        """الرقم الوهمي Decimal('100') أُزيل من المعالج."""
        self.assertNotIn("Decimal('100')", TAX_HANDLER_SRC)
        self.assertNotIn('Decimal("100")', TAX_HANDLER_SRC)

    def test_handler_has_uow_dependency(self):
        """المعالج يستقبل uow ويحفظه."""
        init = _node("__init__", TAX_HANDLER_TREE)
        params = [a.arg for a in init.args.args]
        self.assertIn("uow", params, "المعالج يجب أن يستقبل uow")
        self.assertIn("self._uow = uow", TAX_HANDLER_SRC)

    def test_handler_reads_sales_and_purchase_tax(self):
        """المعالج يقرأ من invoices و supplier_invoices بحالة posted."""
        self.assertIn("FROM invoices", TAX_HANDLER_SRC)
        self.assertIn("supplier_invoices", TAX_HANDLER_SRC)
        self.assertIn("status = 'posted'", TAX_HANDLER_SRC)

    def test_net_tax_is_collected_minus_paid(self):
        """صافي الضريبة = المحصّلة − المدفوعة."""
        self.assertIn("total_tax_collected - total_tax_paid", TAX_HANDLER_SRC)

    def test_raw_queries_are_guarded(self):
        """كل استعلام خام محمي بـ try/except فلا يُسقط التقرير كله."""
        for method_name in ("_read_sales_tax", "_read_purchase_tax"):
            node = _node(method_name, TAX_HANDLER_TREE)
            has_try = any(isinstance(sub, ast.Try) for sub in ast.walk(node))
            self.assertTrue(has_try, f"{method_name} يجب أن يكون محمياً بـ try/except")

    def test_response_shape_unchanged(self):
        """مفاتيح الردّ الخارجية كما هي."""
        text = TAX_HANDLER_SRC
        for key in (
            '"success"', '"report_type"', '"from_date"', '"to_date"', '"period"',
            '"data"', '"summary"', '"by_type"', '"rules"', '"generated_at"',
            '"total_taxable_sales"', '"total_tax_collected"', '"total_tax_paid"',
            '"net_tax_due"',
        ):
            self.assertIn(key, text, f"المفتاح {key} مفقود من ردّ تقرير الضرائب")
        self.assertIn('"tax"', text)

    def test_by_type_rows_keep_contract_keys(self):
        """صفوف by_type تُبقي المفاتيح الثلاثة نفسها."""
        for key in ("'tax_type'", "'total_amount'", "'total_tax'"):
            self.assertIn(key, TAX_HANDLER_SRC)


# =============================================================================
# 3. مسار تقرير الضرائب الجديد في واجهة التقارير
# =============================================================================


class TaxReportRouteContract(unittest.TestCase):
    """GET /api/reports/tax موجود ويستدعي المعالج عبر ناقل الاستعلامات."""

    def test_route_exists(self):
        self.assertIn('"/api/reports/tax"', REPORTS_ROUTER_SRC)

    def test_route_dispatches_query(self):
        node = _node("tax_report", REPORTS_ROUTER_TREE)
        source = ast.get_source_segment(REPORTS_ROUTER_SRC, node) or ""
        self.assertIn("GetTaxReportQuery", source)
        self.assertIn("query_bus", source)

    def test_route_has_defaults_and_permission(self):
        src = ast.get_source_segment(REPORTS_ROUTER_SRC, _node("tax_report", REPORTS_ROUTER_TREE)) or ""
        self.assertIn("from_date", src)
        self.assertIn("to_date", src)
        self.assertIn("require_permission", src)

    def test_route_guards_date_order(self):
        src = ast.get_source_segment(REPORTS_ROUTER_SRC, _node("tax_report", REPORTS_ROUTER_TREE)) or ""
        self.assertIn("from_date > to_date", src)


# =============================================================================
# 4. تقييم العملات في معاملة واحدة
# =============================================================================


class FxRevaluationSingleTransactionContract(unittest.TestCase):
    """المسار لم يعد يفتح uow ثانية ولا يبتلع فشل الترحيل."""

    def _route_source(self) -> str:
        node = _node("run_fx_revaluation", RECONCILIATION_TREE)
        return ast.get_source_segment(RECONCILIATION_SRC, node) or ""

    def test_no_command_bus_dispatch(self):
        """لا إنشاء/ترحيل عبر command_bus (نطاق جلسة مستقل غير ذرّي).

        نفحص النداءات الحقيقية لا النصّ: التعليق التوضيحي يذكر الاسم القديم.
        """
        src = self._route_source()
        self.assertNotIn('resolve("command_bus")', src)
        self.assertNotIn("command_bus.dispatch", src)
        self.assertNotIn("CreateJournalEntryCommand(", src)
        self.assertNotIn("PostJournalEntryCommand(", src)

    def test_single_uow_scope(self):
        """نطاق uow واحد فقط في المسار."""
        src = self._route_source()
        self.assertEqual(
            src.count("with bootstrap.uow()"),
            1,
            "يجب أن يبقى نطاق uow واحد فقط في مسار إعادة التقييم",
        )

    def test_posts_with_posting_engine_same_session(self):
        src = self._route_source()
        self.assertIn('resolve("posting_engine")', src)
        self.assertIn("engine._uow = uow", src)
        self.assertIn("commit=False", src)

    def test_posting_failure_is_honest(self):
        """فشل الترحيل يُرجع success=False مع rollback (لا ابتلاع)."""
        src = self._route_source()
        self.assertIn("uow.rollback()", src)
        self.assertIn("success=False", src)
        self.assertIn("not result.success", src)

    def test_single_commit(self):
        src = self._route_source()
        self.assertEqual(src.count("uow.commit()"), 1,
                         "يجب أن يكون هناك commit واحد فقط في المسار")

    def test_response_keys_unchanged(self):
        src = self._route_source()
        for key in ('"as_of_date"', '"base_currency"', '"entry_id"', '"is_posted"',
                    '"adjustments"', '"skipped"', '"total_fx_difference"'):
            self.assertIn(key, src, f"المفتاح {key} مفقود من ردّ إعادة التقييم")


# =============================================================================
# 5. سعر صرف حقيقي للتحويل بين الصناديق
# =============================================================================


class FundTransferExchangeRateContract(unittest.TestCase):
    """التحويل بين صناديق بعملتين مختلفتين لم يعد يستخدم سعراً وهمياً 1:1."""

    def test_transfer_no_longer_hardcodes_rate_one(self):
        self.assertNotIn("# سيتم استبداله بسعر حقيقي", FUNDS_SERVICE_SRC)
        self.assertNotIn("سعر ثابت", FUNDS_SERVICE_SRC)

    def test_transfer_looks_up_real_rate(self):
        node = _node("transfer", FUNDS_SERVICE_TREE)
        source = ast.get_source_segment(FUNDS_SERVICE_SRC, node) or ""
        self.assertIn("_lookup_exchange_rate", source)

    def test_lookup_reads_exchange_rates_table_and_jsonb(self):
        node = _node("_lookup_exchange_rate", FUNDS_SERVICE_TREE)
        source = ast.get_source_segment(FUNDS_SERVICE_SRC, node) or ""
        self.assertIn("exchange_rates", source)
        self.assertIn("currencies", source)

    def test_lookup_missing_rate_rejects_transfer(self):
        node = _node("transfer", FUNDS_SERVICE_TREE)
        source = ast.get_source_segment(FUNDS_SERVICE_SRC, node) or ""
        self.assertIn("exchange_rate is None", source)

    def test_domain_keeps_target_currency(self):
        """FundTransfer.create يحفظ عملة الهدف لا عملة المصدر."""
        transfer = FundTransfer.create(
            from_fund_id=FundId.generate(),
            to_fund_id=FundId.generate(),
            amount=Money(Decimal("100"), "USD"),
            exchange_rate=Decimal("2"),
            reason="اختبار",
            created_by="tester",
            to_currency="EUR",
        )
        self.assertEqual(transfer.to_currency, "EUR")
        self.assertEqual(transfer.converted_amount.currency, "EUR")
        self.assertEqual(transfer.converted_amount.amount, Decimal("200.00"))

    def test_domain_defaults_to_source_currency(self):
        """بلا to_currency تبقى عملة المصدر (بلا انحدار)."""
        transfer = FundTransfer.create(
            from_fund_id=FundId.generate(),
            to_fund_id=FundId.generate(),
            amount=Money(Decimal("50"), "USD"),
            exchange_rate=Decimal("1"),
            reason="اختبار",
            created_by="tester",
        )
        self.assertEqual(transfer.to_currency, "USD")
        self.assertEqual(transfer.converted_amount.amount, Decimal("50.00"))


if __name__ == "__main__":
    unittest.main()
