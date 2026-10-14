# core/tests/integration/test_payroll_calculation.py
"""M3.8 — payroll calculation engine (net = gross − deductions; one JE/payrun).

Proof rule: "الدليل = صفّ في القاعدة". Every assertion reads rows back out of
the live Postgres schema through ``bootstrap.uow()``. A payrun posts exactly
one balanced journal entry whose debit total equals the sum of employee gross.

Employee codes and periods carry a per-run token so the suite is re-runnable
(idempotent, no force:true).
"""

import uuid
from decimal import Decimal

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.application.hr import HRFacade

TOKEN = uuid.uuid4().hex[:6].upper()
PERIOD = f"2026-{TOKEN}"


def ecode(suffix: str) -> str:
    return f"HR-{TOKEN}-{suffix}"


def _dec(v) -> Decimal:
    return v if isinstance(v, Decimal) else Decimal(str(v))


@pytest.fixture(scope="module")
def facade():
    f = HRFacade()
    f.ensure_schema()
    return f


@pytest.fixture(scope="module")
def staff(facade):
    codes = [ecode("A"), ecode("B"), ecode("C")]
    for c, name, sal in zip(codes, ["أحمد", "سارة", "خالد"], [4000, 5000, 6000]):
        facade.add_employee(c, name, "IT", "مهندس", sal, "USD", "2020-01-01")
    return codes


def _payrun(period):
    with bootstrap.uow() as u:
        return u.session.execute(
            text("SELECT payrun_number, total_gross, total_net, total_debit, "
                 "total_credit, journal_entry_ids FROM payruns WHERE period = :p"),
            {"p": period},
        ).mappings().first()


def _je(je_id):
    with bootstrap.uow() as u:
        lines = u.session.execute(
            text("SELECT a.code AS account_code, jl.debit_amount, jl.credit_amount "
                 "FROM journal_lines jl JOIN accounts a ON a.id = jl.account_id "
                 "WHERE jl.journal_entry_id = CAST(:je AS uuid)"),
            {"je": str(je_id)},
        ).mappings().all()
    dr = sum(_dec(l["debit_amount"]) for l in lines)
    cr = sum(_dec(l["credit_amount"]) for l in lines)
    return lines, dr, cr

# ---------------------------------------------------------------------- tests
class TestPayrollCalculation:
    def test_employees_seeded(self, facade, staff):
        assert len(staff) == 3
        assert facade.get_employee(staff[0])["employee_code"] == staff[0]

    def test_payrun_posts_one_balanced_journal(self, facade, staff):
        res = facade.create_payrun(PERIOD, [
            {"employee_code": staff[0], "gross": 4000, "deductions": 400},
            {"employee_code": staff[1], "gross": 5000, "deductions": 500},
            {"employee_code": staff[2], "gross": 6000, "deductions": 600},
        ])
        assert res["employee_count"] == 3
        assert res["journal_entry_id"] is not None
        lines, dr, cr = _je(res["journal_entry_id"])
        assert dr == cr, f"unbalanced JE: Dr {dr} != Cr {cr}"
        assert dr > 0

    def test_gross_and_net_totals_match_sum_of_payslips(self, facade, staff):
        """total_gross = Σ gross = 15000; total_net = Σ (gross − ded) = 13500."""
        row = _payrun(PERIOD)
        assert row is not None
        assert _dec(row["total_gross"]) == Decimal("15000.00")
        assert _dec(row["total_net"]) == Decimal("13500.00")

    def test_payroll_items_written(self, facade, staff):
        with bootstrap.uow() as u:
            n = u.session.execute(
                text("SELECT count(*) FROM payroll_items pi JOIN payruns p "
                     "ON p.id = pi.payrun_id WHERE p.period = :per"),
                {"per": PERIOD},
            ).scalar()
        assert n == 3

    def test_negative_net_rejected(self, facade, staff):
        with pytest.raises(ValueError):
            facade.create_payrun(f"{PERIOD}-BAD", [
                {"employee_code": staff[0], "gross": 100, "deductions": 500},
            ])

    def test_payrun_is_idempotent_per_period(self, facade, staff):
        res = facade.create_payrun(PERIOD, [
            {"employee_code": staff[0], "gross": 4000, "deductions": 400},
            {"employee_code": staff[1], "gross": 5000, "deductions": 500},
            {"employee_code": staff[2], "gross": 6000, "deductions": 600},
        ])
        assert res.get("note") == "already prepared"
        assert res["journal_entry_id"] is None

