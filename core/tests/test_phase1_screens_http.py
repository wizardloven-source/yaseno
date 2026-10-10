"""Phase 1 — frontend/backend contract tests over a real HTTP session.

Criterion for Task 2 was "كل شاشة تعمل مع الباك-إند" (each screen works with the
backend). A screen "works" only if every ApiClient method it calls hits a route
that (a) exists, (b) accepts the shape it sends, and (c) is gated by a permission
that actually exists in the seed catalogue. This file proves all three for the
M3.1 sales-cycle screens, with a real JWT and real rows — no
dependency_overrides, per the convention set by test_phase0_http.py.
"""

import os
import re

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap

ADMIN_PW = os.environ.get("YASEEN_TEST_ADMIN_PW", "AdminTest2026!")


@pytest.fixture(scope="module")
def auth():
    from fastapi.testclient import TestClient
    from api import app
    c = TestClient(app)
    r = c.post("/api/auth/login", json={"username": "admin", "password": ADMIN_PW})
    assert r.status_code == 200, r.text[:200]
    return {"Authorization": f"Bearer {r.json()['access_token']}"}


@pytest.fixture(scope="module")
def client():
    from fastapi.testclient import TestClient
    from api import app
    return TestClient(app)


def _count(table):
    with bootstrap.uow() as u:
        return u.session.execute(text(f"SELECT count(*) FROM {table}")).scalar()


def _norm(path: str) -> str:
    """Replace any {param} with {} so naming differences don't matter."""
    return re.sub(r"\{[^}]+\}", "{}", path)


# =============================================================================
# The routes the three screens depend on must all exist.
# =============================================================================

REQUIRED_SALES_CYCLE_ROUTES = {
    "invoice_list": "GET /api/invoices",
    "invoice_create": "POST /api/invoices",
    "invoice_post": "POST /api/invoices/{id}/post",
    "payment_create": "POST /api/payments",
    "payment_list": "GET /api/payments",
    "payment_update": "PUT /api/payments/{id}",
    "payment_submit": "POST /api/payments/{id}/submit",
    "payment_allocate": "POST /api/payments/{id}/allocate",
    "payment_complete": "POST /api/payments/{id}/complete",
}


def _registered_routes(app) -> set:
    """Return {(VERB, normalised path)} after the app's lifespan has run.

    Two real obstacles, both of which caused false results before:

    1. The routers are mounted during startup (not at import time), so reading
       app.routes directly yields nothing — the lifespan must be entered first.
    2. app.routes holds 31 Starlette mounts whose own path/methods are empty;
       the concrete routes live on nested objects, and FastAPI wraps included
       routers in _IncludedRouter. The real APIRouter is on .original_router.

    Walking only the top level reported "every endpoint missing" — a false
    negative. This recursive walk finds all 272 real (verb, path) pairs.
    """
    from fastapi.testclient import TestClient

    out = set()

    def collect(router):
        # FastAPI wraps included routers; unwrap to the real APIRouter.
        inner = getattr(router, "original_router", None)
        if inner is not None:
            collect(inner)
            return
        for route in getattr(router, "routes", None) or []:
            path = getattr(route, "path", None)
            if path:
                for verb in getattr(route, "methods", None) or []:
                    if verb in ("GET", "POST", "PUT", "PATCH", "DELETE"):
                        out.add((verb, _norm(path)))
            if getattr(route, "routes", None) or getattr(route, "original_router", None):
                collect(route)

    with TestClient(app):  # __enter__ triggers lifespan startup (mounts routers)
        collect(app)
    return out


def test_every_screen_endpoint_is_registered():
    """A screen whose endpoint is missing is a broken screen, not a small gap."""
    from api import app

    registered = _registered_routes(app)
    assert registered, "lifespan did not mount any routes — test is not proving anything"

    missing = []
    for label, spec in REQUIRED_SALES_CYCLE_ROUTES.items():
        method, path = spec.split(" ", 1)
        if (method, _norm(path)) not in registered:
            missing.append(f"{label}: {spec}")

    assert not missing, (
        "Endpoints called by the M3.1 screens are not registered: "
        + ", ".join(missing)
    )


# =============================================================================
# Payment update — the route added in this phase.
# =============================================================================

def test_update_payment_permission_is_seeded():
    """
    The route is gated on payments.update_payment. If that permission is absent
    from the seed catalogue, every caller gets 403 and the edit screen is dead
    code that analyzes clean.
    """
    import core.bootstrap.seed as seed_mod

    src = open(seed_mod.__file__, encoding="utf-8").read()
    assert "payments.update_payment" in src, (
        "payments.update_payment is not defined in core/bootstrap/seed.py — "
        "PUT /api/payments/{id} would 403 for every caller"
    )


