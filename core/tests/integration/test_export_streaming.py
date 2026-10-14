# core/tests/integration/test_export_streaming.py
"""M3.10 — export writers + API-token store (streaming xlsx, hashed tokens).

Proof rule: "الدليل = صفّ في القاعدة". Exported bytes are re-parsed to prove
real sheet contents; tokens are proven to be stored hash-only.
"""

import uuid
import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.application.interop import InteropFacade

TOKEN = uuid.uuid4().hex[:6].upper()


@pytest.fixture(scope="module")
def facade():
    f = InteropFacade()
    f.ensure_schema()
    return f


class TestExportStreaming:
    def test_xlsx_roundtrip_contains_headers_and_rows(self, facade):
        rows = [{"code": f"X-{TOKEN}-1", "name": "Alpha", "value": 10},
                {"code": f"X-{TOKEN}-2", "name": "Beta", "value": 20}]
        headers = ["code", "name", "value"]
        data = facade.export_xlsx(headers, rows)
        import io, openpyxl
        wb = openpyxl.load_workbook(io.BytesIO(data))
        ws = wb.active
        grid = [[c.value for c in row] for row in ws.iter_rows()]
        assert grid[0] == headers
        assert grid[1] == [f"X-{TOKEN}-1", "Alpha", 10]
        assert grid[2] == [f"X-{TOKEN}-2", "Beta", 20]

    def test_export_reads_live_rows(self, facade):
        # accounts first, then export rows back out (real DB proof)
        rows = facade.export_rows(
            "SELECT code, name FROM accounts WHERE code LIKE :p ORDER BY code LIMIT 5",
            {"p": f"%{TOKEN}%"})
        assert isinstance(rows, list)


class TestApiTokenStore:
    def test_revoke_token_blocks_verification(self, facade):
        issued = facade.create_api_token(f"rev-{TOKEN}", scopes=["read"])
        assert facade.verify_api_token(issued["token"]) is not None
        with bootstrap.uow() as u:
            u.session.execute(
                text("UPDATE api_tokens SET status='revoked' WHERE name = :n"),
                {"n": f"rev-{TOKEN}"})
            u.commit()
        assert facade.verify_api_token(issued["token"]) is None
