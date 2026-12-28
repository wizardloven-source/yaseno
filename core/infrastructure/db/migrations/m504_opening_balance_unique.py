# core/infrastructure/db/migrations/m504_opening_balance_unique.py
"""M5.04 - قيد أرصدة افتتاحية واحد فقط على مستوى قاعدة البيانات (P0-3).

**المشكلة التي يحلّها هذا الترحيل:**

``POST /api/opening-balances`` يفحص وجود قيد سابق **داخل المعاملة** ثم يُدرج
قيداً جديداً. الفحص وحده لا يكفي: طلبان متزامنان يمرّان معاً من الفحص (كلاهما
لا يرى الآخر قبل الـ commit) فيُدرجان قيدَي أرصدة افتتاحية ⇒ **رصيد افتتاحي
مضاعف** في دفتر الأستاذ، وهو خطأ محاسبي لا يُكتشف إلا بالجرد.

**الحل:** فهرس فريد **جزئي** على ``journal_entries.transaction_type`` يخصّ
``opening_balance`` وحده:

    CREATE UNIQUE INDEX ... ON journal_entries (transaction_type)
        WHERE transaction_type = 'opening_balance'

- جزئي: لأن بقية الأنواع (فاتورة، سند، قيد يدوي…) تتكرّر بلا حد.
- الفحص المتزامن الثاني يفشل بـ ``UniqueViolation`` ⇒ يُترجَم في المسار إلى
  ``409 Conflict`` بلا رصيد مضاعف (المعاملة كلها تتراجع).

**لا تُتلف أي بيانات:** الفهرس يُنشأ فقط إن لم يكن موجوداً، وإن كانت قاعدة
قديمة تحمل تكراراً بالفعل (بيانات تاريخية) نكتفي بتحذير في السجل ونتخطّى
إنشاء الفهرس بدل إسقاط الإقلاع — الفهرس قيد جديد لا يجوز أن يمنع التشغيل.

نظير ORM: ``JournalEntryModel.__table_args__`` في ``account_model.py``
(يُنشئه ``create_all`` للتثبيتات الجديدة) — والهجرة ضرورية لأن
``create_all(checkfirst=True)`` لا يضيف فهارس لجدول قائم.
"""

import logging

from sqlalchemy import text

logger = logging.getLogger(__name__)


def ensure_opening_balance_unique_schema(session) -> None:
    """إنشاء الفهرس الفريد الجزئي لقيد الأرصدة الافتتاحية (تكراري وآمن)."""
    duplicates = session.execute(text(
        "SELECT count(*) FROM journal_entries "
        "WHERE transaction_type = 'opening_balance'"
    )).scalar() or 0

    if duplicates > 1:
        # بيانات تاريخية مكرّرة: الفهرس سيفشل بالبناء، فلا نُسقط الإقلاع.
        logger.warning(
            "[M5.04] تخطّي الفهرس الفريد ux_je_opening_balance: "
            "توجد %s قيود أرصدة افتتاحية مكرّرة مسبقاً",
            duplicates,
        )
        return

    try:
        # AUTOCOMMIT: إنشاء INDEX CONCURRENTLY غير ضروري هنا (الجدول صغير
        # والفهرس جزئي)، لكن الفصل في معاملة مستقلة يمنع إجهاض بقية الترحيلات.
        session.execute(text(
            "CREATE UNIQUE INDEX IF NOT EXISTS ux_je_opening_balance "
            "ON journal_entries (transaction_type) "
            "WHERE transaction_type = 'opening_balance'"
        ))
    except Exception as exc:
        logger.warning(
            "[M5.04] تعذّر إنشاء الفهرس الفريد ux_je_opening_balance: %s", exc
        )
