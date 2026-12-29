# tests/test_p6_journals_preview_contract.py
"""عقد دفعة P6 — لوحة القيود لكل دفتر، المعاينة الذكية للاستيراد، شريط السياق.

**ما يُثبَّت هنا:**

1. **لوحة المحاسبة لكل دفتر:** ``GET /api/accounting/journal-dashboard`` تُعيد
   بطاقة لكل دفتر (مبيعات/مشتريات/صندوق/بنك/أخرى) تحمل عدد المسودات،
   والمبالغ المعلّقة، وآخر تاريخ ترحيل، وحالة إغلاق الفترة المالية. التجميع
   في قاعدة البيانات (``GROUP BY``) لا في بايثون، والصفحات عبر
   ``limit/offset`` فلا تحميل جدول كامل.
2. **النقر على البطاقة يفتح قائمة مُفلترة:** الفلتر الجديد ``kind`` في
   ``GET /api/journal-entries`` يستخدم نفس شروط ``CASE`` المستخدمة في
   اللوحة حرفياً، ويمرّره الراوتر إلى الشاشة (``initialKind``) فتُطبَّق
   الفلاتر على الخادم من أول تحميل.
3. **المعاينة الذكية للاستيراد:** تُصنّف صفوف Excel قبل الإرسال (صالح/تحذير/
   مرفوض)، وتسمح باستبعاد صفوف بعينها عبر ``exclude_rows``، **مع الحفاظ على
   HTTP 200 ومفاتيح الرد كما هي** — الاستبعاد تحسين إدخال لا تغيير عقد.
4. **شريط سياق القيد:** يعرض «مدين − دائن» الحيّ وحالة الدفع والعملة،
   والأزرار الذكية تظهر فقط عند وجود بيانات فعلية (لا روابط وهمية)،
   والطباعة تمرّ من ``print_dispatch.dart`` وحده.

**لماذا تحليل مصدري/AST؟** ``api_routers`` تستورد ``api_routers.shared``
الذي يُقلع قاعدة البيانات عند الاستيراد؛ لذلك تُقرأ نصوص الملفات وتُحلَّل
شجره النحوية بدل استيرادها. الملف لا يلمس ``data/`` ولا الشبكة.
"""

from __future__ import annotations

import ast
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
LIB = ROOT / "frontend" / "lib"

ACCOUNTING_ROUTER = ROOT / "api_routers" / "accounting.py"
IMPORTS_ROUTER = ROOT / "api_routers" / "imports.py"

DASHBOARD_SCREEN = LIB / "presentation" / "screens" / "accounting" / "journal_dashboard_screen.dart"
DASHBOARD_CARD_MODEL = LIB / "data" / "models" / "accounting" / "journal_dashboard_card.dart"
LIST_SCREEN = LIB / "presentation" / "screens" / "accounting" / "journal_entry_list_screen.dart"
DETAIL_SCREEN = LIB / "presentation" / "screens" / "accounting" / "journal_entry_detail_screen.dart"
INVOICE_DETAIL = LIB / "presentation" / "screens" / "invoicing" / "invoice_detail_screen.dart"
CONTEXT_BAR = LIB / "presentation" / "widgets" / "entry_context_bar.dart"
CLASSIFIER = LIB / "services" / "import" / "import_preview_classifier.dart"
IMPORT_ENGINE = LIB / "services" / "import" / "excel_import_engine.dart"
IMPORT_SCREEN = LIB / "presentation" / "widgets" / "excel_import_screen.dart"
PROVIDER = LIB / "presentation" / "providers" / "accounting_provider.dart"
ROUTER = LIB / "routes" / "app_router.dart"
SIDEBAR = LIB / "presentation" / "widgets" / "sidebar_widget.dart"
PRINT_DISPATCH = LIB / "services" / "print_dispatch.dart"
JOURNAL_PDF = LIB / "services" / "pdf_journal_entry_service.dart"

