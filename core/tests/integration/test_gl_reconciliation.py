# core/tests/integration/test_gl_reconciliation.py
"""
Phase 1 M3.1 — GL Reconciliation & Trial Balance tests.

Verifies the financial reporting layer:
  JournalEntry aggregates -> TrialBalanceService -> TrialBalanceReport
  -> reconciliation between invoice entries and payment entries.

Tests construct JournalEntry + JournalLine objects directly and
feed them to the TrialBalanceService via a mock journal repository.
"""

import pytest
from decimal import Decimal
from datetime import datetime, date, timezone
from unittest.mock import Mock, MagicMock, PropertyMock
from uuid import UUID

from core.domain.accounting.entities import JournalEntry, JournalLine
from core.domain.accounting.value_objects import JournalEntryId, EntryId
from core.domain.shared.value_objects import Money, AccountCode
from core.application.reports.trial_balance_service import (
    TrialBalanceService, TrialBalanceReport, TrialBalanceRow,
    AccountBalance, ReconciliationResult, classify_account,
)


# =============================================================================
# Helpers
# =============================================================================

def _make_journal_line(account_code, debit=0, credit=0, currency="USD"):
    """Create a JournalLine with the given debit/credit."""
    return JournalLine(
        account_code=AccountCode(account_code),
        debit=Money(Decimal(str(debit)), currency) if debit else Money(Decimal("0"), currency),
        credit=Money(Decimal(str(credit)), currency) if credit else Money(Decimal("0"), currency),
    )


def _make_journal_entry(ttype="sales", lines=None, posted=True):
    """Create a JournalEntry with lines and optional transaction_type."""
    je = JournalEntry(
        date=datetime.now(timezone.utc),
        description=f"Test entry {ttype}",
        lines=lines or [],
        transaction_type=ttype,
        created_by="test",
    )
    if posted:
        je.is_posted = True
    return je


def _make_invoice_entry(amount=Decimal("500"), currency="USD"):
    """Create a typical sales invoice journal entry: Dr AR, Cr Revenue."""
    return _make_journal_entry(
        ttype="sales",
        lines=[
            _make_journal_line("1020", debit=float(amount), currency=currency),
            _make_journal_line("4010", credit=float(amount), currency=currency),
        ],
    )


def _make_payment_entry(amount=Decimal("500"), currency="USD"):
    """Create a typical payment journal entry: Dr Cash, Cr AR."""
    return _make_journal_entry(
        ttype="payment",
        lines=[
            _make_journal_line("1010", debit=float(amount), currency=currency),
            _make_journal_line("1020", credit=float(amount), currency=currency),
        ],
    )


def _make_mock_uow(entries=None, tb=None, balances=None):
    """Create a mock UoW with journal_entries and ledger repos."""
    uow = Mock()
    uow.journal_entries = Mock()
    uow.ledger = Mock()

    if entries is not None:
        uow.journal_entries.get_posted_entries.return_value = entries
        uow.journal_entries.list_all.return_value = entries

    if tb is not None:
        uow.ledger.get_trial_balance.return_value = tb
    if balances is not None:
        uow.ledger.get_balance.side_effect = lambda acc, *a, **kw: balances.get(str(acc))

    uow.__enter__ = Mock(return_value=uow)
    uow.__exit__ = Mock(return_value=False)
    return uow


@pytest.fixture
def svc():
    """TrialBalanceService with an empty mock UoW."""
    return TrialBalanceService(_make_mock_uow(entries=[]))


# =============================================================================
# Account classification tests
# =============================================================================

class TestAccountClassification:

    def test_asset_account(self):
        acc_type, acc_name = classify_account("1010")
        assert acc_type == "asset"
        assert acc_name == "Cash"

    def test_liability_account(self):
        acc_type, acc_name = classify_account("2010")
        assert acc_type == "liability"
        assert acc_name == "Accounts Payable"

    def test_equity_account(self):
        acc_type, acc_name = classify_account("3010")
        assert acc_type == "equity"
        assert acc_name == "Retained Earnings"

    def test_revenue_account(self):
        acc_type, acc_name = classify_account("4010")
        assert acc_type == "revenue"
        assert acc_name == "Sales Revenue"

    def test_expense_account(self):
        acc_type, acc_name = classify_account("5010")
        assert acc_type == "expense"
        assert acc_name == "Cost of Goods Sold"

    def test_unknown_account(self):
        acc_type, acc_name = classify_account("9999")
        assert acc_type == "unknown"
        assert acc_name == "Account 9999"

    def test_empty_code(self):
        acc_type, acc_name = classify_account("")
        assert acc_type == "unknown"


