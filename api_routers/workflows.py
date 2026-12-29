from decimal import Decimal
from datetime import datetime, date
from typing import List, Optional, Dict, Any

from fastapi import APIRouter, Depends, Query
from pydantic import BaseModel

from api_routers.shared import bootstrap, logger, ApiResponse, get_current_user
from api_routers.shared.auth_deps import require_permission

from fastapi import HTTPException
from core.application.security.authorization import PermissionDeniedError

router = APIRouter(prefix="", tags=["workflows"])

# P4: بنية جدول الأصول الثابتة تُنشأ في الإقلاع عبر
# startup.ensure_fixed_assets_extension. استدعاؤها داخل جسم كل طلب كان ينفّذ
# DDL (ALTER TABLE/UPDATE) على كل استعلام، وDDL يأخذ قفلاً على كتالوج
# PostgreSQL فيُسلسل الطلبات المتزامنة على قفل واحد. الراية التالية تجعل
# الاستدعاء شبكة أمان لمرة واحدة فقط لكل عملية.
_FIXED_ASSETS_SCHEMA_VERIFIED = False


# =============================================================================
# FIXED ASSETS ENDPOINTS - نقاط نهاية الأصول الثابتة
# =============================================================================


class CreateFixedAssetRequest(BaseModel):
    code: str
    name: str
    acquisition_cost: Decimal
    acquisition_date: date
    asset_type: str = "other"
    useful_life_years: int = 5
    salvage_value: Decimal = Decimal('0')
    depreciation_method: str = "straight_line"
    currency: str = "USD"
    category: Optional[str] = None
    location: Optional[str] = None
    responsible_person: Optional[str] = None
    supplier_id: Optional[str] = None
    supplier_name: Optional[str] = None
    serial_number: Optional[str] = None
    barcode: Optional[str] = None
    notes: Optional[str] = None


class PostDepreciationRequest(BaseModel):
    period: int


class DisposeFixedAssetRequest(BaseModel):
    disposal_date: date
    disposal_method: str = "sale"
    sale_amount: Optional[Decimal] = None
    scrap_value: Optional[Decimal] = None
    reason: Optional[str] = None
    reference_type: Optional[str] = None
    reference_id: Optional[str] = None


class RunMonthlyDepreciationRequest(BaseModel):
    as_of_date: Optional[date] = None


def _truncate_error(message: Optional[str]) -> str:
    """تقصير رسالة الخطأ لعرضها في تقرير التخطي."""
    text_ = str(message or "فشل الترحيل")
    return text_[:180]


def _ensure_fixed_assets_schema(session) -> None:
    """
    شبكة أمان: تمديد جدول الأصول الثابتة يُطبَّق في الإقلاع.

    تُستدعى هنا مرة واحدة فقط لكل عملية (راية على مستوى الوحدة) لأن تنفيذ
    DDL داخل جسم الطلب يُسلسل الطلبات المتزامنة على قفل الكتالوج، وقد
    يُسقط إنشاء الجدول مع تراجع المعاملة عند فشل لاحق في نفس الطلب.
    """
    global _FIXED_ASSETS_SCHEMA_VERIFIED
    if _FIXED_ASSETS_SCHEMA_VERIFIED:
        return
    from core.infrastructure.db.migrations.m501_fixed_assets_extension import (
        ensure_fixed_assets_extension as _ext,
    )
    _ext(session)
    _FIXED_ASSETS_SCHEMA_VERIFIED = True


