# core/tests/integration/test_purchase_lifecycle.py
"""M3.3 — Purchasing lifecycle: supplier → PO → post → receive → invoice.

Proof rule: "الدليل = صفّ في القاعدة". Tests drive the real Postgres
repositories through the real `bootstrap.uow()` session and assert rows land
in `suppliers`, `purchase_orders`, `purchase_order_lines`, `grn_items`,
`stock_movements` and `journal_entries`. GL posting passes through the real
``AccountingOrchestrator`` (G1).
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


def _po_status(number):
    with bootstrap.uow() as u:
        return u.session.execute(
            text("SELECT status, total_amount, currency, payment_terms, journal_entry_id "
                 "FROM purchase_orders WHERE number = :n"),
            {"n": number},
        ).mappings().first()


def _je_lines(je_id):
    # journal_lines carries account_id (uuid); the business code lives on
    # accounts. JOIN is the real-schema way to read the posted account codes.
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
    return facade.create_supplier("مورد تجريبي", country="JO", credit_limit="0")


_PO_LINES = [
    {"product_code": "M33-RAW-001", "product_name": "خشة خشب", "qty": 10, "unit_price": 5.00},
    {"product_code": "M33-RAW-002", "product_name": "مكمّن دهان", "qty": 2, "unit_price": 12.50},
]


@pytest.fixture
def posted_po(facade, supplier):
    po_number = facade.create_purchase_order(supplier, _PO_LINES, currency="USD",
                                             payment_terms="net_30")
    facade.post_purchase_order(po_number)
    return po_number


# --------------------------------------------------------------------- supplier
class TestSupplierCreation:

    def test_supplier_persists_a_row(self, facade):
        before = _count("suppliers")
        code = facade.create_supplier("مورد جديد", country="EG", credit_limit="5000")
        after = _count("suppliers")
        assert after >= before + 1, "supplier row must persist"
        with bootstrap.uow() as u:
            row = u.session.execute(
                text("SELECT code, name, status, currency FROM suppliers WHERE code = :c"),
                {"c": code},
            ).mappings().first()
        assert row is not None and row["name"] == "مورد جديد" and row["status"] == "active"

    def test_supplier_defaults_country_is_required(self, facade):
        code = facade.create_supplier("مورد بلاد", country="SA")
        with bootstrap.uow() as u:
            row = u.session.execute(
                text("SELECT country FROM suppliers WHERE code = :c"), {"c": code}
            ).mappings().first()
        assert row["country"] == "SA"


# --------------------------------------------------------------------- purchase order
class TestPurchaseOrderLifecycle:

    def test_create_po_is_draft_with_lines(self, facade, supplier):
        before = _count("purchase_orders")
        po_number = facade.create_purchase_order(supplier, _PO_LINES, payment_terms="net_45")
        after = _count("purchase_orders")
        assert after >= before + 1
        info = _po_status(po_number)
        assert info["status"] == "draft"
        assert info["payment_terms"] == "net_45"
        assert Decimal(str(info["total_amount"])) == Decimal("75.00")

    def test_po_lines_persist_ordered_quantity(self, facade, supplier):
        po_number = facade.create_purchase_order(supplier, _PO_LINES)
        with bootstrap.uow() as u:
            rows = u.session.execute(
                text("SELECT product_code, quantity, received_quantity FROM purchase_order_lines "
                     "WHERE order_id = (SELECT id FROM purchase_orders WHERE number = :n) "
                     "ORDER BY line_order"),
                {"n": po_number},
            ).mappings().all()
        assert {r["product_code"] for r in rows} == {"M33-RAW-001", "M33-RAW-002"}
        assert all(r["received_quantity"] == 0 for r in rows)
        assert sum(Decimal(str(r["quantity"])) for r in rows) == Decimal("12")

    def test_post_po_flips_to_posted(self, facade, supplier):
        po_number = facade.create_purchase_order(supplier, _PO_LINES)
        facade.post_purchase_order(po_number)
        assert _po_status(po_number)["status"] == "posted"

    def test_total_amount_equals_sum_of_lines(self, facade, supplier):
        po_number = facade.create_purchase_order(supplier, _PO_LINES)
        assert Decimal(str(_po_status(po_number)["total_amount"])) == Decimal("75.00")

    @pytest.mark.parametrize("terms", ["cash", "net_15", "net_30", "net_45", "net_60"])
    def test_every_payment_term_enum_is_accepted(self, facade, supplier, terms):
        po_number = facade.create_purchase_order(supplier, _PO_LINES, payment_terms=terms)
        assert _po_status(po_number)["payment_terms"] == terms


# --------------------------------------------------------------------- receiving
class TestGoodsReceipt:

    def test_receive_full_creates_grn_and_movement(self, posted_po, facade):
        before_grn = _count("grn_items")
        res = facade.receive(posted_po, [
            {"product_code": "M33-RAW-001", "qty": 10},
            {"product_code": "M33-RAW-002", "qty": 2},
        ])
        assert _count("grn_items") >= before_grn + 2
        assert _count("stock_movements", "reference_type='grn' AND reference_id=:r",
                      {"r": res["grn_number"]}) >= 2
        assert res["movement_count"] == 2
        assert res["status"] == "fully_received"

    def test_receive_posts_accrual_journal_entry(self, posted_po, facade):
        before = _count("journal_entries")
        res = facade.receive(posted_po, [
            {"product_code": "M33-RAW-001", "qty": 10},
            {"product_code": "M33-RAW-002", "qty": 2},
        ])
        assert _count("journal_entries") >= before + 1, "receipt must post a JE"
        with bootstrap.uow() as u:
            row = u.session.execute(
                 text("SELECT is_posted, transaction_type FROM journal_entries WHERE id = CAST(:id AS uuid)"),
                {"id": res["journal_entry_id"]},
            ).mappings().first()
        assert row is not None and row["is_posted"] is True
        lines = _je_lines(res["journal_entry_id"])
        codes = {l["account_code"] for l in lines}
        assert "1030" in codes and "2110" in codes
        # JE must be balanced per currency
        dr = sum(Decimal(str(l["debit_amount"])) for l in lines)
        cr = sum(Decimal(str(l["credit_amount"])) for l in lines)
        assert dr == cr

    def test_receive_flips_po_to_fully_received(self, posted_po, facade):
        facade.receive(posted_po, [
            {"product_code": "M33-RAW-001", "qty": 10},
            {"product_code": "M33-RAW-002", "qty": 2},
        ])
        assert _po_status(posted_po)["status"] == "fully_received"

    def test_partial_receive_then_complete(self, facade, supplier):
        po_number = facade.create_purchase_order(supplier, _PO_LINES)
        facade.post_purchase_order(po_number)
        facade.receive(po_number, [{"product_code": "M33-RAW-001", "qty": 4}])
        assert _po_status(po_number)["status"] == "partially_received"
        facade.receive(po_number, [
            {"product_code": "M33-RAW-001", "qty": 6},
            {"product_code": "M33-RAW-002", "qty": 2},
        ])
        assert _po_status(po_number)["status"] == "fully_received"

    def test_over_receipt_is_rejected(self, posted_po, facade):
        with pytest.raises(ValueError):
            facade.receive(posted_po, [{"product_code": "M33-RAW-001", "qty": 100}])

    def test_receiving_unposted_po_is_rejected(self, facade, supplier):
        po_number = facade.create_purchase_order(supplier, _PO_LINES)  # draft
        with pytest.raises(ValueError):
            facade.receive(po_number, [{"product_code": "M33-RAW-001", "qty": 1}])

    def test_grn_row_extended_cost(self, posted_po, facade):
        facade.receive(posted_po, [{"product_code": "M33-RAW-001", "qty": 10}])
        with bootstrap.uow() as u:
            row = u.session.execute(
                text("SELECT received_quantity, unit_price, extended_cost FROM grn_items "
                     "WHERE purchase_order_number = :p AND product_code = :pc"),
                {"p": posted_po, "pc": "M33-RAW-001"},
            ).mappings().first()
        assert Decimal(str(row["received_quantity"])) == Decimal("10")
        assert Decimal(str(row["extended_cost"])) == Decimal("50.00")

    def test_stock_movement_records_unit_cost(self, posted_po, facade):
        facade.receive(posted_po, [{"product_code": "M33-RAW-001", "qty": 10}])
        with bootstrap.uow() as u:
            row = u.session.execute(
                text("SELECT quantity, unit_cost FROM stock_movements "
                     "WHERE entity_id = 'M33-RAW-001' AND movement_type='purchase' "
                     "ORDER BY movement_date DESC LIMIT 1"),
            ).mappings().first()
        assert Decimal(str(row["quantity"])) == Decimal("10")
        assert Decimal(str(row["unit_cost"])) == Decimal("5")

    def test_receive_records_journal_entry_id_on_po(self, posted_po, facade):
        res = facade.receive(posted_po, [{"product_code": "M33-RAW-001", "qty": 10}])
        info = _po_status(posted_po)
        assert info["journal_entry_id"] == res["journal_entry_id"]

    def test_receive_single_line_then_other_line(self, facade, supplier):
        po_number = facade.create_purchase_order(supplier, _PO_LINES)
        facade.post_purchase_order(po_number)
        facade.receive(po_number, [{"product_code": "M33-RAW-002", "qty": 2}])
        assert _po_status(po_number)["status"] == "partially_received"

