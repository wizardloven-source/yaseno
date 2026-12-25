# api_routers/cheques.py
"""YAseen ERP - إدارة الشيكات والأوراق التجارية (M5.00).

واجهة HTTP كاملة لإدارة الشيكات الواردة من العملاء والصادرة للموردين
مع دورة حياة محاسبية كاملة:

* الشيك الوارد:                    Dr 1330 أوراق قبض        / Cr 1300 ذمم العملاء
* تحصيل الشيك الوارد:              Dr صندوق/بنك fund        / Cr 1330 أوراق قبض
* ارتداد الشيك الوارد:             Dr 1300 ذمم العملاء       / Cr 1330 أوراق قبض
* الشيك الصادر:                    Dr 2100 ذمم الموردين      / Cr 2130 أوراق دفع
* صرف الشيك الصادر (تحصيل المورد): Dr 2130 أوراق دفع         / Cr صندوق/بنك fund
* ارتداد الشيك الصادر:             Dr 2130 أوراق دفع         / Cr 2100 ذمم الموردين

كل عملية تُنشئ قيداً محاسبياً متوازناً عبر ``m3_gl.post_journal``.
"""
from decimal import Decimal
from datetime import date
from typing import Any, Dict, List, Optional
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field
from sqlalchemy import text

from api_routers.shared import bootstrap, logger, ApiResponse, get_current_user
from api_routers.shared.auth_deps import require_permission
from core.application.security.authorization import PermissionDeniedError

router = APIRouter(prefix="", tags=["cheques"])

# الحسابات المحاسبية المستخدمة في دورة حياة الشيك
_CHEQUES_RECEIVABLE = "1330"   # أوراق قبض - حافظة الشيكات
_CHEQUES_PAYABLE = "2130"      # أوراق دفع - برسم الدفع
_ACCOUNTS_RECEIVABLE = "1300"  # الذمم المدينة (العملاء)
_ACCOUNTS_PAYABLE = "2100"     # الذمم الدائنة (الموردون)

_STATUS_LABELS = {
    "in_portfolio": "في الحافظة",
    "under_collection": "تحت التحصيل",
    "collected": "محصّل",
    "bounced": "مرتجع",
    "cancelled": "ملغى",
}
_TYPE_LABELS = {"incoming": "شيك وارد", "outgoing": "شيك صادر"}


# --------------------------------------------------------------- نماذج الطلب
class CreateChequeRequest(BaseModel):
    cheque_number: str = Field(min_length=1, max_length=60)
    cheque_type: str = Field(default="incoming", pattern="^(incoming|outgoing)$")
    bank_name: str = Field(default="", max_length=200)
    branch_name: Optional[str] = None
    drawer_name: Optional[str] = None
    amount: Decimal = Field(gt=0)
    currency_code: str = Field(default="USD", min_length=3, max_length=3)
    issue_date: date
    due_date: date
    party_type: str = Field(default="customer", pattern="^(customer|supplier)$")
    party_id: Optional[str] = None
    party_name: Optional[str] = None
    fund_id: Optional[str] = None
    notes: Optional[str] = None


class DepositChequeRequest(BaseModel):
    fund_id: Optional[str] = None
    deposit_date: Optional[date] = None


class CollectChequeRequest(BaseModel):
    fund_id: Optional[str] = None
    collection_date: Optional[date] = None


class BounceChequeRequest(BaseModel):
    reason: Optional[str] = None
    bounce_date: Optional[date] = None


# ------------------------------------------------------------------ مساعدات
def _ensure_schema() -> None:
    from core.infrastructure.db.migrations.m500_cheques import ensure_cheques_schema
    with bootstrap.uow() as u:
        ensure_cheques_schema(u.session)
        u.commit()


