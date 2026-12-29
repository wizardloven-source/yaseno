# tests/test_p1_concurrency_indexes_contract.py
"""عقد دفعة P1 — التزامن وترقيم الصفحات والفهارس المركّبة.

**ما يُثبَّت هنا (فحص مصدري/AST بلا قاعدة بيانات ولا شبكة):**

1. **``SELECT … FOR UPDATE`` فعلي على مسار كفاية المخزون:**
   ``PostgresStockMovementRepository.get_current_quantity`` يقبل
   ``for_update`` ويقفل صفوف الكيان قبل الجمع، و``create_outbound_movement``
   في ``core/domain/inventory/services.py`` يستدعيها مقفلةً — فلا يمرّ طلبان
   متزامنان بفحص «هل الكمية تكفي؟» ثم يُنتجان رصيداً سالباً.
2. **فهارس مركّبة إضافية:** الهجرة ``m507_performance_indexes.py`` تُنشئ
   خمسة فهارس ``IF NOT EXISTS`` على أعمدة مؤكَّدة، وتُستدعى من
   ``core/bootstrap/startup.py`` ضمن كتلة الهجرات.
3. **ترقيم صفحات SQL (لا قصّ في بايثون):**
   ``get_by_reference`` (مخزون) و``get_entries_in_date_range`` (قيود)
   يقبلان ``limit``/``offset`` ويُمرَّران إلى ``.limit()``/``.offset()``.
4. **مسارات القراءة لا تُرجع كل الصفوف بلا حدّ:** ``/api/inventory/quantities``
   و``/item-card`` يقبلان ``limit``/``offset`` اختياريين (بلا حد = السلوك
   التاريخي حتى لا تنكسر واجهة Flutter)، و``total`` في ``/movements``
   و``/low-stock`` صار معه ``has_more``.

**لماذا تحليل مصدري؟** ``api_routers.*`` تستورد ``api_routers.shared`` الذي
يُقلع قاعدة البيانات عند الاستيراد؛ لذا تُقرأ أشجارها النحوية فقط.

لا يلمس هذا الملف ``data/`` ولا أي قاعدة بيانات.
"""

from __future__ import annotations

import ast
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]

INVENTORY_REPO_PATH = (
    ROOT / "core" / "infrastructure" / "db" / "postgres" / "repositories_inventory.py"
)
JOURNAL_REPO_PATH = (
    ROOT / "core" / "infrastructure" / "db" / "postgres" / "journal_entry_repository.py"
)
INVENTORY_SERVICE_PATH = ROOT / "core" / "domain" / "inventory" / "services.py"
INVENTORY_INTERFACES_PATH = ROOT / "core" / "domain" / "inventory" / "interfaces.py"
MIGRATION_PATH = (
    ROOT
    / "core"
    / "infrastructure"
    / "db"
    / "migrations"
    / "m507_performance_indexes.py"
)
STARTUP_PATH = ROOT / "core" / "bootstrap" / "startup.py"
INVENTORY_ROUTER_PATH = ROOT / "api_routers" / "inventory.py"
REPORTS_ROUTER_PATH = ROOT / "api_routers" / "reports.py"

INVENTORY_REPO_SRC = INVENTORY_REPO_PATH.read_text(encoding="utf-8")
JOURNAL_REPO_SRC = JOURNAL_REPO_PATH.read_text(encoding="utf-8")
INVENTORY_SERVICE_SRC = INVENTORY_SERVICE_PATH.read_text(encoding="utf-8")
INVENTORY_INTERFACES_SRC = INVENTORY_INTERFACES_PATH.read_text(encoding="utf-8")
MIGRATION_SRC = MIGRATION_PATH.read_text(encoding="utf-8")
STARTUP_SRC = STARTUP_PATH.read_text(encoding="utf-8")
INVENTORY_ROUTER_SRC = INVENTORY_ROUTER_PATH.read_text(encoding="utf-8")
REPORTS_ROUTER_SRC = REPORTS_ROUTER_PATH.read_text(encoding="utf-8")

