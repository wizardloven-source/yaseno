"""Phase 0 behavioural tests that require a real HTTP session.

No dependency_overrides: a synthetic UserContext is overwritten by the real
get_current_user dependency (dependencies.py:245), which is how three probes
reported 403 and hid a stray unconditional raise for four days. These log in
for real and prove the row, not the status code.
"""
import os
import uuid

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap

ADMIN_PW = os.environ.get("YASEEN_TEST_ADMIN_PW", "AdminTest2026!")


@pytest.fixture(scope="module")
def admin_token():
    from fastapi.testclient import TestClient
    from api import app
    c = TestClient(app)
    r = c.post("/api/auth/login", json={"username": "admin", "password": ADMIN_PW})
    assert r.status_code == 200, r.text[:200]
    return r.json()["access_token"]


@pytest.fixture(scope="module")
def auth(admin_token):
    return {"Authorization": f"Bearer {admin_token}"}


def _count(table):
    with bootstrap.uow() as u:
        return u.session.execute(text(f"SELECT count(*) FROM {table}")).scalar()


def test_permission_denied_returns_403():
    """With no valid token the API must refuse, not silently proceed."""
    from fastapi.testclient import TestClient
    from api import app
    c = TestClient(app)
    body = {"date": "2026-09-23", "description": "t",
            "lines": [{"account_code": "1100", "debit": 1, "credit": 0},
                      {"account_code": "4100", "debit": 0, "credit": 1}]}
    assert c.post("/api/journal-entries", json=body).status_code == 401


def test_admin_can_create_manual_entry_via_http(auth):
    """Real JWT, real POST, and the row must exist afterwards."""
    from fastapi.testclient import TestClient
    from api import app
    before = _count("journal_entries")
    body = {"date": "2026-09-23", "description": "phase0 http probe",
            "transaction_type": "manual", "reference": "HTTP-PROOF",
            "lines": [{"account_code": "1100", "debit": 33, "credit": 0},
                      {"account_code": "4100", "debit": 0, "credit": 33}]}
    r = TestClient(app).post("/api/journal-entries", json=body, headers=auth)
    assert r.status_code == 201, r.text[:300]
    d = r.json()["data"]
    assert d["transaction_type"] == "manual"
    assert "notes" not in d
    assert _count("journal_entries") == before + 1


def test_journal_entry_has_transaction_type(auth):
    from fastapi.testclient import TestClient
    from api import app
    body = {"date": "2026-09-23", "description": "phase0 type probe",
            "transaction_type": "manual",
            "lines": [{"account_code": "1100", "debit": 5, "credit": 0},
                      {"account_code": "4100", "debit": 0, "credit": 5}]}
    r = TestClient(app).post("/api/journal-entries", json=body, headers=auth)
    assert r.status_code == 201, r.text[:300]
    assert r.json()["data"]["transaction_type"] == "manual"
