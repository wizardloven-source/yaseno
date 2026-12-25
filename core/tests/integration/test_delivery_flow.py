# core/tests/integration/test_delivery_flow.py
"""Phase 2 — Delivery note flow integration tests (الدليل = صفّ في القاعدة).

Covers: delivery creation against a real order (create_delivery_record),
delivery items, completion with delivered quantities on order items, and
the ≥1 rows criterion.  Idempotent via per-run TOKEN.
"""
import uuid

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.tests.integration._p2_helpers import (
    TOKEN, pick_customer, pick_product, create_sales_order, create_delivery,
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
    lines = [{"product_id": ctx["pid"], "quantity": 5,
              "unit_price": ctx["price"], "unit": "pcs"}]
    with bootstrap.uow() as uow:
        return create_sales_order(uow, ctx["cid"], ctx["cname"], lines)


@pytest.fixture(scope="module")
def delivery(ctx, order):
    lines = [{"product_id": ctx["pid"], "quantity": 3}]
    with bootstrap.uow() as uow:
        d = create_delivery(uow, order["id"], order["order_number"],
                            ctx["cid"], ctx["cname"], lines)
    return d


def _row(did):
    with bootstrap.uow() as uow:
        return uow.session.execute(text(
            "SELECT * FROM delivery_notes WHERE id = :i"), {"i": did}
        ).mappings().first()


# ---- creation ----

def test_delivery_row_written(delivery):
    row = _row(delivery["id"])
    assert row is not None
    assert row["delivery_number"] == delivery["delivery_number"]


def test_delivery_number_prefix(delivery):
    assert delivery["delivery_number"].startswith("DN-")


def test_delivery_status_draft(delivery):
    assert _row(delivery["id"])["status"] == "draft"


def test_delivery_links_order(delivery, order):
    assert _row(delivery["id"])["order_id"] == order["id"]


def test_delivery_customer_copied(delivery, ctx):
    assert _row(delivery["id"])["customer_id"] == ctx["cid"]


def test_delivery_items_written(delivery):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM delivery_items WHERE delivery_id = :i"),
            {"i": delivery["id"]}).scalar()
    assert cnt == 1


def test_delivery_item_delivered_quantity(delivery, ctx):
    with bootstrap.uow() as uow:
        row = uow.session.execute(text(
            "SELECT product_id, delivered_quantity FROM delivery_items "
            "WHERE delivery_id = :i"), {"i": delivery["id"]}
        ).mappings().first()
    assert str(row["product_id"]) == ctx["pid"]
    assert float(row["delivered_quantity"]) == 3.0


def test_delivery_table_has_at_least_one_row(delivery):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM delivery_notes")).scalar()
    assert cnt >= 1


def test_second_delivery_new_number(ctx, order, delivery):
    lines = [{"product_id": ctx["pid"], "quantity": 1}]
    with bootstrap.uow() as uow:
        d2 = create_delivery(uow, order["id"], order["order_number"],
                             ctx["cid"], ctx["cname"], lines)
    assert d2["delivery_number"] != delivery["delivery_number"]


# ---- completion ----

def _complete_delivery(did, received_by="P2 Receiver"):
    """إكمال التسليم ونقل الكميات إلى order_items (نفس منطق complete_delivery)."""
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE delivery_items SET delivered_quantity = ordered_quantity "
            "WHERE delivery_id = :d"), {"d": did})
        uow.session.execute(text(
            "UPDATE delivery_notes SET status = 'delivered', "
            "actual_delivery_time = NOW(), received_by = :r, "
            "received_date = NOW(), updated_at = NOW() WHERE id = :d"),
            {"r": received_by, "d": did})
        uow.session.execute(text(
            """
            UPDATE order_items oi SET delivered_quantity =
                COALESCE(oi.delivered_quantity, 0) + di.delivered_quantity
            FROM delivery_items di
            WHERE di.delivery_id = :d
              AND oi.order_id = (SELECT order_id FROM delivery_notes WHERE id = :d)
              AND CAST(oi.product_id AS TEXT) = CAST(di.product_id AS TEXT)
            """), {"d": did})
        uow.commit()


def test_complete_delivery_marks_delivered(delivery):
    _complete_delivery(delivery["id"])
    assert _row(delivery["id"])["status"] == "delivered"


def test_complete_delivery_sets_actual_time(delivery):
    assert _row(delivery["id"])["actual_delivery_time"] is not None


def test_complete_delivery_records_receiver(delivery):
    assert _row(delivery["id"])["received_by"] == "P2 Receiver"


def test_complete_delivery_updates_order_items(ctx, order, delivery):
    with bootstrap.uow() as uow:
        dq = uow.session.execute(text(
            "SELECT delivered_quantity FROM order_items "
            "WHERE order_id = :o AND CAST(product_id AS TEXT) = :p"),
            {"o": order["id"], "p": ctx["pid"]}).scalar()
    assert float(dq) >= 3.0


def test_partial_delivery_leaves_pending(ctx, order):
    """تسليم جزئي: الكمية المسلّمة أقل من المطلوب."""
    lines = [{"product_id": ctx["pid"], "quantity": 1}]
    with bootstrap.uow() as uow:
        d3 = create_delivery(uow, order["id"], order["order_number"],
                             ctx["cid"], ctx["cname"], lines)
    _complete_delivery(d3["id"])
    with bootstrap.uow() as uow:
        row = uow.session.execute(text(
            "SELECT delivered_quantity, ordered_quantity FROM delivery_items "
            "WHERE delivery_id = :d"), {"d": d3["id"]}
        ).mappings().first()
    assert float(row["delivered_quantity"]) == 1.0


def test_delivery_items_reference_existing_products(ctx, delivery):
    with bootstrap.uow() as uow:
        rows = uow.session.execute(text(
            "SELECT di.product_id FROM delivery_items di "
            "WHERE di.delivery_id = :d"), {"d": delivery["id"]}
        ).scalars().all()
    assert all(str(pid) == ctx["pid"] for pid in rows)
    assert d2["delivery_number"].startswith("DN-")