INVENTORY_REPO_TREE = ast.parse(INVENTORY_REPO_SRC, filename=str(INVENTORY_REPO_PATH))
JOURNAL_REPO_TREE = ast.parse(JOURNAL_REPO_SRC, filename=str(JOURNAL_REPO_PATH))
INVENTORY_SERVICE_TREE = ast.parse(
    INVENTORY_SERVICE_SRC, filename=str(INVENTORY_SERVICE_PATH)
)
INVENTORY_ROUTER_TREE = ast.parse(
    INVENTORY_ROUTER_SRC, filename=str(INVENTORY_ROUTER_PATH)
)
REPORTS_ROUTER_TREE = ast.parse(REPORTS_ROUTER_SRC, filename=str(REPORTS_ROUTER_PATH))

_FUNCS = (ast.FunctionDef, ast.AsyncFunctionDef)


def _func(name: str, tree: ast.Module, kinds=_FUNCS):
    for node in ast.walk(tree):
        if isinstance(node, kinds) and node.name == name:
            return node
    raise AssertionError(f"الدالة {name} غير موجودة")


def _source_of(node: ast.AST, source: str) -> str:
    segment = ast.get_source_segment(source, node)
    if segment is None:
        raise AssertionError("تعذّر استخراج النص المصدري للعقدة")
    return segment


def _calls(node: ast.AST, attr: str) -> list:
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


def _param_names(node: ast.AST) -> list:
    args = node.args
    names = [a.arg for a in list(args.args) + list(args.kwonlyargs)]
    return names


# =============================================================================
# 1. القفل الفعلي (FOR UPDATE) على مسار كفاية المخزون
# =============================================================================


class ConcurrencyLockContractTest(unittest.TestCase):
    """P1-1: فحص «الكمية تكفي» يجب أن يقع تحت قفل صفوف حقيقي."""

    def test_repository_quantity_accepts_for_update(self) -> None:
        node = _func("get_current_quantity", INVENTORY_REPO_TREE)
        self.assertIn("for_update", _param_names(node))

    def test_repository_uses_with_for_update(self) -> None:
        self.assertIn("with_for_update()", INVENTORY_REPO_SRC)
        # القفل داخل مساعد مستقل يُستدعى من get_current_quantity
        node = _func("get_current_quantity", INVENTORY_REPO_TREE)
        body = _source_of(node, INVENTORY_REPO_SRC)
        self.assertIn("_lock_entity_movements", body)
        lock = _func("_lock_entity_movements", INVENTORY_REPO_TREE)
        self.assertIn("with_for_update()", _source_of(lock, INVENTORY_REPO_SRC))

    def test_outbound_movement_checks_quantity_under_lock(self) -> None:
        node = _func("create_outbound_movement", INVENTORY_SERVICE_TREE)
        body = _source_of(node, INVENTORY_SERVICE_SRC)
        self.assertIn("for_update=True", body)

    def test_interface_declares_for_update(self) -> None:
        self.assertIn("for_update: bool = False", INVENTORY_INTERFACES_SRC)


# =============================================================================
# 2. الفهارس المركّبة
# =============================================================================


class PerformanceIndexesContractTest(unittest.TestCase):
    """P1-2: فهارس مركّبة إضافية تُنشأ بأمان عند الإقلاع."""

    EXPECTED = (
        "idx_le_date_account",
        "idx_je_date_posted",
        "idx_sm_entity_date",
        "idx_sm_location_date",
        "idx_sm_reference_date",
    )

    def test_migration_creates_each_index_safely(self) -> None:
        self.assertIn("IF NOT EXISTS", MIGRATION_SRC)
        for name in self.EXPECTED:
            self.assertIn(name, MIGRATION_SRC)

    def test_migration_is_wrapped_in_try_except(self) -> None:
        tree = ast.parse(MIGRATION_SRC, filename=str(MIGRATION_PATH))
        node = _func("ensure_performance_indexes_schema", tree)
        tries = [n for n in ast.walk(node) if isinstance(n, ast.Try)]
        self.assertTrue(tries, "الهجرة يجب أن تلفّ الإنشاء بـ try/except")

    def test_indexes_additional_not_replacing(self) -> None:
        # لا إسقاط لأي فهرس قائم ولا لتسجيل الترحيل
        self.assertNotIn("DROP INDEX", MIGRATION_SRC)
        self.assertNotIn("session.commit()", MIGRATION_SRC)

    def test_startup_calls_migration_inside_migration_block(self) -> None:
        self.assertIn("ensure_performance_indexes_schema", STARTUP_SRC)
        self.assertIn(
            "from core.infrastructure.db.migrations.m507_performance_indexes import",
            STARTUP_SRC,
        )
        idx = STARTUP_SRC.index("ensure_performance_indexes_schema(uow_session)")
        after = STARTUP_SRC[idx : idx + 200]
        self.assertIn("uow_session.commit()", after)


