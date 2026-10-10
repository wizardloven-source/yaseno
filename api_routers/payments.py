from decimal import Decimal
from typing import Optional
import uuid

from fastapi import APIRouter, Depends, Query, status, HTTPException
from pydantic import BaseModel, Field

from api_routers.shared import bootstrap, logger, ApiResponse, CreatePaymentRequest, get_current_user
from api_routers.shared.auth_deps import require_permission
from core.application.security.authorization import get_current_user_context

from core.application.security.authorization import PermissionDeniedError

router = APIRouter(prefix="", tags=["payments"])


class PaymentReasonRequest(BaseModel):
    reason: str = ""


class AllocatePaymentRequest(BaseModel):
    invoice_id: str
    amount: Decimal = Field(..., gt=0)
    currency: Optional[str] = None
    notes: Optional[str] = None


class UpdatePaymentRequest(BaseModel):
    """
    تعديل دفعة — كل الحقول اختيارية (PATCH semantics عبر PUT).

    الحقول المتاحة هي فقط ما يدعمه Payment.update() فعلاً. إضافة حقول هنا
    بلا مقابل في الـ domain يعني قبولها بصمت ثم إسقاطها — أي كذب على العميل.
    ربط الفواتير يتم عبر /allocate، لا عبر هذا المسار.
    """
    amount: Optional[Decimal] = Field(None, gt=0)
    currency: Optional[str] = None
    notes: Optional[str] = None


# =============================================================================
# PAYMENTS
# =============================================================================

@router.get("/api/payments", response_model=ApiResponse)
async def list_payments(
    payment_type: Optional[str] = Query(None),
    status_filter: Optional[str] = Query(None, alias="status"),
    limit: int = Query(100, ge=1, le=1000),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        with bootstrap.uow() as uow:
            filters = {"limit": limit, "offset": offset}
            if payment_type:
                filters["payment_type"] = payment_type
            if status_filter:
                filters["status"] = status_filter
            payments = uow.payments.list_by_filters(filters)
            result = []
            for p in payments:
                result.append({
                    'id': str(p.id.value),
                    'code': str(p.code) if hasattr(p.code, 'value') else str(p.code),
                    'date': p.date.isoformat(),
                    'payment_type': p.payment_type.value if hasattr(p.payment_type, 'value') else str(p.payment_type),
                    'payment_method': p.payment_method.value if hasattr(p.payment_method, 'value') else str(p.payment_method),
                    'amount': float(p.amount.amount),
                    'currency': p.currency if hasattr(p, 'currency') else 'USD',
                    'status': p.status.value if hasattr(p.status, 'value') else str(p.status),
                    'customer_name': p.customer_name,
                    'supplier_name': p.supplier_name,
                })
            return ApiResponse(success=True, message="تم جلب المدفوعات بنجاح",
                               data={'items': result, 'total': len(result)})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing payments: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/payments", response_model=ApiResponse, status_code=status.HTTP_201_CREATED)
async def create_payment(request: CreatePaymentRequest, current_user: dict = Depends(get_current_user)):
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("payments.create_payment")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.domain.payments.entities import Payment
        from core.domain.payments.value_objects import PaymentType, PaymentMethod
        from core.domain.shared.value_objects import Money
        from sqlalchemy import text as _sa_text

        customer_name = request.customer_name
        supplier_name = request.supplier_name
        branch_name = request.customer_branch_name
        branch_code = request.customer_branch_code

        with bootstrap.uow() as uow:
            if request.customer_id and not customer_name:
                row = uow.session.execute(
                    _sa_text("SELECT name FROM customers WHERE id::text = :cid"),
                    {"cid": request.customer_id},
                ).mappings().first()
                customer_name = row["name"] if row else None

            if request.customer_branch_id and (not branch_name or not branch_code):
                brow = uow.session.execute(
                    _sa_text("SELECT name, code FROM customer_branches WHERE id::text = :bid"),
                    {"bid": request.customer_branch_id},
                ).mappings().first()
                if brow:
                    branch_name = branch_name or brow["name"]
                    branch_code = branch_code or brow["code"]

            if request.supplier_id and not supplier_name:
                srow = uow.session.execute(
                    _sa_text("SELECT name FROM suppliers WHERE id::text = :sid"),
                    {"sid": request.supplier_id},
                ).mappings().first()
                supplier_name = srow["name"] if srow else None

        payment = Payment.create(
            payment_type=PaymentType(request.payment_type),
            amount=Money(request.amount, request.currency),
            payment_method=PaymentMethod(request.payment_method),
            customer_id=request.customer_id,
            customer_name=customer_name,
            customer_branch_id=request.customer_branch_id,
            customer_branch_name=branch_name,
            customer_branch_code=branch_code,
            supplier_id=request.supplier_id,
            supplier_name=supplier_name,
            fund_id=request.fund_id,
            notes=request.description or "",
            created_by=current_user["username"],
        )
        with bootstrap.uow() as uow:
            uow.payments.save(payment)
            uow.commit()
        return ApiResponse(success=True, message="تم إنشاء الدفع بنجاح",
                           data={'id': str(payment.id.value), 'status': 'draft'})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error creating payment: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/payments/{payment_id}", response_model=ApiResponse)
async def get_payment(payment_id: str, current_user: dict = Depends(get_current_user)):
    try:
        from core.domain.payments.value_objects import PaymentId
        with bootstrap.uow() as uow:
            payment = uow.payments.get_by_id(PaymentId.from_string(payment_id))
            if not payment:
                return ApiResponse(success=False, message="الدفع غير موجود")
            data = {
                'id': str(payment.id.value),
                'code': str(payment.code),
                'date': payment.date.isoformat(),
                'payment_type': payment.payment_type.value if hasattr(payment.payment_type, 'value') else str(payment.payment_type),
                'payment_method': payment.payment_method.value if hasattr(payment.payment_method, 'value') else str(payment.payment_method),
                'amount': float(payment.amount.amount),
                'currency': payment.currency if hasattr(payment, 'currency') else 'USD',
                'status': payment.status.value if hasattr(payment.status, 'value') else str(payment.status),
                'customer_name': payment.customer_name,
                'supplier_name': payment.supplier_name,
                'notes': payment.notes if hasattr(payment, 'notes') else None,
                'version': payment.version,
            }
            return ApiResponse(success=True, message="تم جلب الدفع بنجاح", data=data)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error getting payment: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/payments/{payment_id}/submit", response_model=ApiResponse)
async def submit_payment(payment_id: str, current_user: dict = Depends(get_current_user), _auth: object = require_permission("payments.submit_payment")):
    try:
        from core.domain.payments.value_objects import PaymentId
        with bootstrap.uow() as uow:
            payment = uow.payments.get_by_id(PaymentId.from_string(payment_id))
            if not payment:
                return ApiResponse(success=False, message="الدفع غير موجود")
            payment.submit(current_user["username"])
            uow.payments.save(payment)
            uow.commit()
        return ApiResponse(success=True, message="تم إرسال الدفع للاعتماد بنجاح",
                           data={'id': payment_id, 'status': 'pending'})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error submitting payment: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/payments/{payment_id}/approve", response_model=ApiResponse)
async def approve_payment(payment_id: str, current_user: dict = Depends(get_current_user)):
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("payments.approve_payment")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.application.payments.commands import ApprovePaymentCommand
        command_bus = bootstrap.container.resolve("command_bus")
        command = ApprovePaymentCommand(
            payment_id=payment_id,
            approved_by=current_user["username"],
        )
        result = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم اعتماد الدفع بنجاح",
                           data={'id': str(getattr(result, 'id', payment_id)),
                                 'status': getattr(result, 'status', None)})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error approving payment: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/payments/{payment_id}/reject", response_model=ApiResponse)
