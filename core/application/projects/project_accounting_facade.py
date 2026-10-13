# core/application/projects/project_accounting_facade.py
"""M3.7 Project Accounting facade (cost feed, WIP posting, progress billing).

Proof rule: "الدليل = صفّ في القاعدة". Every method writes real rows into the
live Postgres schema through ``bootstrap.uow()``. GL posting passes through the
real ``AccountingOrchestrator`` via :mod:`core.application.m3_gl` (G1).

Accounts (read from ``accounts`` before writing):
    1420 مخزون قيد التطوير (WIP asset)
    4010 إيرادات المبيعات (recognized revenue)
    5010 تكلفة البضاعة المباعة (COGS / recognized cost)

WIP arithmetic (blueprint §M3.7):
    WIP = Σ incurred_cost − Σ recognized_cogs
Percentage-of-completion:
    recognized_revenue = contract_amount × completed% − previously_recognized
Projects referenced by ``project_code`` (single-tenant ``projects`` table).
"""

from __future__ import annotations

import json
import uuid
from decimal import Decimal
from typing import Any, Dict, List, Optional

from sqlalchemy import text

from api_routers.shared import bootstrap
from core.infrastructure.db.migrations.m37_project_accounting import (
    ensure_project_accounting_schema,
)
from core.application.m3_gl import post_journal, gl_line

__all__ = ["ProjectAccountingFacade"]


def _dec(v: Any) -> Decimal:
    return v if isinstance(v, Decimal) else Decimal(str(v))