# =============================================================================
# 3. ترقيم صفحات SQL
# =============================================================================


class SqlPaginationContractTest(unittest.TestCase):
    """P1-3: الاستعلامات المتكررة تُقصّ في SQL لا في بايثون."""

    def test_inventory_get_by_reference_paginated(self) -> None:
        node = _func("get_by_reference", INVENTORY_REPO_TREE)
        names = _param_names(node)
        self.assertIn("limit", names)
        self.assertIn("offset", names)
        body = _source_of(node, INVENTORY_REPO_SRC)
        self.assertIn(".limit(", body)
        self.assertIn(".offset(", body)

    def test_inventory_interface_has_pagination_defaults(self) -> None:
        self.assertIn("limit: int = 100", INVENTORY_INTERFACES_SRC)
        self.assertIn("offset: int = 0", INVENTORY_INTERFACES_SRC)

    def test_journal_entries_in_range_paginated(self) -> None:
        node = _func("get_entries_in_date_range", JOURNAL_REPO_TREE)
        names = _param_names(node)
        self.assertIn("limit", names)
        self.assertIn("offset", names)
        body = _source_of(node, JOURNAL_REPO_SRC)
        self.assertIn(".limit(", body)
        self.assertIn(".offset(", body)


# =============================================================================
# 4. مسارات القراءة لا تُرجع كل الصفوف بلا حدّ
# =============================================================================


class RouterPaginationContractTest(unittest.TestCase):
    """P1-4: مسارات القراءة الساخنة تقبل limit/offset وتُبلّغ has_more."""

    def _route(self, name: str, tree: ast.Module):
        return _func(name, tree)

    def test_quantities_route_paginated(self) -> None:
        node = self._route("list_stock_quantities", INVENTORY_ROUTER_TREE)
        names = _param_names(node)
        self.assertIn("limit", names)
        self.assertIn("offset", names)
        body = _source_of(node, INVENTORY_ROUTER_SRC)
        self.assertIn("LIMIT :limit OFFSET :offset", body)

    def test_item_card_route_paginated(self) -> None:
        node = self._route("get_item_stock_card", INVENTORY_ROUTER_TREE)
        names = _param_names(node)
        self.assertIn("limit", names)
        self.assertIn("offset", names)
        body = _source_of(node, INVENTORY_ROUTER_SRC)
        self.assertIn("LIMIT :limit OFFSET :offset", body)

    def test_movements_route_reports_has_more(self) -> None:
        node = self._route("get_stock_movements", INVENTORY_ROUTER_TREE)
        body = _source_of(node, INVENTORY_ROUTER_SRC)
        self.assertIn("has_more", body)
        self.assertIn("'count'", body)

    def test_low_stock_route_reports_has_more(self) -> None:
        node = self._route("get_low_stock", INVENTORY_ROUTER_TREE)
        body = _source_of(node, INVENTORY_ROUTER_SRC)
        self.assertIn("has_more", body)

    def test_trial_balance_route_paginated(self) -> None:
        node = self._route("trial_balance_report", REPORTS_ROUTER_TREE)
        names = _param_names(node)
        self.assertIn("limit", names)
        self.assertIn("offset", names)
        body = _source_of(node, REPORTS_ROUTER_SRC)
        self.assertIn("has_more", body)
        # الترتيب: الترقيم بعد حساب المجاميع، والعدد الكلي قبل القصّ
        self.assertIn("total_count", body)


if __name__ == "__main__":
    unittest.main()
