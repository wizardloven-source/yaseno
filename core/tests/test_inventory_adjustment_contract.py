"""M3.2 — adjustment endpoint contract, proven over real HTTP + real rows.

The inventory screen's "تطبيق التعديل" button posts
`/api/inventory/movements/adjustment`. Two defects hid behind it:

  1. `unit_cost` was a *required* field on the request model, but the screen
     never sends it — so the button could only ever fail with 422. Green
     screens hid a request that could not succeed.
  2. `old_quantity` was taken from the client, so a caller could claim any
     book quantity they liked and the variance would be computed against it.

Both are fixed by deriving the missing values on the server. These tests send
the *exact* payload the Flutter screen sends (no `unit_cost`) with a real JWT
and assert the resulting row in `stock_movements` — no dependency_overrides.
"""

import os
from decimal import Decimal
from uuid import uuid4

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap

ADMIN_PW = os.environ.get("YASEEN_TEST_ADMIN_PW", "AdminTest2026!")

# The exact keys the Flutter adjustment dialog sends.
_SCREEN_PAYLOAD_KEYS = {
    "entity_type", "entity_id", "old_quantity", "new_quantity", "reason",
}


@pytest.fixture(scope="module")
def auth():
    from fastapi.testclient import TestClient
    from api import app
    c = TestClient(app)
    r = c.post("/api/auth/login", json={"username": "admin", "password": ADMIN_PW})
    assert r.status_code == 200, r.text[:300]
    return {"Authorization": f"Bearer {r.json()['access_token']}"}


@pytest.fixture(scope="module")
def client():
    from fastapi.testclient import TestClient
    from api import app
    return TestClient(app)


def _count(table, where="", params=None):
    sql = f"SELECT count(*) FROM {table}"
    if where:
        sql += f" WHERE {where}"
    with bootstrap.uow() as u:
        return u.session.execute(text(sql), params or {}).scalar()


def _movement_rows(entity_id):
    with bootstrap.uow() as u:
        return u.session.execute(text(
            "SELECT movement_type, quantity, unit_cost FROM stock_movements "
            "WHERE entity_id = :e ORDER BY movement_date"
        ), {"e": entity_id}).fetchall()


def _new_product_id():
    """A UUID that does not exist in `products` (adjustments don't require an FK)."""
    return str(uuid4())


def test_screen_payload_without_unit_cost_is_accepted(client, auth):
    """
    The payload the Flutter screen actually sends must be accepted.

    Before the fix this returned 422 because `unit_cost` was required while
    the screen never sends it.
    """
    eid = _new_product_id()

    # Establish real stock first: an adjustment may only reduce what is held.
    r = client.post(
        "/api/inventory/movements/purchase",
        json={
            "entity_type": "product",
            "entity_id": eid,
            "quantity": 10,
            "unit_cost": "6.00",
            "purchase_order_id": "PO-SCREEN-PAYLOAD",
            "currency": "USD",
        },
        headers=auth,
    )
    assert r.status_code == 200 and r.json()["success"] is True, r.text[:300]

    payload = {
        "entity_type": "product",
        "entity_id": eid,
        "old_quantity": 10,
        "new_quantity": 7,
        "reason": "جرد تجريبي - عجز",
    }
    assert _SCREEN_PAYLOAD_KEYS == set(payload.keys()), (
        "test payload must mirror the Flutter screen exactly"
    )

    r = client.post(
        "/api/inventory/movements/adjustment", json=payload, headers=auth,
    )
    assert r.status_code != 422, (
        f"the screen's own payload was rejected as unprocessable: {r.text[:300]}"
    )
    assert r.status_code == 200, r.text[:400]
    body = r.json()
    assert body["success"] is True, body

    rows = _movement_rows(eid)
    adjustments = [x for x in rows if x[0] == "adjustment_out"]
    assert adjustments, "adjustment did not write an adjustment_out row"
    assert Decimal(str(adjustments[0][1])) == Decimal("3"), adjustments[0]


def test_omitting_old_quantity_uses_the_books_not_the_client(client, auth):
    """
    When `old_quantity` is omitted, the variance must be computed against the
    real book quantity. A client that could set it would be able to invent
    inventory out of nothing.
    """
    # Establish a known book quantity via a real purchase movement.
    eid = _new_product_id()
    r = client.post(
        "/api/inventory/movements/purchase",
        json={
            "entity_type": "product",
            "entity_id": eid,
            "quantity": 40,
            "unit_cost": "5.00",
            "purchase_order_id": "PO-ADJ-TEST",
            "currency": "USD",
        },
        headers=auth,
    )
    assert r.status_code == 200, r.text[:300]
    assert r.json()["success"] is True, r.text[:300]

    # Now count 30 on hand, sending NO old_quantity.
    r = client.post(
        "/api/inventory/movements/adjustment",
        json={
            "entity_type": "product",
            "entity_id": eid,
            "new_quantity": 30,
            "reason": "جرد فعلي دون إرسال رصيد الدفتر",
        },
        headers=auth,
    )
    assert r.status_code == 200, r.text[:400]
    assert r.json()["success"] is True, r.text[:400]

    rows = _movement_rows(eid)
    adjustments = [x for x in rows if x[0] == "adjustment_out"]
    assert adjustments, "no adjustment_out row was written"
    # Book was 40, counted 30 -> the variance must be 10, not something the
    # client chose.
    assert Decimal(str(adjustments[0][1])) == Decimal("10"), adjustments[0]


def test_unit_cost_defaults_to_current_average_cost(client, auth):
    """
    When `unit_cost` is omitted it must come from the item's current average
    cost, so an adjustment carries the right value into inventory.
    """
    eid = _new_product_id()
    r = client.post(
        "/api/inventory/movements/purchase",
        json={
            "entity_type": "product",
            "entity_id": eid,
            "quantity": 10,
            "unit_cost": "8.00",
            "purchase_order_id": "PO-ADJ-COST",
            "currency": "USD",
        },
        headers=auth,
    )
    assert r.status_code == 200 and r.json()["success"] is True, r.text[:300]

    r = client.post(
        "/api/inventory/movements/adjustment",
        json={
            "entity_type": "product",
            "entity_id": eid,
            "new_quantity": 14,
            "reason": "جرد - عجز دون إرسال التكلفة",
        },
        headers=auth,
    )
    assert r.status_code == 200, r.text[:400]
    assert r.json()["success"] is True, r.text[:400]

    rows = _movement_rows(eid)
    adjustments = [x for x in rows if x[0] == "adjustment_in"]
    assert adjustments, "no adjustment_in row was written"
    assert Decimal(str(adjustments[0][1])) == Decimal("4"), adjustments[0]
    # The default cost must be the book's average cost (8.00), not zero.
    assert Decimal(str(adjustments[0][2])) == Decimal("8.00"), (
        f"unit_cost should default to the current average cost, got {adjustments[0][2]}"
    )
