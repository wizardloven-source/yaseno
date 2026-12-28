# tests/test_opening_stock_p1_contract.py
"""عقد P1-7 — الرصيد الافتتاحي للمخزون: حركة **و** قيد في معاملة واحدة.

**الثغرة التي يسدّها هذا البند:** كان يمكن كتابة كمية افتتاحية للمخزون بلا أي
حركة مخزون ولا قيد محاسبي مقابل (``_create_product`` في ``api_routers/imports.py``
يضبط ``stock_quantity`` مباشرةً). النتيجة مخزون في الميزان بلا طرف مقابل ⇒
ميزان مراجعة لا يتوازن وتكلفة بضاعة بلا مصدر.

**العقد المثبَّت هنا:**

1. أمر ``RecordOpeningStockCommand`` موجود ومُصدَّر، والمسار يبنيه ويُرسله عبر
   ناقل الأوامر (لا كتابة مباشرة على البطاقة).
2. المعالج ``RecordOpeningStockHandler`` يُنشئ حركة واردة
   (``ADJUSTMENT_IN`` بمرجع ``opening_balance``) **ويُرحّل** قيداً محاسبياً
   (مدين 1030 / دائن حساب افتتاحي) بـ ``commit=False`` داخل معاملة UoW واحدة،
   ويتراجع عند فشل الترحيل.
3. مفتاح التفرّد ``opening:{type}:{id}:{location|-}`` لا يتجاوز 100 حرف
   (سقف ``reference_id``)، والتكرار ⇒ 409.
4. الفهرس الفريد الجزئي ``ux_sm_opening_balance`` في نموذج ORM وفي المهاجر
   ``m506`` المستدعى من الإقلاع.
5. المسار: 403 fail-closed، 409 للتكرار، 422 للكمية/التكلفة/العملة غير
   الصالحة، و``except HTTPException: raise`` قبل التحويلات.

**لماذا تحليل مصدري؟** ``api_routers.inventory`` يستورد ``api_routers.shared``
الذي يُقلع قاعدة البيانات عند الاستيراد؛ لذلك تُقرأ أشجاره النحوية فقط.
"""

from __future__ import annotations

import ast
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
INVENTORY_ROUTER_PATH = ROOT / "api_routers" / "inventory.py"
COMMANDS_PATH = ROOT / "core" / "application" / "inventory" / "commands.py"
HANDLER_PATH = (
    ROOT / "core" / "application" / "handlers" / "inventory"
    / "opening_stock_handler.py"
)
MODULE_PATH = ROOT / "core" / "bootstrap" / "modules" / "inventory.py"
MODEL_PATH = (
    ROOT / "core" / "infrastructure" / "db" / "models" / "inventory_models.py"
)
MIGRATION_PATH = (
    ROOT / "core" / "infrastructure" / "db" / "migrations"
    / "m506_opening_stock_unique.py"
)
STARTUP_PATH = ROOT / "core" / "bootstrap" / "startup.py"


def _tree(path: pathlib.Path) -> ast.Module:
    return ast.parse(path.read_text(encoding="utf-8"), filename=str(path))


INVENTORY_SRC = INVENTORY_ROUTER_PATH.read_text(encoding="utf-8")
INVENTORY_TREE = ast.parse(INVENTORY_SRC, filename=str(INVENTORY_ROUTER_PATH))
COMMANDS_SRC = COMMANDS_PATH.read_text(encoding="utf-8")
COMMANDS_TREE = ast.parse(COMMANDS_SRC, filename=str(COMMANDS_PATH))
HANDLER_SRC = HANDLER_PATH.read_text(encoding="utf-8")
HANDLER_TREE = ast.parse(HANDLER_SRC, filename=str(HANDLER_PATH))
MODULE_SRC = MODULE_PATH.read_text(encoding="utf-8")
MODULE_TREE = ast.parse(MODULE_SRC, filename=str(MODULE_PATH))
MODEL_SRC = MODEL_PATH.read_text(encoding="utf-8")
MODEL_TREE = ast.parse(MODEL_SRC, filename=str(MODEL_PATH))
MIGRATION_SRC = MIGRATION_PATH.read_text(encoding="utf-8")
MIGRATION_TREE = ast.parse(MIGRATION_SRC, filename=str(MIGRATION_PATH))
STARTUP_SRC = STARTUP_PATH.read_text(encoding="utf-8")
STARTUP_TREE = ast.parse(STARTUP_SRC, filename=str(STARTUP_PATH))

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
# 1. الأمر — RecordOpeningStockCommand
# =============================================================================


