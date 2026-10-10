# core/tests/integration/test_sales_invoice.py
"""
Phase 1 M3.1 — Invoice -> JournalEntry integration tests.

Verifies the end-to-end invoice flow:
  Invoice aggregate -> to_journal_entry_lines() -> JournalEntryRequest
  -> AccountingOrchestrator.create_journal_entry() -> PostingEngine.post()

Tests run without a database by using mock repositories and a
mock orchestrator that simulates successful posting.
"""

import pytest
from decimal import Decimal
from datetime import datetime, date, timezone
from unittest.mock import Mock, MagicMock, PropertyMock
from uuid import uuid4

from core.domain.invoicing.entities import Invoice, InvoiceLine
from core.domain.invoicing.value_objects import (
    InvoiceId, InvoiceNumber, InvoiceStatus, PaymentType,
)
from core.domain.shared.value_objects import Money, AccountCode
from core.application.accounting.orchestrator import JournalEntryResult, JournalEntryRequest
from core.application.sales_cycle.invoice_service import (
    InvoiceOrchestrator, InvoiceDTO,
)


# =============================================================================
# Fixtures
# =============================================================================

def _make_mock_orchestrator(journal_entry_id="je-test-001"):
    """Return a mock AccountingOrchestrator that always succeeds."""
    mock = Mock()
    mock.create_journal_entry.return_value = JournalEntryResult(
        success=True,
        message="Journal entry created successfully",
        journal_entry_id=journal_entry_id,
        posted=True,
    )
    return mock


def _make_invoice(
    payment_type=PaymentType.CREDIT,
    currency="USD",
    customer_id="CUST-001",
    customer_name="Test Customer",
    invoice_number="INV-001",
):
    """Helper: create a fully configured invoice with one line."""
    invoice = Invoice.create(
        customer_id=customer_id,
        customer_name=customer_name,
        currency=currency,
        payment_type=payment_type,
    )
    invoice.number = InvoiceNumber(invoice_number)
    invoice.set_accounting_settings(
        cash_account=AccountCode("1010"),
        receivables_account=AccountCode("1020"),
        revenue_account=AccountCode("4010"),
        tax_payable_account=AccountCode("2100"),
        tax_receivable_account=AccountCode("2110"),
    )
    line = InvoiceLine(
        product_code="PROD-001",
        product_name="Test Product",
        quantity=Decimal("2"),
        unit_price=Money(Decimal("100"), currency),
        tax_rate=Decimal("0"),
        tax_amount=Money(Decimal("0"), currency),
    )
    invoice.add_line(line)
    return invoice


@pytest.fixture
def mock_uow():
    """Mock UoW with invoice_repo."""
    uow = Mock()
    uow.invoices = Mock()
    uow.invoices.save = Mock()
    uow.__enter__ = Mock(return_value=uow)
    uow.__exit__ = Mock(return_value=False)
    return uow


@pytest.fixture
def mock_orchestrator():
    return _make_mock_orchestrator()


@pytest.fixture
def svc(mock_uow, mock_orchestrator):
    return InvoiceOrchestrator(mock_uow, mock_orchestrator)


# =============================================================================
# Invoice creation tests
# =============================================================================

