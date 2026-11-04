"""
Delivery Notes API Router
✅ محدث: ربط فعلي بالمستودعات (Unit of Work) بدلاً من الردود الثابتة
"""

from datetime import date, datetime
from typing import List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field

from api_routers.shared import bootstrap, logger, ApiResponse, get_current_user
from core.application.security.authorization import get_current_user_context
from core.domain.sales_cycle.entities import DeliveryNote, DeliveryItem, SalesOrder
from core.domain.sales_cycle.value_objects import DeliveryStatus, Address

router = APIRouter()


# =============================================================================
# Request Models
# =============================================================================

class DeliveryItemRequest(BaseModel):
    product_id: str
    product_name: str
    ordered_quantity: float = Field(..., ge=0)
    delivered_quantity: float = Field(..., ge=0)
    unit: str = "pcs"
    warehouse_id: Optional[str] = None
    batch_number: Optional[str] = None
    serial_numbers: List[str] = Field(default_factory=list)
    notes: Optional[str] = None


class AddressRequest(BaseModel):
    street: str
    city: str
    state: str
    postal_code: str
    country: str = "SA"
    building_number: Optional[str] = None
    unit_number: Optional[str] = None
    district: Optional[str] = None


class CreateDeliveryRequest(BaseModel):
    order_id: str
    delivery_date: Optional[date] = None
    scheduled_date: Optional[date] = None
    delivery_address: Optional[AddressRequest] = None
    items: List[DeliveryItemRequest] = Field(default_factory=list)
    carrier: Optional[str] = None
    vehicle_number: Optional[str] = None
    driver_name: Optional[str] = None
    driver_phone: Optional[str] = None
    notes: Optional[str] = None
    delivery_notes: Optional[str] = None
    warehouse_id: Optional[str] = None
    branch_id: Optional[str] = None
    company_id: Optional[str] = None


class CompleteDeliveryRequest(BaseModel):
    received_by: str
    received_by_title: Optional[str] = None
    signature_url: Optional[str] = None
    completed_by: Optional[str] = None


class FailDeliveryRequest(BaseModel):
    reason: str
    failed_by: Optional[str] = None
    failure_notes: Optional[str] = None


# =============================================================================
# Helpers
# =============================================================================

def _build_address(data: Optional[AddressRequest]) -> Optional[Address]:
    if data is None:
        return None
    return Address(**data.model_dump())


def _build_items(items: List[DeliveryItemRequest]) -> List[DeliveryItem]:
    return [
        DeliveryItem(
            product_id=i.product_id,
            product_name=i.product_name,
            ordered_quantity=i.ordered_quantity,
            delivered_quantity=i.delivered_quantity,
            unit=i.unit,
            warehouse_id=i.warehouse_id,
            batch_number=i.batch_number,
            serial_numbers=i.serial_numbers,
            notes=i.notes,
        )
        for i in items
    ]


def _items_from_order(order: SalesOrder) -> List[DeliveryItem]:
    """بناء أسطر التسليم من أسطر أمر البيع (كمية مطلوبة = كمية الأمر)"""
    return [
        DeliveryItem(
            product_id=i.product_id,
            product_name=i.product_name,
            ordered_quantity=i.quantity,
            delivered_quantity=i.quantity,
            unit=i.unit,
            warehouse_id=i.warehouse_id,
        )
        for i in order.items
    ]


# =============================================================================
# Endpoints
# =============================================================================