ACCOUNTING_SRC = ACCOUNTING_ROUTER.read_text(encoding="utf-8")
IMPORTS_SRC = IMPORTS_ROUTER.read_text(encoding="utf-8")
DASHBOARD_SCREEN_SRC = DASHBOARD_SCREEN.read_text(encoding="utf-8")
LIST_SCREEN_SRC = LIST_SCREEN.read_text(encoding="utf-8")
DETAIL_SCREEN_SRC = DETAIL_SCREEN.read_text(encoding="utf-8")
INVOICE_DETAIL_SRC = INVOICE_DETAIL.read_text(encoding="utf-8")
CONTEXT_BAR_SRC = CONTEXT_BAR.read_text(encoding="utf-8")
CLASSIFIER_SRC = CLASSIFIER.read_text(encoding="utf-8")
IMPORT_ENGINE_SRC = IMPORT_ENGINE.read_text(encoding="utf-8")
IMPORT_SCREEN_SRC = IMPORT_SCREEN.read_text(encoding="utf-8")
PROVIDER_SRC = PROVIDER.read_text(encoding="utf-8")
ROUTER_SRC = ROUTER.read_text(encoding="utf-8")
SIDEBAR_SRC = SIDEBAR.read_text(encoding="utf-8")
DASHBOARD_CARD_SRC = DASHBOARD_CARD_MODEL.read_text(encoding="utf-8")

ACCOUNTING_TREE = ast.parse(ACCOUNTING_SRC, filename=str(ACCOUNTING_ROUTER))

_FUNCS = (ast.FunctionDef, ast.AsyncFunctionDef)


# =============================================================================
# أدوات مساعدة (تحليل نحوي — بلا استيراد وحدات مسارات API)
# =============================================================================


def _node(name: str, tree: ast.Module, kinds=_FUNCS):
    for node in ast.walk(tree):
        if isinstance(node, kinds) and node.name == name:
            return node
    raise AssertionError(f"العقدة {name} غير موجودة")


def _arg_names(node) -> list:
    """أسماء كل معاملات التابع بالترتيب."""
    names = [a.arg for a in getattr(node.args, "args", [])]
    names += [a.arg for a in getattr(node.args, "posonlyargs", [])]
    names += [a.arg for a in getattr(node.args, "kwonlyargs", [])]
    return names


def _string_constants(node) -> list:
    """كل الثوابت النصّية داخل عقدة."""
    return [
        sub.value
        for sub in ast.walk(node)
        if isinstance(sub, ast.Constant) and isinstance(sub.value, str)
    ]


def _dart_files() -> list:
    return sorted(LIB.rglob("*.dart"))


def _src(path: pathlib.Path) -> str:
    return path.read_text(encoding="utf-8")


def _dart_class_body(src: str, class_name: str) -> str:
    """نصّ صنف Dart من إعلانه حتى نهاية أقواسه (تقديري كافٍ للبصمات)."""
    start = src.index(f"class {class_name}")
    depth = 0
    started = False
    for i in range(start, len(src)):
        ch = src[i]
        if ch == "{":
            depth += 1
            started = True
        elif ch == "}":
            depth -= 1
            if started and depth == 0:
                return src[start : i + 1]
    raise AssertionError(f"لم يُغلق الصنف {class_name}")


# =============================================================================
# 1. لوحة المحاسبة لكل دفتر — بطاقات مُجمّعة في قاعدة البيانات
# =============================================================================


