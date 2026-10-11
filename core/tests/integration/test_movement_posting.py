# core/tests/integration/test_movement_posting.py
"""
Phase M3.2 - Stock movement & batch posting against the real database.

Rule: "الدليل = صفّ في القاعدة" — the evidence is a row in the table. So these
tests drive the *real* Postgres repositories through the real
`bootstrap.uow()` session and assert rows actually land in `stock_movements`
and `stock_batches`. A mocked session would prove nothing about persistence
(column mapping, optimistic-lock versioning, FK to `products`).

Verified invariants:
  * an inbound movement persists as a `stock_movements` row with its qty/cost
  * an outbound movement persists as a `stock_movements` row
  * a StockBatch persists as a `stock_batches` row at version 1
  * re-saving a batch bumps the version and updates in place (no duplicate row)
  * persisted movements are readable back by the valuation service (FIFO)
"""

from datetime import datetime
from decimal import Decimal
from uuid import uuid4

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.domain.inventory.entities import StockBatch, StockMovement
from core.domain.inventory.value_objects import (
    BatchNumber, StockMovementType,
)
from core.domain.inventory.valuation_service import InventoryValuationService
from core.domain.shared.value_objects import EntityId, Money


def _count(table, where="", params=None):
    """Count rows in a real table (real session)."""
    sql = f"SELECT count(*) FROM {table}"
    if where:
        sql += f" WHERE {where}"
    with bootstrap.uow() as u:
        return u.session.execute(text(sql), params or {}).scalar()


def _pid():
    """EntityId requires a real UUID; entity_type/entity_id map to FK columns."""
    return EntityId("product", str(uuid4()))


def _batch_no(prefix="BATCH-TEST"):
    """
    Unique batch number per run.

    `stock_batches.batch_number` carries a UNIQUE index
    (ix_stock_batches_batch_number), so a hardcoded value makes the test
    fail on its second run — a fact the first green run hides.
    """
    return BatchNumber(f"{prefix}-{uuid4().hex[:12].upper()}")


def _inbound(entity, qty, unit_cost, ref="PO-TEST"):
    return StockMovement.create_inbound(
        entity=entity, quantity=Decimal(str(qty)),
        unit_cost=Money(Decimal(str(unit_cost)), "USD"),
        movement_type=StockMovementType.PURCHASE,
        reference_type="purchase_order", reference_id=ref,
        created_by="test",
    )


def _outbound(entity, qty, ref="SO-TEST"):
    return StockMovement.create_outbound(
        entity=entity, quantity=Decimal(str(qty)),
        unit_cost=Money(Decimal("0"), "USD"),
        movement_type=StockMovementType.SALE,
        reference_type="sales_invoice", reference_id=ref,
        created_by="test",
    )


def _run(fn):
    """Execute `fn(uow)` inside a real transaction and commit it."""
    with bootstrap.uow() as u:
        fn(u)
        u.commit()


# =============================================================================
# DB-row evidence: the counts must actually increase
# =============================================================================

def test_inbound_movement_persists_a_row():
    """A purchase movement must appear in `stock_movements`."""
    entity = _pid()
    mv = _inbound(entity, 12, "25.50")
    before = _count("stock_movements")

    _run(lambda u: u.stock_movements.save(mv))

    after = _count("stock_movements")
    assert after == before + 1, (
        f"expected stock_movements to grow by 1, got {before} -> {after}"
    )

    with bootstrap.uow() as u:
        row = u.session.execute(text(
            "SELECT quantity, unit_cost, movement_type FROM stock_movements "
            "WHERE entity_id = :e"
        ), {"e": entity.entity_id}).fetchone()

    assert row is not None, "saved movement is not queryable by entity_id"
    assert Decimal(str(row[0])) == Decimal("12")
    assert Decimal(str(row[1])) == Decimal("25.50")
    assert row[2] == "purchase"


