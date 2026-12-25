# core/infrastructure/db/migrations/m401_product_units_recurring.py
"""الحزمة المتقدمة الأولى — مخطط الوحدات المتعددة والقيود الدورية.

هجرة خام Idempotent على نمط M3.5/M3.12، لا تُتلف أي بيانات موجودة:

  - ``product_units``      : وحدات القياس المتعددة وباركوداتها الفرعية
  - ``recurring_entries``  : القيود المحاسبية الدورية المجدولة

تُنفَّذ عند الإقلاع من ``core.bootstrap.startup`` وقابلة للاستدعاء من الاختبارات.
"""

from sqlalchemy import text

_DDL = """
CREATE TABLE IF NOT EXISTS product_units (
    id                  serial PRIMARY KEY,
    product_id          uuid NOT NULL REFERENCES products(id) ON DELETE CASCADE,
    unit_name           varchar(50) NOT NULL,
    conversion_factor   numeric(18,6) NOT NULL DEFAULT 1.000000,
    barcode             varchar(50) NULL,
    sale_price          numeric(18,3) NOT NULL DEFAULT 0.000,
    wholesale_price     numeric(18,3) NOT NULL DEFAULT 0.000,
    display_order       integer NOT NULL DEFAULT 0,
    is_default_sale     boolean NOT NULL DEFAULT FALSE,
    is_active           boolean NOT NULL DEFAULT TRUE,
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now(),
    created_by          varchar(100) NULL,
    CONSTRAINT ck_product_units_positive_factor CHECK (conversion_factor > 0)
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_product_units_barcode
    ON product_units(barcode) WHERE barcode IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_product_units_product
    ON product_units(product_id);

CREATE TABLE IF NOT EXISTS recurring_entries (
    id                  serial PRIMARY KEY,
    title               varchar(200) NOT NULL,
    description         text NULL,
    frequency           varchar(20) NOT NULL DEFAULT 'monthly',
    day_of_month        integer NOT NULL DEFAULT 1,
    start_date          timestamptz NOT NULL,
    end_date            timestamptz NULL,
    next_run_date       timestamptz NOT NULL,
    is_active           boolean NOT NULL DEFAULT TRUE,
    auto_post           boolean NOT NULL DEFAULT FALSE,
    lines_json          text NOT NULL DEFAULT '[]',
    total_amount        numeric(18,3) NOT NULL DEFAULT 0.000,
    currency            varchar(3) NOT NULL DEFAULT 'USD',
    run_count           integer NOT NULL DEFAULT 0,
    last_run_date       timestamptz NULL,
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now(),
    created_by          varchar(100) NULL,
    CONSTRAINT ck_recurring_day_of_month CHECK (day_of_month BETWEEN 1 AND 28),
    CONSTRAINT ck_recurring_frequency
        CHECK (frequency IN ('monthly', 'quarterly', 'yearly'))
);

CREATE INDEX IF NOT EXISTS idx_recurring_entries_title
    ON recurring_entries(title);
CREATE INDEX IF NOT EXISTS idx_recurring_entries_next_run
    ON recurring_entries(next_run_date);
"""


def ensure_product_units_recurring_schema(session) -> None:
    """إنشاء جدولي الوحدات المتعددة والقيود الدورية (Idempotent)."""
    session.execute(text(_DDL))