class RecordOpeningStockCommandTest(unittest.TestCase):
    """الأمر موجود، مُصدَّر، ويحمل الحقول اللازمة للحركة والقيد."""

    def setUp(self) -> None:
        self.command = _class("RecordOpeningStockCommand", COMMANDS_TREE)

    def test_command_is_frozen_dataclass(self) -> None:
        decorators = [ast.unparse(d) for d in self.command.decorator_list]
        self.assertTrue(
            any("dataclass" in d for d in decorators),
            "الأمر يجب أن يكون dataclass",
        )
        self.assertTrue(
            any("frozen=True" in d for d in decorators),
            "أوامر المخزون frozen (immutable)",
        )

    def test_command_fields_cover_movement_and_cost(self) -> None:
        fields = {
            node.target.id
            for node in self.command.body
            if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name)
        }
        for required in ("entity_type", "entity_id", "quantity", "unit_cost", "currency"):
            self.assertIn(required, fields, f"الأمر يجب أن يحمل الحقل {required}")

    def test_command_declares_entity_property(self) -> None:
        props = [
            node.name for node in self.command.body
            if isinstance(node, _FUNCS) and node.name == "entity"
        ]
        self.assertIn("entity", props, "الأمر يجب أن يُعلن الخاصية entity")

    def test_command_is_exported(self) -> None:
        exports = None
        for node in COMMANDS_TREE.body:
            if isinstance(node, ast.Assign) and any(
                isinstance(t, ast.Name) and t.id == "__all__" for t in node.targets
            ):
                exports = [
                    e.value for e in getattr(node.value, "elts", [])
                    if isinstance(e, ast.Constant)
                ]
        self.assertIsNotNone(exports, "commands.py يجب أن يُعلن __all__")
        self.assertIn(
            "RecordOpeningStockCommand", exports,
            "الأمر يجب أن يكون مُصدَّراً في __all__",
        )


# =============================================================================
# 2. المعالج — حركة + قيد في معاملة واحدة
# =============================================================================


