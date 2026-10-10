# core/application/sales_cycle/payment_workflow.py
"""
Payment Workflow Service - Phase 1 M3.1 Service Layer.

End-to-end flow: Payment (draft) -> allocate to invoice -> PaymentLine(s)
-> JournalEntryRequest -> AccountingOrchestrator -> PostingEngine -> Ledger

Double-entry rules:
  Receive (cash intake):  Dr Cash/Bank  Cr Accounts Receivable
  Pay (vendor payment):   Dr Accounts Payable  Cr Cash/Bank
"""

from __future__ import annotations

from dataclasses import dataclass, field
from decimal import Decimal
from typing import List, Dict, Any, Optional

from core.domain.payments.entities import Payment, PaymentLine
from core.domain.payments.value_objects import (
    PaymentId, PaymentType, PaymentMethod, PaymentStatus,
    PaymentReference, Money,
)
from core.domain.shared.value_objects import Money as SharedMoney, AccountCode

from core.application.accounting.orchestrator import (
    AccountingOrchestrator, JournalEntryRequest, JournalEntryResult,
)

import logging
logger = logging.getLogger(__name__)


@dataclass
class PaymentDTO:
    """Lightweight serialisable view of a payment."""
    id: str
    code: str
    payment_type: str
    payment_method: str
    amount: float
    currency: str
    customer_id: Optional[str]
    customer_name: Optional[str]
    status: str
    reference: Optional[str]
    fund_id: Optional[str]
    journal_entry_id: Optional[str] = None
    created_by: str = ""
    lines: List[Dict[str, Any]] = field(default_factory=list)

    @classmethod
    def from_payment(cls, payment: Payment) -> "PaymentDTO":
        return cls(
            id=str(payment.id), code=str(payment.code),
            payment_type=payment.payment_type.value,
            payment_method=payment.payment_method.value,
            amount=float(payment.amount.amount), currency=payment.currency,
            customer_id=payment.customer_id,
            customer_name=payment.customer_name,
            status=payment.status.value,
            reference=str(payment.reference) if payment.reference else None,
            fund_id=payment.fund_id, created_by=payment.created_by,
            lines=[{
                "reference_type": line.reference_type,
                "reference_id": line.reference_id,
                "amount": float(line.amount.amount),
                "notes": line.notes,
            } for line in payment.lines],
        )


