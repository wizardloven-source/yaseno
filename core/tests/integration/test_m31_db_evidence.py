# core/tests/integration/test_m31_db_evidence.py
"""
Phase 1 M3.1 — DB-row evidence (الدليل = صفّ في القاعدة).

The acceptance criteria for M3.1 are not "the test passes"; they are
rows existing in PostgreSQL:
    invoices >= 1, journal_entries >= 2, payment_lines >= 1,
    a trial-balance report that opens and balances.

These tests run the real pipeline against the real database through the
real DI container. They are skipped when the database is unreachable
(never silently green).

Also guards the account-code regression: the M3.1 services must reference
codes that actually exist in the `accounts` table, or the PostingEngine
rejects every entry with "Invalid account code".
"""

import os
from pathlib import Path

import pytest


def _load_env_value(key: str) -> str | None:
    """Read `key` from the repo-root .env if it is not in the environment.

    Without this the DB-evidence tests silently skip whenever the shell has no
    DATABASE_URL exported, which is exactly the "empty green" the acceptance
    rules forbid. Skipping is still possible, but it must be a genuine
    "database unreachable", never "configuration not loaded".
    """
    val = os.environ.get(key)
    if val:
        return val
    for candidate in (
        Path(__file__).resolve().parents[3] / ".env",   # <repo>/.env
        Path(__file__).resolve().parents[2] / ".env",   # <repo>/core/.env
    ):
        try:
            if not candidate.is_file():
                continue
            for raw in candidate.read_text(encoding="utf-8").splitlines():
                line = raw.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, _, v = line.partition("=")
                if k.strip() == key:
                    return v.strip().strip("'\"") or None
        except OSError:
            continue
    return None


DB_URL = _load_env_value("TEST_DATABASE_URL") or _load_env_value("DATABASE_URL")


def _db_reachable():
    if not DB_URL:
        return False
    try:
        import psycopg2
        conn = psycopg2.connect(DB_URL, connect_timeout=3)
        conn.close()
        return True
    except Exception:
        return False


requires_db = pytest.mark.skipif(
    not _db_reachable(),
    reason="PostgreSQL not reachable - refusing to report false evidence",
)


@requires_db
def test_m31_account_codes_exist_in_chart_of_accounts():
    """The M3.1 hardcoded account codes must exist in the accounts table."""
    import psycopg2

    from core.application.sales_cycle.invoice_service import InvoiceOrchestrator
    from core.application.sales_cycle.payment_workflow import PaymentWorkflowService

    assert _db_reachable(), "database unreachable"
    conn = psycopg2.connect(DB_URL, connect_timeout=3)
    try:
        cur = conn.cursor()
        cur.execute("SELECT code FROM accounts")
        existing = {r[0] for r in cur.fetchall()}
        cur.close()
    finally:
        conn.close()

    referenced = {
        "invoice_defaults": set(InvoiceOrchestrator.DEFAULT_ACCOUNTS.values()),
        "payment": {
            PaymentWorkflowService.ACCOUNT_CASH,
            PaymentWorkflowService.ACCOUNT_BANK,
            PaymentWorkflowService.ACCOUNT_RECEIVABLES,
            PaymentWorkflowService.ACCOUNT_PAYABLES,
        },
    }
    for group, codes in referenced.items():
        missing = codes - existing
        assert not missing, (
            f"{group} references account codes absent from the chart of "
            f"accounts: {sorted(missing)} - the PostingEngine will reject "
            f"every journal entry built from them"
        )

def _boot_container(factory):
    """Build the real DI container in the same order as bootstrap/startup.py."""
    from core.bootstrap.container import DependencyContainer
    from core.bootstrap.modules import register_all_modules
    from core.infrastructure.bus.in_memory_event_bus import InMemoryEventBus
    from core.infrastructure.messaging.command_bus import CommandBus
    from core.infrastructure.messaging.query_bus import QueryBus
    from core.domain.shared.clock import SystemClock

    container = DependencyContainer()
    container.register_instance("session_factory", factory)
    container.register_instance("database_url", DB_URL)
    container.register_instance("connection_string", DB_URL)
    container.register_instance("clock", SystemClock())
    container.register_instance("event_bus", InMemoryEventBus())
    container.register_instance("command_bus", CommandBus())
    container.register_instance("query_bus", QueryBus())
    register_all_modules(container, {"database_url": DB_URL})
    return container


