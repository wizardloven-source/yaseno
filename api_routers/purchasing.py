from decimal import Decimal
from datetime import datetime
from typing import List, Optional, Dict

from fastapi import APIRouter, Depends, Query, status, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import text

from api_routers.shared import bootstrap, logger, ApiResponse, CreatePurchaseOrderRequest, get_current_user
from core.application.security.authorization import get_current_user_context
from api_routers.shared.auth_deps import require_permission

router = APIRouter(prefix="", tags=["purchasing"])


class ReceivePurchaseOrderRequest(BaseModel):
    batch_numbers: Optional[Dict[str, str]] = None
    serial_numbers: Optional[Dict[str, List[str]]] = None
    expiry_dates: Optional[Dict[str, datetime]] = None
    locations: Optional[Dict[str, str]] = None


# =============================================================================
# PURCHASE ORDERS
# =============================================================================

@router.get("/api/purchase-orders", response_model=ApiResponse)
async def list_purchase_orders(
    status_filter: Optional[str] = Query(None, alias="status"),
    limit: int = Query(100, ge=1, le=1000),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        with bootstrap.uow() as uow:
            repo = uow.purchase_orders
            from core.domain.purchasing.value_objects import PurchaseOrderStatus
            if status_filter:
                orders = repo.list_by_status(PurchaseOrderStatus(status_filter), limit=limit, offset=offset)
            else:
                orders = repo.list_by_filters(limit=limit, offset=offset)
            result = []
            for o in orders:
                result.append({
                    'id': str(o.id.value),
                    'number': str(o.number) if o.number else None,
                    'date': o.date.isoformat(),
                    'supplier_id': o.supplier_id,
                    'supplier_name': o.supplier_name,
                    'status': o.status.value if hasattr(o.status, 'value') else str(o.status),
                    'currency': o.currency,
                    'total': float(o.total.amount),
                })
            return ApiResponse(success=True, message="تم جلب أوامر الشراء بنجاح",
                               data={'items': result, 'total': len(result)})
    except Exception as e:
        logger.error(f"Error listing purchase orders: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/purchase-orders", response_model=ApiResponse, status_code=status.HTTP_201_CREATED)
async def create_purchase_order(request: CreatePurchaseOrderRequest, current_user: dict = Depends(get_current_user)):
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("purchasing.create_order")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.domain.purchasing.entities import PurchaseOrder, PurchaseLine
        from core.domain.purchasing.value_objects import PaymentTerms
        from core.domain.shared.value_objects import Money

        supplier_name = request.supplier_name or ""
        if not supplier_name:
            try:
                from core.domain.suppliers.value_objects import SupplierId
                with bootstrap.uow() as uow:
                    supplier = uow.suppliers.get_by_id(SupplierId.from_string(request.supplier_id))
                    if supplier:
                        supplier_name = supplier.name
            except Exception:
                pass

        order = PurchaseOrder(
            supplier_id=request.supplier_id,
            supplier_name=supplier_name,
            currency=request.currency,
            reference=(request.reference or "").strip(),
            notes=request.notes,
            created_by=current_user["username"],
        )
        if request.payment_terms:
            try:
                order.payment_terms = PaymentTerms(request.payment_terms)
            except ValueError:
                pass
        if request.expected_delivery_date:
            from datetime import datetime as _dt
            order.expected_delivery_date = _dt.combine(request.expected_delivery_date, _dt.min.time())
        if request.order_date:
            from datetime import datetime as _dt
            order.date = _dt.combine(request.order_date, _dt.min.time())
        for line_req in request.lines:
            line = PurchaseLine(
                product_code=line_req.product_code,
                product_name=line_req.product_name,
                quantity=line_req.quantity,
                unit_price=Money(line_req.unit_price, request.currency),
                notes=line_req.notes or "",
            )
            order.add_line(line)

        with bootstrap.uow() as uow:
            uow.purchase_orders.save(order)
            uow.commit()
        return ApiResponse(success=True, message="تم إنشاء أمر الشراء بنجاح",
                           data={'id': str(order.id.value), 'status': 'draft'})
    except Exception as e:
        logger.error(f"Error creating purchase order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/purchase-orders/{order_id}", response_model=ApiResponse)
async def get_purchase_order(order_id: str, current_user: dict = Depends(get_current_user)):
    try:
        from core.domain.purchasing.value_objects import PurchaseOrderId
        with bootstrap.uow() as uow:
            order = uow.purchase_orders.get_by_id(PurchaseOrderId.from_string(order_id))
            if not order:
                return ApiResponse(success=False, message="أمر الشراء غير موجود")
            data = {
                'id': str(order.id.value),
                'number': str(order.number) if order.number else None,
                'date': order.date.isoformat(),
                'expected_delivery_date': order.expected_delivery_date.isoformat() if order.expected_delivery_date else None,
                'supplier_id': order.supplier_id,
                'supplier_name': order.supplier_name,
                'status': order.status.value if hasattr(order.status, 'value') else str(order.status),
                'currency': order.currency,
                'payment_terms': order.payment_terms.value if hasattr(order.payment_terms, 'value') else str(order.payment_terms),
                'reference': order.reference or "",
                'notes': order.notes or "",
                'subtotal': float(order.subtotal.amount),
                'total': float(order.total.amount),
                'total_received_quantity': float(order.total_received_quantity),
                'received_percentage': float(order.received_percentage),
                'is_fully_received': order.is_fully_received,
                'journal_entry_id': order.journal_entry_id,
                'posted_at': order.posted_at.isoformat() if order.posted_at else None,
                'posted_by': order.posted_by,
                'lines': [
                    {
                        'line_id': ln.line_id,
                        'product_code': ln.product_code,
                        'product_name': ln.product_name,
                        'quantity': float(ln.quantity),
                        'unit_price': float(ln.unit_price.amount),
                        'total': float(ln.total.amount),
                        'received_quantity': float(ln.received_quantity),
                        'remaining_quantity': float(ln.remaining_quantity),
                        'notes': ln.notes or "",
                    }
                    for ln in order.lines
                ],
                'version': order.version,
            }
            return ApiResponse(success=True, message="تم جلب أمر الشراء بنجاح", data=data)
    except Exception as e:
        logger.error(f"Error getting purchase order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/purchase-orders/{order_id}", response_model=ApiResponse)
async def update_purchase_order(order_id: str, request: CreatePurchaseOrderRequest,
                                current_user: dict = Depends(get_current_user)):
    """تعديل أمر شراء ما زال مسودة.

    التعديل مسموح على المسودة وحدها: أمر مرحَّل يملك قيداً محاسبياً وحركات
    مخزون، وتغيير بنوده بعد الترحيل يترك القيد بلا مقابل.
    """
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("purchasing.create_order")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.domain.purchasing.entities import PurchaseLine
        from core.domain.purchasing.value_objects import PurchaseOrderId
        from core.domain.shared.value_objects import Money

        with bootstrap.uow() as uow:
            order = uow.purchase_orders.get_by_id(PurchaseOrderId.from_string(order_id))
            if not order:
                return ApiResponse(success=False, message="أمر الشراء غير موجود")
            if not order.is_draft:
                return ApiResponse(
                    success=False,
                    message="لا يمكن تعديل أمر شراء مُرحَّل",
                    errors=["لا يمكن تعديل أمر شراء مُرحَّل"],
                )

            order.currency = request.currency
            order.supplier_name = (request.supplier_name or order.supplier_name or "").strip()
            if request.supplier_id:
                order.supplier_id = request.supplier_id
            order.reference = (request.reference or "").strip()
            order.notes = request.notes or ""
            if request.payment_terms:
                from core.domain.purchasing.value_objects import PaymentTerms
                try:
                    order.payment_terms = PaymentTerms(request.payment_terms)
                except ValueError:
                    pass
            if request.order_date:
                from datetime import datetime as _dt
                order.date = _dt.combine(request.order_date, _dt.min.time())
            if request.expected_delivery_date:
                from datetime import datetime as _dt
                order.expected_delivery_date = _dt.combine(request.expected_delivery_date, _dt.min.time())
            else:
                order.expected_delivery_date = None

            order.clear_lines()
            for line_req in request.lines:
                order.add_line(PurchaseLine(
                    product_code=line_req.product_code,
                    product_name=line_req.product_name,
                    quantity=line_req.quantity,
                    unit_price=Money(line_req.unit_price, request.currency),
                    notes=line_req.notes or "",
                ))

            uow.purchase_orders.save(order)
            uow.commit()
            return ApiResponse(success=True, message="تم تحديث أمر الشراء بنجاح",
                               data={'id': str(order.id.value), 'status': order.status.value,
                                     'version': order.version})
    except Exception as e:
        logger.error(f"Error updating purchase order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/purchase-orders/{order_id}/cancel", response_model=ApiResponse)
async def cancel_purchase_order(order_id: str, current_user: dict = Depends(get_current_user)):
    """إلغاء مسودة أمر شراء (المُرحَّل يُعالَج بالمرتجع لا بالإلغاء)."""
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("purchasing.create_order")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.domain.purchasing.value_objects import PurchaseOrderId

        with bootstrap.uow() as uow:
            order = uow.purchase_orders.get_by_id(PurchaseOrderId.from_string(order_id))
            if not order:
                return ApiResponse(success=False, message="أمر الشراء غير موجود")
            if not order.is_draft:
                return ApiResponse(
                    success=False,
                    message="لا يمكن إلغاء أمر شراء مُرحَّل — استخدم المرتجع",
                    errors=["لا يمكن إلغاء أمر شراء مُرحَّل — استخدم المرتجع"],
                )
            order.cancel()
            uow.purchase_orders.save(order)
            uow.commit()
            return ApiResponse(success=True, message="تم إلغاء أمر الشراء",
                               data={'id': str(order.id.value), 'status': order.status.value})
    except Exception as e:
        logger.error(f"Error cancelling purchase order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/purchase-orders/{order_id}/post", response_model=ApiResponse)
async def post_purchase_order(order_id: str, current_user: dict = Depends(get_current_user)):
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("purchasing.post_order")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.application.purchasing.commands import PostPurchaseOrderCommand
        command_bus = bootstrap.container.resolve("command_bus")
        command = PostPurchaseOrderCommand(
            order_id=order_id,
            posted_by=current_user["username"],
        )
        result = command_bus.dispatch(command)

        if isinstance(result, dict) and result.get('success') is False:
            return ApiResponse(
                success=False,
                message=result.get('message', 'فشل ترحيل أمر الشراء'),
                data=result,
                errors=result.get('errors') or [result.get('message', '')],
            )
        # رسالة المعالج هي الأدق: الترحيل المتكرر يعيد success=True لكنه يوضّح
        # أن الأمر مُرحَّل مسبقاً، فلا يجوز استبدالها برسالة نجاح عامة.
        handler_message = result.get('message') if isinstance(result, dict) else None
        message = (
            handler_message
            if isinstance(handler_message, str) and handler_message.strip()
            else "تم ترحيل أمر الشراء بنجاح"
        )
        return ApiResponse(success=True, message=message, data=result)
    except Exception as e:
        logger.error(f"Error posting purchase order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/purchase-orders/{order_id}/receive", response_model=ApiResponse)
async def receive_purchase_order(order_id: str, request: ReceivePurchaseOrderRequest = None,
                                 current_user: dict = Depends(get_current_user), _auth: object = require_permission("purchasing.receive_order")):
    try:
        from core.application.purchasing.commands import ReceivePurchaseOrderCommand
        if request is None:
            request = ReceivePurchaseOrderRequest()
        command_bus = bootstrap.container.resolve("command_bus")
        command = ReceivePurchaseOrderCommand(
            order_id=order_id,
            received_by=current_user["username"],
            batch_numbers=request.batch_numbers,
            serial_numbers=request.serial_numbers,
            expiry_dates=request.expiry_dates,
            locations=request.locations,
        )
        result = command_bus.dispatch(command)

        if isinstance(result, dict) and result.get('success') is False:
            return ApiResponse(
                success=False,
                message=result.get('message', 'فشل استلام أمر الشراء'),
                data=result,
                errors=result.get('errors') or [result.get('message', '')],
            )
        data = {
            'id': getattr(result, 'id', None),
            'number': getattr(result, 'number', None),
            'status': getattr(result, 'status', None),
            'is_fully_received': result.is_fully_received if hasattr(result, 'is_fully_received') else None,
            'stock_movements': getattr(result, 'stock_movements', []),
            'lines': [
                {
                    'line_id': ln.line_id,
                    'product_code': ln.product_code,
                    'quantity': float(ln.quantity),
                    'received_quantity': float(ln.received_quantity),
                    'is_fully_received': ln.is_fully_received,
                }
                for ln in result.lines
            ],
        }
        # الاستلام الجزئي يعيد success=True أيضاً، فرسالة المعالج تحمل التمييز
        # بين «مستلم جزئياً» و«مستلم بالكامل» ولا يجوز إسقاطها.
        handler_message = result.get('message') if isinstance(result, dict) else None
        message = (
            handler_message
            if isinstance(handler_message, str) and handler_message.strip()
            else "تم استلام أمر الشراء بنجاح"
        )
        return ApiResponse(success=True, message=message, data=data)
    except Exception as e:
        logger.error(f"Error receiving purchase order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


class ReturnPurchaseOrderLineRequest(BaseModel):
    line_id: str
    product_code: str
    product_name: str
    quantity: Decimal = Field(..., gt=0)
    unit_price: Decimal = Field(..., ge=0)
    tax_rate: Decimal = Field(Decimal("0"), ge=0, le=100)
    tax_amount: Decimal = Field(Decimal("0"), ge=0)


class ReturnPurchaseOrderRequest(BaseModel):
    reason: str = Field(..., min_length=2)
    lines: Optional[List[ReturnPurchaseOrderLineRequest]] = None
    payment_terms: Optional[str] = Field(None, description="cash or net_XX to determine accounting side")


@router.post("/api/purchase-orders/{order_id}/return", response_model=ApiResponse)
async def return_purchase_order(
    order_id: str,
    request: ReturnPurchaseOrderRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("purchasing.return_order"),
):
    try:
        from core.domain.purchasing.entities import PurchaseOrder, PurchaseLine
        from core.domain.purchasing.value_objects import PurchaseOrderId
        from core.domain.shared.value_objects import Money
        from core.domain.accounting.entities import JournalEntry, JournalLine
        from core.domain.accounting.value_objects import AccountCode
        from core.domain.accounting.posting_engine import PostingEngine
        from core.application.accounting.orchestrator import AccountingOrchestrator, JournalEntryRequest
        from core.infrastructure.db.models.fund_model import FundModel
        from uuid import UUID

        with bootstrap.uow() as uow:
            repo = uow.purchase_orders
            original = repo.get_by_id(PurchaseOrderId.from_string(order_id))
            if not original:
                return ApiResponse(success=False, message="أمر الشراء غير موجود")
            if not original.is_posted:
                return ApiResponse(success=False, message="لا يمكن إنشاء مرتجع لأمر شراء غير مرحل")

            # 1. تحديد البنود المراد إرجاعها (جميع البنود إذا لم يُحدد)
            return_lines = request.lines
            if not return_lines:
                return_lines = [
                    ReturnPurchaseOrderLineRequest(
                        line_id=str(l.line_id),
                        product_code=l.product_code,
                        product_name=l.product_name,
                        quantity=l.received_quantity if hasattr(l, 'received_quantity') and l.received_quantity > 0 else l.quantity,
                        unit_price=float(l.unit_price.amount) if hasattr(l.unit_price, 'amount') else float(l.unit_price),
                        tax_rate=Decimal('0'),
                        tax_amount=Decimal('0'),
                    )
                    for l in original.lines
                ]

            # 2. التحقق من الكميات المتاحة للإرجاع
            for rl in return_lines:
                if rl.quantity <= 0:
                    return ApiResponse(success=False, message=f"الكمية يجب أن تكون أكبر من صفر للصنف {rl.product_name}")

            # 3. تحديد الحسابات المحاسبية
            payment_terms = request.payment_terms or getattr(original, 'payment_terms', 'net_30')
            is_cash_purchase = payment_terms == 'cash'

            if is_cash_purchase:
                # للدفع النقدي: استخدم صندوق الشراء أو الصندوق الرئيسي
                fund_repo = uow.funds
                default_fund = None
                try:
                    funds = fund_repo.list_all() if hasattr(fund_repo, 'list_all') else []
                    for f in funds:
                        if getattr(f, 'fund_type', '') == 'main' or getattr(f, 'is_default', False):
                            default_fund = f
                            break
                except Exception:
                    pass
                fund_account_code = getattr(default_fund, 'account_code', '1010') if default_fund else '1010'
                debit_account = AccountCode(fund_account_code)
            else:
                debit_account = AccountCode('2010')  # الموردون

            credit_inventory_account = AccountCode('1030')  # المخزون
            credit_vat_input_account = AccountCode('2120')  # ضريبة القيمة المضافة المستحقة (مدخلات)

            # 4. بناء القيد المحاكبي المزدوج
            journal_lines = []
            total_net = Decimal('0')
            total_tax = Decimal('0')
            total_return = Decimal('0')

            for rl in return_lines:
                line_net = rl.quantity * rl.unit_price
                line_tax = rl.tax_amount
                line_total = line_net + line_tax

                total_net += line_net
                total_tax += line_tax
                total_return += line_total

                # دائن: حساب المخزون / المشتريات بقيمة الصافي
                journal_lines.append({
                    "account_code": credit_inventory_account.code,
                    "debit": 0,
                    "credit": float(line_net),
                    "currency": original.currency,
                    "description": f"مرتجع مشتريات - {rl.product_name} (صافي)",
                })

                # دائن: حساب ضريبة القيمة المضافة (مدخلات) بقيمة الضريبة
                if line_tax > 0:
                    journal_lines.append({
                        "account_code": credit_vat_input_account.code,
                        "debit": 0,
                        "credit": float(line_tax),
                        "currency": original.currency,
                        "description": f"ضريبة مدخلات مرتجع - {rl.product_name}",
                    })

            # مدين: الحساب الدائن (الموردون أو الصندوق) بقيمة الإجمالية
            journal_lines.append({
                "account_code": debit_account.code,
                "debit": float(total_return),
                "credit": 0,
                "currency": original.currency,
                "description": f"مرتجع مشتريات لمورد {original.supplier_name} - {request.reason}",
            })

            # 5. التحقق من توازن القيد
            total_debit = sum(jl["debit"] for jl in journal_lines)
            total_credit = sum(jl["credit"] for jl in journal_lines)
            if abs(total_debit - total_credit) > Decimal('0.01'):
                return ApiResponse(
                    success=False,
                    message=f"القيد المحاسبي غير متوازن: المدين={total_debit} الدائن={total_credit}",
                    errors=[f"القيد غير متوازن: فرق {abs(total_debit - total_credit)}"],
                )

            # 6. إنشاء أمر الشراء المرتجع (كمسودة للمراجعة)
            return_order = PurchaseOrder(
                supplier_id=original.supplier_id,
                supplier_name=original.supplier_name,
                currency=original.currency,
                notes=f"مرتجع من أمر الشراء {original.number} - {request.reason}",
                created_by=current_user["username"],
            )
            for rl in return_lines:
                pline = PurchaseLine(
                    product_code=rl.product_code,
                    product_name=rl.product_name,
                    quantity=-rl.quantity,
                    unit_price=Money(rl.unit_price, original.currency),
                    notes=f"مرتجع - {request.reason}",
                )
                return_order.add_line(pline)

            # 7. ترحيل القيد المحاسبي عبر PostingEngine
            orchestrator = bootstrap.container.resolve("orchestrator") if hasattr(bootstrap.container, 'resolve') else None
            journal_entry_id = None

            if orchestrator:
                je_request = JournalEntryRequest(
                    entity_type="purchase_return",
                    entity_id=str(return_order.id.value),
                    description=f"قيد محاسبي لمرتجع أمر الشراء {original.number}",
                    lines=journal_lines,
                    date=original.order_date if hasattr(original, 'order_date') else datetime.now(),
                    transaction_type="purchase_return",
                    reference_id=f"PUR-RETURN-{order_id[:8]}",
                    created_by=current_user["username"],
                )
                je_result = orchestrator.create_journal_entry(request=je_request, posted_by=current_user["username"])
                if je_result.success:
                    journal_entry_id = je_result.journal_entry_id

            # 8. حفظ أمر المرتجع
            repo.save(return_order)
            uow.commit()

            # 9. إنشاء حركات مخزون صادرة لكل بند مرتجع
            try:
                from core.domain.inventory.services import StockMovementService
                from core.domain.inventory.value_objects import EntityId, StockMovementType
                stock_service = StockMovementService(uow)
                for rl in return_lines:
                    stock_service.create_movement(
                        entity=EntityId(entity_type="product", entity_id=rl.product_code),
                        quantity=-rl.quantity,
                        unit_cost=rl.unit_price,
                        currency=original.currency,
                        movement_type=StockMovementType.PURCHASE_RETURN,
                        reference_type="PurchaseReturn",
                        reference_id=str(return_order.id.value),
                        notes=f"خصم مخزون من مرتجع أمر الشراء {original.number} - {rl.product_name}",
                        created_by=current_user["username"],
                    )
            except Exception as stock_err:
                logger.warning(f"Stock movement creation warning (non-fatal): {stock_err}")

            # 10. تحديث رصيد المورد (إذا كان هناك جدول أرصدة موردين)
            try:
                supplier_balance_repo = uow.supplier_balances if hasattr(uow, 'supplier_balances') else None
                if supplier_balance_repo:
                    pass  # تحديث رصيد المورد هنا إذا وجد مستودع أرصدة الموردين
            except Exception:
                pass

        return ApiResponse(
            success=True,
            message="تم إنشاء مرتجع أمر الشراء بنجاح مع القيد المحاسبي وحركة المخزون",
            data={
                'id': str(return_order.id.value),
                'status': return_order.status.value if hasattr(return_order.status, 'value') else str(return_order.status),
                'reason': request.reason,
                'journal_entry_id': journal_entry_id,
                'total_net': float(total_net),
                'total_tax': float(total_tax),
                'total_return': float(total_return),
                'currency': original.currency,
                'lines_returned': len(return_lines),
            },
        )
    except Exception as e:
        logger.error(f"Error returning purchase order: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# M3.3 — GRN ENTRY + 3-WAY MATCHING GRID
# =============================================================================

class GrnLineRequest(BaseModel):
    product_code: str = Field(..., min_length=1)
    qty: float = Field(..., gt=0)


class CreateGrnRequest(BaseModel):
    po_number: str = Field(..., min_length=1)
    lines: List[GrnLineRequest] = Field(..., min_length=1)


@router.post("/api/grns", response_model=ApiResponse, status_code=status.HTTP_201_CREATED)
async def create_grn(request: CreateGrnRequest, current_user: dict = Depends(get_current_user)):
    """GRN entry: receive explicit quantities against a posted PO.

    Delegates to ``PurchasingFacade.receive`` which validates over-receipts,
    writes ``grn_items`` + ``stock_movements`` and posts the accrual JE
    (Dr 1030 / Cr 2110) in one UoW.
    """
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("purchasing.receive_order")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.application.purchasing.purchasing_facade import PurchasingFacade
        facade = PurchasingFacade()
        facade.ensure_schema()
        result = facade.receive(
            request.po_number,
            [{"product_code": ln.product_code, "qty": ln.qty}
             for ln in request.lines],
        )
        return ApiResponse(success=True, message="تم إنشاء إشعار استلام البضاعة",
                           data=result)
    except ValueError as e:
        return ApiResponse(success=False, message=str(e), errors=[str(e)])
    except Exception as e:
        logger.error(f"Error creating GRN: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/grns", response_model=ApiResponse)
async def list_grns(
    po_number: Optional[str] = Query(None),
    limit: int = Query(100, ge=1, le=1000),
    current_user: dict = Depends(get_current_user),
):
    """List GRN lines (newest first), optionally filtered by PO number."""
    try:
        with bootstrap.uow() as uow:
            q = ("SELECT grn_number, purchase_order_number, product_code, "
                 "product_name, ordered_quantity, received_quantity, unit_price, "
                 "extended_cost, currency, received_at, journal_entry_id "
                 "FROM grn_items")
            params: Dict[str, object] = {"lim": limit}
            if po_number:
                q += " WHERE purchase_order_number = :po"
                params["po"] = po_number
            q += " ORDER BY received_at DESC LIMIT :lim"
            rows = uow.session.execute(text(q), params).mappings().all()
            items = []
            for r in rows:
                d = dict(r)
                for k in ("ordered_quantity", "received_quantity", "unit_price",
                          "extended_cost"):
                    d[k] = float(d[k])
                d["received_at"] = (d["received_at"].isoformat()
                                    if d["received_at"] else None)
                items.append(d)
        return ApiResponse(success=True, message="تم جلب إشعارات الاستلام",
                           data={"items": items, "total": len(items)})
    except Exception as e:
        logger.error(f"Error listing GRNs: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/purchase-matching", response_model=ApiResponse)
async def purchase_matching_grid(current_user: dict = Depends(get_current_user)):
    """3-way matching grid: PO vs GRN vs supplier invoice, one row per line."""
    try:
        with bootstrap.uow() as uow:
            rows = uow.session.execute(text(
                "SELECT si.number AS invoice_number, si.supplier_name, "
                "si.match_status, si.status, po.number AS po_number, "
                "sil.product_code, sil.product_name, "
                "sil.quantity AS invoice_qty, sil.unit_price AS invoice_price, "
                "pol.quantity AS po_qty, pol.unit_price AS po_price, "
                "gri.received_quantity AS grn_qty, gri.unit_price AS grn_price "
                "FROM supplier_invoices si "
                "LEFT JOIN purchase_orders po ON po.id = si.purchase_order_id "
                "LEFT JOIN supplier_invoice_lines sil ON sil.invoice_id = si.id "
                "LEFT JOIN purchase_order_lines pol "
                "  ON pol.order_id = si.purchase_order_id "
                " AND pol.product_code = sil.product_code "
                "LEFT JOIN LATERAL ("
                "  SELECT received_quantity, unit_price FROM grn_items g "
                "  WHERE g.purchase_order_id = si.purchase_order_id "
                "    AND g.product_code = sil.product_code "
                "  ORDER BY received_at DESC LIMIT 1) gri ON true "
                "ORDER BY si.created_at DESC, sil.line_order"
            )).mappings().all()
            items = []
            for r in rows:
                d = dict(r)
                for k in ("invoice_qty", "invoice_price", "po_qty", "po_price",
                          "grn_qty", "grn_price"):
                    d[k] = float(d[k]) if d[k] is not None else None
                qty_ok = (d["po_qty"] is not None and d["grn_qty"] is not None
                          and d["invoice_qty"] is not None
                          and d["grn_qty"] == d["invoice_qty"]
                          and d["po_qty"] == d["invoice_qty"])
                price_ok = (d["po_price"] is not None and d["grn_price"] is not None
                            and d["invoice_price"] is not None
                            and d["grn_price"] == d["invoice_price"]
                            and d["po_price"] == d["invoice_price"])
                d["qty_match"] = qty_ok
                d["price_match"] = price_ok
                d["line_match"] = "matched" if (qty_ok and price_ok) else "mismatch"
                items.append(d)
        return ApiResponse(success=True, message="تم جلب جدول المطابقة الثلاثية",
                           data={"items": items, "total": len(items)})
    except Exception as e:
        logger.error(f"Error building matching grid: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


