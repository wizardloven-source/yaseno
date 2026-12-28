# tests/test_imports_p0_contract.py
"""عقد G1 + G5 — استيراد Excel لا يكتب كمية المخزون مباشرةً، ويميّز قيود التفرّد.

**الثغرة التي يسدّها هذا العقد (G1):** كان ``_create_product`` في
``api_routers/imports.py`` يضبط ``stock_quantity`` مباشرةً من عمود Excel. أي
استيراد منتجات بكميات كان يُنتج **مخزوناً في الميزان بلا طرف مقابل**: لا حركة
مخزون، ولا قيد مدين للمخزون مقابل دائن افتتاحي، ولا تكلفة بضاعة.

**ما يُثبَّت هنا:**

1. الكمية القادمة من Excel تُسجَّل **رصيداً افتتاحياً** عبر معالج
   ``RecordOpeningStockHandler`` (حركة واردة ``adjustment_in`` + قيد محاسبي)،
   ويُحلّ المعالج من الحاوية ``bootstrap.container`` لا يُنشأ يدوياً (إن لم
   يُعطَ ``posting_engine`` يسجّل المعالج الحركة بلا قيد).
2. لا إسناد مباشر إلى ``stock_quantity`` في أي مكان داخل ``_create_product``،
   والمنتج الجديد يُنشأ بـ ``stock_quantity=0`` دائماً.
3. تحديث منتج قائم بكمية يرفض الصف برسالة واضحة (لا يُلمس رصيد بطاقة الصنف).
4. القيم السالبة (كمية/سعر/ضريبة/حد تنبيه) تُرفض عبر محلّل مخصّص.
5. خط الدفاع الأخير في قاعدة البيانات: ``CheckConstraint`` نصّه
   ``stock_quantity >= 0`` باسم ``chk_products_stock_non_negative`` على
   ``ProductModel``.

**عقد G5:** ``IntegrityError`` يُلتقط في ``import_entity`` **قبل**
``except Exception`` فيُعرض للمستخدم صفٌّ مرفوض برسالة عربية مفهومة بدل نص
SQLAlchemy الخام؛ وترتيب المقابض حرج (الأعمّ يلتقط الأخصّ إن سبقه).

**لماذا تحليل مصدري؟** ``api_routers.imports`` يستورد ``api_routers.shared``
الذي يُقلع قاعدة البيانات عند الاستيراد؛ لذلك تُقرأ الأشجار النحوية فقط.
"""

from __future__ import annotations

import ast
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
IMPORTS_PATH = ROOT / "api_routers" / "imports.py"
PRODUCT_MODEL_PATH = (
    ROOT / "core" / "infrastructure" / "db" / "models" / "product_model.py"
)

IMPORTS_SRC = IMPORTS_PATH.read_text(encoding="utf-8")
IMPORTS_TREE = ast.parse(IMPORTS_SRC, filename=str(IMPORTS_PATH))
PRODUCT_MODEL_SRC = PRODUCT_MODEL_PATH.read_text(encoding="utf-8")
PRODUCT_MODEL_TREE = ast.parse(PRODUCT_MODEL_SRC, filename=str(PRODUCT_MODEL_PATH))

_FUNCS = (ast.FunctionDef, ast.AsyncFunctionDef)

HANDLER_NAME = "record_opening_stock_handler"
NEGATIVE_MESSAGE = "قيمة سالبة غير مسموحة"


def _function(name: str, tree: ast.Module = IMPORTS_TREE):
    for node in ast.walk(tree):
        if isinstance(node, _FUNCS) and node.name == name:
            return node
    raise AssertionError(f"الدالة {name} غير موجودة")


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


def _kw(call: ast.Call, name: str):
    for kw in call.keywords:
        if kw.arg == name:
            return kw.value
    return None


def _constants(node: ast.AST) -> list[str]:
    out = []
    for sub in ast.walk(node):
        if isinstance(sub, ast.Constant) and isinstance(sub.value, str):
            out.append(sub.value)
    return out


def _all_imports(tree: ast.Module) -> set[str]:
    """أسماء مستوردة (``from x import y``) كنصوص ``module.name``."""
    names = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.ImportFrom):
            module = node.module or ""
            for alias in node.names:
                names.add(f"{module}.{alias.name}")
    return names


# =============================================================================
# 1. G1 — لا كتابة مباشرة لكمية المخزون في الاستيراد
# =============================================================================


