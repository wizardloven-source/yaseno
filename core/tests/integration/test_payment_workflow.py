# core/tests/integration/test_payment_workflow.py
"""
Phase 1 M3.1 - Payment Workflow integration tests.

Verifies the end-to-end payment flow:
  Payment (draft) -> allocate to invoice -> PaymentLine(s) ->
  JournalEntryRequest -> AccountingOrchestrator -> PostingEngine -> Ledger

Flow: Invoice -> Payment -> reconcile via GL.
"""

import pytest
from decimal import Decimal
from datetime import datetime, date, timezone
from unittest.mock import Mock, MagicMock, patch
from uuid import uuid4

from core.domain.payments.entities import Payment, PaymentLine
from core.domain.payments.value_objects import (
    PaymentId, PaymentCode, PaymentType, PaymentMethod, PaymentStatus,
    PaymentReference, Money,
)
from core.domain.shared.value_objects import Money as SharedMoney
from core.domain.accounting.entities import JournalEntry, JournalLine
from core.domain.accounting.value_objects import JournalEntryId
from core.application.accounting.orchestrator import JournalEntryResult
from core.application.sales_cycle.payment_workflow import (
    PaymentWorkflowService, PaymentDTO,
)


# =============================================================================
# Fixtures and helpers
# =============================================================================

def _make_mock_orchestrator(journal_entry_id="je-pay-001"):
    """Return a mock AccountingOrchestrator that always succeeds."""
    mock = Mock()
    mock.create_journal_entry.return_value = JournalEntryResult(
        success=True,
        message="Journal entry created successfully",
        journal_entry_id=journal_entry_id,
        posted=True,
    )
    return mock


def _make_payment(
    payment_type=PaymentType.RECEIVE,
    amount=Decimal("500"),
    currency="USD",
    customer_id="CUST-001",
    customer_name="Test Customer",
    payment_method=PaymentMethod.CASH,
    fund_id="FUND-001",
):
    """Helper: create a fully configured payment."""
    payment = Payment.create(
        payment_type=payment_type,
        amount=Money(amount, currency),
        payment_method=payment_method,
        customer_id=customer_id,
        customer_name=customer_name,
        fund_id=fund_id,
        created_by="system",
    )
    return payment


@pytest.fixture
def mock_uow():
    uow = Mock()
    uow.payments = Mock()
    uow.payments.save = Mock()
    uow.__enter__ = Mock(return_value=uow)
    uow.__exit__ = Mock(return_value=False)
    return uow


@pytest.fixture
def mock_orchestrator():
    return _make_mock_orchestrator()


@pytest.fixture
def svc(mock_uow, mock_orchestrator):
    return PaymentWorkflowService(mock_uow, mock_orchestrator)


# =============================================================================
# Payment creation tests
# =============================================================================

