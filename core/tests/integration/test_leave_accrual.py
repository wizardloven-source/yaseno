# core/tests/integration/test_leave_accrual.py
"""M3.8 — leave accrual (remaining = entitled − used − pending; no over-book).

Proof rule: "الدليل = صفّ في القاعدة". Every assertion reads rows back out of
the live Postgres schema through ``bootstrap.uow()``. A pending request reserves
days (pending += days) so a second over-booking request is rejected; approving
moves days from pending to used and keeps the invariant
``remaining = entitled − used − pending``.

Employee/leave codes carry a per-run token so the suite is re-runnable
(idempotent, no force:true).
"""

import uuid

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.application.hr import HRFacade

TOKEN = uuid.uuid4().hex[:6].upper()
YEAR = 2026
EMP = f"HR-{TOKEN}-LV"
LEAVE = "ANNUAL"


@pytest.fixture(scope="module")
def facade():
    f = HRFacade()
    f.ensure_schema()
    return f


@pytest.fixture(scope="module")
def employee(facade):
    facade.add_employee(EMP, "موظف إجازات", "HR", "محاسب", 3000, "USD",
                        "2021-01-01")
    facade.open_leave_balance(EMP, LEAVE, YEAR, 21)  # 21 days entitled
    return EMP


def _latest_request_id(emp):
    """Most-recent leave request for this employee (regardless of status)."""
    with bootstrap.uow() as u:
        return str(u.session.execute(
            text("SELECT id FROM leave_requests WHERE employee_code = :e "
                 "ORDER BY created_at DESC"),
            {"e": emp},
        ).scalar())


# ---------------------------------------------------------------------- tests
class TestLeaveAccrual:
    def test_opening_balance(self, facade, employee):
        b = facade.leave_balance(employee, LEAVE, YEAR)
        assert b["entitled"] == 21
        assert b["used"] == 0
        assert b["pending"] == 0
        assert b["remaining"] == 21

    def test_request_reserves_days(self, facade, employee):
        facade.request_leave(employee, LEAVE, f"{YEAR}-03-01", f"{YEAR}-03-05", 5)
        b = facade.leave_balance(employee, LEAVE, YEAR)
        assert b["pending"] == 5
        assert b["used"] == 0
        assert b["remaining"] == 16  # 21 − 0 − 5

    def test_second_request_within_limit(self, facade, employee):
        facade.request_leave(employee, LEAVE, f"{YEAR}-07-01", f"{YEAR}-07-10", 10)
        b = facade.leave_balance(employee, LEAVE, YEAR)
        assert b["pending"] == 15
        assert b["remaining"] == 6  # 21 − 0 − 15

    def test_over_booking_rejected(self, facade, employee):
        """remaining is 6; requesting 7 days must fail — pending blocks it."""
        with pytest.raises(ValueError):
            facade.request_leave(employee, LEAVE, f"{YEAR}-09-01",
                                 f"{YEAR}-09-08", 7)
        # balance unchanged
        b = facade.leave_balance(employee, LEAVE, YEAR)
        assert b["pending"] == 15
        assert b["remaining"] == 6

    def test_approval_moves_pending_to_used(self, facade, employee):
        # latest request is the 10-day one (2026-07); approving it:
        # used 10, pending 15−10=5, remaining 21−10−5=6
        rid = _latest_request_id(employee)
        facade.approve_leave(rid)
        b = facade.leave_balance(employee, LEAVE, YEAR)
        assert b["used"] == 10
        assert b["pending"] == 5
        assert b["remaining"] == 6  # 21 − 10 − 5

    def test_approval_is_idempotent_guarded(self, facade, employee):
        rid = _latest_request_id(employee)
        # approving again (now 'approved') must raise, not double-count
        with pytest.raises(ValueError):
            facade.approve_leave(rid)
        b = facade.leave_balance(employee, LEAVE, YEAR)
        assert b["used"] == 10


class TestAttendance:
    """Attendance ingestion is deduped by (employee, work_date, source) so a
    re-punched clock-in never double-counts (blueprint M3.8 §2)."""

    def test_mark_attendance_inserts(self, facade, employee):
        assert facade.mark_attendance(employee, f"{YEAR}-02-02", "present") == "inserted"
        with bootstrap.uow() as u:
            n = u.session.execute(
                text("SELECT count(*) FROM attendance_records "
                     "WHERE employee_code = :e AND work_date = CAST(:d AS date)"),
                {"e": employee, "d": f"{YEAR}-02-02"},
            ).scalar()
        assert n == 1

    def test_duplicate_punch_rejected(self, facade, employee):
        # same (employee, date, source) → 'duplicate', no second row
        assert facade.mark_attendance(employee, f"{YEAR}-02-02", "present") == "duplicate"
        with bootstrap.uow() as u:
            n = u.session.execute(
                text("SELECT count(*) FROM attendance_records "
                     "WHERE employee_code = :e AND work_date = CAST(:d AS date)"),
                {"e": employee, "d": f"{YEAR}-02-02"},
            ).scalar()
        assert n == 1

