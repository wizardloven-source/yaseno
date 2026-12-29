# core/infrastructure/db/migrations/m507_performance_indexes.py
"""M5.07 - فهارس مركّبة لمسارات الاستعلام الساخنة (P1-1).

**المشكلة:** الاستعلامات المتكررة في التقارير وكشوف المخزون تفلتر بعمودين
أو ثلاثة ثم ترتّب بـ ``movement_date`` / ``entry_date``، والفهارس القائمة
أحادية أو بترتيب معاكس:

* ``ledger_entries``: ``idx_le_account_date(account_id, entry_date)`` ⇒
  ميزان المراجعة يفلتر بـ ``entry_date::date`` لكل الحسابات ⇒ مسح كامل.
* ``journal_entries``: ``idx_je_posted_date(is_posted, entry_date)`` ⇒
  الترتيب يبدأ بـ ``is_posted`` بينما نطاق التاريخ هو المُحدِّد.
* ``stock_movements``: ``idx_stock_movements_entity(entity_type, entity_id)``
  ثم فرز بـ ``movement_date`` ⇒ فرز خارجي لكل كشف حركة، ولا فهرس على
  ``location`` إطلاقاً (فلتر الموقع في ``/api/inventory/quantities``).

**الحل:** خمسة فهارس مركّبة **إضافية** (لا يُسقط أي فهرس قائم):

    ledger_entries   (entry_date, account_id)                  idx_le_date_account
    journal_entries  (entry_date, is_posted)                   idx_je_date_posted
    stock_movements  (entity_type, entity_id, movement_date)    idx_sm_entity_date
    stock_movements  (location, movement_date)                 idx_sm_location_date
    stock_movements  (reference_type, reference_id, movement_date)  idx_sm_reference_date

**آمنة تماماً:** ``IF NOT EXISTS`` + ``try/except`` ⇒ لا تُسقط الإقلاع ولا
تُتلف بيانات؛ الفهارس إضافية فقط.

نظير ORM: ``__table_args__`` في ``account_model.py`` (JournalEntryModel,
LedgerEntryModel) و``inventory_models.py`` (StockMovementModel).
"""

import logging

from sqlalchemy import text

logger = logging.getLogger(__name__)

# (اسم الفهرس, الجدول, أعمدة الفهرس)
_PERFORMANCE_INDEXES = (
    (
        "idx_le_date_account",
        "ledger_entries",
        "entry_date, account_id",
    ),
    (
        "idx_je_date_posted",
        "journal_entries",
        "entry_date, is_posted",
    ),
    (
        "idx_sm_entity_date",
        "stock_movements",
        "entity_type, entity_id, movement_date",
    ),
    (
        "idx_sm_location_date",
        "stock_movements",
        "location, movement_date",
    ),
    (
        "idx_sm_reference_date",
        "stock_movements",
        "reference_type, reference_id, movement_date",
    ),
)


def ensure_performance_indexes_schema(session) -> int:
    """إنشاء الفهارس المركّبة لمسارات الاستعلام الساخنة (تكراري وآمن).

    Returns:
        عدد الفهارس التي أُنشئت (أو كانت موجودة) بنجاح.
    """
    created = 0
    for name, table, columns in _PERFORMANCE_INDEXES:
        try:
            session.execute(text(
                f"CREATE INDEX IF NOT EXISTS {name} "
                f"ON {table} ({columns})"
            ))
            created += 1
        except Exception as exc:  # pragma: no cover - يعتمد على حالة القاعدة
            logger.warning(
                "[M5.07] تعذّر إنشاء الفهرس %s على %s: %s",
                name, table, exc,
            )
    return created
