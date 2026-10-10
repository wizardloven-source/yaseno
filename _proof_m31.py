# Proof: Phase 1 M3.1 end-to-end against a REAL PostgreSQL database.
# Rule: "الدليل = صفّ في القاعدة" — the evidence is a row in the table.
#
# Flow proven: invoice -> journal entry -> payment -> payment line -> trial balance
#
# Usage: python _proof_m31.py

import sys
from decimal import Decimal
from datetime import date

sys.path.insert(0, r"C:\Users\MTC\Desktop\yaseeno")

from core.infrastructure.db.postgres.unit_of_work import (
    SessionFactory, PostgresUnitOfWork,
)
from core.application.accounting.orchestrator import AccountingOrchestrator
from core.application.sales_cycle.invoice_service import InvoiceOrchestrator
from core.application.sales_cycle.payment_workflow import PaymentWorkflowService
from core.application.reports.trial_balance_service import TrialBalanceService

from core.domain.invoicing.entities import Invoice, InvoiceLine
from core.domain.invoicing.value_objects import (
    InvoiceNumber, PaymentType as InvoicePaymentType,
)
from core.domain.payments.value_objects import (
    PaymentType as PayType, PaymentMethod, Money as PayMoney,
)
from core.domain.shared.value_objects import Money, AccountCode

DB = "postgresql://postgres:postgres@localhost:5432/erpya"
CUR = "USD"


def line(msg):
    print(msg, flush=True)


def as_of_today():
    from datetime import datetime, timezone
    return datetime.now(timezone.utc).date()


