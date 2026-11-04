"""
Sales Quotations API Router
✅ محدث: ربط فعلي بالمستودعات (Unit of Work) بدلاً من الردود الثابتة
"""

from datetime import date, datetime, timedelta
from typing import List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field

from api_routers.shared import bootstrap, logger, ApiResponse, get_current_user
from core.application.security.authorization import get_current_user_context
from core.domain.sales_cycle.entities import SalesQuotation, QuotationItem, SalesOrder, OrderItem
from core.domain.sales_cycle.value_objects import QuotationStatus, Address, OrderStatus

router = APIRouter()

DEFAULT_QUOTATION_VALIDITY_DAYS = 30


# =============================================================================
# Request Models
# =============================================================================

class QuotationItemRequest(BaseModel):
    product_id: str
    product_name: str
    quantity: float = Field(..., gt=0)
    unit_price: float = Field(..., ge=0)
    discount_percent: float = 0.0
    tax_percent: float = 15.0
    unit: str = "pcs"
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


class CreateQuotationRequest(BaseModel):
    customer_id: str
    customer_name: str
    currency: str = "SAR"
    issue_date: Optional[date] = None
    expiry_date: Optional[date] = None
    billing_address: Optional[AddressRequest] = None
    shipping_address: Optional[AddressRequest] = None
    items: List[QuotationItemRequest] = Field(default_factory=list)
    global_discount_percent: float = 0.0
    global_discount_amount: float = 0.0
    notes: Optional[str] = None
    internal_notes: Optional[str] = None
    sales_person_id: Optional[str] = None
    sales_person_name: Optional[str] = None
    branch_id: Optional[str] = None
    company_id: Optional[str] = None


class UpdateQuotationRequest(BaseModel):
    customer_name: Optional[str] = None
    currency: Optional[str] = None
    expiry_date: Optional[date] = None
    billing_address: Optional[AddressRequest] = None
    shipping_address: Optional[AddressRequest] = None
    items: Optional[List[QuotationItemRequest]] = None
    global_discount_percent: Optional[float] = None
    global_discount_amount: Optional[float] = None
    notes: Optional[str] = None
    internal_notes: Optional[str] = None
    sales_person_id: Optional[str] = None
    sales_person_name: Optional[str] = None


class SendQuotationRequest(BaseModel):
    sent_via: str = "email"
    recipient_email: Optional[str] = None
    recipient_phone: Optional[str] = None
    message: Optional[str] = None


class AcceptQuotationRequest(BaseModel):
    accepted_by: Optional[str] = None
    acceptance_notes: Optional[str] = None


class RejectQuotationRequest(BaseModel):
    reason: str
    rejected_by: Optional[str] = None


class ConvertQuotationRequest(BaseModel):
    order_date: Optional[date] = None
    expected_delivery_date: Optional[date] = None
    priority: str = "normal"
    converted_by: Optional[str] = None


# =============================================================================
# Helpers
# =============================================================================

def _build_address(data: Optional[AddressRequest]) -> Optional[Address]:
    if data is None:
        return None
    return Address(**data.model_dump())


def _build_items(items: List[QuotationItemRequest]) -> List[QuotationItem]:
    return [
        QuotationItem(
            product_id=i.product_id,
            product_name=i.product_name,
            quantity=i.quantity,
            unit_price=i.unit_price,
            discount_percent=i.discount_percent,
            tax_percent=i.tax_percent,
            unit=i.unit,
            notes=i.notes,
        )
        for i in items
    ]


