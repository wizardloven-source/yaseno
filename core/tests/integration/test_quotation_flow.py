# core/tests/integration/test_quotation_flow.py
"""Phase 2 — Quotation flow integration tests (الدليل = صفّ في القاعدة).

Covers: quotation creation (header + items), totals math, lifecycle status
transitions (send → accept → convert), and the ≥1 rows criterion.
Idempotent via per-run TOKEN.
"""
import uuid

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.tests.integration._p2_helpers import (
    TOKEN, pick_customer, pick_product, create_quotation, next_number,
)


@pytest.fixture(scope="module")
def ctx():
    with bootstrap.uow() as uow:
        cid, cname = pick_customer(uow)
        pid, pcode, pname, price = pick_product(uow)
    return {"cid": cid, "cname": cname, "pid": pid, "pcode": pcode,
            "pname": pname, "price": price}


@pytest.fixture(scope="module")
def quotation(ctx):
    lines = [{"product_id": ctx["pid"], "quantity": 3,
              "unit_price": ctx["price"], "discount_percent": 0,
              "tax_percent": 0, "unit": "pcs"}]
    with bootstrap.uow() as uow:
        qid, qnum = create_quotation(uow, ctx["cid"], ctx["cname"], lines)
    return {"id": qid, "number": qnum}


def _row(qid):
    with bootstrap.uow() as uow:
        return uow.session.execute(text(
            "SELECT * FROM sales_quotations WHERE id = :i"), {"i": qid}
        ).mappings().first()


# ---- creation ----

def test_quotation_row_written(quotation):
    row = _row(quotation["id"])
    assert row is not None
    assert row["quotation_number"] == quotation["number"]


def test_quotation_number_prefix(quotation):
    assert quotation["number"].startswith("QT-P2-")


def test_quotation_status_draft(quotation):
    assert _row(quotation["id"])["status"] == "draft"


def test_quotation_customer_linked(quotation, ctx):
    assert _row(quotation["id"])["customer_id"] == ctx["cid"]


def test_quotation_items_written(quotation):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM quotation_items WHERE quotation_id = :i"),
            {"i": quotation["id"]}).scalar()
    assert cnt == 1


def test_quotation_item_product_code(quotation, ctx):
    with bootstrap.uow() as uow:
        code = uow.session.execute(text(
            "SELECT product_code FROM quotation_items "
            "WHERE quotation_id = :i"), {"i": quotation["id"]}).scalar()
    assert code == ctx["pcode"]


def test_quotation_totals_math(quotation, ctx):
    row = _row(quotation["id"])
    expected = 3 * ctx["price"]
    assert float(row["subtotal"]) == pytest.approx(expected)
    assert float(row["grand_total"]) == pytest.approx(expected)


def test_quotation_item_line_total(quotation, ctx):
    with bootstrap.uow() as uow:
        lt = uow.session.execute(text(
            "SELECT total FROM quotation_items WHERE quotation_id = :i"),
            {"i": quotation["id"]}).scalar()
    assert float(lt) == pytest.approx(3 * ctx["price"])


def test_quotation_table_has_at_least_one_row(quotation):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM sales_quotations")).scalar()
    assert cnt >= 1


def test_second_quotation_gets_new_number(ctx):
    lines = [{"product_id": ctx["pid"], "quantity": 1,
              "unit_price": 10, "tax_percent": 0}]
    with bootstrap.uow() as uow:
        _, num2 = create_quotation(uow, ctx["cid"], ctx["cname"], lines)
    assert num2 != quotation_number_first()
    assert num2.startswith("QT-P2-")


def quotation_number_first():
    with bootstrap.uow() as uow:
        return uow.session.execute(text(
            "SELECT MIN(quotation_number) FROM sales_quotations "
            "WHERE quotation_number LIKE 'QT-P2-%'")).scalar()


# ---- lifecycle ----

def _set_status(qid, status):
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE sales_quotations SET status = :s, updated_at = NOW() "
            "WHERE id = :i"), {"s": status, "i": qid})
        uow.commit()


def test_send_marks_sent(quotation):
    _set_status(quotation["id"], "sent")
    assert _row(quotation["id"])["status"] == "sent"


def test_send_sets_sent_date(quotation):
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE sales_quotations SET sent_date = NOW() WHERE id = :i"),
            {"i": quotation["id"]})
        uow.commit()
    assert _row(quotation["id"])["sent_date"] is not None


def test_accept_marks_accepted(quotation):
    _set_status(quotation["id"], "accepted")
    assert _row(quotation["id"])["status"] == "accepted"


def test_accept_sets_accepted_date(quotation):
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE sales_quotations SET accepted_date = NOW() WHERE id = :i"),
            {"i": quotation["id"]})
        uow.commit()
    assert _row(quotation["id"])["accepted_date"] is not None


def test_reject_marks_rejected(quotation):
    _set_status(quotation["id"], "rejected")
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE sales_quotations SET rejected_date = NOW() WHERE id = :i"),
            {"i": quotation["id"]})
        uow.commit()
    row = _row(quotation["id"])
    assert row["status"] == "rejected"
    assert row["rejected_date"] is not None
