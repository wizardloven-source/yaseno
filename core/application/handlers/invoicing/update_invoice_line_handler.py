# core/application/handlers/invoicing/update_invoice_line_handler.py

"""
Update Invoice Line Handler - تحديث سطر موجود في الفاتورة

قوانين ورقة المبيعات السريعة على السطر:

1) مسودة + فترة مفتوحة  ⇒ تعديل حر، وإعادة احتساب فورية للإجماليات.
2) فترة مقفلة            ⇒ ممنوع تماماً (حتى للمسودة).
3) مرحَّلة:
   - الحقول التعريفية (اسم الصنف، المرجع، البيان) ⇒ تعديل مسموح،
     يُسجَّل في سجل التدقيق، بلا أي أثر مالي.
   - الحقول المالية/الكمية ⇒ لا تُحفظ صامتة أبداً؛ تُنتج قيد تسوية
     (فرق سعر/كمية) ذرّياً مع التعديل، ويُعاد ضبط المخزون عند تغيّر الكمية.
"""

import logging
from decimal import Decimal
from typing import Any, Dict, Optional
from uuid import UUID

from core.domain.invoicing.value_objects import InvoiceId
from core.domain.invoicing.exceptions import (
    InvoiceNotFoundError,
    InvoiceLineNotFoundError,
    CannotModifyPostedInvoiceError,
)
from core.domain.shared.value_objects import Money, AccountCode
from core.domain.accounting.interfaces import IUnitOfWork
from core.domain.accounting.exceptions import ClosedPeriodError

# ✅ أثر المخزون: تعديل كمية سطر مرحَّل يجب أن يُحرّك الرصيد الفعلي،
# لا أن يكتفي بقيد التسوية المحاسبي (قانون «أثر محاسبي ومخزوني منظّم»).
from core.domain.inventory.services import StockMovementService
from core.domain.inventory.value_objects import (
    EntityId,
    StockMovementType,
    Money as InventoryMoney,
)
from core.infrastructure.db.models.product_model import ProductModel
from sqlalchemy import select

from core.application.handlers.base_handler import BaseHandler
from core.application.security.authorization import UserContext, require_permission, Permission
from core.application.invoicing.commands import UpdateInvoiceLineCommand
from core.application.invoicing.dtos import InvoiceDTO

# ✅ تصحيح: استيراد من converters بدلاً من handlers
from core.application.invoicing.converters import invoice_to_dto

# مُطهّر JSON المركزي نفسه المستخدم في UnitOfWork — مصدر واحد للتحويل.
from core.infrastructure.db.postgres.unit_of_work import _json_safe

logger = logging.getLogger(__name__)


