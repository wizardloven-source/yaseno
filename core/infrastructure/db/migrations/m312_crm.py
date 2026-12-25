# core/infrastructure/db/migrations/m312_crm.py
"""M3.12 — Advanced CRM schema (leads, pipeline, campaigns, email logging).

Proof rule: "الدليل = صفّ في القاعدة". These raw tables are not declared in
ORM ``Base.metadata`` (single-tenant raw DDL, same pattern as M3.5/M3.7), so they
are created idempotently here and applied at startup (see bootstrap/startup.py).

Tables (blueprint §M3.12):
  - ``crm_leads``             lead records (new/contacted/qualified/lost)
  - ``crm_opportunities``     pipeline stages + weighted math
  - ``crm_stages``/``crm_pipelines`` pipeline configuration
  - ``crm_campaigns``/``crm_campaign_messages`` campaign engine
  - ``crm_activities``/``crm_email_log`` engagement logging

Permissions (blueprint §M3.12 §3): crm.lead_view/edit/convert,
crm.opp_view/edit/win, crm.campaign_create/send/report, crm.email_view,
crm.activity_log.

Projects referenced by ``company_id`` (companies table, G7).
"""

from sqlalchemy import text

_DDL = """
CREATE TABLE IF NOT EXISTS crm_pipelines (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name        varchar(100) NOT NULL,
    is_default  boolean NOT NULL DEFAULT false,
    company_id  varchar(50) NOT NULL DEFAULT 'single',
    created_at  timestamptz NOT NULL DEFAULT now(),
    updated_at  timestamptz NOT NULL DEFAULT now(),
    version     integer NOT NULL DEFAULT 1,
    CONSTRAINT uq_crm_pipelines_name UNIQUE (name, company_id)
);

CREATE TABLE IF NOT EXISTS crm_stages (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    pipeline_id   uuid NOT NULL REFERENCES crm_pipelines(id) ON DELETE CASCADE,
    name          varchar(100) NOT NULL,
    sort_order    integer NOT NULL DEFAULT 1,
    win_probability numeric(5,2) NOT NULL DEFAULT 0,
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now(),
    version       integer NOT NULL DEFAULT 1,
    CONSTRAINT uq_crm_stages_pipeline_name UNIQUE (pipeline_id, name)
);

CREATE TABLE IF NOT EXISTS crm_leads (
    id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    lead_code        varchar(50) NOT NULL,
    company_id       varchar(50) NOT NULL DEFAULT 'single',
    contact_name     varchar(200) NOT NULL,
    email            varchar(200) NOT NULL,
    phone            varchar(50) NOT NULL DEFAULT '',
    source           varchar(50) NOT NULL DEFAULT 'unknown',
    score            integer NOT NULL DEFAULT 0,
    status           varchar(20) NOT NULL DEFAULT 'new',
    created_at       timestamptz NOT NULL DEFAULT now(),
    updated_at       timestamptz NOT NULL DEFAULT now(),
    created_by       varchar(100) NOT NULL DEFAULT 'admin',
    version          integer NOT NULL DEFAULT 1,
    CONSTRAINT uq_crm_leads_code UNIQUE (lead_code),
    CONSTRAINT uq_crm_leads_email UNIQUE (email)
);

CREATE TABLE IF NOT EXISTS crm_opportunities (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    opportunity_code    varchar(50) NOT NULL,
    company_id          varchar(50) NOT NULL DEFAULT 'single',
    customer_id         varchar(100) NULL,
    lead_id             uuid NULL REFERENCES crm_leads(id) ON DELETE SET NULL,
     owner_id            uuid NULL REFERENCES users(id) ON DELETE SET NULL,
    stage_id            uuid NULL REFERENCES crm_stages(id) ON DELETE SET NULL,
    expected_amount     numeric(15,2) NOT NULL DEFAULT 0,
    expected_close_date timestamptz NULL,
    win_probability     numeric(5,2) NOT NULL DEFAULT 0,
    status              varchar(20) NOT NULL DEFAULT 'open',
    weighted_amount     numeric(15,2) NOT NULL DEFAULT 0,
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now(),
    created_by          varchar(100) NOT NULL DEFAULT 'admin',
    version             integer NOT NULL DEFAULT 1,
    CONSTRAINT uq_crm_opportunities_code UNIQUE (opportunity_code),
    CONSTRAINT uq_crm_opportunities_lead UNIQUE (lead_id)
);

CREATE TABLE IF NOT EXISTS crm_campaigns (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name        varchar(200) NOT NULL,
    type        varchar(10) NOT NULL DEFAULT 'email',
    audience_filter jsonb NOT NULL DEFAULT '[]',
    start_date  timestamptz NULL,
    end_date    timestamptz NULL,
    status      varchar(20) NOT NULL DEFAULT 'draft',
    created_at  timestamptz NOT NULL DEFAULT now(),
    updated_at  timestamptz NOT NULL DEFAULT now(),
    version     integer NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS crm_campaign_messages (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    campaign_id         uuid NOT NULL REFERENCES crm_campaigns(id) ON DELETE CASCADE,
    company_id          varchar(50) NOT NULL DEFAULT 'single',
    customer_id         varchar(100) NULL,
    channel             varchar(10) NOT NULL DEFAULT 'email',
    subject             varchar(300) NOT NULL,
    body                text NOT NULL DEFAULT '',
    status              varchar(20) NOT NULL DEFAULT 'queued',
    sent_at             timestamptz NULL,
    opened_at           timestamptz NULL,
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now(),
    version             integer NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS crm_activities (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    company_id      varchar(50) NOT NULL DEFAULT 'single',
    entity_type     varchar(20) NOT NULL,
    entity_id       varchar(100) NOT NULL,
    activity_type   varchar(20) NOT NULL,
    details         jsonb NOT NULL DEFAULT '{}',
     performed_by    varchar(100) NULL,
    due_at          timestamptz NULL,
    done_at         timestamptz NULL,
    created_at      timestamptz NOT NULL DEFAULT now(),
    version         integer NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS crm_email_log (
    id                      uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    company_id              varchar(50) NOT NULL DEFAULT 'single',
    direction               varchar(10) NOT NULL,
    from_address            varchar(200) NOT NULL,
    to_address              varchar(200) NOT NULL,
    subject                 varchar(300) NOT NULL,
    body                    text NULL,
    related_entity_type     varchar(20) NULL,
    related_entity_id       varchar(100) NULL,
    provider_id             varchar(50) NULL,
    thread_id               varchar(100) NULL,
    created_at              timestamptz NOT NULL DEFAULT now(),
    version                 integer NOT NULL DEFAULT 1
);

CREATE INDEX IF NOT EXISTS idx_crm_opp_stage   ON crm_opportunities(stage_id);
CREATE INDEX IF NOT EXISTS idx_crm_opp_owner   ON crm_opportunities(owner_id);
CREATE INDEX IF NOT EXISTS idx_crm_campaign_status ON crm_campaigns(status);
CREATE INDEX IF NOT EXISTS idx_crm_cam_msg_status ON crm_campaign_messages(status);
CREATE INDEX IF NOT EXISTS idx_crm_act_entity  ON crm_activities(entity_type, entity_id);
"""


def ensure_crm_schema(session) -> None:
    """Idempotent DDL for the M3.12 CRM tables."""
    session.execute(text(_DDL))