class ProductImportDoesNotWriteStockDirectlyTest(unittest.TestCase):
    """``_create_product`` لا يُسند ``stock_quantity`` إطلاقاً."""

    def setUp(self) -> None:
        self.create = _function("_create_product")
        self.text = _source_of(self.create, IMPORTS_SRC)

    def test_no_assignment_to_stock_quantity_attribute(self) -> None:
        for node in ast.walk(self.create):
            if not isinstance(node, ast.Assign):
                continue
            for target in node.targets:
                for sub in ast.walk(target):
                    if (
                        isinstance(sub, ast.Attribute)
                        and sub.attr == "stock_quantity"
                    ):
                        self.fail(
                            "G1: إسناد مباشر إلى stock_quantity في الاستيراد "
                            f"(السطر {node.lineno}) — الرصيد يُسجَّل عبر المعالج"
                        )

    def test_no_augmented_assignment_to_stock_quantity(self) -> None:
        for node in ast.walk(self.create):
            if not isinstance(node, ast.AugAssign):
                continue
            target = node.target
            if isinstance(target, ast.Attribute) and target.attr == "stock_quantity":
                self.fail(
                    "G1: تعديل مباشر لـ stock_quantity في الاستيراد "
                    f"(السطر {node.lineno})"
                )

    def test_new_product_is_created_with_zero_stock(self) -> None:
        creates = [
            call for call in _calls(self.create, "create")
            if isinstance(call.func, ast.Attribute)
            and isinstance(call.func.value, ast.Name)
            and call.func.value.id == "Product"
        ]
        self.assertTrue(creates, "_create_product يجب أن ينشئ Product.create(...)")
        value = _kw(creates[0], "stock_quantity")
        self.assertIsNotNone(
            value, "stock_quantity يجب أن تُمرَّر صراحةً (0) لا تُترك للافتراضي"
        )
        self.assertIsInstance(value, ast.Constant, "stock_quantity يجب أن تكون ثابتاً")
        self.assertEqual(
            value.value, 0,
            "G1: المنتج الجديد يُنشأ بـ stock_quantity=0 ثم تُسجَّل الكمية كرصيد افتتاحي",
        )

    def test_stock_quantity_never_comes_from_excel_value(self) -> None:
        for call in _calls(self.create, "create"):
            value = _kw(call, "stock_quantity")
            if value is not None:
                self.assertNotIn(
                    "stock", ast.unparse(value).replace("stock_quantity", ""),
                    "G1: كمية Excel يجب ألّا تصل إلى stock_quantity",
                )


class OpeningStockHandlerIsUsedTest(unittest.TestCase):
    """كمية Excel تمرّ عبر معالج الرصيد الافتتاحي المحلول من الحاوية."""

    def setUp(self) -> None:
        self.create = _function("_create_product")
        self.text = _source_of(self.create, IMPORTS_SRC)
        helper = _function("_record_product_opening_stock")
        self.helper = helper
        self.helper_text = _source_of(helper, IMPORTS_SRC)
        self.combined = self.text + "\n" + self.helper_text

    def test_handler_is_resolved_from_container(self) -> None:
        self.assertIn(
            HANDLER_NAME, self.combined,
            "G1: المعالج يجب أن يُحلّ من الحاوية باسمه",
        )
        self.assertIn(
            "container.resolve", self.text + self.helper_text,
            "G1: الحلّ عبر bootstrap.container.resolve",
        )

    def test_handler_resolved_in_active_scope_not_constructed(self) -> None:
        self.assertNotIn(
            "RecordOpeningStockHandler(",
            self.combined,
            "G1: لا يُنشأ المعالج يدوياً — إنشاؤه بلا posting_engine يُسجّل حركة بلا قيد",
        )

    def test_command_is_built_with_quantity_and_cost(self) -> None:
        builds = _calls(
            self.helper, "RecordOpeningStockCommand"
        ) or [
            call for call in ast.walk(self.helper)
            if isinstance(call, ast.Call)
            and isinstance(call.func, ast.Name)
            and call.func.id == "RecordOpeningStockCommand"
        ]
        self.assertTrue(
            builds,
            "G1: يجب بناء RecordOpeningStockCommand للكمية القادمة من Excel",
        )
        call = builds[0]
        for required in ("quantity", "unit_cost", "currency", "entity_id", "entity_type"):
            self.assertIsNotNone(
                _kw(call, required),
                f"G1: الأمر requires الحقل {required}",
            )

    def test_handler_handle_is_invoked(self) -> None:
        self.assertTrue(
            _calls(self.helper, "handle"),
            "G1: يجب استدعاء handler.handle(...) لتسجيل الرصيد الافتتاحي",
        )

    def test_helper_requires_positive_price(self) -> None:
        self.assertIn(
            "price", self.helper_text,
            "G1: التكلفة تُشتق من سعر الوحدة",
        )
        self.assertTrue(
            "<= 0" in self.helper_text or "> 0" in self.helper_text,
            "G1: يجب رفض تكلفة صفر (المعالج يرفض unit_cost <= 0)",
        )

    def test_opening_helper_is_called_for_created_product(self) -> None:
        self.assertTrue(
            _calls(self.create, "_record_product_opening_stock"),
            "G1: _create_product يجب أن يستدعي مساعد الرصيد الافتتاحي",
        )