@router.post("", response_model=ApiResponse, summary="إنشاء إشعار تسليم جديد")
async def create_delivery(
    request: CreateDeliveryRequest,
    current_user: dict = Depends(get_current_user),
):
    """إنشاء إشعار تسليم جديد مرتبط بأمر بيع"""
    ctx = get_current_user_context()
    if ctx and not ctx.has_permission("sales.create_delivery"):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")

    try:
        with bootstrap.uow() as uow:
            order = uow.sales_orders.get(request.order_id)
            if not order:
                return ApiResponse(success=False, message="أمر البيع غير موجود")

            repo = uow.delivery_notes
            items = _build_items(request.items) if request.items else _items_from_order(order)

            delivery = DeliveryNote(
                delivery_number=repo.get_next_number(),
                order_id=order.id,
                order_number=order.order_number,
                customer_id=order.customer_id,
                customer_name=order.customer_name,
                delivery_date=request.delivery_date or date.today(),
                scheduled_date=request.scheduled_date,
                delivery_address=_build_address(request.delivery_address) or order.shipping_address,
                items=items,
                carrier=request.carrier,
                vehicle_number=request.vehicle_number,
                driver_name=request.driver_name,
                driver_phone=request.driver_phone,
                notes=request.notes,
                delivery_notes=request.delivery_notes,
                warehouse_id=request.warehouse_id or order.warehouse_id,
                branch_id=request.branch_id or order.branch_id,
                company_id=request.company_id or order.company_id,
                created_by=current_user["username"],
            )

            repo.save(delivery)
            uow.commit()

            return ApiResponse(
                success=True,
                message="إشعار التسليم تم إنشاؤه",
                data=delivery.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error creating delivery: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("", response_model=ApiResponse, summary="قائمة إشعارات التسليم")
async def list_deliveries(
    order_id: Optional[str] = Query(None),
    customer_id: Optional[str] = Query(None),
    status: Optional[DeliveryStatus] = Query(None),
    skip: int = Query(0, ge=0),
    limit: int = Query(100, ge=1, le=1000),
    current_user: dict = Depends(get_current_user),
):
    """قائمة إشعارات التسليم مع الفلترة"""
    try:
        with bootstrap.uow() as uow:
            repo = uow.delivery_notes
            deliveries = repo.find_all(
                order_id=order_id,
                customer_id=customer_id,
                status=status,
                skip=skip,
                limit=limit,
            )

            return ApiResponse(
                success=True,
                message="تم جلب إشعارات التسليم بنجاح",
                data={
                    "items": [d.to_dict() for d in deliveries],
                    "total": len(deliveries),
                    "skip": skip,
                    "limit": limit,
                },
            )
    except Exception as e:
        logger.error(f"Error listing deliveries: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/{delivery_id}", response_model=ApiResponse, summary="تفاصيل إشعار التسليم")
async def get_delivery(delivery_id: str, current_user: dict = Depends(get_current_user)):
    """تفاصيل إشعار تسليم محدد"""
    try:
        with bootstrap.uow() as uow:
            delivery = uow.delivery_notes.get(delivery_id)
            if not delivery:
                return ApiResponse(success=False, message="إشعار التسليم غير موجود")
            return ApiResponse(
                success=True,
                message="تم جلب إشعار التسليم بنجاح",
                data=delivery.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error getting delivery: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/{delivery_id}/complete", response_model=ApiResponse, summary="اكتمال التسليم")
async def complete_delivery(
    delivery_id: str,
    request: CompleteDeliveryRequest,
    current_user: dict = Depends(get_current_user),
):
    """تسجيل اكتمال التسليم"""
    try:
        with bootstrap.uow() as uow:
            repo = uow.delivery_notes
            delivery = repo.get(delivery_id)
            if not delivery:
                return ApiResponse(success=False, message="إشعار التسليم غير موجود")

            delivery.complete_delivery(
                received_by=request.received_by,
                received_by_title=request.received_by_title,
            )
            if request.signature_url:
                delivery.signature_url = request.signature_url
            delivery.delivered_by = request.completed_by or current_user["username"]
            repo.save(delivery)
            uow.commit()

            return ApiResponse(
                success=True,
                message="تم التسليم",
                data=delivery.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error completing delivery: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/{delivery_id}/fail", response_model=ApiResponse, summary="فشل التسليم")
async def fail_delivery(
    delivery_id: str,
    request: FailDeliveryRequest,
    current_user: dict = Depends(get_current_user),
):
    """تسجيل فشل التسليم"""
    try:
        with bootstrap.uow() as uow:
            repo = uow.delivery_notes
            delivery = repo.get(delivery_id)
            if not delivery:
                return ApiResponse(success=False, message="إشعار التسليم غير موجود")

            delivery.fail_delivery(reason=request.reason)
            if request.failure_notes:
                delivery.delivery_notes = (
                    f"{request.failure_notes}\n{delivery.delivery_notes or ''}"
                )
            repo.save(delivery)
            uow.commit()

            return ApiResponse(
                success=True,
                message="تم تسجيل الفشل",
                data=delivery.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error failing delivery: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])
