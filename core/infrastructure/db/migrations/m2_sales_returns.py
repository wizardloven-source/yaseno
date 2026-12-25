# core/infrastructure/db/migrations/m2_sales_returns.py
"""Phase 2 — Sales Returns schema (مردودات المبيعات).

Proof rule: "الدليل = صفّ في القاعدة". Raw single-tenant DDL, same pattern as
M3.5/M3.7/M3.12.  Idempotent; applied at startup and callable from tests.

Tables:
  - ``sales_returns``         return header against a delivery / order
  - ``sales_return_items``    per-product returned quantities
"""

from sqlalchemy import text

_DDL = """
CREATE TABLE IF NOT EXISTS sales_returns (
    id                 varchar(50) PRIMARY KEY,
    return_number      varchar(50) NOT NULL,
    company_id         varchar(50) NOT NULL DEFAULT 'single',
    order_id           varchar(50) NULL,
    order_number       varchar(50) NULL,
    delivery_id        varchar(50) NULL,
    delivery_number    varchar(50) NULL,
    customer_id        varchar(100) NOT NULL,
    customer_name      varchar(200) NOT NULL,
    return_date        date NOT NULL DEFAULT CURRENT_DATE,
    reason             varchar(50) NOT NULL DEFAULT 'customer_return',
    status             varchar(20) NOT NULL DEFAULT 'draft',
    subtotal           numeric(15,2) NOT NULL DEFAULT 0,
    total_amount       numeric(15,2) NOT NULL DEFAULT 0,
    notes              text NULL,
    created_by         varchar(100) NOT NULL DEFAULT 'admin',
    created_at         timestamptz NOT NULL DEFAULT now(),
    updated_at         timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT uq_sales_returns_number UNIQUE (return_number)
);

CREATE TABLE IF NOT EXISTS sales_return_items (
    id                 varchar(50) PRIMARY KEY,
    return_id          varchar(50) NOT NULL REFERENCES sales_returns(id) ON DELETE CASCADE,
    product_id         varchar(100) NOT NULL,
    product_code       varchar(100) NULL,
    product_name       varchar(200) NULL,
    quantity           numeric(15,3) NOT NULL DEFAULT 0,
    unit_price         numeric(15,4) NOT NULL DEFAULT 0,
    line_total         numeric(15,2) NOT NULL DEFAULT 0,
    notes              text NULL
);

CREATE INDEX IF NOT EXISTS idx_sales_returns_order ON sales_returns(order_id);
CREATE INDEX IF NOT EXISTS idx_sales_returns_delivery ON sales_returns(delivery_id);
CREATE INDEX IF NOT EXISTS idx_sales_return_items_return ON sales_return_items(return_id);
"""


def ensure_sales_returns_schema(session) -> None:
    """Idempotent DDL for the Phase 2 sales returns tables."""
    session.execute(text(_DDL))
