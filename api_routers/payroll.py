# api_routers/payroll.py
"""YAseen ERP - الرواتب وشؤون الموظفين المبسّطة (M5.02).

واجهة HTTP لدورة رواتب عملية كاملة:

1. بطاقات الموظفين (الأجر الأساسي + البدلات + حساب الأجر).
2. السلف والمكافآت والخصومات الشهرية.
3. توليد مسير رواتب شهري ثم اعتماده وترحيل قيده المحاسبي:

       Dr 5110 رواتب وأجور            Σ الأساسي
       Dr 5120 بدلات ومكافآت          Σ البدلات + Σ المكافآت
       Cr 1660 سلف الموظفين           Σ السلف المسوّاة
       Cr 2200 الضرائب المستحقة        Σ الاستقطاعات الأخرى
       Cr صندوق/بنك مختار              Σ الصافي المدفوع

القيد متوازن دائماً لأن الصافي = الإجمالي − السلف − الاستقطاعات.
"""
from decimal import Decimal
from datetime import date
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field
from sqlalchemy import text

from api_routers.shared import bootstrap, logger, ApiResponse, get_current_user
from api_routers.shared.auth_deps import require_permission
from core.application.security.authorization import PermissionDeniedError

router = APIRouter(prefix="", tags=["payroll"])

_SALARY_EXPENSE = "5110"        # رواتب وأجور
_ALLOWANCES_EXPENSE = "5120"    # بدلات ومكافآت
_EMPLOYEE_ADVANCES = "1660"     # سلف الموظفين
_WITHHOLDING_PAYABLE = "2200"   # الضرائب المستحقة (استقطاعات)

_KIND_LABELS = {"advance": "سلفة", "bonus": "مكافأة", "deduction": "خصم"}


# --------------------------------------------------------------- نماذج الطلب
class EmployeeRequest(BaseModel):
    employee_code: Optional[str] = Field(default=None, max_length=50)
    name: str = Field(min_length=1, max_length=200)
    job_title: Optional[str] = None
    department_code: Optional[str] = None
    hire_date: Optional[date] = None
    salary_amount: Decimal = Field(default=Decimal("0"), ge=0)
    allowances_amount: Decimal = Field(default=Decimal("0"), ge=0)
    salary_currency: str = Field(default="USD", min_length=3, max_length=3)
    gl_account_code: Optional[str] = None
    site_id: Optional[str] = None
    status: str = Field(default="active", pattern="^(active|inactive)$")


class AdvanceRequest(BaseModel):
    employee_code: str = Field(min_length=1, max_length=50)
    kind: str = Field(default="advance", pattern="^(advance|bonus|deduction)$")
    amount: Decimal = Field(gt=0)
    payroll_month: str = Field(pattern="^[0-9]{4}-[0-9]{2}$")
    advance_date: Optional[date] = None
    fund_id: Optional[str] = None
    notes: Optional[str] = None


class GenerateRunRequest(BaseModel):
    period: str = Field(pattern="^[0-9]{4}-[0-9]{2}$")
    fund_id: Optional[str] = None
    employee_codes: Optional[List[str]] = None
    include_zero_salary: bool = False


class ApproveRunRequest(BaseModel):
    fund_id: Optional[str] = None


# ------------------------------------------------------------------ مساعدات
def _q2(value: Any) -> Decimal:
    return Decimal(str(value or 0)).quantize(Decimal("0.01"))


def _ensure_schema() -> None:
    from core.infrastructure.db.migrations.m502_payroll_advances import (
        ensure_payroll_advances_schema,
    )
    with bootstrap.uow() as u:
        ensure_payroll_advances_schema(u.session)
        u.commit()


_DEFAULT_PAYMENT_ACCOUNT = "1010"   # الصندوق
_LIQUID_ACCOUNTS = ("1010", "1020", "1100", "1200", "1210", "1220")