async def reject_payment(payment_id: str, request: PaymentReasonRequest = None,
                         current_user: dict = Depends(get_current_user), _auth: object = require_permission("payments.reject_payment")):
    try:
        from core.application.payments.commands import RejectPaymentCommand
        if request is None:
            request = PaymentReasonRequest()
        command_bus = bootstrap.container.resolve("command_bus")
        command = RejectPaymentCommand(
            payment_id=payment_id,
            rejected_by=current_user["username"],
            reason=request.reason,
        )
        result = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم رفض الدفع بنجاح",
                           data={'id': str(getattr(result, 'id', payment_id)),
                                 'status': getattr(result, 'status', None)})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error rejecting payment: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/payments/{payment_id}/complete", response_model=ApiResponse)
async def complete_payment(payment_id: str, current_user: dict = Depends(get_current_user)):
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("payments.complete_payment")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.application.payments.commands import CompletePaymentCommand
        command_bus = bootstrap.container.resolve("command_bus")
        command = CompletePaymentCommand(
            payment_id=payment_id,
            completed_by=current_user["username"],
        )
        result = command_bus.dispatch(command)
        data = {
            'id': str(getattr(result, 'id', payment_id)),
            'status': getattr(result, 'status', None),
            'journal_entry_id': getattr(result, 'journal_entry_id', None),
        }
        return ApiResponse(success=True, message="تم إكمال الدفع بنجاح", data=data)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error completing payment: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/payments/{payment_id}/cancel", response_model=ApiResponse)
async def cancel_payment(payment_id: str, request: PaymentReasonRequest = None,
                         current_user: dict = Depends(get_current_user), _auth: object = require_permission("payments.cancel_payment")):
    try:
        from core.application.payments.commands import CancelPaymentCommand
        if request is None:
            request = PaymentReasonRequest()
        command_bus = bootstrap.container.resolve("command_bus")
        command = CancelPaymentCommand(
            payment_id=payment_id,
            cancelled_by=current_user["username"],
            reason=request.reason,
        )
        result = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إلغاء الدفع بنجاح",
                           data={'id': str(getattr(result, 'id', payment_id)),
                                 'status': getattr(result, 'status', None)})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error cancelling payment: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/payments/{payment_id}", response_model=ApiResponse)