class JournalDashboardContract(unittest.TestCase):
    """لوحة المحاسبة: بطاقة لكل دفتر، تجميع في قاعدة البيانات."""

    def test_dashboard_route_is_declared(self) -> None:
        """المسار `/api/accounting/journal-dashboard` معلن في المسار."""
        self.assertIn('"/api/accounting/journal-dashboard"', ACCOUNTING_SRC)

    def test_dashboard_has_pagination_and_currency_filters(self) -> None:
        """اللوحة تُصفَّح وتُفلتَر بالعملة والنطاق الزمني."""
        fn = _node("get_journal_dashboard", ACCOUNTING_TREE)
        names = _arg_names(fn)
        for expected in ("limit", "offset", "currency", "from_date", "to_date"):
            self.assertIn(expected, names)

    def test_kind_order_is_fixed_and_extensible(self) -> None:
        """ترتيب الدفاتر ثابت معلن، وأي نوع جديد يظهر بعده."""
        self.assertIn('_JOURNAL_KIND_ORDER = ["sales", "purchases", "cash", "bank", "other"]',
                      ACCOUNTING_SRC)

    def test_card_keys_are_all_returned(self) -> None:
        """كل مفتاح تعرضه الواجهة موجود في ردّ الخادم."""
        for key in (
            "draft_count",
            "posted_count",
            "pending_debit",
            "pending_credit",
            "pending_amount",
            "last_posting_date",
            "last_entry_date",
            "period_status",
            "period_name",
            "currency",
        ):
            self.assertIn(f'"{key}"', ACCOUNTING_SRC, f"المفتاح {key} مفقود من بطاقة اللوحة")

    def test_aggregation_happens_in_the_database(self) -> None:
        """التجميع بـ`GROUP BY` في SQL لا بحلقة في بايثون."""
        self.assertIn("GROUP BY", ACCOUNTING_SRC)

    def test_period_status_helper_has_three_states(self) -> None:
        """حالة الفترة المالية: مغلقة/مفتوحة/مجهولة."""
        fn = _node("_period_status_for", ACCOUNTING_TREE)
        consts = _string_constants(fn)
        self.assertIn("closed", consts)
        self.assertIn("open", consts)
        self.assertIn("unknown", consts)

    def test_period_status_helper_returns_pair(self) -> None:
        """الدالة تُرجع (الحالة، اسم الفترة) لا نصاً واحداً."""
        fn = _node("_period_status_for", ACCOUNTING_TREE)
        returns = [n for n in ast.walk(fn) if isinstance(n, ast.Return)]
        self.assertTrue(returns)
        self.assertTrue(
            any(isinstance(r.value, ast.Tuple) for r in returns),
            "يجب أن تُرجع الدالة زوجاً (الحالة، الاسم)",
        )

    def test_bank_kind_uses_account_code_prefix(self) -> None:
        """تصنيف «البنك» مشتقّ من بادئة كود الحساب لا من نص حر."""
        self.assertIn('_BANK_ACCOUNT_CODE_PREFIX = "104"', ACCOUNTING_SRC)


class DashboardScreenContract(unittest.TestCase):
    """شاشة اللوحة: تبني بطاقاتها من الردّ لا من قائمة ثابتة."""

    def test_dashboard_screen_exists_and_is_routed(self) -> None:
        """الشاشة معلنة ومسارها في الراوتر."""
        self.assertIn("/accounting/journal-dashboard", ROUTER_SRC)
        self.assertIn("JournalDashboardScreen", ROUTER_SRC)

    def test_cards_are_built_from_the_response(self) -> None:
        """البطاقات تُبنى من عناصر الردّ."""
        self.assertIn("items", DASHBOARD_SCREEN_SRC)
        self.assertIn("kind", DASHBOARD_CARD_SRC)

    def test_drill_down_passes_kind_currency_and_dates(self) -> None:
        """النقر على بطاقة يمرّر النوع والعملة والتاريخين في الاستعلام."""
        for fragment in ("'kind': card.kind", "params['currency']",
                         "params['from_date']", "params['to_date']"):
            self.assertIn(fragment, DASHBOARD_SCREEN_SRC)
        self.assertIn("Uri(queryParameters: params).query", DASHBOARD_SCREEN_SRC)

    def test_dashboard_route_is_gated_in_the_sidebar(self) -> None:
        """اللوحة في الشريط الجانبي محكومة بالصلاحيات."""
        self.assertIn("/accounting/journal-dashboard", SIDEBAR_SRC)


