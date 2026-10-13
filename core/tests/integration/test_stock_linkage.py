# core/tests/integration/test_stock_linkage.py
"""M3.5 — work-order completion must touch ``stock_movements``.

The gap this closes: ``complete_work_order`` backflushed components into
``work_order_material_issues`` and the GL credited 1030 (inventory), but the
physical/ledger quantity in ``stock_movements`` was never written — so the
warehouse count disagreed with the accounts.

Two movement types were added to the live enum by
``migrations/m35_stock_link.py`` (``material_issue`` = out, ``production_receipt``
= in). This suite proves both are written by the real facade:

    complete WO ⇒ 1 × material_issue  per BOM line  (qty = issued, > 0)
                   1 × production_receipt            (qty = produced, > 0)

Proof rule: "الدليل = صفّ في القاعدة" — every assertion reads rows back out of
the live Postgres schema through ``bootstrap.uow()``. Product codes carry a
per-run token so the suite is re-runnable (no force:true, idempotent).
"""

import uuid
from decimal import Decimal

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.application.manufacturing import ManufacturingFacade

# Per-run token: guarantees codes/numbers never collide with a previous run.
TOKEN = uuid.uuid4().hex[:6].upper()


def code(suffix: str) -> str:
    return f"M35L-{TOKEN}-{suffix}"


@pytest.fixture(scope="module")
def facade():
    f = ManufacturingFacade()
    f.ensure_schema()
    return f


@pytest.fixture(scope="module")
def completed_wo(facade):
    """A product with a 2-line BOM, driven through the full lifecycle.

    Module-scoped: built once, asserted on by every test. Returns the result
    dict of ``complete_work_order`` plus the component codes used.
    """
    comp_a, comp_b = code("COMP-A"), code("COMP-B")
    final = code("FINAL")
    facade.create_product(comp_a, "COMP-A", purchase_price="2.00")
    facade.create_product(comp_b, "COMP-B", purchase_price="5.00")
    facade.create_product(final, "FINAL", purchase_price="0")
    bom_code = facade.create_bom(final, [
        {"component_code": comp_a, "quantity_per_unit": 2},
        {"component_code": comp_b, "quantity_per_unit": 3,
         "waste_percent": 10},
    ])
    wo = facade.create_work_order(bom_code, 10, product_code=final)
    facade.release_work_order(wo)
    facade.start_work_order(wo)
    result = facade.complete_work_order(wo, produced_qty=8, scrap_qty=2)
    return {**result, "wo": wo, "final": final,
            "comp_a": comp_a, "comp_b": comp_b}



# --------------------------------------------------------------------- enum
class TestMovementTypes:

    def test_manufacturing_types_exist_in_enum(self):
        """The migration must have added both values to the live enum."""
        with bootstrap.uow() as u:
            rows = u.session.execute(
                text("SELECT e.enumlabel FROM pg_type t "
                     "JOIN pg_enum e ON e.enumtypid = t.oid "
                     "WHERE t.typname = 'stock_movement_type_enum'")
            ).scalars().all()
        assert "material_issue" in rows
        assert "production_receipt" in rows


# --------------------------------------------------------------------- issues out
class TestMaterialIssueMovements:

    def test_one_row_per_bom_line(self, completed_wo):
        with bootstrap.uow() as u:
            rows = u.session.execute(
                text("SELECT entity_id, quantity FROM stock_movements "
                     "WHERE movement_type = 'material_issue' "
                     "AND reference_id = :wo ORDER BY entity_id"),
                {"wo": completed_wo["wo"]},
            ).mappings().all()
        assert len(rows) == 2

    def test_issue_quantities_match_backflush(self, completed_wo):
        """qty = BOM qty × produced × (1 + waste%) for each component."""
        with bootstrap.uow() as u:
            rows = u.session.execute(
                text("SELECT entity_id, quantity FROM stock_movements "
                     "WHERE movement_type = 'material_issue' "
                     "AND reference_id = :wo ORDER BY entity_id"),
                {"wo": completed_wo["wo"]},
            ).mappings().all()
        qty = {r["entity_id"]: Decimal(str(r["quantity"])) for r in rows}
        # COMP-A: 2 × 8 = 16 ; COMP-B: 3 × 8 × 1.10 = 26.4
        assert qty[completed_wo["comp_a"]] == Decimal("16.0000")
        assert qty[completed_wo["comp_b"]] == Decimal("26.4000")

    def test_issue_ties_to_material_issue_table(self, completed_wo):
        """stock_movements and work_order_material_issues agree per component."""
        with bootstrap.uow() as u:
            stock = u.session.execute(
                text("SELECT entity_id, quantity FROM stock_movements "
                     "WHERE movement_type = 'material_issue' "
                     "AND reference_id = :wo"),
                {"wo": completed_wo["wo"]},
            ).mappings().all()
            wo_id = u.session.execute(
                text("SELECT id FROM work_orders WHERE work_order_number = :n"),
                {"n": completed_wo["wo"]},
            ).scalar()
            issues = u.session.execute(
                text("SELECT component_code, issued_qty "
                     "FROM work_order_material_issues WHERE work_order_id = :i"),
                {"i": wo_id},
            ).mappings().all()
        stock_map = {r["entity_id"]: Decimal(str(r["quantity"])) for r in stock}
        issue_map = {r["component_code"]: Decimal(str(r["issued_qty"]))
                     for r in issues}
        assert stock_map == issue_map

    def test_issue_cost_matches_gl_credit_basis(self, completed_wo):
        """total_cost = qty × unit_cost, summing to material_cost."""
        with bootstrap.uow() as u:
            rows = u.session.execute(
                text("SELECT quantity, unit_cost, total_cost FROM stock_movements "
                     "WHERE movement_type = 'material_issue' "
                     "AND reference_id = :wo"),
                {"wo": completed_wo["wo"]},
            ).mappings().all()
        total = sum(Decimal(str(r["total_cost"])) for r in rows)
        for r in rows:
            assert (Decimal(str(r["quantity"])) * Decimal(str(r["unit_cost"]))
                    == Decimal(str(r["total_cost"])))
        assert total == Decimal(str(completed_wo["material_cost"]))


