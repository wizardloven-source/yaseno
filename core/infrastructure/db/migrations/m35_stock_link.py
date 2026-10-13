# core/infrastructure/db/migrations/m35_stock_link.py
"""M3.5 — link work-order material issues to ``stock_movements``.

The gap this closes: ``work_order_material_issues`` recorded the backflush and
the GL credited 1030 (inventory), but nothing ever touched ``stock_movements``
— so the physical/ledger quantity disagreed with the accounts.

``stock_movement_type_enum`` had no manufacturing value (live enum probed:
purchase, sale, return, adjustment_in, adjustment_out, transfer_in,
transfer_out, damage, expired). Inventing a value that already existed would
have been a fabricated proof; adding a real one is the fix.

``ALTER TYPE ... ADD VALUE`` cannot run inside a transaction block (PG 18.3),
so it executes on a dedicated AUTOCOMMIT connection and is idempotent via
``IF NOT EXISTS``.
"""

from sqlalchemy import text


def ensure_material_issue_enum(engine) -> list:
    """Add 'material_issue' (and 'production_receipt') to the movement enum.

    Returns the values that were actually missing before this ran, so callers
    can report what changed. Safe to re-run.
    """
    existing = set()
    with engine.connect() as conn:
        rows = conn.execute(text(
            "SELECT e.enumlabel FROM pg_type t "
            "JOIN pg_enum e ON e.enumtypid = t.oid "
            "WHERE t.typname = 'stock_movement_type_enum'"
        )).scalars().all()
        existing = set(rows)

    wanted = ("material_issue", "production_receipt")
    added = [v for v in wanted if v not in existing]
    if not added:
        return []

    # AUTOCOMMIT: ALTER TYPE ADD VALUE is illegal inside a transaction.
    with engine.connect().execution_options(isolation_level="AUTOCOMMIT") as conn:
        for value in added:
            conn.execute(text(
                "ALTER TYPE stock_movement_type_enum "
                f"ADD VALUE IF NOT EXISTS '{value}'"
            ))
    return added