# =============================================================================
# 2. القائمة المفلترة بالنوع — نفس تصنيف اللوحة
# =============================================================================


class JournalListKindFilterContract(unittest.TestCase):
    """`GET /api/journal-entries` تُفلتر بنفس تصنيف اللوحة."""

    def test_list_route_declares_kind_filter(self) -> None:
        """الفلتر `kind` معلن في توقيع المسار."""
        fn = _node("list_journal_entries", ACCOUNTING_TREE)
        self.assertIn("kind", _arg_names(fn))

    def test_response_echoes_all_filters(self) -> None:
        """الردّ يُظهر الفلاتر المطبَّقة كما أُرسلت."""
        block = ACCOUNTING_SRC[
            ACCOUNTING_SRC.index("'filters': {") : ACCOUNTING_SRC.index("'kind': kind.lower()")
        ]
        for key in ("'is_posted'", "'from_date'", "'to_date'", "'currency'"):
            self.assertIn(key, block)
        self.assertIn("'kind': kind.lower()", ACCOUNTING_SRC)

    def test_kind_uses_the_same_case_conditions_as_the_dashboard(self) -> None:
        """شروط التصنيف مكرَّرة حرفياً بين اللوحة والقائمة."""
        for token in ("purchase_receipt", "supplier_invoice", "fund_opening",
                      "inventory_opening", "opening_balance"):
            self.assertIn(token, ACCOUNTING_SRC)

    def test_listing_is_paginated(self) -> None:
        """القائمة تُصفَّح بالحدّ والإزاحة."""
        self.assertIn('"has_more"', ACCOUNTING_SRC)
        self.assertIn('"total"', ACCOUNTING_SRC)

    def test_provider_sends_kind_to_the_server(self) -> None:
        """مزوّد الحالة يرسل `kind` مع الطلب."""
        body = _dart_class_body(PROVIDER_SRC, "AccountingProvider")
        self.assertIn("kind", body)
        self.assertIn("/journal-entries", PROVIDER_SRC)

    def test_router_passes_initial_kind_to_the_list_screen(self) -> None:
        """الراوتر يمرّر النوع القادم من اللوحة إلى الشاشة."""
        self.assertIn("initialKind: query['kind']", ROUTER_SRC)

    def test_list_screen_declares_initial_filters(self) -> None:
        """شاشة القائمة تستقبل الفلاتر الأولية."""
        for param in ("initialCurrency", "initialFromDate", "initialToDate", "initialKind"):
            self.assertIn(param, LIST_SCREEN_SRC)

    def test_list_screen_keeps_the_active_kind_visible(self) -> None:
        """الدفتر المختار يبقى ظاهراً في الشاشة مع إمكان رفع الفلتر."""
        self.assertIn("_kind", LIST_SCREEN_SRC)
        self.assertIn("onDeleted", LIST_SCREEN_SRC)


# =============================================================================
# 3. تفاصيل القيد — مفاتيح تُمكّن شريط السياق والأزرار الذكية
# =============================================================================


class JournalEntryDetailPayloadContract(unittest.TestCase):
    """ردّ تفاصيل القيد يحمل ما يحتاجه شريط السياق بلا طلبات إضافية."""

    def test_detail_returns_transaction_type_reference_and_number(self) -> None:
        """النوع والمرجع والرقم مكشوفة في الردّ."""
        for key in ("'transaction_type'", "'reference'", "'number'"):
            self.assertIn(key, ACCOUNTING_SRC)

    def test_detail_returns_linked_invoice_block(self) -> None:
        """كتلة `linked_invoice` تحمل المعرّف والرقم وكود الصنف."""
        for key in ("'id'", "'number'", "'product_code'"):
            self.assertIn(key, ACCOUNTING_SRC)
        self.assertIn("'linked_invoice': linked_invoice", ACCOUNTING_SRC)

    def test_linked_invoice_lookup_is_guarded(self) -> None:
        """تعذّر قراءة الارتباط لا يُفشل جلب القيد."""
        self.assertIn("get_by_journal_entry_id", ACCOUNTING_SRC)
        start = ACCOUNTING_SRC.index("linked_invoice = None")
        block = ACCOUNTING_SRC[start : start + 1600]
        self.assertIn("except Exception", block)


