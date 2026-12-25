# core/application/reports/trial_balance_service.py
"""
Trial Balance Service - Phase 1 M3.1 Reporting Layer.

Generates trial balances from journal entries, computes account balances,
and provides GL reconciliation between invoices and payments.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime, date, timezone
from decimal import Decimal
from typing import List, Dict, Any, Optional, Tuple, Set

from core.domain.accounting.entities import JournalEntry, JournalLine
from core.domain.accounting.interfaces import IUnitOfWork
from core.domain.shared.clock import business_today
from core.domain.shared.value_objects import AccountCode, Money

import logging
logger = logging.getLogger(__name__)


@dataclass
class TrialBalanceRow:
    """A single row in the trial balance report."""
    account_code: str
    account_name: str
    account_type: str
    debit: Decimal = Decimal("0")
    credit: Decimal = Decimal("0")
    currency: str = "USD"

    @property
    def balance(self) -> Decimal:
        return self.debit - self.credit

    def to_dict(self) -> Dict[str, Any]:
        return {
            "account_code": self.account_code,
            "account_name": self.account_name,
            "account_type": self.account_type,
            "debit": float(self.debit),
            "credit": float(self.credit),
            "balance": float(self.balance),
            "currency": self.currency,
        }


@dataclass
class AccountBalance:
    """Balance summary for a single account."""
    account_code: str
    account_name: str
    account_type: str
    debit: Decimal
    credit: Decimal
    balance: Decimal
    currency: str

    def to_dict(self) -> Dict[str, Any]:
        return {
            "account_code": self.account_code,
            "account_name": self.account_name,
            "account_type": self.account_type,
            "debit": float(self.debit),
            "credit": float(self.credit),
            "balance": float(self.balance),
            "currency": self.currency,
        }


@dataclass
class TrialBalanceReport:
    """Complete trial balance report."""
    as_of_date: date
    currency: str
    rows: List[TrialBalanceRow] = field(default_factory=list)
    total_debit: Decimal = Decimal("0")
    total_credit: Decimal = Decimal("0")

    @property
    def is_balanced(self) -> bool:
        return abs(self.total_debit - self.total_credit) < Decimal("0.01")

    def to_dict(self) -> Dict[str, Any]:
        return {
            "as_of_date": self.as_of_date.isoformat(),
            "currency": self.currency,
            "rows": [r.to_dict() for r in self.rows],
            "total_debit": float(self.total_debit),
            "total_credit": float(self.total_credit),
            "is_balanced": self.is_balanced,
        }


@dataclass
class ReconciliationResult:
    """Result of GL reconciliation."""
    is_balanced: bool
    total_debit: Decimal
    total_credit: Decimal
    account_count: int
    discrepancies: List[str] = field(default_factory=list)
    period: Optional[str] = None
    entry_count: int = 0
    invoice_entries: int = 0
    payment_entries: int = 0

    def to_dict(self) -> Dict[str, Any]:
        return {
            "is_balanced": self.is_balanced,
            "total_debit": float(self.total_debit),
            "total_credit": float(self.total_credit),
            "account_count": self.account_count,
            "discrepancies": self.discrepancies,
            "period": self.period,
            "entry_count": self.entry_count,
            "invoice_entries": self.invoice_entries,
            "payment_entries": self.payment_entries,
        }


# Account type classification (chart of accounts)
ACCOUNT_TYPE_MAP = {
    "1": "asset", "2": "liability", "3": "equity",
    "4": "revenue", "5": "expense",
}

ACCOUNT_NAMES = {
    "1010": "Cash", "1020": "Accounts Receivable", "1030": "Inventory",
    "1040": "Bank", "1050": "Prepaid Expenses",
    "2010": "Accounts Payable", "2100": "Tax Payable", "2110": "Tax Receivable",
    "3010": "Retained Earnings", "4010": "Sales Revenue",
    "5010": "Cost of Goods Sold", "5100": "COGS", "5200": "Operating Expenses",
}


def classify_account(account_code: str) -> Tuple[str, str]:
    """Return (account_type, account_name) for a given code."""
    if len(account_code) > 0 and account_code[0] in ACCOUNT_TYPE_MAP:
        acc_type = ACCOUNT_TYPE_MAP[account_code[0]]
    else:
        acc_type = "unknown"
    acc_name = ACCOUNT_NAMES.get(account_code, f"Account {account_code}")
    return acc_type, acc_name


class TrialBalanceService:
    """
    Financial reporting service for the sales-cycle M3.1 module.

    Generates trial balances and reconciliations from posted journal
    entries in the ledger.
    """

    def __init__(self, uow: IUnitOfWork):
        self._uow = uow
        self._journal_repo = getattr(uow, "journal_entries", None)
        self._ledger_repo = getattr(uow, "ledger", None)
        self._account_repo = getattr(uow, "accounts", None)

    def get_trial_balance(
        self, as_of: Optional[date] = None, currency: str = "USD",
        include_zero_balance: bool = False,
    ) -> TrialBalanceReport:
        """
        Generate a trial balance as of as_of date.

        Reads posted journal entries and aggregates debits/credits
        per account.
        """
        if as_of is None:
            # تاريخ العمل المحلي: تاريخ UTC يُسقط قيود الساعات الأولى من
            # اليوم المحلي من ميزان المراجعة.
            as_of = business_today()

        report = TrialBalanceReport(as_of_date=as_of, currency=currency)
        account_balances: Dict[str, Dict[str, Any]] = {}

        # Try ledger repo first
        if self._ledger_repo and hasattr(self._ledger_repo, "get_trial_balance"):
            try:
                tb = self._ledger_repo.get_trial_balance(as_of, currency=currency)
                for acc_code, money in tb.items():
                    code_str = str(acc_code)
                    acc_type, acc_name = classify_account(code_str)
                    if money.amount > 0:
                        debit, credit = money.amount, Decimal("0")
                    else:
                        debit, credit = Decimal("0"), -money.amount
                    account_balances[code_str] = {
                        "type": acc_type, "name": acc_name,
                        "debit": debit, "credit": credit,
                    }
            except Exception as e:
                logger.warning(f"Ledger repo trial balance failed: {e}")

        # Augment / fallback: read from journal entries
        for entry in self._get_posted_entries(as_of):
            for line in entry.lines:
                code = str(line.account_code)
                if code not in account_balances:
                    acc_type, acc_name = classify_account(code)
                    account_balances[code] = {
                        "type": acc_type, "name": acc_name,
                        "debit": Decimal("0"), "credit": Decimal("0"),
                    }
                account_balances[code]["debit"] += line.debit.amount
                account_balances[code]["credit"] += line.credit.amount

        for code, data in sorted(account_balances.items()):
            row = TrialBalanceRow(
                account_code=code, account_name=data["name"],
                account_type=data["type"],
                debit=data["debit"], credit=data["credit"], currency=currency,
            )
            report.total_debit += row.debit
            report.total_credit += row.credit
            if not include_zero_balance and row.balance == 0:
                continue
            report.rows.append(row)

        return report

    def get_account_balance(
        self, account_code: str, as_of: Optional[date] = None,
        currency: str = "USD",
    ) -> AccountBalance:
        """Get the running balance for a single account."""
        if as_of is None:
            as_of = business_today()

        debit = Decimal("0")
        credit = Decimal("0")

        if self._ledger_repo:
            try:
                bal = self._ledger_repo.get_balance(
                    AccountCode(account_code), as_of, currency=currency
                )
                if bal and bal.amount > 0:
                    debit = bal.amount
                elif bal and bal.amount < 0:
                    credit = -bal.amount
            except Exception as e:
                logger.warning(f"Ledger get_balance failed: {e}")

        for entry in self._get_posted_entries(as_of):
            for line in entry.lines:
                if str(line.account_code) == account_code:
                    debit += line.debit.amount
                    credit += line.credit.amount

        acc_type, acc_name = classify_account(account_code)
        return AccountBalance(
            account_code=account_code, account_name=acc_name,
            account_type=acc_type, debit=debit, credit=credit,
            balance=debit - credit, currency=currency,
        )

    def reconcile(
        self, as_of: Optional[date] = None, currency: str = "USD",
    ) -> ReconciliationResult:
        """
        Perform a full GL reconciliation.

        - Verifies total debits == total credits across all posted entries
        - Counts invoice vs payment entries
        - Flags any per-currency imbalances
        """
        if as_of is None:
            as_of = business_today()

        entries = self._get_posted_entries(as_of)
        total_debit = Decimal("0")
        total_credit = Decimal("0")
        account_set: Set[str] = set()
        invoice_entries = 0
        payment_entries = 0
        discrepancies: List[str] = []

        for entry in entries:
            currency_totals: Dict[str, Decimal] = {}
            for line in entry.lines:
                cur = line.currency or currency
                if cur not in currency_totals:
                    currency_totals[cur] = Decimal("0")
                currency_totals[cur] += line.debit.amount - line.credit.amount
                total_debit += line.debit.amount
                total_credit += line.credit.amount
                account_set.add(str(line.account_code))

            for cur, bal in currency_totals.items():
                if abs(bal) > Decimal("0.01"):
                    discrepancies.append(f"Entry unbalanced in {cur}: net={bal}")

            if entry.transaction_type == "sales":
                invoice_entries += 1
            elif entry.transaction_type == "payment":
                payment_entries += 1

        is_balanced = abs(total_debit - total_credit) < Decimal("0.01")

        return ReconciliationResult(
            is_balanced=is_balanced,
            total_debit=total_debit, total_credit=total_credit,
            account_count=len(account_set),
            discrepancies=discrepancies,
            period=as_of.isoformat(),
            entry_count=len(entries),
            invoice_entries=invoice_entries,
            payment_entries=payment_entries,
        )

    def _get_posted_entries(self, as_of: date) -> List[JournalEntry]:
        """Retrieve all posted journal entries up to as_of."""
        if self._journal_repo:
            try:
                return self._journal_repo.get_posted_entries(
                    from_date=date(1900, 1, 1), to_date=as_of,
                    transaction_type=None,
                )
            except (TypeError, AttributeError):
                pass
            try:
                all_entries = self._journal_repo.list_all()
                return [e for e in all_entries if e.is_posted and e.date.date() <= as_of]
            except Exception:
                pass
        return []


__all__ = [
    "TrialBalanceService", "TrialBalanceReport", "TrialBalanceRow",
    "AccountBalance", "ReconciliationResult", "classify_account",
]