# =============================================================================
# Trial balance generation tests
# =============================================================================

class TestTrialBalance:

    def test_trial_balance_empty(self):
        """Empty journal produces an empty trial balance."""
        svc = TrialBalanceService(_make_mock_uow(entries=[]))
        report = svc.get_trial_balance()
        assert isinstance(report, TrialBalanceReport)
        assert len(report.rows) == 0
        assert report.is_balanced is True

    def test_trial_balance_single_entry(self):
        """A balanced invoice entry shows in the trial balance."""
        svc = TrialBalanceService(_make_mock_uow(entries=[_make_invoice_entry(500)]))
        report = svc.get_trial_balance()
        assert len(report.rows) == 2  # AR + Revenue
        assert report.total_debit == Decimal("500")
        assert report.total_credit == Decimal("500")
        assert report.is_balanced is True

    def test_trial_balance_two_entries(self):
        """Invoice + payment entries appear in trial balance."""
        entries = [_make_invoice_entry(500), _make_payment_entry(500)]
        svc = TrialBalanceService(_make_mock_uow(entries=entries))
        report = svc.get_trial_balance()
        # AR: 500 debit - 500 credit = 0 (excluded if zero-balance filtered)
        # But with include_zero_balance=False, AR with 0 balance is excluded
        # So we should have Cash (1010), Revenue (4010)
        assert report.total_debit == Decimal("1000")
        assert report.total_credit == Decimal("1000")
        assert report.is_balanced is True

    def test_trial_balance_includes_zero_balance(self):
        """With include_zero_balance=True, zero-balance accounts appear."""
        entries = [_make_invoice_entry(500), _make_payment_entry(500)]
        svc = TrialBalanceService(_make_mock_uow(entries=entries))
        report = svc.get_trial_balance(include_zero_balance=True)
        # AR: 500 debit, 500 credit -> balance 0, but included
        assert any(r.account_code == "1020" for r in report.rows)

    def test_trial_balance_unbalanced(self):
        """Unbalanced entry produces discrepancy."""
        # An entry where debit != credit
        entry = _make_journal_entry(
            ttype="sales",
            lines=[
                _make_journal_line("1020", debit=500),
                _make_journal_line("4010", credit=400),  # 100 short
            ],
        )
        svc = TrialBalanceService(_make_mock_uow(entries=[entry]))
        report = svc.get_trial_balance()
        assert report.total_debit != report.total_credit
        assert report.is_balanced is False

    def test_trial_balance_report_to_dict(self):
        """Report serializes to dict correctly."""
        svc = TrialBalanceService(_make_mock_uow(entries=[_make_invoice_entry(500)]))
        report = svc.get_trial_balance()
        d = report.to_dict()
        assert "as_of_date" in d
        assert "rows" in d
        assert "total_debit" in d
        assert "is_balanced" in d
        assert d["is_balanced"] is True

    def test_trial_balance_row_to_dict(self):
        """TrialBalanceRow serializes to dict."""
        row = TrialBalanceRow(
            account_code="1010", account_name="Cash",
            account_type="asset", debit=Decimal("500"),
        )
        d = row.to_dict()
        assert d["account_code"] == "1010"
        assert d["balance"] == 500.0
        assert d["credit"] == 0.0

    def test_trial_balance_row_balance_property(self):
        """Row.balance is debit - credit."""
        row = TrialBalanceRow(
            account_code="1010", account_name="Cash",
            account_type="asset", debit=Decimal("500"), credit=Decimal("100"),
        )
        assert row.balance == Decimal("400")

    def test_trial_balance_currency(self):
        """Report currency is set correctly."""
        svc = TrialBalanceService(_make_mock_uow(entries=[]))
        report = svc.get_trial_balance(currency="EUR")
        assert report.currency == "EUR"

    def trial_balance_with_ledger_repo(self):
        """Trial balance uses ledger repo when available."""
        acc = AccountCode("1010")
        tb = {acc: Money(Decimal("500"), "USD")}
        svc = TrialBalanceService(_make_mock_uow(entries=[], tb=tb))
        report = svc.get_trial_balance()
        assert len(report.rows) == 1
        assert report.rows[0].account_code == "1010"