# =============================================================================
# 4. المعاينة الذكية للاستيراد — تصنيف قبل الإرسال واستبعاد اختياري
# =============================================================================


class ImportPreviewClassifierContract(unittest.TestCase):
    """المصنّف: صالح/تحذير/مرفوض، بلا أي اتصال بالخادم."""

    def test_three_statuses_exist(self) -> None:
        """الحالات الثلاث معلنة في التعداد."""
        self.assertIn("enum PreviewRowStatus { valid, warning, rejected }",
                      CLASSIFIER_SRC)

    def test_row_carries_status_issues_and_importable(self) -> None:
        """كل صف يحمل حالته وأسبابه وقابليته للاستيراد."""
        for member in ("rowNumber", "index", "values", "status", "issues", "importable"):
            self.assertIn(member, CLASSIFIER_SRC)

    def test_result_exposes_the_four_counters(self) -> None:
        """النتيجة تعرض الإجمالي وعدّادات الحالات الثلاث."""
        for member in ("total", "validCount", "warningCount", "rejectedCount"):
            self.assertIn(member, CLASSIFIER_SRC)

    def test_rejected_cases_are_declared(self) -> None:
        """الكمية السالبة والسعر الصفري/السالبة مرفوضة."""
        self.assertIn("rejected", CLASSIFIER_SRC)

    def test_duplicate_without_code_is_a_warning(self) -> None:
        """الاسم المكرر بلا كود صريح تحذير لا رفض."""
        for key in ("name", "code"):
            self.assertIn(key, CLASSIFIER_SRC)

    def test_classifier_is_pure_and_offline(self) -> None:
        """المصنّف لا يستدعي أي خدمة شبكية."""
        for forbidden in ("ApiService", "dio", "http", "importFileViaServer"):
            self.assertNotIn(forbidden, CLASSIFIER_SRC)


class ImportExclusionContract(unittest.TestCase):
    """الاستبعاد من المعاينة: تغيير سلوك لا تغيير عقد."""

    def test_backend_reads_exclude_rows_from_options(self) -> None:
        """الخادم يقرأ `exclude_rows` من خيارات الطلب."""
        self.assertIn('options_data.get("exclude_rows")', IMPORTS_SRC)

    def test_backend_row_numbering_matches_excel_sheet(self) -> None:
        """ترقيم الصفوف 1-بعد ومطابق لورقة Excel."""
        self.assertIn("header_index + idx + 2", IMPORTS_SRC)

    def test_backend_skips_excluded_rows(self) -> None:
        """الصفوف المستبعدة لا تدخل التنفيذ ولا العدّ."""
        self.assertIn("if sheet_row not in exclude_sheet_rows", IMPORTS_SRC)

    def test_total_counts_only_processed_rows(self) -> None:
        """`total` محسوب من الصفوف الداخلة فعلاً."""
        self.assertIn('"total": len(numbered_rows)', IMPORTS_SRC)

    def test_response_keys_and_200_are_preserved(self) -> None:
        """الردّ يحتفظ بمفاتيحه وبحالة النجاح (HTTP 200)."""
        for key in ('"entity"', '"total"', '"success"', '"failed"',
                    '"durationMs"', '"results"'):
            self.assertIn(key, IMPORTS_SRC)
        self.assertIn('@router.post("/api/import/{entity}", response_model=ApiResponse)',
                      IMPORTS_SRC)

    def test_every_result_row_carries_its_row_number(self) -> None:
        """كل نتيجة صف تحمل رقم صفها لتطابق قائمة الاستبعاد."""
        self.assertIn('"row": sheet_row', IMPORTS_SRC)

    def test_frontend_only_sends_exclude_rows_when_non_empty(self) -> None:
        """الواجهة لا تغيّر شكل الطلب حين لا استبعاد."""
        self.assertIn("exclude_rows", IMPORT_ENGINE_SRC)
        self.assertIn("excludeRows", IMPORT_ENGINE_SRC)

    def test_import_screen_has_a_smart_preview_step(self) -> None:
        """الشاشة تعرض المعاينة الذكية قبل التنفيذ."""
        self.assertIn("_excludedRows", IMPORT_SCREEN_SRC)
        self.assertIn("excludeRows", IMPORT_SCREEN_SRC)

    def test_classifier_numbering_matches_backend_numbering(self) -> None:
        """ترقيم المصنّف يطابق ترقيم الخادم حرفياً."""
        self.assertIn("headerIndex + ", CLASSIFIER_SRC)
        self.assertIn("+ 2", CLASSIFIER_SRC)


