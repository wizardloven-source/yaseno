# core/tests/integration/test_import_pipeline.py
"""M3.10 — bulk import pipeline (upload → validate → preview → confirm).

Proof rule: "الدليل = صفّ في القاعدة". Every batch, error row and imported
row lives in the live Postgres schema through ``bootstrap.uow()``. Accounts are
the import target (``code`` natural key) — imported rows are proven by reading
``accounts`` back out, not by trusting the return value.
"""

import uuid
import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.application.interop import InteropFacade

TOKEN = uuid.uuid4().hex[:6].upper()
_SEED = int(TOKEN, 16) % 10**9


def code(prefix="IMP"):
    """A per-run-unique *numeric* account code (constraint requires
    ``^[1-9][0-9]{3,19}(\\.[0-9]{1,4})?$``). Prefix-seeded so the same prefix
    maps to the same code within a run (duplicate-detection stays testable),
    and distinct prefixes stay distinct."""
    n = (_SEED * 31 + sum(ord(c) for c in prefix)) % 10**11
    return f"9{n:011d}"



@pytest.fixture(scope="module")
def facade():
    f = InteropFacade()
    f.ensure_schema()
    return f


def _rows():
    # header assumed; two valid + one duplicate-code + one missing-name
    return [
        {"code": code("A"), "name": "Imported Asset A", "account_type": "asset"},
        {"code": code("B"), "name": "Imported Asset B", "account_type": "asset"},
        {"code": code("A"), "name": "Dup A", "account_type": "asset"},   # duplicate
        {"code": code("C"), "name": "", "account_type": "asset"},        # missing name
    ]


class TestImportPipeline:
    def test_validate_flags_errors_without_writing_targets(self, facade):
        rows = _rows()
        bid = facade.create_batch("accounts", file_name="accounts.xlsx",
                                  row_count=len(rows))
        res = facade.validate(bid, rows, required=["code", "name"],
                              natural_key="code", target="accounts")
        # duplicate (1) + missing name (1) = 2 errors across 2 rows
        assert res["status"] == "validated_failed"
        assert res["error_count"] == 2
        assert res["valid_count"] == 2
        # NO target writes during validate
        with bootstrap.uow() as u:
            n = u.session.execute(
                text("SELECT count(*) FROM accounts WHERE code = :c"),
                {"c": code("A")}).scalar()
            assert n == 0
            # errors persisted as rows
            errs = u.session.execute(
                text("SELECT row_no, error_code FROM import_errors "
                     "WHERE batch_id = CAST(:b AS uuid) ORDER BY row_no"),
                {"b": bid}).mappings().all()
            assert len(errs) == 2
            assert {e["error_code"] for e in errs} == {"DUPLICATE", "REQUIRED"}

    def test_preview_splits_valid_and_error_rows(self, facade):
        rows = _rows()
        bid = facade.create_batch("accounts", file_name="accounts.xlsx",
                                  row_count=len(rows))
        res = facade.preview(bid, rows, required=["code", "name"])
        assert len(res["valid_rows"]) == 2
        assert len(res["error_rows"]) == 2


    def test_confirm_imports_only_valid_rows(self, facade):
        rows = [
            {"code": code("OK1"), "name": "Clean Import 1", "account_type": "asset"},
            {"code": code("OK2"), "name": "Clean Import 2", "account_type": "asset"},
        ]
        bid = facade.create_batch("accounts", file_name="clean.xlsx",
                                  row_count=len(rows))
        res = facade.confirm(bid, rows, required=["code", "name"],
                             natural_key="code", target="accounts")
        assert res["status"] == "imported"
        assert res["imported"] == 2
        # PROOF: rows exist in accounts
        with bootstrap.uow() as u:
            for c in (code("OK1"), code("OK2")):
                n = u.session.execute(
                    text("SELECT count(*) FROM accounts WHERE code = :c"),
                    {"c": c}).scalar()
                assert n == 1
            # batch marked imported
            st = u.session.execute(
                text("SELECT status FROM import_batches "
                     "WHERE id = CAST(:b AS uuid)"), {"b": bid}).scalar()
            assert st == "imported"

    def test_confirm_is_idempotent_by_natural_key(self, facade):
        rows = [{"code": code("DUPOK"), "name": "Idem", "account_type": "asset"}]
        bid = facade.create_batch("accounts", row_count=len(rows))
        first = facade.confirm(bid, rows, required=["code", "name"],
                               natural_key="code", target="accounts")
        assert first["imported"] == 1
        # re-import same code -> skipped, not duplicated
        bid2 = facade.create_batch("accounts", row_count=len(rows))
        second = facade.confirm(bid2, rows, required=["code", "name"],
                                natural_key="code", target="accounts")
        assert second["imported"] == 0
        assert second["skipped"] == 1
        with bootstrap.uow() as u:
            n = u.session.execute(
                text("SELECT count(*) FROM accounts WHERE code = :c"),
                {"c": code("DUPOK")}).scalar()
            assert n == 1


class TestExportStreaming:
    def test_export_rows_and_xlsx(self, facade):
        rows = facade.export_rows(
            "SELECT code, name FROM accounts WHERE code LIKE :p LIMIT 5",
            {"p": f"%{TOKEN}%"})
        assert isinstance(rows, list)
        headers = ["code", "name"]
        data = facade.export_xlsx(headers, rows)
        # xlsx is a zip: starts with PK magic bytes
        assert data[:2] == b"PK"
        assert len(data) > 0
        import io, openpyxl
        wb = openpyxl.load_workbook(io.BytesIO(data))
        ws = wb.active
        assert [c.value for c in ws[1]] == headers


class TestApiTokens:
    def test_token_hash_not_plaintext_and_verifies(self, facade):
        issued = facade.create_api_token(f"tok-{TOKEN}", scopes=["read", "write"])
        assert issued["token"]
        # PROOF: DB stores only a hash + prefix, never the plaintext
        with bootstrap.uow() as u:
            rec = u.session.execute(
                text("SELECT token_hash, token_prefix FROM api_tokens "
                     "WHERE name = :n"), {"n": f"tok-{TOKEN}"}).mappings().first()
            assert rec["token_hash"] != issued["token"]
            assert len(rec["token_hash"]) == 64  # sha256 hex
            assert rec["token_prefix"] == issued["token"][:12]
        # verification round-trips
        ok = facade.verify_api_token(issued["token"])
        assert ok is not None and ok["name"] == f"tok-{TOKEN}"
        # wrong token rejected
        assert facade.verify_api_token("not-a-real-token") is None

    def test_confirm_refuses_failed_batch(self, facade):
        rows = _rows()
        bid = facade.create_batch("accounts", row_count=len(rows))
        with pytest.raises(ValueError):
            facade.confirm(bid, rows, required=["code", "name"],
                           natural_key="code", target="accounts")
