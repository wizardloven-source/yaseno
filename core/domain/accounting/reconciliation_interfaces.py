# core/domain/accounting/reconciliation_interfaces.py
"""
Repository interfaces for Bank Reconciliation.

The concrete PostgreSQL implementation lives in
`core.infrastructure.db.postgres.reconciliation_repository` and depends on
these abstractions rather than on the domain aggregates directly.
"""

from abc import ABC, abstractmethod
from typing import List, Optional

from .reconciliation import BankStatement, Reconciliation, ReconciliationMatch


class IBankStatementRepository(ABC):
    """مستودع كشوف الحسابات البنكية"""

    @abstractmethod
    def save(self, statement: BankStatement) -> None:
        """حفظ كشف حساب بنكي (جديد أو محدث)"""
        raise NotImplementedError

    @abstractmethod
    def get_by_id(self, statement_id: str) -> Optional[BankStatement]:
        """الحصول على كشف حساب بواسطة المعرف"""
        raise NotImplementedError

    @abstractmethod
    def list_by_account(self, account_code: str, limit: int = 100) -> List[BankStatement]:
        """الحصول على كشوف الحساب الخاصة بحساب بنكي"""
        raise NotImplementedError


class IReconciliationRepository(ABC):
    """مستودع التسويات البنكية"""

    @abstractmethod
    def save(self, reconciliation: Reconciliation) -> None:
        """حفظ تسوية بنكية (جديدة أو محدثة)"""
        raise NotImplementedError

    @abstractmethod
    def get_by_id(self, reconciliation_id: str) -> Optional[Reconciliation]:
        """الحصول على تسوية بنكية بواسطة المعرف"""
        raise NotImplementedError

    @abstractmethod
    def list_by_statement(self, statement_id: str, limit: int = 100) -> List[Reconciliation]:
        """الحصول على التسويات المرتبطة بكشف حساب"""
        raise NotImplementedError

    @abstractmethod
    def save_match(self, reconciliation_id: str, match: ReconciliationMatch) -> None:
        """حفظ مطابقة ضمن تسوية"""
        raise NotImplementedError


__all__ = [
    "IBankStatementRepository",
    "IReconciliationRepository",
]
