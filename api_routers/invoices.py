# api_routers/invoices.py
"""
YAseen ERP - Invoices Router
"""

from decimal import Decimal
from typing import Optional

from fastapi import APIRouter, Query, Depends, status, HTTPException
from starlette.status import HTTP_201_CREATED

from api_routers.shared import (
    bootstrap, logger, ApiResponse, CreateInvoiceRequest,
    InvoiceLineRequest, PostInvoiceRequest, CancelInvoiceRequest,
    ReturnInvoiceRequest, get_current_user,
)
from core.application.security.authorization import get_current_user_context
from api_routers.shared.auth_deps import require_permission

from core.application.security.authorization import PermissionDeniedError
from core.domain.invoicing.exceptions import InvoiceNotFoundError, InvoiceLineNotFoundError
from core.domain.accounting.exceptions import ClosedPeriodError

router = APIRouter(prefix="", tags=["invoices"])


@router.get("/api/invoices", response_model=ApiResponse)
async def list_invoices(
    status_filter: Optional[str] = Query(None, alias="status"),
    limit: int = Query(100, ge=1, le=1000),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        with bootstrap.uow() as uow:
            repo = uow.invoices

            if status_filter:
                invoices = repo.list_by_status(status_filter, limit=limit)
            else:
                invoices = repo.list_all(limit=limit, offset=offset)

            result = []
            for inv in invoices:
                result.append({
                    'id': str(inv.id) if hasattr(inv, 'id') else None,
                    'number': str(inv.number) if hasattr(inv, 'number') else None,
                    'date': inv.date.isoformat() if hasattr(inv, 'date') else None,
                    'customer_name': inv.customer_name if hasattr(inv, 'customer_name') else '',
                    'total': float(inv.total.amount) if hasattr(inv, 'total') else 0,
                    'currency': inv.currency if hasattr(inv, 'currency') else 'USD',
                    'status': inv.status.value if hasattr(inv, 'status') else 'draft',
                })

            return ApiResponse(success=True, message="تم جلب الفواتير بنجاح", data={'items': result})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing invoices: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/invoices/sales-grid", response_model=ApiResponse)
async def sales_grid(
    customer_id: Optional[str] = Query(None),
    branch_id: Optional[str] = Query(None),
    status_filter: Optional[str] = Query(None, alias="status"),
    from_date: Optional[str] = Query(None),
    to_date: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    """
    ورقة المبيعات السريعة — تحميل تدريجي (Lazy) لسطور الفواتير.

    قوانين الاستجابة:
      - تدفّق مسطّح: كل صف = سطر فاتورة، مع سياق فاتورته (رقم/تاريخ/حالة).
      - `editable_financial`: تُضبط False حتماً إذا كانت الفاتورة مُرحَّلة أو
        الفترة المحاسبية مقفلة ⇒ الواجهة تمنع تعديل الكمية/السعر/الخصم.
      - `editable_meta`: يبقى True للفواتير المُرحَّلة (بيان/مرجع/اسم صنف)
        لأنها تعديلات تعريفية بلا أثر مالي.
      - الإجماليات تُجمَّع **لكل عملة على حدة** ولا تُدمج أبداً.
    """
    try:
        from datetime import date as _date
        from core.domain.invoicing.value_objects import InvoiceStatus as _Status

        def _parse_date(raw: Optional[str]):
            if not raw:
                return None
            try:
                return _date.fromisoformat(raw.strip())
            except ValueError:
                raise HTTPException(status_code=400, detail=f"صيغة تاريخ غير صحيحة: {raw}")

        status_enum = None
        if status_filter and status_filter.strip().lower() not in ('', 'all', 'الكل'):
            try:
                status_enum = _Status(status_filter.strip().lower())
            except ValueError:
                raise HTTPException(status_code=400, detail=f"حالة غير معروفة: {status_filter}")

        with bootstrap.uow() as uow:
            repo = uow.invoices
            invoices = repo.list_by_filters(
                customer_id=customer_id,
                customer_branch_id=branch_id,
                status=status_enum,
                from_date=_parse_date(from_date),
                to_date=_parse_date(to_date),
                limit=limit,
                offset=offset,
                order_by="date",
                order_desc=True,
            )

            # دالة إغلاق الفترة — دفعة واحدة لكل تاريخ فريد (لا استعلام لكل سطر)
            periods = getattr(uow, 'periods', None)
            closed_cache: dict = {}

            def _period_closed(inv_date) -> bool:
                if periods is None:
                    return False
                key = inv_date
                if key in closed_cache:
                    return closed_cache[key]
                try:
                    period = periods.get_period_by_date(inv_date)
                    value = bool(period is not None and getattr(period, 'is_closed', False))
                except Exception:
                    value = False
                closed_cache[key] = value
                return value

            rows = []
            totals_by_currency: dict = {}
            needle = (search or '').strip().lower()

            for inv in invoices:
                is_posted = bool(inv.is_posted)
                period_closed = _period_closed(inv.date.date() if hasattr(inv.date, 'date') else inv.date)

                for line in inv.lines:
                    if needle:
                        haystack = f"{line.product_name} {line.product_code} {inv.number} {inv.customer_name}".lower()
                        if needle not in haystack:
                            continue

                    currency = line.currency
                    bucket = totals_by_currency.setdefault(
                        currency, {'currency': currency, 'gross': 0.0, 'discount': 0.0, 'net': 0.0, 'lines': 0}
                    )
                    bucket['gross'] += float(line.gross.amount)
                    bucket['discount'] += float(line.effective_discount.amount)
                    bucket['net'] += float(line.total.amount)
                    bucket['lines'] += 1

                    rows.append({
                        'invoice_id': str(inv.id.value) if hasattr(inv.id, 'value') else str(inv.id),
                        'invoice_number': str(inv.number) if inv.number else None,
                        'invoice_date': inv.date.isoformat() if hasattr(inv.date, 'isoformat') else str(inv.date),
                        'invoice_status': inv.status.value if hasattr(inv.status, 'value') else str(inv.status),
                        'customer_id': inv.customer_id,
                        'customer_name': inv.customer_name,
                        'branch_id': getattr(inv, 'customer_branch_id', None),
                        'branch_name': getattr(inv, 'customer_branch_name', None),
                        'line_id': line.line_id,
                        'product_code': line.product_code,
                        'product_name': line.product_name,
                        # عملة السطر إلزامية للعميل: تُعرض في الشبكة وتُعاد في
                        # طلب التعديل، وإلا افترض الخادم «USD» ورفض غيرها.
                        'currency': currency,
                        # مرجع السطر (حقل تعريفي) — يُعرض في ورقة المبيعات حتى للسطر المرحَّل
                        'reference': getattr(line, 'reference', None),
                        'quantity': float(line.quantity),
                        'unit_price': float(line.unit_price.amount),
                        'gross': float(line.gross.amount),
                        'discount_percent': float(line.discount_percent),
                        'discount_amount': float(line.effective_discount.amount),
                        'net': float(line.total.amount),
                        'notes': line.notes,
                        'is_posted': is_posted,
                        'period_closed': period_closed,
                        'editable_financial': (not is_posted) and (not period_closed),
                        'editable_meta': True,
                    })

            return ApiResponse(
                success=True,
                message="تم جلب ورقة المبيعات بنجاح",
                data={
                    'rows': rows,
                    'count': len(rows),
                    # الترقيم بوحدات الفواتير لا السطور: العميل يجب أن يزيد
                    # offset بعدد الفواتير في الصفحة وإلا كرّر/قفز سطوراً.
                    'invoices_in_page': len(invoices),
                    'limit': limit,
                    'offset': offset,
                    'has_more': len(invoices) >= limit,
                    'totals_by_currency': sorted(totals_by_currency.values(), key=lambda x: x['currency']),
                    # الإجماليات لا تُدمج بين العملات — العميل يقرأ القائمة أعلاه فقط.
                },
            )
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error loading sales grid: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/invoices", response_model=ApiResponse, status_code=HTTP_201_CREATED)
async def create_invoice(request: CreateInvoiceRequest, current_user: dict = Depends(get_current_user)):
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("invoicing.create_invoice")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.domain.invoicing.entities import Invoice, InvoiceLine
        from core.domain.invoicing.value_objects import PaymentType
        from core.domain.shared.value_objects import Money
        from decimal import ROUND_HALF_UP

        payment_type_map = {
            "cash": PaymentType.CASH,
            "credit": PaymentType.CREDIT,
            "check": PaymentType.CHECK,
            "transfer": PaymentType.TRANSFER,
        }
        ptype = payment_type_map.get(request.payment_type, PaymentType.CASH)

        with bootstrap.uow() as uow:
            invoice_repo = uow.invoices

            invoice = Invoice(
                customer_id=request.customer_id,
                customer_name=request.customer_name,
                site_id=request.site_id,
                site_name=request.site_name,
                currency=request.currency,
                payment_type=ptype,
                fund_id=request.fund_id,
                notes=request.notes or "",
                created_by=current_user["username"],
            )
            invoice.payment_currency = request.payment_currency or request.currency
            invoice.number = invoice_repo.get_next_number()

            for line in request.lines:
                qty = Decimal(str(line.get('quantity', 0)))
                price = Decimal(str(line.get('unit_price', 0)))
                if qty <= 0:
                    raise ValueError(f"Quantity must be greater than zero, got {qty}")
                if price < 0:
                    raise ValueError(f"Unit price cannot be negative, got {price}")

                curr = line.get('currency', request.currency)
                tax_rate = Decimal(str(line.get('tax_rate', 0))) if line.get('tax_rate') is not None else Decimal('0')
                is_inclusive = bool(line.get('is_tax_inclusive', False))

                inv_line = InvoiceLine(
                    product_code=line.get('product_code') or '',
                    product_name=line.get('product_name') or '',
                    quantity=qty,
                    unit_price=Money(price, curr),
                    notes=line.get('notes') or '',
                    tax_rate=tax_rate,
                    is_tax_inclusive=is_inclusive,
                )
                if tax_rate > 0:
                    if is_inclusive:
                        tax_amt = (inv_line.total.amount * (tax_rate / (Decimal('100') + tax_rate))).quantize(Decimal('0.01'), rounding=ROUND_HALF_UP)
                    else:
                        tax_amt = (inv_line.total.amount * (tax_rate / Decimal('100'))).quantize(Decimal('0.01'), rounding=ROUND_HALF_UP)
                    inv_line.tax_amount = Money(tax_amt, curr)
                invoice.add_line(inv_line)

            invoice_repo.save(invoice)
            uow.commit()

            return ApiResponse(success=True, message="تم إنشاء الفاتورة بنجاح",
                               data={'id': str(invoice.id.value), 'lines_added': len(request.lines)})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error creating invoice: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/invoices/{invoice_id}", response_model=ApiResponse)
async def get_invoice(invoice_id: str, current_user: dict = Depends(get_current_user)):
    try:
        from core.domain.invoicing.value_objects import InvoiceId
        from uuid import UUID as _UUID
        with bootstrap.uow() as uow:
            invoice = uow.invoices.get_by_id(InvoiceId(_UUID(invoice_id)))
            if not invoice:
                return ApiResponse(success=False, message="الفاتورة غير موجودة")
            data = {
                'id': str(invoice.id.value),
                'number': str(invoice.number) if invoice.number else None,
                'date': invoice.date.isoformat(),
                'customer_id': invoice.customer_id,
                'customer_name': invoice.customer_name,
                'site_id': invoice.site_id,
                'site_name': invoice.site_name,
                'currency': invoice.currency,
                'payment_currency': getattr(invoice, 'payment_currency', invoice.currency),
                'payment_type': invoice.payment_type.value if hasattr(invoice.payment_type, 'value') else str(invoice.payment_type),
                'fund_id': invoice.fund_id,
                'status': invoice.status.value if hasattr(invoice.status, 'value') else str(invoice.status),
                'subtotal': float(invoice.subtotal.amount),
                'tax_amount': float(invoice.tax_amount.amount),
                'total': float(invoice.total.amount),
                'journal_entry_id': invoice.journal_entry_id,
                'notes': invoice.notes,
                'lines': [
                    {
                        'line_id': line.line_id,
                        'product_code': line.product_code,
                        'product_name': line.product_name,
                        # مرجع السطر الإداري (لا أثر مالي)
                        'reference': getattr(line, 'reference', None),
                        'quantity': float(line.quantity),
                        'unit_price': float(line.unit_price.amount),
                        'gross': float(line.gross.amount),
                        'discount_percent': float(line.discount_percent),
                        'discount_amount': float(line.effective_discount.amount),
                        'total': float(line.total.amount),
                        'currency': line.unit_price.currency,
                        'notes': line.notes,
                    }
                    for line in invoice.lines
                ],
                'version': invoice.version,
            }
            return ApiResponse(success=True, message="تم جلب الفاتورة بنجاح", data=data)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error getting invoice: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/invoices/{invoice_id}/post", response_model=ApiResponse)
async def post_invoice(invoice_id: str, request: PostInvoiceRequest = None, current_user: dict = Depends(get_current_user)):
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("invoicing.post_invoice")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.application.invoicing.commands import PostInvoiceCommand

        if request is None:
            request = PostInvoiceRequest(force=False)

        if request.force:
            from core.application.handlers.invoicing.post_invoice_handler import PostInvoiceHandler
            with bootstrap.container.scope() as scope:
                handler = scope.resolve("post_invoice_handler")
                handler.set_force_post(True)
                command = PostInvoiceCommand(
                    invoice_id=invoice_id,
                    posted_by=current_user["username"],
                )
                result = handler.handle(command)
            return ApiResponse(success=True, message="تم ترحيل الفاتورة بنجاح", data=result)

        command_bus = bootstrap.container.resolve("command_bus")
        command = PostInvoiceCommand(
            invoice_id=invoice_id,
            posted_by=current_user["username"],
        )
        result = command_bus.dispatch(command)

        if isinstance(result, dict) and result.get('success') is False:
            if result.get('requires_confirmation'):
                return ApiResponse(
                    success=False,
                    message=result.get('message', 'تحقق من المخزون مطلوب'),
                    data={'requires_confirmation': True, 'inventory_check': result.get('inventory_check')},
                    errors=[result.get('confirmation_message', '')],
                )
            return ApiResponse(
                success=False,
                message=result.get('message', 'فشل ترحيل الفاتورة'),
                data=result,
                errors=result.get('errors') or [result.get('message', '')],
            )

        return ApiResponse(success=True, message="تم ترحيل الفاتورة بنجاح", data=result)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error posting invoice: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/invoices/{invoice_id}/lines", response_model=ApiResponse, status_code=HTTP_201_CREATED)
async def add_invoice_line(invoice_id: str, request: InvoiceLineRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("invoicing.edit_invoice")):
    try:
        from core.application.invoicing.commands import AddInvoiceLineCommand
        command_bus = bootstrap.container.resolve("command_bus")
        command = AddInvoiceLineCommand(
            invoice_id=invoice_id,
            product_code=request.product_code,
            product_name=request.product_name,
            quantity=request.quantity,
            unit_price=request.unit_price,
            currency=request.currency,
            notes=request.notes or "",
        )
        result = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إضافة السطر بنجاح", data=result)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error adding invoice line: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.patch("/api/invoices/{invoice_id}/lines/{line_id}", response_model=ApiResponse)
async def update_invoice_line(invoice_id: str, line_id: str, request: InvoiceLineRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("invoicing.edit_invoice")):
    try:
        from core.application.invoicing.commands import UpdateInvoiceLineCommand
        command_bus = bootstrap.container.resolve("command_bus")
        command = UpdateInvoiceLineCommand(
            invoice_id=invoice_id,
            line_id=line_id,
            quantity=request.quantity,
            unit_price=request.unit_price,
            notes=request.resolved_notes,
            discount_percent=request.discount_percent,
            discount_amount=(
                Decimal(str(request.discount_amount)) if request.discount_amount is not None else None
            ),
            product_name=request.product_name,
            reference=request.reference,
            updated_by=str((current_user or {}).get('user_id') or (current_user or {}).get('username') or 'system'),
        )
        result = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم تحديث السطر بنجاح", data=result)
    except (HTTPException, PermissionDeniedError):
        raise
    except (InvoiceNotFoundError, InvoiceLineNotFoundError) as e:
        # فاتورة أو سطر غير موجود ⇒ 404 صريحة. الردّ بـ200 مع success=False
        # يُوهم العميل بأن الطلب «وصل» فيعرض «تم» بدل رسالة الخطأ.
        raise HTTPException(status_code=404, detail=str(e))
    except ClosedPeriodError as e:
        # الفترة المحاسبية مقفلة ⇒ 409 (تعارض حالة) لا 200 مع success=False،
        # ولا 400 (البيانات ليست رديئة). استثناء محاسبي مخصّص لا ValueError.
        raise HTTPException(status_code=409, detail=str(e))
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    except Exception as e:
        logger.error(f"Error updating invoice line: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete("/api/invoices/{invoice_id}/lines/{line_id}", response_model=ApiResponse)
async def remove_invoice_line(invoice_id: str, line_id: str, current_user: dict = Depends(get_current_user), _auth: object = require_permission("invoicing.edit_invoice")):
    try:
        from core.application.invoicing.commands import RemoveInvoiceLineCommand
        command_bus = bootstrap.container.resolve("command_bus")
        command = RemoveInvoiceLineCommand(invoice_id=invoice_id, line_id=line_id)
        result = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم حذف السطر بنجاح", data=result)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error removing invoice line: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/invoices/{invoice_id}/cancel", response_model=ApiResponse)
async def cancel_invoice(invoice_id: str, request: CancelInvoiceRequest = None, current_user: dict = Depends(get_current_user)):
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("invoicing.cancel_invoice")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.application.invoicing.commands import CancelInvoiceCommand
        reason = request.reason if request else None
        command_bus = bootstrap.container.resolve("command_bus")
        command = CancelInvoiceCommand(
            invoice_id=invoice_id,
            reason=reason,
            cancelled_by=current_user["username"],
        )
        result = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إلغاء الفاتورة بنجاح", data=result)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error cancelling invoice: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/invoices/{invoice_id}/return", response_model=ApiResponse, status_code=HTTP_201_CREATED)
async def return_invoice(invoice_id: str, request: ReturnInvoiceRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("invoicing.return_invoice")):
    try:
        from core.application.invoicing.commands import ReturnInvoiceCommand
        command_bus = bootstrap.container.resolve("command_bus")
        command = ReturnInvoiceCommand(
            invoice_id=invoice_id,
            reason=request.reason,
            created_by=current_user["username"],
            lines=[{
                'line_id': l.line_id,
                'product_code': l.product_code,
                'product_name': l.product_name,
                'quantity': float(l.quantity),
                'unit_price': float(l.unit_price),
                'tax_rate': float(l.tax_rate),
                'tax_amount': float(l.tax_amount),
            } for l in (request.lines or [])],
        )
        result = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إنشاء فاتورة المرتجع بنجاح", data=result)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error returning invoice: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])