# =============================================================================
# Account balance tests
# =============================================================================

class TestAccountBalance:

    def test_account_balance_debit(self):
        """Account with only debits shows positive balance."""
        entry = _make_journal_entry(
            lines=[_make_journal_line("1010", debit=500)],
        )
        svc = TrialBalanceService(_make_mock_uow(entries=[entry]))
        bal = svc.get_account_balance("1010")
        assert bal.account_code == "1010"
        assert bal.debit == Decimal("500")
        assert bal.credit == Decimal("0")
        assert bal.balance == Decimal("500")
        assert bal.account_type == "asset"

    def test_account_balance_credit(self):
        """Account with only credits shows negative (credit) balance."""
        entry = _make_journal_entry(
            lines=[_make_journal_line("4010", credit=500)],
        )
        svc = TrialBalanceService(_make_mock_uow(entries=[entry]))
        bal = svc.get_account_balance("4010")
        assert bal.debit == Decimal("0")
        assert bal.credit == Decimal("500")
        assert bal.balance == Decimal("-500")

    def test_account_balance_net(self):
        """Account with debits and credits shows net balance."""
        entry = _make_journal_entry(
            lines=[
                _make_journal_line("1020", debit=500),
                _make_journal_line("1020", credit=200),
            ],
        )
        svc = TrialBalanceService(_make_mock_uow(entries=[entry]))
        bal = svc.get_account_balance("1020")
        assert bal.debit == Decimal("500")
        assert bal.credit == Decimal("200")
        assert bal.balance == Decimal("300")

    def test_account_balance_dto(self):
        """AccountBalance serializes to dict."""
        bal = AccountBalance(
            account_code="1010", account_name="Cash",
            account_type="asset", debit=Decimal("500"),
            credit=Decimal("0"), balance=Decimal("500"), currency="USD",
        )
        d = bal.to_dict()
        assert d["account_code"] == "1010"
        assert d["balance"] == 500.0

    def test_account_balance_unknown_account(self):
        """Unknown account code returns zero balance."""
        svc = TrialBalanceService(_make_mock_uow(entries=[]))
        bal = svc.get_account_balance("9999")
        assert bal.debit == Decimal("0")
        assert bal.credit == Decimal("0")
        assert bal.balance == Decimal("0")


# =============================================================================
# GL Reconciliation tests
# =============================================================================

