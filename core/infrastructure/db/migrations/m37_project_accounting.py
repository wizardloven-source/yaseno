# core/infrastructure/db/migrations/m37_project_accounting.py
"""M3.7 — Project Accounting schema (cost feed, progress/WIP, billing).

Proof rule: "الدليل = صفّ في القاعدة". These raw tables are not declared in
ORM ``Base.metadata`` (single-tenant raw DDL, same pattern as M3.5), so they
are created idempotently here and applied at startup (see bootstrap/startup.py).

Tables (blueprint §M3.7):
  - ``project_cost_entries``  — append-only polymorphic cost feed,
    deduped by ``(project_code, source_type, source_id)`` unique constraint.
  - ``project_progress``      — one row per posted period (incurred cost,
    recognized revenue/cogs, WIP delta).
  - ``project_milestones``    — billing schedule; ``billed`` capped by contract.

Accounts referenced (read from ``accounts`` before writing): 1420 WIP,
4010 revenue, 5010 COGS. Projects are referenced by ``project_code`` (varchar)
like the manufacturing module — self-contained & re-runnable.
"""

from sqlalchemy import text

_DDL = """
CREATE TABLE IF NOT EXISTS project_cost_entries (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    project_code    varchar(50) NOT NULL,
    source_type     varchar(20) NOT NULL,
    source_id       varchar(100) NOT NULL,
    amount          numeric(15,2) NOT NULL,
    cost_category   varchar(50) NOT NULL DEFAULT 'misc',
    description     text NULL,
    transaction_date timestamptz NOT NULL DEFAULT now(),
    created_at      timestamptz NOT NULL DEFAULT now(),
    created_by      varchar(100) NOT NULL DEFAULT 'admin',
    version         integer NOT NULL DEFAULT 1,
    CONSTRAINT uq_proj_cost_source UNIQUE (project_code, source_type, source_id)
);

CREATE TABLE IF NOT EXISTS project_progress (
    id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    project_code      varchar(50) NOT NULL,
    period            varchar(20) NOT NULL,
    incurred_cost     numeric(15,2) NOT NULL DEFAULT 0,
    recognized_revenue numeric(15,2) NOT NULL DEFAULT 0,
    recognized_cogs   numeric(15,2) NOT NULL DEFAULT 0,
    wip_balance       numeric(15,2) NOT NULL DEFAULT 0,
    completed_percent numeric(7,2) NOT NULL DEFAULT 0,
    status            varchar(20) NOT NULL DEFAULT 'posted',
    journal_entry_ids jsonb NULL,
    created_at        timestamptz NOT NULL DEFAULT now(),
    created_by        varchar(100) NOT NULL DEFAULT 'admin',
    version           integer NOT NULL DEFAULT 1,
    CONSTRAINT uq_proj_progress_period UNIQUE (project_code, period)
);

CREATE TABLE IF NOT EXISTS project_milestones (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    project_code    varchar(50) NOT NULL,
    name            varchar(200) NOT NULL,
    billing_percent numeric(7,2) NOT NULL DEFAULT 0,
    billing_amount  numeric(15,2) NOT NULL DEFAULT 0,
    status          varchar(20) NOT NULL DEFAULT 'pending',
    invoice_number  varchar(50) NULL,
    created_at      timestamptz NOT NULL DEFAULT now(),
    updated_at      timestamptz NOT NULL DEFAULT now(),
    version         integer NOT NULL DEFAULT 1
);

CREATE INDEX IF NOT EXISTS idx_pce_project ON project_cost_entries(project_code);
CREATE INDEX IF NOT EXISTS idx_pp_progress  ON project_progress(project_code);
CREATE INDEX IF NOT EXISTS idx_pm_project   ON project_milestones(project_code);
"""


def ensure_project_accounting_schema(session) -> None:
    """Idempotent DDL for the M3.7 project-accounting tables."""
    session.execute(text(_DDL))
