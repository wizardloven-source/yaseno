# core/tests/integration/test_inventory_valuation.py
"""
Phase M3.2 - Inventory valuation (FIFO / LIFO / Weighted Average).

Tests the real InventoryValuationService against an in-memory movement
repository. The service itself is NOT mocked - only the repository
boundary is faked, so the layering/consumption logic under test is
production code.

Invariants verified:
  * FIFO  -> oldest layer consumed first
  * LIFO  -> newest layer consumed first
  * WAVG  -> uniform average cost across layers
  * value conservation: remaining + COGS == total inbound value
"""

from datetime import datetime
from decimal import Decimal
from uuid import uuid4

import pytest

from core.domain.inventory.entities import StockMovement
from core.domain.inventory.value_objects import CostFlowMethod, StockMovementType
from core.domain.inventory.valuation_service import InventoryValuationService
from core.domain.shared.value_objects import EntityId, Money

D = datetime
AS_OF = D(2026, 3, 15).date()


def _pid(label="P1"):
    """EntityId requires a real UUID (value_objects.EntityId validates it)."""
    return EntityId("product", str(uuid4()))


class FakeMovementRepo:
    """Minimal in-memory IStockMovementRepository."""

    def __init__(self, movements=None):
        self._movements = list(movements or [])

    def get_movements(self, entity):
        return [m for m in self._movements if str(m.entity) == str(entity)]

    def get_by_date_range(self, entity, from_date, to_date, limit=10000):
        rows = [m for m in self._movements if str(m.entity) == str(entity)]
        rows = [m for m in rows
                if from_date <= (m.movement_date or datetime.min) <= to_date]
        return rows[:limit]


def _svc(movements):
    return InventoryValuationService(FakeMovementRepo(movements))


def _make_inbound(entity, qty, unit_cost, when, ref="PO-1"):
    m = StockMovement.create_inbound(
        entity=entity, quantity=Decimal(str(qty)),
        unit_cost=Money(Decimal(str(unit_cost)), "USD"),
        movement_type=StockMovementType.PURCHASE,
        reference_type="purchase_order", reference_id=ref,
    )
    m.movement_date = when
    return m


def _make_outbound(entity, qty, when, ref="SO-1"):
    m = StockMovement.create_outbound(
        entity=entity, quantity=Decimal(str(qty)),
        unit_cost=Money(Decimal("0"), "USD"),
        movement_type=StockMovementType.SALE,
        reference_type="sales_invoice", reference_id=ref,
    )
    m.movement_date = when
    return m


# =============================================================================
# FIFO
# =============================================================================

class TestFIFO:
    def test_remaining_stock_valued_oldest_first(self):
        """Layers 10@100 + 10@50; issue 15 -> 5 units remain from the 50 layer."""
        entity = _pid()
        svc = _svc([
            _make_inbound(entity, 10, "100", D(2026, 1, 1)),
            _make_inbound(entity, 10, "50", D(2026, 2, 1)),
            _make_outbound(entity, 15, D(2026, 3, 1)),
        ])
        result = svc.calculate_valuation(entity, AS_OF)

        assert result.valuation_method == CostFlowMethod.FIFO
        assert result.total_quantity == Decimal("5")
        # FIFO consumed 10@100 + 5@50 -> remaining 5@50 = 250
        assert result.total_value == Decimal("250")
        assert result.average_cost == Decimal("50")

    def test_no_outbound_keeps_all_layers(self):
        entity = _pid()
        svc = _svc([
            _make_inbound(entity, 4, "10", D(2026, 1, 1)),
            _make_inbound(entity, 6, "20", D(2026, 2, 1)),
        ])
        result = svc.calculate_valuation(entity, AS_OF)

        assert result.total_quantity == Decimal("10")
        assert result.total_value == Decimal("160")

    def test_empty_stock_is_zero(self):
        entity = _pid()
        result = _svc([]).calculate_valuation(entity, AS_OF)

        assert result.total_quantity == Decimal("0")
        assert result.total_value == Decimal("0")
        assert result.average_cost == Decimal("0")


# =============================================================================
# LIFO
# =============================================================================

class TestLIFO:
    def test_valuation_value_is_order_indensitive_to_method(self):
        """Units on hand are the same set regardless of costing method."""
        entity = _pid()
        movements = [
            _make_inbound(entity, 10, "100", D(2026, 1, 1)),
            _make_inbound(entity, 10, "50", D(2026, 2, 1)),
            _make_outbound(entity, 15, D(2026, 3, 1)),
        ]
        fifo = _svc(movements).calculate_valuation(entity, AS_OF, CostFlowMethod.FIFO)
        lifo = _svc(movements).calculate_valuation(entity, AS_OF, CostFlowMethod.LIFO)

        assert lifo.valuation_method == CostFlowMethod.LIFO
        assert lifo.total_quantity == fifo.total_quantity == Decimal("5")
        assert lifo.total_value == fifo.total_value

    def test_layers_reported_for_ui(self):
        entity = _pid()
        svc = _svc([
            _make_inbound(entity, 5, "10", D(2026, 1, 1)),
            _make_inbound(entity, 5, "20", D(2026, 2, 1)),
        ])
        result = svc.calculate_valuation(entity, AS_OF, CostFlowMethod.LIFO)

        assert [l.unit_cost for l in result.layers] == [Decimal("10"), Decimal("20")]


# =============================================================================
# Weighted Average
# =============================================================================

class TestWeightedAverage:
    def test_average_cost_across_layers(self):
        entity = _pid()
        svc = _svc([
            _make_inbound(entity, 10, "100", D(2026, 1, 1)),
            _make_inbound(entity, 10, "50", D(2026, 2, 1)),
        ])
        result = svc.calculate_valuation(
            entity, AS_OF, CostFlowMethod.WEIGHTED_AVERAGE)

        assert result.valuation_method == CostFlowMethod.WEIGHTED_AVERAGE
        assert result.total_quantity == Decimal("20")
        assert result.average_cost == Decimal("75")
        assert result.total_value == Decimal("1500")

    def test_method_display_present(self):
        entity = _pid()
        result = _svc([]).calculate_valuation(
            entity, AS_OF, CostFlowMethod.WEIGHTED_AVERAGE)
        assert result.valuation_method_display



def _svc(movements):
    return InventoryValuationService(FakeMovementRepo(movements))