class TestInvoiceCreation:

    def test_create_invoice_basic(self):
        """InvoiceOrchestrator.create_invoice returns a draft Invoice."""
        svc = InvoiceOrchestrator(Mock(), _make_mock_orchestrator())
        invoice = svc.create_invoice(
            customer_id="CUST1", customer_name="Test Co",
            currency="USD", payment_type=PaymentType.CREDIT,
            invoice_number="INV-001",
        )
        assert invoice is not None
        assert invoice.status == InvoiceStatus.DRAFT
        assert invoice.customer_id == "CUST1"
        assert invoice.customer_name == "Test Co"
        assert invoice.currency == "USD"

    def test_create_invoice_default_payment_type(self):
        """Default payment type is CREDIT (accounts receivable)."""
        svc = InvoiceOrchestrator(Mock(), _make_mock_orchestrator())
        invoice = svc.create_invoice("C1", "Customer One")
        assert invoice.payment_type == PaymentType.CREDIT

    def test_create_invoice_with_string_payment_type(self):
        """Accept string payment type and convert to enum."""
        svc = InvoiceOrchestrator(Mock(), _make_mock_orchestrator())
        invoice = svc.create_invoice("C1", "C1", payment_type="cash")
        assert invoice.payment_type == PaymentType.CASH

    def test_create_invoice_with_lines(self):
        """Invoice has correct line count and totals."""
        svc = InvoiceOrchestrator(Mock(), _make_mock_orchestrator())
        invoice = svc.create_invoice(
            customer_id="C1", customer_name="C1",
            lines=[
                {"product_code": "P1", "product_name": "Widget",
                 "quantity": 2, "unit_price": 50, "tax_amount": 0},
                {"product_code": "P2", "product_name": "Gadget",
                 "quantity": 1, "unit_price": 30, "tax_amount": 0},
            ],
        )
        assert len(invoice.lines) == 2
        assert invoice.subtotal.amount == Decimal("130")

    def test_create_invoice_sets_number(self):
        """Invoice number is set when provided."""
        svc = InvoiceOrchestrator(Mock(), _make_mock_orchestrator())
        invoice = svc.create_invoice("C1", "C1", invoice_number="INV-2024-001")
        assert str(invoice.number) == "INV-2024-001"

    def test_create_invoice_accounting_settings_configured(self):
        """Accounting settings are configured after creation."""
        svc = InvoiceOrchestrator(Mock(), _make_mock_orchestrator())
        invoice = svc.create_invoice(
            "C1", "C1",
            lines=[{"product_code": "P1", "unit_price": 100, "quantity": 1}],
        )
        # Should not raise when calling to_journal_entry_lines
        lines = invoice.to_journal_entry_lines()
        assert len(lines) >= 2

    def test_create_invoice_tax_accumulation(self):
        """Tax amounts from lines accumulate into invoice.tax_amount."""
        svc = InvoiceOrchestrator(Mock(), _make_mock_orchestrator())
        invoice = svc.create_invoice(
            "C1", "C1",
            lines=[
                {"product_code": "P1", "unit_price": 100, "quantity": 1, "tax_amount": 10},
                {"product_code": "P2", "unit_price": 50, "quantity": 2, "tax_amount": 0},
            ],
        )
        assert invoice.tax_amount.amount == Decimal("10")

    def test_create_invoice_multiple_currencies_per_line(self):
        """Lines can have different currencies."""
        svc = InvoiceOrchestrator(Mock(), _make_mock_orchestrator())
        invoice = svc.create_invoice(
            "C1", "C1", currency="USD",
            lines=[
                {"product_code": "P1", "unit_price": 100, "quantity": 1, "currency": "USD"},
                {"product_code": "P2", "unit_price": 50, "quantity": 1, "currency": "EUR"},
            ],
        )
        assert invoice.currency == "USD"
        assert len(invoice.lines) == 2

    def test_invoice_orchestrator_dependency_injection(self):
        """InvoiceOrchestrator stores uow and orchestrator."""
        mock_uow = Mock()
        mock_orch = Mock()
        svc = InvoiceOrchestrator(mock_uow, mock_orch, invoice_repo="repo")
        assert svc._uow is mock_uow
        assert svc._orchestrator is mock_orch
        assert svc._invoice_repo == "repo"

    def test_invoice_orchestrator_default_invoice_repo(self):
        """InvoiceOrchestrator defaults invoice_repo to None."""
        svc = InvoiceOrchestrator(Mock(), Mock())
        assert svc._invoice_repo is None


# =============================================================================
# Invoice -> Journal Entry tests
# =============================================================================

