# core/tests/integration/test_project_cost_capture.py
"""M3.7 — project cost capture feed (labour/material/expense → one feed).

Proof rule: "الدليل = صفّ في القاعدة". Every assertion reads rows back out of
the live Postgres schema through ``bootstrap.uow()``. Costs from heterogeneous
sources (purchase, expense, payroll, inventory) are aggregated into the single
polymorphic ``project_cost_entries`` feed and deduped by
``(project_code, source_type, source_id)``.

Project codes carry a per-run token so the suite is re-runnable (idempotent,
no force:true).
"""

import uuid
from decimal import Decimal

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.application.projects import ProjectAccountingFacade

TOKEN = uuid.uuid4().hex[:6].upper()


def pcode(suffix: str) -> str:
    return f"M37-{TOKEN}-{suffix}"


@pytest.fixture(scope="module")
def facade():
    f = ProjectAccountingFacade()
    f.ensure_schema()
    return f


@pytest.fixture(scope="module")
def project(facade):
    """A single active project (contract = budget_amount = 100000)."""
    code = pcode("PRJ")
    with bootstrap.uow() as u:
        exists = u.session.execute(
            text("SELECT 1 FROM projects WHERE code = :c"), {"c": code}
        ).scalar()
        if not exists:
            u.session.execute(
                text("INSERT INTO projects (id, name, code, budget_amount, "
                     "budget_currency, actual_amount, remaining_amount, status, "
                     "alert_threshold_percent, critical_threshold_percent, "
                     "auto_close_on_budget_exceed, created_at, created_by, "
                     "updated_at, updated_by, version) VALUES (gen_random_uuid(), "
                     ":n, :c, 100000, 'USD', 0, 100000, 'ACTIVE', 80, 95, false, "
                     "now(), 'admin', now(), 'admin', 1)"),
                {"n": "M3.7 Test Project", "c": code},
            )
        u.commit()
    return code


# -------------------------------------------------------------------- helpers
def _feed(project_code):
    with bootstrap.uow() as u:
        return u.session.execute(
            text("SELECT source_type, source_id, amount, cost_category "
                 "FROM project_cost_entries WHERE project_code = :p "
                 "ORDER BY transaction_date"),
            {"p": project_code},
        ).mappings().all()


def _feed_count(project_code):
    with bootstrap.uow() as u:
        return u.session.execute(
            text("SELECT count(*) FROM project_cost_entries "
                 "WHERE project_code = :p"),
            {"p": project_code},
        ).scalar()


# ---------------------------------------------------------------------- tests
class TestCostFeed:
    def test_heterogeneous_sources_land_in_one_feed(self, facade, project):
        """purchase + expense + payroll + inventory each append one row."""
        facade.capture_cost(project, "purchase", "PO-1", 15000, "material", "cement")
        facade.capture_cost(project, "expense", "EX-1", 3200, "expense", "rent")
        facade.capture_cost(project, "payroll", "PR-1", 12000, "labour", "wages")
        facade.capture_cost(project, "inventory", "ISS-1", 5800, "material", "steel")
        rows = _feed(project)
        sources = {r["source_type"] for r in rows}
        assert {"purchase", "expense", "payroll", "inventory"} <= sources
        assert _feed_count(project) >= 4

    def test_total_cost_sums_all_entries(self, facade, project):
        total = facade.total_cost(project)
        rows = _feed(project)
        expected = sum(Decimal(str(r["amount"])) for r in rows)
        assert total == expected
        assert total > 0

    def test_duplicate_source_is_rejected(self, facade, project):
        """(source_type, source_id) unique - same doc cannot double-count."""
        project2 = pcode("DUP")
        with bootstrap.uow() as u:
            u.session.execute(
                text("INSERT INTO projects (id, name, code, budget_amount, "
                     "budget_currency, actual_amount, remaining_amount, status, "
                     "alert_threshold_percent, critical_threshold_percent, "
                     "auto_close_on_budget_exceed, created_at, created_by, "
                     "updated_at, updated_by, version) VALUES (gen_random_uuid(), "
                     ":n, :c, 5000, 'USD', 0, 5000, 'ACTIVE', 80, 95, false, "
                     "now(), 'admin', now(), 'admin', 1)"),
                {"n": "Dup Project", "c": project2},
            )
            u.commit()
        assert facade.capture_cost(project2, "purchase", "PO-X", 100) == "inserted"
        assert facade.capture_cost(project2, "purchase", "PO-X", 100) == "duplicate"
        assert _feed_count(project2) == 1
        assert facade.total_cost(project2) == Decimal("100")

    def test_negative_cost_rejected(self, facade, project):
        with pytest.raises(ValueError):
            facade.capture_cost(project, "expense", "NEG-1", -50)

    def test_breakdown_groups_by_category(self, facade, project):
        bd = facade.cost_breakdown(project)
        cats = {b["cost_category"] for b in bd}
        assert {"material", "expense", "labour"} <= cats
        for b in bd:
            assert b["total"] > 0 and b["count"] >= 1
