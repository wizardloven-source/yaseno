# core/domain/manufacturing/explosion.py
"""M3.5 — multi-level BOM explosion engine (pure domain logic).

Blueprint (implementation-blueprint.md §M3.5 "Core Logic & Algorithms"):

    explode(product, qty):
        for line in product.bom(bom_version=active):
            req = line.quantity_per_unit * qty * (1 + waste%)
            if line.component.has_active_bom:
                child_reqs += explode(component, req)   # recurse to lowest level
            else:
                net_req = req - available_consolidated(component)
                if net_req > 0: suggestion[component] += net_req
        return aggregate

Cycle detection uses a DFS path of visited BOM product codes and raises
:class:`~core.domain.manufacturing.exceptions.BomCycleError` so a
self-referential BOM can never recurse forever.

This module is deliberately **pure**: it takes a ``get_lines`` callable so the
engine can be unit-tested without a database, while
``ManufacturingFacade`` supplies the real Postgres-backed lookup.
"""

from __future__ import annotations

from dataclasses import dataclass
from decimal import Decimal, ROUND_HALF_UP
from typing import Callable, Dict, Iterable, List, Mapping, Tuple

from .exceptions import BomCycleError

# Quantize to 4 dp — bom_lines.quantity_per_unit is numeric(15,4).
_Q = Decimal("0.0001")


def _dec(v) -> Decimal:
    return v if isinstance(v, Decimal) else Decimal(str(v))


@dataclass(frozen=True)
class BomLine:
    """One component row of a BOM (as read from ``bom_lines``)."""

    component_code: str
    quantity_per_unit: Decimal
    waste_percent: Decimal = Decimal("0")

    def required_for(self, qty: Decimal) -> Decimal:
        """Gross requirement = quantity_per_unit * qty * (1 + waste%)."""
        factor = Decimal("1") + (_dec(self.waste_percent) / Decimal("100"))
        return (_dec(self.quantity_per_unit) * _dec(qty) * factor).quantize(_Q,
                                                                          rounding=ROUND_HALF_UP)


# get_lines(product_code) -> active BOM lines, or [] when the product has none.
LineSource = Callable[[str], List[BomLine]]

# Optional per-component stock netting: {component_code: available_qty}.
Available = Mapping[str, Decimal]


def explode_bom(
    get_lines: LineSource,
    product_code: str,
    qty,
    available: Available | None = None,
) -> Dict[str, Decimal]:
    """Explode ``qty`` of ``product_code`` down to its leaf components.

    Args:
        get_lines: returns the **active** BOM lines for a product code.
            Returning ``[]`` means "leaf — no BOM", which stops recursion.
        product_code: the top-level item to build.
        qty: how many units of ``product_code`` to plan.
        available: optional ``{component_code: on_hand}`` map used to net
            leaf requirements (``net = gross - available``). Components that
            net to <= 0 are omitted from the result.

    Returns:
        ``{leaf_component_code: net_required_qty}`` aggregated across all
        levels. When ``available`` is None the values are gross requirements.

    Raises:
        BomCycleError: when a BOM transitively references itself.
    """
    available = dict(available or {})
    requirements: Dict[str, Decimal] = {}
    _explode(get_lines, product_code, _dec(qty), (str(product_code),), requirements)

    if available:
        net: Dict[str, Decimal] = {}
        for code, gross in requirements.items():
            n = (gross - _dec(available.get(code, 0))).quantize(_Q)
            if n > 0:
                net[code] = n
        return net
    # Gross requirements: drop zero-qty entries (a 0 requirement is no
    # requirement at all — keeps `explode(p, 0) == {}`).
    return {code: qty for code, qty in requirements.items() if qty > 0}


def _explode(
    get_lines: LineSource,
    product_code: str,
    qty: Decimal,
    path: Tuple[str, ...],
    requirements: Dict[str, Decimal],
) -> None:
    lines = get_lines(product_code)
    if not lines:
        # Top-level call on a product with no BOM — nothing to explode.
        return

    for line in lines:
        component = str(line.component_code)
        req = line.required_for(qty)

        if component in path:
            raise BomCycleError(path + (component,))

        child_lines = get_lines(component)
        if child_lines:
            # Component is itself made → recurse one level deeper.
            _explode(get_lines, component, req, path + (component,), requirements)
        else:
            requirements[component] = requirements.get(component, Decimal("0")) + req


def exploded_levels(
    get_lines: LineSource, product_code: str, qty
) -> List[Tuple[int, str, Decimal]]:
    """Explosion trace for the planning grid: ``[(level, component, qty), ...]``.

    Level 1 = direct components of ``product_code``, level 2 = their
    components, and so on. Used to render the indented BOM tree in the UI.
    """
    rows: List[Tuple[int, str, Decimal]] = []
    _walk(get_lines, product_code, _dec(qty), (str(product_code),), 1, rows)
    return rows


def _walk(get_lines, product_code, qty, path, level, rows) -> None:
    for line in get_lines(product_code):
        component = str(line.component_code)
        req = line.required_for(qty)
        if component in path:
            raise BomCycleError(path + (component,))
        rows.append((level, component, req))
        if get_lines(component):
            _walk(get_lines, component, req, path + (component,), level + 1, rows)
