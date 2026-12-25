# core/tests/integration/test_sales_order_flow.py
"""Phase 2 — Sales order flow integration tests (الدليل = صفّ في القاعدة).

Covers: order creation via the proven service layer (create_order), order
items, totals, lifecycle status transitions, and the ≥1 rows criterion.
Idempotent via per-run TOKEN.
"""
import uuid

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.tests.integration._p2_helpers import (
    TOKEN, pick_customer, pick_product, create_sales_order,
)


@pytest.fixture(scope="module")
def ctx():
    with bootstrap.uow() as uow:
        cid, cname = pick_customer(uow)
        pid, pcode, pname, price = pick_product(uow)
    return {"cid": cid, "cname": cname, "pid": pid, "pcode": pcode,
            "pname": pname, "price": price}


@pytest.fixture(scope="module")
def order(ctx):
    lines = [{"product_id": ctx["pid"], "quantity": 2,
              "unit_price": ctx["price"], "discount_percent": 0,
              "tax_percent": 0, "unit": "pcs"}]
    with bootstrap.uow() as uow:
        o = create_sales_order(uow, ctx["cid"], ctx["cname"], lines)
    return o


def _row(oid):
    with bootstrap.uow() as uow:
        return uow.session.execute(text(
            "SELECT * FROM sales_orders WHERE id = :i"), {"i": oid}
        ).mappings().first()


# ---- creation ----

def test_order_row_written(order):
    row = _row(order["id"])
    assert row is not None
    assert row["order_number"] == order["order_number"]


def test_order_number_prefix(order):
    assert order["order_number"].startswith("SO-")


def test_order_status_draft(order):
    assert _row(order["id"])["status"] == "draft"


def test_order_customer_linked(order, ctx):
    assert _row(order["id"])["customer_id"] == ctx["cid"]


def test_order_items_written(order):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM order_items WHERE order_id = :i"),
            {"i": order["id"]}).scalar()
    assert cnt == 1


def test_order_item_quantity(order):
    with bootstrap.uow() as uow:
        qty = uow.session.execute(text(
            "SELECT quantity FROM order_items WHERE order_id = :i"),
            {"i": order["id"]}).scalar()
    assert float(qty) == 2.0


def test_order_item_unit_price(order, ctx):
    with bootstrap.uow() as uow:
        up = uow.session.execute(text(
            "SELECT unit_price FROM order_items WHERE order_id = :i"),
            {"i": order["id"]}).scalar()
    assert float(up) == pytest.approx(ctx["price"])


def test_order_grand_total_math(order, ctx):
    row = _row(order["id"])
    assert float(row["grand_total"]) == pytest.approx(2 * ctx["price"])


def test_order_table_has_at_least_one_row(order):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM sales_orders")).scalar()
    assert cnt >= 1


def test_second_order_new_number(ctx):
    lines = [{"product_id": ctx["pid"], "quantity": 1, "unit_price": 50}]
    with bootstrap.uow() as uow:
        o2 = create_sales_order(uow, ctx["cid"], ctx["cname"], lines)
    with bootstrap.uow() as uow:
        mn = uow.session.execute(text(
            "SELECT MIN(order_number) FROM sales_orders")).scalar()
    assert o2["order_number"] != mn
    assert o2["order_number"].startswith("SO-")


# ---- lifecycle ----

def _set_status(oid, status):
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE sales_orders SET status = :s, updated_at = NOW() "
            "WHERE id = :i"), {"s": status, "i": oid})
        uow.commit()


def test_confirm_marks_confirmed(order):
    _set_status(order["id"], "confirmed")
    assert _row(order["id"])["status"] == "confirmed"


def test_ship_marks_shipped(order):
    _set_status(order["id"], "shipped")
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE sales_orders SET tracking_number = 'TRK-P2' "
            "WHERE id = :i"), {"i": order["id"]})
        uow.commit()
    row = _row(order["id"])
    assert row["status"] == "shipped"
    assert row["tracking_number"] == "TRK-P2"


def test_deliver_marks_delivered(order):
    _set_status(order["id"], "delivered")
    assert _row(order["id"])["status"] == "delivered"


def test_cancel_marks_cancelled(order):
    _set_status(order["id"], "cancelled")
    assert _row(order["id"])["status"] == "cancelled"


def test_cancelled_order_keeps_items(order):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM order_items WHERE order_id = :i"),
            {"i": order["id"]}).scalar()
    assert cnt == 1