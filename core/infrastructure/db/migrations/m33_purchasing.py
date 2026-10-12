# core/infrastructure/db/migrations/m33_purchasing.py
"""M3.3 — Purchasing schema additions.

The live database already shipped `suppliers`, `purchase_orders` and
`purchase_order_lines`, but the GRN (goods-receipt note) and supplier-invoice
tables were missing. This migration adds them idempotently.

Account codes referenced (read from pg_enum / accounts before writing):
    1030  المخزون            (Inventory)         -- Dr on receipt
    2110  ذمم دائنة - مورد تجاري (Trade payables)   -- Cr on receipt / Dr on payment
    1200  البنوك               (Bank)              -- Cr on payment settlement
"""

from sqlalchemy import text

# Columns mirror the codebase convention (varchar business keys, audit
# fields created_at / created_by / version) exactly like `purchase_orders`.

_DDL = """
-- goods-receipt lines (what was actually received from the supplier)
CREATE TABLE IF NOT EXISTS grn_items (
    id                  uuid                       PRIMARY KEY DEFAULT gen_random_uuid(),
    grn_number          varchar(50)                NOT NULL,
    purchase_order_id   uuid                       NULL,
    purchase_order_number varchar(50)              NULL,
    product_code        varchar(50)                NOT NULL,
    product_name        varchar(200)               NOT NULL,
    ordered_quantity    numeric(15,3)              NOT NULL,
    received_quantity   numeric(15,3)              NOT NULL,
    unit_price          numeric(15,2)              NOT NULL,
    extended_cost       numeric(15,2)              NOT NULL,
    currency            varchar(3)                 NOT NULL DEFAULT 'USD',
    batch_number        varchar(50)                NULL,
    location            varchar(200)               NULL,
    movement_id         uuid                       NULL,
    journal_entry_id    varchar(100)               NULL,
    received_at         timestamptz                NOT NULL DEFAULT now(),
    received_by         varchar(100)               NOT NULL DEFAULT 'admin',
    created_at          timestamptz                NOT NULL DEFAULT now(),
    created_by          varchar(100)               NOT NULL DEFAULT 'admin',
    version             integer                    NOT NULL DEFAULT 1
);

-- supplier invoice (the bill we receive and 3-way match against PO + GRN)
CREATE TABLE IF NOT EXISTS supplier_invoices (
    id                  uuid                       PRIMARY KEY DEFAULT gen_random_uuid(),
    number              varchar(50)                NOT NULL,
    invoice_date        timestamptz                NOT NULL DEFAULT now(),
    supplier_id         varchar(100)               NOT NULL,
    supplier_name       varchar(200)               NOT NULL,
    purchase_order_id   uuid                       NULL,
    currency            varchar(3)                 NOT NULL DEFAULT 'USD',
    subtotal            numeric(15,2)              NOT NULL DEFAULT 0,
    tax_amount          numeric(15,2)              NOT NULL DEFAULT 0,
    total_amount        numeric(15,2)              NOT NULL DEFAULT 0,
    status              varchar(20)                NOT NULL DEFAULT 'draft',
    matched             boolean                    NOT NULL DEFAULT false,
    match_status        varchar(20)                NOT NULL DEFAULT 'unmatched',
    journal_entry_id    varchar(100)               NULL,
    created_at          timestamptz                NOT NULL DEFAULT now(),
    created_by          varchar(100)               NOT NULL DEFAULT 'admin',
    updated_at          timestamptz                NOT NULL DEFAULT now(),
    updated_by          varchar(100)               NOT NULL DEFAULT 'admin',
    version             integer                    NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS supplier_invoice_lines (
    id                  uuid                       PRIMARY KEY DEFAULT gen_random_uuid(),
    invoice_id          uuid                       NOT NULL,
    po_line_id          uuid                       NULL,
    grn_item_id         uuid                       NULL,
    product_code        varchar(50)                NOT NULL,
    product_name        varchar(200)               NOT NULL,
    quantity            numeric(15,3)              NOT NULL,
    unit_price          numeric(15,2)              NOT NULL,
    total_amount        numeric(15,2)              NOT NULL,
    currency            varchar(3)                 NOT NULL DEFAULT 'USD',
    matched_quantity    numeric(15,3)              NOT NULL DEFAULT 0,
    line_order          integer                    NOT NULL DEFAULT 1,
    created_at          timestamptz                NOT NULL DEFAULT now(),
    created_by          varchar(100)               NOT NULL DEFAULT 'admin',
    version             integer                    NOT NULL DEFAULT 1
);
"""

_INDEXES = """
CREATE INDEX IF NOT EXISTS idx_grn_items_po        ON grn_items(purchase_order_id);
CREATE INDEX IF NOT EXISTS idx_grn_items_grn       ON grn_items(grn_number);
CREATE INDEX IF NOT EXISTS idx_grn_items_product   ON grn_items(product_code);
CREATE INDEX IF NOT EXISTS idx_supplier_inv_number ON supplier_invoices(number);
CREATE INDEX IF NOT EXISTS idx_supplier_inv_po     ON supplier_invoices(purchase_order_id);
CREATE INDEX IF NOT EXISTS idx_supplier_inv_status ON supplier_invoices(status);
CREATE INDEX IF NOT EXISTS idx_supplier_inv_lines  ON supplier_invoice_lines(invoice_id);
"""


def ensure_purchasing_schema(session) -> None:
    """Idempotently create the M3.3 purchasing tables."""
    session.execute(text(_DDL))
    session.execute(text(_INDEXES))
