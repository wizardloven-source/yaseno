"""
Sales Orders API Router
✅ محدث: ربط فعلي بالمستودعات (Unit of Work) بدلاً من الردود الثابتة
"""

from datetime import date
from typing import List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field

from api_routers.shared import bootstrap, logger, ApiResponse, get_current_user
from core.application.security.authorization import get_current_user_context
from core.domain.sales_cycle.entities import SalesOrder, OrderItem
from core.domain.sales_cycle.value_objects import OrderStatus, Address

router = APIRouter()


# =============================================================================
# Request Models
# =============================================================================

class OrderItemRequest(BaseModel):
    product_id: str
    product_name: str
    quantity: float = Field(..., gt=0)
    unit_price: float = Field(..., ge=0)
    discount_percent: float = 0.0
    tax_percent: float = 15.0
    unit: str = "pcs"
    warehouse_id: Optional[str] = None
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


class CreateOrderRequest(BaseModel):
    customer_id: str
    customer_name: str
    currency: str = "SAR"
    order_date: Optional[date] = None
    expected_delivery_date: Optional[date] = None
    source_type: Optional[str] = None
    source_id: Optional[str] = None
    quotation_id: Optional[str] = None
    billing_address: Optional[AddressRequest] = None
    shipping_address: Optional[AddressRequest] = None
    items: List[OrderItemRequest] = Field(default_factory=list)
    global_discount_percent: float = 0.0
    global_discount_amount: float = 0.0
    shipping_method: Optional[str] = None
    shipping_cost: float = 0.0
    shipping_tax_percent: float = 15.0
    payment_terms: Optional[str] = None
    due_date: Optional[date] = None
    notes: Optional[str] = None
    internal_notes: Optional[str] = None
    priority: str = "normal"
    sales_person_id: Optional[str] = None
    sales_person_name: Optional[str] = None
    branch_id: Optional[str] = None
    company_id: Optional[str] = None
    warehouse_id: Optional[str] = None


class ConfirmOrderRequest(BaseModel):
    confirmed_by: Optional[str] = None
    confirmation_notes: Optional[str] = None


class ShipOrderRequest(BaseModel):
    tracking_number: str
    carrier: str
    shipped_by: Optional[str] = None


class DeliverOrderRequest(BaseModel):
    delivery_date: Optional[date] = None
    received_by: Optional[str] = None
    received_by_title: Optional[str] = None
    delivered_by: Optional[str] = None


class CancelOrderRequest(BaseModel):
    reason: str
    cancelled_by: Optional[str] = None


# =============================================================================
# Helpers
# =============================================================================

def _build_address(data: Optional[AddressRequest]) -> Optional[Address]:
    if data is None:
        return None
    return Address(**data.model_dump())


def _build_items(items: List[OrderItemRequest]) -> List[OrderItem]:
    return [
        OrderItem(
            product_id=i.product_id,
            product_name=i.product_name,
            quantity=i.quantity,
            unit_price=i.unit_price,
            discount_percent=i.discount_percent,
            tax_percent=i.tax_percent,
            unit=i.unit,
            warehouse_id=i.warehouse_id,
            notes=i.notes,
        )
        for i in items
    ]


# =============================================================================
# Endpoints
# =============================================================================