class RecordOpeningStockHandlerTest(unittest.TestCase):
    """المعالج يُنشئ الحركة **ويُرحّل** القيد، ويتراجع عند الفشل."""

    def setUp(self) -> None:
        self.handler = _class("RecordOpeningStockHandler", HANDLER_TREE)
        self.handle = _function("handle", HANDLER_TREE)
        self.handle_text = _source_of(self.handle, HANDLER_SRC)

    def test_handler_accepts_uow_stock_service_and_posting_engine(self) -> None:
        init = None
        for node in self.handler.body:
            if isinstance(node, ast.FunctionDef) and node.name == "__init__":
                init = node
        self.assertIsNotNone(init, "المعالج يجب أن يُعرّف __init__")
        params = [a.arg for a in init.args.args]
        for required in ("uow", "stock_service", "posting_engine"):
            self.assertIn(required, params, f"__init__ يجب أن يقبل {required}")

    def test_handler_runs_inside_one_uow_transaction(self) -> None:
        withs = [
            node for node in ast.walk(self.handle)
            if isinstance(node, ast.With)
        ]
        self.assertTrue(withs, "handle يجب أن يعمل داخل سياق with self._uow")
        self.assertIn("with self._uow", self.handle_text,
                      "المعاملة يجب أن تكون سياق UoW المتعقّب")

    def test_handler_rebinds_service_repository_to_current_uow(self) -> None:
        self.assertIn(
            "_stock_service._repo = self._uow.stock_movements",
            self.handle_text,
            "الخدمة المفردة يجب أن تُربط بمستودع جلسة الـ UoW الحالية "
            "(وإلا تُكتب الحركة في جلسة أخرى فلا تكون في المعاملة نفسها)",
        )

    def test_inbound_movement_uses_adjustment_in_and_opening_balance(self) -> None:
        inbound = [
            call for call in _calls(self.handle, "create_inbound_movement")
        ]
        self.assertTrue(inbound, "يجب إنشاء حركة واردة عبر create_inbound_movement")
        call = inbound[0]
        self.assertIsNotNone(_kw(call, "quantity"), "الكمية إلزامية")
        self.assertIsNotNone(_kw(call, "unit_cost"), "تكلفة الوحدة إلزامية")
        self.assertIsNotNone(_kw(call, "reference_type"), "نوع المرجع إلزامي")
        self.assertIsNotNone(_kw(call, "reference_id"), "مرجع التفرّد إلزامي")
        self.assertIn(
            "ADJUSTMENT_IN", ast.unparse(_kw(call, "movement_type")),
            "نوع الحركة يجب أن يكون ADJUSTMENT_IN (P1-7: بلا تعديل enum)",
        )
        self.assertIn(
            "OPENING_REFERENCE_TYPE", ast.unparse(_kw(call, "reference_type")),
            "نوع المرجع يجب أن يكون opening_balance",
        )

    def test_opening_reference_type_constant_is_opening_balance(self) -> None:
        self.assertIn('OPENING_REFERENCE_TYPE = "opening_balance"', HANDLER_SRC,
                      "ثابت نوع المرجع يجب أن يكون opening_balance")

    def test_reference_id_length_is_capped(self) -> None:
        self.assertIn("OPENING_REFERENCE_MAX_LEN = 100", HANDLER_SRC,
                      "سقف reference_id في stock_movements هو 100 حرف")
        self.assertIn("len(reference_id) > OPENING_REFERENCE_MAX_LEN",
                      self.handle_text,
                      "المعالج يجب أن يرفض المفاتيح الأطول من السقف قبل الإدراج")

    def test_reference_id_includes_location_or_dash(self) -> None:
        ref_func = _function("opening_reference_id", HANDLER_TREE)
        ref_text = _source_of(ref_func, HANDLER_SRC)
        self.assertIn("opening:", ref_text, "المفتاح يبدأ بـ opening:")
        self.assertIn("location or '-'", ref_text,
                      "المخزن جزء من المفتاح (وإلا منع صنفاً في مخزنين)")

    def test_duplicate_is_checked_before_insert(self) -> None:
        duplicate = _function("_opening_movement_exists", HANDLER_TREE)
        dup_text = _source_of(duplicate, HANDLER_SRC)
        self.assertIn("reference_type = :rtype", dup_text)
        self.assertIn("reference_id = :rid", dup_text)
        self.assertIn("_opening_movement_exists", self.handle_text,
                      "المعالج يجب أن يفحص التكرار قبل الإدراج")
        self.assertIn("DuplicateOpeningStockError", self.handle_text,
                      "التكرار يجب أن يرفع DuplicateOpeningStockError")

    def test_posting_engine_posts_with_commit_false(self) -> None:
        post_calls = _calls(HANDLER_TREE, "post")
        self.assertTrue(post_calls, "القيد يجب أن يُرحَّل عبر محرّك الترحيل")
        found = False
        for call in post_calls:
            commit = _kw(call, "commit")
            if commit is not None and ast.unparse(commit) == "False":
                found = True
        self.assertTrue(found,
                        "الترحيل يجب أن يكون commit=False (معاملة واحدة مع الحركة)")

    def test_journal_entry_is_balanced_and_uses_1030(self) -> None:
        self.assertIn('INVENTORY_ACCOUNT_CODE = "1030"', HANDLER_SRC,
                      "الحساب المدين هو 1030 المخزون")
        build = _calls(HANDLER_TREE, "JournalEntry")
        self.assertTrue(build, "القيد يُبنى كـ JournalEntry")
        entry_text = _source_of(build[0], HANDLER_SRC)
        self.assertIn("INVENTORY_ACCOUNT_CODE", entry_text,
                      "سطر المدين على 1030")
        self.assertIn("offset_code", entry_text,
                      "سطر الدائن على حساب الطرف المقابل")
        self.assertIn("transaction_type=\"inventory_opening\"", entry_text,
                      "نوع المعاملة inventory_opening")
        line_calls = _calls(build[0], "JournalLine")
        self.assertEqual(len(line_calls), 2,
                         "قيد الرصيد الافتتاحي سطران متوازنان (مدين/دائن)")
        debits = [c for c in line_calls if _kw(c, "debit") is not None]
        credits = [c for c in line_calls if _kw(c, "credit") is not None]
        self.assertEqual(len(debits), 2)
        self.assertEqual(len(credits), 2)

    def test_offset_account_lookup_prefers_opening_then_equity(self) -> None:
        lookup = _function("_find_opening_offset_account", HANDLER_TREE)
        lookup_text = _source_of(lookup, HANDLER_SRC)
        self.assertIn("opening", lookup_text, "يبحث عن حساب اسمه افتتاحي")
        self.assertIn("account_type = 'equity'", lookup_text,
                      "وإلا أول حساب من نوع equity")

    def test_engine_repositories_are_bound_to_current_uow(self) -> None:
        self.assertIn("engine._uow = self._uow", HANDLER_SRC,
                      "المحرّك يجب أن يعمل في جلسة الـ UoW الحالية")

    def test_posting_failure_rolls_back_and_raises(self) -> None:
        post_entry = _function("_post_opening_entry", HANDLER_TREE)
        post_text = _source_of(post_entry, HANDLER_SRC)
        self.assertIn("result.success", post_text,
                      "فشل الترحيل يجب أن يُفحص (لا يُفترض النجاح)")
        self.assertIn("self._rollback()", post_text,
                      "فشل الترحيل يجب أن يتراجع عن الحركة")
        self.assertIn("raise", post_text,
                      "الفشل يجب أن يُرفع كخطأ لا أن يُبتلع")

    def test_handler_commits_once_after_both_writes(self) -> None:
        commits = _calls(self.handle, "_commit")
        self.assertEqual(len(commits), 1, "commit واحد في نهاية المعاملة")

    def test_handler_requires_modify_permission(self) -> None:
        decorators = [ast.unparse(d) for d in self.handle.decorator_list]
        self.assertTrue(
            any("require_permission" in d for d in decorators),
            "handle يجب أن يُزيَّن بصلاحية",
        )
        self.assertIn("MODIFY_DRAFT", " ".join(decorators))