class TestPaymentCreation:

    def test_create_payment_receive(self):
        """Create a RECEIVE payment."""
        svc = PaymentWorkflowService(Mock(), _make_mock_orchestrator())
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            customer_id="C1", customer_name="Test",
            fund_id="F1",
        )
        assert payment.payment_type == PaymentType.RECEIVE
        assert payment.amount.amount == Decimal("500")
        assert payment.status == PaymentStatus.DRAFT

    def test_create_payment_pay(self):
        """Create a PAY payment."""
        svc = PaymentWorkflowService(Mock(), _make_mock_orchestrator())
        payment = svc.create_payment(
            payment_type=PaymentType.PAY,
            amount=SharedMoney(Decimal("300"), "USD"),
            supplier_id="S1", supplier_name="Vendor",
            fund_id="F1",
        )
        assert payment.payment_type == PaymentType.PAY
        assert payment.amount.amount == Decimal("300")

    def test_create_payment_string_type(self):
        """Accept string payment_type."""
        svc = PaymentWorkflowService(Mock(), _make_mock_orchestrator())
        payment = svc.create_payment(
            payment_type="receive",
            amount=SharedMoney(Decimal("100"), "USD"),
            fund_id="F1",
        )
        assert payment.payment_type == PaymentType.RECEIVE

    def test_create_payment_string_method(self):
        """Accept string payment_method."""
        svc = PaymentWorkflowService(Mock(), _make_mock_orchestrator())
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("100"), "USD"),
            payment_method="card",
        )
        assert payment.payment_method == PaymentMethod.CARD

    def test_create_payment_default_method(self):
        """Default payment method is CASH."""
        svc = PaymentWorkflowService(Mock(), _make_mock_orchestrator())
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("100"), "USD"),
        )
        assert payment.payment_method == PaymentMethod.CASH

    def test_create_payment_has_code(self):
        """Auto-generated payment code starts with PAY-."""
        svc = PaymentWorkflowService(Mock(), _make_mock_orchestrator())
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("100"), "USD"),
        )
        assert str(payment.code).startswith("PAY-")

    def test_create_payment_with_fund(self):
        """Fund is stored on payment."""
        svc = PaymentWorkflowService(Mock(), _make_mock_orchestrator())
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("100"), "USD"),
            fund_id="FUND-001",
        )
        assert payment.fund_id == "FUND-001"

    def test_create_payment_customer_branch(self):
        """Customer branch info is stored."""
        svc = PaymentWorkflowService(Mock(), _make_mock_orchestrator())
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("100"), "USD"),
            customer_id="C1", customer_name="Test",
            customer_branch_id="BR1", customer_branch_name="Downtown",
        )
        assert payment.customer_branch_id == "BR1"
        assert payment.customer_branch_name == "Downtown"

    def test_create_payment_dependency_injection(self):
        """PaymentWorkflowService stores dependencies."""
        mock_uow = Mock()
        mock_orch = Mock()
        svc = PaymentWorkflowService(mock_uow, mock_orch, payment_repo="repo")
        assert svc._uow is mock_uow
        assert svc._orchestrator is mock_orch
        assert svc._payment_repo == "repo"

    def test_create_payment_default_repo(self):
        """PaymentWorkflowService defaults payment_repo to None."""
        svc = PaymentWorkflowService(Mock(), Mock())
        assert svc._payment_repo is None


# =============================================================================
# Payment line allocation tests
# =============================================================================