class TestReconciliation:

    def test_reconcile_balanced(self):
        """Invoice + matching payment entries are balanced."""
        entries = [_make_invoice_entry(500), _make_payment_entry(500)]
        svc = TrialBalanceService(_make_mock_uow(entries=entries))
        result = svc.reconcile()
        assert result.is_balanced is True
        assert result.invoice_entries == 1
        assert result.payment_entries == 1

    def test_reconcile_unbalanced(self):
        """Unbalanced entries produce a non-balanced result."""
        entry = _make_journal_entry(
            ttype="sales",
            lines=[
                _make_journal_line("1020", debit=500),
                _make_journal_line("4010", credit=300),  # 200 short
            ],
        )
        svc = TrialBalanceService(_make_mock_uow(entries=[entry]))
        result = svc.reconcile()
        assert result.is_balanced is False
        assert len(result.discrepancies) > 0

    def test_reconcile_entry_count(self):
        """Reconciliation counts entries."""
        entries = [_make_invoice_entry(100), _make_invoice_entry(200),
                   _make_payment_entry(100)]
        svc = TrialBalanceService(_make_mock_uow(entries=entries))
        result = svc.reconcile()
        assert result.entry_count == 3
        assert result.invoice_entries == 2
        assert result.payment_entries == 1

    def test_reconcile_account_count(self):
        """Reconciliation counts unique accounts."""
        entries = [_make_invoice_entry(500), _make_payment_entry(500)]
        svc = TrialBalanceService(_make_mock_uow(entries=entries))
        result = svc.reconcile()
        # Accounts: 1020 (AR), 4010 (Revenue), 1010 (Cash) = 3
        assert result.account_count == 3

    def test_reconcile_totals(self):
        """Reconciliation computes correct totals."""
        entries = [_make_invoice_entry(500), _make_payment_entry(500)]
        svc = TrialBalanceService(_make_mock_uow(entries=entries))
        result = svc.reconcile()
        assert result.total_debit == Decimal("1000")
        assert result.total_credit == Decimal("1000")

    def test_reconcile_result_to_dict(self):
        """ReconciliationResult serializes to dict."""
        entries = [_make_invoice_entry(500), _make_payment_entry(500)]
        svc = TrialBalanceService(_make_mock_uow(entries=entries))
        result = svc.reconcile()
        d = result.to_dict()
        assert "is_balanced" in d
        assert "total_debit" in d
        assert "invoice_entries" in d
        assert "payment_entries" in d
        assert d["invoice_entries"] == 1
        assert d["payment_entries"] == 1

    def test_reconcile_empty(self):
        """Empty journal produces empty reconciliation."""
        svc = TrialBalanceService(_make_mock_uow(entries=[]))
        result = svc.reconcile()
        assert result.is_balanced is True
        assert result.entry_count == 0

    def test_reconcile_period_set(self):
        """Reconciliation includes period string."""
        svc = TrialBalanceService(_make_mock_uow(entries=[_make_invoice_entry(500)]))
        result = svc.reconcile()
        assert result.period is not None

    def test_reconcile_ar_balance_matches_invoice_minus_payment(self):
        """
        AR balance should equal invoice debits minus payment credits.
        This is the core GL reconciliation invariant:
          Dr AR (invoice) = 500
          Cr AR (payment) = 500
          => Net AR = 0
        """
        entries = [_make_invoice_entry(500), _make_payment_entry(500)]
        svc = TrialBalanceService(_make_mock_uow(entries=entries))
        bal = svc.get_account_balance("1020")  # Accounts Receivable
        assert bal.balance == Decimal("0")

    def test_reconcile_ar_balance_partial_payment(self):
        """
        With partial payment, AR balance = invoice - payment.
          Dr AR = 500, Cr AR = 200 => Net AR = 300
        """
        entries = [
            _make_invoice_entry(500),
            _make_journal_entry(
                ttype="payment",
                lines=[
                    _make_journal_line("1010", debit=200),
                    _make_journal_line("1020", credit=200),
                ],
            ),
        ]
        svc = TrialBalanceService(_make_mock_uow(entries=entries))
        bal = svc.get_account_balance("1020")
        assert bal.balance == Decimal("300")

    def test_reconcile_cash_increases_with_payment(self):
        """Cash account increases when payment is received."""
        entries = [_make_invoice_entry(500), _make_payment_entry(500)]
        svc = TrialBalanceService(_make_mock_uow(entries=entries))
        bal = svc.get_account_balance("1010")  # Cash
        assert bal.balance == Decimal("500")

    def test_reconcile_revenue_equals_invoice(self):
        """Revenue account balance = total invoice amount."""
        entries = [_make_invoice_entry(500), _make_payment_entry(500)]
        svc = TrialBalanceService(_make_mock_uow(entries=entries))
        bal = svc.get_account_balance("4010")  # Revenue
        assert bal.balance == Decimal("-500")  # credit balance

    def test_reconcile_multiple_currencies(self):
        """Multi-currency entries are tracked per-currency."""
        entries = [
            _make_journal_entry(
                ttype="sales",
                lines=[
                    _make_journal_line("1020", debit=500, currency="USD"),
                    _make_journal_line("4010", credit=500, currency="USD"),
                ],
            ),
            _make_journal_entry(
                ttype="sales",
                lines=[
                    _make_journal_line("1020", debit=400, currency="EUR"),
                    _make_journal_line("4010", credit=400, currency="EUR"),
                ],
            ),
        ]
        svc = TrialBalanceService(_make_mock_uow(entries=entries))
        result = svc.reconcile(currency="USD")
        # Both entries are balanced per-currency
        assert len(result.discrepancies) == 0

    def test_reconcile_service_dependency_injection(self):
        """TrialBalanceService stores uow reference."""
        mock_uow = Mock()
        svc = TrialBalanceService(mock_uow)
        assert svc._uow is mock_uow