def _row_to_dict(row: Any) -> Dict[str, Any]:
    """تحويل صف الشيك إلى قاموس JSON متوافق مع الواجهة."""
    d = dict(row._mapping)
    for key in ("id", "party_id", "fund_id", "journal_entry_id",
                "collected_entry_id", "bounce_entry_id"):
        if d.get(key) is not None:
            d[key] = str(d[key])
    for key in ("amount",):
        if d.get(key) is not None:
            d[key] = float(d[key])
    for key in ("issue_date", "due_date"):
        if d.get(key) is not None:
            d[key] = d[key].isoformat()
    for key in ("created_at", "updated_at"):
        if d.get(key) is not None:
            d[key] = d[key].isoformat()
    d["status_label"] = _STATUS_LABELS.get(d.get("status") or "", d.get("status"))
    d["type_label"] = _TYPE_LABELS.get(d.get("cheque_type") or "", d.get("cheque_type"))
    return d


def _fetch_cheque(session: Any, cheque_id: str) -> Optional[Any]:
    return session.execute(
        text("SELECT * FROM cheques WHERE id = CAST(:id AS uuid)"),
        {"id": cheque_id},
    ).first()


_DEFAULT_CASH_ACCOUNT = "1010"   # الصندوق
_LIQUID_ACCOUNTS = ("1010", "1020", "1100", "1200", "1210", "1220")


def _fund_account_code(session: Any, fund_id: Optional[str]) -> str:
    """إرجاع الحساب المحاسبي السائل للصندوق/البنك المختار.

    بعض الصناديق تحمل في ``account_code`` معرّفاً داخلياً لحساب فواتير لا
    يصلح طرفاً نقدياً في قيد التحصيل، لذا نقبل فقط حسابات الصندوق/البنك
    ونرجع إلى 1010 عند عدم المطابقة حتى لا يفشل ترحيل القيد.
    """
    if fund_id:
        row = session.execute(
            text("SELECT account_code FROM funds WHERE id = CAST(:id AS uuid)"),
            {"id": fund_id},
        ).first()
        code = str(row[0]) if row and row[0] else None
        if code and code in _LIQUID_ACCOUNTS:
            exists = session.execute(
                text("SELECT 1 FROM accounts WHERE code = :c AND is_active = true"),
                {"c": code},
            ).scalar()
            if exists:
                return code
    return _DEFAULT_CASH_ACCOUNT


def _party_label(session: Any, party_type: str, party_id: Optional[str],
                 fallback: Optional[str]) -> str:
    if not party_id:
        return fallback or "-"
    table = "customers" if party_type == "customer" else "suppliers"
    name = session.execute(
        text(f"SELECT name FROM {table} WHERE id = CAST(:id AS uuid)"),
        {"id": party_id},
    ).scalar()
    return str(name or fallback or "-")


def _post(session: Any, uow: Any, entity_id: str, description: str,
          lines: List[Dict[str, Any]], reference: str,
          transaction_type: str, entry_date: Optional[Any] = None) -> str:
    """ترحيل قيد محاسبي متوازن وإرجاع معرّفه."""
    from datetime import date as _date, datetime as _dt
    from core.application.m3_gl import post_journal

    if entry_date is None:
        entry_date = _date.today()
    # مُحرك الترحيل يتوقع datetime لا date
    if isinstance(entry_date, _date) and not isinstance(entry_date, _dt):
        entry_date = _dt(entry_date.year, entry_date.month, entry_date.day,
                         12, 0, 0)

    res = post_journal(
        uow, entity_type="cheque", entity_id=entity_id,
        description=description, lines=lines,
        transaction_type=transaction_type, reference_number=reference,
        date=entry_date, commit=False,
    )
    if not getattr(res, "success", False):
        raise ValueError(res.message or "فشل ترحيل القيد المحاسبي")
    return str(res.journal_entry_id)