class TestInvoiceToJournalEntry:

    def test_invoice_je_lines_cash_sale(self):
        """Cash sale: Dr Cash (1010), Cr Revenue (4010)."""
        invoice = Invoice.create("C1", "Test", currency="USD", payment_type=PaymentType.CASH)
        invoice.number = InvoiceNumber("INV-001")
        invoice.set_accounting_settings(
            cash_account=AccountCode("1010"), receivables_account=AccountCode("1020"),
            revenue_account=AccountCode("4010"), tax_payable_account=AccountCode("2100"),
            tax_receivable_account=AccountCode("2110"),
        )
        invoice.add_line(InvoiceLine(
            product_code="P1", product_name="Product",
            quantity=Decimal("2"), unit_price=Money(Decimal("100"), "USD"),
        ))
        lines = invoice.to_journal_entry_lines()
        # First line: debit (cash)
        assert str(lines[0][0]) == "1010"
        assert lines[0][1] == Decimal("200")  # debit
        assert lines[0][2] == Decimal("0")     # credit
        assert lines[0][3] == "USD"
        # Second line: credit (revenue)
        assert str(lines[1][0]) == "4010"
        assert lines[1][1] == Decimal("0")     # debit
        assert lines[1][2] == Decimal("200")    # credit

    def test_invoice_je_lines_credit_sale(self):
        """Credit sale: Dr AR (1020), Cr Revenue (4010)."""
        invoice = Invoice.create("C1", "Test", currency="USD", payment_type=PaymentType.CREDIT)
        invoice.number = InvoiceNumber("INV-001")
        invoice.set_accounting_settings(
            cash_account=AccountCode("1010"), receivables_account=AccountCode("1020"),
            revenue_account=AccountCode("4010"), tax_payable_account=AccountCode("2100"),
            tax_receivable_account=AccountCode("2110"),
        )
        invoice.add_line(InvoiceLine(
            product_code="P1", product_name="Product",
            quantity=Decimal("5"), unit_price=Money(Decimal("100"), "USD"),
        ))
        lines = invoice.to_journal_entry_lines()
        # First line: debit (accounts receivable)
        assert str(lines[0][0]) == "1020"
        assert lines[0][1] == Decimal("500")  # debit
        assert lines[0][2] == Decimal("0")    # credit

    def test_invoice_je_balanced(self):
        """Journal entry lines are balanced (debit = credit)."""
        invoice = _make_invoice()
        lines = invoice.to_journal_entry_lines()
        total_debit = sum(l[1] for l in lines)
        total_credit = sum(l[2] for l in lines)
        assert total_debit == total_credit

    def test_invoice_je_total_matches(self):
        """Journal entry total matches invoice total."""
        invoice = Invoice.create("C1", "Test", currency="USD", payment_type=PaymentType.CASH)
        invoice.number = InvoiceNumber("INV-001")
        invoice.set_accounting_settings(
            cash_account=AccountCode("1010"), receivables_account=AccountCode("1020"),
            revenue_account=AccountCode("4010"), tax_payable_account=AccountCode("2100"),
            tax_receivable_account=AccountCode("2110"),
        )
        line = InvoiceLine(
            product_code="P1", product_name="P1",
            quantity=Decimal("3"), unit_price=Money(Decimal("75.50"), "USD"),
        )
        invoice.add_line(line)
        lines = invoice.to_journal_entry_lines()
        je_total = sum(l[1] for l in lines)  # sum of debits
        assert je_total == Decimal("226.50")
        assert je_total == invoice.total_with_tax.amount

    def test_invoice_je_multiple_lines(self):
        """Multiple invoice lines produce balanced JE lines."""
        invoice = Invoice.create("C1", "Test", currency="USD", payment_type=PaymentType.CASH)
        invoice.number = InvoiceNumber("INV-001")
        invoice.set_accounting_settings(
            cash_account=AccountCode("1010"), receivables_account=AccountCode("1020"),
            revenue_account=AccountCode("4010"), tax_payable_account=AccountCode("2100"),
            tax_receivable_account=AccountCode("2110"),
        )
        invoice.add_line(InvoiceLine(
            product_code="P1", product_name="P1",
            quantity=Decimal("2"), unit_price=Money(Decimal("100"), "USD"),
        ))
        invoice.add_line(InvoiceLine(
            product_code="P2", product_name="P2",
            quantity=Decimal("1"), unit_price=Money(Decimal("50"), "USD"),
        ))
        lines = invoice.to_journal_entry_lines()
        total_debit = sum(l[1] for l in lines)
        total_credit = sum(l[2] for l in lines)
        assert total_debit == total_credit
        assert total_debit == Decimal("250")  # 200 + 50

    def test_invoice_je_tax_lines(self):
        """Tax is recorded as a separate credit line in JE."""
        invoice = _make_invoice()
        invoice.tax_amount = Money(Decimal("20"), "USD")
        lines = invoice.to_journal_entry_lines()
        # Should have: debit cash, credit revenue, credit tax
        tax_line = [l for l in lines if str(l[0]) == "2100"]
        assert len(tax_line) == 1
        assert tax_line[0][2] == Decimal("20")  # credit

    def test_invoice_je_description(self):
        """Journal entry description includes invoice number and customer."""
        invoice = _make_invoice()
        desc = invoice.generate_journal_entry_description()
        assert "INV-001" in desc
        assert "Test Customer" in desc


