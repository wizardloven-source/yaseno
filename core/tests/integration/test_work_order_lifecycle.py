# core/tests/integration/test_work_order_lifecycle.py
"""M3.5 — work order lifecycle + completion orchestration.

Proof rule: "الدليل = صفّ في القاعدة". Drives the real Postgres rows through
``bootstrap.uow()`` and asserts on ``work_orders``,
``work_order_material_issues``, ``work_order_outputs`` and
``journal_entries``. GL passes through the real AccountingOrchestrator.

Lifecycle: planned → released → in_progress → completed.
Completion backflushes materials (BOM × produced, waste included), receives
the finished-goods output and posts balanced WIP journal entries
(Dr 1420 / Cr 1030, then Dr 1410 / Cr 1420).

Product codes carry a per-run token so the suite is re-runnable.
"""

import uuid
from decimal import Decimal

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.application.manufacturing import ManufacturingFacade

TOKEN = uuid.uuid4().hex[:6].upper()


def code(suffix: str) -> str:
    return f"M35W-{TOKEN}-{suffix}"


# --------------------------------------------------------------------- helpers
def _count(table, where="", params=None):
    sql = f"SELECT count(*) FROM {table}"
    if where:
        sql += f" WHERE {where}"
    with bootstrap.uow() as u:
        return u.session.execute(text(sql), params or {}).scalar()


def _wo(wo_number):
    with bootstrap.uow() as u:
        return u.session.execute(
            text("SELECT id, status, planned_qty, produced_qty, std_cost, "
                 "total_actual_cost FROM work_orders WHERE work_order_number = :n"),
            {"n": wo_number},
        ).mappings().first()


def _mat_issues(wo_id):
    with bootstrap.uow() as u:
        return u.session.execute(
            text("SELECT component_code, issued_qty, unit_cost, total_cost "
                 "FROM work_order_material_issues WHERE work_order_id = :i "
                 "ORDER BY component_code"),
            {"i": wo_id},
        ).mappings().all()


def _outputs(wo_id):
    with bootstrap.uow() as u:
        return u.session.execute(
            text("SELECT product_code, produced_qty, batch_number, unit_cost, "
                 "total_cost FROM work_order_outputs WHERE work_order_id = :i"),
            {"i": wo_id},
        ).mappings().all()


def _je_lines(je_id):
    with bootstrap.uow() as u:
        return u.session.execute(
            text("SELECT a.code AS account_code, jl.debit_amount, jl.credit_amount "
                 "FROM journal_lines jl JOIN accounts a ON a.id = jl.account_id "
                 "WHERE jl.journal_entry_id = CAST(:je AS uuid)"),
            {"je": str(je_id)},
        ).mappings().all()


def _balanced(je_id):
    lines = _je_lines(je_id)
    dr = sum(Decimal(str(l["debit_amount"])) for l in lines)
    cr = sum(Decimal(str(l["credit_amount"])) for l in lines)
    return dr == cr, dr, {l["account_code"] for l in lines}


# --------------------------------------------------------------------- fixtures
@pytest.fixture(scope="module")
def facade():
    f = ManufacturingFacade()
    f.ensure_schema()
    return f


@pytest.fixture(scope="module")
def boms(facade):
    """A simple BOM: PROD = 2 × RAW-A + 1 × RAW-B.

    RAW-A purchase_price 3.00, RAW-B purchase_price 4.00
    ⇒ standard_cost(PROD) = 2×3.00 + 1×4.00 = 10.00
    """
    raw_a, raw_b, prod = code("RAW-A"), code("RAW-B"), code("PROD")
    facade.create_product(raw_a, "RAW-A", purchase_price="3.00")
    facade.create_product(raw_b, "RAW-B", purchase_price="4.00")
    facade.create_product(prod, "PROD", purchase_price="0")
    bom_code = facade.create_bom(prod, [
        {"component_code": raw_a, "quantity_per_unit": 2},
        {"component_code": raw_b, "quantity_per_unit": 1},
    ])
    return {"raw_a": raw_a, "raw_b": raw_b, "prod": prod, "bom_code": bom_code}


# --------------------------------------------------------------------- lifecycle
class TestWorkOrderLifecycle:

    def test_create_wo_is_planned_with_bom_and_std_cost(self, facade, boms):
        wo = facade.create_work_order(boms["bom_code"], 10)
        row = _wo(wo)
        assert row is not None
        assert str(row["status"]) == "planned"
        assert Decimal(str(row["planned_qty"])) == Decimal("10")
        # std_cost rolled up: 2×3.00 + 1×4.00 = 10.00
        assert Decimal(str(row["std_cost"])) == Decimal("10.00")
        assert Decimal(str(row["produced_qty"])) == Decimal("0")

    def test_create_wo_rejects_non_positive_qty(self, facade, boms):
        with pytest.raises(ValueError, match="positive"):
            facade.create_work_order(boms["bom_code"], 0)

    def test_release_moves_planned_to_released(self, facade, boms):
        wo = facade.create_work_order(boms["bom_code"], 5)
        facade.release_work_order(wo)
        assert str(_wo(wo)["status"]) == "released"

    def test_release_rejects_already_released(self, facade, boms):
        wo = facade.create_work_order(boms["bom_code"], 5)
        facade.release_work_order(wo)
        with pytest.raises(ValueError, match="release"):
            facade.release_work_order(wo)

    def test_start_moves_released_to_in_progress(self, facade, boms):
        wo = facade.create_work_order(boms["bom_code"], 5)
        facade.release_work_order(wo)
        facade.start_work_order(wo)
        assert str(_wo(wo)["status"]) == "in_progress"

    def test_start_rejects_unreleased_wo(self, facade, boms):
        wo = facade.create_work_order(boms["bom_code"], 5)
        with pytest.raises(ValueError, match="start"):
            facade.start_work_order(wo)

    def test_cancel_rejects_completed_wo(self, facade, boms):
        wo = facade.create_work_order(boms["bom_code"], 2)
        facade.release_work_order(wo)
        facade.complete_work_order(wo)
        with pytest.raises(ValueError, match="cancel"):
            facade.cancel_work_order(wo)

    def test_complete_rejects_planned_wo(self, facade, boms):
        wo = facade.create_work_order(boms["bom_code"], 3)
        with pytest.raises(ValueError, match="complete"):
            facade.complete_work_order(wo)