# ------------------------------------------------------------------- المسارات
@router.get("/api/cheques", response_model=ApiResponse)
async def list_cheques(
    status: Optional[str] = Query(None),
    cheque_type: Optional[str] = Query(None),
    party_type: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    due_within_days: Optional[int] = Query(None, ge=0, le=365),
    limit: int = Query(200, ge=1, le=1000),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    """جلب قائمة الشيكات مع الفلاتر وملخّص إحصائي."""
    try:
        _ensure_schema()
        where: List[str] = ["1 = 1"]
        params: Dict[str, Any] = {"limit": limit, "offset": offset}
        if status:
            where.append("status = :status")
            params["status"] = status
        if cheque_type:
            where.append("cheque_type = :cheque_type")
            params["cheque_type"] = cheque_type
        if party_type:
            where.append("party_type = :party_type")
            params["party_type"] = party_type
        if search:
            where.append("(cheque_number ILIKE :q OR bank_name ILIKE :q "
                         "OR COALESCE(drawer_name, '') ILIKE :q "
                         "OR COALESCE(party_name, '') ILIKE :q)")
            params["q"] = f"%{search}%"
        if due_within_days is not None:
            where.append("due_date <= (CURRENT_DATE + CAST(:days AS integer)) "
                         "AND status IN ('in_portfolio', 'under_collection')")
            params["days"] = due_within_days

        clause = " AND ".join(where)
        with bootstrap.uow() as u:
            rows = u.session.execute(
                text(f"SELECT * FROM cheques WHERE {clause} "
                     f"ORDER BY due_date ASC, created_at DESC "
                     f"LIMIT :limit OFFSET :offset"),
                params,
            ).fetchall()
            total = u.session.execute(
                text(f"SELECT COUNT(*) FROM cheques WHERE {clause}"), params
            ).scalar() or 0
            totals = u.session.execute(
                text("SELECT status, COUNT(*) AS cnt, COALESCE(SUM(amount), 0) AS amt "
                     "FROM cheques GROUP BY status")
            ).fetchall()
            type_totals = u.session.execute(
                text("SELECT cheque_type, COUNT(*) AS cnt, "
                     "COALESCE(SUM(amount), 0) AS amt "
                     "FROM cheques GROUP BY cheque_type")
            ).fetchall()

        items = [_row_to_dict(r) for r in rows]
        summary: Dict[str, Any] = {
            "count": int(total),
            "by_status": {r[0]: {"count": int(r[1]), "amount": float(r[2])}
                          for r in totals},
            "by_type": {r[0]: {"count": int(r[1]), "amount": float(r[2])}
                        for r in type_totals},
        }
        summary["total_under_collection"] = summary["by_status"].get(
            "under_collection", {}).get("amount", 0.0)
        summary["total_in_portfolio"] = summary["by_status"].get(
            "in_portfolio", {}).get("amount", 0.0)
        summary["total_bounced"] = summary["by_status"].get(
            "bounced", {}).get("amount", 0.0)
        summary["total_collected"] = summary["by_status"].get(
            "collected", {}).get("amount", 0.0)

        return ApiResponse(success=True, message="تم جلب الشيكات بنجاح",
                           data={"items": items, "total": int(total),
                                 "summary": summary})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing cheques: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/cheques/{cheque_id}", response_model=ApiResponse)
async def get_cheque(
    cheque_id: str,
    current_user: dict = Depends(get_current_user),
):
    """جلب تفاصيل شيك واحد."""
    try:
        _ensure_schema()
        with bootstrap.uow() as u:
            row = _fetch_cheque(u.session, cheque_id)
        if row is None:
            return ApiResponse(success=False, message="الشيك غير موجود",
                               errors=["not_found"])
        return ApiResponse(success=True, message="تم جلب الشيك بنجاح",
                           data=_row_to_dict(row))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error getting cheque: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/cheques", response_model=ApiResponse)
async def create_cheque(
    request: CreateChequeRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("cheques.create_cheque"),
):
    """تسجيل شيك جديد وتوليد قيده المحاسبي."""
    try:
        _ensure_schema()
        if request.due_date < request.issue_date:
            return ApiResponse(success=False,
                               message="تاريخ الاستحقاق يجب أن يكون بعد تاريخ الإصدار",
                               errors=["invalid_dates"])
        if request.cheque_type == "incoming" and request.party_type != "customer":
            return ApiResponse(success=False,
                               message="الشيك الوارد يجب أن يكون من عميل",
                               errors=["invalid_party"])
        if request.cheque_type == "outgoing" and request.party_type != "supplier":
            return ApiResponse(success=False,
                               message="الشيك الصادر يجب أن يكون لمورّد",
                               errors=["invalid_party"])

        amount = Decimal(str(request.amount)).quantize(Decimal("0.01"))
        cheque_id = None
        with bootstrap.uow() as u:
            dup = u.session.execute(
                text("SELECT 1 FROM cheques WHERE company_id = 'default' "
                     "AND cheque_number = :n"),
                {"n": request.cheque_number},
            ).scalar()
            if dup:
                raise ValueError(
                    f"رقم الشيك {request.cheque_number} مسجّل مسبقاً")

            party_name = _party_label(u.session, request.party_type,
                                      request.party_id, request.party_name)

            if request.cheque_type == "incoming":
                description = (f"استلام شيك وارد رقم {request.cheque_number} "
                               f"من {party_name}")
                lines = [
                    {"account_code": _CHEQUES_RECEIVABLE,
                     "debit": float(amount), "credit": 0.0,
                     "currency": request.currency_code},
                    {"account_code": _ACCOUNTS_RECEIVABLE,
                     "debit": 0.0, "credit": float(amount),
                     "currency": request.currency_code},
                ]
                transaction_type = "cheque_received"
            else:
                description = (f"إصدار شيك صادر رقم {request.cheque_number} "
                               f"لصالح {party_name}")
                lines = [
                    {"account_code": _ACCOUNTS_PAYABLE,
                     "debit": float(amount), "credit": 0.0,
                     "currency": request.currency_code},
                    {"account_code": _CHEQUES_PAYABLE,
                     "debit": 0.0, "credit": float(amount),
                     "currency": request.currency_code},
                ]
                transaction_type = "cheque_issued"

            cheque_id = str(u.session.execute(
                text("INSERT INTO cheques (id, company_id, cheque_number, "
                     "cheque_type, bank_name, branch_name, drawer_name, amount, "
                     "currency_code, issue_date, due_date, party_type, party_id, "
                     "party_name, fund_id, status, created_at, updated_at, "
                     "created_by, version) VALUES "
                     "(gen_random_uuid(), 'default', :num, :ctype, :bank, :branch, "
                     ":drawer, :amount, :cur, CAST(:issue AS date), "
                     "CAST(:due AS date), :ptype, "
                     "CASE WHEN :pid IS NULL THEN NULL ELSE CAST(:pid AS uuid) END, "
                     ":pname, "
                     "CASE WHEN :fid IS NULL THEN NULL ELSE CAST(:fid AS uuid) END, "
                     "'in_portfolio', now(), now(), :by, 1) RETURNING id"),
                {"num": request.cheque_number, "ctype": request.cheque_type,
                 "bank": request.bank_name, "branch": request.branch_name,
                 "drawer": request.drawer_name, "amount": amount,
                 "cur": request.currency_code, "issue": request.issue_date,
                 "due": request.due_date, "ptype": request.party_type,
                 "pid": request.party_id, "pname": party_name,
                 "fid": request.fund_id, "by": current_user["username"]},
            ).scalar())

            entry_id = _post(u, u, cheque_id, description, lines,
                             request.cheque_number, transaction_type)
            u.session.execute(
                text("UPDATE cheques SET journal_entry_id = CAST(:je AS uuid) "
                     "WHERE id = CAST(:id AS uuid)"),
                {"je": entry_id, "id": cheque_id},
            )
            u.commit()

        return ApiResponse(success=True, message="تم تسجيل الشيك بنجاح",
                           data={"id": cheque_id, "journal_entry_id": entry_id,
                                 "amount": float(amount),
                                 "status": "in_portfolio"})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error creating cheque: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/cheques/{cheque_id}/deposit", response_model=ApiResponse)
async def deposit_cheque(
    cheque_id: str,
    request: DepositChequeRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("cheques.deposit_cheque"),
):
    """إيداع الشيك للتحصيل في البنك (تغيير حالة دون قيد محاسبي)."""
    try:
        _ensure_schema()
        with bootstrap.uow() as u:
            row = _fetch_cheque(u.session, cheque_id)
            if row is None:
                return ApiResponse(success=False, message="الشيك غير موجود",
                                   errors=["not_found"])
            if row.status not in ("in_portfolio",):
                return ApiResponse(
                    success=False,
                    message=f"لا يمكن إيداع شيك حالته «{_STATUS_LABELS.get(row.status, row.status)}»",
                    errors=["invalid_status"])

            fund_id = request.fund_id or (str(row.fund_id) if row.fund_id else None)
            u.session.execute(
                text("UPDATE cheques SET status = 'under_collection', "
                     "fund_id = CASE WHEN :fid IS NULL THEN fund_id "
                     "ELSE CAST(:fid AS uuid) END, "
                     "updated_at = now(), updated_by = :by, version = version + 1 "
                     "WHERE id = CAST(:id AS uuid)"),
                {"fid": fund_id, "by": current_user["username"], "id": cheque_id},
            )
            u.commit()

        return ApiResponse(success=True, message="تم إيداع الشيك للتحصيل",
                           data={"id": cheque_id, "status": "under_collection"})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error depositing cheque: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/cheques/{cheque_id}/collect", response_model=ApiResponse)
async def collect_cheque(
    cheque_id: str,
    request: CollectChequeRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("cheques.collect_cheque"),
):
    """تأكيد تحصيل الشيك وترحيل قيد الإيداع في البنك."""
    try:
        _ensure_schema()
        with bootstrap.uow() as u:
            row = _fetch_cheque(u.session, cheque_id)
            if row is None:
                return ApiResponse(success=False, message="الشيك غير موجود",
                                   errors=["not_found"])
            if row.status not in ("in_portfolio", "under_collection"):
                return ApiResponse(
                    success=False,
                    message=f"لا يمكن تحصيل شيك حالته «{_STATUS_LABELS.get(row.status, row.status)}»",
                    errors=["invalid_status"])

            fund_id = request.fund_id or (str(row.fund_id) if row.fund_id else None)
            fund_account = _fund_account_code(u.session, fund_id)
            amount = Decimal(str(row.amount)).quantize(Decimal("0.01"))
            currency = row.currency_code or "USD"
            number = row.cheque_number

            if row.cheque_type == "incoming":
                description = f"تحصيل الشيك الوارد رقم {number}"
                lines = [
                    {"account_code": fund_account, "debit": float(amount),
                     "credit": 0.0, "currency": currency},
                    {"account_code": _CHEQUES_RECEIVABLE, "debit": 0.0,
                     "credit": float(amount), "currency": currency},
                ]
                transaction_type = "cheque_collected"
            else:
                description = f"صرف الشيك الصادر رقم {number}"
                lines = [
                    {"account_code": _CHEQUES_PAYABLE, "debit": float(amount),
                     "credit": 0.0, "currency": currency},
                    {"account_code": fund_account, "debit": 0.0,
                     "credit": float(amount), "currency": currency},
                ]
                transaction_type = "cheque_paid"

            entry_id = _post(u, u, cheque_id, description, lines, number,
                             transaction_type)
            u.session.execute(
                text("UPDATE cheques SET status = 'collected', "
                     "fund_id = CAST(:fid AS uuid), "
                     "collected_entry_id = CAST(:je AS uuid), "
                     "updated_at = now(), updated_by = :by, version = version + 1 "
                     "WHERE id = CAST(:id AS uuid)"),
                {"fid": fund_id, "je": entry_id, "by": current_user["username"],
                 "id": cheque_id},
            )
            u.commit()

        return ApiResponse(success=True, message="تم تحصيل الشيك وترحيل القيد",
                           data={"id": cheque_id, "status": "collected",
                                 "journal_entry_id": entry_id,
                                 "fund_account_code": fund_account})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error collecting cheque: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/cheques/{cheque_id}/bounce", response_model=ApiResponse)
async def bounce_cheque(
    cheque_id: str,
    request: BounceChequeRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("cheques.bounce_cheque"),
):
    """تسجيل ارتداد الشيك وعكس أثره على ذمة الطرف."""
    try:
        _ensure_schema()
        with bootstrap.uow() as u:
            row = _fetch_cheque(u.session, cheque_id)
            if row is None:
                return ApiResponse(success=False, message="الشيك غير موجود",
                                   errors=["not_found"])
            if row.status not in ("in_portfolio", "under_collection"):
                return ApiResponse(
                    success=False,
                    message=f"لا يمكن ارتداد شيك حالته «{_STATUS_LABELS.get(row.status, row.status)}»",
                    errors=["invalid_status"])

            amount = Decimal(str(row.amount)).quantize(Decimal("0.01"))
            currency = row.currency_code or "USD"
            number = row.cheque_number
            reason = (request.reason or "").strip()

            if row.cheque_type == "incoming":
                description = f"ارتداد الشيك الوارد رقم {number}"
                if reason:
                    description += f" - {reason}"
                lines = [
                    {"account_code": _ACCOUNTS_RECEIVABLE, "debit": float(amount),
                     "credit": 0.0, "currency": currency},
                    {"account_code": _CHEQUES_RECEIVABLE, "debit": 0.0,
                     "credit": float(amount), "currency": currency},
                ]
                transaction_type = "cheque_bounced"
            else:
                description = f"ارتداد الشيك الصادر رقم {number}"
                if reason:
                    description += f" - {reason}"
                lines = [
                    {"account_code": _CHEQUES_PAYABLE, "debit": float(amount),
                     "credit": 0.0, "currency": currency},
                    {"account_code": _ACCOUNTS_PAYABLE, "debit": 0.0,
                     "credit": float(amount), "currency": currency},
                ]
                transaction_type = "cheque_bounced_payable"

            entry_id = _post(u, u, cheque_id, description, lines, number,
                             transaction_type)
            notes = row.notes or ""
            u.session.execute(
                text("UPDATE cheques SET status = 'bounced', "
                     "bounce_entry_id = CAST(:je AS uuid), notes = :notes, "
                     "updated_at = now(), updated_by = :by, version = version + 1 "
                     "WHERE id = CAST(:id AS uuid)"),
                {"je": entry_id, "by": current_user["username"],
                 "notes": (notes + f" | ارتداد: {reason}" if reason else notes),
                 "id": cheque_id},
            )
            u.commit()

        return ApiResponse(success=True, message="تم تسجيل ارتداد الشيك",
                           data={"id": cheque_id, "status": "bounced",
                                 "journal_entry_id": entry_id})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error bouncing cheque: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/cheques/alerts/due-soon", response_model=ApiResponse)
async def due_soon_alerts(
    days: int = Query(7, ge=1, le=90),
    current_user: dict = Depends(get_current_user),
):
    """تنبيه الشيكات القريبة من الاستحقاق."""
    try:
        _ensure_schema()
        with bootstrap.uow() as u:
            rows = u.session.execute(
                text("SELECT * FROM cheques "
                     "WHERE status IN ('in_portfolio', 'under_collection') "
                     "AND due_date BETWEEN CURRENT_DATE "
                     "AND (CURRENT_DATE + CAST(:d AS integer)) "
                     "ORDER BY due_date ASC"),
                {"d": days},
            ).fetchall()
            overdue = u.session.execute(
                text("SELECT * FROM cheques "
                     "WHERE status IN ('in_portfolio', 'under_collection') "
                     "AND due_date < CURRENT_DATE ORDER BY due_date ASC")
            ).fetchall()

        items = [_row_to_dict(r) for r in rows]
        return ApiResponse(
            success=True, message="تم جلب تنبيهات الشيكات",
            data={"days": days,
                  "due_soon": items,
                  "due_soon_count": len(items),
                  "due_soon_amount": sum(i["amount"] for i in items),
                  "overdue": [_row_to_dict(r) for r in overdue],
                  "overdue_count": len(overdue)})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error loading cheque alerts: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])
