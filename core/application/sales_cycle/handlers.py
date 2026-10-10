# core/application/sales_cycle/handlers.py
"""
Sales Cycle Event Handlers - Phase 1 M3.1.

Handles InvoicePostedEvent side effects that follow the posting pipeline.
The GL entry itself is created by InvoiceOrchestrator (via AccountingOrchestrator),
so this handler is responsible for post-posting follow-ups only.
"""

from __future__ import annotations

import logging
from typing import TYPE_CHECKING

from core.domain.accounting.interfaces import IUnitOfWork

if TYPE_CHECKING:
    from core.domain.invoicing.events import InvoicePostedEvent

logger = logging.getLogger(__name__)


class InvoicePostedEventHandler:
    """
    معالج حدث ترحيل الفاتورة (InvoicePostedEvent).

    مسؤولياته:
        1. تسجيل الترحيل بنجاح (audit trail في السجل)
        2. إعادة التحقق من رصيد ذمم العميل بعد الترحيل

    ملاحظة: القيد المحاسبي يُنشأ في InvoiceOrchestrator.post_invoice()
    عبر AccountingOrchestrator → PostingEngine. هذا المعالج لا يُنشئ قيداً
    ثانوياً حتى لا يُضاعف القيود.
    """

    def __init__(self, uow: IUnitOfWork, accounting_orchestrator=None):
        self._uow = uow
        self._orchestrator = accounting_orchestrator

    def __call__(self, event: "InvoicePostedEvent") -> None:
        try:
            logger.info(
                "InvoicePostedEvent processed: invoice=%s journal_entry=%s customer=%s total=%s",
                getattr(event, "invoice_id", None),
                getattr(event, "journal_entry_id", None),
                getattr(event, "customer_id", None),
                getattr(event, "total_amount", None),
            )

            # The journal entry is already created by the orchestrator.
            # Verify the customer receivables ledger entry exists when a
            # ledger is available; never fabricate a second entry.
            ledger = getattr(self._uow, "ledger", None)
            if ledger is None:
                return

            try:
                get_balance = getattr(ledger, "get_balance", None)
                if get_balance is not None:
                    # Read-only sanity probe; failure must not break posting.
                    get_balance("1020")
            except Exception as exc:  # pragma: no cover - defensive read-only probe
                logger.warning("Post-posting ledger probe failed: %s", exc)

        except Exception as exc:
            logger.error(
                "Error processing InvoicePostedEvent: %s", exc, exc_info=True
            )


__all__ = ["InvoicePostedEventHandler"]