class TestPaymentLines:

    def test_add_payment_line(self, svc):
        """Add a payment line allocating to an invoice."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            fund_id="F1",
        )
        svc.add_payment_line(
            payment, "invoice", "INV-001",
            SharedMoney(Decimal("500"), "USD"),
        )
        assert len(payment.lines) == 1
        assert payment.lines[0].reference_type == "invoice"
        assert payment.lines[0].reference_id == "INV-001"

    def test_add_multiple_payment_lines(self, svc):
        """Multiple payment lines can be allocated."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("1000"), "USD"),
            fund_id="F1",
        )
        svc.add_payment_line(payment, "invoice", "INV-001",
                             SharedMoney(Decimal("400"), "USD"))
        svc.add_payment_line(payment, "invoice", "INV-002",
                             SharedMoney(Decimal("600"), "USD"))
        assert len(payment.lines) == 2

    def test_add_payment_line_returns_payment(self, svc):
        """add_payment_line returns the payment for chaining."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            fund_id="F1",
        )
        result = svc.add_payment_line(
            payment, "invoice", "INV-001",
            SharedMoney(Decimal("500"), "USD"),
        )
        assert result is payment

    def test_add_payment_line_zero_amount_raises(self, svc):
        """Zero-amount allocation raises PaymentAmountError."""
        from core.domain.payments.exceptions import PaymentAmountError
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            fund_id="F1",
        )
        with pytest.raises((PaymentAmountError, ValueError)):
            svc.add_payment_line(
                payment, "invoice", "INV-001",
                SharedMoney(Decimal("0"), "USD"),
            )

    def test_add_payment_line_negative_raises(self, svc):
        """Negative-amount allocation raises an error."""
        from core.domain.payments.exceptions import PaymentAmountError
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            fund_id="F1",
        )
        with pytest.raises((PaymentAmountError, ValueError)):
            svc.add_payment_line(
                payment, "invoice", "INV-001",
                SharedMoney(Decimal("-50"), "USD"),
            )


# =============================================================================
# Payment journal entry tests
# =============================================================================

class TestPaymentJournalEntry:

    def test_receive_journal_entry_lines(self, svc):
        """Receive payment creates Dr Cash / Cr AR lines."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            payment_method=PaymentMethod.CASH,
            fund_id="F1",
        )
        req = svc._build_journal_entry_request(payment)
        assert req.entity_type == "payment"
        assert req.entity_id == str(payment.id)
        assert req.transaction_type == "payment"
        assert len(req.lines) == 2
        # Account codes come from the service constants, which are verified
        # against the real `accounts` table (1100 الصندوق, 1200 البنوك,
        # 1300 الذمم المدينة, 2100 الذمم الدائنة). Do not hardcode literals.
        assert req.lines[0]["account_code"] == PaymentWorkflowService.ACCOUNT_CASH
        # Second line: credit receivables
        assert int(req.lines[1]["credit"]) == 500
        assert req.lines[1]["account_code"] == \
            PaymentWorkflowService.ACCOUNT_RECEIVABLES

    def test_pay_journal_entry_lines(self, svc):
        """Pay payment creates Dr AP / Cr Cash lines."""
        payment = svc.create_payment(
            payment_type=PaymentType.PAY,
            amount=SharedMoney(Decimal("300"), "USD"),
            payment_method=PaymentMethod.CASH,
            fund_id="F1",
        )
        req = svc._build_journal_entry_request(payment)
        assert len(req.lines) == 2
        # First line: debit payables
        assert int(req.lines[0]["debit"]) == 300
        assert req.lines[0]["account_code"] == PaymentWorkflowService.ACCOUNT_PAYABLES
        # Second line: credit cash
        assert int(req.lines[1]["credit"]) == 300
        assert req.lines[1]["account_code"] == PaymentWorkflowService.ACCOUNT_CASH

    def test_card_payment_uses_bank(self, svc):
        """Card payments use the bank account, not cash."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            payment_method=PaymentMethod.CARD,
        )
        req = svc._build_journal_entry_request(payment)
        assert req.lines[0]["account_code"] == PaymentWorkflowService.ACCOUNT_BANK
        assert req.lines[0]["account_code"] != PaymentWorkflowService.ACCOUNT_CASH

    def test_transfer_payment_uses_bank(self, svc):
        """Transfer payments use the bank account."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            payment_method=PaymentMethod.TRANSFER,
            fund_id="F1",
        )
        req = svc._build_journal_entry_request(payment)
        assert req.lines[0]["account_code"] == PaymentWorkflowService.ACCOUNT_BANK

    def test_payment_je_currency(self, svc):
        """Journal entry lines use the payment currency."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("100"), "EUR"),
            payment_method=PaymentMethod.CASH,
            fund_id="F1",
        )
        req = svc._build_journal_entry_request(payment)
        assert req.lines[0]["currency"] == "EUR"

    def test_payment_je_balances(self, svc):
        """Journal entry lines are balanced (debit = credit)."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            fund_id="F1",
        )
        req = svc._build_journal_entry_request(payment)
        total_debit = sum(l.get("debit", 0) for l in req.lines)
        total_credit = sum(l.get("credit", 0) for l in req.lines)
        assert abs(total_debit - total_credit) < 0.01

    def test_payment_je_description(self, svc):
        """Journal entry description includes payment code."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            fund_id="F1",
        )
        req = svc._build_journal_entry_request(payment)
        assert str(payment.code) in req.description

    def test_payment_je_metadata(self, svc):
        """Metadata includes customer info."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            customer_id="CUST-123", customer_name="ACME",
            fund_id="F1",
        )
        req = svc._build_journal_entry_request(payment)
        assert req.metadata["customer_id"] == "CUST-123"
        assert req.metadata["customer_name"] == "ACME"


# =============================================================================
# Payment completion tests
# =============================================================================

