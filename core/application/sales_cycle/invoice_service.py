# core/application/sales_cycle/invoice_service.py
"""
Invoice Orchestrator - Phase 1 M3.1 Service Layer.

End-to-end flow: Invoice (draft) -> JournalEntryRequest ->
AccountingOrchestrator -> PostingEngine -> Ledger
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import date
from decimal import Decimal
from typing import List, Dict, Any, Optional
from uuid import UUID

from core.domain.invoicing.entities import Invoice, InvoiceLine
from core.domain.invoicing.value_objects import InvoiceId, InvoiceNumber, PaymentType
from core.domain.shared.value_objects import Money, AccountCode

from core.application.accounting.orchestrator import (
    AccountingOrchestrator, JournalEntryRequest, JournalEntryResult,
)

import logging
logger = logging.getLogger(__name__)


@dataclass
class InvoiceDTO:
    """Lightweight serialisable view of an invoice."""
    id: str
    number: str
    customer_id: str
    customer_name: str
    currency: str
    payment_type: str
    subtotal: float
    tax_amount: float
    total: float
    status: str
    journal_entry_id: Optional[str] = None
    posted_at: Optional[str] = None
    posted_by: Optional[str] = None
    lines: List[Dict[str, Any]] = field(default_factory=list)

    @classmethod
    def from_invoice(cls, invoice: Invoice) -> "InvoiceDTO":
        return cls(
            id=str(invoice.id),
            number=str(invoice.number) if invoice.number else "",
            customer_id=invoice.customer_id,
            customer_name=invoice.customer_name,
            currency=invoice.currency,
            payment_type=invoice.payment_type.value,
            subtotal=float(invoice.subtotal.amount),
            tax_amount=float(invoice.tax_amount.amount),
            total=float(invoice.total_with_tax.amount),
            status=invoice.status.value,
            journal_entry_id=invoice.journal_entry_id,
            posted_at=invoice.posted_at.isoformat() if invoice.posted_at else None,
            posted_by=invoice.posted_by,
            lines=[{
                "product_code": line.product_code,
                "product_name": line.product_name,
                "quantity": float(line.quantity),
                "unit_price": float(line.unit_price.amount),
                "tax_rate": float(line.tax_rate),
                "tax_amount": float(line.tax_amount.amount),
                "total": float(line.total.amount),
            } for line in invoice.lines],
        )


class InvoiceOrchestrator:
    """
    Orchestates invoice creation, journal-entry generation, and posting.

    Design: holds no database session itself - receives an IUnitOfWork
    (injected) and delegates GL work to AccountingOrchestrator.
    """

    # Defaults verified against the `accounts` table (source of truth):
    #   1100 الصندوق (Cash), 1300 الذمم المدينة (Receivables),
    #   4010 إيرادات المبيعات (Revenue), 2200 الضرائب المستحقة,
    #   2220 ضريبة مدخلات قابلة للخصم.
    # 1010 does not exist in this chart of accounts.
    DEFAULT_ACCOUNTS = {
        "cash": "1100", "receivables": "1300", "revenue": "4010",
        "tax_payable": "2200", "tax_receivable": "2220",
    }

    def __init__(self, uow, accounting_orchestrator, invoice_repo=None):
        self._uow = uow
        self._orchestrator = accounting_orchestrator
        self._invoice_repo = invoice_repo

    def create_invoice(
        self, customer_id: str, customer_name: str, currency: str = "USD",
        payment_type=PaymentType.CREDIT, lines=None, invoice_number=None,
        customer_tax_number=None, site_id=None, site_name=None,
        fund_id=None, is_tax_inclusive=False, created_by="system", notes="",
    ) -> Invoice:
        """Create a draft invoice with accounting settings configured."""
        if isinstance(payment_type, str):
            payment_type = PaymentType(payment_type)

        invoice = Invoice.create(
            customer_id=customer_id, customer_name=customer_name,
            currency=currency, payment_type=payment_type, site_id=site_id,
            site_name=site_name, fund_id=fund_id,
            customer_tax_number=customer_tax_number,
            is_tax_inclusive=is_tax_inclusive, created_by=created_by, notes=notes,
        )
        if invoice_number:
            invoice.number = InvoiceNumber(invoice_number)

        invoice.set_accounting_settings(
            cash_account=AccountCode(self.DEFAULT_ACCOUNTS["cash"]),
            receivables_account=AccountCode(self.DEFAULT_ACCOUNTS["receivables"]),
            revenue_account=AccountCode(self.DEFAULT_ACCOUNTS["revenue"]),
            tax_payable_account=AccountCode(self.DEFAULT_ACCOUNTS["tax_payable"]),
            tax_receivable_account=AccountCode(self.DEFAULT_ACCOUNTS["tax_receivable"]),
        )

        if lines:
            for ld in lines:
                line = InvoiceLine(
                    product_code=ld["product_code"],
                    product_name=ld.get("product_name", ld["product_code"]),
                    quantity=Decimal(str(ld.get("quantity", 1))),
                    unit_price=Money(
                        Decimal(str(ld["unit_price"])),
                        ld.get("currency", currency),
                    ),
                    tax_rate=Decimal(str(ld.get("tax_rate", 0))),
                    tax_amount=Money(
                        Decimal(str(ld.get("tax_amount", 0))), currency,
                    ),
                    notes=ld.get("notes", ""),
                )
                invoice.add_line(line)
                ta = Decimal(str(ld.get("tax_amount", 0)))
                if ta > 0:
                    invoice.tax_amount = Money(
                        invoice.tax_amount.amount + ta, currency
                    )
        return invoice

    def post_invoice(
        self, invoice: Invoice, posted_by="system", force=False,
    ) -> JournalEntryResult:
        """
        Post invoice through the accounting pipeline:
            Invoice -> JournalEntryRequest -> AccountingOrchestrator
            -> PostingEngine -> Ledger
        """
        if invoice.is_posted:
            return JournalEntryResult(
                success=True, message="Invoice already posted",
                journal_entry_id=invoice.journal_entry_id, posted=True,
            )
        if len(invoice.lines) == 0:
            return JournalEntryResult(
                success=False, message="Cannot post invoice with no lines",
                errors=["Invoice has no line items"],
            )

        # Ensure the invoice has a number BEFORE building the journal entry.
        # The number is assigned by the repository on first save; posting an
        # un-persisted invoice used to produce a journal entry with
        # reference_number=None, i.e. a GL row with no traceable link back to
        # the document it came from.
        if not invoice.number and self._invoice_repo and self._uow:
            try:
                self._uow.invoices.save(invoice)
            except Exception as e:
                logger.warning(f"Could not persist invoice before posting: {e}")

        je_lines = invoice.to_journal_entry_lines()
        lines: List[Dict[str, Any]] = []
        for entry in je_lines:
            account_code, debit, credit, curr = entry
            lines.append({
                "account_code": str(account_code),
                "debit": float(debit),
                "credit": float(credit),
                "currency": curr,
            })

        request = JournalEntryRequest(
            entity_type="invoice", entity_id=str(invoice.id),
            description=invoice.generate_journal_entry_description(),
            lines=lines, date=invoice.date, transaction_type="sales",
            created_by=invoice.created_by or posted_by,
            reference_number=str(invoice.number) if invoice.number else None,
            metadata={
                "invoice_number": str(invoice.number) if invoice.number else None,
                "customer_id": invoice.customer_id,
                "customer_name": invoice.customer_name,
                "payment_type": invoice.payment_type.value,
                "currency": invoice.currency,
                "fund_id": invoice.fund_id,
            },
        )

        result = self._orchestrator.create_journal_entry(
            request=request, posted_by=posted_by
        )

        if result.success and result.journal_entry_id:
            invoice.post(
                posted_by=posted_by,
                journal_entry_id=result.journal_entry_id,
            )
            if self._invoice_repo and self._uow:
                try:
                    self._uow.invoices.save(invoice)
                except Exception as e:
                    logger.warning(f"Could not persist invoice: {e}")
        return result

    def get_invoice(self, invoice_id: str) -> Optional[Invoice]:
        if self._invoice_repo:
            try:
                return self._invoice_repo.get_by_id(InvoiceId(UUID(invoice_id)))
            except (ValueError, ImportError):
                return None
        return None

    def to_dto(self, invoice: Invoice) -> InvoiceDTO:
        return InvoiceDTO.from_invoice(invoice)


__all__ = ["InvoiceOrchestrator", "InvoiceDTO"]