# =============================================================================
# 3. التسجيل في الحاوية وناقل الأوامر
# =============================================================================


class OpeningStockRegistrationTest(unittest.TestCase):
    """المعالج مسجَّل + الأمر مسجَّل في الناقل + وحدة المخزون تعلن التبعية."""

    def setUp(self) -> None:
        self.module = _class("InventoryModule", MODULE_TREE)

    def test_handler_is_registered_with_posting_engine(self) -> None:
        registered = False
        for call in ast.walk(self.module):
            if not isinstance(call, ast.Call):
                continue
            if not (isinstance(call.func, ast.Attribute)
                    and call.func.attr == "register_transient"):
                continue
            if not call.args:
                continue
            if ast.unparse(call.args[0]) != "'record_opening_stock_handler'":
                continue
            deps = _kw(call, "dependencies")
            declared = [
                e.value for e in getattr(deps, "elts", [])
                if isinstance(e, ast.Constant)
            ]
            self.assertIn("uow", declared)
            self.assertIn("stock_service", declared)
            self.assertIn("posting_engine", declared,
                          "لازم لترحيل القيد المحاسبي")
            target = ast.unparse(call.args[1]) if len(call.args) > 1 else ""
            self.assertIn("opening_stock_handler.RecordOpeningStockHandler", target)
            registered = True
        self.assertTrue(registered,
                        "record_opening_stock_handler يجب أن يُسجَّل Scoped/Transient")

    def test_command_is_registered_on_the_bus(self) -> None:
        self.assertIn(
            'command_bus.register("RecordOpeningStockCommand", "record_opening_stock_handler")',
            MODULE_SRC,
            "الأمر يجب أن يُربط بمعالجه في ناقل الأوامر",
        )


