# core/tests/integration/_p2_helpers.py
"""Phase 2 shared test helpers (quotations / orders / deliveries / returns).

Proof rule: "الدليل = صفّ في القاعدة".  Helpers write REAL rows into the live
Postgres schema via bootstrap.uow() and the proven api_routers.sales_cycle
services.  Per-run TOKEN keeps the suite re-runnable.
"""
import uuid

from sqlalchemy import text

from api_routers.shared import bootstrap

TOKEN = uuid.uuid4().hex[:6].upper()


def ensure_phase2_schema():
    """يطبّق مخطط المردودات (Phase 2) — idempotent."""
    from core.infrastructure.db.migrations.m2_sales_returns import (
        ensure_sales_returns_schema,
    )
    with bootstrap.uow() as uow:
        ensure_sales_returns_schema(uow.session)
        uow.commit()


def pick_customer(uow):
    """عميل موجود من قاعدة البيانات الحية."""
    row = uow.session.execute(text(
        "SELECT id, name FROM customers ORDER BY id LIMIT 1"
    )).mappings().first()
    return str(row["id"]), row["name"]


def pick_product(uow):
    """منتج موجود بسعر وحدة للاختبار."""
    row = uow.session.execute(text(
        "SELECT id, code, name, unit_price FROM products "
        "ORDER BY id LIMIT 1"
    )).mappings().first()
    return (str(row["id"]), row["code"], row["name"],
            float(row["unit_price"] or 100))


def next_number(uow, table: str, column: str, prefix: str) -> str:
    mx = uow.session.execute(text(
        f"SELECT MAX({column}) FROM {table} WHERE {column} LIKE :p"
    ), {"p": f"{prefix}%"}).scalar()
    n = 1
    if mx:
        try:
            n = int(str(mx).split("-")[-1]) + 1
        except (ValueError, IndexError):
            n = 1
    return f"{prefix}-{n:06d}"


def create_quotation(uow, customer_id, customer_name, lines, created_by="p2test"):
    """إنشاء عرض سعر حقيقي بسطوره في القاعدة (نفس نمط quotations_router)."""
    from api_routers.sales_cycle.utils import document_totals
    from api_routers.sales_cycle.service import _build_serialized_lines

    serialized = _build_serialized_lines(uow, lines)
    totals = document_totals(serialized)
    qid = str(uuid.uuid4())
    qnum = next_number(uow, "sales_quotations", "quotation_number", "QT-P2")

    uow.session.execute(text(
        """
        INSERT INTO sales_quotations (
            id, quotation_number, customer_id, customer_name, currency,
            issue_date, expiry_date, status, subtotal, total_discount,
            amount_after_discount, total_tax, grand_total, notes,
            created_by, created_at, updated_at)
        VALUES (:id, :num, :cid, :cname, 'SAR', CURRENT_DATE,
                CURRENT_DATE + INTERVAL '30 days', 'draft', :subtotal, :tdisc,
                :aad, :ttax, :grand, :notes, :created_by, NOW(), NOW())
        """
    ), {
        "id": qid, "num": qnum, "cid": customer_id, "cname": customer_name,
        "subtotal": totals["subtotal"], "tdisc": totals["total_discount"],
        "aad": totals["amount_after_discount"], "ttax": totals["total_tax"],
        "grand": totals["grand_total"], "notes": "",
        "created_by": created_by,
    })
    for idx, s in enumerate(serialized, 1):
        uow.session.execute(text(
            """
            INSERT INTO quotation_items (
                id, quotation_id, product_id, product_code, product_name,
                quantity, unit_price, discount_percent, tax_percent, unit,
                subtotal, discount_amount, amount_after_discount, tax_amount,
                total, notes)
            VALUES (:id, :qid, :pid, :pcode, :pname, :qty, :up, :dp, :tp,
                    :unit, :sub, :dsc, :aad, :ttax, :total, :notes)
            """
        ), {
            "id": str(uuid.uuid4()), "qid": qid,
            "pid": s["product_id"], "pcode": s["product_code"],
            "pname": s["product_name"], "qty": s["quantity"],
            "up": s["unit_price"], "dp": s["discount_percent"],
            "tp": s["tax_percent"], "unit": s["unit"],
            "sub": s["subtotal"], "dsc": s["discount_amount"],
            "aad": s["amount_after_discount"], "ttax": s["tax_amount"],
            "total": s["total"], "notes": s.get("notes", ""),
        })
    uow.commit()
    return qid, qnum


def create_sales_order(uow, customer_id, customer_name, lines, created_by="p2test"):
    """أمر بيع حقيقي عبر الخدمة المثبتة (service.create_order)."""
    from api_routers.sales_cycle.service import create_order
    return create_order(
        uow,
        customer_id=customer_id,
        customer_name=customer_name,
        currency="SAR",
        created_by=created_by,
        lines=lines,
    )


def create_delivery(uow, order_id, order_number, customer_id, customer_name,
                    lines, created_by="p2test"):
    """إشعار تسليم حقيقي (نفس نمط deliveries_router.create_delivery_record)."""
    from api_routers.sales_cycle.deliveries_router import create_delivery_record
    return create_delivery_record(
        uow, order_id, lines, created_by,
        delivery_date=None, scheduled_date=None,
        carrier=None, vehicle_number=None, driver_name=None, driver_phone=None,
        delivery_address=None, notes="", order_number=order_number,
        customer_id=customer_id, customer_name=customer_name,
    )


def create_return(uow, order_id, delivery_id, customer_id, customer_name,
                  items, reason="customer_return", created_by="p2test"):
    """إنشاء مردود مبيعات حقيقي في القاعدة (Phase 2)."""
    rid = str(uuid.uuid4())
    rnum = next_number(uow, "sales_returns", "return_number", "SR-P2")
    total = 0.0
    uow.session.execute(text(
        """
        INSERT INTO sales_returns (
            id, return_number, company_id, order_id, delivery_id,
            customer_id, customer_name, return_date, reason, status,
            subtotal, total_amount, notes, created_by, created_at, updated_at)
        VALUES (:id, :num, 'single', :oid, :did, :cid, :cname, CURRENT_DATE,
                :reason, 'draft', 0, 0, '', :created_by, NOW(), NOW())
        """
    ), {
        "id": rid, "num": rnum, "oid": order_id, "did": delivery_id,
        "cid": customer_id, "cname": customer_name, "reason": reason,
        "created_by": created_by,
    })
    for it in items:
        lt = float(it["quantity"]) * float(it["unit_price"])
        total += lt
        uow.session.execute(text(
            """
            INSERT INTO sales_return_items (
                id, return_id, product_id, product_code, product_name,
                quantity, unit_price, line_total, notes)
            VALUES (:id, :rid, :pid, :pcode, :pname, :qty, :up, :lt, '')
            """
        ), {
            "id": str(uuid.uuid4()), "rid": rid, "pid": it["product_id"],
            "pcode": it.get("product_code", ""), "pname": it.get("product_name", ""),
            "qty": it["quantity"], "up": it["unit_price"], "lt": lt,
        })
    uow.session.execute(text(
        "UPDATE sales_returns SET subtotal = :t, total_amount = :t "
        "WHERE id = :id"
    ), {"t": total, "id": rid})
    uow.commit()
    return rid, rnum