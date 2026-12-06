# api_routers/purchasing_returns_router.py
"""
Purchase Returns API Router - واجهة برمجة إرجاع المشتريات

✅ دعم كامل لدورة حياة إرجاع المشتريات
✅ مواءمة مع Clean Architecture: يستخدم PostgresUnitOfWork والواجهة المتزامنة
"""

from fastapi import APIRouter, HTTPException, Depends, status
from typing import List, Optional
from decimal import Decimal
from datetime import datetime

from api_routers.shared import bootstrap, logger, get_current_user
from core.application.purchasing.commands import (
    CreatePurchaseReturnCommand,
    SubmitPurchaseReturnCommand,
    ApprovePurchaseReturnCommand,
    RejectPurchaseReturnCommand,
    ShipPurchaseReturnCommand,
    ReceiveBySupplierCommand,
    CompletePurchaseReturnCommand,
    CancelPurchaseReturnCommand,
    PurchaseReturnItemCommand,
)
from core.application.purchasing.handlers import (
    CreatePurchaseReturnHandler,
    SubmitPurchaseReturnHandler,
    ApprovePurchaseReturnHandler,
    RejectPurchaseReturnHandler,
    ShipPurchaseReturnHandler,
    ReceiveBySupplierHandler,
    CompletePurchaseReturnHandler,
    CancelPurchaseReturnHandler,
)
from core.domain.purchasing.value_objects import PurchaseReturnId
from core.infrastructure.db.postgres.purchase_return_repository import (
    PostgresPurchaseReturnRepository,
)


router = APIRouter(prefix="/api/purchasing/returns", tags=["Purchase Returns"])


def _repo(uow) -> PostgresPurchaseReturnRepository:
    """إنشاء مستودع إرجاع المشتريات مرتبطاً بجلسة الـ UoW الحالية"""
    return PostgresPurchaseReturnRepository(uow.session)


def _current_user_id(user: Optional[dict]) -> str:
    if not user:
        return "system"
    return user.get("user_id") or user.get("username") or "system"


# ==================== CRUD Operations ====================

@router.get("/", response_model=List[dict])
async def list_purchase_returns(
    status: Optional[str] = None,
    supplier_id: Optional[str] = None,
    limit: int = 100,
    offset: int = 0,
    current_user: dict = Depends(get_current_user),
):
    """قائمة إرجاعات المشتريات مع فلترة اختيارية"""
    try:
        with bootstrap.uow() as uow:
            repo = _repo(uow)
            if status:
                returns = repo.list_by_status(status, limit, offset)
            elif supplier_id:
                returns = repo.list_by_supplier(supplier_id, limit)
            else:
                returns = repo.list_all(limit, offset)
            return [r.to_dict() for r in returns]
    except Exception as e:
        logger.error(f"Error listing purchase returns: {e}", exc_info=True)
        raise HTTPException(status_code=500, detail=str(e))


@router.get("/{return_id}", response_model=dict)
async def get_purchase_return(return_id: str, current_user: dict = Depends(get_current_user)):
    """الحصول على تفاصيل إرجاع مشتريات محدد"""
    try:
        with bootstrap.uow() as uow:
            repo = _repo(uow)
            purchase_return = repo.get_by_id(PurchaseReturnId.from_string(return_id))
    except ValueError:
        raise HTTPException(status_code=400, detail="Invalid return id")

    if not purchase_return:
        raise HTTPException(status_code=404, detail="Purchase Return not found")

    return purchase_return.to_dict()


@router.post("/", response_model=dict, status_code=status.HTTP_201_CREATED)
async def create_purchase_return(
    return_data: dict,
    current_user: dict = Depends(get_current_user),
):
    """إنشاء إرجاع مشتريات جديد"""
    lines_data = return_data.pop("lines", [])
    lines = [
        PurchaseReturnItemCommand(
            product_code=line["product_code"],
            product_name=line["product_name"],
            quantity=Decimal(str(line["quantity"])),
            unit_price=Decimal(str(line["unit_price"])),
            reason=line.get("reason", ""),
            condition=line.get("condition", "good"),
            batch_number=line.get("batch_number"),
            serial_numbers=line.get("serial_numbers", []),
            expiry_date=(
                datetime.fromisoformat(line["expiry_date"])
                if line.get("expiry_date") else None
            ),
            discount_percent=Decimal(str(line.get("discount_percent", "0"))),
            discount_amount=Decimal(str(line.get("discount_amount", "0"))),
            tax_rate=Decimal(str(line.get("tax_rate", "0"))),
        )
        for line in lines_data
    ]

    command = CreatePurchaseReturnCommand(
        purchase_order_id=return_data["purchase_order_id"],
        purchase_order_number=return_data["purchase_order_number"],
        supplier_id=return_data["supplier_id"],
        supplier_name=return_data["supplier_name"],
        site_id=return_data.get("site_id"),
        site_name=return_data.get("site_name"),
        warehouse_id=return_data.get("warehouse_id"),
        currency=return_data.get("currency", "USD"),
        notes=return_data.get("notes", ""),
        reason=return_data.get("reason", ""),
        shipping_method=return_data.get("shipping_method"),
        lines=lines,
        created_by=return_data.get("created_by") or _current_user_id(current_user),
    )

    try:
        with bootstrap.uow() as uow:
            purchase_return = CreatePurchaseReturnHandler(_repo(uow)).handle(command)
            result = purchase_return.to_dict()
        return result
    except Exception as e:
        logger.error(f"Error creating purchase return: {e}", exc_info=True)
        raise HTTPException(status_code=400, detail=str(e))


