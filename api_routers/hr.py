# api_routers/hr.py
"""M3.8 HR / Payroll API — thin HTTP layer over HRFacade.

Powers the HR screens (payroll list, timesheet/attendance, leave requests).
Every endpoint delegates to the DB-backed facade ("الدليل = صفّ في القاعدة")
— no business logic lives here; payroll GL posting is handled inside the facade
via the real AccountingOrchestrator.
"""

from typing import List, Optional

from fastapi import APIRouter, Depends, Query, status, HTTPException
from pydantic import BaseModel
from sqlalchemy import text

from api_routers.shared import bootstrap, logger, ApiResponse, get_current_user

router = APIRouter(prefix="", tags=["hr"])


# --------------------------------------------------------------------- models
class EmployeeIn(BaseModel):
    code: str
    name: str
    department_code: str = ""
    job_title: str = ""
    salary: float = 0
    currency: str = "USD"
    hire_date: Optional[str] = None


class PayComponentIn(BaseModel):
    employee_code: str
    gross: float
    deductions: float = 0


class CreatePayrunRequest(BaseModel):
    period: str
    components: List[PayComponentIn]


class AttendanceIn(BaseModel):
    employee_code: str
    work_date: str
    status: str = "present"
    source: str = "manual"


class LeaveBalanceIn(BaseModel):
    employee_code: str
    leave_code: str
    year: int
    entitled: int


class LeaveRequestIn(BaseModel):
    employee_code: str
    leave_code: str
    from_date: str
    to_date: str
    days: int


def _facade():
    from core.application.hr.hr_facade import HRFacade
    return HRFacade()


def _ok(message, data):
    return ApiResponse(success=True, message=message, data=data)


def _err(e):
    logger.error(f"hr error: {e}")
    raise HTTPException(status_code=400, detail=str(e))


# ------------------------------------------------------------------ employees
@router.post("/api/hr/employees", response_model=ApiResponse,
             status_code=status.HTTP_201_CREATED)
async def add_employee(request: EmployeeIn, current_user: dict = Depends(get_current_user)):
    try:
        code = _facade().add_employee(
            request.code, request.name, request.department_code,
            request.job_title, request.salary, request.currency, request.hire_date)
        return _ok("تم إضافة الموظف", {"employee_code": code})
    except Exception as e:
        _err(e)