# --------------------------------------------------------------------- receipt in
class TestProductionReceiptMovements:

    def test_single_receipt_for_output(self, completed_wo):
        with bootstrap.uow() as u:
            rows = u.session.execute(
                text("SELECT entity_id, quantity, unit_cost, total_cost "
                     "FROM stock_movements "
                     "WHERE movement_type = 'production_receipt' "
                     "AND reference_id = :wo"),
                {"wo": completed_wo["wo"]},
            ).mappings().all()
        assert len(rows) == 1
        assert rows[0]["entity_id"] == completed_wo["final"]
        assert Decimal(str(rows[0]["quantity"])) == Decimal("8.0000")

    def test_receipt_valued_at_standard_cost(self, completed_wo):
        with bootstrap.uow() as u:
            row = u.session.execute(
                text("SELECT quantity, unit_cost, total_cost FROM stock_movements "
                     "WHERE movement_type = 'production_receipt' "
                     "AND reference_id = :wo"),
                {"wo": completed_wo["wo"]},
            ).mappings().first()
        std = Decimal(str(completed_wo["standard_cost"]))
        assert Decimal(str(row["total_cost"])) == std
        assert Decimal(str(row["unit_cost"])) == std / Decimal("8")

    def test_receipt_ties_to_output_row(self, completed_wo):
        with bootstrap.uow() as u:
            wo_id = u.session.execute(
                text("SELECT id FROM work_orders WHERE work_order_number = :n"),
                {"n": completed_wo["wo"]},
            ).scalar()
            output = u.session.execute(
                text("SELECT product_code, produced_qty FROM work_order_outputs "
                     "WHERE work_order_id = :i"),
                {"i": wo_id},
            ).mappings().first()
            receipt = u.session.execute(
                text("SELECT entity_id, quantity FROM stock_movements "
                     "WHERE movement_type = 'production_receipt' "
                     "AND reference_id = :wo"),
                {"wo": completed_wo["wo"]},
            ).mappings().first()
        assert receipt["entity_id"] == output["product_code"]
        assert Decimal(str(receipt["quantity"])) == \
            Decimal(str(output["produced_qty"]))


# --------------------------------------------------------------------- netting
class TestNetQuantity:

    def test_components_leave_and_finished_goods_enter(self, completed_wo):
        """Issues are a debit to the stock ledger, receipt a credit."""
        with bootstrap.uow() as u:
            issue = u.session.execute(
                text("SELECT coalesce(sum(quantity), 0) FROM stock_movements "
                     "WHERE movement_type = 'material_issue' "
                     "AND reference_id = :wo"),
                {"wo": completed_wo["wo"]},
            ).scalar()
            receipt = u.session.execute(
                text("SELECT coalesce(quantity, 0) FROM stock_movements "
                     "WHERE movement_type = 'production_receipt' "
                     "AND reference_id = :wo"),
                {"wo": completed_wo["wo"]},
            ).scalar()
        # 16 + 26.4 issued out, 8 received in
        assert Decimal(str(issue)) == Decimal("42.4000")
        assert Decimal(str(receipt)) == Decimal("8.0000")