# ==================== Workflow Operations ====================

@router.post("/{return_id}/submit", response_model=dict)
async def submit_purchase_return(return_id: str, current_user: dict = Depends(get_current_user)):
    """تقديم إرجاع المشتريات للموافقة"""
    command = SubmitPurchaseReturnCommand(
        return_id=return_id,
        submitted_by=_current_user_id(current_user),
    )
    try:
        with bootstrap.uow() as uow:
            purchase_return = SubmitPurchaseReturnHandler(_repo(uow)).handle(command)
            return purchase_return.to_dict()
    except Exception as e:
        raise HTTPException(status_code=400, detail=str(e))


@router.post("/{return_id}/approve", response_model=dict)
async def approve_purchase_return(return_id: str, current_user: dict = Depends(get_current_user)):
    """الموافقة على إرجاع المشتريات"""
    command = ApprovePurchaseReturnCommand(
        return_id=return_id,
        approved_by=_current_user_id(current_user),
    )
    try:
        with bootstrap.uow() as uow:
            purchase_return = ApprovePurchaseReturnHandler(_repo(uow)).handle(command)
            return purchase_return.to_dict()
    except Exception as e:
        raise HTTPException(status_code=400, detail=str(e))


@router.post("/{return_id}/reject", response_model=dict)
async def reject_purchase_return(
    return_id: str,
    reason: str,
    current_user: dict = Depends(get_current_user),
):
    """رفض إرجاع المشتريات"""
    command = RejectPurchaseReturnCommand(
        return_id=return_id,
        rejected_by=_current_user_id(current_user),
        reason=reason,
    )
    try:
        with bootstrap.uow() as uow:
            purchase_return = RejectPurchaseReturnHandler(_repo(uow)).handle(command)
            return purchase_return.to_dict()
    except Exception as e:
        raise HTTPException(status_code=400, detail=str(e))


@router.post("/{return_id}/ship", response_model=dict)
async def ship_purchase_return(
    return_id: str,
    shipping_data: dict,
    current_user: dict = Depends(get_current_user),
):
    """شحن إرجاع المشتريات للمورد"""
    command = ShipPurchaseReturnCommand(
        return_id=return_id,
        shipped_by=_current_user_id(current_user),
        shipping_method=shipping_data.get("shipping_method"),
        tracking_number=shipping_data.get("tracking_number"),
    )
    try:
        with bootstrap.uow() as uow:
            purchase_return = ShipPurchaseReturnHandler(_repo(uow)).handle(command)
            return purchase_return.to_dict()
    except Exception as e:
        raise HTTPException(status_code=400, detail=str(e))


@router.post("/{return_id}/receive", response_model=dict)
async def receive_by_supplier(return_id: str, current_user: dict = Depends(get_current_user)):
    """تأكيد استلام المورد للإرجاع"""
    command = ReceiveBySupplierCommand(
        return_id=return_id,
        received_by=_current_user_id(current_user),
    )
    try:
        with bootstrap.uow() as uow:
            purchase_return = ReceiveBySupplierHandler(_repo(uow)).handle(command)
            return purchase_return.to_dict()
    except Exception as e:
        raise HTTPException(status_code=400, detail=str(e))


@router.post("/{return_id}/complete", response_model=dict)
async def complete_purchase_return(
    return_id: str,
    auto_create_debit_note: bool = True,
    current_user: dict = Depends(get_current_user),
):
    """إكمال إرجاع المشتريات وإنشاء Debit Note"""
    command = CompletePurchaseReturnCommand(
        return_id=return_id,
        completed_by=_current_user_id(current_user),
        auto_create_debit_note=auto_create_debit_note,
    )
    try:
        with bootstrap.uow() as uow:
            purchase_return = CompletePurchaseReturnHandler(_repo(uow)).handle(command)
            return purchase_return.to_dict()
    except Exception as e:
        raise HTTPException(status_code=400, detail=str(e))


@router.post("/{return_id}/cancel", response_model=dict)
async def cancel_purchase_return(
    return_id: str,
    reason: str,
    current_user: dict = Depends(get_current_user),
):
    """إلغاء إرجاع المشتريات"""
    command = CancelPurchaseReturnCommand(
        return_id=return_id,
        cancelled_by=_current_user_id(current_user),
        reason=reason,
    )
    try:
        with bootstrap.uow() as uow:
            purchase_return = CancelPurchaseReturnHandler(_repo(uow)).handle(command)
            return purchase_return.to_dict()
    except Exception as e:
        raise HTTPException(status_code=400, detail=str(e))