def main():
    factory = SessionFactory(DB)
    uow = PostgresUnitOfWork(factory)

    # Build the real dependency graph through the DI container instead of
    # hand-wiring collaborators — this proves the M3.1 wiring works as
    # the application actually boots.
    from core.bootstrap.container import DependencyContainer
    from core.bootstrap.modules import register_all_modules

    container = DependencyContainer()
    container.register_instance("session_factory", factory)
    container.register_instance("connection_string", DB)
    container.register_instance("database_url", DB)

    # Replicate the real boot order from bootstrap/startup.py: the three
    # buses are registered BEFORE register_all_modules() so that module
    # configure() hooks can subscribe their event handlers.
    from core.infrastructure.bus.in_memory_event_bus import InMemoryEventBus
    from core.infrastructure.messaging.command_bus import CommandBus
    from core.infrastructure.messaging.query_bus import QueryBus
    from core.domain.shared.clock import SystemClock

    container.register_instance("clock", SystemClock())
    container.register_instance("event_bus", InMemoryEventBus())
    container.register_instance("command_bus", CommandBus())
    container.register_instance("query_bus", QueryBus())

    register_all_modules(container, {"database_url": DB})
    line("boot: buses + all modules registered")

    with uow:
        container.register_instance("uow", uow)
        container.register_instance("session", uow.session)

        acct = container.resolve("accounting_orchestrator")
        inv_svc = container.resolve("invoice_orchestrator")
        pay_svc = container.resolve("payment_workflow_service")
        tb_svc = TrialBalanceService(uow)
        line("resolved via container: invoice_orchestrator, "
             "payment_workflow_service, accounting_orchestrator")

        # ---- 1. Invoice draft -> posted (journal entry) ----
        invoice = inv_svc.create_invoice(
            customer_id="CUST-PROOF", customer_name="Proof Customer",
            currency=CUR, payment_type=InvoicePaymentType.CREDIT,
            lines=[{
                "product_code": "PROOF-1", "product_name": "Proof Item",
                "quantity": "2", "unit_price": "100", "tax_rate": "0",
                "tax_amount": "0",
            }],
            invoice_number=None, created_by="proof",
        )
        invoice.set_accounting_settings(
            cash_account=AccountCode("1100"), receivables_account=AccountCode("1300"),
            revenue_account=AccountCode("4010"), tax_payable_account=AccountCode("2200"),
            tax_receivable_account=AccountCode("2220"),
        )

        r1 = inv_svc.post_invoice(invoice, posted_by="proof")
        line(f"invoice_number={str(invoice.number)} status={invoice.status.value} "
             f"total={invoice.total_with_tax.amount}")
        line(f"post_invoice success={r1.success} journal_entry_id={r1.journal_entry_id}")
        if not r1.success:
            line(f"ERRORS: {r1.errors}")
        uow.invoices.save(invoice)   # single save: post_invoice already posted the JE
        uow.flush()
        inv_no = str(invoice.number)

        # ---- 2. Payment -> allocation line -> completed (journal entry) ----
        # BANK path (TRANSFER) rather than CASH: the funds table is empty and
        # Payment.can_complete() correctly requires a fund for cash receipts.
        payment = pay_svc.create_payment(
            payment_type=PayType.RECEIVE,
            amount=PayMoney(Decimal("200"), CUR),
            payment_method=PaymentMethod.TRANSFER,
            customer_id="CUST-PROOF", customer_name="Proof Customer",
            fund_id=None, created_by="proof",
        )
        pay_svc.add_payment_line(
            payment, reference_type="invoice", reference_id=str(invoice.id),
            amount=PayMoney(Decimal("200"), CUR), notes="proof allocation",
        )
        line(f"payment_code={payment.code} lines={len(payment.lines)} "
             f"status={payment.status.value}")

        r2 = pay_svc.complete_payment(payment, completed_by="proof")
        line(f"complete_payment success={r2.success} journal_entry_id={r2.journal_entry_id}")
        if not r2.success:
            line(f"ERRORS: {r2.errors}")
        # complete_payment() persists the payment + its lines; do not save twice
        # (a second save trips the optimistic-locking version check).
        uow.flush()

        # ---- 3. Trial balance report (real read) ----
        report = tb_svc.get_trial_balance(currency=CUR)
        line(f"trial_balance rows={len(report.rows)} "
             f"debit={report.total_debit} credit={report.total_credit} "
             f"balanced={report.is_balanced}")

        recon = tb_svc.reconcile(currency=CUR)
        line(f"reconcile balanced={recon.is_balanced} entries={recon.entry_count} "
             f"invoice_entries={recon.invoice_entries} payment_entries={recon.payment_entries}")

        # Diagnostic: what does the journal repo actually return?
        jrepo = uow.journal_entries
        line(f"journal_repo class = {type(jrepo).__name__}")
        all_entries = jrepo.list_all()
        posted = [e for e in all_entries if e.is_posted]
        line(f"repo.list_all() -> {len(all_entries)} entries, {len(posted)} posted")
        line(f"as_of used by report = {as_of_today()}")

        from datetime import datetime, timezone
        cutoff = as_of_today()
        future = [e for e in posted if e.date.date() > cutoff]
        line(f"posted entries with date AFTER as_of: {len(future)}")
        for e in future[:8]:
            line(f"    after cutoff: {e.date.isoformat()} posted={e.is_posted} "
                 f"tt={e.transaction_type!r}")
        within = [e for e in posted if e.date.date() <= cutoff]
        line(f"posted entries within cutoff: {len(within)}")
        for e in within[:8]:
            line(f"    within: {e.date.isoformat()} tt={e.transaction_type!r}")

        uow.commit()

    # ---- 4. THE EVIDENCE: count rows in the database ----
    import psycopg2
    conn = psycopg2.connect(DB)
    cur = conn.cursor()
    counts = {}
    for t in ("invoices", "journal_entries", "journal_lines",
              "payments", "payment_lines"):
        cur.execute(f"SELECT count(*) FROM {t}")
        counts[t] = cur.fetchone()[0]
    cur.execute(
        "SELECT count(*) FROM payment_lines WHERE reference_id = %s",
        (str(invoice.id),),
    )
    counts["payment_lines_for_this_invoice"] = cur.fetchone()[0]
    cur.execute(
        "SELECT column_name FROM information_schema.columns "
        "WHERE table_name='journal_entries' ORDER BY ordinal_position"
    )
    je_cols = [r[0] for r in cur.fetchall()]
    line(f"journal_entries columns: {je_cols}")

    ref_col = next(
        (c for c in ("reference_number", "reference", "source_number", "number")
         if c in je_cols), None,
    )
    if ref_col:
        status_col = "is_posted" if "is_posted" in je_cols else je_cols[-1]
        cur.execute(
            f"SELECT {ref_col}, transaction_type, {status_col} "
            f"FROM journal_entries WHERE {ref_col} = %s",
            (inv_no,),
        )
        counts["journal_for_this_invoice"] = cur.fetchall()
    else:
        counts["journal_for_this_invoice"] = "no reference column found"
    cur.close()
    conn.close()

    line("\n=== DB ROW COUNTS (the evidence) ===")
    for k, v in counts.items():
        line(f"  {k} = {v}")

    ok = (
        counts["invoices"] >= 1
        and counts["journal_entries"] >= 2
        and counts["payment_lines"] >= 1
        and counts["payment_lines_for_this_invoice"] >= 1
        and report.rows
        and recon.is_balanced
    )
    line(f"\n=== ACCEPTANCE: {'PASS' if ok else 'FAIL'} ===")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