class PaymentWorkflowService:
    """
    Application-level payment workflow orchestrator.

    Manages the full payment lifecycle:
      1. Create a draft payment (receive or pay)
      2. Allocate payment lines to invoices
      3. Complete the payment (posts GL entry via AccountingOrchestrator)
    """

    # System account codes.
    # Verified against the `accounts` table (source of truth), not invented:
    #   1100 الصندوق (Cash), 1200 البنوك (Bank),
    #   1300 الذمم المدينة (Receivables), 2100 الذمم الدائنة (Payables).
    # The previous 1010/1040/1020/2010 codes do not exist in this chart of
    # accounts and made the PostingEngine reject every payment journal entry
    # with "Invalid account code '1040'".
    ACCOUNT_CASH = "1100"
    ACCOUNT_BANK = "1200"
    ACCOUNT_RECEIVABLES = "1300"
    ACCOUNT_PAYABLES = "2100"

    def __init__(self, uow, accounting_orchestrator, payment_repo=None):
        self._uow = uow
        self._orchestrator = accounting_orchestrator
        self._payment_repo = payment_repo

    def create_payment(
        self, payment_type, amount, payment_method=PaymentMethod.CASH,
        customer_id=None, customer_name=None, supplier_id=None,
        supplier_name=None, fund_id=None, reference=None,
        notes="", created_by="system",
        customer_branch_id=None, customer_branch_name=None,
    ) -> Payment:
        """
        Create a draft payment aggregate.

        Args:
            payment_type: RECEIVE or PAY
            amount: Money value object
            payment_method: CASH, CARD, TRANSFER, CHECK, CREDIT
            fund_id: Required for CASH method

        Returns:
            Payment aggregate (status = DRAFT)
        """
        if isinstance(payment_type, str):
            payment_type = PaymentType(payment_type)
        if isinstance(payment_method, str):
            payment_method = PaymentMethod(payment_method)

        payment = Payment.create(
            payment_type=payment_type, amount=amount,
            payment_method=payment_method, customer_id=customer_id,
            customer_name=customer_name,
            customer_branch_id=customer_branch_id,
            customer_branch_name=customer_branch_name,
            supplier_id=supplier_id, supplier_name=supplier_name,
            fund_id=fund_id, reference=reference, notes=notes,
            created_by=created_by,
        )
        return payment

    def add_payment_line(
        self, payment, reference_type: str, reference_id: str,
        amount: SharedMoney, notes: str = "",
    ) -> Payment:
        """
        Allocate a payment to an invoice or other reference.
        """
        payment.add_line(
            reference_type=reference_type,
            reference_id=reference_id,
            amount=amount, notes=notes,
        )
        return payment

    def _build_journal_entry_request(self, payment: Payment) -> JournalEntryRequest:
        """
        Build a JournalEntryRequest from a payment.

        Receive: Dr Cash/Bank, Cr Receivables
        Pay:    Dr Payables,  Cr Cash/Bank
        """
        lines: List[Dict[str, Any]] = []
        amount = payment.amount.amount
        currency = payment.currency

        if payment.payment_method in (PaymentMethod.CARD, PaymentMethod.TRANSFER):
            cash_account = self.ACCOUNT_BANK
        else:
            cash_account = self.ACCOUNT_CASH

        if payment.payment_type == PaymentType.RECEIVE:
            lines.append({"account_code": cash_account, "debit": float(amount), "currency": currency})
            lines.append({"account_code": self.ACCOUNT_RECEIVABLES, "credit": float(amount), "currency": currency})
        else:
            lines.append({"account_code": self.ACCOUNT_PAYABLES, "debit": float(amount), "currency": currency})
            lines.append({"account_code": cash_account, "credit": float(amount), "currency": currency})

        return JournalEntryRequest(
            entity_type="payment", entity_id=str(payment.id),
            description=f"Payment {str(payment.code)} - {payment.payment_type.value} {amount} {currency}",
            lines=lines, date=payment.date, transaction_type="payment",
            created_by=payment.created_by, reference_number=str(payment.code),
            metadata={
                "payment_code": str(payment.code),
                "payment_type": payment.payment_type.value,
                "payment_method": payment.payment_method.value,
                "customer_id": payment.customer_id,
                "customer_name": payment.customer_name,
                "fund_id": payment.fund_id, "currency": currency,
            },
        )

    def complete_payment(
        self, payment: Payment, completed_by: str = "system",
    ) -> JournalEntryResult:
        """
        Complete a payment - posts the GL entry and marks as completed.
        """
        can_complete, errors = payment.can_complete()
        if not can_complete:
            return JournalEntryResult(
                success=False, message="Cannot complete payment", errors=errors,
            )

        request = self._build_journal_entry_request(payment)
        result = self._orchestrator.create_journal_entry(
            request=request, posted_by=completed_by
        )

        if result.success and result.journal_entry_id:
            # Transition through status lifecycle:
            # DRAFT -> PENDING -> APPROVED -> COMPLETED
            if payment.status.value == 'draft':
                payment.submit(completed_by)
            if payment.status.value == 'pending':
                payment.approve(completed_by)
            payment.complete(completed_by)
            if self._payment_repo and self._uow:
                try:
                    self._uow.payments.save(payment)
                except Exception as e:
                    logger.warning(f"Could not persist payment: {e}")
        return result

    def get_payment(self, payment_id: str) -> Optional[Payment]:
        if self._payment_repo:
            try:
                pid = PaymentId.from_string(payment_id)
                return self._payment_repo.get_by_id(pid)
            except (ValueError, AttributeError):
                pass
        return None

    def to_dto(self, payment: Payment) -> PaymentDTO:
        return PaymentDTO.from_payment(payment)


__all__ = ["PaymentWorkflowService", "PaymentDTO"]

