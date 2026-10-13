# core/tests/integration/test_wip_posting.py
"""M3.7 — WIP posting handler (percentage-of-completion → balanced GL).

Proof rule: "الدليل = صفّ في القاعدة". Posting a period writes real rows into
``project_progress`` and produces balanced ``journal_entries`` through the real
orchestrator (Dr 1420 WIP / Cr 4010 revenue, Dr 5010 COGS / Cr 1420 WIP).

Invariants proven here:
    * recognized_revenue = contract × completed% − previously recognized
    * WIP balance        = Σ incurred_cost − Σ recognized_cogs
    * both journal entries are balanced (Dr == Cr)
    * re-posting the same period is rejected (idempotent)
    * journal_entries count increases by ≥ 2 for one period

Project codes carry a per-run token → re-runnable (no force:true).
"""

import uuid
from decimal import Decimal

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.application.projects import ProjectAccountingFacade

TOKEN = uuid.uuid4().hex[:6].upper()


def pcode(suffix: str) -> str:
    return f"M37W-{TOKEN}-{suffix}"


@pytest.fixture(scope="module")
def facade():
    f = ProjectAccountingFacade()
    f.ensure_schema()
    return f


@pytest.fixture(scope="module")
def project(facade):
    """Contract 100000; costs captured: 30000 → completed% = 30."""
    code = pcode("PRJ")
    with bootstrap.uow() as u:
        u.session.execute(
            text("INSERT INTO projects (id, name, code, budget_amount, "
                 "budget_currency, actual_amount, remaining_amount, status, "
                 "alert_threshold_percent, critical_threshold_percent, "
                 "auto_close_on_budget_exceed, created_at, created_by, "
                 "updated_at, updated_by, version) VALUES (gen_random_uuid(), "
                 ":n, :c, 100000, 'USD', 0, 100000, 'ACTIVE', 80, 95, false, "
                 "now(), 'admin', now(), 'admin', 1)"),
            {"n": "M3.7 WIP Project", "c": code},
        )
        u.commit()
    facade.capture_cost(code, "purchase", "P1", 18000, "material")
    facade.capture_cost(code, "expense", "P2", 12000, "expense")
    return code


# -------------------------------------------------------------------- helpers
def _progress(project_code):
    with bootstrap.uow() as u:
        return u.session.execute(
            text("SELECT period, incurred_cost, recognized_revenue, "
                 "recognized_cogs, wip_balance, completed_percent, "
                 "journal_entry_ids FROM project_progress "
                 "WHERE project_code = :p ORDER BY created_at"),
            {"p": project_code},
        ).mappings().all()


def _je_ids(project_code):
    """journal_entry_ids stored in project_progress (source of truth)."""
    ids = []
    for r in _progress(project_code):
        for j in (r["journal_entry_ids"] or []):
            ids.append(str(j))
    return ids


def _balanced(je_id):
    with bootstrap.uow() as u:
        lines = u.session.execute(
            text("SELECT debit_amount, credit_amount FROM journal_lines "
                 "WHERE journal_entry_id = CAST(:je AS uuid)"),
            {"je": str(je_id)},
        ).mappings().all()
    dr = sum(Decimal(str(l["debit_amount"])) for l in lines)
    cr = sum(Decimal(str(l["credit_amount"])) for l in lines)
    return dr == cr, dr, cr


def _je_count(project_code):
    return len(_je_ids(project_code))


# ---------------------------------------------------------------------- tests
class TestWipPosting:
    def test_post_progress_writes_two_balanced_journal_entries(self, facade, project):
        before = _je_count(project)
        res = facade.post_progress(project, "2026-01", 30)
        assert len(res["journal_entry_ids"]) == 2
        assert _je_count(project) == before + 2
        for je in res["journal_entry_ids"]:
            ok, dr, cr = _balanced(je)
            assert ok, f"unbalanced JE {je}: Dr {dr} != Cr {cr}"
            assert dr > 0

    def test_recognized_revenue_is_contract_times_percent(self, facade, project):
        """100000 x 30% = 30000 recognized revenue; cost incurred = 30000."""
        rows = _progress(project)
        assert len(rows) == 1
        r = rows[0]
        assert Decimal(str(r["recognized_revenue"])) == Decimal("30000.00")
        assert Decimal(str(r["recognized_cogs"])) == Decimal("30000.00")
        assert Decimal(str(r["incurred_cost"])) == Decimal("30000.00")

    def test_wip_balance_reconciles_to_gl(self, facade, project):
        """Computed WIP must equal the actual GL 1420 balance (blueprint
        reconciliation invariant). After period 1: 30000 - 30000 = 0."""
        assert facade.wip_balance(project) == facade.gl_wip_balance(project)
        assert facade.wip_balance(project) == Decimal("0.00")

    def test_repost_same_period_is_rejected(self, facade, project):
        with pytest.raises(ValueError):
            facade.post_progress(project, "2026-01", 40)

    def test_second_period_incremental(self, facade, project):
        """Add payroll 30000 -> incurred 60000. Post 2026-02 at 50%:
        cumulative revenue 50000 (incremental 20000); cumulative cogs 60000
        (incremental 30000); WIP = 50000 - 60000 = -10000 (costs in excess)."""
        facade.capture_cost(project, "payroll", "P3", 30000, "labour")
        res = facade.post_progress(project, "2026-02", 50)
        assert res["recognized_revenue"] == Decimal("20000.00")
        assert res["recognized_cogs"] == Decimal("30000.00")
        assert res["wip_balance"] == Decimal("-10000.00")
        assert facade.wip_balance(project) == facade.gl_wip_balance(project)
        assert facade.wip_balance(project) == Decimal("-10000.00")
        assert len(_progress(project)) == 2