# =============================================================================
# Invoice posting tests
# =============================================================================

class TestInvoicePosting:

    def test_post_invoice_success(self, svc, mock_uow):
        """Posting an invoice succeeds and returns a JournalEntryResult."""
        invoice = svc.create_invoice(
            customer_id="C1", customer_name="Test Co",
            currency="USD", payment_type=PaymentType.CREDIT,
            invoice_number="INV-001",
            lines=[{"product_code": "P1", "product_name": "P1", "quantity": 1, "unit_price": 100}],
        )
        result = svc.post_invoice(invoice, posted_by="admin")
        assert result.success is True
        assert result.journal_entry_id is not None
        assert result.posted is True

    def test_post_invoice_calls_orchestrator(self, svc, mock_orchestrator):
        """Orchestrator.create_journal_entry is called with invoice lines."""
        invoice = svc.create_invoice(
            customer_id="C1", customer_name="Test",
            lines=[{"product_code": "P1", "unit_price": 100, "quantity": 1}],
            invoice_number="INV-001",
        )
        result = svc.post_invoice(invoice, posted_by="admin")
        mock_orchestrator.create_journal_entry.assert_called_once()
        call_args = mock_orchestrator.create_journal_entry.call_args
        request = call_args.kwargs["request"]
        assert request.entity_type == "invoice"
        assert request.entity_id == str(invoice.id)
        assert request.transaction_type == "sales"
        assert request.reference_number == "INV-001"
        assert len(request.lines) >= 2

    def test_post_invoice_marks_posted(self, svc):
        """After posting, invoice.status == POSTED and journal_entry_id set."""
        invoice = svc.create_invoice(
            customer_id="C1", customer_name="Test",
            lines=[{"product_code": "P1", "unit_price": 100, "quantity": 1}],
            invoice_number="INV-001",
        )
        result = svc.post_invoice(invoice, posted_by="admin")
        assert result.success
        assert invoice.is_posted
        assert invoice.journal_entry_id == result.journal_entry_id

    def test_post_invoice_already_posted(self, svc):
        """Posting an already-posted invoice returns early."""
        invoice = svc.create_invoice(
            customer_id="C1", customer_name="Test",
            lines=[{"product_code": "P1", "unit_price": 100, "quantity": 1}],
        )
        invoice.post(posted_by="admin", journal_entry_id="je-existing")
        result = svc.post_invoice(invoice, posted_by="admin")
        assert result.success is True
        assert result.journal_entry_id == "je-existing"

    def test_post_invoice_no_lines(self, svc):
        """Posting an invoice with no lines returns an error."""
        invoice = svc.create_invoice(
            customer_id="C1", customer_name="Test",
            lines=[],
            invoice_number="INV-001",
        )
        result = svc.post_invoice(invoice, posted_by="admin")
        assert result.success is False
        assert "no lines" in result.message.lower() or "line" in str(result.errors).lower()

    def test_post_invoice_cash_sale(self, svc):
        """Cash sale posting uses the cash account for the debit.

        Account codes are taken from InvoiceOrchestrator.DEFAULT_ACCOUNTS,
        which are verified against the real `accounts` table — never hardcoded
        literals that could drift from the chart of accounts.
        """
        invoice = svc.create_invoice(
            customer_id="C1", customer_name="Test",
            currency="USD", payment_type=PaymentType.CASH,
            lines=[{"product_code": "P1", "unit_price": 200, "quantity": 1}],
            invoice_number="INV-CASH-001",
        )
        result = svc.post_invoice(invoice, posted_by="admin")
        assert result.success
        req = svc._orchestrator.create_journal_entry.call_args.kwargs["request"]
        debit_line = req.lines[0]
        assert str(debit_line["account_code"]) == \
            InvoiceOrchestrator.DEFAULT_ACCOUNTS["cash"]

    def test_post_invoice_credit_sale(self, svc):
        """Credit sale posting uses the receivables account for the debit."""
        invoice = svc.create_invoice(
            customer_id="C1", customer_name="Test",
            currency="USD", payment_type=PaymentType.CREDIT,
            lines=[{"product_code": "P1", "unit_price": 500, "quantity": 1}],
        )
        result = svc.post_invoice(invoice, posted_by="admin")
        assert result.success
        req = svc._orchestrator.create_journal_entry.call_args.kwargs["request"]
        debit_line = req.lines[0]
        assert str(debit_line["account_code"]) == \
            InvoiceOrchestrator.DEFAULT_ACCOUNTS["receivables"]

    def test_post_invoice_failure_propagates(self, svc):
        """If orchestrator fails, result reflects the failure."""
        svc._orchestrator.create_journal_entry.return_value = JournalEntryResult(
            success=False, message="Posting failed", errors=["Balance error"],
        )
        invoice = svc.create_invoice(
            customer_id="C1", customer_name="Test",
            lines=[{"product_code": "P1", "unit_price": 100, "quantity": 1}],
        )
        result = svc.post_invoice(invoice, posted_by="admin")
        assert result.success is False
        assert "failed" in result.message.lower()
        assert not invoice.is_posted  # Should NOT be marked as posted

    def test_post_invoice_preserves_created_by(self, svc):
        """JournalEntryRequest.created_by matches invoice.created_by."""
        invoice = svc.create_invoice(
            customer_id="C1", customer_name="Test",
            created_by="sales_user",
            lines=[{"product_code": "P1", "unit_price": 100, "quantity": 1}],
        )
        svc.post_invoice(invoice, posted_by="admin")
        req = svc._orchestrator.create_journal_entry.call_args.kwargs["request"]
        assert req.created_by == "sales_user"

    def test_post_invoice_metadata_has_customer(self, svc):
        """Metadata in JournalEntryRequest includes customer info."""
        invoice = svc.create_invoice(
            customer_id="CUST-123", customer_name="ACME Corp",
            lines=[{"product_code": "P1", "unit_price": 100, "quantity": 1}],
        )
        svc.post_invoice(invoice, posted_by="admin")
        req = svc._orchestrator.create_journal_entry.call_args.kwargs["request"]
        assert req.metadata["customer_id"] == "CUST-123"
        assert req.metadata["customer_name"] == "ACME Corp"


