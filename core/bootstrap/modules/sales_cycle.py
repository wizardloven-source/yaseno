# core/bootstrap/modules/sales_cycle.py
"""
Sales Cycle Module - Phase 1 M3.1 (Advanced Sales Cycle).

Registers the Invoice Orchestrator, Payment Workflow Service, and
Trial Balance Service — completing the end-to-end Invoice -> JournalEntry
-> Payment -> Report pipeline.

Dependencies: accounting (for AccountingOrchestrator, PostingEngine),
              invoicing (for InvoiceRepo), payments (for PaymentRepo).
"""

from typing import TYPE_CHECKING, Dict, Any

if TYPE_CHECKING:
    from ..container import DependencyContainer

from ..container import ServiceLifetime
from .base import Module, lazy_event_handler
from .invoicing import InvoicingModule

import logging

logger = logging.getLogger(__name__)


class SalesCycleModule(Module):
    """Phase 1 M3.1: Invoice -> JournalEntry -> Payment -> Report pipeline."""

    name = "sales_cycle"
    description = "Phase 1 M3.1 - End-to-end sales cycle: invoice to journal to payment to report"
    dependencies = ["database", "accounting", "invoicing", "payments"]
    version = "1.0.0"

    def register(self, container: 'DependencyContainer') -> None:
        """Register Phase 1 M3.1 services."""

        # Invoice Orchestrator (singleton — reusable, stateless)
        container.register(
            "invoice_orchestrator",
            "core.application.sales_cycle.invoice_service.InvoiceOrchestrator",
            lifetime=ServiceLifetime.SINGLETON,
            dependencies=["uow", "accounting_orchestrator", "invoice_repo"],
        )

        # Payment Workflow Service (singleton)
        container.register(
            "payment_workflow_service",
            "core.application.sales_cycle.payment_workflow.PaymentWorkflowService",
            lifetime=ServiceLifetime.SINGLETON,
            dependencies=["uow", "accounting_orchestrator", "payment_repo"],
        )

        # Trial Balance Service (scoped — reads from UoW session)
        container.register(
            "trial_balance_service",
            "core.application.reports.trial_balance_service.TrialBalanceService",
            lifetime=ServiceLifetime.SCOPED,
            dependencies=["uow"],
        )

        # Invoice Event Handlers (lazy, resolved in fresh scope per event)
        container.register(
            "invoice_posted_handler",
            "core.application.sales_cycle.handlers.InvoicePostedEventHandler",
            lifetime=ServiceLifetime.TRANSIENT,
            dependencies=["uow", "accounting_orchestrator"],
        )

        # Subscribe InvoicePostedEvent to the event bus.
        # The GL entry itself is created by InvoiceOrchestrator; this handler
        # only performs post-posting follow-ups, so it must not double-post.
        try:
            event_bus = container.resolve("event_bus")
            event_bus.add_handler(
                "InvoicePostedEvent",
                lazy_event_handler(container, "invoice_posted_handler"),
            )
            logger.info("Registered InvoicePostedEventHandler")
        except Exception as e:
            logger.error(f"Failed to register InvoicePostedEventHandler: {e}")

        logger.info("SalesCycleModule (M3.1 Phase 1) registered: "
                     "invoice_orchestrator, payment_workflow_service, "
                     "trial_balance_service")