class UpdateInvoiceLineHandler(BaseHandler[UpdateInvoiceLineCommand, InvoiceDTO]):
    """Handler for updating an invoice line"""

    def __init__(
        self,
        uow: IUnitOfWork,
        accounting_orchestrator=None,
        posting_engine=None,
    ):
        super().__init__(uow)
        self._orchestrator = accounting_orchestrator
        self._posting_engine = posting_engine

    @require_permission(Permission.MODIFY_DRAFT)
    def handle(self, command: UpdateInvoiceLineCommand, user_context: UserContext) -> InvoiceDTO:
        with self._uow:
            invoice_repo = self._uow.invoices
            invoice_id = InvoiceId(UUID(command.invoice_id))

            invoice = invoice_repo.get_by_id(invoice_id)
            if not invoice:
                raise InvoiceNotFoundError(command.invoice_id)

            if command.quantity <= 0:
                raise ValueError(f"Quantity must be greater than zero, got {command.quantity}")

            if command.unit_price <= 0:
                raise ValueError(f"Unit price must be greater than zero, got {command.unit_price}")

            # ─── بوابة الفترة المغلقة: لا تعديل مالي على فترة مقفلة ───────
            self._assert_period_open(invoice.date.date() if hasattr(invoice.date, 'date') else invoice.date)

            # ─── تطبيع الخصم والتحقق من حدوده ────────────────────────────
            discount_percent, discount_amount = self._normalize_discount(command, invoice)

            unit_price_money = Money(command.unit_price, invoice.currency)

            # ─── لقطة مالية قبل التعديل (لحساب فرق التسوية على المرحّل) ───
            is_posted = invoice.is_posted
            before = self._line_financial_snapshot(invoice, command.line_id) if is_posted else None

            changes = invoice.update_line(
                command.line_id,
                command.quantity,
                unit_price_money,
                command.notes,
                discount_percent=discount_percent,
                discount_amount=discount_amount,
                product_name=command.product_name,
                reference=command.reference,
                allow_posted=is_posted,  # البوابة صريحة، والحارس أدناه يحمي المال
            )

            # ─── تصنيف التغيير: تعريفي فقط أم مالي؟ ──────────────────────
            financial_fields = {'quantity', 'unit_price', 'discount_amount', 'line_total'}

            # ─── تعديل مالي على فاتورة مرحّلة ⇒ قيد تسوية إلزامي ─────────
            if is_posted and changes:
                touched = set(changes.keys())
                if touched & financial_fields:
                    after = self._line_financial_snapshot(invoice, command.line_id)

                    if not self._has_money_machinery():
                        # لا محرك محاسبي متاح ⇒ لا نُسجّل تعديلاً مالياً صامتاً.
                        raise ValueError(
                            "لا يمكن تعديل سطر مرحَّل مالياً: محرك المحاسبة غير متاح لهذه العملية."
                        )

                    settlement_entry_id = self._post_settlement_entry(
                        invoice=invoice,
                        before=before,
                        after=after,
                        user_context=user_context,
                    )

                    # ✅ القانون الثاني: أثر مخزوني فعلي — لا قيد على الورق فقط.
                    # نفس المعاملة: إمّا يُكتب القيد والحركة معاً أو لا شيء.
                    try:
                        self._adjust_stock_for_quantity_delta(
                            invoice=invoice,
                            line_id=command.line_id,
                            before=before,
                            after=after,
                            user_context=user_context,
                            settlement_entry_id=settlement_entry_id,
                        )
                    except ValueError:
                        # نُبطل القيد المرحّلي غير المثبّت قبل الصعود بالخطأ،
                        # فلا يبقى أثر محاسبي معلّق بلا أثر مخزوني.
                        self._rollback()
                        raise
                else:
                    settlement_entry_id = None
            else:
                settlement_entry_id = None

            invoice_repo.save(invoice)

            logger.info(f"Line {command.line_id} updated in invoice {invoice.number} by {user_context.user_id}")

            # ─── سجل تدقيق لكل حقل تغيّر (Old/New) — ذرّي مع الحفظ ────────
            # لا تثبيت بين الحفظ والتدقيق: كان `_commit()` فاصلاً، فأي فشل في
            # الكتابة يُبقي تعديلاً مالياً مثبتاً بلا سجل (خرق للقانون السادس).
            if changes:
                self._write_audit(
                    invoice,
                    command,
                    changes,
                    user_context,
                    settlement_entry_id=settlement_entry_id,
                )

            self._commit()

            dto = invoice_to_dto(invoice)
            # إفصاح صريح: التعديل المالي على فاتورة مرحَّلة أنشأ قيد تسوية،
            # ولا يجوز أن يغيب أثره عن الاستجابة (قانون الشفافية).
            dto.settlement_entry_id = settlement_entry_id
            return dto

    # =====================================================================
    # أدوات داخلية
    # =====================================================================

    def _has_money_machinery(self) -> bool:
        """هل محرك القيود متاح فعلاً؟"""
        return self._orchestrator is not None

    def _line_financial_snapshot(self, invoice, line_id: str) -> Optional[Dict[str, Decimal]]:
        """لقطة مالية للسطر قبل/بعد التعديل لحساب الفرق."""
        for line in invoice.lines:
            if line.line_id == line_id:
                return {
                    'quantity': line.quantity,
                    'unit_price': line.unit_price.amount,
                    'gross': line.gross.amount,
                    'discount': line.effective_discount.amount,
                    'net': line.total.amount,
                    'currency': line.currency,
                    # يُلزم لربط حركة تصحيح المخزون بالصنف الصحيح.
                    'product_code': getattr(line, 'product_code', None),
                }
        return None

    def _get_accounting_settings(self) -> Dict[str, str]:
        """إعدادات الحسابات مع بدائل آمنة (نفس نمط معالج الترحيل)."""
        defaults = {
            'cash_account': '1010',
            'receivables_account': '1020',
            'revenue_account': '4010',
            'tax_payable_account': '2100',
            'cogs_account': '5010',
            'inventory_account': '1030',
        }
        try:
            from core.infrastructure.db.models.settings_model import AccountingSettingsModel
            settings = self._uow.session.query(AccountingSettingsModel).first()
            if not settings:
                return defaults
            return {
                'cash_account': getattr(settings, 'cash_account', None) or '1010',
                'receivables_account': getattr(settings, 'receivables_account', None) or '1020',
                'revenue_account': getattr(settings, 'sales_revenue_account', None) or '4010',
                'tax_payable_account': getattr(settings, 'tax_account', None) or '2100',
                'cogs_account': getattr(settings, 'cogs_account', None) or '5010',
                'inventory_account': getattr(settings, 'inventory_account', None) or '1030',
            }
        except Exception as exc:
            logger.warning(f"Accounting settings lookup failed: {exc}")
            return defaults

    def _post_settlement_entry(
        self,
        invoice,
        before: Optional[Dict[str, Decimal]],
        after: Optional[Dict[str, Decimal]],
        user_context: UserContext,
    ) -> Optional[str]:
        """
        إنشاء قيد تسوية (فرق سعر) ذرّياً مع التعديل.

        لا يمسّ قيد الفاتورة الأصلي: قيد الفاتورة يبقى كما رُحّل، وهذا قيد
        مستقل يوضّح فرق التعديل، فيبقى كشف العميل نظيفاً برصيده الصافي فقط.
        """
        if not before or not after:
            return None

        currency = after.get('currency') or invoice.currency
        delta = Decimal(after['net']) - Decimal(before['net'])

        # ─── فرق الكمية ⇒ أثر مخزون مقابل التكلفة ────────────────────
        qty_delta = Decimal(after['quantity']) - Decimal(before['quantity'])

        if delta == 0 and qty_delta == 0:
            return None

        settings = self._get_accounting_settings()
        revenue_account = AccountCode(settings['revenue_account'])
        cogs_account = AccountCode(settings['cogs_account'])
        inventory_account = AccountCode(settings['inventory_account'])

        from core.application.accounting.orchestrator import JournalEntryRequest

        lines = []

        # 1) فرق سعر البيع: مدين/دائن مقابل حساب الإيراد
        if delta != 0:
            if invoice is not None and getattr(invoice, 'payment_type', None) and str(
                getattr(invoice.payment_type, 'value', invoice.payment_type)
            ).lower() in ('cash', 'نقدي'):
                counterpart = AccountCode(settings['cash_account'])
            else:
                counterpart = AccountCode(settings['receivables_account'])

            abs_delta = abs(delta)
            if delta > 0:
                lines.append({
                    "account_code": counterpart.code,
                    "debit": float(abs_delta),
                    "currency": currency,
                })
                lines.append({
                    "account_code": revenue_account.code,
                    "credit": float(abs_delta),
                    "currency": currency,
                })
            else:
                lines.append({
                    "account_code": revenue_account.code,
                    "debit": float(abs_delta),
                    "currency": currency,
                })
                lines.append({
                    "account_code": counterpart.code,
                    "credit": float(abs_delta),
                    "currency": currency,
                })

        # 2) فرق الكمية: تكلفة البضاعة مقابل المخزون بتكلفة الفاتورة
        if qty_delta != 0 and before.get('quantity'):
            unit_cost = Decimal(before['net']) / Decimal(before['quantity'])
            cogs_delta = (abs(qty_delta) * unit_cost).quantize(Decimal('0.01'))
            if cogs_delta > 0:
                if qty_delta > 0:
                    # كمية أُضيفت ⇒ مخزون أقل وتكلفة أعلى
                    lines.append({
                        "account_code": cogs_account.code,
                        "debit": float(cogs_delta),
                        "currency": currency,
                    })
                    lines.append({
                        "account_code": inventory_account.code,
                        "credit": float(cogs_delta),
                        "currency": currency,
                    })
                else:
                    # كمية أُعيدت ⇒ مخزون أعلى وتكلفة أقل
                    lines.append({
                        "account_code": inventory_account.code,
                        "debit": float(cogs_delta),
                        "currency": currency,
                    })
                    lines.append({
                        "account_code": cogs_account.code,
                        "credit": float(cogs_delta),
                        "currency": currency,
                    })

        if len(lines) < 2:
            return None

        # ─── ربط المحرك بجلسة الـ UoW الحالية (منع deadlock بين الجلسات) ──
        orchestrator = self._orchestrator
        if hasattr(orchestrator, '_uow'):
            orchestrator._uow = self._uow

        request = JournalEntryRequest(
            entity_type="invoice",
            entity_id=str(invoice.id),
            description=f"قيد تسوية تعديل سطر مرحلة — فاتورة {invoice.number or invoice.id}",
            lines=lines,
            date=invoice.date,
            transaction_type="settlement",
            created_by=str(getattr(user_context, 'user_id', 'system')),
            reference_number=str(invoice.number) if getattr(invoice, 'number', None) else None,
            metadata={
                'invoice_number': str(invoice.number) if getattr(invoice, 'number', None) else None,
                'customer_id': invoice.customer_id,
                'customer_name': invoice.customer_name,
                'currency': currency,
                'settlement': True,
                'old_net': float(before['net']),
                'new_net': float(after['net']),
                'delta': float(delta),
                'quantity_delta': float(qty_delta),
            },
        )

        result = orchestrator.create_journal_entry(
            request=request,
            posted_by=str(getattr(user_context, 'user_id', 'system')),
            commit=False,  # ذرّي مع تعديل السطر
        )

        if not getattr(result, 'success', False):
            raise ValueError(f"فشل إنشاء قيد التسوية: {getattr(result, 'message', '')}")

        return getattr(result, 'journal_entry_id', None)

    # =====================================================================
    # أثر المخزون عند تغيّر الكمية على سطر مرحَّل
    # =====================================================================

    def _step_unit_cost(self, before: Dict[str, Decimal], invoice) -> InventoryMoney:
        """
        تكلفة الوحدة المستخدمة لتقييم حركة التصحيح.

        نشتقّها من صافي السطر قبل التعديل (تكلفة + خصم)، لأن التأثير
        المخزوني يجب أن يطابق ما سُجّل فعلاً لا سعر القائمة.
        """
        net = Decimal(str(before['net']))
        qty = Decimal(str(before['quantity']))
        currency = before.get('currency') or invoice.currency
        unit = (net / qty) if qty > 0 else Decimal('0')
        return InventoryMoney(unit.quantize(Decimal('0.01')), currency)

    def _adjust_stock_for_quantity_delta(
        self,
        invoice,
        line_id: str,
        before: Optional[Dict[str, Decimal]],
        after: Optional[Dict[str, Decimal]],
        user_context: UserContext,
        settlement_entry_id: Optional[str] = None,
    ) -> Optional[str]:
        """
        تسجيل حركة مخزون تعكس فرق الكمية على سطر مرحَّل.

        الزيادة في الكمية المباعة ⇒ حركة صادرة (ADJUSTMENT_OUT).
        النقص ⇒ حركة واردة تُعيد البضاعة (ADJUSTMENT_IN).
        تُكتب في نفس معاملة قيد التسوية، فإمّا يقع الأثران أو لا يقع شيء.
        """
        if not before or not after:
            return None

        qty_delta = Decimal(str(after['quantity'])) - Decimal(str(before['quantity']))
        if qty_delta == 0:
            return None

        stock_movements = getattr(self._uow, 'stock_movements', None)
        if stock_movements is None:
            # لا مستودع مخزون متاح ⇒ لا نُبدّل الكمية صامتين.
            raise ValueError(
                "لا يمكن تعديل كمية سطر مرحَّل: خدمة المخزون غير متاحة لهذه العملية."
            )

        product_code = after.get('product_code') or before.get('product_code')
        product = None
        try:
            product = self._uow.session.execute(
                select(ProductModel).where(ProductModel.code == product_code)
            ).scalars().first()
        except Exception as exc:
            logger.error(f"Product lookup failed for {product_code}: {exc}")

        if product is None:
            raise ValueError(
                f"لا يمكن تعديل كمية السطر: الصنف «{product_code}» غير موجود في المخزون."
            )

        service = StockMovementService(stock_movements)
        entity = EntityId(str(product.id))
        unit_cost = self._step_unit_cost(before, invoice)
        amount = abs(qty_delta)
        outflow = qty_delta > 0

        movement_type = (
            StockMovementType.ADJUSTMENT_OUT if outflow
            else StockMovementType.ADJUSTMENT_IN
        )

        note = (
            f"تصحيح كمية سطر مرحَّل — فاتورة {invoice.number or invoice.id}"
            f" ({qty_delta:+})"
        )
        if settlement_entry_id:
            note += f" · قيد التسوية {settlement_entry_id}"

        try:
            if outflow:
                movement = service.create_outbound_movement(
                    entity=entity,
                    quantity=amount,
                    unit_cost=unit_cost,
                    movement_type=movement_type,
                    reference_type="Invoice",
                    reference_id=str(invoice.id),
                    notes=note,
                    created_by=str(getattr(user_context, 'user_id', 'system')),
                )
            else:
                movement = service.create_inbound_movement(
                    entity=entity,
                    quantity=amount,
                    unit_cost=unit_cost,
                    movement_type=movement_type,
                    reference_type="Invoice",
                    reference_id=str(invoice.id),
                    notes=note,
                    created_by=str(getattr(user_context, 'user_id', 'system')),
                )
        except ValueError as exc:
            # كمية غير كافية (سالب مخزون) أو نوع حركة خاطئ ⇒ نُفصح بالعربية.
            raise ValueError(
                f"لا يمكن تعديل كمية السطر: {exc}"
            )

        logger.info(
            f"Stock correction {movement.id} for line {line_id}: "
            f"{qty_delta:+} {product_code} @ {unit_cost.amount}"
        )
        return str(movement.id)

    def _assert_period_open(self, entry_date) -> None:
        """
        منع أي تعديل مالي على فترة محاسبية مغلقة.

        القيود المرحّلة سلفاً محمية أصلاً بفحص is_posted، لكن هذا الحارس
        يُغلق ثغرة التعديل على مسودة تقع داخل فترة أُقفلت لاحقاً.
        """
        periods = getattr(self._uow, 'periods', None)
        if periods is None:
            return
        try:
            period = periods.get_period_by_date(entry_date)
        except Exception as exc:  # لا نُسقط العملية بسبب تعذّر قراءة الفترة
            logger.warning(f"Period lookup failed for {entry_date}: {exc}")
            return
        if period is not None and getattr(period, 'is_closed', False) is True:
            # استثناء محاسبي مخصّص (يُترجم إلى 409/400 في طبقة الـAPI) بدل
            # ValueError العام، توحيداً مع PostJournalEntryHandler.
            raise ClosedPeriodError(
                getattr(period, 'name', '') or 'الفترة المحاسبية',
                entry_date.isoformat() if hasattr(entry_date, 'isoformat') else str(entry_date),
            )

    def _normalize_discount(self, command: UpdateInvoiceLineCommand, invoice):
        """
        يُعيد (نسبة, مبلغ) بعد التحقق من الحدود.

        - المبلغ الصريح له الأولوية، وإلا تُشتق النسبة منه تركيبياً.
        - النسبة تُقصّ إلى 0..max_discount_percent (حين يكون الحد > 0).
        - المبلغ لا يتجاوز إجمالي السطر (تُقصّ الزيادة).
        """
        target = None
        for line in invoice.lines:
            if line.line_id == command.line_id:
                target = line
                break
        if target is None:
            # «السطر غير موجود» ليس خطأ صيغة: نرفع الاستثناء المخصّص
            # ليترجمه الراوتر إلى 404، لا 400 (402 يوهم بأن البيانات رديئة).
            raise InvoiceLineNotFoundError(command.line_id, invoice.id)

        gross = target.gross.amount
        percent = command.discount_percent
        amount = command.discount_amount

        if amount is None and percent is None:
            return None, None

        if percent is not None and percent < 0:
            raise ValueError(f"Discount percent cannot be negative, got {percent}")

        max_percent = self._max_discount_percent()
        if max_percent is not None and percent is not None and percent > max_percent:
            raise ValueError(
                f"نسبة الخصم {percent}% تتجاوز الحد المسموح {max_percent}%"
            )

        if amount is not None:
            if amount.amount < 0:
                raise ValueError(f"Discount amount cannot be negative, got {amount.amount}")
            if amount.amount > gross:
                amount = Money(gross, invoice.currency)
            return None, amount

        if gross <= 0:
            return Decimal('0'), Money.zero(invoice.currency)
        if percent > Decimal('100'):
            percent = Decimal('100')
        derived = Money(
            (gross * percent / Decimal('100')).quantize(Decimal('0.01')),
            invoice.currency,
        )
        return percent, derived

    def _max_discount_percent(self):
        """حد الخصم من الإعدادات (0 أو غياب = بلا حد)."""
        try:
            from core.config.settings import settings
            raw = getattr(settings, 'max_discount_percent', '0')
            value = Decimal(str(raw or '0'))
            return value if value > 0 else None
        except Exception:
            return None

    def _write_audit(
        self,
        invoice,
        command,
        changes,
        user_context,
        settlement_entry_id: Optional[str] = None,
    ) -> None:
        """كتابة سجل تدقيق غير قابل للتعديل من الواجهة."""
        audit = getattr(self._uow, 'audit', None)
        if audit is None:
            logger.warning("Audit repository unavailable; skipping audit log")
            return
        try:
            new_state: Dict[str, Any] = {
                'invoice_number': str(invoice.number) if getattr(invoice, 'number', None) else None,
                'line_id': command.line_id,
            }
            if settlement_entry_id:
                # يوضّح أن التعديل المالي على المرحّل أنتج قيد تسوية صريحاً
                new_state['settlement_journal_entry_id'] = settlement_entry_id

            # حارس التسلسل: القيم معرفية (InvoiceNumber/Money/Decimal) لا تُسلسل
            # إلى JSONB كما هي، وفشل الكتابة كان يُسقِط سجل التدقيق كاملاً
            # فيمرّ تعديل مالي بلا أثر — وهو خرق للقانون السادس.
            audit.log_operation(
                operation="update_invoice_line",
                entity_type="Invoice",
                entity_id=str(invoice.id.value) if hasattr(invoice.id, 'value') else str(invoice.id),
                performed_by=str(getattr(user_context, 'user_id', 'system')),
                changes=_json_safe(changes),
                new_state=_json_safe(new_state),
            )
        except Exception as exc:
            # لا نُسكِت الفشل: التعديل المالي يتطلب تدقيقاً، وغيابه يجب أن يظهر.
            logger.error(f"Failed to log audit for invoice line update: {exc}")
            raise
