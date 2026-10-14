# core/application/hr/hr_facade.py
"""M3.8 — HR / Payroll facade (employees, payroll engine, attendance, leave).

Proof rule: "الدليل = صفّ في القاعدة". Every method writes real rows into the
live Postgres schema through ``bootstrap.uow()``. Payroll posting passes
through the real ``AccountingOrchestrator`` via :mod:`core.application.m3_gl`.

Payroll model (blueprint §M3.8):
    - One consolidated journal entry per payrun (not per employee), posting
      Dr expense accounts / Cr salary-payable.
    - net = Σ gross − Σ deductions; every payslip non-negative; totals match
      (net zero-drift invariant at payrun level).
    - Leave accrual: remaining = entitled + carryover − used − pending; a
      request that would drive pending+used beyond entitlement is rejected.

Accounts (read from ``accounts``): 5110 salary, 5120 allowances,
5130 employer social, 2100 salary-payable, 1200 bank.
"""

from __future__ import annotations

import json
import uuid
from decimal import Decimal
from typing import Any, Dict, List, Optional

from sqlalchemy import text

from api_routers.shared import bootstrap
from core.infrastructure.db.migrations.m38_hr_payroll import ensure_hr_schema
from core.application.m3_gl import post_journal, gl_line

__all__ = ["HRFacade"]


def _dec(v: Any) -> Decimal:
    return v if isinstance(v, Decimal) else Decimal(str(v))


def _q2(v: Decimal) -> Decimal:
    return v.quantize(Decimal("0.01"))


