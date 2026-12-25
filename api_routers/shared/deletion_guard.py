"""
Deletion Guard - حماية السجلات من الحذف العشوائي ومنع السجلات اليتيمة

قبل تنفيذ أي عملية حذف لـ عميل، مورد، صنف، صندوق/بنك، أو حساب في دليل الحسابات:
يفحص وجود أي سجلات مرتبطة به في جداول:
  invoices, purchase_orders, payments, journal_lines, stock_movements, pos_receipts.

إذا وجدت أي حركة سابقة، يرفع استثناء HTTP 409 Conflict مع رسالة عربية واضحة.
"""

from fastapi import HTTPException
from sqlalchemy import text

# جداول movements التي تشير إلى customer/supplier/product/fund/account
_RELATION_TABLES = {
    "customer": [
        ("invoices", "customer_id"),
        ("payments", "customer_id"),
        ("pos_receipts", "customer_id"),
    ],
    "supplier": [
        ("purchase_orders", "supplier_id"),
        ("payments", "supplier_id"),
    ],
    "product": [
        ("invoice_lines", "product_code"),
        ("purchase_order_lines", "product_code"),
        ("stock_movements", "product_code"),
    ],
    "fund": [
        ("payments", "fund_id"),
        ("invoices", "fund_id"),
        ("pos_receipts", "fund_id"),
    ],
    "account": [
        ("journal_lines", "account_code"),
    ],
}

# رسائل رفض الحذف بالعربية لكل نوع كيان
_DELETE_REFUSAL_MESSAGES = {
    "customer": "لا يمكن حذف هذا العميل لوجود فواتير أو مدفوعات أو إيصالات نقاط بيع مرتبطة به؛ يمكنك تعطيله بدلاً من الحذف",
    "supplier": "لا يمكن حذف هذا المورد لوجود أوامر شراء أو مدفوعات مرتبطة به؛ يمكنك تعطيله بدلاً من الحذف",
    "product": "لا يمكن حذف هذا الصنف لوجود فواتير أو أوامر شراء أو حركات مخزون مرتبطة به؛ يمكنك تعطيله بدلاً من الحذف",
    "fund": "لا يمكن حذف هذا الصندوق أو الحساب البنكي لوجود مدفوعات أو فواتير أو إيصالات نقاط بيع مرتبطة به؛ يمكنك تعطيله بدلاً من الحذف",
    "account": "لا يمكن حذف هذا الحساب ل存在 قيود محاسبية مرتبطة به في دفتر الأستاذ؛ يمكنك إغلاقه بدلاً من الحذف",
}


def check_deletion_guard(uow, entity_type: str, entity_id: str) -> None:
    """
    يتحقق من وجود أي سجلات مرتبطة بالكائن قبل الحذف.
    يرفع HTTPException(status_code=409) إذا وجدت سجلات مرتبطة.

    Args:
        uow: وحدة العمل الحالية (IUnitOfWork) للوصول إلى الجلسة.
        entity_type: نوع الكيان ('customer', 'supplier', 'product', 'fund', 'account').
        entity_id: معرف الكيان المراد حذفه.

    Raises:
        HTTPException: 409 Conflict مع رسالة عربية إذا وجد سجلات مرتبطة.
    """
    relations = _RELATION_TABLES.get(entity_type)
    if not relations:
        return

    for table_name, column_name in relations:
        sql = text(f"SELECT 1 FROM {table_name} WHERE {column_name} = :id LIMIT 1")
        row = uow.session.execute(sql, {"id": entity_id}).first()
        if row is not None:
            message = _DELETE_REFUSAL_MESSAGES.get(
                entity_type,
                "لا يمكن حذف هذا السجل لوجود سجلات مرتبطة به",
            )
            raise HTTPException(
                status_code=409,
                detail=message,
            )