async def update_payment(payment_id: str, request: UpdatePaymentRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("payments.update_payment")):
    """
    تعديل دفعة قائمة.

    Only DRAFT and PENDING payments may be edited — a COMPLETED payment has
    already posted a journal entry, and silently mutating its amount would
    desynchronise the ledger from the payments table.
    """
    try:
        from core.domain.payments.value_objects import PaymentId
        from core.domain.shared.value_objects import Money
        with bootstrap.uow() as uow:
            payment = uow.payments.get_by_id(PaymentId.from_string(payment_id))
            if not payment:
                return ApiResponse(success=False, message="الدفعة غير موجودة")

            if payment.status.value not in ("draft", "pending"):
                return ApiResponse(
                    success=False,
                    message=(
                        f"لا يمكن تعديل دفعة بحالة '{payment.status.value}' — "
                        "التعديل مسموح للمسودة أو المعلقة فقط"
                    ),
                )

            # Mutating fields directly would bypass Payment.update(), which is
            # what increments `version`. Without that increment the repository's
            # optimistic-lock check (`version == payment.version - 1`) always
            # fails, so go through the aggregate's own update method.
            payment.update(
                amount=Money(request.amount, request.currency or payment.currency)
                if request.amount is not None else None,
                notes=request.notes,
                updated_by=current_user["username"],
            )

            uow.payments.save(payment)
            uow.commit()
        return ApiResponse(success=True, message="تم تحديث الدفعة بنجاح",
                           data={'id': payment_id, 'status': payment.status.value})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error updating payment: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete("/api/payments/{payment_id}", response_model=ApiResponse)
async def delete_draft_payment(payment_id: str, current_user: dict = Depends(get_current_user), _auth: object = require_permission("payments.delete_payment")):
    try:
        from core.application.payments.commands import DeleteDraftPaymentCommand
        command_bus = bootstrap.container.resolve("command_bus")
        command = DeleteDraftPaymentCommand(
            payment_id=payment_id,
            deleted_by=current_user["username"],
        )
        result = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم حذف الدفع بنجاح",
                           data={'id': payment_id, 'result': result})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error deleting draft payment: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# PAYMENT ALLOCATION (توزيع الدفعات)
# =============================================================================

@router.post("/api/payments/{payment_id}/allocate", response_model=ApiResponse)
async def allocate_payment(payment_id: str, request: AllocatePaymentRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("payments.allocate_payment")):
    """
    تخصيص دفعة على فاتورة.

    يُنفَّذ عبر AddPaymentLineCommand (المجال لا SQL خام) لأن:
      1. payment_lines هو التمثيل الذي يقرأه التجميع Payment.lines فعلاً،
         وهو ما تعتمده معايير M3.1 (payment_lines >= 1).
      2. حدود المجال (لا تعديل على دفعة مكتملة/ملغاة، مبلغ > 0) تُطبَّق
         في Payment.add_line() بدل تكرارها — أو إسقاطها — هنا.
      3. PostgresPaymentAllocationRepository.get_by_payment() ما زال
         TODO يُرجع []، لذا الكتابة إلى payment_allocations وحدها كانت
         تُنتج "success: true" بلا أي صف مقروء — أي وعد كاذب للعميل.
    """
    try:
        from sqlalchemy import text
        from core.application.payments.commands import AddPaymentLineCommand

        result = None
        # التحقق من وجود الفاتورة قبل التخصيص (FK صريح في الواجهة).
        with bootstrap.uow() as uow:
            invoice = uow.session.execute(text(
                "SELECT id FROM invoices WHERE id::text = :iid"
            ), {"iid": request.invoice_id}).mappings().first()
            if invoice is None:
                return ApiResponse(success=False, message="الفاتورة غير موجودة")

        command_bus = bootstrap.container.resolve("command_bus")
        result = command_bus.dispatch(AddPaymentLineCommand(
            payment_id=payment_id,
            reference_type="invoice",
            reference_id=request.invoice_id,
            amount=Decimal(str(request.amount)),
            currency=request.currency or "USD",
            notes=request.notes or "",
        ))

        # payment_to_dto() returns a PaymentDTO whose `lines` are PaymentLineDTO
        # dataclasses (attribute access), not dicts. Reading them with .get()
        # raised AttributeError and turned a successful allocation into an
        # HTTP-level failure — a lying endpoint.
        allocated = [
            {
                "line_id": str(getattr(l, "line_id", "")),
                "reference_type": getattr(l, "reference_type", None),
                "reference_id": getattr(l, "reference_id", None),
                "amount": float(getattr(l, "amount", 0) or 0),
                "currency": getattr(l, "currency", None),
                "notes": getattr(l, "notes", None),
            }
            for l in (getattr(result, "lines", None) or [])
        ]

        return ApiResponse(success=True, message="تم تخصيص الدفعة بنجاح",
                           data={
                               "allocation_id": None,  # يُدار الآن عبر payment_lines
                               "payment_id": payment_id,
                               "invoice_id": request.invoice_id,
                               "amount": float(request.amount),
                               "currency": request.currency or "USD",
                               "lines": allocated,
                               "total_allocated": float(getattr(result, "amount", 0) or 0),
                           })
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error allocating payment: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])