def _apply_update(quotation: SalesQuotation, request: UpdateQuotationRequest) -> None:
    """تطبيق الحقول القابلة للتحديث على عرض السعر"""
    if quotation.status != QuotationStatus.DRAFT:
        raise ValueError("لا يمكن تعديل عرض سعر ليس في حالة المسودة")

    if request.customer_name is not None:
        quotation.customer_name = request.customer_name
    if request.currency is not None:
        quotation.currency = request.currency
    if request.expiry_date is not None:
        quotation.expiry_date = request.expiry_date
    if request.billing_address is not None:
        quotation.billing_address = _build_address(request.billing_address)
    if request.shipping_address is not None:
        quotation.shipping_address = _build_address(request.shipping_address)
    if request.items is not None:
        quotation.items = _build_items(request.items)
    if request.global_discount_percent is not None:
        quotation.global_discount_percent = request.global_discount_percent
    if request.global_discount_amount is not None:
        quotation.global_discount_amount = request.global_discount_amount
    if request.notes is not None:
        quotation.notes = request.notes
    if request.internal_notes is not None:
        quotation.internal_notes = request.internal_notes
    if request.sales_person_id is not None:
        quotation.sales_person_id = request.sales_person_id
    if request.sales_person_name is not None:
        quotation.sales_person_name = request.sales_person_name

    quotation.updated_at = datetime.now()


# =============================================================================
# Endpoints
# =============================================================================