@requires_db
def test_m31_pipeline_writes_real_rows():
    """
    invoice -> journal entry -> payment -> payment line -> trial balance,
    evidenced by actual rows in the database.
    """
    import psycopg2
    from decimal import Decimal

    from core.infrastructure.db.postgres.unit_of_work import (
        SessionFactory, PostgresUnitOfWork,
    )
    from core.application.reports.trial_balance_service import TrialBalanceService
    from core.domain.invoicing.value_objects import PaymentType as InvoicePaymentType
    from core.domain.payments.value_objects import (
        PaymentType as PayType, PaymentMethod, Money as PayMoney,
    )
    from core.domain.shared.value_objects import AccountCode

    factory = SessionFactory(DB_URL)
    uow = PostgresUnitOfWork(factory)
    container = _boot_container(factory)

    with uow:
        container.register_instance("uow", uow)
        container.register_instance("session", uow.session)
        inv_svc = container.resolve("invoice_orchestrator")
        pay_svc = container.resolve("payment_workflow_service")
        tb_svc = TrialBalanceService(uow)

        invoice = inv_svc.create_invoice(
            customer_id="CUST-M31-TEST", customer_name="M31 Test",
            currency="USD", payment_type=InvoicePaymentType.CREDIT,
            lines=[{"product_code": "M31-1", "product_name": "Item",
                    "quantity": "2", "unit_price": "100",
                    "tax_rate": "0", "tax_amount": "0"}],
            created_by="m31-test",
        )
        invoice.set_accounting_settings(
            cash_account=AccountCode("1100"), receivables_account=AccountCode("1300"),
            revenue_account=AccountCode("4010"), tax_payable_account=AccountCode("2200"),
            tax_receivable_account=AccountCode("2220"),
        )
        r1 = inv_svc.post_invoice(invoice, posted_by="m31-test")
        assert r1.success, f"post_invoice failed: {r1.errors}"
        assert r1.journal_entry_id
        uow.invoices.save(invoice)
        uow.flush()
        inv_no = str(invoice.number)

        # TRANSFER (bank) not CASH: no funds exist in this database and
        # Payment.can_complete() rightly requires a fund for cash receipts.
        payment = pay_svc.create_payment(
            payment_type=PayType.RECEIVE,
            amount=PayMoney(Decimal("200"), "USD"),
            payment_method=PaymentMethod.TRANSFER,
            customer_id="CUST-M31-TEST", customer_name="M31 Test",
            created_by="m31-test",
        )
        pay_svc.add_payment_line(
            payment, reference_type="invoice", reference_id=str(invoice.id),
            amount=PayMoney(Decimal("200"), "USD"), notes="m31 test",
        )
        assert len(payment.lines) == 1

        r2 = pay_svc.complete_payment(payment, completed_by="m31-test")
        assert r2.success, f"complete_payment failed: {r2.errors}"
        assert r2.journal_entry_id
        uow.flush()

        report = tb_svc.get_trial_balance(currency="USD")
        assert report.rows, "trial balance report produced no rows"
        assert report.is_balanced, (
            f"trial balance does not balance: "
            f"dr={report.total_debit} cr={report.total_credit}"
        )

        uow.commit()

    # ---- The evidence: rows in the database ----
    conn = psycopg2.connect(DB_URL, connect_timeout=3)
    try:
        cur = conn.cursor()
        for table, minimum in (
            ("invoices", 1), ("journal_entries", 2), ("payment_lines", 1),
        ):
            cur.execute(f"SELECT count(*) FROM {table}")
            n = cur.fetchone()[0]
            assert n >= minimum, (
                f"ACCEPTANCE FAILED: {table} = {n}, required >= {minimum}"
            )

        cur.execute(
            "SELECT count(*) FROM payment_lines WHERE reference_id = %s",
            (str(invoice.id),),
        )
        assert cur.fetchone()[0] >= 1, "no payment_lines row references this invoice"

        cur.execute(
            "SELECT count(*) FROM journal_entries WHERE reference = %s", (inv_no,),
        )
        assert cur.fetchone()[0] >= 1, (
            f"no journal_entries row references invoice {inv_no}"
        )
        cur.close()
    finally:
        conn.close()

