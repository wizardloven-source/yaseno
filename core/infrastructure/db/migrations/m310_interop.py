# core/infrastructure/db/migrations/m310_interop.py
"""M3.10 — Advanced Data Interop schema (bulk import/export + API tokens).

Proof rule: "الدليل = صفّ في القاعدة". Raw DDL tables not declared in ORM
``Base.metadata`` (same pattern as M3.5/M3.7/M3.8) — created idempotently here
and applied at startup (see core/bootstrap/startup.py).

Tables (blueprint §M3.10):
  - ``import_batches`` — upload → map → validate → preview → confirm lifecycle.
  - ``import_errors``  — per-row validation errors (row_no, column, code, message).
  - ``api_tokens``     — built-in API tokens with scopes (hashed, never plaintext).
"""

from sqlalchemy import text

_DDL = """
CREATE TABLE IF NOT EXISTS import_batches (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    import_type varchar(40) NOT NULL,
    file_name   varchar(255) NOT NULL DEFAULT 'inline',
    row_count   integer NOT NULL DEFAULT 0,
    status      varchar(30) NOT NULL DEFAULT 'uploaded',
    mapping_json jsonb NULL,
    summary     jsonb NULL,
    created_by  varchar(100) NOT NULL DEFAULT 'admin',
    created_at  timestamptz NOT NULL DEFAULT now(),
    updated_at  timestamptz NOT NULL DEFAULT now(),
    version     integer NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS import_errors (
    id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    batch_id   uuid NOT NULL REFERENCES import_batches(id) ON DELETE CASCADE,
    row_no     integer NOT NULL,
    column_name varchar(100) NULL,
    error_code varchar(50) NOT NULL,
    message    text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS api_tokens (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name        varchar(100) NOT NULL,
    token_hash  varchar(64) NOT NULL,
    token_prefix varchar(12) NOT NULL,
    scopes      jsonb NOT NULL DEFAULT '[]',
    status      varchar(20) NOT NULL DEFAULT 'active',
    last_used_at timestamptz NULL,
    created_by  varchar(100) NOT NULL DEFAULT 'admin',
    created_at  timestamptz NOT NULL DEFAULT now(),
    version     integer NOT NULL DEFAULT 1,
    CONSTRAINT uq_api_tokens_hash UNIQUE (token_hash)
);

CREATE INDEX IF NOT EXISTS idx_import_err_batch ON import_errors(batch_id);
CREATE INDEX IF NOT EXISTS idx_import_batches_status ON import_batches(status);
"""


def ensure_interop_schema(session) -> None:
    """Idempotent DDL for the M3.10 interop tables."""
    session.execute(text(_DDL))
