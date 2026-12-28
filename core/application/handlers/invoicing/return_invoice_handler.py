# core/application/handlers/invoicing/return_invoice_handler.py

"""
Return Invoice Handler - إنشاء فاتورة مرتجع مع قيد عكسي وإعادة مخزون
"""

import logging
from uuid import UUID
from decimal import Decimal

from core.domain.invoicing.value_objects import InvoiceId
from core.domain.invoicing.entities import Invoice, InvoiceLine
from core.domain.invoicing.exceptions import InvoiceNotFoundError
from core.domain.accounting.interfaces import IUnitOfWork
from core.domain.accounting.services import PostingEngine
from core.domain.shared.value_objects import AccountCode, Money
from core.domain.accounting.entities import JournalEntry, JournalLine
from core.domain.inventory.services import StockMovementService
from core.domain.inventory.entities import StockMovementType

from core.application.handlers.base_handler import BaseHandler
from core.application.security.authorization import UserContext, require_permission, Permission
from core.application.invoicing.commands import ReturnInvoiceCommand
from core.application.invoicing.dtos import InvoiceDTO
from core.application.invoicing.converters import invoice_to_dto

logger = logging.getLogger(__name__)


class ReturnInvoiceHandler(BaseHandler[ReturnInvoiceCommand, InvoiceDTO]):
    """معالج إنشاء فاتورة مرتجع — يُنشئ قيد عكسي ويُعيد المخزون"""
    
    def __init__(
        self, 
        uow: IUnitOfWork, 
        posting_engine: PostingEngine = None, 
        stock_service: StockMovementService = None
    ):
        super().__init__(uow)
        self._posting_engine = posting_engine
        self._stock_service = stock_service
    
    def _get_accounting_settings(self) -> dict:
        try:
            from core.infrastructure.db.models.settings_model import AccountingSettingsModel
            settings = self._uow.session.query(AccountingSettingsModel).first()
            if settings:
                return {
                    'cash_account': getattr(settings, 'cash_account', '1010'),
                    'receivables_account': getattr(settings, 'receivables_account', '1020'),
                    'revenue_account': getattr(settings, 'revenue_account', '4010'),
                    'tax_payable_account': getattr(settings, 'tax_payable_account', '2100'),
                    'cogs_account': getattr(settings, 'cogs_account', '5010'),
                    'inventory_account': getattr(settings, 'inventory_account', '1030'),
                    'fund_id': getattr(settings, 'default_fund_id', None),
                }
        except Exception as e:
            logger.warning(f"Error loading accounting settings from DB: {e}")
        return {
            'cash_account': '1010', 'receivables_account': '1020',
            'revenue_account': '4010', 'tax_payable_account': '2100',
            'cogs_account': '5010', 'inventory_account': '1030',
            'fund_id': None,
        }
    
    @require_permission(Permission.MODIFY_DRAFT)
    def handle(self, command: ReturnInvoiceCommand, user_context: UserContext) -> InvoiceDTO:
        with self._uow:
            invoice_repo = self._uow.invoices
            invoice_id = InvoiceId(UUID(command.invoice_id))
            
            invoice = invoice_repo.get_by_id(invoice_id)
            if not invoice:
                raise InvoiceNotFoundError(command.invoice_id)
            
            if not invoice.is_posted:
                raise ValueError("لا يمكن إنشاء مرتجع لفاتورة غير مرحلة")
            
            settings = self._get_accounting_settings()
            
            # 1. تحديد البنود المراد إرجاعها (جميع البنود إذا لم يُحدد Partials)
            return_lines = command.lines
            if not return_lines:
                # إرجاع كامل الفاتورة
                return_lines = [
                    {
                        'line_id': str(getattr(l, 'line_id', '')),
                        'product_code': l.product_code,
                        'product_name': l.product_name,
                        'quantity': float(l.quantity),
                        'unit_price': float(l.unit_price.amount) if hasattr(l.unit_price, 'amount') else float(l.unit_price),
                        'tax_rate': float(l.tax_rate) if hasattr(l, 'tax_rate') else 0,
                        'tax_amount': float(l.tax_amount.amount) if hasattr(l, 'tax_amount') and hasattr(l.tax_amount, 'amount') else 0,
                    }
                    for l in invoice.lines
                ]

            # 2. إنشاء فاتورة مرتجع بكميات سالبة للبند المختار فقط
            from core.domain.invoicing.value_objects import PaymentType
            
            return_invoice = Invoice(
                customer_id=invoice.customer_id,
                customer_name=invoice.customer_name,
                site_id=invoice.site_id,
                site_name=invoice.site_name,
                currency=invoice.currency,
                payment_type=PaymentType.CASH,
                notes=f"مرتجع من فاتورة {invoice.number} - {command.reason}",
                created_by=user_context.user_id
            )
            
            # مطابقة البنود المختارة مع بنود الفاتورة الأصلية
            original_lines_map = {}
            for l in invoice.lines:
                lid = str(getattr(l, 'line_id', ''))
                original_lines_map[lid] = l
            
            for rl in return_lines:
                lid = rl.get('line_id', '')
                orig_line = original_lines_map.get(lid)
                if orig_line:
                    qty = Decimal(str(rl.get('quantity', 0)))
                    line_copy = InvoiceLine(
                        product_code=orig_line.product_code,
                        product_name=orig_line.product_name,
                        quantity=-qty,
                        unit_price=Money(Decimal(str(rl.get('unit_price', 0))), invoice.currency),
                        notes=f"مرتجع - {command.reason}",
                    )
                    if rl.get('tax_amount'):
                        line_copy.tax_amount = Money(-Decimal(str(rl.get('tax_amount', 0))), invoice.currency)
                    if rl.get('tax_rate'):
                        line_copy.tax_rate = Decimal(str(rl.get('tax_rate', 0)))
                    return_invoice.add_line(line_copy)

            # 3. إنشاء قيد محاسبي عكسي (عكس الفاتورة الأصلية للمبالغ المرتجعة فقط)
            revenue_account = AccountCode(settings.get('revenue_account', '4010'))
            tax_payable_account = AccountCode(settings.get('tax_payable_account', '2100'))
            cogs_account = AccountCode(settings.get('cogs_account', '5010'))
            inventory_account = AccountCode(settings.get('inventory_account', '1030'))

            credit_account = None
            if invoice.payment_type == PaymentType.CASH:
                if invoice.fund_id:
                    from core.domain.funds.value_objects import FundId
                    fund = self._uow.funds.get_by_id(FundId.from_string(str(invoice.fund_id)))
                    if fund and hasattr(fund, 'account_code') and fund.account_code:
                        credit_account = AccountCode(str(fund.account_code))
                if not credit_account:
                    credit_account = AccountCode(settings.get('cash_account', '1010'))
            else:
                credit_account = AccountCode(settings.get('receivables_account', '1020'))

            reverse_lines = []
            total_net_return = Decimal('0')
            total_tax_return = Decimal('0')
            
            # صافي قيمة البضاعة المرتجعة على حساب الإيرادات/مردودات المبيعات
            for rl in return_lines:
                qty = Decimal(str(rl.get('quantity', 0)))
                unit_price = Decimal(str(rl.get('unit_price', 0)))
                line_net = qty * unit_price
                line_tax = Decimal(str(rl.get('tax_amount', 0)))
                
                total_net_return += line_net
                total_tax_return += line_tax
                
                reverse_lines.append(JournalLine(
                    account_code=revenue_account,
                    debit=Money(line_net, invoice.currency),
                    credit=Money.zero(invoice.currency),
                ))

            # قيمة الضريبة على حساب ضريبة القيمة المضافة المستحقة (مدين لعكس الدائن الأصلي)
            if total_tax_return and total_tax_return > 0:
                reverse_lines.append(JournalLine(
                    account_code=tax_payable_account,
                    debit=Money(total_tax_return, invoice.currency),
                    credit=Money.zero(invoice.currency),
                ))

            # الطرف الدائن: الصندوق الفعلي أو العملاء بإجمالي المبلغ المرتجع (الصافي + الضريبة)
            total_val = total_net_return + total_tax_return
            reverse_lines.append(JournalLine(
                account_code=credit_account,
                debit=Money.zero(invoice.currency),
                credit=Money(total_val, invoice.currency),
            ))
            
            # عكس تكلفة البضاعة المباعة للمرتجع فقط
            for rl in return_lines:
                qty = Decimal(str(rl.get('quantity', 0)))
                unit_cost = Decimal(str(rl.get('unit_cost', rl.get('unit_price', 0))))
                cost_total = qty * unit_cost
                if cost_total > 0:
                    reverse_lines.append(JournalLine(
                        account_code=cogs_account,
                        debit=Money.zero(invoice.currency),
                        credit=Money(cost_total, invoice.currency),
                    ))
                    reverse_lines.append(JournalLine(
                        account_code=inventory_account,
                        debit=Money(cost_total, invoice.currency),
                        credit=Money.zero(invoice.currency),
                    ))
            
            # 3. ترحيل القيد العكسي عبر PostingEngine
            if self._posting_engine:
                entry_date = getattr(invoice, 'date', None) or getattr(invoice, 'invoice_date', None) or datetime.now(timezone.utc)
                journal_entry = JournalEntry(
                    date=entry_date,
                    description=f"قيد عكسي لمرتجع فاتورة {invoice.number}"
                )
                for rl in reverse_lines:
                    journal_entry.add_line(rl)
                
                engine = self._posting_engine
                engine._journal_repo = self._uow.journal_entries
                engine._ledger_repo = self._uow.ledger
                engine._period_repo = self._uow.periods
                engine._account_repo = self._uow.accounts
                engine._uow = self._uow
                
                post_result = engine.post(journal_entry, user_context.user_id, commit=False)
                # عقد القيد المزدوج: لا يُقبل مرتجع بلا قيد عكسي مُرحَّل فعلاً.
                if not getattr(post_result, "success", False):
                    raise ValueError(
                        "فشل ترحيل القيد العكسي للمرتجع: "
                        f"{getattr(post_result, 'message', '') or 'بدون رسالة'}"
                    )
            
            # 4. إعادة المخزون (حركة واردة) للمنتجات المرتجعة فقط
            if self._stock_service:
                for rl in return_lines:
                    qty = Decimal(str(rl.get('quantity', 0)))
                    unit_cost = Decimal(str(rl.get('unit_cost', rl.get('unit_price', 0))))
                    product_code = rl.get('product_code', '')
                    self._stock_service.create_inbound_movement(
                        entity=UUID(product_code) if product_code else UUID(str(command.invoice_id)),
                        quantity=qty,
                        unit_cost=unit_cost,
                        currency=invoice.currency,
                        movement_type=StockMovementType.SALES_RETURN,
                        reference_type="InvoiceReturn",
                        reference_id=str(return_invoice.id) if hasattr(return_invoice, 'id') else str(command.invoice_id),
                        notes=f"إعادة مخزون من مرتجع فاتورة {invoice.number} - {rl.get('product_name', '')}",
                        created_by=user_context.user_id
                    )
            
            invoice_repo.save(return_invoice)
            self._commit()
            
            logger.info(f"✅ Return invoice {return_invoice.number} created from {invoice.number} by {user_context.user_id}")
            
            return invoice_to_dto(return_invoice)