class UpdatingExistingProductRejectsStockTest(unittest.TestCase):
    """تحديث منتج قائم لا يعدّل الكمية، ويرفض الصف بدله."""

    def setUp(self) -> None:
        self.create = _function("_create_product")
        self.text = _source_of(self.create, IMPORTS_SRC)

    def test_existing_update_rejects_nonzero_stock(self) -> None:
        raises = _calls(self.create, "ImportRowError")
        self.assertTrue(
            raises,
            "G1: تحديث منتج بكمية يجب أن يرفض الصف برسالة ImportRowError",
        )
        messages = [
            c for call in raises
            for c in _constants(call)
            if "كمية" in c or "الكمية" in c
        ]
        self.assertTrue(
            messages,
            "G1: الرسالة يجب أن تشرح أن تعديل الكمية بالاستيراد ممنوع",
        )

    def test_stock_guard_runs_before_partial_update(self) -> None:
        """حدّ الكمية يُرفع قبل تعديل السعر/الضريبة حتى لا يبقى تعديل جزئي."""
        guard_line = None
        for node in ast.walk(self.create):
            if isinstance(node, ast.Raise):
                exc = node.exc
                if isinstance(exc, ast.Call) and isinstance(exc.func, ast.Name):
                    if exc.func.id == "ImportRowError":
                        guard_line = node.lineno
                        break
        self.assertIsNotNone(guard_line, "G1: يجب وجود رفض مبكر للتحديث بكمية")
        # إسنادات فرع التحديث: existing.unit_price = ...
        update_assigns = []
        for node in ast.walk(self.create):
            if not isinstance(node, ast.Assign):
                continue
            for target in node.targets:
                if (
                    isinstance(target, ast.Attribute)
                    and isinstance(target.value, ast.Name)
                    and target.value.id == "existing"
                    and target.attr == "unit_price"
                ):
                    update_assigns.append(node.lineno)
        self.assertTrue(update_assigns, "تحديث unit_price للمنتج القائم موجود")
        self.assertLess(
            guard_line, min(update_assigns),
            "G1: حرس الكمية يجب أن يُرفع قبل أي إسناد يعدّل المنتج القائم",
        )


# =============================================================================
# 2. G1 — رفض القيم السالبة
# =============================================================================


class NegativeValuesRejectedTest(unittest.TestCase):
    """المخزون/السعر/الضريبة/حد التنبيه لا تُقبل سالبة من Excel."""

    def test_non_negative_parsers_exist(self) -> None:
        functions = [
            node.name for node in ast.walk(IMPORTS_TREE)
            if isinstance(node, _FUNCS)
        ]
        self.assertIn(
            "_parse_non_negative_number", functions,
            "G1: محلّل أرقام غير سالبة مطلوب",
        )
        self.assertIn(
            "_parse_non_negative_int", functions,
            "G1: محلّل أعداد صحيحة غير سالبة مطلوب",
        )

    def test_negative_parser_raises_arabic_error(self) -> None:
        parser = _function("_parse_non_negative_number")
        text = _source_of(parser, IMPORTS_SRC)
        self.assertIn(
            NEGATIVE_MESSAGE, text,
            "G1: رسالة الرفض عربية وواضحة",
        )
        self.assertIn(
            "ImportRowError", text,
            "G1: الرفض عبر ImportRowError (يُعرض لصاحب الملف كصف مرفوض)",
        )

    def test_create_product_uses_non_negative_parsers(self) -> None:
        create = _function("_create_product")
        names = {c.func.id for c in ast.walk(create)
                 if isinstance(c, ast.Call) and isinstance(c.func, ast.Name)}
        self.assertIn("_parse_non_negative_number", names)
        self.assertIn("_parse_non_negative_int", names)
        for legacy in ("_parse_number", "_parse_int"):
            self.assertNotIn(
                legacy, names,
                f"G1: _create_product يجب أن يستعمل المحلّل غير السالب بدل {legacy}",
            )