@router.post("", response_model=ApiResponse, summary="إنشاء أمر بيع جديد")
async def create_order(
    request: CreateOrderRequest,
    current_user: dict = Depends(get_current_user),
):
    """إنشاء أمر بيع جديد"""
    ctx = get_current_user_context()
    if ctx and not ctx.has_permission("sales.create_order"):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")

    try:
        with bootstrap.uow() as uow:
            repo = uow.sales_orders

            order = SalesOrder(
                order_number=repo.get_next_number(),
                customer_id=request.customer_id,
                customer_name=request.customer_name,
                order_date=request.order_date or date.today(),
                currency=request.currency,
                source_type=request.source_type,
                source_id=request.source_id,
                quotation_id=request.quotation_id,
                expected_delivery_date=request.expected_delivery_date,
                billing_address=_build_address(request.billing_address),
                shipping_address=_build_address(request.shipping_address),
                items=_build_items(request.items),
                global_discount_percent=request.global_discount_percent,
                global_discount_amount=request.global_discount_amount,
                shipping_method=request.shipping_method,
                shipping_cost=request.shipping_cost,
                shipping_tax_percent=request.shipping_tax_percent,
                payment_terms=request.payment_terms,
                due_date=request.due_date,
                notes=request.notes,
                internal_notes=request.internal_notes,
                priority=request.priority,
                created_by=current_user["username"],
                sales_person_id=request.sales_person_id,
                sales_person_name=request.sales_person_name,
                branch_id=request.branch_id,
                company_id=request.company_id,
                warehouse_id=request.warehouse_id,
            )

            repo.save(order)
            uow.commit()

            return ApiResponse(
                success=True,
                message="أمر البيع تم إنشاؤه",
                data=order.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error creating order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("", response_model=ApiResponse, summary="قائمة أوامر البيع")
async def list_orders(
    customer_id: Optional[str] = Query(None),
    status: Optional[OrderStatus] = Query(None),
    from_date: Optional[date] = Query(None),
    to_date: Optional[date] = Query(None),
    skip: int = Query(0, ge=0),
    limit: int = Query(100, ge=1, le=1000),
    current_user: dict = Depends(get_current_user),
):
    """قائمة أوامر البيع مع الفلترة"""
    try:
        with bootstrap.uow() as uow:
            repo = uow.sales_orders
            orders = repo.find_all(
                customer_id=customer_id,
                status=status,
                from_date=from_date,
                to_date=to_date,
                skip=skip,
                limit=limit,
            )
            total = repo.count_all(
                customer_id=customer_id,
                status=status,
                from_date=from_date,
                to_date=to_date,
            )

            return ApiResponse(
                success=True,
                message="تم جلب أوامر البيع بنجاح",
                data={
                    "items": [o.to_dict() for o in orders],
                    "total": total,
                    "skip": skip,
                    "limit": limit,
                },
            )
    except Exception as e:
        logger.error(f"Error listing orders: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/{order_id}", response_model=ApiResponse, summary="تفاصيل أمر البيع")
async def get_order(order_id: str, current_user: dict = Depends(get_current_user)):
    """تفاصيل أمر بيع محدد"""
    try:
        with bootstrap.uow() as uow:
            order = uow.sales_orders.get(order_id)
            if not order:
                return ApiResponse(success=False, message="أمر البيع غير موجود")
            return ApiResponse(
                success=True,
                message="تم جلب أمر البيع بنجاح",
                data=order.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error getting order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/{order_id}/confirm", response_model=ApiResponse, summary="تأكيد أمر البيع")
async def confirm_order(
    order_id: str,
    request: ConfirmOrderRequest,
    current_user: dict = Depends(get_current_user),
):
    """تأكيد أمر البيع والبدء بالتنفيذ"""
    try:
        with bootstrap.uow() as uow:
            repo = uow.sales_orders
            order = repo.get(order_id)
            if not order:
                return ApiResponse(success=False, message="أمر البيع غير موجود")

            order.confirm()
            if request.confirmation_notes:
                order.internal_notes = (
                    f"ملاحظات التأكيد: {request.confirmation_notes}\n{order.internal_notes or ''}"
                )
            repo.save(order)
            uow.commit()

            return ApiResponse(
                success=True,
                message="تم التأكيد",
                data=order.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error confirming order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/{order_id}/pick", response_model=ApiResponse, summary="بدء تحضير الطلبية")
async def start_picking(
    order_id: str,
    current_user: dict = Depends(get_current_user),
):
    """بدء تحضير الطلبية (CONFIRMED → PICKING)"""
    try:
        with bootstrap.uow() as uow:
            repo = uow.sales_orders
            order = repo.get(order_id)
            if not order:
                return ApiResponse(success=False, message="أمر البيع غير موجود")

            order.start_picking()
            repo.save(order)
            uow.commit()

            return ApiResponse(success=True, message="تم بدء التحضير", data=order.to_dict())
    except Exception as e:
        logger.error(f"Error starting picking: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/{order_id}/pack", response_model=ApiResponse, summary="إتمام التحضير والتغليف")
async def pack_order(
    order_id: str,
    current_user: dict = Depends(get_current_user),
):
    """
    إتمام التحضير ثم التغليف

    ينقل الأمر من PICKING إلى PACKING ثم إلى READY_TO_SHIP جاهزاً للشحن.
    """
    try:
        with bootstrap.uow() as uow:
            repo = uow.sales_orders
            order = repo.get(order_id)
            if not order:
                return ApiResponse(success=False, message="أمر البيع غير موجود")

            order.complete_picking()
            order.complete_packing()
            repo.save(order)
            uow.commit()

            return ApiResponse(success=True, message="الطلبية جاهزة للشحن", data=order.to_dict())
    except Exception as e:
        logger.error(f"Error packing order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/{order_id}/ship", response_model=ApiResponse, summary="شحن الطلبية")
async def ship_order(
    order_id: str,
    request: ShipOrderRequest,
    current_user: dict = Depends(get_current_user),
):
    """تسجيل شحن الطلبية"""
    try:
        with bootstrap.uow() as uow:
            repo = uow.sales_orders
            order = repo.get(order_id)
            if not order:
                return ApiResponse(success=False, message="أمر البيع غير موجود")

            order.ship(tracking_number=request.tracking_number, carrier=request.carrier)
            repo.save(order)
            uow.commit()

            return ApiResponse(
                success=True,
                message="تم الشحن",
                data=order.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error shipping order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/{order_id}/deliver", response_model=ApiResponse, summary="تسليم الطلبية")
async def deliver_order(
    order_id: str,
    request: DeliverOrderRequest,
    current_user: dict = Depends(get_current_user),
):
    """تسجيل تسليم الطلبية"""
    try:
        with bootstrap.uow() as uow:
            repo = uow.sales_orders
            order = repo.get(order_id)
            if not order:
                return ApiResponse(success=False, message="أمر البيع غير موجود")

            order.deliver(delivery_date=request.delivery_date)
            repo.save(order)
            uow.commit()

            return ApiResponse(
                success=True,
                message="تم التسليم",
                data=order.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error delivering order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/{order_id}/cancel", response_model=ApiResponse, summary="إلغاء أمر البيع")
async def cancel_order(
    order_id: str,
    request: CancelOrderRequest,
    current_user: dict = Depends(get_current_user),
):
    """إلغاء أمر البيع"""
    try:
        with bootstrap.uow() as uow:
            repo = uow.sales_orders
            order = repo.get(order_id)
            if not order:
                return ApiResponse(success=False, message="أمر البيع غير موجود")

            order.cancel(reason=request.reason)
            repo.save(order)
            uow.commit()

            return ApiResponse(
                success=True,
                message="تم الإلغاء",
                data=order.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error cancelling order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])