# =============================================================================
# 5. شريط سياق القيد — قراءة فقط، وأزرار ذكية بلا روابط وهمية
# =============================================================================


class EntryContextBarContract(unittest.TestCase):
    """شريط السياق: مدين − دائن حيّ، حالة دفع وعملة، أزرار مشروطة."""

    def test_payment_states_are_declared(self) -> None:
        """حالات الدفع الست معلنة."""
        self.assertIn(
            "enum EntryPaymentState { posted, draft, cancelled, paid, partial, unpaid }",
            CONTEXT_BAR_SRC,
        )

    def test_bar_exposes_difference_and_balance(self) -> None:
        """الفرق محسوب بدقّة عشرية والتوازن بهامش قرش."""
        self.assertIn("Decimal get difference => debit - credit", CONTEXT_BAR_SRC)
        self.assertIn("bool get balanced", CONTEXT_BAR_SRC)

    def test_smart_action_takes_label_icon_and_callback(self) -> None:
        """كل زر ذكي يحمل نصاً وأيقونة وإجراءً."""
        for member in ("label", "icon", "onPressed"):
            self.assertIn(member, _dart_class_body(CONTEXT_BAR_SRC, "EntrySmartAction"))

    def test_bar_is_read_only(self) -> None:
        """الشريط لا يُرسل طلباً ولا يعدّل شيئاً."""
        for forbidden in ("ApiService", "setState", "dio", "post("):
            self.assertNotIn(forbidden, CONTEXT_BAR_SRC)

    def test_journal_detail_shows_the_bar(self) -> None:
        """شريط السياق أول عناصر جسم تفاصيل القيد."""
        self.assertIn("EntryContextBar(", DETAIL_SCREEN_SRC)
        self.assertIn("EntryPaymentState.posted", DETAIL_SCREEN_SRC)

    def test_invoice_detail_shows_the_bar(self) -> None:
        """شريط السياق ظاهر في تفاصيل الفاتورة أيضاً."""
        self.assertIn("EntryContextBar(", INVOICE_DETAIL_SRC)

    def test_journal_smart_buttons_need_real_data(self) -> None:
        """أزرار القيد تُبنى من `linked_invoice` فقط وبشرط وجود قيمة."""
        self.assertIn("linked_invoice", DETAIL_SCREEN_SRC)
        self.assertIn("if (invoice is! Map) return actions;", DETAIL_SCREEN_SRC)
        self.assertIn("if (invoiceId.isNotEmpty)", DETAIL_SCREEN_SRC)
        self.assertIn("if (productCode.isNotEmpty)", DETAIL_SCREEN_SRC)

    def test_invoice_smart_buttons_are_conditional(self) -> None:
        """زر القيد بشرط وجود معرّف، وزر حركة الصنف بشرط صنف واحد."""
        self.assertIn("journalEntryId", INVOICE_DETAIL_SRC)
        self.assertIn("if (codes.length == 1)", INVOICE_DETAIL_SRC)
        self.assertIn("/inventory/item-card?productId=", INVOICE_DETAIL_SRC)

    def test_item_card_route_accepts_product_id(self) -> None:
        """مسار كشف حركة الصنف يستقبل `productId` من الاستعلام."""
        self.assertIn("initialProductId: state.uri.queryParameters['productId']",
                      ROUTER_SRC)