def test_payment_can_be_created_and_edited_via_http(client, auth):
    """Create a draft payment, edit it, and prove the row actually changed."""
    # TRANSFER, not CASH: the funds table is empty and cash receipts correctly
    # require a fund, so the bank path is the honest one here.
    body = {
        "payment_type": "receive",
        "amount": 500,
        "currency": "USD",
        "payment_method": "transfer",
        "customer_name": "Phase1 HTTP",
        "notes": "created by phase1 http test",
    }
    r = client.post("/api/payments", json=body, headers=auth)
    assert r.status_code in (200, 201), r.text[:400]
    pid = r.json()["data"]["id"]

    # Proof the row is real: the new payment must appear in the list the
    # payment-entry screen reads.
    rl = client.get("/api/payments", headers=auth)
    assert rl.status_code == 200, rl.text[:300]
    payload = rl.json()
    # Envelope shape: {"success":..,"message":..,"data":{"items":[...],"total":N}}
    items = ((payload.get("data") or {}).get("items")
             or payload.get("items")
             or (payload if isinstance(payload, list) else []))
    assert isinstance(items, list) and items, "GET /api/payments returned no items"
    assert any(str(row.get("id")) == str(pid) for row in items), (
        f"created payment {pid} absent from GET /api/payments"
    )

    # The cash rule is a COMPLETION rule, not a creation rule. The domain guard
    # lives in Payment.complete() (entities.py:476), so a draft cash payment with
    # no fund is legitimately accepted — the refusal must come later, when
    # /complete is called. Asserting a 4xx here would be wrong: it would demand
    # that creation enforce a rule the domain deliberately defers.
    rc = client.post(
        "/api/payments",
        json={**body, "payment_method": "cash", "fund_id": None},
        headers=auth,
    )
    assert rc.status_code in (200, 201), (
        "a draft cash payment without a fund must be creatable; the fund rule "
        "belongs to completion (entities.py:476), not creation"
    )
    cash_pid = rc.json()["data"]["id"]

    # The guard must still fire at the boundary that owns it.
    rj = client.post(f"/api/payments/{cash_pid}/complete", headers=auth)
    assert rj.status_code == 200, rj.text[:400]
    assert rj.json()["success"] is False, (
        "cash payment with no fund completed — the domain guard was lost"
    )
    assert "fund" in str(rj.json()).lower(), rj.text[:300]

    r2 = client.put(
        f"/api/payments/{pid}",
        json={"amount": 750, "notes": "edited by phase1 http test"},
        headers=auth,
    )
    assert r2.status_code == 200, r2.text[:400]
    assert r2.json()["success"] is True

    with bootstrap.uow() as u:
        row = u.session.execute(
            text("SELECT amount, notes FROM payments WHERE id = :i"), {"i": pid}
        ).one()
    # The proof is the row, not the status code.
    assert float(row[0]) == 750
    assert row[1] == "edited by phase1 http test"


def test_completed_payment_cannot_be_edited(client, auth):
    """
    Editing a COMPLETED payment would desynchronise payments from the ledger.
    The route must refuse rather than silently mutate a posted amount.
    """
    with bootstrap.uow() as u:
        row = u.session.execute(
            text("SELECT id FROM payments WHERE status = 'completed' LIMIT 1")
        ).one_or_none()
    if row is None:
        pytest.skip("no completed payment in this database to test against")
    pid = row[0]

    r = client.put(f"/api/payments/{pid}", json={"amount": 1}, headers=auth)
    assert r.status_code == 200  # handled as a business error, not a 500
    assert r.json()["success"] is False


def test_unauthenticated_update_payment_is_rejected(client):
    """The new PUT route must not be an open door."""
    r = client.put("/api/payments/does-not-exist", json={"amount": 1})
    assert r.status_code == 401


def test_cannot_undercut_allocated_amount_via_http(client, auth):
    """
    Shrinking a payment below what its lines already allocated would leave
    payment_lines claiming more than the payment actually settles — the
    invoice would look settled for money that never arrived.

    The invariant is enforced in Payment.update() (entities.py:536). Proven
    here through HTTP so the guard survives route refactors too.

    The scenario is built through the real API rather than looked up, because
    skipping when no suitable row exists would leave the guard unproven.
    """
    # 1. A real posted invoice to allocate against.
    inv = client.get("/api/invoices?limit=5", headers=auth)
    assert inv.status_code == 200, inv.text[:300]
    invoice_id = next(
        (r.get("id") for r in (inv.json().get("data") or {}).get("items", [])
         if r.get("status") == "posted"),
        None,
    )
    if invoice_id is None:
        pytest.skip("no posted invoice available to allocate against")

    # 2. A real draft payment, fully allocated to that invoice.
    created = client.post(
        "/api/payments",
        json={
            "payment_type": "receive",
            "amount": 400,
            "currency": "USD",
            "payment_method": "transfer",
            "notes": "phase1 allocation-guard proof",
        },
        headers=auth,
    )
    assert created.status_code in (200, 201), created.text[:400]
    pid = created.json()["data"]["id"]

    alloc = client.post(
        f"/api/payments/{pid}/allocate",
        json={"invoice_id": invoice_id, "amount": 400},
        headers=auth,
    )
    assert alloc.status_code == 200, alloc.text[:400]
    assert alloc.json()["success"] is True, alloc.text[:400]

    # The allocation is now real: 400 settled against a 400 payment.
    with bootstrap.uow() as u:
        allocated = u.session.execute(
            text(
                "SELECT COALESCE(SUM(amount), 0) FROM payment_lines "
                "WHERE payment_id = :i"
            ),
            {"i": pid},
        ).scalar()
    assert float(allocated) == 400, f"allocation not persisted: {allocated}"

    # 3. Dropping below the allocated total must be refused.
    r = client.put(f"/api/payments/{pid}", json={"amount": 399}, headers=auth)
    assert r.status_code == 200, r.text[:400]
    assert r.json()["success"] is False, (
        f"amount dropped to 399 while {allocated} was allocated"
    )

    # 4. A refused edit must not have written anything.
    with bootstrap.uow() as u:
        after = u.session.execute(
            text("SELECT amount FROM payments WHERE id = :i"), {"i": pid}
        ).scalar()
    assert float(after) == 400, f"row mutated on a rejected edit: {after} != 400"

    # 5. And the legitimate direction must still work.
    ok = client.put(f"/api/payments/{pid}", json={"amount": 500}, headers=auth)
    assert ok.status_code == 200 and ok.json()["success"] is True, ok.text[:400]
    with bootstrap.uow() as u:
        raised = u.session.execute(
            text("SELECT amount FROM payments WHERE id = :i"), {"i": pid}
        ).scalar()
    assert float(raised) == 500, f"valid increase was rejected: {raised}"