@router.post("/api/assets", response_model=ApiResponse)
async def create_fixed_asset(
    request: CreateFixedAssetRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("assets.create_asset"),
):
    try:
        from core.application.fixed_assets.commands import CreateFixedAssetCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = CreateFixedAssetCommand(
            code=request.code,
            name=request.name,
            acquisition_cost=request.acquisition_cost,
            acquisition_date=request.acquisition_date,
            asset_type=request.asset_type,
            useful_life_years=request.useful_life_years,
            salvage_value=request.salvage_value,
            depreciation_method=request.depreciation_method,
            currency=request.currency,
            category=request.category,
            location=request.location,
            responsible_person=request.responsible_person,
            supplier_id=request.supplier_id,
            supplier_name=request.supplier_name,
            serial_number=request.serial_number,
            barcode=request.barcode,
            notes=request.notes,
            created_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إنشاء الأصل الثابت بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error creating fixed asset: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/assets", response_model=ApiResponse)
async def list_fixed_assets(
    asset_type: Optional[str] = Query(None),
    status: Optional[str] = Query(None),
    include_inactive: bool = Query(False),
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.fixed_assets.queries import ListFixedAssetsQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        data = query_bus.dispatch(ListFixedAssetsQuery(
            asset_type=asset_type, status=status,
            include_inactive=include_inactive, limit=limit, offset=offset))
        return ApiResponse(success=True, message="تم جلب الأصول الثابتة بنجاح", data=jsonable_encoder(data))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing fixed assets: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/assets/depreciation-preview", response_model=ApiResponse)
async def depreciation_preview(
    period: Optional[str] = Query(None, description="الشهر بصيغة YYYY-MM، افتراضياً الشهر الحالي"),
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("assets.run_depreciation"),
):
    """
    معاينة الإهلاك الآلي للفترة قبل الترحيل.

    يُحسب لكل أصل نشط:
        الإهلاك الشهري = (تكلفة الشراء - القيمة التخريدية) / العمر الإنتاجي بالأشهر
    بشرط ألا يتجاوز المتبقي من صافي القيمة الدفترية، وألا يكون الأصل قد أُهلك
    عن نفس الفترة مسبقاً. لا يُرحّل هذا المسار أي قيد محاسبي.
    """
    try:
        from datetime import date as _date
        from decimal import Decimal as _Dec
        from sqlalchemy import text as _text

        if period:
            try:
                year_str, month_str = period.split("-")
                p_year, p_month = int(year_str), int(month_str)
                if not (1 <= p_month <= 12):
                    raise ValueError
            except (ValueError, AttributeError):
                return ApiResponse(success=False,
                                   message="صيغة الشهر غير صحيحة، استخدم YYYY-MM",
                                   errors=["invalid_period"])
        else:
            today = _date.today()
            p_year, p_month = today.year, today.month

        with bootstrap.uow() as u:
            _ensure_fixed_assets_schema(u.session)
            rows = u.session.execute(
                _text(
                    "SELECT id, code, name, asset_type, status, acquisition_date, "
                    "       acquisition_cost, salvage_value, useful_life_months, "
                    "       accumulated_depreciation, last_depreciation_date, "
                    "       asset_account_code, depreciation_expense_account_code, "
                    "       accumulated_depreciation_account_code "
                    "FROM fixed_assets "
                    "WHERE status IN ('active', 'depreciating') "
                    "ORDER BY code"
                )
            ).fetchall()

        items = []
        skipped = []
        total = _Dec("0")
        for r in rows:
            cost = _Dec(str(r[6] or 0))
            salvage = _Dec(str(r[7] or 0))
            months = int(r[8] or 0)
            accum = _Dec(str(r[9] or 0))
            last_dep = r[10]
            base = {
                "asset_id": str(r[0]), "asset_code": r[1], "name": r[2],
                "asset_type": r[3], "status": r[4],
                "acquisition_date": r[5].isoformat() if r[5] else None,
                "acquisition_cost": float(cost),
                "salvage_value": float(salvage),
                "accumulated_depreciation": float(accum),
            }
            if months <= 0:
                skipped.append({**base, "reason": "العمر الإنتاجي غير محدد"})
                continue
            monthly = ((cost - salvage) / _Dec(months)).quantize(_Dec("0.01"))
            remaining = (cost - salvage - accum).quantize(_Dec("0.01"))
            if remaining <= _Dec("0"):
                skipped.append({**base, "reason": "الأصل مُهلك بالكامل"})
                continue
            amount = min(monthly, remaining)
            if amount <= _Dec("0"):
                skipped.append({**base, "reason": "لا يوجد مبلغ قابل للإهلاك"})
                continue
            # لا تُهلك نفس الفترة مرتين
            if last_dep is not None and (last_dep.year, last_dep.month) >= (p_year, p_month):
                skipped.append({**base, "reason": "أُهلك عن هذه الفترة مسبقاً"})
                continue
            total += amount
            items.append({
                **base,
                "useful_life_months": months,
                "monthly_depreciation": float(monthly),
                "depreciation_amount": float(amount),
                "net_book_value_before": float((cost - accum).quantize(_Dec("0.01"))),
                "net_book_value_after": float(
                    (cost - accum - amount).quantize(_Dec("0.01"))),
                "depreciation_expense_account": r[12] or "5140",
                "accumulated_depreciation_account": r[13] or "1510",
            })

        return ApiResponse(
            success=True, message="تم احتساب معاينة الإهلاك",
            data={"period": f"{p_year:04d}-{p_month:02d}",
                  "items": items,
                  "skipped": skipped,
                  "asset_count": len(items),
                  "skipped_count": len(skipped),
                  "total_depreciation": float(total.quantize(_Dec("0.01"))),
                  "journal_preview": {
                      "debit_account": "5140",
                      "debit_account_name": "إهلاك الأصول الثابتة",
                      "credit_account": "1510",
                      "credit_account_name": "مجمع إهلاك الأصول",
                      "amount": float(total.quantize(_Dec("0.01"))),
                  }})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error previewing depreciation: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/assets/{asset_id}", response_model=ApiResponse)
async def get_fixed_asset(
    asset_id: str,
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.fixed_assets.queries import GetFixedAssetQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        data = query_bus.dispatch(GetFixedAssetQuery(asset_id=asset_id))
        if data is None:
            return ApiResponse(success=False, message="الأصل الثابت غير موجود", errors=["not_found"])
        return ApiResponse(success=True, message="تم جلب الأصل الثابت بنجاح", data=jsonable_encoder(data))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error getting fixed asset: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/assets/run-depreciation", response_model=ApiResponse)
async def run_monthly_depreciation(
    request: RunMonthlyDepreciationRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("assets.run_depreciation"),
):
    """
    احتساب وترحيل إهلاك الفترة لجميع الأصول النشطة.

    لكل أصل: الإهلاك الشهري = (تكلفة الشراء - القيمة التخريدية) / العمر بالأشهر،
    بشرط ألا يتجاوز المتبقي من صافي القيمة الدفترية، وألا يُهلك نفس الفترة مرتين.
    القيد: **مدين** مصروف الإهلاك (5140) ← **دائن** مجمع الإهلاك (1510).
    """
    try:
        from datetime import date as _date
        from decimal import Decimal as _Dec
        from sqlalchemy import text as _text
        from core.application.m3_gl import post_journal, gl_line

        as_of = request.as_of_date or _date.today()
        p_year, p_month = as_of.year, as_of.month

        posted_assets = []
        skipped = []
        total = _Dec("0")

        with bootstrap.uow() as u:
            _ensure_fixed_assets_schema(u.session)
            rows = u.session.execute(
                _text(
                    "SELECT id, code, name, acquisition_cost, salvage_value, "
                    "       useful_life_months, accumulated_depreciation, "
                    "       last_depreciation_date, "
                    "       depreciation_expense_account_code, "
                    "       accumulated_depreciation_account_code "
                    "FROM fixed_assets "
                    "WHERE status IN ('active', 'depreciating') "
                    "ORDER BY code"
                )
            ).fetchall()

            for r in rows:
                asset_id = str(r[0])
                cost = _Dec(str(r[3] or 0))
                salvage = _Dec(str(r[4] or 0))
                months = int(r[5] or 0)
                accum = _Dec(str(r[6] or 0))
                last_dep = r[7]

                if months <= 0:
                    skipped.append({"asset_code": r[1],
                                    "reason": "العمر الإنتاجي غير محدد"})
                    continue
                remaining = (cost - salvage - accum).quantize(_Dec("0.01"))
                if remaining <= _Dec("0"):
                    skipped.append({"asset_code": r[1],
                                    "reason": "الأصل مُهلك بالكامل"})
                    continue
                if last_dep is not None and (
                        (last_dep.year, last_dep.month) >= (p_year, p_month)):
                    skipped.append({"asset_code": r[1],
                                    "reason": "أُهلك عن هذه الفترة مسبقاً"})
                    continue

                monthly = ((cost - salvage) / _Dec(months)).quantize(_Dec("0.01"))
                amount = min(monthly, remaining)
                if amount <= _Dec("0"):
                    skipped.append({"asset_code": r[1],
                                    "reason": "لا يوجد مبلغ قابل للإهلاك"})
                    continue

                expense_code = r[8] or "5140"
                accum_code = r[9] or "1510"
                entry_date = _date(p_year, p_month, 28)
                from datetime import datetime as _dt
                entry_ts = _dt(p_year, p_month, 28, 12, 0, 0)

                res = post_journal(
                    u, entity_type="fixed_asset", entity_id=asset_id,
                    description=(f"إهلاك {p_year}-{p_month:02d} للأصل "
                                 f"{r[1]} - {r[2]}"),
                    lines=[
                        gl_line(expense_code, debit=amount),
                        gl_line(accum_code, credit=amount),
                    ],
                    posted_by=current_user["username"],
                    transaction_type="asset_depreciation",
                    date=entry_ts, commit=False,
                )
                if not getattr(res, "success", False):
                    skipped.append({
                        "asset_code": r[1],
                        "reason": _truncate_error(getattr(res, "message", "")),
                    })
                    continue
                je_id = str(res.journal_entry_id)

                u.session.execute(
                    _text(
                        "UPDATE fixed_assets SET "
                        "  accumulated_depreciation = "
                        "    ROUND(accumulated_depreciation + :amt, 2), "
                        "  last_depreciation_date = :d, "
                        "  journal_entry_id = CAST(:je AS uuid), "
                        "  updated_at = now() "
                        "WHERE id = CAST(:id AS uuid)"
                    ),
                    {"amt": float(amount), "d": entry_date,
                     "je": je_id, "id": asset_id},
                )
                posted_assets.append({
                    "asset_code": r[1], "name": r[2],
                    "depreciation_amount": float(amount),
                    "journal_entry_id": je_id,
                })
                total += amount

            u.commit()

        return ApiResponse(
            success=True,
            message=(f"تم ترحيل إهلاك {p_year}-{p_month:02d} "
                     f"لـ {len(posted_assets)} أصل"),
            data={"period": f"{p_year:04d}-{p_month:02d}",
                  "as_of_date": as_of.isoformat(),
                  "processed": len(posted_assets),
                  "skipped": skipped,
                  "skipped_count": len(skipped),
                  "total_depreciation": float(total.quantize(_Dec("0.01"))),
                  "items": posted_assets})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error running monthly depreciation: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/assets/{asset_id}/depreciation", response_model=ApiResponse)
async def post_depreciation(
    asset_id: str,
    request: PostDepreciationRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("assets.post_depreciation"),
):
    try:
        from core.application.fixed_assets.commands import PostDepreciationCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(PostDepreciationCommand(
            asset_id=asset_id, period=request.period, posted_by=current_user["username"]))
        return ApiResponse(success=True, message="تم ترحيل الإهلاك بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error posting depreciation: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/assets/{asset_id}/dispose", response_model=ApiResponse)
async def dispose_fixed_asset(
    asset_id: str,
    request: DisposeFixedAssetRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("assets.dispose_asset"),
):
    try:
        from core.application.fixed_assets.commands import DisposeFixedAssetCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(DisposeFixedAssetCommand(
            asset_id=asset_id,
            disposal_date=request.disposal_date,
            disposal_method=request.disposal_method,
            sale_amount=request.sale_amount,
            scrap_value=request.scrap_value,
            reason=request.reason,
            reference_type=request.reference_type,
            reference_id=request.reference_id,
            disposed_by=current_user["username"],
        ))
        return ApiResponse(success=True, message="تم التصرف في الأصل الثابت بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error disposing fixed asset: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# WORKFLOW ENDPOINTS - نقاط نهاية سير العمل والموافقات
# =============================================================================


class WorkflowStepRequest(BaseModel):
    name: str
    order: int = 0
    role: str = ""
    required_approvals: int = 1
    requires_all: bool = False
    is_final: bool = False
    timeout_hours: Optional[int] = None
    escalation_role: Optional[str] = None
    description: Optional[str] = None


class CreateWorkflowRequest(BaseModel):
    name: str
    code: str
    entity_type: str
    steps: List[WorkflowStepRequest]
    description: Optional[str] = None
    is_mandatory: bool = False
    auto_approve_threshold: Optional[Decimal] = None
    auto_approve_after_days: Optional[int] = None


class UpdateWorkflowRequest(BaseModel):
    name: Optional[str] = None
    description: Optional[str] = None
    is_mandatory: Optional[bool] = None
    auto_approve_threshold: Optional[Decimal] = None
    auto_approve_after_days: Optional[int] = None


class CreateApprovalRequestRequest(BaseModel):
    entity_type: str
    entity_id: str
    title: str
    description: Optional[str] = None
    amount: Optional[Decimal] = None
    currency: str = "USD"
    priority: str = "normal"
    due_date: Optional[datetime] = None
    entity_data: Optional[Dict[str, Any]] = None


class ApproveRequestRequest(BaseModel):
    approver_id: Optional[str] = None
    approver_name: Optional[str] = None
    comment: Optional[str] = None


class RejectRequestRequest(BaseModel):
    approver_id: Optional[str] = None
    approver_name: Optional[str] = None
    reason: str = ""


class ActionRequestRequest(BaseModel):
    reason: Optional[str] = None


class ReassignRequestRequest(BaseModel):
    new_approver_id: str
    new_approver_name: Optional[str] = None
    reason: Optional[str] = None


class BatchRequestsRequest(BaseModel):
    request_ids: List[str]
    comment: Optional[str] = None
    reason: Optional[str] = None


@router.post("/api/workflows", response_model=ApiResponse)
async def create_workflow(
    request: CreateWorkflowRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("workflows.create_workflow"),
):
    try:
        from core.application.workflow.commands import CreateWorkflowCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(CreateWorkflowCommand(
            name=request.name,
            code=request.code,
            entity_type=request.entity_type,
            steps=[s.model_dump() for s in request.steps],
            description=request.description,
            is_mandatory=request.is_mandatory,
            auto_approve_threshold=request.auto_approve_threshold,
            auto_approve_after_days=request.auto_approve_after_days,
            created_by=current_user["username"],
        ))
        return ApiResponse(success=True, message="تم إنشاء سير العمل بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error creating workflow: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/workflows", response_model=ApiResponse)
async def list_workflows(
    entity_type: Optional[str] = Query(None),
    status: Optional[str] = Query(None),
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.workflow.commands import ListWorkflowsQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        data = query_bus.dispatch(ListWorkflowsQuery(
            entity_type=entity_type, status=status, limit=limit, offset=offset))
        return ApiResponse(success=True, message="تم جلب سير العمل بنجاح", data=jsonable_encoder(data))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing workflows: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/workflows/by-entity/{entity_type}", response_model=ApiResponse)
async def get_workflow_by_entity(
    entity_type: str,
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.workflow.commands import GetWorkflowByEntityQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        data = query_bus.dispatch(GetWorkflowByEntityQuery(entity_type=entity_type))
        if data is None:
            return ApiResponse(success=False, message="لا يوجد سير عمل لهذا الكيان", errors=["not_found"])
        return ApiResponse(success=True, message="تم جلب سير العمل بنجاح", data=jsonable_encoder(data))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error getting workflow by entity: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/workflows/{workflow_id}", response_model=ApiResponse)
async def get_workflow(
    workflow_id: str,
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.workflow.commands import GetWorkflowQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        data = query_bus.dispatch(GetWorkflowQuery(workflow_id=workflow_id))
        if data is None:
            return ApiResponse(success=False, message="سير العمل غير موجود", errors=["not_found"])
        return ApiResponse(success=True, message="تم جلب سير العمل بنجاح", data=jsonable_encoder(data))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error getting workflow: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/workflows/{workflow_id}", response_model=ApiResponse)
async def update_workflow(
    workflow_id: str,
    request: UpdateWorkflowRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("workflows.update_workflow"),
):
    try:
        from core.application.workflow.commands import UpdateWorkflowCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(UpdateWorkflowCommand(
            workflow_id=workflow_id,
            name=request.name,
            description=request.description,
            is_mandatory=request.is_mandatory,
            auto_approve_threshold=request.auto_approve_threshold,
            auto_approve_after_days=request.auto_approve_after_days,
            updated_by=current_user["username"],
        ))
        return ApiResponse(success=True, message="تم تحديث سير العمل بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error updating workflow: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/workflows/{workflow_id}/activate", response_model=ApiResponse)
async def activate_workflow(
    workflow_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("workflows.activate_workflow"),
):
    try:
        from core.application.workflow.commands import ActivateWorkflowCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(ActivateWorkflowCommand(
            workflow_id=workflow_id, activated_by=current_user["username"]))
        return ApiResponse(success=True, message="تم تفعيل سير العمل بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error activating workflow: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/workflows/{workflow_id}/deactivate", response_model=ApiResponse)
async def deactivate_workflow(
    workflow_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("workflows.deactivate_workflow"),
):
    try:
        from core.application.workflow.commands import DeactivateWorkflowCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(DeactivateWorkflowCommand(
            workflow_id=workflow_id, deactivated_by=current_user["username"]))
        return ApiResponse(success=True, message="تم تعطيل سير العمل بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error deactivating workflow: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete("/api/workflows/{workflow_id}", response_model=ApiResponse)
async def delete_workflow(
    workflow_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("workflows.delete_workflow"),
):
    try:
        from core.application.workflow.commands import DeleteWorkflowCommand
        command_bus = bootstrap.container.resolve("command_bus")
        data = command_bus.dispatch(DeleteWorkflowCommand(
            workflow_id=workflow_id, deleted_by=current_user["username"]))
        return ApiResponse(success=True, message="تم حذف سير العمل بنجاح", data=data)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error deleting workflow: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/approval-requests", response_model=ApiResponse)
async def create_approval_request(
    request: CreateApprovalRequestRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("approvals.create_request"),
):
    try:
        from core.application.workflow.commands import CreateApprovalRequestCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(CreateApprovalRequestCommand(
            entity_type=request.entity_type,
            entity_id=request.entity_id,
            title=request.title,
            description=request.description,
            amount=request.amount,
            currency=request.currency,
            priority=request.priority,
            due_date=request.due_date,
            entity_data=request.entity_data,
            created_by=current_user["username"],
        ))
        return ApiResponse(success=True, message="تم إنشاء طلب الموافقة بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error creating approval request: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/approval-requests/pending", response_model=ApiResponse)
async def list_pending_requests(
    entity_type: Optional[str] = Query(None),
    approver_id: Optional[str] = Query(None),
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.workflow.commands import ListPendingRequestsQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        data = query_bus.dispatch(ListPendingRequestsQuery(
            entity_type=entity_type, approver_id=approver_id, limit=limit, offset=offset))
        return ApiResponse(success=True, message="تم جلب الطلبات المعلقة بنجاح", data=jsonable_encoder(data))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing pending requests: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/approval-requests/statistics", response_model=ApiResponse)
async def get_request_statistics(
    entity_type: Optional[str] = Query(None),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.workflow.commands import GetRequestStatisticsQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        data = query_bus.dispatch(GetRequestStatisticsQuery(entity_type=entity_type))
        return ApiResponse(success=True, message="تم جلب إحصائيات الطلبات بنجاح", data=jsonable_encoder(data))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error getting request statistics: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/approval-requests/batch-approve", response_model=ApiResponse)
async def batch_approve_requests(
    request: BatchRequestsRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("approvals.batch_approve"),
):
    try:
        from core.application.workflow.commands import BatchApproveRequestsCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        data = command_bus.dispatch(BatchApproveRequestsCommand(
            request_ids=request.request_ids, comment=request.comment, approved_by=current_user["username"]))
        return ApiResponse(success=True, message="تمت الموافقة الجماعية بنجاح", data=jsonable_encoder(data))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error batch approving requests: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/approval-requests/batch-reject", response_model=ApiResponse)
async def batch_reject_requests(
    request: BatchRequestsRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("approvals.batch_reject"),
):
    try:
        from core.application.workflow.commands import BatchRejectRequestsCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        data = command_bus.dispatch(BatchRejectRequestsCommand(
            request_ids=request.request_ids, reason=request.reason or "", rejected_by=current_user["username"]))
        return ApiResponse(success=True, message="تم الرفض الجماعي بنجاح", data=jsonable_encoder(data))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error batch rejecting requests: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/approval-requests/{request_id}", response_model=ApiResponse)
async def get_approval_request(
    request_id: str,
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.workflow.commands import GetRequestQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        data = query_bus.dispatch(GetRequestQuery(request_id=request_id))
        if data is None:
            return ApiResponse(success=False, message="طلب الموافقة غير موجود", errors=["not_found"])
        return ApiResponse(success=True, message="تم جلب طلب الموافقة بنجاح", data=jsonable_encoder(data))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error getting approval request: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/approval-requests/{request_id}/submit", response_model=ApiResponse)
async def submit_request(
    request_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("approvals.submit_request"),
):
    try:
        from core.application.workflow.commands import SubmitRequestCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(SubmitRequestCommand(
            request_id=request_id, submitted_by=current_user["username"]))
        return ApiResponse(success=True, message="تم تقديم الطلب بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error submitting request: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/approval-requests/{request_id}/approve", response_model=ApiResponse)
async def approve_request(
    request_id: str,
    request: ApproveRequestRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("approvals.approve_request"),
):
    try:
        from core.application.workflow.commands import ApproveRequestCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(ApproveRequestCommand(
            request_id=request_id,
            approver_id=request.approver_id or current_user["username"],
            approver_name=request.approver_name,
            comment=request.comment,
        ))
        return ApiResponse(success=True, message="تمت الموافقة على الطلب بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error approving request: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/approval-requests/{request_id}/reject", response_model=ApiResponse)
async def reject_request(
    request_id: str,
    request: RejectRequestRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("approvals.reject_request"),
):
    try:
        from core.application.workflow.commands import RejectRequestCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(RejectRequestCommand(
            request_id=request_id,
            approver_id=request.approver_id or current_user["username"],
            approver_name=request.approver_name,
            reason=request.reason,
        ))
        return ApiResponse(success=True, message="تم رفض الطلب بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error rejecting request: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/approval-requests/{request_id}/cancel", response_model=ApiResponse)
async def cancel_request(
    request_id: str,
    request: ActionRequestRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("approvals.cancel_request"),
):
    try:
        from core.application.workflow.commands import CancelRequestCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(CancelRequestCommand(
            request_id=request_id, cancelled_by=current_user["username"], reason=request.reason))
        return ApiResponse(success=True, message="تم إلغاء الطلب بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error cancelling request: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/approval-requests/{request_id}/escalate", response_model=ApiResponse)
async def escalate_request(
    request_id: str,
    request: ActionRequestRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("approvals.escalate_request"),
):
    try:
        from core.application.workflow.commands import EscalateRequestCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(EscalateRequestCommand(
            request_id=request_id, escalated_by=current_user["username"], reason=request.reason))
        return ApiResponse(success=True, message="تم تصعيد الطلب بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error escalating request: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/approval-requests/{request_id}/reassign", response_model=ApiResponse)
async def reassign_request(
    request_id: str,
    request: ReassignRequestRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("approvals.reassign_request"),
):
    try:
        from core.application.workflow.commands import ReassignRequestCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(ReassignRequestCommand(
            request_id=request_id,
            new_approver_id=request.new_approver_id,
            new_approver_name=request.new_approver_name,
            reason=request.reason,
            reassigned_by=current_user["username"],
        ))
        return ApiResponse(success=True, message="تمت إعادة تعيين الطلب بنجاح", data=jsonable_encoder(dto))
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error reassigning request: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])