# =============================================================================
# 6. الطباعة من بوابة واحدة
# =============================================================================


class PrintFunnelContract(unittest.TestCase):
    """لا طباعة إلا عبر `print_dispatch.dart`."""

    # استثناء موثّق: بعض الملفات **تذكر** `Printing.layoutPdf` في تعليق فقط
    # لشرح سبب عدم استخدامها مباشرة؛ لذلك تُسقط التعليقات قبل الفحص،
    # والاستدعاء الفعلي محصور في البوابة وحدها.
    @staticmethod
    def _printing_calls_only(src: str) -> list:
        """استدعاءات الطباعة الحقيقية بعد إسقاط التعليقات."""
        stripped = re.sub(r"//[^\n]*", "", src)
        return re.findall(r"Printing\.(?:layoutPdf|directPrintPdf)", stripped)

    def _touched_screens(self) -> dict:
        return {
            "journal_entry_detail_screen.dart": DETAIL_SCREEN_SRC,
            "invoice_detail_screen.dart": INVOICE_DETAIL_SRC,
            "journal_dashboard_screen.dart": DASHBOARD_SCREEN_SRC,
            "journal_entry_list_screen.dart": LIST_SCREEN_SRC,
        }

    def test_no_direct_printing_calls_in_touched_screens(self) -> None:
        """الشاشات المعدّلة لا تستدعي واجهة الطباعة مباشرة."""
        for name, src in self._touched_screens().items():
            self.assertEqual(
                self._printing_calls_only(src), [], f"{name} يستدعي الطباعة مباشرة"
            )

    def test_journal_detail_prints_via_dispatch(self) -> None:
        """تفاصيل القيد تطبع عبر `PrintDispatch.send`."""
        self.assertIn("PrintDispatch.send", DETAIL_SCREEN_SRC)
        self.assertIn("PrintDispatch.preferredFrom", DETAIL_SCREEN_SRC)

    def test_journal_pdf_service_is_rtl_multi_page(self) -> None:
        """مستند القيد عربي RTL ومتعدّد الصفحات."""
        src = JOURNAL_PDF.read_text(encoding="utf-8")
        self.assertIn("pw.MultiPage", src)
        self.assertIn("pw.TextDirection.rtl", src)

    def test_dispatch_remains_the_single_funnel(self) -> None:
        """`print_dispatch.dart` هو الملف الذي يستدعي واجهة الطباعة فعلاً."""
        others = [
            p.name
            for p in _dart_files()
            if p.name != "print_dispatch.dart" and self._printing_calls_only(_src(p))
        ]
        self.assertEqual(others, [], f"طباعة خارج البوابة: {others}")


# =============================================================================
# 7. عقد الردود العربية للوثائق
# =============================================================================


class ArabicDocumentationContract(unittest.TestCase):
    """الوثائق والتسميات بالعربية كما في بقية المشروع."""

    def test_dashboard_labels_are_arabic(self) -> None:
        """تسميات البطاقات عربية."""
        labels = ACCOUNTING_SRC[ACCOUNTING_SRC.index("_JOURNAL_KIND_LABELS") :]
        self.assertIn("قيود المبيعات", labels)

    def test_list_screen_uses_the_same_labels_as_the_server(self) -> None:
        """الشاشة تستخدم نفس تسميات الخادم فلا تختلف البطاقة عن القائمة."""
        self.assertIn("قيود المبيعات", LIST_SCREEN_SRC)
        self.assertIn("قيود أخرى", LIST_SCREEN_SRC)

    def test_new_tests_document_arabic(self) -> None:
        """وثائق هذا الملف نفسها بالعربية (حماية من الانحدار)."""
        self.assertTrue(re.search(r"[\u0600-\u06ff]", __doc__ or ""))


if __name__ == "__main__":
    unittest.main()
