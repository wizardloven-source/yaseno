# core/tests/integration/test_bom_explosion.py
"""M3.5 — multi-level BOM explosion (math, waste%, cycle detection).

Proof rule: "الدليل = صفّ في القاعدة". The explosion runs against BOM rows
written by the real ``ManufacturingFacade`` into ``boms`` / ``bom_lines``
through the live ``bootstrap.uow()`` session.

Layout exercised (3 levels):

    FINAL ──► SUB-A (qty 1) ──► COMP-A (qty 2)
          └──► COMP-B (qty 3, waste 10%)

explode(FINAL, 10) ⇒ COMP-A 20, COMP-B 33  (3 × 10 × 1.10)

Product codes carry a per-run token so the suite is re-runnable against the
same live database (rule: no force:true, idempotent, re-runnable).
"""

import uuid
from decimal import Decimal

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.application.manufacturing import ManufacturingFacade, BomCycleError

# Per-run token: guarantees product codes never collide with a previous run.
TOKEN = uuid.uuid4().hex[:6].upper()


def code(suffix: str) -> str:
    return f"M35-{TOKEN}-{suffix}"


@pytest.fixture(scope="module")
def facade():
    f = ManufacturingFacade()
    f.ensure_schema()
    return f


def _make_bom(f: ManufacturingFacade, product: str, lines) -> str:
    """Ensure the product row exists, then create its BOM."""
    f.create_product(product, product, purchase_price="0")
    return f.create_bom(product, lines)


@pytest.fixture(scope="module")
def three_level(facade):
    """Products + a genuine 3-level BOM tree. Module-scoped & read-only."""
    leaf_a, leaf_b = code("LEAF-A"), code("LEAF-B")
    sub_a, final = code("SUB-A"), code("FINAL")
    facade.create_product(leaf_a, "COMP-A", purchase_price="2.00")
    facade.create_product(leaf_b, "COMP-B", purchase_price="5.00")
    facade.create_product(sub_a, "SUB-A", purchase_price="0")
    facade.create_product(final, "FINAL", purchase_price="0")
    # level 2: SUB-A = 2 × COMP-A
    facade.create_bom(sub_a, [
        {"component_code": leaf_a, "quantity_per_unit": 2},
    ])
    # level 1: FINAL = 1 × SUB-A + 3 × COMP-B (+10% waste)
    facade.create_bom(final, [
        {"component_code": sub_a, "quantity_per_unit": 1},
        {"component_code": leaf_b, "quantity_per_unit": 3,
         "waste_percent": 10},
    ])
    return {"final": final, "sub_a": sub_a,
            "leaf_a": leaf_a, "leaf_b": leaf_b}


# --------------------------------------------------------------------- persistence
class TestBomPersistence:

    def test_bom_row_is_written(self, three_level):
        with bootstrap.uow() as u:
            row = u.session.execute(
                text("SELECT product_code, is_active, standard_cost FROM boms "
                     "WHERE product_code = :p"),
                {"p": three_level["final"]},
            ).mappings().first()
        assert row is not None
        assert row["is_active"] is True
        # roll-up: 1×(2×2.00) + 3×5.00 = 19.00
        assert Decimal(str(row["standard_cost"])) == Decimal("19.00")

    def test_bom_lines_are_written_in_order(self, three_level):
        with bootstrap.uow() as u:
            rows = u.session.execute(
                text("SELECT l.component_code, l.quantity_per_unit, l.waste_percent "
                     "FROM bom_lines l JOIN boms b ON b.id = l.bom_id "
                     "WHERE b.product_code = :p ORDER BY l.line_order"),
                {"p": three_level["final"]},
            ).mappings().all()
        assert [r["component_code"] for r in rows] == [
            three_level["sub_a"], three_level["leaf_b"]]
        assert Decimal(str(rows[1]["waste_percent"])) == Decimal("10")

    def test_duplicate_bom_for_same_product_is_rejected(self, facade, three_level):
        with pytest.raises(ValueError, match="already exists"):
            facade.create_bom(three_level["final"], [
                {"component_code": three_level["leaf_a"], "quantity_per_unit": 1},
            ])


# --------------------------------------------------------------------- explosion math
class TestExplosion:

    def test_single_level_explosion(self, facade):
        p, c = code("SL-P"), code("SL-C")
        _make_bom(facade, p, [{"component_code": c, "quantity_per_unit": 4}])
        facade.create_product(c, "SL-C", purchase_price="0")
        assert facade.explode(p, 5) == {c: Decimal("20.0000")}

    def test_multi_level_explosion_aggregates_to_leaf(self, three_level, facade):
        # FINAL×10 → SUB-A×10 → COMP-A×20 ; COMP-B×3×10×1.10 = 33
        req = facade.explode(three_level["final"], 10)
        assert req == {three_level["leaf_a"]: Decimal("20.0000"),
                       three_level["leaf_b"]: Decimal("33.0000")}

    def test_waste_percent_increases_requirement(self, facade):
        p, c = code("W-P"), code("W-C")
        _make_bom(facade, p, [{"component_code": c, "quantity_per_unit": 10,
                               "waste_percent": 5}])
        facade.create_product(c, "W-C", purchase_price="0")
        assert facade.explode(p, 10) == {c: Decimal("105.0000")}

    def test_available_stock_nets_out_requirement(self, three_level, facade):
        req = facade.explode(three_level["final"], 10,
                             available={three_level["leaf_a"]: 5,
                                        three_level["leaf_b"]: 100})
        # COMP-A: 20 - 5 = 15 ; COMP-B: 33 - 100 < 0 → dropped
        assert req == {three_level["leaf_a"]: Decimal("15.0000")}

    def test_leaf_with_no_bom_is_not_exploded(self, facade):
        p = code("NOBOM")
        facade.create_product(p, "NOBOM", purchase_price="0")
        assert facade.explode(p, 3) == {}

    def test_zero_qty_explodes_to_nothing(self, three_level, facade):
        assert facade.explode(three_level["final"], 0) == {}


# --------------------------------------------------------------------- cycles
class TestCycleDetection:

    def test_self_referential_bom_raises(self, facade):
        p = code("CYC")
        _make_bom(facade, p, [{"component_code": p, "quantity_per_unit": 1}])
        with pytest.raises(BomCycleError):
            facade.explode(p, 1)

    def test_indirect_cycle_raises(self, facade):
        p1, p2 = code("CYC1"), code("CYC2")
        _make_bom(facade, p1, [{"component_code": p2, "quantity_per_unit": 1}])
        _make_bom(facade, p2, [{"component_code": p1, "quantity_per_unit": 1}])
        with pytest.raises(BomCycleError) as exc:
            facade.explode(p1, 1)
        assert p1 in str(exc.value) and p2 in str(exc.value)

    def test_diamond_is_not_a_cycle(self, facade):
        """Two branches sharing one component is legal, not a cycle."""
        top, left, right, shared = (code("DIA"), code("DIA-L"),
                                    code("DIA-R"), code("DIA-S"))
        _make_bom(facade, top, [
            {"component_code": left, "quantity_per_unit": 1},
            {"component_code": right, "quantity_per_unit": 1},
        ])
        _make_bom(facade, left, [{"component_code": shared, "quantity_per_unit": 2}])
        _make_bom(facade, right, [{"component_code": shared, "quantity_per_unit": 3}])
        # requirements aggregate both branches: 2 + 3 = 5
        assert facade.explode(top, 1) == {shared: Decimal("5.0000")}

