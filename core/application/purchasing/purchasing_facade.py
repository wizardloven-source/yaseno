# core/application/purchasing/purchasing_facade.py
"""M3.3 Purchasing facade.

Proof rule: "الدليل = صفّ في القاعدة". Every method writes real rows into the
live Postgres schema through ``bootstrap.uow()``. GL posting passes through the
real ``AccountingOrchestrator`` via :mod:`core.application.m3_gl`.

Public surface consumed by ``core/tests/integration/test_purchase_lifecycle.py``:
    ensure_schema()
    create_supplier(name, country=, credit_limit=) -> supplier code
    create_purchase_order(supplier_code, lines, currency=, payment_terms=) -> po number
    post_purchase_order(po_number)
    receive(po_number, [{"product_code", "qty"}]) -> dict
"""

from __future__ import annotations

import uuid
from datetime import datetime, timezone
from decimal import Decimal
from typing import Any, Dict, List, Optional

from sqlalchemy import text

from api_routers.shared import bootstrap
from core.infrastructure.db.migrations.m33_purchasing import ensure_purchasing_schema
from core.application.m3_gl import post_journal, gl_line


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _dec(v: Any) -> Decimal:
    return Decimal(str(v))


class PurchasingFacade:
    """DB-backed purchasing operations (supplier → PO → post → receive)."""

    # --------------------------------------------------------------- schema
    def ensure_schema(self) -> None:
        with bootstrap.uow() as u:
            ensure_purchasing_schema(u.session)
            u.commit()

    # --------------------------------------------------------------- helpers
    def _supplier_name(self, u, code: str) -> str:
        row = u.session.execute(
            text("SELECT name FROM suppliers WHERE code = :c"), {"c": code}
        ).mappings().first()
        if not row:
            raise ValueError(f"supplier {code} not found")
        return row["name"]

    # --------------------------------------------------------------- supplier
    def create_supplier(self, name: str, country: str = "LB",
                        credit_limit: Any = "0", currency: str = "USD") -> str:
        code = f"SUP-{uuid.uuid4().hex[:8].upper()}"
        with bootstrap.uow() as u:
            u.session.execute(
                text(
                    "INSERT INTO suppliers (id, code, name, country, credit_limit, "
                    "currency, status, is_deleted, created_at, created_by, "
                    "updated_at, updated_by, version) "
                    "VALUES (gen_random_uuid(), :code, :name, :country, :credit, "
                    ":currency, 'active', false, now(), 'admin', now(), 'admin', 1)"
                ),
                {"code": code, "name": name, "country": country,
                 "credit": _dec(credit_limit), "currency": currency},
            )
            u.commit()
        return code

    # --------------------------------------------------------------- purchase order
    def create_purchase_order(self, supplier_code: str, lines: List[Dict[str, Any]],
                              currency: str = "USD",
                              payment_terms: str = "net_30") -> str:
        number = f"PO-{uuid.uuid4().hex[:8].upper()}"
        subtotal = sum((_dec(ln["qty"]) * _dec(ln["unit_price"]) for ln in lines),
                       Decimal("0"))
        with bootstrap.uow() as u:
            supplier_name = self._supplier_name(u, supplier_code)
            po_id = u.session.execute(
                text(
                    "INSERT INTO purchase_orders (id, number, order_date, supplier_id, "
                    "supplier_name, currency, payment_terms, subtotal, total_amount, "
                    "status, created_at, created_by, version) "
                    "VALUES (gen_random_uuid(), :number, now(), :sid, :sname, :currency, "
                    ":terms, :subtotal, :total, 'draft', now(), 'admin', 1) RETURNING id"
                ),
                {"number": number, "sid": supplier_code, "sname": supplier_name,
                 "currency": currency, "terms": payment_terms,
                 "subtotal": subtotal, "total": subtotal},
            ).scalar()
            for i, ln in enumerate(lines):
                line_total = _dec(ln["qty"]) * _dec(ln["unit_price"])
                u.session.execute(
                    text(
                        "INSERT INTO purchase_order_lines (id, order_id, product_code, "
                        "product_name, quantity, unit_price, total_amount, "
                        "received_quantity, currency, line_order) "
                        "VALUES (gen_random_uuid(), :oid, :pc, :pn, :qty, :price, "
                        ":total, 0, :currency, :ord)"
                    ),
                    {"oid": po_id, "pc": ln["product_code"],
                     "pn": ln.get("product_name", ln["product_code"]),
                     "qty": _dec(ln["qty"]), "price": _dec(ln["unit_price"]),
                     "total": line_total, "currency": currency, "ord": i + 1},
                )
            u.commit()
        return number

    def _po_row(self, u, number: str) -> Dict[str, Any]:
        row = u.session.execute(
            text("SELECT id, status, currency FROM purchase_orders WHERE number = :n"),
            {"n": number},
        ).mappings().first()
        if not row:
            raise ValueError(f"purchase order {number} not found")
        return row

    def post_purchase_order(self, po_number: str) -> None:
        with bootstrap.uow() as u:
            row = self._po_row(u, po_number)
            if row["status"] != "draft":
                raise ValueError(f"cannot post PO in status {row['status']}")
            u.session.execute(
                text("UPDATE purchase_orders SET status = 'posted', "
                     "posted_at = now(), posted_by = 'admin', version = version + 1 "
                     "WHERE number = :n"),
                {"n": po_number},
            )
            u.commit()

    # --------------------------------------------------------------- receiving (GRN)
    def receive(self, po_number: str, lines: List[Dict[str, Any]]) -> Dict[str, Any]:
        """Receive goods against a posted PO.

        Creates ``grn_items`` rows, ``purchase`` ``stock_movements``, bumps
        ``purchase_order_lines.received_quantity`` and posts one accrual journal
        entry (Dr 1030 Inventory / Cr 2110 Trade payables) through the real
        AccountingOrchestrator. Returns
        ``{grn_number, movement_count, status, journal_entry_id, received_total}``.
        """
        grn_number = f"GRN-{uuid.uuid4().hex[:8].upper()}"
        with bootstrap.uow() as u:
            po = self._po_row(u, po_number)
            if po["status"] not in ("posted", "partially_received"):
                raise ValueError(f"cannot receive PO in status {po['status']}")
            po_id = po["id"]
            currency = po["currency"]

            # ---- validate every requested line before writing anything (atomic)
            recv_items = []
            for ln in lines:
                lrow = u.session.execute(
                    text("SELECT id, product_code, product_name, quantity, unit_price, "
                         "received_quantity FROM purchase_order_lines "
                         "WHERE order_id=:oid AND product_code=:pc"),
                    {"oid": po_id, "pc": ln["product_code"]},
                ).mappings().first()
                if not lrow:
                    raise ValueError(f"line {ln['product_code']} not on PO {po_number}")
                qty = _dec(ln["qty"])
                if qty <= 0:
                    raise ValueError("receive qty must be positive")
                remaining = _dec(lrow["quantity"]) - _dec(lrow["received_quantity"])
                if qty > remaining:
                    raise ValueError(
                        f"over-receipt on {ln['product_code']}: requested {qty}, remaining {remaining}")
                recv_items.append((lrow, qty))

            if not recv_items:
                raise ValueError("no lines to receive")

            # ---- apply receipts
            receipt_total = Decimal("0")
            for lrow, qty in recv_items:
                unit_price = _dec(lrow["unit_price"])
                ext = qty * unit_price
                receipt_total += ext
                u.session.execute(
                    text("INSERT INTO grn_items (id, grn_number, purchase_order_id, "
                         "purchase_order_number, product_code, product_name, ordered_quantity, "
                         "received_quantity, unit_price, extended_cost, currency, received_by) "
                         "VALUES (gen_random_uuid(), :g, :pid, :pnum, :pc, :pn, :oq, :rq, "
                         ":up, :ext, :cur, 'admin')"),
                    {"g": grn_number, "pid": po_id, "pnum": po_number,
                     "pc": lrow["product_code"], "pn": lrow["product_name"],
                     "oq": _dec(lrow["quantity"]), "rq": qty, "up": unit_price,
                     "ext": ext, "cur": currency},
                )
                u.session.execute(
                    text("INSERT INTO stock_movements (id, entity_type, entity_id, movement_type, "
                         "quantity, unit_cost, total_cost, currency, reference_type, reference_id, "
                         "movement_date, created_at, created_by, version) "
                         "VALUES (gen_random_uuid(), 'product', :eid, 'purchase', :q, :uc, :tc, "
                         ":cur, 'grn', :g, now(), now(), 'admin', 1)"),
                    {"eid": lrow["product_code"], "q": qty, "uc": unit_price, "tc": ext,
                     "cur": currency, "g": grn_number},
                )
                u.session.execute(
                    text("UPDATE purchase_order_lines SET received_quantity = received_quantity + :q "
                         "WHERE id=:lid"),
                    {"q": qty, "lid": lrow["id"]},
                )

            # ---- derive PO status from aggregate received vs ordered
            agg = u.session.execute(
                text("SELECT COALESCE(SUM(received_quantity),0) AS rq, COALESCE(SUM(quantity),0) AS q "
                     "FROM purchase_order_lines WHERE order_id=:oid"),
                {"oid": po_id},
            ).mappings().first()
            new_status = ("fully_received"
                          if _dec(agg["q"]) > 0 and _dec(agg["rq"]) >= _dec(agg["q"])
                          else "partially_received")

            # ---- post accrual JE (only when there is value to recognise)
            je_id = None
            if receipt_total > 0:
                res = post_journal(
                    u,
                    entity_type="purchase_receipt",
                    entity_id=grn_number,
                    description=f"استلام بضاعة {po_number} — GRN {grn_number}",
                    lines=[
                        gl_line("1030", debit=receipt_total, currency=currency),
                        gl_line("2110", credit=receipt_total, currency=currency),
                    ],
                    transaction_type="purchase_receipt",
                    reference_number=grn_number,
                    commit=False,
                )
                je_id = res.journal_entry_id

            u.session.execute(
                text("UPDATE purchase_orders SET status=CAST(:st AS purchase_order_status_enum), "
                     "received_at=now(), received_by='admin', journal_entry_id=:je, "
                     "version=version+1 WHERE number=:n"),
                {"st": new_status, "je": je_id, "n": po_number},
            )
            u.commit()

        return {"grn_number": grn_number, "movement_count": len(recv_items),
                "status": new_status, "journal_entry_id": je_id,
                "received_total": receipt_total}

    # --------------------------------------------------------------- supplier invoice
    def create_supplier_invoice(self, po_number: str,
                                lines: List[Dict[str, Any]]) -> Dict[str, Any]:
        """Create a supplier bill for a PO and match it against the GRN.

        ``lines`` mirror the receipt: ``[{"product_code", "qty", "unit_price"}]``.
        Each invoice line is compared to the latest GRN item for the same
        product; ``match_status`` is ``matched`` only when every line agrees on
        quantity and unit price, otherwise ``mismatch``. The total is posted as
        Dr 2110 (trade payables) / Cr 1030 (inventory) through the real
        orchestrator only when fully matched. Returns
        ``{invoice_number, invoice_id, match_status, matched, total_amount, supplier}``.
        """
        with bootstrap.uow() as u:
            po = self._po_row(u, po_number)
            po_id = po["id"]
            currency = po["currency"]
            supplier_id = u.session.execute(
                text("SELECT supplier_id FROM purchase_orders WHERE id=:i"), {"i": po_id}
            ).scalar()
            supplier_name = self._supplier_name(u, supplier_id)

            inv_number = f"SI-{uuid.uuid4().hex[:8].upper()}"
            lines_data = []
            subtotal = Decimal("0")
            for ln in lines:
                grn = u.session.execute(
                    text("SELECT id, received_quantity, unit_price FROM grn_items "
                         "WHERE purchase_order_id=:pid AND product_code=:pc "
                         "ORDER BY received_at DESC LIMIT 1"),
                    {"pid": po_id, "pc": ln["product_code"]},
                ).mappings().first()
                qty = _dec(ln["qty"])
                price = _dec(ln.get("unit_price", grn["unit_price"] if grn else 0))
                line_total = qty * price
                subtotal += line_total
                lines_data.append({"product_code": ln["product_code"],
                                   "qty": qty, "price": price, "grn": grn})

            inv_id = u.session.execute(
                text(
                    "INSERT INTO supplier_invoices (id, number, invoice_date, supplier_id, "
                    "supplier_name, purchase_order_id, currency, subtotal, tax_amount, "
                    "total_amount, status, matched, match_status, created_at, created_by, "
                    "updated_at, updated_by, version) "
                    "VALUES (gen_random_uuid(), :n, now(), :sid, :sn, :pid, :cur, :sub, 0, "
                    ":tot, 'draft', false, 'pending', now(), 'admin', now(), 'admin', 1) "
                    "RETURNING id"
                ),
                {"n": inv_number, "sid": supplier_id, "sn": supplier_name,
                 "pid": po_id, "cur": currency, "sub": subtotal, "tot": subtotal},
            ).scalar()

            matched = True
            for i, ld in enumerate(lines_data):
                grn = ld["grn"]
                grn_qty = _dec(grn["received_quantity"]) if grn else Decimal("0")
                grn_price = _dec(grn["unit_price"]) if grn else Decimal("0")
                line_matched = (grn is not None and grn_qty == ld["qty"]
                                and grn_price == ld["price"])
                if not line_matched:
                    matched = False
                u.session.execute(
                    text(
                        "INSERT INTO supplier_invoice_lines (id, invoice_id, "
                        "grn_item_id, product_code, product_name, quantity, "
                        "unit_price, total_amount, currency, matched_quantity, "
                        "line_order, created_at, created_by, version) "
                        "VALUES (gen_random_uuid(), :iid, :gid, :pc, :pc, :q, :p, "
                        ":t, :cur, :mq, :ord, now(), 'admin', 1)"
                    ),
                    {"iid": inv_id, "gid": grn["id"] if grn else None,
                     "pc": ld["product_code"], "q": ld["qty"], "p": ld["price"],
                     "t": ld["qty"] * ld["price"], "cur": currency,
                     "mq": grn_qty if line_matched else 0, "ord": i + 1},
                )

            match_status = "matched" if matched else "mismatch"
            u.session.execute(
                text("UPDATE supplier_invoices SET match_status=:ms, matched=:m "
                     "WHERE id=:iid"),
                {"ms": match_status, "m": matched, "iid": inv_id},
            )

            # ---- post the payable JE only when fully matched (Dr 2110 / Cr 1030)
            je_id = None
            if matched and subtotal > 0:
                res = post_journal(
                    u,
                    entity_type="supplier_invoice",
                    entity_id=inv_number,
                    description=f"فاتورة مورد {inv_number} — {po_number}",
                    lines=[
                        gl_line("2110", debit=subtotal, currency=currency),
                        gl_line("1030", credit=subtotal, currency=currency),
                    ],
                    transaction_type="supplier_invoice",
                    reference_number=inv_number,
                    commit=False,
                )
                je_id = res.journal_entry_id
                u.session.execute(
                    text("UPDATE supplier_invoices SET journal_entry_id=:je, "
                         "status='posted', version=version+1 WHERE id=:iid"),
                    {"je": je_id, "iid": inv_id},
                )
            u.commit()

        return {"invoice_number": inv_number, "invoice_id": inv_id,
                "match_status": match_status, "matched": matched,
                "total_amount": subtotal, "supplier": supplier_name}