def _fund_account(session: Any, fund_id: Optional[str]) -> tuple:
    """إرجاع (account_code, currency) للحساب السائل للصندوق المختار.

    بعض الصناديق تحمل في ``account_code`` معرّفاً داخلياً لحساب فواتير لا
    يصلح طرفاً نقدياً في قيد الرواتب، لذا نقبل فقط حسابات الصندوق/البنك
    ونرجع إلى 1010 عند عدم المطابقة حتى لا يفشل الترحيل.
    """
    currency = "USD"
    if fund_id:
        row = session.execute(
            text("SELECT account_code, currency FROM funds WHERE id = CAST(:id AS uuid)"),
            {"id": fund_id},
        ).first()
        if row:
            currency = str(row[1] or "USD")
            code = str(row[0]) if row[0] else None
            if code and code in _LIQUID_ACCOUNTS:
                exists = session.execute(
                    text("SELECT 1 FROM accounts WHERE code = :c AND is_active = true"),
                    {"c": code},
                ).scalar()
                if exists:
                    return code, currency
    return _DEFAULT_PAYMENT_ACCOUNT, currency


def _iso(value: Any) -> Any:
    if value is None:
        return None
    if isinstance(value, (date,)):
        return value.isoformat()
    if hasattr(value, "isoformat"):
        return value.isoformat()
    return value