# =============================================================================
# 4. الفهرس الفريد الجزئي + المهاجر
# =============================================================================


class OpeningStockUniqueIndexTest(unittest.TestCase):
    """الفهرس الفريد الجزئي يمنع رصيدين افتتاحيين للصنف نفسه."""

    def test_orm_table_args_declares_partial_unique_index(self) -> None:
        model = _class("StockMovementModel", MODEL_TREE)
        indexes = [
            node for node in ast.walk(model)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "Index"
        ]
        found = False
        for call in indexes:
            if ast.unparse(call.args[0]) != "'ux_sm_opening_balance'":
                continue
            unique = _kw(call, "unique")
            self.assertIsNotNone(unique, "الفهرس يجب أن يُعلن unique")
            self.assertEqual(ast.unparse(unique), "True")
            where = _kw(call, "postgresql_where")
            self.assertIsNotNone(where, "الفهرس جزئي (postgresql_where)")
            self.assertIn("opening_balance", ast.unparse(where),
                          "يخصّ opening_balance وحده")
            cols = [ast.unparse(a) for a in call.args[1:]]
            self.assertEqual(cols, ["'reference_type'", "'reference_id'"])
            found = True
        self.assertTrue(found,
                        "ux_sm_opening_balance غير موجود في StockMovementModel")

    def test_text_is_imported_for_the_partial_predicate(self) -> None:
        self.assertIn("postgresql_where=text(", MODEL_SRC,
                      "text() لازمة للمُسند الجزئي")

    def test_migration_creates_index_and_skips_history(self) -> None:
        func = _function("ensure_opening_stock_unique_schema", MIGRATION_TREE)
        text = _source_of(func, MIGRATION_SRC)
        self.assertIn("CREATE UNIQUE INDEX IF NOT EXISTS ux_sm_opening_balance", text,
                      "المهاجر يُنشئ الفهرس الفريد (idempotent)")
        self.assertIn("ON stock_movements (reference_type, reference_id)", text)
        self.assertIn("HAVING count(*) > 1", text,
                      "تفقّد التكرار التاريخي قبل الإنشاء")
        self.assertIn("return", text,
                      "تكرار تاريخي ⇒ تحذير وتخطّي بدل إسقاط الإقلاع")

    def test_migration_is_called_from_startup(self) -> None:
        self.assertIn("ensure_opening_stock_unique_schema", STARTUP_SRC,
                      "المهاجر يجب أن يُستدعى من الإقلاع")
        calls = _calls(STARTUP_TREE, "ensure_opening_stock_unique_schema")
        self.assertTrue(calls, "الإقلاع يستدعي مهاجر M5.06")
        # مرّة واحدة فقط: لا يُستدعى ضمن حلقة أو مسار مزدوج
        self.assertEqual(len(calls), 1)


# =============================================================================
# 5. المسار — الطلب والصلاحية وأكواد الحالة
# =============================================================================


