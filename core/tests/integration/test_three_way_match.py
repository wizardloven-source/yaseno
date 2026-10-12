# core/tests/integration/test_three_way_match.py
"""M3.3 — 3-way matching (PO / GRN / supplier invoice).

Proof rule: "الدليل = صفّ في القاعدة". Drives the real Postgres repositories
through `bootstrap.uow()` and asserts rows land in `supplier_invoices`,
`supplier_invoice_lines` and `journal_entries`. A fully-matched invoice posts a
balanced JE (Dr 2110 Trade payables / Cr 1030 Inventory); a mismatch is flagged
and does NOT post.
"""

from decimal import Decimal

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.application.purchasing.purchasing_facade import PurchasingFacade


# --------------------------------------------------------------------- helpers
def _count(table, where="", params=None):
    sql = f"SELECT count(*) FROM {table}"
    if where:
        sql += f" WHERE {where}"
    with bootstrap.uow() as u:
        return u.session.execute(text(sql), params or {}).scalar()


def _inv(inv_number):
    with bootstrap.uow() as u:
        return u.session.execute(
            text("SELECT id, number, match_status, matched, total_amount, "
                 "journal_entry_id FROM supplier_invoices WHERE number = :n"),
            {"n": inv_number},
        ).mappings().first()


def _je_lines(je_id):
    with bootstrap.uow() as u:
        return u.session.execute(
            text("SELECT a.code AS account_code, jl.debit_amount, jl.credit_amount "
                 "FROM journal_lines jl JOIN accounts a ON a.id = jl.account_id "
                 "WHERE jl.journal_entry_id = CAST(:je AS uuid)"),
            {"je": str(je_id)},
        ).mappings().all()


# --------------------------------------------------------------------- fixtures
@pytest.fixture(scope="module")
def facade():
    f = PurchasingFacade()
    f.ensure_schema()
    return f


@pytest.fixture
def supplier(facade):
    return facade.create_supplier("مورد مطابقة", country="JO", credit_limit="0")


_PO_LINES = [
    {"product_code": "M33-RAW-001", "product_name": "خشة خشب", "qty": 10, "unit_price": 5.00},
    {"product_code": "M33-RAW-002", "product_name": "مكمّن دهان", "qty": 2, "unit_price": 12.50},
]


@pytest.fixture
def received_po(facade, supplier):
    """A PO that has been posted and fully received (GRN written)."""
    po_number = facade.create_purchase_order(supplier, _PO_LINES, currency="USD",
                                             payment_terms="net_30")
    facade.post_purchase_order(po_number)
    facade.receive(po_number, [
        {"product_code": "M33-RAW-001", "qty": 10},
        {"product_code": "M33-RAW-002", "qty": 2},
    ])
    return po_number


# --------------------------------------------------------------------- invoice creation
class TestSupplierInvoiceCreation:

    def test_invoice_persists_a_row(self, facade, received_po):
        before = _count("supplier_invoices")
        res = facade.create_supplier_invoice(received_po, [
            {"product_code": "M33-RAW-001", "qty": 10},
            {"product_code": "M33-RAW-002", "qty": 2},
        ])
        assert _count("supplier_invoices") >= before + 1
        row = _inv(res["invoice_number"])
        assert row is not None
        assert Decimal(str(row["total_amount"])) == Decimal("75.00")

    def test_invoice_lines_persist(self, facade, received_po):
        res = facade.create_supplier_invoice(received_po, [
            {"product_code": "M33-RAW-001", "qty": 10},
            {"product_code": "M33-RAW-002", "qty": 2},
        ])
        n = _count("supplier_invoice_lines", "invoice_id=:i", {"i": res["invoice_id"]})
        assert n == 2, "both invoice lines must persist"


# --------------------------------------------------------------------- matching logic
class TestThreeWayMatch:

    def test_matching_invoice_is_flagged_matched(self, facade, received_po):
        res = facade.create_supplier_invoice(received_po, [
            {"product_code": "M33-RAW-001", "qty": 10},
            {"product_code": "M33-RAW-002", "qty": 2},
        ])
        assert res["match_status"] == "matched"
        assert res["matched"] is True
        row = _inv(res["invoice_number"])
        assert row["matched"] is True and row["match_status"] == "matched"

    def test_matched_invoice_posts_balanced_je(self, facade, received_po):
        before = _count("journal_entries")
        res = facade.create_supplier_invoice(received_po, [
            {"product_code": "M33-RAW-001", "qty": 10},
            {"product_code": "M33-RAW-002", "qty": 2},
        ])
        assert _count("journal_entries") >= before + 1, "matched invoice must post a JE"
        row = _inv(res["invoice_number"])
        assert row["journal_entry_id"] is not None
        lines = _je_lines(row["journal_entry_id"])
        codes = {l["account_code"] for l in lines}
        assert "2110" in codes and "1030" in codes
        dr = sum(Decimal(str(l["debit_amount"])) for l in lines)
        cr = sum(Decimal(str(l["credit_amount"])) for l in lines)
        assert dr == cr, "invoice JE must balance"

    def test_quantity_mismatch_is_flagged(self, facade, received_po):
        # Supplier billed more units than were received on the GRN.
        res = facade.create_supplier_invoice(received_po, [
            {"product_code": "M33-RAW-001", "qty": 12},
            {"product_code": "M33-RAW-002", "qty": 2},
        ])
        assert res["match_status"] == "mismatch"
        assert res["matched"] is False
        row = _inv(res["invoice_number"])
        assert row["journal_entry_id"] is None, "a mismatch must not post a JE"

    def test_price_mismatch_is_flagged(self, facade, received_po):
        # Supplier billed a higher unit price than on the GRN.
        res = facade.create_supplier_invoice(received_po, [
            {"product_code": "M33-RAW-001", "qty": 10, "unit_price": 6.00},
            {"product_code": "M33-RAW-002", "qty": 2, "unit_price": 12.50},
        ])
        assert res["match_status"] == "mismatch"
        assert res["matched"] is False