# =============================================================================
# 3. G1 — قيد قاعدة البيانات (خط الدفاع الأخير)
# =============================================================================


class ProductStockCheckConstraintTest(unittest.TestCase):
    """``ProductModel`` يحمل ``CheckConstraint`` يمنع الكمية السالبة."""

    def setUp(self) -> None:
        self.model = None
        for node in ast.walk(PRODUCT_MODEL_TREE):
            if isinstance(node, ast.ClassDef) and node.name == "ProductModel":
                self.model = node
        self.assertIsNotNone(self.model, "ProductModel غير موجود")

    def test_model_imports_check_constraint(self) -> None:
        self.assertIn(
            "sqlalchemy.CheckConstraint",
            _all_imports(PRODUCT_MODEL_TREE),
            "G1: يجب استيراد CheckConstraint من sqlalchemy",
        )

    def test_table_args_declares_stock_non_negative(self) -> None:
        found = None
        for node in ast.walk(self.model):
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Name):
                if node.func.id != "CheckConstraint":
                    continue
                text = " ".join(_constants(node))
                if "stock_quantity" in text and ">=" in text:
                    found = node
                    break
        self.assertIsNotNone(
            found,
            "G1: CheckConstraint('stock_quantity >= 0', ...) مطلوب في __table_args__",
        )
        name = _kw(found, "name")
        self.assertIsNotNone(name, "G1: القيد يجب أن يحمل اسماً صريحاً")
        self.assertEqual(
            getattr(name, "value", None), "chk_products_stock_non_negative",
            "G1: اسم القيد chk_products_stock_non_negative",
        )

    def test_check_constraint_is_inside_table_args(self) -> None:
        texts = []
        for node in self.model.body:
            if isinstance(node, ast.Assign):
                for target in node.targets:
                    if isinstance(target, ast.Name) and target.id == "__table_args__":
                        texts.append(ast.unparse(node))
        self.assertTrue(texts, "__table_args__ يجب أن يُعرَّف")
        self.assertIn(
            "CheckConstraint", texts[0],
            "G1: القيد يجب أن يكون داخل بنية __table_args__ ليصل إلى DDL",
        )


# =============================================================================
# 4. G5 — IntegritError قبل Exception في import_entity
# =============================================================================


class ImportRowIntegrityErrorHandlingTest(unittest.TestCase):
    """الصفّ الذي ينتهك قيداً فريداً يُرفض برسالة عربية لا بنص SQL."""

    def setUp(self) -> None:
        self.import_entity = _function("import_entity")
        self.text = _source_of(self.import_entity, IMPORTS_SRC)

    def test_integrity_error_is_imported(self) -> None:
        self.assertIn(
            "sqlalchemy.exc.IntegrityError",
            _all_imports(IMPORTS_TREE),
            "G5: يجب استيراد IntegrityError من sqlalchemy.exc",
        )

    def test_integrity_error_handler_precedes_generic_exception(self) -> None:
        pairs = []
        for node in ast.walk(self.import_entity):
            if not isinstance(node, ast.Try):
                continue
            integrity, generic = [], []
            for handler in node.handlers:
                type_text = ast.unparse(handler.type) if handler.type else ""
                if "IntegrityError" in type_text:
                    integrity.append(handler.lineno)
                elif type_text.strip() == "Exception":
                    generic.append(handler.lineno)
            if integrity and generic:
                pairs.append((min(integrity), min(generic)))
        self.assertTrue(
            pairs,
            "G5: يجب وجود except IntegrityError في نفس كتلة try التي تلتقط Exception",
        )
        self.assertTrue(
            any(integrity < generic for integrity, generic in pairs),
            "G5: except IntegrityError يجب أن يسبق except Exception "
            "في الكتلة نفسها وإلا التقط الأعمّ الخطأ أولاً",
        )

    def test_integrity_handler_returns_arabic_row_message(self) -> None:
        messages = []
        for node in ast.walk(self.import_entity):
            if not isinstance(node, ast.Try):
                continue
            for handler in node.handlers:
                type_text = ast.unparse(handler.type) if handler.type else ""
                if "IntegrityError" not in type_text:
                    continue
                for call in ast.walk(handler):
                    if isinstance(call, ast.Constant) and isinstance(call.value, str):
                        if "مكرر" in call.value or "قيد" in call.value:
                            messages.append(call.value)
        self.assertTrue(
            messages,
            "G5: رسالة الصف يجب أن تكون عربية مفيدة (قيمة مكررة / قيد فريد)",
        )


if __name__ == "__main__":
    unittest.main()
