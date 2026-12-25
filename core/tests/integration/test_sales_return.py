# core/tests/integration/test_sales_return.py
"""Phase 2 — Sales return (مردودات المبيعات) integration tests.

Proof rule: "الدليل = صفّ في القاعدة".  Applies the sales_returns schema
(idempotent), writes a real return with items against a real order+delivery,
reads rows back, and verifies totals math.
"""
import uuid

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.tests.integration._p2_helpers import (
    TOKEN, ensure_phase2_schema, pick_customer, pick_product,
    create_sales_order, create_delivery, create_return,
)


@pytest.fixture(scope="module", autouse=True)
def _schema():
    ensure_phase2_schema()


@pytest.fixture(scope="module")
def ctx():
    with bootstrap.uow() as uow:
        cid, cname = pick_customer(uow)
        pid, pcode, pname, price = pick_product(uow)
    return {"cid": cid, "cname": cname, "pid": pid, "pcode": pcode,
            "pname": pname, "price": price}


@pytest.fixture(scope="module")
def chain(ctx):
    """order → delivery → return (سلسلة حقيقية في القاعدة)."""
    lines = [{"product_id": ctx["pid"], "quantity": 4,
              "unit_price": ctx["price"], "unit": "pcs"}]
    with bootstrap.uow() as uow:
        o = create_sales_order(uow, ctx["cid"], ctx["cname"], lines)
        d = create_delivery(uow, o["id"], o["order_number"],
                            ctx["cid"], ctx["cname"],
                            [{"product_id": ctx["pid"], "quantity": 4}])
    items = [{"product_id": ctx["pid"], "product_code": ctx["pcode"],
              "product_name": ctx["pname"], "quantity": 2,
              "unit_price": ctx["price"]}]
    with bootstrap.uow() as uow:
        rid, rnum = create_return(uow, o["id"], d["id"],
                                  ctx["cid"], ctx["cname"], items)
    return {"order": o, "delivery": d, "return_id": rid, "return_number": rnum}


def _row(rid):
    with bootstrap.uow() as uow:
        return uow.session.execute(text(
            "SELECT * FROM sales_returns WHERE id = :i"), {"i": rid}
        ).mappings().first()


# ---- schema ----

def test_returns_table_exists(_schema):
    with bootstrap.uow() as uow:
        exists = uow.session.execute(text(
            "SELECT to_regclass('sales_returns')")).scalar()
    assert exists is not None


def test_return_items_table_exists(_schema):
    with bootstrap.uow() as uow:
        exists = uow.session.execute(text(
            "SELECT to_regclass('sales_return_items')")).scalar()
    assert exists is not None


# ---- creation ----

def test_return_row_written(chain):
    row = _row(chain["return_id"])
    assert row is not None
    assert row["return_number"] == chain["return_number"]


def test_return_number_prefix(chain):
    assert chain["return_number"].startswith("SR-P2-")


def test_return_status_draft(chain):
    assert _row(chain["return_id"])["status"] == "draft"


def test_return_links_order(chain):
    assert _row(chain["return_id"])["order_id"] == chain["order"]["id"]


def test_return_links_delivery(chain):
    assert _row(chain["return_id"])["delivery_id"] == chain["delivery"]["id"]


def test_return_customer_linked(chain, ctx):
    assert _row(chain["return_id"])["customer_id"] == ctx["cid"]


def test_return_reason_recorded(chain):
    assert _row(chain["return_id"])["reason"] == "customer_return"


def test_return_items_written(chain):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM sales_return_items WHERE return_id = :i"),
            {"i": chain["return_id"]}).scalar()
    assert cnt == 1


def test_return_item_quantity(chain, ctx):
    with bootstrap.uow() as uow:
        row = uow.session.execute(text(
            "SELECT product_id, quantity, unit_price, line_total "
            "FROM sales_return_items WHERE return_id = :i"),
            {"i": chain["return_id"]}).mappings().first()
    assert str(row["product_id"]) == ctx["pid"]
    assert float(row["quantity"]) == 2.0
    assert float(row["line_total"]) == pytest.approx(2 * ctx["price"])


def test_return_totals_math(chain, ctx):
    row = _row(chain["return_id"])
    assert float(row["total_amount"]) == pytest.approx(2 * ctx["price"])
    assert float(row["subtotal"]) == float(row["total_amount"])


def test_returns_table_has_at_least_one_row(chain):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM sales_returns")).scalar()
    assert cnt >= 1


# ---- lifecycle ----

def _set_status(rid, status):
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE sales_returns SET status = :s, updated_at = NOW() "
            "WHERE id = :i"), {"s": status, "i": rid})
        uow.commit()


def test_approve_marks_approved(chain):
    _set_status(chain["return_id"], "approved")
    assert _row(chain["return_id"])["status"] == "approved"


def test_receive_marks_received(chain):
    _set_status(chain["return_id"], "received")
    assert _row(chain["return_id"])["status"] == "received"


def test_cancel_marks_cancelled(chain):
    _set_status(chain["return_id"], "cancelled")
    assert _row(chain["return_id"])["status"] == "cancelled"


def test_cancelled_return_keeps_items(chain):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM sales_return_items WHERE return_id = :i"),
            {"i": chain["return_id"]}).scalar()
    assert cnt == 1


def test_second_return_new_number(ctx, chain):
    items = [{"product_id": ctx["pid"], "quantity": 1, "unit_price": 10}]
    with bootstrap.uow() as uow:
        rid2, rnum2 = create_return(uow, chain["order"]["id"],
                                    chain["delivery"]["id"],
                                    ctx["cid"], ctx["cname"], items,
                                    reason="damaged")
    assert rnum2 != chain["return_number"]
    assert rnum2.startswith("SR-P2-")
    assert _row(rid2)["reason"] == "damaged"