# core/application/manufacturing/manufacturing_facade.py
"""M3.5 Manufacturing (MRP) facade.

Proof rule: "الدليل = صفّ في القاعدة". Every method writes real rows into the
live Postgres schema through ``bootstrap.uow()``. GL posting passes through the
real ``AccountingOrchestrator`` via :mod:`core.application.m3_gl` (G1).

Accounts (read from ``accounts`` before writing): 1030 inventory,
1410 finished goods, 1420 WIP (قيد التطوير).
"""

from __future__ import annotations

import uuid
from decimal import Decimal
from typing import Any, Dict, List, Optional

from sqlalchemy import text

from api_routers.shared import bootstrap
from core.infrastructure.db.migrations.m35_manufacturing import ensure_manufacturing_schema
from core.application.m3_gl import post_journal, gl_line
from core.domain.manufacturing import BomCycleError, explode_bom, BomLine

__all__ = ["ManufacturingFacade", "BomCycleError"]


def _dec(v: Any) -> Decimal:
    return v if isinstance(v, Decimal) else Decimal(str(v))


class ManufacturingFacade:
    """DB-backed MRP operations (BOM → explosion → work order → completion)."""

    def ensure_schema(self) -> None:
        with bootstrap.uow() as u:
            ensure_manufacturing_schema(u.session)
            u.commit()

    # --------------------------------------------------------------- products
    def create_product(self, code: str, name: str,
                       purchase_price: Any = "0") -> str:
        """Insert a component/product row (idempotent by unique ``code``)."""
        with bootstrap.uow() as u:
            exists = u.session.execute(
                text("SELECT 1 FROM products WHERE code = :c"), {"c": code}
            ).scalar()
            if not exists:
                u.session.execute(
                    text(
                        "INSERT INTO products (id, code, name, unit_price, currency, "
                        "tax_rate, purchase_price, wholesale_price, stock_quantity, "
                        "min_stock, max_stock, base_unit, weight, weight_unit, length, "
                        "width, height, is_active, is_featured, allow_backorder, "
                        "batch_tracking, low_stock_alert, created_at, updated_at, version) "
                        "VALUES (gen_random_uuid(), :code, :name, :pp, 'USD', 0, :pp, :pp, "
                        "0, 0, 0, 'pc', 0, 'kg', 0, 0, 0, true, false, true, false, "
                        "false, now(), now(), 1)"
                    ),
                    {"code": code, "name": name, "pp": _dec(purchase_price)},
                )
            u.commit()
    # --------------------------------------------------------------- helpers
    def _bom_by_code(self, u, bom_code: str):
        row = u.session.execute(
            text("SELECT id, product_code, is_active FROM boms WHERE bom_code = :c"),
            {"c": bom_code},
        ).mappings().first()
        if not row:
            raise ValueError(f"BOM {bom_code} not found")
        return row

    def _lines_for(self, u, product_code: str) -> List[BomLine]:
        """Active BOM lines of a product (empty list ⇒ leaf component)."""
        rows = u.session.execute(
            text(
                "SELECT l.component_code, l.quantity_per_unit, l.waste_percent "
                "FROM bom_lines l JOIN boms b ON b.id = l.bom_id "
                "WHERE b.product_code = :pc AND b.is_active = true "
                "ORDER BY l.line_order"
            ),
            {"pc": product_code},
        ).mappings().all()
        return [BomLine(component_code=r["component_code"],
                        quantity_per_unit=_dec(r["quantity_per_unit"]),
                        waste_percent=_dec(r["waste_percent"])) for r in rows]

    def _cost_of(self, u, component_code: str) -> Decimal:
        """Rolled-up cost of a component (row in DB, no invented numbers).

        A component that has its own active BOM is a sub-assembly: use its
        stored ``boms.standard_cost`` (already rolled up when that BOM was
        saved). Otherwise fall back to ``products.purchase_price``.
        """
        sub = u.session.execute(
            text("SELECT standard_cost FROM boms "
                 "WHERE product_code = :c AND is_active = true"),
            {"c": component_code},
        ).scalar()
        if sub is not None:
            return _dec(sub)
        v = u.session.execute(
            text("SELECT purchase_price FROM products WHERE code = :c"),
            {"c": component_code},
        ).scalar()
        return _dec(v) if v is not None else Decimal("0")

    # --------------------------------------------------------------- BOM
    def create_bom(self, product_code: str, lines: List[Dict[str, Any]],
                   scrap_percent: Any = "0", bom_code: Optional[str] = None) -> str:
        """Create a BOM with its component lines. Returns the bom_code."""
        if not lines:
            raise ValueError("BOM requires at least one line")
        bom_code = bom_code or f"BOM-{uuid.uuid4().hex[:8].upper()}"
        with bootstrap.uow() as u:
            dup = u.session.execute(
                text("SELECT 1 FROM boms WHERE product_code = :p"), {"p": product_code}
            ).scalar()
            if dup:
                raise ValueError(f"BOM already exists for {product_code}")
            rollup = Decimal("0")
            for ln in lines:
                rollup += (_dec(ln["quantity_per_unit"]) *
                           self._cost_of(u, ln["component_code"]))
            bom_id = u.session.execute(
                text(
                    "INSERT INTO boms (id, product_code, bom_code, version, output_unit, "
                    "scrap_percent, status, is_active, standard_cost, effective_from, "
                    "created_at, created_by, updated_at, updated_by) "
                    "VALUES (gen_random_uuid(), :pc, :bc, 1, 'pc', :scrap, 'active', "
                    "true, :cost, now(), now(), 'admin', now(), 'admin') RETURNING id"
                ),
                {"pc": product_code, "bc": bom_code,
                 "scrap": _dec(scrap_percent), "cost": rollup},
            ).scalar()
            for i, ln in enumerate(lines):
                u.session.execute(
                    text(
                        "INSERT INTO bom_lines (id, bom_id, component_code, "
                        "quantity_per_unit, waste_percent, unit, line_order, "
                        "created_at, created_by) "
                        "VALUES (gen_random_uuid(), :bid, :cc, :qpu, :wp, 'pc', "
                        ":ord, now(), 'admin')"
                    ),
                    {"bid": bom_id, "cc": ln["component_code"],
                     "qpu": _dec(ln["quantity_per_unit"]),
                     "wp": _dec(ln.get("waste_percent", 0)), "ord": i + 1},
                )
            u.commit()
        return bom_code

    # --------------------------------------------------------------- explosion
    def explode(self, product_code: str, qty,
                available: Optional[Dict[str, Any]] = None) -> Dict[str, Decimal]:
        """Multi-level BOM explosion → ``{component_code: net_qty}``.

        Raises :class:`BomCycleError` when a BOM references itself.
        """
        with bootstrap.uow() as u:
            return explode_bom(lambda pc: self._lines_for(u, pc), product_code, qty,
                               {k: _dec(v) for k, v in (available or {}).items()})


    # --------------------------------------------------------------- work orders
    def create_work_order(self, bom_code: str, planned_qty,
                          product_code: Optional[str] = None) -> str:
        """Create a planned work order against a BOM. Returns the WO number."""
        planned_qty = _dec(planned_qty)
        if planned_qty <= 0:
            raise ValueError("planned_qty must be positive")
        wo_number = f"WO-{uuid.uuid4().hex[:8].upper()}"
        with bootstrap.uow() as u:
            bom = self._bom_by_code(u, bom_code)
            # std cost per unit of the parent, from the BOM roll-up
            std = u.session.execute(
                text("SELECT standard_cost FROM boms WHERE id = :i"), {"i": bom["id"]}
            ).scalar()
            u.session.execute(
                text(
                    "INSERT INTO work_orders (id, work_order_number, product_code, "
                    "bom_id, planned_qty, produced_qty, scrap_qty, status, priority, "
                    "std_cost, created_at, created_by, updated_at, updated_by) "
                    "VALUES (gen_random_uuid(), :wo, :pc, :bid, :pq, 0, 0, 'planned', "
                    "1, :std, now(), 'admin', now(), 'admin')"
                ),
                {"wo": wo_number, "pc": product_code or bom["product_code"],
                 "bid": bom["id"], "pq": planned_qty, "std": _dec(std)},
            )
            u.commit()
        return wo_number

    def _wo_row(self, u, wo_number: str):
        row = u.session.execute(
            text("SELECT id, status, planned_qty, product_code, bom_id, std_cost "
                 "FROM work_orders WHERE work_order_number = :n"),
            {"n": wo_number},
        ).mappings().first()
        if not row:
            raise ValueError(f"work order {wo_number} not found")
        return row

    def release_work_order(self, wo_number: str) -> None:
        """planned → released (components may now be issued)."""
        with bootstrap.uow() as u:
            row = self._wo_row(u, wo_number)
            if str(row["status"]) != "planned":
                raise ValueError(f"cannot release WO in status {row['status']}")
            u.session.execute(
                text("UPDATE work_orders SET status='released', version=version+1, "
                     "updated_at=now() WHERE id = :i"),
                {"i": row["id"]},
            )
            u.commit()

    def start_work_order(self, wo_number: str) -> None:
        """released → in_progress (records actual_start)."""
        with bootstrap.uow() as u:
            row = self._wo_row(u, wo_number)
            if str(row["status"]) != "released":
                raise ValueError(f"cannot start WO in status {row['status']}")
            u.session.execute(
                text("UPDATE work_orders SET status='in_progress', "
                     "actual_start=now(), version=version+1, updated_at=now() "
                     "WHERE id = :i"),
                {"i": row["id"]},
            )
            u.commit()

    # --------------------------------------------------------------- completion
    def _bom_lines(self, u, bom_id):
        return u.session.execute(
            text("SELECT component_code, quantity_per_unit, waste_percent "
                 "FROM bom_lines WHERE bom_id = :b ORDER BY line_order"),
            {"b": bom_id},
        ).mappings().all()

    def complete_work_order(self, wo_number: str, produced_qty=None,
                            scrap_qty: Any = "0") -> Dict[str, Any]:
        """Finish a work order in a **single UoW** (blueprint §M3.5 hooks).

        1. Backflush: issue components per BOM × produced qty (waste included)
           → ``work_order_material_issues`` rows.
        2. Output: receive finished goods → ``work_order_outputs`` row.
        3. GL through the real orchestrator (WIP in, WIP out).
        4. Variance (standard vs actual material cost) → 5010.

        Returns ``{work_order_number, produced_qty, material_cost,
        standard_cost, variance, batch_number, journal_entry_ids}``.
        """
        with bootstrap.uow() as u:
            row = self._wo_row(u, wo_number)
            status = str(row["status"])
            if status not in ("released", "in_progress"):
                raise ValueError(f"cannot complete WO in status {status}")

            planned = _dec(row["planned_qty"])
            produced = _dec(produced_qty) if produced_qty is not None else planned
            scrap = _dec(scrap_qty)
            if produced < 0 or scrap < 0:
                raise ValueError("produced_qty and scrap_qty cannot be negative")

            material_cost = Decimal("0")
            mat_rows = []
            for ln in self._bom_lines(u, row["bom_id"]):
                factor = Decimal("1") + _dec(ln["waste_percent"]) / Decimal("100")
                issued = (_dec(ln["quantity_per_unit"]) * produced * factor)
                unit_cost = self._cost_of(u, ln["component_code"])
                ext = issued * unit_cost
                material_cost += ext
                mat_rows.append((ln["component_code"], issued, unit_cost, ext))

            # ---- 1. material issues (backflush)
            for cc, issued, unit_cost, ext in mat_rows:
                u.session.execute(
                    text(
                        "INSERT INTO work_order_material_issues (id, work_order_id, "
                        "component_code, issued_qty, unit_cost, total_cost, issued_at, "
                        "issued_by, created_at, created_by) "
                        "VALUES (gen_random_uuid(), :wid, :cc, :q, :uc, :tc, now(), "
                        "'admin', now(), 'admin')"
                    ),
                    {"wid": row["id"], "cc": cc, "q": issued,
                     "uc": unit_cost, "tc": ext},
                )
                # Stock ledger row — quantity is positive; the direction is carried
                # by movement_type ('material_issue' = out of inventory).
                # Keeps stock_movements in step with work_order_material_issues
                # and the GL credit to 1030 inventory.
                u.session.execute(
                    text(
                        "INSERT INTO stock_movements (id, entity_type, entity_id, "
                        "movement_type, quantity, unit_cost, total_cost, currency, "
                        "reference_type, reference_id, movement_date, created_at, "
                        "created_by, version) VALUES (gen_random_uuid(), 'product', "
                        ":cc, 'material_issue', :q, :uc, :tc, 'USD', 'work_order', "
                        ":wo, now(), now(), 'admin', 1)"
                    ),
                    {"cc": cc, "q": issued, "uc": unit_cost,
                     "tc": ext, "wo": wo_number},
                )

            # ---- 2. finished-goods output
            batch = f"FG-{uuid.uuid4().hex[:8].upper()}"
            std_total = _dec(row["std_cost"]) * produced
            u.session.execute(
                text(
                    "INSERT INTO work_order_outputs (id, work_order_id, product_code, "
                    "produced_qty, batch_number, unit_cost, total_cost, produced_at, "
                    "produced_by, created_at, created_by) "
                    "VALUES (gen_random_uuid(), :wid, :pc, :q, :b, :uc, :tc, now(), "
                    "'admin', now(), 'admin')"
                ),
                {"wid": row["id"], "pc": row["product_code"], "q": produced,
                 "b": batch, "uc": _dec(row["std_cost"]), "tc": std_total},
            )
            # Finished-goods receipt into stock — positive quantity.
            u.session.execute(
                text(
                    "INSERT INTO stock_movements (id, entity_type, entity_id, "
                    "movement_type, quantity, unit_cost, total_cost, currency, "
                    "reference_type, reference_id, movement_date, created_at, "
                    "created_by, version) VALUES (gen_random_uuid(), 'product', "
                    ":pc, 'production_receipt', :q, :uc, :tc, 'USD', 'work_order', "
                    ":wo, now(), now(), 'admin', 1)"
                ),
                {"pc": row["product_code"], "q": produced,
                 "uc": _dec(row["std_cost"]), "tc": std_total, "wo": wo_number},
            )

            # ---- 3. GL: materials into WIP, then WIP into finished goods
            je_ids = []
            if material_cost > 0:
                res = post_journal(
                    u, entity_type="work_order_material", entity_id=wo_number,
                    description=f"صرف مواد أمر العمل {wo_number}",
                    lines=[gl_line("1420", debit=material_cost),
                           gl_line("1030", credit=material_cost)],
                    transaction_type="work_order_issue", reference_number=wo_number,
                    commit=False,
                )
                je_ids.append(res.journal_entry_id)
            if std_total > 0:
                res = post_journal(
                    u, entity_type="work_order_output", entity_id=wo_number,
                    description=f"استلام إنتاج أمر العمل {wo_number}",
                    lines=[gl_line("1410", debit=std_total),
                           gl_line("1420", credit=std_total)],
                    transaction_type="work_order_receipt", reference_number=wo_number,
                    commit=False,
                )
                je_ids.append(res.journal_entry_id)

            # ---- 4. variance: actual materials vs standard absorbed
            variance = (material_cost - std_total).quantize(Decimal("0.01"))
            if variance != 0:
                dr, cr = (("5010", "1420") if variance > 0 else ("1420", "5010"))
                res = post_journal(
                    u, entity_type="work_order_variance", entity_id=wo_number,
                    description=f"فرق تكلفة أمر العمل {wo_number}",
                    lines=[gl_line(dr, debit=abs(variance)),
                           gl_line(cr, credit=abs(variance))],
                    transaction_type="work_order_variance", reference_number=wo_number,
                    commit=False,
                )
                je_ids.append(res.journal_entry_id)

            u.session.execute(
                text("UPDATE work_orders SET status='completed', produced_qty=:pq, "
                     "scrap_qty=:sq, actual_end=now(), total_actual_cost=:ac, "
                     "version=version+1, updated_at=now() WHERE id = :i"),
                {"pq": produced, "sq": scrap, "ac": material_cost, "i": row["id"]},
            )
            u.commit()

        return {"work_order_number": wo_number, "produced_qty": produced,
                "material_cost": material_cost, "standard_cost": std_total,
                "variance": variance, "batch_number": batch,
                "journal_entry_ids": je_ids}

    # --------------------------------------------------------------- reporting
    def variance_report(self) -> List[Dict[str, Any]]:
        """Actual vs standard cost per WO (frontend variance report)."""
        with bootstrap.uow() as u:
            rows = u.session.execute(
                text("SELECT work_order_number, planned_qty, produced_qty, status, "
                     "std_cost, total_actual_cost FROM work_orders "
                     "ORDER BY created_at DESC")
            ).mappings().all()
            out = []
            for r in rows:
                actual = _dec(r["total_actual_cost"])
                std = _dec(r["std_cost"]) * _dec(r["produced_qty"] or 0)
                out.append({"work_order_number": r["work_order_number"],
                            "planned_qty": _dec(r["planned_qty"]),
                            "produced_qty": _dec(r["produced_qty"] or 0),
                            "status": str(r["status"]), "standard_cost": std,
                            "actual_cost": actual,
                            "variance": actual - std})
            return out

    def cancel_work_order(self, wo_number: str) -> None:
        """planned/released → cancelled."""
        with bootstrap.uow() as u:
            row = self._wo_row(u, wo_number)
            if str(row["status"]) not in ("planned", "released"):
                raise ValueError(f"cannot cancel WO in status {row['status']}")
            u.session.execute(
                text("UPDATE work_orders SET status='cancelled', version=version+1, "
                     "updated_at=now() WHERE id = :i"),
                {"i": row["id"]},
            )
            u.commit()