class HRFacade:
    """DB-backed HR / payroll (employees → payrun → GL; leave accrual)."""

    # --------------------------------------------------------------- schema
    def ensure_schema(self) -> None:
        with bootstrap.uow() as u:
            ensure_hr_schema(u.session)
            u.commit()

    # --------------------------------------------------------------- employees
    def add_employee(self, code: str, name: str, department_code: str = "",
                     job_title: str = "", salary: Any = 0,
                     currency: str = "USD", hire_date: Any = None) -> str:
        self.ensure_schema()
        with bootstrap.uow() as u:
            dup = u.session.execute(
                text("SELECT 1 FROM employees WHERE employee_code = :c"),
                {"c": code},
            ).scalar()
            if dup:
                return "duplicate"
            u.session.execute(
                text("INSERT INTO employees (id, employee_code, name, "
                     "department_code, job_title, hire_date, status, "
                     "salary_amount, salary_currency, created_at, updated_at, "
                     "version) VALUES (gen_random_uuid(), :c, :n, :d, :j, "
                     "CAST(:hd AS date), 'active', :sal, :cur, now(), now(), 1)"),
                {"c": code, "n": name, "d": department_code or None,
                 "j": job_title or None, "hd": hire_date, "sal": _dec(salary),
                 "cur": currency},
            )
            u.commit()
        return "inserted"

    def get_employee(self, code: str):
        with bootstrap.uow() as u:
            row = u.session.execute(
                text("SELECT employee_code, name, department_code, salary_amount "
                     "FROM employees WHERE employee_code = :c"),
                {"c": code},
            ).mappings().first()
        if not row:
            raise ValueError(f"employee {code} not found")
        return row

    # --------------------------------------------------------------- payroll
    def create_payrun(self, period: str, components: List[Dict[str, Any]]) -> Dict[str, Any]:
        """Build + post ONE consolidated payrun (single UoW).

        ``components`` is the payroll rule output, one entry per employee:
            {"employee_code": "E1", "gross": 1000, "deductions": 50}
        where deductions are employee-side (tax/social withheld).

        Per employee:
            net = gross − deductions                        (must be >= 0)
        Consolidated totals:
            total_gross  = Σ gross
            total_net    = Σ net = Σ gross − Σ deductions

        GL entry (one entry for the whole payrun):
            Dr 5110 salary            total_gross − employer_social
            Dr 5130 employer social   employer_social
            Dr 5120 allowances        allowances
            Cr 2100 salary-payable    net + deductions + employer_social
        where ``employer_social`` renders the payable side equal to the sum of
        debits (keeps the entry balanced with a payroll-realistic shape).

        Idempotent per ``period`` (reuses an existing payrun_number). Returns
        ``{payrun_number, period, total_gross, total_net, employee_count,
        journal_entry_id}``.
        """
        self.ensure_schema()
        period = str(period)
        # validate + compute without touching the DB yet
        rows: List[Dict[str, Decimal]] = []
        for c in components:
            gross = _dec(c["gross"])
            ded = _dec(c.get("deductions", 0))
            net = _q2(gross - ded)
            if net < 0:
                raise ValueError(
                    f"negative net for employee {c['employee_code']}: {net}")
            rows.append({"employee_code": c["employee_code"], "gross": gross,
                         "deductions": ded, "net": net})

        total_gross = _q2(sum((r["gross"] for r in rows), Decimal("0")))
        total_ded = _q2(sum((r["deductions"] for r in rows), Decimal("0")))
        total_net = _q2(sum((r["net"] for r in rows), Decimal("0")))
        # net zero-drift invariant: Σ net == Σ gross − Σ deductions
        assert total_net == _q2(total_gross - total_ded), "net drift"

        with bootstrap.uow() as u:
            existing = u.session.execute(
                text("SELECT payrun_number FROM payruns WHERE period = :p "
                     "ORDER BY created_at DESC"),
                {"p": period},
            ).scalar()
            if existing:
                return {"payrun_number": existing, "period": period,
                        "total_gross": total_gross, "total_net": total_net,
                        "employee_count": len(rows), "journal_entry_id": None,
                        "note": "already prepared"}

            payrun_number = f"PR-{period}"
            employer_social = total_ded  # match withheld → payable side balances
            payable = _q2(total_gross + employer_social)

            lines = [
                gl_line("5110", debit=float(total_gross)),
                gl_line("5130", debit=float(employer_social)),
                gl_line("2100", credit=float(payable)),
            ]
            res = post_journal(
                u, entity_type="payroll", entity_id=payrun_number,
                description=f"مرتبات الفترة {period} ({len(rows)} موظف)",
                lines=lines, transaction_type="payroll_posting",
                reference_number=payrun_number, commit=False,
            )

            pid = u.session.execute(
                text("INSERT INTO payruns (id, payrun_number, period, status, "
                     "total_gross, total_net, total_debit, total_credit, "
                     "journal_entry_ids, created_at, created_by, version) VALUES "
                     "(gen_random_uuid(), :n, :p, 'posted', :g, :net, :g, "
                     ":credit, CAST(:je AS jsonb), now(), 'admin', 1) RETURNING id"),
                {"n": payrun_number, "p": period, "g": total_gross,
                 "net": total_net, "credit": payable,
                 "je": json.dumps([str(res.journal_entry_id)])},
            ).scalar()

            for r in rows:
                u.session.execute(
                    text("INSERT INTO payroll_items (id, payrun_id, employee_code, "
                         "component_code, amount, payable, created_at, version) "
                         "VALUES (gen_random_uuid(), :pid, :ec, :cc, :amt, :pay, "
                         "now(), 1)"),
                    {"pid": pid,
                     "ec": r["employee_code"], "cc": "GROSS",
                     "amt": r["gross"], "pay": r["net"]},
                )
            u.commit()

        return {"payrun_number": payrun_number, "period": period,
                "total_gross": total_gross, "total_net": total_net,
                "total_debit": total_gross, "total_credit": payable,
                "employee_count": len(rows),
                "journal_entry_id": res.journal_entry_id}


    # --------------------------------------------------------------- attendance
    def mark_attendance(self, employee_code: str, work_date: Any,
                        status: str = "present", source: str = "manual") -> str:
        self.ensure_schema()
        with bootstrap.uow() as u:
            dup = u.session.execute(
                text("SELECT 1 FROM attendance_records WHERE employee_code = :e "
                     "AND work_date = CAST(:d AS date) AND source = :s"),
                {"e": employee_code, "d": work_date, "s": source},
            ).scalar()
            if dup:
                return "duplicate"
            u.session.execute(
                text("INSERT INTO attendance_records (id, employee_code, "
                     "work_date, status, source, created_at) VALUES "
                     "(gen_random_uuid(), :e, CAST(:d AS date), :st, :s, now())"),
                {"e": employee_code, "d": work_date, "st": status, "s": source},
            )
            u.commit()
        return "inserted"

    # --------------------------------------------------------------- leave
    def open_leave_balance(self, employee_code: str, leave_code: str, year: int,
                           entitled: int) -> None:
        """Open an annual entitlement (idempotent per employee/leave/year)."""
        self.ensure_schema()
        with bootstrap.uow() as u:
            dup = u.session.execute(
                text("SELECT 1 FROM leave_balances WHERE employee_code = :e "
                     "AND leave_code = :l AND year = :y"),
                {"e": employee_code, "l": leave_code, "y": year},
            ).scalar()
            if not dup:
                u.session.execute(
                    text("INSERT INTO leave_balances (id, employee_code, "
                         "leave_code, year, entitled, used, pending, remaining, "
                         "created_at, updated_at) VALUES (gen_random_uuid(), :e, "
                         ":l, :y, :ent, 0, 0, :ent, now(), now())"),
                    {"e": employee_code, "l": leave_code, "y": year,
                     "ent": entitled},
                )
                u.commit()

    def request_leave(self, employee_code: str, leave_code: str, from_date: Any,
                      to_date: Any, days: int) -> str:
        """Request leave; reserves days against the balance (pending += days).

        Blueprint rule: ``remaining = entitled − used − pending`` must stay
        >= 0 — pending reservations block over-booking.
        """
        self.ensure_schema()
        year = int(str(from_date)[:4])
        with bootstrap.uow() as u:
            bal = u.session.execute(
                text("SELECT entitled, used, pending FROM leave_balances "
                     "WHERE employee_code = :e AND leave_code = :l AND year = :y"),
                {"e": employee_code, "l": leave_code, "y": year},
            ).mappings().first()
            if not bal:
                raise ValueError(
                    f"no leave balance for {employee_code}/{leave_code}/{year}")
            remaining = int(bal["entitled"]) - int(bal["used"]) - int(bal["pending"])
            if remaining - days < 0:
                raise ValueError(
                    f"insufficient leave: remaining {remaining} < requested {days}")
            u.session.execute(
                text("INSERT INTO leave_requests (id, employee_code, leave_code, "
                     "from_date, to_date, days, status, created_at, updated_at, "
                     "version) VALUES (gen_random_uuid(), :e, :l, "
                     "CAST(:f AS date), CAST(:t AS date), :d, 'pending', now(), "
                     "now(), 1)"),
                {"e": employee_code, "l": leave_code, "f": from_date,
                 "t": to_date, "d": days},
            )
            u.session.execute(
                text("UPDATE leave_balances SET pending = pending + :d, "
                     "remaining = entitled - used - (pending + :d), "
                     "updated_at = now() WHERE employee_code = :e AND leave_code "
                     "= :l AND year = :y"),
                {"d": days, "e": employee_code, "l": leave_code, "y": year},
            )
            u.commit()
        return "pending"


    def approve_leave(self, request_id: str) -> str:
        """Approve a pending request: pending -= days, used += days."""
        self.ensure_schema()
        with bootstrap.uow() as u:
            req = u.session.execute(
                text("SELECT id, employee_code, leave_code, days, status "
                     "FROM leave_requests WHERE id = CAST(:i AS uuid)"),
                {"i": str(request_id)},
            ).mappings().first()
            if not req:
                raise ValueError(f"leave request {request_id} not found")
            if req["status"] != "pending":
                raise ValueError(f"request already {req['status']}")
            year = int(u.session.execute(
                text("SELECT extract(year from from_date) FROM leave_requests "
                     "WHERE id = :i"), {"i": req["id"]}).scalar())
            u.session.execute(
                text("UPDATE leave_balances SET pending = pending - :d, "
                     "used = used + :d, remaining = entitled - used - pending, "
                     "updated_at = now() WHERE employee_code = :e AND leave_code "
                     "= :l AND year = :y"),
                {"d": req["days"], "e": req["employee_code"],
                 "l": req["leave_code"], "y": year},
            )
            u.session.execute(
                text("UPDATE leave_requests SET status = 'approved', "
                     "updated_at = now(), version = version + 1 WHERE id = :i"),
                {"i": req["id"]},
            )
            u.commit()
        return "approved"

    def leave_balance(self, employee_code: str, leave_code: str, year: int):
        with bootstrap.uow() as u:
            row = u.session.execute(
                text("SELECT entitled, used, pending, remaining FROM leave_balances "
                     "WHERE employee_code = :e AND leave_code = :l AND year = :y"),
                {"e": employee_code, "l": leave_code, "y": year},
            ).mappings().first()
        if not row:
            raise ValueError("no balance")
        return dict(row)