# --------------------------------------------------------------------- completion
class TestWorkOrderCompletion:

    @pytest.fixture
    def released_wo(self, facade, boms):
        wo = facade.create_work_order(boms["bom_code"], 10)
        facade.release_work_order(wo)
        return wo

    def test_completion_flips_status_and_records_output(self, facade, boms, released_wo):
        res = facade.complete_work_order(released_wo)
        row = _wo(released_wo)
        assert str(row["status"]) == "completed"
        assert Decimal(str(row["produced_qty"])) == Decimal("10")
        # material cost stored on the WO: 20×3.00 + 10×4.00 = 100.00
        assert Decimal(str(row["total_actual_cost"])) == Decimal("100.00")

        outs = _outputs(row["id"])
        assert len(outs) == 1
        assert outs[0]["product_code"] == boms["prod"]
        assert Decimal(str(outs[0]["produced_qty"])) == Decimal("10")
        assert outs[0]["batch_number"]

    def test_backflush_issues_materials_per_bom(self, facade, boms, released_wo):
        facade.complete_work_order(released_wo)
        row = _wo(released_wo)
        issues = {m["component_code"]: m for m in _mat_issues(row["id"])}
        assert set(issues) == {boms["raw_a"], boms["raw_b"]}
        # RAW-A: 2 × 10 = 20 ; RAW-B: 1 × 10 = 10
        assert Decimal(str(issues[boms["raw_a"]]["issued_qty"])) == Decimal("20")
        assert Decimal(str(issues[boms["raw_b"]]["issued_qty"])) == Decimal("10")
        assert Decimal(str(issues[boms["raw_a"]]["unit_cost"])) == Decimal("3.00")
        # total material cost = 20×3.00 + 10×4.00 = 100.00
        total = sum(Decimal(str(m["total_cost"])) for m in issues.values())
        assert total == Decimal("100.00")

    def test_material_issue_rows_persist(self, facade, boms, released_wo):
        before = _count("work_order_material_issues")
        facade.complete_work_order(released_wo)
        assert _count("work_order_material_issues") >= before + 2


    def test_completion_posts_two_wip_journal_entries(self, facade, boms, released_wo):
        before_je = _count("journal_entries")
        res = facade.complete_work_order(released_wo)
        # material entry + output entry = 2
        assert _count("journal_entries") >= before_je + 2
        assert len(res["journal_entry_ids"]) == 2

        # Entry 1: Dr 1420 WIP / Cr 1030 Inventory (materials 100.00)
        ok, dr, codes = _balanced(res["journal_entry_ids"][0])
        assert ok, "material entry must balance"
        assert {"1420", "1030"} <= codes
        assert dr == Decimal("100.00")

        # Entry 2: Dr 1410 FG / Cr 1420 WIP (standard 10 × 10.00)
        ok, dr, codes = _balanced(res["journal_entry_ids"][1])
        assert ok, "output entry must balance"
        assert {"1410", "1420"} <= codes
        assert dr == Decimal("100.00")

    def test_all_completion_entries_are_balanced(self, facade, boms, released_wo):
        res = facade.complete_work_order(released_wo)
        for je in res["journal_entry_ids"]:
            ok, _, _ = _balanced(je)
            assert ok, f"entry {je} is not balanced"

    def test_partial_production_uses_actual_output(self, facade, boms):
        wo = facade.create_work_order(boms["bom_code"], 10)
        facade.release_work_order(wo)
        res = facade.complete_work_order(wo, produced_qty=4)
        row = _wo(wo)
        assert Decimal(str(row["produced_qty"])) == Decimal("4")
        # materials: 2×4=8 RAW-A (24.00) + 1×4=4 RAW-B (16.00) = 40.00
        assert Decimal(str(res["material_cost"])) == Decimal("40.00")
        # standard: 4 × 10.00 = 40.00 ⇒ variance 0
        assert Decimal(str(res["standard_cost"])) == Decimal("40.00")
        assert Decimal(str(res["variance"])) == Decimal("0.00")

    def test_completion_return_shape(self, facade, boms, released_wo):
        res = facade.complete_work_order(released_wo)
        assert set(res) >= {"work_order_number", "produced_qty", "material_cost",
                            "standard_cost", "variance", "batch_number",
                            "journal_entry_ids"}
        assert res["work_order_number"] == released_wo

    def test_variance_report_reflects_completed_wo(self, facade, boms, released_wo):
        facade.complete_work_order(released_wo)
        report = facade.variance_report()
        match = [r for r in report if r["work_order_number"] == released_wo]
        assert match, "completed WO must appear in the variance report"
        entry = match[0]
        assert entry["status"] == "completed"
        # material 100.00 vs standard 100.00 ⇒ no variance
        assert Decimal(entry["variance"]) == Decimal("0.00")