# ------------------------------------------------------------------- الموظفون
@router.get("/api/payroll/employees", response_model=ApiResponse)
async def list_employees(
    status: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    limit: int = Query(500, ge=1, le=2000),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    """جلب بطاقات الموظفين مع إجماليات الأجور."""
    try:
        _ensure_schema()
        where: List[str] = ["1 = 1"]
        params: Dict[str, Any] = {"limit": limit, "offset": offset}
        if status:
            where.append("status = :status")
            params["status"] = status
        if search:
            where.append("(name ILIKE :q OR employee_code ILIKE :q "
                         "OR COALESCE(job_title, '') ILIKE :q)")
            params["q"] = f"%{search}%"
        clause = " AND ".join(where)

        with bootstrap.uow() as u:
            rows = u.session.execute(
                text(f"SELECT id, employee_code, name, department_code, job_title, "
                     f"hire_date, status, salary_amount, allowances_amount, "
                     f"salary_currency, gl_account_code, site_id "
                     f"FROM employees WHERE {clause} "
                     f"ORDER BY employee_code ASC LIMIT :limit OFFSET :offset"),
                params,
            ).fetchall()
            total = u.session.execute(
                text(f"SELECT COUNT(*) FROM employees WHERE {clause}"), params
            ).scalar() or 0
            agg = u.session.execute(
                text("SELECT COUNT(*) FILTER (WHERE status = 'active'), "
                     "COALESCE(SUM(salary_amount), 0), "
                     "COALESCE(SUM(allowances_amount), 0) "
                     "FROM employees WHERE status = 'active'")
            ).first()
            advance_total = u.session.execute(
                text("SELECT COALESCE(SUM(amount), 0) FROM employee_advances "
                     "WHERE status = 'open'")
            ).scalar() or 0

        items = []
        for r in rows:
            items.append({
                "id": str(r[0]),
                "employee_code": r[1],
                "name": r[2],
                "department_code": r[3],
                "job_title": r[4],
                "hire_date": _iso(r[5]),
                "status": r[6],
                "salary_amount": float(_q2(r[7])),
                "allowances_amount": float(_q2(r[8])),
                "total_salary": float(_q2(Decimal(str(r[7] or 0)) + Decimal(str(r[8] or 0)))),
                "salary_currency": r[9],
                "gl_account_code": r[10],
                "site_id": str(r[11]) if r[11] else None,
            })

        return ApiResponse(
            success=True, message="تم جلب الموظفين بنجاح",
            data={"items": items, "total": int(total),
                  "summary": {
                      "active_count": int(agg[0] or 0),
                      "total_basic": float(_q2(agg[1])),
                      "total_allowances": float(_q2(agg[2])),
                      "open_advances": float(_q2(advance_total)),
                  }})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing employees: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/payroll/employees", response_model=ApiResponse)
async def create_employee(
    request: EmployeeRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("payroll.manage_employees"),
):
    """إضافة موظف جديد إلى بطاقات الموظفين."""
    try:
        _ensure_schema()
        code = (request.employee_code or "").strip()
        with bootstrap.uow() as u:
            if not code:
                seq = u.session.execute(
                    text("SELECT COUNT(*) FROM employees")
                ).scalar() or 0
                code = f"EMP-{int(seq) + 1:04d}"
            dup = u.session.execute(
                text("SELECT 1 FROM employees WHERE employee_code = :c"),
                {"c": code},
            ).scalar()
            if dup:
                return ApiResponse(success=False,
                                   message=f"كود الموظف {code} مسجّل مسبقاً",
                                   errors=["duplicate_code"])
            emp_id = u.session.execute(
                text("INSERT INTO employees (id, employee_code, name, "
                     "department_code, job_title, hire_date, status, "
                     "salary_amount, allowances_amount, salary_currency, "
                     "gl_account_code, site_id, created_at, updated_at, version) "
                     "VALUES (gen_random_uuid(), :code, :name, :dept, :job, "
                     "CAST(:hire AS date), :status, :salary, :allow, :cur, "
                     ":gl, CASE WHEN :site IS NULL THEN NULL "
                     "ELSE CAST(:site AS uuid) END, now(), now(), 1) RETURNING id"),
                {"code": code, "name": request.name,
                 "dept": request.department_code, "job": request.job_title,
                 "hire": request.hire_date, "status": request.status,
                 "salary": _q2(request.salary_amount),
                 "allow": _q2(request.allowances_amount),
                 "cur": request.salary_currency,
                 "gl": request.gl_account_code, "site": request.site_id},
            ).scalar()
            u.commit()

        return ApiResponse(success=True, message="تم إضافة الموظف بنجاح",
                           data={"id": str(emp_id), "employee_code": code})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error creating employee: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/payroll/employees/{employee_id}", response_model=ApiResponse)
async def update_employee(
    employee_id: str,
    request: EmployeeRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("payroll.manage_employees"),
):
    """تعديل بيانات موظف قائم."""
    try:
        _ensure_schema()
        with bootstrap.uow() as u:
            exists = u.session.execute(
                text("SELECT 1 FROM employees WHERE id = CAST(:id AS uuid)"),
                {"id": employee_id},
            ).scalar()
            if not exists:
                return ApiResponse(success=False, message="الموظف غير موجود",
                                   errors=["not_found"])
            u.session.execute(
                text("UPDATE employees SET name = :name, department_code = :dept, "
                     "job_title = :job, hire_date = CAST(:hire AS date), "
                     "status = :status, salary_amount = :salary, "
                     "allowances_amount = :allow, salary_currency = :cur, "
                     "gl_account_code = :gl, "
                     "site_id = CASE WHEN :site IS NULL THEN NULL "
                     "ELSE CAST(:site AS uuid) END, "
                     "updated_at = now(), version = version + 1 "
                     "WHERE id = CAST(:id AS uuid)"),
                {"id": employee_id, "name": request.name,
                 "dept": request.department_code, "job": request.job_title,
                 "hire": request.hire_date, "status": request.status,
                 "salary": _q2(request.salary_amount),
                 "allow": _q2(request.allowances_amount),
                 "cur": request.salary_currency,
                 "gl": request.gl_account_code, "site": request.site_id},
            )
            u.commit()

        return ApiResponse(success=True, message="تم تحديث بيانات الموظف",
                           data={"id": employee_id})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error updating employee: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# ------------------------------------------------------ السلف والمكافآت
@router.get("/api/payroll/advances", response_model=ApiResponse)
async def list_advances(
    employee_code: Optional[str] = Query(None),
    payroll_month: Optional[str] = Query(None),
    status: Optional[str] = Query(None),
    limit: int = Query(500, ge=1, le=2000),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    """جلب السلف والمكافآت والخصومات."""
    try:
        _ensure_schema()
        where: List[str] = ["1 = 1"]
        params: Dict[str, Any] = {"limit": limit, "offset": offset}
        if employee_code:
            where.append("a.employee_code = :ec")
            params["ec"] = employee_code
        if payroll_month:
            where.append("a.payroll_month = :pm")
            params["pm"] = payroll_month
        if status:
            where.append("a.status = :st")
            params["st"] = status
        clause = " AND ".join(where)

        with bootstrap.uow() as u:
            rows = u.session.execute(
                text(f"SELECT a.id, a.employee_code, e.name, a.kind, a.amount, "
                     f"a.payroll_month, a.advance_date, a.status, a.notes, "
                     f"a.created_at FROM employee_advances a "
                     f"LEFT JOIN employees e ON e.employee_code = a.employee_code "
                     f"WHERE {clause} "
                     f"ORDER BY a.payroll_month DESC, a.created_at DESC "
                     f"LIMIT :limit OFFSET :offset"),
                params,
            ).fetchall()
            total = u.session.execute(
                text(f"SELECT COUNT(*) FROM employee_advances a WHERE {clause}"),
                params,
            ).scalar() or 0
            open_sum = u.session.execute(
                text("SELECT COALESCE(SUM(amount), 0) FROM employee_advances "
                     "WHERE status = 'open'")
            ).scalar() or 0

        items = [{
            "id": str(r[0]),
            "employee_code": r[1],
            "employee_name": r[2],
            "kind": r[3],
            "kind_label": _KIND_LABELS.get(r[3], r[3]),
            "amount": float(_q2(r[4])),
            "payroll_month": r[5],
            "advance_date": _iso(r[6]),
            "status": r[7],
            "notes": r[8],
            "created_at": _iso(r[9]),
        } for r in rows]

        return ApiResponse(success=True, message="تم جلب السلف بنجاح",
                           data={"items": items, "total": int(total),
                                 "open_total": float(_q2(open_sum))})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing advances: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/payroll/advances", response_model=ApiResponse)
async def create_advance(
    request: AdvanceRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("payroll.create_advance"),
):
    """تسجيل سلفة/مكافأة/خصم لموظف. السلفة تُصرف نقداً (قيد فوري)،
    والمكافأة والخصم يُسوّيان عند اعتماد مسير الشهر."""
    try:
        _ensure_schema()
        amount = _q2(request.amount)
        with bootstrap.uow() as u:
            emp = u.session.execute(
                text("SELECT name FROM employees WHERE employee_code = :c"),
                {"c": request.employee_code},
            ).scalar()
            if not emp:
                return ApiResponse(success=False, message="الموظف غير موجود",
                                   errors=["not_found"])

            advance_id = u.session.execute(
                text("INSERT INTO employee_advances (id, company_id, "
                     "employee_code, kind, amount, payroll_month, advance_date, "
                     "status, notes, created_at, updated_at, created_by, version) "
                     "VALUES (gen_random_uuid(), 'default', :ec, :kind, :amt, "
                     ":pm, CAST(:ad AS date), 'open', :notes, now(), now(), :by, 1) "
                     "RETURNING id"),
                {"ec": request.employee_code, "kind": request.kind,
                 "amt": amount, "pm": request.payroll_month,
                 "ad": request.advance_date or date.today(),
                 "notes": request.notes, "by": current_user["username"]},
            ).scalar()

            entry_id = None
            if request.kind == "advance" and request.fund_id:
                from core.application.m3_gl import post_journal, gl_line
                account_code, currency = _fund_account(u.session, request.fund_id)
                res = post_journal(
                    u, entity_type="employee_advance",
                    entity_id=str(advance_id),
                    description=(f"سلفة للموظف {request.employee_code} "
                                 f"- {emp} عن شهر {request.payroll_month}"),
                    lines=[gl_line(_EMPLOYEE_ADVANCES, debit=float(amount),
                                   currency=currency),
                           gl_line(account_code, credit=float(amount),
                                   currency=currency)],
                    transaction_type="employee_advance",
                    reference_number=f"ADV-{request.payroll_month}",
                    commit=False,
                )
                if not getattr(res, "success", False):
                    raise ValueError(res.message or "فشل ترحيل قيد السلفة")
                entry_id = str(res.journal_entry_id)
                u.session.execute(
                    text("UPDATE employee_advances "
                         "SET journal_entry_id = CAST(:je AS uuid) "
                         "WHERE id = CAST(:id AS uuid)"),
                    {"je": entry_id, "id": str(advance_id)},
                )
            u.commit()

        return ApiResponse(
            success=True,
            message=f"تم تسجيل {_KIND_LABELS.get(request.kind, 'العملية')} بنجاح",
            data={"id": str(advance_id), "amount": float(amount),
                  "journal_entry_id": entry_id, "status": "open"})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error creating advance: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete("/api/payroll/advances/{advance_id}", response_model=ApiResponse)
async def cancel_advance(
    advance_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("payroll.create_advance"),
):
    """إلغاء سلفة/مكافأة لم تُسوَّ بعد (لا تُحذف، تُعلَّم ملغاة)."""
    try:
        _ensure_schema()
        with bootstrap.uow() as u:
            row = u.session.execute(
                text("SELECT status FROM employee_advances "
                     "WHERE id = CAST(:id AS uuid)"),
                {"id": advance_id},
            ).first()
            if row is None:
                return ApiResponse(success=False, message="السجل غير موجود",
                                   errors=["not_found"])
            if row[0] != "open":
                return ApiResponse(success=False,
                                   message="لا يمكن إلغاء سجل مُسوّى أو ملغى",
                                   errors=["invalid_status"])
            u.session.execute(
                text("UPDATE employee_advances SET status = 'cancelled', "
                     "updated_at = now() WHERE id = CAST(:id AS uuid)"),
                {"id": advance_id},
            )
            u.commit()

        return ApiResponse(success=True, message="تم إلغاء السجل",
                           data={"id": advance_id, "status": "cancelled"})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error cancelling advance: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# --------------------------------------------------------------- مسير الرواتب
@router.get("/api/payroll/runs", response_model=ApiResponse)
async def list_payruns(
    period: Optional[str] = Query(None),
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    """جلب مسيرات الرواتب."""
    try:
        _ensure_schema()
        where = "1 = 1"
        params: Dict[str, Any] = {"limit": limit, "offset": offset}
        if period:
            where = "period = :p"
            params["p"] = period
        with bootstrap.uow() as u:
            rows = u.session.execute(
                text(f"SELECT id, payrun_number, period, status, total_gross, "
                     f"total_net, total_advances, total_allowances, "
                     f"employee_count, journal_entry_id, created_at, created_by, "
                     f"approved_at, approved_by FROM payruns "
                     f"WHERE {where} ORDER BY period DESC, created_at DESC "
                     f"LIMIT :limit OFFSET :offset"),
                params,
            ).fetchall()
            total = u.session.execute(
                text(f"SELECT COUNT(*) FROM payruns WHERE {where}"), params
            ).scalar() or 0

        items = [{
            "id": str(r[0]), "payrun_number": r[1], "period": r[2],
            "status": r[3], "total_gross": float(_q2(r[4])),
            "total_net": float(_q2(r[5])), "total_advances": float(_q2(r[6])),
            "total_allowances": float(_q2(r[7])),
            "employee_count": int(r[8] or 0),
            "journal_entry_id": str(r[9]) if r[9] else None,
            "created_at": _iso(r[10]), "created_by": r[11],
            "approved_at": _iso(r[12]), "approved_by": r[13],
        } for r in rows]

        return ApiResponse(success=True, message="تم جلب مسيرات الرواتب",
                           data={"items": items, "total": int(total)})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing payruns: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/payroll/runs/{run_id}/items", response_model=ApiResponse)
async def payrun_items(
    run_id: str,
    current_user: dict = Depends(get_current_user),
):
    """جلب تفصيل بنود مسير رواتب."""
    try:
        _ensure_schema()
        with bootstrap.uow() as u:
            head = u.session.execute(
                text("SELECT payrun_number, period, status, fund_id, "
                     "journal_entry_id FROM payruns WHERE id = CAST(:id AS uuid)"),
                {"id": run_id},
            ).first()
            if head is None:
                return ApiResponse(success=False, message="المسير غير موجود",
                                   errors=["not_found"])
            rows = u.session.execute(
                text("SELECT id, employee_code, employee_name, basic_salary, "
                     "allowances_amount, bonus_amount, advances_deducted, "
                     "other_deductions, gross_pay, net_pay "
                     "FROM payroll_items WHERE payrun_id = CAST(:id AS uuid) "
                     "ORDER BY employee_code"),
                {"id": run_id},
            ).fetchall()

        items = [{
            "id": str(r[0]), "employee_code": r[1], "employee_name": r[2],
            "basic_salary": float(_q2(r[3])),
            "allowances_amount": float(_q2(r[4])),
            "bonus_amount": float(_q2(r[5])),
            "advances_deducted": float(_q2(r[6])),
            "other_deductions": float(_q2(r[7])),
            "gross_pay": float(_q2(r[8])),
            "net_pay": float(_q2(r[9])),
            "total_deductions": float(_q2(Decimal(str(r[6] or 0))
                                          + Decimal(str(r[7] or 0)))),
        } for r in rows]

        return ApiResponse(
            success=True, message="تم جلب بنود المسير",
            data={"payrun_number": head[0], "period": head[1],
                  "status": head[2],
                  "fund_id": str(head[3]) if head[3] else None,
                  "journal_entry_id": str(head[4]) if head[4] else None,
                  "items": items, "total": len(items)})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error loading payrun items: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/payroll/runs/generate", response_model=ApiResponse)
async def generate_payrun(
    request: GenerateRunRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("payroll.generate_run"),
):
    """توليد مسير رواتب شهري (مسوّدة) من بطاقات الموظفين والسلف المفتوحة."""
    try:
        _ensure_schema()
        period = request.period
        with bootstrap.uow() as u:
            existing = u.session.execute(
                text("SELECT id, status FROM payruns WHERE period = :p "
                     "ORDER BY created_at DESC LIMIT 1"),
                {"p": period},
            ).first()
            if existing is not None and existing[1] == "posted":
                return ApiResponse(
                    success=False,
                    message=f"مسير شهر {period} معتمد ومُرحّل مسبقاً",
                    errors=["already_posted"])

            emp_where = "status = 'active'"
            params: Dict[str, Any] = {}
            if request.employee_codes:
                emp_where += " AND employee_code = ANY(:codes)"
                params["codes"] = request.employee_codes
            if not request.include_zero_salary:
                emp_where += " AND salary_amount > 0"

            emps = u.session.execute(
                text(f"SELECT employee_code, name, salary_amount, "
                     f"allowances_amount, salary_currency FROM employees "
                     f"WHERE {emp_where} ORDER BY employee_code"),
                params,
            ).fetchall()
            if not emps:
                return ApiResponse(
                    success=False,
                    message="لا يوجد موظفون نشطون بأجور لتوليد المسير",
                    errors=["no_employees"])

            advances = u.session.execute(
                text("SELECT id, employee_code, kind, amount "
                     "FROM employee_advances WHERE payroll_month = :pm "
                     "AND status = 'open'"),
                {"pm": period},
            ).fetchall()
            adv_map: Dict[str, Dict[str, Decimal]] = {}
            for a in advances:
                bucket = adv_map.setdefault(a[1], {
                    "advance": Decimal("0"), "bonus": Decimal("0"),
                    "deduction": Decimal("0")})
                bucket[a[2]] += _q2(a[3])

            rows: List[Dict[str, Any]] = []
            total_basic = Decimal("0")
            total_allow = Decimal("0")
            total_bonus = Decimal("0")
            total_adv = Decimal("0")
            total_other = Decimal("0")
            total_gross = Decimal("0")
            total_net = Decimal("0")
            for e in emps:
                basic = _q2(e[2])
                allow = _q2(e[3])
                extra = adv_map.get(e[0], {})
                bonus = _q2(extra.get("bonus", 0))
                adv = _q2(extra.get("advance", 0))
                other = _q2(extra.get("deduction", 0))
                gross = _q2(basic + allow + bonus)
                deductions = _q2(adv + other)
                if deductions > gross:
                    # لا يجوز أن يتجاوز الخصم إجمالي المستحق
                    overflow = deductions - gross
                    if adv >= overflow:
                        adv = _q2(adv - overflow)
                    else:
                        other = _q2(max(Decimal("0"), gross - adv))
                    deductions = _q2(adv + other)
                net = _q2(gross - deductions)
                rows.append({
                    "employee_code": e[0], "employee_name": e[1],
                    "currency": e[4] or "USD",
                    "basic": basic, "allow": allow, "bonus": bonus,
                    "adv": adv, "other": other, "gross": gross, "net": net})
                total_basic += basic
                total_allow += allow
                total_bonus += bonus
                total_adv += adv
                total_other += other
                total_gross += gross
                total_net += net

            payrun_number = f"PR-{period}"
            clash = u.session.execute(
                text("SELECT 1 FROM payruns WHERE payrun_number = :n"),
                {"n": payrun_number},
            ).scalar()
            if clash:
                payrun_number = (f"PR-{period}-"
                                 f"{u.session.execute(text('SELECT COUNT(*) FROM payruns')).scalar()}")

            if existing is not None:
                run_id = str(existing[0])
                u.session.execute(
                    text("DELETE FROM payroll_items "
                         "WHERE payrun_id = CAST(:id AS uuid)"),
                    {"id": run_id},
                )
                u.session.execute(
                    text("UPDATE payruns SET payrun_number = :n, status = 'prepared', "
                         "total_gross = :g, total_net = :net, total_debit = :g, "
                         "total_credit = :g, total_advances = :adv, "
                         "total_allowances = :allow, employee_count = :cnt, "
                         "fund_id = CASE WHEN :fid IS NULL THEN NULL "
                         "ELSE CAST(:fid AS uuid) END WHERE id = CAST(:id AS uuid)"),
                    {"n": payrun_number, "g": total_gross, "net": total_net,
                     "adv": total_adv, "allow": _q2(total_allow + total_bonus),
                     "cnt": len(rows), "fid": request.fund_id, "id": run_id},
                )
            else:
                run_id = str(u.session.execute(
                    text("INSERT INTO payruns (id, payrun_number, period, status, "
                         "total_gross, total_net, total_debit, total_credit, "
                         "total_advances, total_allowances, employee_count, "
                         "fund_id, created_at, created_by, version) VALUES "
                         "(gen_random_uuid(), :n, :p, 'prepared', :g, :net, :g, "
                         ":g, :adv, :allow, :cnt, "
                         "CASE WHEN :fid IS NULL THEN NULL ELSE CAST(:fid AS uuid) END, "
                         "now(), :by, 1) RETURNING id"),
                    {"n": payrun_number, "p": period, "g": total_gross,
                     "net": total_net, "adv": total_adv,
                     "allow": _q2(total_allow + total_bonus),
                     "cnt": len(rows), "fid": request.fund_id,
                     "by": current_user["username"]},
                ).scalar())

            for r in rows:
                u.session.execute(
                    text("INSERT INTO payroll_items (id, payrun_id, employee_code, "
                         "component_code, amount, payable, employee_name, "
                         "basic_salary, allowances_amount, bonus_amount, "
                         "advances_deducted, other_deductions, gross_pay, net_pay, "
                         "created_at, version) VALUES "
                         "(gen_random_uuid(), CAST(:pid AS uuid), :ec, 'GROSS', "
                         ":amt, :net, :ename, :basic, :allow, :bonus, :adv, "
                         ":other, :gross, :net, now(), 1)"),
                    {"pid": run_id, "ec": r["employee_code"],
                     "amt": r["gross"], "net": r["net"],
                     "ename": r["employee_name"], "basic": r["basic"],
                     "allow": r["allow"], "bonus": r["bonus"],
                     "adv": r["adv"], "other": r["other"],
                     "gross": r["gross"]},
                )
            u.commit()

        return ApiResponse(
            success=True, message=f"تم توليد مسير {period} ({len(rows)} موظف)",
            data={"id": run_id, "payrun_number": payrun_number,
                  "period": period, "status": "prepared",
                  "employee_count": len(rows),
                  "total_gross": float(_q2(total_gross)),
                  "total_net": float(_q2(total_net)),
                  "total_advanced": float(_q2(total_adv)),
                  "total_deductions": float(_q2(total_other)),
                  "total_allowances": float(_q2(total_allow + total_bonus)),
                  "items": [{
                      "employee_code": r["employee_code"],
                      "employee_name": r["employee_name"],
                      "basic_salary": float(r["basic"]),
                      "allowances_amount": float(r["allow"]),
                      "bonus_amount": float(r["bonus"]),
                      "advances_deducted": float(r["adv"]),
                      "other_deductions": float(r["other"]),
                      "gross_pay": float(r["gross"]),
                      "net_pay": float(r["net"]),
                  } for r in rows]})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error generating payrun: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/payroll/runs/{run_id}/approve", response_model=ApiResponse)
async def approve_payrun(
    run_id: str,
    request: ApproveRunRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("payroll.approve_run"),
):
    """اعتماد المسير: تسوية السلف وترحيل قيد الرواتب المتوازن."""
    try:
        _ensure_schema()
        with bootstrap.uow() as u:
            head = u.session.execute(
                text("SELECT id, payrun_number, period, status, fund_id, "
                     "total_gross, total_net, total_advances, "
                     "journal_entry_id FROM payruns WHERE id = CAST(:id AS uuid)"),
                {"id": run_id},
            ).first()
            if head is None:
                return ApiResponse(success=False, message="المسير غير موجود",
                                   errors=["not_found"])
            if head[3] == "posted":
                return ApiResponse(success=False,
                                   message="المسير معتمد ومُرحّل مسبقاً",
                                   errors=["already_posted"])

            fund_id = request.fund_id or (str(head[4]) if head[4] else None)
            fund_account, currency = _fund_account(u.session, fund_id)

            items = u.session.execute(
                text("SELECT employee_code, basic_salary, allowances_amount, "
                     "bonus_amount, advances_deducted, other_deductions, "
                     "net_pay FROM payroll_items "
                     "WHERE payrun_id = CAST(:id AS uuid)"),
                {"id": run_id},
            ).fetchall()
            if not items:
                return ApiResponse(success=False, message="المسير بلا بنود",
                                   errors=["empty_run"])

            sum_basic = sum((_q2(i[1]) for i in items), Decimal("0"))
            sum_allow = sum((_q2(i[2]) for i in items), Decimal("0"))
            sum_bonus = sum((_q2(i[3]) for i in items), Decimal("0"))
            sum_adv = sum((_q2(i[4]) for i in items), Decimal("0"))
            sum_other = sum((_q2(i[5]) for i in items), Decimal("0"))
            sum_net = sum((_q2(i[6]) for i in items), Decimal("0"))

            debit_total = _q2(sum_basic + sum_allow + sum_bonus)
            credit_total = _q2(sum_adv + sum_other + sum_net)
            if debit_total != credit_total:
                return ApiResponse(
                    success=False,
                    message=(f"القيد غير متوازن: مدين {debit_total} / "
                             f"دائن {credit_total}"),
                    errors=["unbalanced"])

            from core.application.m3_gl import post_journal, gl_line
            lines: List[Dict[str, Any]] = []
            if sum_basic > 0:
                lines.append(gl_line(_SALARY_EXPENSE, debit=float(sum_basic),
                                     currency=currency))
            if _q2(sum_allow + sum_bonus) > 0:
                lines.append(gl_line(_ALLOWANCES_EXPENSE,
                                     debit=float(_q2(sum_allow + sum_bonus)),
                                     currency=currency))
            if sum_adv > 0:
                lines.append(gl_line(_EMPLOYEE_ADVANCES, credit=float(sum_adv),
                                     currency=currency))
            if sum_other > 0:
                lines.append(gl_line(_WITHHOLDING_PAYABLE,
                                     credit=float(sum_other),
                                     currency=currency))
            if sum_net > 0:
                lines.append(gl_line(fund_account, credit=float(sum_net),
                                     currency=currency))

            res = post_journal(
                u, entity_type="payrun", entity_id=head[1],
                description=(f"مرتبات شهر {head[2]} - {len(items)} موظف "
                             f"(صافي مدفوع {sum_net})"),
                lines=lines, transaction_type="payroll_posting",
                reference_number=head[1], posted_by=current_user["username"],
                commit=False,
            )
            if not getattr(res, "success", False):
                raise ValueError(res.message or "فشل ترحيل قيد الرواتب")
            entry_id = str(res.journal_entry_id)

            u.session.execute(
                text("UPDATE employee_advances SET status = 'settled', "
                     "payrun_id = CAST(:pid AS uuid), updated_at = now() "
                     "WHERE payroll_month = :pm AND status = 'open'"),
                {"pid": run_id, "pm": head[2]},
            )
            u.session.execute(
                text("UPDATE payruns SET status = 'posted', "
                     "journal_entry_id = CAST(:je AS uuid), "
                     "fund_id = CAST(:fid AS uuid), "
                     "journal_entry_ids = CAST(:jes AS jsonb), "
                     "approved_at = now(), approved_by = :by, "
                     "total_gross = :g, total_net = :net, total_debit = :g, "
                     "total_credit = :cr, total_advances = :adv, "
                     "employee_count = :cnt WHERE id = CAST(:id AS uuid)"),
                {"je": entry_id, "fid": fund_id,
                 "jes": f'["{entry_id}"]', "by": current_user["username"],
                 "g": debit_total, "net": sum_net, "cr": credit_total,
                 "adv": sum_adv, "cnt": len(items), "id": run_id},
            )
            u.commit()

        return ApiResponse(
            success=True, message="تم اعتماد المسير وترحيل قيد الرواتب",
            data={"id": run_id, "status": "posted",
                  "journal_entry_id": entry_id,
                  "fund_account_code": fund_account,
                  "employee_count": len(items),
                  "total_debit": float(debit_total),
                  "total_credit": float(credit_total),
                  "total_net_paid": float(sum_net),
                  "total_advances_settled": float(sum_adv)})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error approving payrun: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])