@router.post("", response_model=ApiResponse, summary="إنشاء عرض سعر جديد")
async def create_quotation(
    request: CreateQuotationRequest,
    current_user: dict = Depends(get_current_user),
):
    """
    إنشاء عرض سعر جديد للعميل

    - **customer_id**: معرف العميل
    - **customer_name**: اسم العميل
    - **items**: قائمة العناصر
    - **currency**: العملة (افتراضي SAR)
    - **expiry_date**: تاريخ انتهاء الصلاحية
    """
    ctx = get_current_user_context()
    if ctx and not ctx.has_permission("sales.create_quotation"):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")

    try:
        with bootstrap.uow() as uow:
            repo = uow.quotations

            issue_date = request.issue_date or date.today()
            expiry_date = request.expiry_date or (issue_date + timedelta(days=DEFAULT_QUOTATION_VALIDITY_DAYS))

            quotation = SalesQuotation(
                quotation_number=repo.get_next_number(),
                customer_id=request.customer_id,
                customer_name=request.customer_name,
                issue_date=issue_date,
                expiry_date=expiry_date,
                currency=request.currency,
                billing_address=_build_address(request.billing_address),
                shipping_address=_build_address(request.shipping_address),
                items=_build_items(request.items),
                global_discount_percent=request.global_discount_percent,
                global_discount_amount=request.global_discount_amount,
                notes=request.notes,
                internal_notes=request.internal_notes,
                created_by=current_user["username"],
                sales_person_id=request.sales_person_id,
                sales_person_name=request.sales_person_name,
                branch_id=request.branch_id,
                company_id=request.company_id,
            )

            repo.save(quotation)
            uow.commit()

            return ApiResponse(
                success=True,
                message="عرض السعر تم إنشاؤه بنجاح",
                data=quotation.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error creating quotation: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("", response_model=ApiResponse, summary="قائمة عروض الأسعار")
async def list_quotations(
    customer_id: Optional[str] = Query(None),
    status: Optional[QuotationStatus] = Query(None),
    from_date: Optional[date] = Query(None),
    to_date: Optional[date] = Query(None),
    skip: int = Query(0, ge=0),
    limit: int = Query(100, ge=1, le=1000),
    current_user: dict = Depends(get_current_user),
):
    """
    الحصول على قائمة عروض الأسعار مع الفلترة

    يمكن الفلترة حسب: العميل، الحالة، نطاق التواريخ
    """
    try:
        with bootstrap.uow() as uow:
            repo = uow.quotations
            quotations = repo.find_all(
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
                message="تم جلب عروض الأسعار بنجاح",
                data={
                    "items": [q.to_dict() for q in quotations],
                    "total": total,
                    "skip": skip,
                    "limit": limit,
                },
            )
    except Exception as e:
        logger.error(f"Error listing quotations: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/statistics", response_model=ApiResponse, summary="إحصائيات عروض الأسعار")
async def get_statistics(current_user: dict = Depends(get_current_user)):
    """
    الحصول على إحصائيات عروض الأسعار

    تشمل: العدد الكلي، العدد حسب الحالة، القيم المالية، نسبة التحويل
    """
    try:
        with bootstrap.uow() as uow:
            repo = uow.quotations
            all_quotations = repo.find_all(limit=100000)

            by_status: dict = {}
            total_value = 0.0
            converted = 0
            for q in all_quotations:
                key = q.status.value
                by_status[key] = by_status.get(key, 0) + 1
                total_value += q.grand_total
                if q.status == QuotationStatus.CONVERTED:
                    converted += 1

            total = len(all_quotations)
            conversion_rate = (converted / total * 100) if total else 0.0

            return ApiResponse(
                success=True,
                message="تم جلب الإحصائيات بنجاح",
                data={
                    "total": total,
                    "by_status": by_status,
                    "total_value": total_value,
                    "conversion_rate": conversion_rate,
                },
            )
    except Exception as e:
        logger.error(f"Error computing quotation statistics: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/{quotation_id}", response_model=ApiResponse, summary="تفاصيل عرض السعر")
async def get_quotation(quotation_id: str, current_user: dict = Depends(get_current_user)):
    """الحصول على تفاصيل عرض سعر محدد"""
    try:
        with bootstrap.uow() as uow:
            quotation = uow.quotations.get(quotation_id)
            if not quotation:
                return ApiResponse(success=False, message="عرض السعر غير موجود")
            return ApiResponse(
                success=True,
                message="تم جلب عرض السعر بنجاح",
                data=quotation.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error getting quotation: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.patch("/{quotation_id}", response_model=ApiResponse, summary="تحديث عرض السعر")
async def update_quotation(
    quotation_id: str,
    request: UpdateQuotationRequest,
    current_user: dict = Depends(get_current_user),
):
    """
    تحديث عرض سعر موجود

    يمكن تحديث: معلومات العميل، العناصر، الخصومات، الملاحظات
    """
    try:
        with bootstrap.uow() as uow:
            repo = uow.quotations
            quotation = repo.get(quotation_id)
            if not quotation:
                return ApiResponse(success=False, message="عرض السعر غير موجود")

            _apply_update(quotation, request)
            repo.save(quotation)
            uow.commit()

            return ApiResponse(
                success=True,
                message="تم التحديث بنجاح",
                data=quotation.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error updating quotation: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/{quotation_id}/send", response_model=ApiResponse, summary="إرسال عرض السعر")
async def send_quotation(
    quotation_id: str,
    request: SendQuotationRequest,
    current_user: dict = Depends(get_current_user),
):
    """
    إرسال عرض السعر للعميل

    يمكن الإرسال عبر: email, whatsapp, sms, manual
    """
    try:
        with bootstrap.uow() as uow:
            repo = uow.quotations
            quotation = repo.get(quotation_id)
            if not quotation:
                return ApiResponse(success=False, message="عرض السعر غير موجود")

            quotation.send_to_customer()
            repo.save(quotation)
            uow.commit()

            return ApiResponse(
                success=True,
                message="تم الإرسال بنجاح",
                data={"sent_via": request.sent_via, **quotation.to_dict()},
            )
    except Exception as e:
        logger.error(f"Error sending quotation: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/{quotation_id}/accept", response_model=ApiResponse, summary="قبول عرض السعر")
async def accept_quotation(
    quotation_id: str,
    request: AcceptQuotationRequest,
    current_user: dict = Depends(get_current_user),
):
    """
    قبول عرض السعر من قبل العميل

    بعد القبول يمكن تحويله لأمر بيع
    """
    try:
        with bootstrap.uow() as uow:
            repo = uow.quotations
            quotation = repo.get(quotation_id)
            if not quotation:
                return ApiResponse(success=False, message="عرض السعر غير موجود")

            quotation.accept()
            if request.acceptance_notes:
                quotation.internal_notes = (
                    f"ملاحظات القبول: {request.acceptance_notes}\n{quotation.internal_notes or ''}"
                )
            repo.save(quotation)
            uow.commit()

            return ApiResponse(
                success=True,
                message="تم القبول بنجاح",
                data=quotation.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error accepting quotation: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/{quotation_id}/reject", response_model=ApiResponse, summary="رفض عرض السعر")
async def reject_quotation(
    quotation_id: str,
    request: RejectQuotationRequest,
    current_user: dict = Depends(get_current_user),
):
    """
    رفض عرض السعر

    يجب تحديد سبب الرفض
    """
    try:
        with bootstrap.uow() as uow:
            repo = uow.quotations
            quotation = repo.get(quotation_id)
            if not quotation:
                return ApiResponse(success=False, message="عرض السعر غير موجود")

            quotation.reject(reason=request.reason)
            repo.save(quotation)
            uow.commit()

            return ApiResponse(
                success=True,
                message="تم الرفض",
                data=quotation.to_dict(),
            )
    except Exception as e:
        logger.error(f"Error rejecting quotation: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/{quotation_id}/convert", response_model=ApiResponse, summary="تحويل لأمر بيع")
async def convert_to_order(
    quotation_id: str,
    request: ConvertQuotationRequest,
    current_user: dict = Depends(get_current_user),
):
    """
    تحويل عرض السعر المقبول لأمر بيع

    يتم إنشاء أمر بيع جديد مرتبط بعرض السعر
    """
    try:
        with bootstrap.uow() as uow:
            quotation_repo = uow.quotations
            quotation = quotation_repo.get(quotation_id)
            if not quotation:
                return ApiResponse(success=False, message="عرض السعر غير موجود")

            if not quotation.can_convert_to_order():
                return ApiResponse(
                    success=False,
                    message="لا يمكن تحويل هذا العرض. يجب أن يكون مقبولاً وغير منتهي الصلاحية.",
                )

            order_repo = uow.sales_orders
            order = SalesOrder(
                order_number=order_repo.get_next_number(),
                customer_id=quotation.customer_id,
                customer_name=quotation.customer_name,
                order_date=request.order_date or date.today(),
                currency=quotation.currency,
                source_type="quotation",
                source_id=quotation.id,
                quotation_id=quotation.id,
                expected_delivery_date=request.expected_delivery_date,
                billing_address=quotation.billing_address,
                shipping_address=quotation.shipping_address,
                items=[
                    OrderItem(
                        product_id=i.product_id,
                        product_name=i.product_name,
                        quantity=i.quantity,
                        unit_price=i.unit_price,
                        discount_percent=i.discount_percent,
                        tax_percent=i.tax_percent,
                        unit=i.unit,
                        notes=i.notes,
                    )
                    for i in quotation.items
                ],
                global_discount_percent=quotation.global_discount_percent,
                global_discount_amount=quotation.global_discount_amount,
                notes=quotation.notes,
                internal_notes=quotation.internal_notes,
                priority=request.priority,
                created_by=current_user["username"],
                sales_person_id=quotation.sales_person_id,
                sales_person_name=quotation.sales_person_name,
                branch_id=quotation.branch_id,
                company_id=quotation.company_id,
                status=OrderStatus.DRAFT,
            )

            order_repo.save(order)

            quotation.status = QuotationStatus.CONVERTED
            quotation.converted_date = datetime.now()
            quotation.updated_at = datetime.now()
            quotation_repo.save(quotation)

            uow.commit()

            return ApiResponse(
                success=True,
                message="تم التحويل بنجاح",
                data={
                    "order_id": order.id,
                    "order_number": order.order_number,
                    "quotation": quotation.to_dict(),
                },
            )
    except Exception as e:
        logger.error(f"Error converting quotation to order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])