class OpeningStockRouteTest(unittest.TestCase):
    """المسار يبني الأمر، يحرس بالصلاحية، ويُترجم الأخطاء إلى 4xx."""

    def setUp(self) -> None:
        self.route = _function("record_opening_stock", INVENTORY_TREE)
        self.text = _source_of(self.route, INVENTORY_SRC)

    def test_route_path_and_model(self) -> None:
        decorators = [ast.unparse(d) for d in self.route.decorator_list]
        self.assertTrue(
            any("/api/inventory/opening-balances" in d for d in decorators),
            "مسار الرصيد الافتتاحي يجب أن يكون /api/inventory/opening-balances",
        )
        self.assertTrue(
            any("router.post" in d for d in decorators),
            "المسار يجب أن يكون POST",
        )
        self.assertIn("OpeningStockRequest", self.text)
        model = _class("OpeningStockRequest", INVENTORY_TREE)
        fields = {
            node.target.id
            for node in model.body
            if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name)
        }
        for required in ("entity_type", "entity_id", "quantity", "unit_cost"):
            self.assertIn(required, fields, f"النموذج يجب أن يحمل {required}")

    def test_route_dispatches_the_command(self) -> None:
        self.assertIn("RecordOpeningStockCommand", self.text,
                      "المسار يبني الأمر")
        self.assertTrue(_calls(self.route, "dispatch"),
                        "المسار يستدعي command_bus.dispatch")

    def test_route_is_permission_gated_fail_closed(self) -> None:
        self.assertIn("get_current_user_context", self.text,
                      "المسار يجب أن يفحص سياق المستخدم")
        self.assertIn("has_permission", self.text,
                      "الفحص عبر has_permission")
        self.assertIn("403", _status_codes(self.route),
                      "بلا صلاحية ⇒ 403")
        self.assertIn("HTTPException", self.text)

    def test_route_maps_duplicate_to_409_and_invalid_to_422(self) -> None:
        codes = _status_codes(self.route)
        self.assertIn("409", codes, "رصيد مكرر ⇒ 409")
        self.assertIn("422", codes, "بيانات غير صالحة ⇒ 422")
        self.assertIn("OpeningStockConflictError", self.text)
        self.assertIn("InvalidOpeningStockError", self.text)

    def test_route_preserves_http_exceptions(self) -> None:
        self.assertIn("except HTTPException:", self.text,
                      "أخطاء HTTP الجاهزة تُمرَّر كما هي")

    def test_route_maps_integrity_error_to_conflict_not_500(self) -> None:
        self.assertIn("IntegrityError", self.text,
                      "سباق متزامن ⇒ 409 لا 500")
        self.assertIn("from sqlalchemy.exc import IntegrityError", INVENTORY_SRC)


# =============================================================================
# 6. التحقق — الكمية والتكلفة والعملة
# =============================================================================


class OpeningStockValidationTest(unittest.TestCase):
    """الشروط الموجبة تُرفض في المعالج (لا تُترك لقاعدة البيانات)."""

    def setUp(self) -> None:
        self.validate = _function("_validate", HANDLER_TREE)
        self.text = _source_of(self.validate, HANDLER_SRC)

    def test_quantity_must_be_positive(self) -> None:
        self.assertIn("quantity <= 0", self.text,
                      "كمية صفر أو سالبة ليست رصيداً افتتاحياً")
        self.assertIn("InvalidOpeningStockError", self.text)

    def test_unit_cost_must_be_positive(self) -> None:
        self.assertIn("unit_cost <= 0", self.text,
                      "تكلفة صفر تُنشئ قيداً بمبلغ صفر ⇒ بلا طرف مقابل")

    def test_currency_must_be_three_letter_code(self) -> None:
        self.assertIn("!= 3", self.text,
                      "العملة رمز ثلاثي (USD/SYP…)")

    def test_entity_identity_is_required(self) -> None:
        self.assertIn("entity_type", self.text)
        self.assertIn("entity_id", self.text)


if __name__ == "__main__":
    unittest.main()