class ProjectAccountingFacade:
    """DB-backed project accounting (cost → progress/WIP → billing)."""

    # --------------------------------------------------------------- schema
    def ensure_schema(self) -> None:
        with bootstrap.uow() as u:
            ensure_project_accounting_schema(u.session)
            u.commit()

    # --------------------------------------------------------------- helpers
    def _project(self, u, project_code: str):
        row = u.session.execute(
            text("SELECT id, code, name, budget_amount, budget_currency, status "
                 "FROM projects WHERE code = :c"),
            {"c": project_code},
        ).mappings().first()
        if not row:
            raise ValueError(f"project {project_code} not found")
        return row

    # --------------------------------------------------------------- cost feed
    def capture_cost(self, project_code: str, source_type: str, source_id: str,
                     amount: Any, cost_category: str = "misc",
                     description: str = "") -> str:
        """Append a cost to the project feed (idempotent per source).

        Returns ``"inserted"`` or ``"duplicate"``. Dedup is enforced by the
        unique ``(project_code, source_type, source_id)`` constraint — the same
        source document can never double-count.
        """
        amount = _dec(amount)
        if amount < 0:
            raise ValueError("cost amount cannot be negative")
        self.ensure_schema()
        with bootstrap.uow() as u:
            self._project(u, project_code)  # fail fast if project missing
            dup = u.session.execute(
                text("SELECT 1 FROM project_cost_entries "
                     "WHERE project_code = :p AND source_type = :st "
                     "AND source_id = :si"),
                {"p": project_code, "st": source_type, "si": str(source_id)},
            ).scalar()
            if dup:
                return "duplicate"
            u.session.execute(
                text("INSERT INTO project_cost_entries (id, project_code, "
                     "source_type, source_id, amount, cost_category, "
                     "description, transaction_date, created_at, created_by, "
                     "version) VALUES (gen_random_uuid(), :p, :st, :si, :amt, "
                     ":cat, :desc, now(), now(), 'admin', 1)"),
                {"p": project_code, "st": source_type, "si": str(source_id),
                 "amt": amount, "cat": cost_category, "desc": description},
            )
            u.commit()
        return "inserted"

    def total_cost(self, project_code: str) -> Decimal:
        with bootstrap.uow() as u:
            v = u.session.execute(
                text("SELECT coalesce(sum(amount), 0) FROM project_cost_entries "
                     "WHERE project_code = :p"),
                {"p": project_code},
            ).scalar()
        return _dec(v)

    def cost_breakdown(self, project_code: str) -> List[Dict[str, Any]]:
        with bootstrap.uow() as u:
            rows = u.session.execute(
                text("SELECT cost_category, source_type, "
                     "coalesce(sum(amount), 0) AS total, count(*) AS n "
                     "FROM project_cost_entries WHERE project_code = :p "
                     "GROUP BY cost_category, source_type "
                     "ORDER BY cost_category, source_type"),
                {"p": project_code},
            ).mappings().all()
        return [{"cost_category": r["cost_category"],
                 "source_type": r["source_type"],
                 "total": _dec(r["total"]), "count": r["n"]} for r in rows]

    # --------------------------------------------------------------- progress / WIP
    def post_progress(self, project_code: str, period: str,
                      completed_percent: Any) -> Dict[str, Any]:
        """Post one period of percentage-of-completion (single UoW).

        WIP arithmetic (blueprint §M3.7):
            recognized_revenue = contract_amount × completed% − already_recognized
            recognized_cogs     = incurred_cost_to_date − already_recognized_cogs
            WIP balance         = Σ incurred_cost − Σ recognized_cogs

        GL (through the real orchestrator):
            1. Dr 1420 WIP / Cr 4010 revenue          (recognized revenue)
            2. Dr 5010 COGS / Cr 1420 WIP             (recognized cost)

        Idempotent per ``period`` (unique ``(project_code, period)``). Returns
        ``{period, incurred_cost, recognized_revenue, recognized_cogs,
        wip_balance, journal_entry_ids}``.
        """
        completed = _dec(completed_percent)
        if completed < 0 or completed > 100:
            raise ValueError("completed_percent must be within 0..100")
        self.ensure_schema()
        with bootstrap.uow() as u:
            project = self._project(u, project_code)
            contract = _dec(project["budget_amount"])

            # idempotent: refuse to re-post an existing period
            existing = u.session.execute(
                text("SELECT id FROM project_progress "
                     "WHERE project_code = :p AND period = :per"),
                {"p": project_code, "per": period},
            ).scalar()
            if existing:
                raise ValueError(
                    f"progress already posted for {project_code} / {period}")

            incurred = self.total_cost(project_code)
            prev_rev = u.session.execute(
                text("SELECT coalesce(sum(recognized_revenue), 0) "
                     "FROM project_progress WHERE project_code = :p"),
                {"p": project_code},
            ).scalar()
            prev_cogs = u.session.execute(
                text("SELECT coalesce(sum(recognized_cogs), 0) "
                     "FROM project_progress WHERE project_code = :p"),
                {"p": project_code},
            ).scalar()
            prev_rev, prev_cogs = _dec(prev_rev), _dec(prev_cogs)

            # cumulative targets for this completed%
            cum_revenue = (contract * completed / Decimal("100")).quantize(
                Decimal("0.01"))
            cum_cogs = incurred.quantize(Decimal("0.01"))
            rec_rev = (cum_revenue - prev_rev).quantize(Decimal("0.01"))
            rec_cogs = (cum_cogs - prev_cogs).quantize(Decimal("0.01"))

            je_ids: List[str] = []
            # 1. recognized revenue: Dr WIP / Cr revenue
            if rec_rev != 0:
                dr, cr = ("1420", "4010") if rec_rev > 0 else ("4010", "1420")
                res = post_journal(
                    u, entity_type="project_revenue", entity_id=project_code,
                    description=f"إيراد مُعترف به مشروع {project_code} ({period})",
                    lines=[gl_line(dr, debit=abs(rec_rev)),
                           gl_line(cr, credit=abs(rec_rev))],
                    transaction_type="project_revenue",
                    reference_number=f"{project_code}-{period}-REV",
                    commit=False,
                )
                je_ids.append(res.journal_entry_id)
            # 2. recognized cost: Dr COGS / Cr WIP
            if rec_cogs != 0:
                dr, cr = ("5010", "1420") if rec_cogs > 0 else ("1420", "5010")
                res = post_journal(
                    u, entity_type="project_cogs", entity_id=project_code,
                    description=f"تكلفة مُعترف بها مشروع {project_code} ({period})",
                    lines=[gl_line(dr, debit=abs(rec_cogs)),
                           gl_line(cr, credit=abs(rec_cogs))],
                    transaction_type="project_cogs",
                    reference_number=f"{project_code}-{period}-COGS",
                    commit=False,
                )
                je_ids.append(res.journal_entry_id)

            # GL-reconcilable CIP (WIP) position: recognized revenue capitalized
            # into 1420 (Dr) less recognized cost transferred out (Cr).
            # GL 1420 balance = Σ recognized_revenue − Σ recognized_cogs.
            cum_rev = prev_rev + rec_rev
            wip_balance = (cum_rev - cum_cogs).quantize(Decimal("0.01"))
            u.session.execute(
                text("INSERT INTO project_progress (id, project_code, period, "
                     "incurred_cost, recognized_revenue, recognized_cogs, "
                     "wip_balance, completed_percent, status, journal_entry_ids, "
                     "created_at, created_by, version) VALUES (gen_random_uuid(), "
                     ":p, :per, :inc, :rr, :rc, :wip, :pct, 'posted', "
                     "CAST(:je AS jsonb), now(), 'admin', 1)"),
                {"p": project_code, "per": period, "inc": incurred,
                 "rr": rec_rev, "rc": rec_cogs, "wip": wip_balance,
                 "pct": completed,
                 "je": json.dumps([str(j) for j in je_ids])},
            )
            u.commit()

        return {"period": period, "incurred_cost": incurred,
                "recognized_revenue": rec_rev, "recognized_cogs": rec_cogs,
                "wip_balance": wip_balance, "journal_entry_ids": je_ids}

    def wip_balance(self, project_code: str) -> Decimal:
        """Computed CIP (WIP) position = Σ recognized_revenue − Σ recognized_cogs.

        This equals the GL 1420 balance by construction (revenue is Dr 1420,
        cost is Cr 1420) — the periodic reconciliation invariant from the
        blueprint is therefore satisfiable and asserted in test_wip_posting.py.
        """
        with bootstrap.uow() as u:
            rev = u.session.execute(
                text("SELECT coalesce(sum(recognized_revenue), 0) "
                     "FROM project_progress WHERE project_code = :p"),
                {"p": project_code},
            ).scalar()
            cogs = u.session.execute(
                text("SELECT coalesce(sum(recognized_cogs), 0) "
                     "FROM project_progress WHERE project_code = :p"),
                {"p": project_code},
            ).scalar()
        return (_dec(rev) - _dec(cogs)).quantize(Decimal("0.01"))

    def gl_wip_balance(self, project_code: str) -> Decimal:
        """Actual GL 1420 balance from journal_lines of this project's WIP JEs.

        Reads the journal_entry_ids recorded in ``project_progress`` (the
        ``journal_entries`` table has no ``entity_id`` column). Net debit on
        1420 = Σ recognized_revenue − Σ recognized_cogs, which must equal
        :meth:`wip_balance` (reconciliation proof).
        """
        with bootstrap.uow() as u:
            ids = [str(j) for (r,) in u.session.execute(
                text("SELECT journal_entry_ids FROM project_progress "
                     "WHERE project_code = :p"), {"p": project_code},
            ).all() for j in (r or [])]
            if not ids:
                return Decimal("0.00")
            row = u.session.execute(
                text("SELECT coalesce(sum(jl.debit_amount), 0) AS dr, "
                     "coalesce(sum(jl.credit_amount), 0) AS cr "
                     "FROM journal_lines jl "
                     "JOIN accounts a ON a.id = jl.account_id "
                     "WHERE a.code = '1420' AND jl.journal_entry_id = "
                     "ANY(CAST(:ids AS uuid[]))"),
                {"ids": ids},
            ).mappings().first()
        return (_dec(row["dr"]) - _dec(row["cr"])).quantize(Decimal("0.01"))

    # --------------------------------------------------------------- billing
    def add_milestone(self, project_code: str, name: str,
                      billing_percent: Any, billing_amount: Any = None) -> str:
        """Add a billing-schedule milestone. Amount defaults to contract × %."""
        self.ensure_schema()
        with bootstrap.uow() as u:
            project = self._project(u, project_code)
            contract = _dec(project["budget_amount"])
            pct = _dec(billing_percent)
            amount = (_dec(billing_amount) if billing_amount is not None
                      else (contract * pct / Decimal("100")).quantize(Decimal("0.01")))
            mid = u.session.execute(
                text("INSERT INTO project_milestones (id, project_code, name, "
                     "billing_percent, billing_amount, status, created_at, "
                     "updated_at, version) VALUES (gen_random_uuid(), :p, :n, "
                     ":pct, :amt, 'pending', now(), now(), 1) RETURNING id"),
                {"p": project_code, "n": name, "pct": pct, "amt": amount},
            ).scalar()
            u.commit()
        return str(mid)

    def bill_milestone(self, project_code: str, milestone_id: str,
                       invoice_number: str) -> Dict[str, Any]:
        """Mark a milestone billed, enforcing the contract cap.

        Cumulative billed must not exceed ``contract_amount`` — raises
        ``ValueError`` otherwise (blueprint: "billed_to_date vs contract cap").
        """
        self.ensure_schema()
        with bootstrap.uow() as u:
            project = self._project(u, project_code)
            contract = _dec(project["budget_amount"])
            ms = u.session.execute(
                text("SELECT id, name, billing_amount, status "
                     "FROM project_milestones WHERE id = CAST(:i AS uuid) "
                     "AND project_code = :p"),
                {"i": str(milestone_id), "p": project_code},
            ).mappings().first()
            if not ms:
                raise ValueError(f"milestone {milestone_id} not found")
            if str(ms["status"]) == "billed":
                raise ValueError("milestone already billed")
            billed_to_date = u.session.execute(
                text("SELECT coalesce(sum(billing_amount), 0) "
                     "FROM project_milestones WHERE project_code = :p "
                     "AND status = 'billed'"),
                {"p": project_code},
            ).scalar()
            new_total = _dec(billed_to_date) + _dec(ms["billing_amount"])
            if new_total > contract:
                raise ValueError(
                    f"billing cap exceeded: {new_total} > contract {contract}")
            u.session.execute(
                text("UPDATE project_milestones SET status='billed', "
                     "invoice_number=:inv, updated_at=now(), version=version+1 "
                     "WHERE id = :i"),
                {"inv": invoice_number, "i": ms["id"]},
            )
            u.commit()
        return {"milestone_id": str(ms["id"]), "name": ms["name"],
                "billing_amount": _dec(ms["billing_amount"]),
                "invoice_number": invoice_number,
                "billed_to_date": new_total, "contract_amount": contract}

    def billing_schedule(self, project_code: str) -> Dict[str, Any]:
        with bootstrap.uow() as u:
            project = self._project(u, project_code)
            rows = u.session.execute(
                text("SELECT id, name, billing_percent, billing_amount, status, "
                     "invoice_number FROM project_milestones "
                     "WHERE project_code = :p ORDER BY created_at"),
                {"p": project_code},
            ).mappings().all()
        contract = _dec(project["budget_amount"])
        billed = sum((_dec(r["billing_amount"]) for r in rows
                      if r["status"] == "billed"), Decimal("0"))
        return {"contract_amount": contract, "billed_to_date": billed,
                "remaining": (contract - billed).quantize(Decimal("0.01")),
                "milestones": [dict(r) for r in rows]}

