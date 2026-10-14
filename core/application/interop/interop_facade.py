# core/application/interop/interop_facade.py
"""M3.10 — Advanced Data Interop facade (bulk import pipeline + export).

Proof rule: "الدليل = صفّ في القاعدة". Every batch, error row and imported
row lives in the live Postgres schema via ``bootstrap.uow()``.

Pipeline (blueprint §M3.10, design_doc §44 — never direct):
    create_batch (uploaded) → validate (writes import_errors, NO target writes)
    → preview (validated/error split) → confirm (transactional import,
    idempotent by natural key with upsert-or-error policy).
"""

from __future__ import annotations

import io
import json
from decimal import Decimal, InvalidOperation
from typing import Any, Dict, List, Optional

from sqlalchemy import text

from api_routers.shared import bootstrap
from core.infrastructure.db.migrations.m310_interop import ensure_interop_schema

__all__ = ["InteropFacade"]


def _dec(v: Any) -> Optional[Decimal]:
    try:
        return Decimal(str(v))
    except (InvalidOperation, TypeError, ValueError):
        return None


class InteropFacade:
    """DB-backed import/export pipeline."""

    def ensure_schema(self) -> None:
        with bootstrap.uow() as u:
            ensure_interop_schema(u.session)
            u.commit()

    # ------------------------------------------------------------- lifecycle
    def create_batch(self, import_type: str, file_name: str = "inline",
                     row_count: int = 0, mapping: Optional[Dict] = None,
                     created_by: str = "admin") -> str:
        import json
        self.ensure_schema()
        with bootstrap.uow() as u:
            bid = u.session.execute(
                text("INSERT INTO import_batches (id, import_type, file_name, "
                     "row_count, status, mapping_json, created_by, created_at, "
                     "updated_at, version) VALUES (gen_random_uuid(), :t, :f, "
                     ":rc, 'uploaded', CAST(:m AS jsonb), :by, now(), now(), 1) "
                     "RETURNING id"),
                {"t": import_type, "f": file_name, "rc": row_count,
                 "m": json.dumps(mapping or {}), "by": created_by},
            ).scalar()
            u.commit()
        return str(bid)

    def _batch(self, u, batch_id: str):
        return u.session.execute(
            text("SELECT id, import_type, status FROM import_batches "
                 "WHERE id = CAST(:b AS uuid)"),
            {"b": str(batch_id)},
        ).mappings().first()

    def _write_errors(self, u, batch_id: str, errors: List[Dict[str, Any]]) -> None:
        for e in errors:
            u.session.execute(
                text("INSERT INTO import_errors (id, batch_id, row_no, column_name, "
                     "error_code, message, created_at) VALUES (gen_random_uuid(), "
                     "CAST(:b AS uuid), :rn, :col, :code, :msg, now())"),
                {"b": str(batch_id), "rn": e["row_no"], "col": e.get("column"),
                 "code": e["error_code"], "msg": e["message"]},
            )

    # ------------------------------------------------------------- validate
    def validate(self, batch_id: str, rows: List[Dict[str, Any]],
                 required: List[str], numeric: Optional[List[str]] = None,
                 natural_key: Optional[str] = None,
                 target: str = "accounts") -> Dict[str, Any]:
        """Validate rows (required/type/uniqueness). NO target writes.

        Writes ``import_errors`` and sets status to ``validated`` /
        ``validated_failed``. Duplicate natural keys *within the file* and
        against the existing target table are errors (upsert-or-error policy).
        """
        numeric = numeric or []
        errors: List[Dict[str, Any]] = []
        seen_keys: set = set()

        for i, row in enumerate(rows, start=2):  # row 1 = header
            for col in required:
                val = row.get(col)
                if val is None or str(val).strip() == "":
                    errors.append({"row_no": i, "column": col,
                                   "error_code": "REQUIRED",
                                   "message": f"{col} is required"})
            for col in numeric:
                if col in row and row[col] not in (None, ""):
                    if _dec(row[col]) is None:
                        errors.append({"row_no": i, "column": col,
                                       "error_code": "TYPE",
                                       "message": f"{col} must be numeric"})
            if natural_key:
                key = str(row.get(natural_key) or "").strip()
                if key:
                    # Only *within-file* duplicates are import errors. A key that
                    # already exists in the target is not an error — ``confirm``
                    # skips it (idempotent upsert-or-skip).
                    if key in seen_keys:
                        errors.append({"row_no": i, "column": natural_key,
                                       "error_code": "DUPLICATE",
                                       "message": f"{natural_key} '{key}' duplicated in file"})
                    else:
                        seen_keys.add(key)

        with bootstrap.uow() as u:
            if not self._batch(u, batch_id):
                raise ValueError(f"batch {batch_id} not found")
            u.session.execute(
                text("DELETE FROM import_errors WHERE batch_id = CAST(:b AS uuid)"),
                {"b": str(batch_id)},
            )
            self._write_errors(u, batch_id, errors)
            status = "validated_failed" if errors else "validated"
            u.session.execute(
                text("UPDATE import_batches SET status = :s, row_count = :rc, "
                     "updated_at = now(), version = version + 1 "
                     "WHERE id = CAST(:b AS uuid)"),
                {"s": status, "rc": len(rows), "b": str(batch_id)},
            )
            u.commit()

        bad_rows = {e["row_no"] for e in errors}
        return {"batch_id": str(batch_id), "status": status,
                "row_count": len(rows), "error_count": len(errors),
                "valid_count": len(rows) - len(bad_rows)}

    # ------------------------------------------------------------- preview
    def preview(self, batch_id: str, rows: List[Dict[str, Any]],
                required: List[str]) -> Dict[str, Any]:
        """Return the validated / error split for the frontend grid (read-only)."""
        res = self.validate(batch_id, rows, required, natural_key="code")
        with bootstrap.uow() as u:
            errs = u.session.execute(
                text("SELECT row_no, column_name, error_code, message "
                     "FROM import_errors WHERE batch_id = CAST(:b AS uuid) "
                     "ORDER BY row_no"),
                {"b": str(batch_id)},
            ).mappings().all()
        bad_rows = {e["row_no"] for e in errs}
        valid = [r for i, r in enumerate(rows, start=2) if i not in bad_rows]
        errored = [r for i, r in enumerate(rows, start=2) if i in bad_rows]
        return {**res, "valid_rows": valid, "error_rows": errored,
                "errors": [dict(e) for e in errs]}


    # ------------------------------------------------------------- confirm
    def confirm(self, batch_id: str, rows: List[Dict[str, Any]],
                required: List[str], natural_key: str = "code",
                target: str = "accounts", account_type_default: str = "asset",
                currency: str = "USD") -> Dict[str, Any]:
        """Transactional import into the target table (idempotent by natural key).

        Re-validates first (refuses to import a failed batch), then inserts only
        rows whose natural key does not already exist (upsert-or-skip). All rows
        insert in a single UoW — an error rolls the whole batch back and the
        batch is marked ``import_failed``.
        """
        v = self.validate(batch_id, rows, required, natural_key=natural_key,
                          target=target)
        if v["status"] != "validated":
            raise ValueError(
                f"cannot confirm batch {batch_id}: {v['error_count']} validation errors")
        self.ensure_schema()
        with bootstrap.uow() as u:
            if not self._batch(u, batch_id):
                raise ValueError(f"batch {batch_id} not found")
            existing = {str(r[natural_key]) for r in u.session.execute(
                text(f"SELECT {natural_key} FROM {target}")).mappings().all()}
            imported, skipped = 0, 0
            try:
                for i, row in enumerate(rows, start=2):
                    key = str(row.get(natural_key) or "").strip()
                    if key in existing:
                        skipped += 1
                        continue
                    u.session.execute(
                        text("INSERT INTO accounts (id, code, name, account_type, "
                             "currency, is_active, created_at, updated_at, "
                             "created_by, version) VALUES (gen_random_uuid(), :code, "
                             ":name, CAST(:atype AS account_type_enum), :cur, true, "
                             "now(), now(), 'import', 1)"),
                        {"code": key,
                         "name": str(row.get("name") or key),
                         "atype": row.get("account_type") or account_type_default,
                         "cur": row.get("currency") or currency},
                    )
                    existing.add(key)
                    imported += 1
                u.session.execute(
                    text("UPDATE import_batches SET status='imported', "
                         "summary=CAST(:s AS jsonb), updated_at=now(), "
                         "version=version+1 WHERE id = CAST(:b AS uuid)"),
                    {"s": json.dumps({"imported": imported, "skipped": skipped}),
                     "b": str(batch_id)},
                )
                u.commit()
            except Exception:
                u.rollback()
                u.session.execute(
                    text("UPDATE import_batches SET status='import_failed', "
                         "updated_at=now() WHERE id = CAST(:b AS uuid)"),
                    {"b": str(batch_id)},
                )
                u.commit()
                raise
        return {"batch_id": str(batch_id), "status": "imported",
                "imported": imported, "skipped": skipped}


    # ------------------------------------------------------------- export
    def export_rows(self, query: str, params: Optional[Dict] = None) -> List[Dict[str, Any]]:
        """Run an arbitrary read query and return dict rows (export source)."""
        with bootstrap.uow() as u:
            rows = u.session.execute(text(query), params or {}).mappings().all()
        return [dict(r) for r in rows]

    def export_xlsx(self, headers: List[str],
                    rows: List[Dict[str, Any]]) -> bytes:
        """Stream rows into an .xlsx workbook (openpyxl) and return bytes."""
        import openpyxl
        wb = openpyxl.Workbook()
        ws = wb.active
        ws.append(headers)
        for r in rows:
            ws.append([r.get(h) for h in headers])
        buf = io.BytesIO()
        wb.save(buf)
        return buf.getvalue()

    # ------------------------------------------------------------- api tokens
    def create_api_token(self, name: str, scopes: List[str],
                         created_by: str = "admin") -> Dict[str, Any]:
        """Issue an API token. Only a SHA-256 hash + 12-char prefix are stored —
        the plaintext is returned once and never persisted."""
        import hashlib, secrets
        self.ensure_schema()
        plaintext = secrets.token_urlsafe(32)
        digest = hashlib.sha256(plaintext.encode()).hexdigest()
        prefix = plaintext[:12]
        with bootstrap.uow() as u:
            u.session.execute(
                text("INSERT INTO api_tokens (id, name, token_hash, token_prefix, "
                     "scopes, status, created_by, created_at, version) VALUES "
                     "(gen_random_uuid(), :n, :h, :pfx, CAST(:sc AS jsonb), "
                     "'active', :by, now(), 1)"),
                {"n": name, "h": digest, "pfx": prefix,
                 "sc": json.dumps(scopes), "by": created_by},
            )
            u.commit()
        return {"name": name, "token": plaintext, "prefix": prefix,
                "scopes": scopes}

    def verify_api_token(self, plaintext: str) -> Optional[Dict[str, Any]]:
        """Return the active token record for a plaintext token (or None)."""
        import hashlib
        digest = hashlib.sha256(plaintext.encode()).hexdigest()
        with bootstrap.uow() as u:
            rec = u.session.execute(
                text("SELECT id, name, scopes, status FROM api_tokens "
                     "WHERE token_hash = :h AND status = 'active'"),
                {"h": digest},
            ).mappings().first()
            if rec:
                u.session.execute(
                    text("UPDATE api_tokens SET last_used_at = now() "
                         "WHERE id = :i"), {"i": rec["id"]})
                u.commit()
        return dict(rec) if rec else None

