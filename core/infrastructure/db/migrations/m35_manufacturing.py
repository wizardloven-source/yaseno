# core/infrastructure/db/migrations/m35_manufacturing.py
"""M3.5 — Manufacturing (MRP) schema additions (idempotent DDL).

Account codes referenced (read from `accounts` before writing):
    1030 المخزون, 1410 مخزون بضاعة تامة, 1420 مخزون قيد التطوير,
    5010 تكلفة البضاعة المباعة (COGS/variance).

`work_orders.status` uses a brand-new enum type created via
``CREATE TYPE IF NOT EXISTS`` (values from the blueprint; no existing enum).

Products are referenced by ``product_code`` (varchar) like `purchase_order_lines`
(no hard FK to products.id) so the module is self-contained & re-runnable.
"""

from sqlalchemy import text

_DDL = """
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'work_order_status_enum') THEN
    CREATE TYPE work_order_status_enum AS ENUM (
      'planned', 'released', 'in_progress', 'completed', 'cancelled'
    );
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS boms (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    product_code    varchar(50) NOT NULL,
    bom_code        varchar(50) NOT NULL,
    version         integer NOT NULL DEFAULT 1,
    output_unit     varchar(50) NOT NULL DEFAULT 'pc',
    scrap_percent   numeric(5,2) NOT NULL DEFAULT 0,
    status          varchar(20) NOT NULL DEFAULT 'active',
    is_active       boolean NOT NULL DEFAULT true,
    standard_cost   numeric(15,2) NOT NULL DEFAULT 0,
    effective_from  timestamptz NOT NULL DEFAULT now(),
    effective_to    timestamptz NULL,
    created_at      timestamptz NOT NULL DEFAULT now(),
    created_by      varchar(100) NOT NULL DEFAULT 'admin',
    updated_at      timestamptz NOT NULL DEFAULT now(),
    updated_by      varchar(100) NOT NULL DEFAULT 'admin',
    CONSTRAINT uq_boms_product_code UNIQUE (product_code)
);

CREATE TABLE IF NOT EXISTS bom_lines (
    id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    bom_id            uuid NOT NULL REFERENCES boms(id) ON DELETE CASCADE,
    component_code    varchar(50) NOT NULL,
    quantity_per_unit numeric(15,4) NOT NULL,
    waste_percent     numeric(5,2) NOT NULL DEFAULT 0,
    unit              varchar(50) NOT NULL DEFAULT 'pc',
    line_order        integer NOT NULL DEFAULT 1,
    created_at        timestamptz NOT NULL DEFAULT now(),
    created_by        varchar(100) NOT NULL DEFAULT 'admin',
    version           integer NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS work_orders (
    id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    work_order_number  varchar(50) NOT NULL,
    product_code       varchar(50) NOT NULL,
    bom_id             uuid NOT NULL REFERENCES boms(id),
    planned_qty        numeric(15,3) NOT NULL,
    produced_qty       numeric(15,3) NOT NULL DEFAULT 0,
    scrap_qty          numeric(15,3) NOT NULL DEFAULT 0,
    status             work_order_status_enum NOT NULL DEFAULT 'planned',
    site_code          varchar(50) NULL,
    scheduled_start    timestamptz NULL,
    scheduled_end      timestamptz NULL,
    actual_start       timestamptz NULL,
    actual_end         timestamptz NULL,
    priority           integer NOT NULL DEFAULT 1,
    company_id         varchar(50) NULL,
    std_cost           numeric(15,2) NOT NULL DEFAULT 0,
    total_actual_cost  numeric(15,2) NOT NULL DEFAULT 0,
    created_at         timestamptz NOT NULL DEFAULT now(),
    created_by         varchar(100) NOT NULL DEFAULT 'admin',
    updated_at         timestamptz NOT NULL DEFAULT now(),
    updated_by         varchar(100) NOT NULL DEFAULT 'admin',
    version            integer NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS work_order_material_issues (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    work_order_id uuid NOT NULL REFERENCES work_orders(id) ON DELETE CASCADE,
    component_code varchar(50) NOT NULL,
    issued_qty    numeric(15,3) NOT NULL,
    batch_number  varchar(50) NULL,
    unit_cost     numeric(15,2) NOT NULL,
    total_cost    numeric(15,2) NOT NULL,
    issued_at     timestamptz NOT NULL DEFAULT now(),
    issued_by     varchar(100) NOT NULL DEFAULT 'admin',
    reversal_of   uuid NULL,
    created_at    timestamptz NOT NULL DEFAULT now(),
    created_by    varchar(100) NOT NULL DEFAULT 'admin',
    version       integer NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS work_order_outputs (
    id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    work_order_id uuid NOT NULL REFERENCES work_orders(id) ON DELETE CASCADE,
    product_code  varchar(50) NOT NULL,
    produced_qty  numeric(15,3) NOT NULL,
    batch_number  varchar(50) NOT NULL,
    unit_cost     numeric(15,2) NOT NULL,
    total_cost    numeric(15,2) NOT NULL,
    produced_at   timestamptz NOT NULL DEFAULT now(),
    produced_by   varchar(100) NOT NULL DEFAULT 'admin',
    created_at    timestamptz NOT NULL DEFAULT now(),
    created_by    varchar(100) NOT NULL DEFAULT 'admin',
    version       integer NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS bom_closure (
    ancestor   uuid NOT NULL,
    descendant uuid NOT NULL,
    depth      integer NOT NULL,
    PRIMARY KEY (ancestor, descendant)
);

CREATE INDEX IF NOT EXISTS idx_boms_product    ON boms(product_code);
CREATE INDEX IF NOT EXISTS idx_bom_lines_bom   ON bom_lines(bom_id);
CREATE INDEX IF NOT EXISTS idx_bom_lines_comp  ON bom_lines(component_code);
CREATE INDEX IF NOT EXISTS idx_wo_number       ON work_orders(work_order_number);
CREATE INDEX IF NOT EXISTS idx_wo_status       ON work_orders(status);
CREATE INDEX IF NOT EXISTS idx_wo_mat          ON work_order_material_issues(work_order_id);
CREATE INDEX IF NOT EXISTS idx_wo_out          ON work_order_outputs(work_order_id);
"""


def ensure_manufacturing_schema(session) -> None:
    session.execute(text(_DDL))