def test_outbound_movement_persists_a_row():
    """A sale movement must also persist (outbound = negative on hand)."""
    entity = _pid()
    mv = _outbound(entity, 5)
    before = _count("stock_movements")

    _run(lambda u: u.stock_movements.save(mv))

    assert _count("stock_movements") == before + 1
    with bootstrap.uow() as u:
        row = u.session.execute(text(
            "SELECT quantity, movement_type FROM stock_movements WHERE entity_id = :e"
        ), {"e": entity.entity_id}).fetchone()
    assert row is not None
    assert Decimal(str(row[0])) == Decimal("5")
    assert row[1] == "sale"


def test_stock_batch_persists_a_row_at_version_one():
    """A new batch lands in `stock_batches` with version 1."""
    entity = _pid()
    bno = _batch_no("BATCH-V1")
    batch = StockBatch.create(
        entity=entity,
        batch_number=bno,
        initial_quantity=Decimal("100"),
        unit_cost=Money(Decimal("8"), "USD"),
        total_cost=Money(Decimal("800"), "USD"),
        created_by="test",
    )
    assert batch.version == 1

    _run(lambda u: u.stock_batches.save(batch))

    with bootstrap.uow() as u:
        row = u.session.execute(text(
            "SELECT version, initial_quantity, unit_cost, batch_number, current_quantity "
            "FROM stock_batches WHERE id = :i"
        ), {"i": str(batch.id.value)}).fetchone()

    assert row is not None, "batch was not persisted to stock_batches"
    assert row[0] == 1, "a new batch must start at version 1"
    assert Decimal(str(row[1])) == Decimal("100")
    assert Decimal(str(row[2])) == Decimal("8")
    assert row[3] == str(bno)
    assert Decimal(str(row[4])) == Decimal("100")


def test_resaving_batch_bumps_version_without_duplicate():
    """
    Optimistic locking: re-saving the same batch updates in place and bumps
    the version — it must NOT insert a second row.
    """
    entity = _pid()
    bno = _batch_no("BATCH-VER")
    batch = StockBatch.create(
        entity=entity,
        batch_number=bno,
        initial_quantity=Decimal("50"),
        unit_cost=Money(Decimal("4"), "USD"),
        total_cost=Money(Decimal("200"), "USD"),
        created_by="test",
    )
    _run(lambda u: u.stock_batches.save(batch))
    bid = str(batch.id.value)

    # consume 20 -> version 1 -> 2
    batch.consume(Decimal("20"))
    assert batch.version == 2
    _run(lambda u: u.stock_batches.save(batch))

    assert _count("stock_batches", "id = :i", {"i": bid}) == 1, (
        "re-saving created a duplicate stock_batches row"
    )
    with bootstrap.uow() as u:
        row = u.session.execute(text(
            "SELECT version, current_quantity FROM stock_batches WHERE id = :i"
        ), {"i": bid}).fetchone()
    assert row[0] == 2, f"version must increment on update, got {row[0]}"
    assert Decimal(str(row[1])) == Decimal("30"), (
        f"expected current_quantity 30 after consuming 20, got {row[1]}"
    )


def test_roundtrip_through_valuation_service():
    """
    Persisted movements must be readable back by the real valuation service,
    tying the persistence layer to the FIFO/LIFO/WAVG math.
    """
    entity = _pid()
    inbound = _inbound(entity, 10, "100")
    inbound.movement_date = datetime(2026, 1, 1)
    inbound2 = _inbound(entity, 10, "50", ref="PO-TEST-2")
    inbound2.movement_date = datetime(2026, 2, 1)
    out = _outbound(entity, 15)
    out.movement_date = datetime(2026, 3, 1)

    def _save(u):
        for m in (inbound, inbound2, out):
            u.stock_movements.save(m)
    _run(_save)

    # Read back through the real repository, as the service does.
    with bootstrap.uow() as u:
        from core.infrastructure.db.postgres.repositories_inventory import (
            PostgresStockMovementRepository,
        )
        repo = PostgresStockMovementRepository(u.session)
        svc = InventoryValuationService(repo)
        result = svc.calculate_valuation(entity, datetime(2026, 3, 15).date())

    # FIFO: consumed 10@100 + 5@50 -> 5@50 remain = 250
    assert result.total_quantity == Decimal("5"), (
        f"expected 5 remaining, got {result.total_quantity}"
    )
    assert result.total_value == Decimal("250"), (
        f"FIFO remaining value should be 250, got {result.total_value}"
    )