# =============================================================================
# Invoice DTO tests
# =============================================================================

class TestInvoiceDTO:

    def test_dto_from_invoice(self):
        """InvoiceDTO.from_invoice captures all key fields."""
        invoice = _make_invoice()
        invoice.set_accounting_settings(
            cash_account=AccountCode("1010"), receivables_account=AccountCode("1020"),
            revenue_account=AccountCode("4010"), tax_payable_account=AccountCode("2100"),
            tax_receivable_account=AccountCode("2110"),
        )
        dto = InvoiceDTO.from_invoice(invoice)
        assert dto.id == str(invoice.id)
        assert dto.number == "INV-001"
        assert dto.customer_name == "Test Customer"
        assert dto.currency == "USD"
        assert dto.subtotal == 200.0
        assert dto.lines[0]["product_code"] == "PROD-001"

    def test_dto_serialization(self):
        """DTO can be converted to dict."""
        invoice = _make_invoice()
        dto = InvoiceDTO.from_invoice(invoice)
        # Verify line structure
        assert len(dto.lines) == 1
        assert dto.lines[0]["quantity"] == 2.0
        assert dto.lines[0]["unit_price"] == 100.0

    def test_invoice_orchestrator_to_dto(self):
        """InvoiceOrchestrator.to_dto delegates to InvoiceDTO.from_invoice."""
        svc = InvoiceOrchestrator(Mock(), _make_mock_orchestrator())
        invoice = _make_invoice()
        dto = svc.to_dto(invoice)
        assert isinstance(dto, InvoiceDTO)
        assert dto.id == str(invoice.id)