@router.get("/api/hr/employees", response_model=ApiResponse)
async def list_employees(current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as u:
            rows = u.session.execute(text(
                "SELECT employee_code, name, department_code, job_title, "
                "salary_amount, salary_currency, status, hire_date "
                "FROM employees ORDER BY employee_code"
            )).mappings().all()
            items = []
            for r in rows:
                d = dict(r)
                d["salary_amount"] = float(d["salary_amount"]) if d["salary_amount"] is not None else 0.0
                d["hire_date"] = d["hire_date"].isoformat() if d["hire_date"] else None
                items.append(d)
        return _ok("الموظفون", {"items": items})
    except Exception as e:
        _err(e)


# --------------------------------------------------------------------- payroll
@router.post("/api/hr/payruns", response_model=ApiResponse,
             status_code=status.HTTP_201_CREATED)
async def create_payrun(request: CreatePayrunRequest, current_user: dict = Depends(get_current_user)):
    try:
        res = _facade().create_payrun(
            request.period,
            [{"employee_code": c.employee_code, "gross": c.gross,
              "deductions": c.deductions} for c in request.components])
        return _ok("تم إنشاء مسيّر الرواتب وترحيله", res)
    except Exception as e:
        _err(e)


@router.get("/api/hr/payruns", response_model=ApiResponse)
async def list_payruns(current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as u:
            rows = u.session.execute(text(
                "SELECT id, payrun_number, period, total_gross, total_advances, "
                "total_net, employee_count, status, created_at "
                "FROM payruns ORDER BY created_at DESC"
            )).mappings().all()
            items = []
            for r in rows:
                d = dict(r)
                d["id"] = str(d["id"])
                for k in ("total_gross", "total_advances", "total_net"):
                    d[k] = float(d[k]) if d[k] is not None else 0.0
                d["created_at"] = d["created_at"].isoformat() if d["created_at"] else None
                items.append(d)
        return _ok("مسيّرات الرواتب", {"items": items})
    except Exception as e:
        _err(e)


@router.get("/api/hr/payruns/{payrun_id}/items", response_model=ApiResponse)
async def payrun_items(payrun_id: str, current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as u:
            rows = u.session.execute(text(
                "SELECT employee_code, employee_name, basic_salary, "
                "allowances_amount, bonus_amount, advances_deducted, "
                "other_deductions, gross_pay, net_pay FROM payroll_items "
                "WHERE payrun_id = CAST(:p AS uuid) ORDER BY employee_code"
            ), {"p": payrun_id}).mappings().all()
            items = []
            for r in rows:
                d = dict(r)
                for k in ("basic_salary", "allowances_amount", "bonus_amount",
                          "advances_deducted", "other_deductions",
                          "gross_pay", "net_pay"):
                    d[k] = float(d[k]) if d[k] is not None else 0.0
                items.append(d)
        return _ok("بنود مسيّر الرواتب", {"items": items})
    except Exception as e:
        _err(e)

# ------------------------------------------------------------------ attendance
@router.post("/api/hr/attendance", response_model=ApiResponse,
             status_code=status.HTTP_201_CREATED)
async def mark_attendance(request: AttendanceIn, current_user: dict = Depends(get_current_user)):
    try:
        res = _facade().mark_attendance(
            request.employee_code, request.work_date, request.status, request.source)
        return _ok("تم تسجيل الحضور", {"result": res})
    except Exception as e:
        _err(e)


@router.get("/api/hr/attendance", response_model=ApiResponse)
async def list_attendance(employee_code: Optional[str] = Query(None, alias="employee_code"),
                          current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as u:
            q = ("SELECT employee_code, work_date, status, source FROM attendance_records")
            params = {}
            if employee_code:
                q += " WHERE employee_code = :e"
                params["e"] = employee_code
            q += " ORDER BY work_date DESC"
            rows = u.session.execute(text(q), params).mappings().all()
            items = []
            for r in rows:
                d = dict(r)
                d["work_date"] = d["work_date"].isoformat() if d["work_date"] else None
                items.append(d)
        return _ok("سجل الحضور", {"items": items})
    except Exception as e:
        _err(e)


# ------------------------------------------------------------------ leave
@router.post("/api/hr/leave-balances", response_model=ApiResponse,
             status_code=status.HTTP_201_CREATED)
async def open_leave_balance(request: LeaveBalanceIn,
                             current_user: dict = Depends(get_current_user)):
    try:
        _facade().open_leave_balance(request.employee_code, request.leave_code,
                                     request.year, request.entitled)
        return _ok("تم فتح رصيد الإجازات",
                   {"employee_code": request.employee_code,
                    "leave_code": request.leave_code,
                    "year": request.year, "entitled": request.entitled})
    except Exception as e:
        _err(e)


@router.get("/api/hr/leave-balances", response_model=ApiResponse)
async def list_leave_balances(
        employee_code: Optional[str] = Query(None, alias="employee_code"),
        year: Optional[int] = Query(None),
        current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as u:
            q = ("SELECT employee_code, leave_code, year, entitled, used, "
                 "pending, remaining FROM leave_balances")
            where, params = [], {}
            if employee_code:
                where.append("employee_code = :e"); params["e"] = employee_code
            if year is not None:
                where.append("year = :y"); params["y"] = year
            if where:
                q += " WHERE " + " AND ".join(where)
            q += " ORDER BY employee_code, leave_code, year"
            rows = u.session.execute(text(q), params).mappings().all()
            items = [dict(r) for r in rows]
        return _ok("أرصدة الإجازات", {"items": items})
    except Exception as e:
        _err(e)


@router.post("/api/hr/leave-requests", response_model=ApiResponse,
             status_code=status.HTTP_201_CREATED)
async def request_leave(request: LeaveRequestIn,
                        current_user: dict = Depends(get_current_user)):
    try:
        req_id = _facade().request_leave(
            request.employee_code, request.leave_code,
            request.from_date, request.to_date, request.days)
        return _ok("تم إرسال طلب الإجازة", {"request_id": req_id})
    except Exception as e:
        _err(e)


@router.post("/api/hr/leave-requests/{request_id}/approve", response_model=ApiResponse)
async def approve_leave(request_id: str,
                        current_user: dict = Depends(get_current_user)):
    try:
        _facade().approve_leave(request_id)
        return _ok("تمت الموافقة على الإجازة", {"request_id": request_id})
    except Exception as e:
        _err(e)


@router.get("/api/hr/leave-requests", response_model=ApiResponse)
async def list_leave_requests(
        employee_code: Optional[str] = Query(None, alias="employee_code"),
        status_filter: Optional[str] = Query(None, alias="status"),
        current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as u:
            q = ("SELECT id, employee_code, leave_code, from_date, to_date, "
                 "days, status, created_at FROM leave_requests")
            where, params = [], {}
            if employee_code:
                where.append("employee_code = :e"); params["e"] = employee_code
            if status_filter:
                where.append("status = :s"); params["s"] = status_filter
            if where:
                q += " WHERE " + " AND ".join(where)
            q += " ORDER BY created_at DESC"
            rows = u.session.execute(text(q), params).mappings().all()
            items = []
            for r in rows:
                d = dict(r)
                d["id"] = str(d["id"])
                for k in ("from_date", "to_date", "created_at"):
                    d[k] = d[k].isoformat() if d[k] else None
                items.append(d)
        return _ok("طلبات الإجازة", {"items": items})
    except Exception as e:
        _err(e)

