# core/application/m3_gl.py
"""M3.3 / M3.5 — shared, rule-compliant GL posting helper.

G1: every financial movement passes through ``AccountingOrchestrator``.
This helper rebinds a *fresh* orchestrator (built via
``create_accounting_orchestrator``) onto the caller's live UoW session, so the
JournalEntry is validated, balanced and posted through the real
``PostingEngine`` (→ ``journal_entries`` + ``journal_lines`` + ``ledger_entries``)
exactly as POS / invoicing do.

A fresh orchestrator is constructed with ``tax_engine=None`` /
``center_service=None`` so the TaxEnricher / CostCenterEnricher are **not**
instantiated — the module's own lines are already net of tax and carry no cost
center, so we skip enrichment entirely (deterministic, no enricher side-effects).
"""

from datetime import datetime
from decimal import Decimal
from typing import Optional, List, Dict, Any

from api_routers.shared import bootstrap
from core.application.accounting.orchestrator import (
    AccountingOrchestrator,
    JournalEntryRequest,
    JournalEntryResult,
    create_accounting_orchestrator,
)


def post_journal(
    uow,
    entity_type: str,
    entity_id: str,
    description: str,
    lines: List[Dict[str, Any]],
    posted_by: str = "admin",
    reference_number: Optional[str] = None,
    transaction_type: Optional[str] = None,
    date: Optional[datetime] = None,
    commit: bool = True,
) -> JournalEntryResult:
    """Post a balanced journal entry through the real AccountingOrchestrator.

    Args:
        uow: an open ``with bootstrap.uow() as u:`` instance.
        lines: ``[{"account_code": "1030", "debit": 100, "credit": 0, "currency": "USD"}, ...]``.
    """
    posting_engine = bootstrap.container.resolve("posting_engine")
    # Rebind the singleton engine to *this* UoW/session (mirrors pos_service).
    posting_engine._journal_repo = uow.journal_entries
    posting_engine._ledger_repo = uow.ledger
    posting_engine._period_repo = uow.periods
    posting_engine._account_repo = uow.accounts
    posting_engine._uow = uow

    orchestrator = create_accounting_orchestrator(
        uow=uow,
        posting_engine=posting_engine,
        rule_engine=None,
        tax_engine=None,
        center_service=None,
        settings_repo=None,
        auto_post=True,
    )

    request = JournalEntryRequest(
        entity_type=entity_type,
        entity_id=str(entity_id),
        description=description,
        lines=lines,
        date=date,
        transaction_type=transaction_type,
        created_by=posted_by,
        reference_number=reference_number,
    )
    result = orchestrator.create_journal_entry(
        request=request, posted_by=posted_by, commit=False
    )
    # عقد القيد المزدوج: فشل الترحيل يجب أن يُفشل العملية كلها، لا أن يمرّ صامتاً.
    # كان المستدعون يقرأون ``res.journal_entry_id`` مباشرة دون فحص ``success``،
    # فيُسجَّل مستند (شيك/سلفة/أمر عمل/استلام) بلا قيد ولا أثر محاسبي.
    if not getattr(result, "success", False):
        raise ValueError(
            f"فشل ترحيل القيد المحاسبي ({entity_type}/{entity_id}): "
            f"{getattr(result, 'message', '') or 'بدون رسالة'}"
        )
    if commit:
        uow.commit()
    return result


def gl_line(account_code: str, debit=0, credit=0, currency="USD"):
    """Convenience builder for a journal line dict."""
    return {
        "account_code": account_code,
        "debit": float(debit) if debit else 0.0,
        "credit": float(credit) if credit else 0.0,
        "currency": currency,
    }
