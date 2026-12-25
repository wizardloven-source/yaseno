# -*- coding: utf-8 -*-
"""Regression contract: cancelling a draft invoice must persist.

Guards a real defect: `CancelInvoiceHandler` assigned the raw string
``"cancelled"`` to ``Invoice.status`` (typed as ``InvoiceStatus``), while the
repository persists it via ``invoice.status.value``. Every cancel call
therefore failed at runtime with::

    AttributeError: 'str' object has no attribute 'value'

while the API still answered ``200`` with ``success=False``.
"""
import os

import pytest

PW = os.environ.get("YASEEN_TEST_ADMIN_PW", "Admin@123456")


@pytest.fixture(scope="module")
def client():
    from fastapi.testclient import TestClient

    import api

    return TestClient(api.app)


def _token(client):
    r = client.post("/api/auth/login", json={"username": "admin", "password": PW})
    assert r.status_code == 200, r.text
    tok = r.json().get("access_token")
    assert tok, r.text
    return {"Authorization": "Bearer %s" % tok}


def _first(client, headers, path):
    r = client.get(path, headers=headers)
    assert r.status_code == 200, r.text
    items = (r.json().get("data") or {}).get("items") or []
    assert items, "no rows from %s" % path
    return items[0]


def test_cancelling_a_draft_invoice_persists_cancelled_status(client):
    headers = _token(client)

    customer = _first(client, headers, "/api/customers?limit=1&offset=0")
    product = _first(client, headers, "/api/products?limit=1&offset=0")

    created = client.post(
        "/api/invoices",
        headers=headers,
        json={
            "customer_id": customer["id"],
            "customer_name": customer.get("name") or "CANCEL-CONTRACT",
            "currency": customer.get("currency") or "IQD",
            "payment_type": "credit",
            "notes": "INV-CANCEL-CONTRACT",
            "lines": [
                {
                    "product_code": product.get("code"),
                    "product_name": product.get("name"),
                    "quantity": 1,
                    "unit_price": 1,
                    "discount_percent": 0,
                }
            ],
        },
    )
    assert created.status_code in (200, 201), created.text
    body = created.json()
    assert body.get("success") is True, body
    invoice_id = (body.get("data") or {}).get("id")
    assert invoice_id, body

    try:
        got = client.get("/api/invoices/%s" % invoice_id, headers=headers)
        assert got.status_code == 200, got.text
        assert (got.json().get("data") or {}).get("status") == "draft"

        cancelled = client.post(
            "/api/invoices/%s/cancel" % invoice_id,
            headers=headers,
            json={"reason": "regression contract"},
        )
        assert cancelled.status_code == 200, cancelled.text
        payload = cancelled.json()

        # The bug surfaced exactly here: HTTP 200 but success=False with
        # "'str' object has no attribute 'value'".
        assert payload.get("success") is True, payload
        assert "value" not in (payload.get("message") or ""), payload

        after = client.get("/api/invoices/%s" % invoice_id, headers=headers)
        assert after.status_code == 200, after.text
        assert (after.json().get("data") or {}).get("status") == "cancelled"
    finally:
        # No DELETE route exists for invoices; leave nothing postable behind.
        client.post(
            "/api/invoices/%s/cancel" % invoice_id,
            headers=headers,
            json={"reason": "cleanup"},
        )