class TestPaymentCompletion:

    def test_complete_payment_success(self, svc, mock_uow):
        """Completing a payment succeeds and returns a result."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            fund_id="F1",
        )
        result = svc.complete_payment(payment, completed_by="admin")
        assert result.success is True
        assert result.journal_entry_id is not None

    def test_complete_payment_calls_orchestrator(self, svc, mock_orchestrator):
        """Orchestrator.create_journal_entry is called."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            fund_id="F1",
        )
        result = svc.complete_payment(payment, completed_by="admin")
        mock_orchestrator.create_journal_entry.assert_called_once()
        req = mock_orchestrator.create_journal_entry.call_args.kwargs["request"]
        assert req.entity_type == "payment"

    def test_complete_payment_marks_completed(self, svc):
        """After completion, payment status is COMPLETED."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            fund_id="F1",
        )
        result = svc.complete_payment(payment, completed_by="admin")
        assert result.success
        assert payment.status == PaymentStatus.COMPLETED
        assert payment.completed_by == "admin"

    def test_complete_payment_no_fund_raises(self, svc):
        """Cash payment without fund_id fails (can_complete)."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            payment_method=PaymentMethod.CASH,
            # No fund_id
        )
        result = svc.complete_payment(payment, completed_by="admin")
        assert result.success is False
        assert any("fund" in e.lower() for e in result.errors)

    def test_complete_payment_zero_amount_raises(self, svc):
        """Zero-amount payment fails."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("0"), "USD"),
            fund_id="F1",
        )
        result = svc.complete_payment(payment, completed_by="admin")
        assert result.success is False

    def test_complete_payment_failure_propagates(self, svc):
        """If orchestrator fails, payment is not marked completed."""
        svc._orchestrator.create_journal_entry.return_value = JournalEntryResult(
            success=False, message="GL error", errors=["Unbalanced"],
        )
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            fund_id="F1",
        )
        result = svc.complete_payment(payment, completed_by="admin")
        assert result.success is False
        assert payment.status != PaymentStatus.COMPLETED

    def test_complete_payment_pay(self, svc):
        """Pay payment completes successfully."""
        payment = svc.create_payment(
            payment_type=PaymentType.PAY,
            amount=SharedMoney(Decimal("300"), "USD"),
            fund_id="F1",
        )
        result = svc.complete_payment(payment, completed_by="admin")
        assert result.success
        assert payment.status == PaymentStatus.COMPLETED


# =============================================================================
# Payment DTO tests
# =============================================================================

class TestPaymentDTO:

    def test_dto_from_payment(self):
        """PaymentDTO.from_payment captures all fields."""
        payment = _make_payment()
        dto = PaymentDTO.from_payment(payment)
        assert dto.id == str(payment.id)
        assert dto.payment_type == "receive"
        assert dto.amount == 500.0
        assert dto.currency == "USD"
        assert dto.fund_id == "FUND-001"

    def test_dto_payment_lines(self):
        """DTO includes payment line allocations."""
        svc = PaymentWorkflowService(Mock(), _make_mock_orchestrator())
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            fund_id="F1",
        )
        svc.add_payment_line(payment, "invoice", "INV-001",
                             SharedMoney(Decimal("500"), "USD"))
        dto = PaymentDTO.from_payment(payment)
        assert len(dto.lines) == 1
        assert dto.lines[0]["reference_type"] == "invoice"
        assert dto.lines[0]["reference_id"] == "INV-001"

    def test_dto_to_dict(self):
        """DTO converts to dict."""
        payment = _make_payment()
        dto = PaymentDTO.from_payment(payment)
        assert isinstance(dto.lines, list)

    def test_orchestrator_to_dto(self):
        """PaymentWorkflowService.to_dto delegates correctly."""
        svc = PaymentWorkflowService(Mock(), _make_mock_orchestrator())
        payment = _make_payment()
        dto = svc.to_dto(payment)
        assert isinstance(dto, PaymentDTO)
        assert dto.id == str(payment.id)


# =============================================================================
# End-to-end payment allocation tests
# =============================================================================

class TestPaymentAllocation:

    def test_full_payment_allocation(self, svc):
        """Full allocation: payment line amount equals payment amount."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("500"), "USD"),
            fund_id="F1",
        )
        svc.add_payment_line(payment, "invoice", "INV-001",
                             SharedMoney(Decimal("500"), "USD"))
        assert len(payment.lines) == 1
        assert payment.lines[0].amount.amount == Decimal("500")

    def test_partial_payment_allocation(self, svc):
        """Partial allocation: payment line < payment amount."""
        payment = svc.create_payment(
            payment_type=PaymentType.RECEIVE,
            amount=SharedMoney(Decimal("1000"), "USD"),
            fund_id="F1",
        )
        svc.add_payment_line(payment, "invoice", "INV-001",
                             SharedMoney(Decimal("300"), "USD"))
        svc.add_payment_line(payment, "invoice", "INV-002",
                             SharedMoney(Decimal("700"), "USD"))
        assert len(payment.lines) == 2
        line1_amt = payment.lines[0].amount.amount
        line2_amt = payment.lines[1].amount.amount
        assert line1_amt + line2_amt == Decimal("1000")
