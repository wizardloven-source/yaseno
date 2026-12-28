# core/infrastructure/db/migrations/m505_fund_opening_unique.py
"""M5.05 - قيد افتتاحي واحد فقط لكل صندوق (P1-4).

**المشكلة:** إنشاء صندوق برصيد افتتاحي يُرحّل قيداً محاسبياً بمقدار الرصيد
(مدين حساب الصندوق / دائن حساب الطرف المقابل). الفحص داخل المعاملة لا يمنع
طلبين متزامنين من تمريره معاً ⇒ **قيدان افتتاحيان للصندوق نفسه** ⇒ رصيد
مضاعف في دفتر الأستاذ لا يُكتشف إلا بالجرد.

**الحل:** فهرس فريد جزئي على ``(transaction_type, reference)`` يخصّ
``fund_opening`` وحده، والمرجع هو كود الصندوق:

    CREATE UNIQUE INDEX ... ON journal_entries (transaction_type, reference)
        WHERE transaction_type = 'fund_opening'

جزئي لأن بقية الأنواع تتكرّر بلا حد. الفحص المتزامن الثاني يفشل بـ
``UniqueViolation`` ⇒ يُترجَم في المسار إلى خطأ 4xx بلا قيد مضاعف.

**لا تُتلف أي بيانات:** إن وُجد تكرار تاريخي نكتفي بتحذير ونتخطّى إنشاء
الفهرس بدل إسقاط الإقلاع.

نظير ORM: ``JournalEntryModel.__table_args__`` في ``account_model.py``.
"""

import logging

from sqlalchemy import text

logger = logging.getLogger(__name__)


def ensure_fund_opening_unique_schema(session) -> None:
    """إنشاء الفهرس الفريد الجزئي لقيد افتتاح الصناديق (تكراري وآمن)."""
    duplicates = session.execute(text(
        "SELECT count(*) FROM ("
        "  SELECT reference FROM journal_entries "
        "  WHERE transaction_type = 'fund_opening' "
        "  GROUP BY reference HAVING count(*) > 1"
        ") AS dup"
    )).scalar() or 0

    if duplicates > 0:
        logger.warning(
            "[M5.05] تخطّي الفهرس الفريد ux_je_fund_opening: "
            "توجد %s مراجع قيود افتتاح صناديق مكرّرة مسبقاً",
            duplicates,
        )
        return

    try:
        session.execute(text(
            "CREATE UNIQUE INDEX IF NOT EXISTS ux_je_fund_opening "
            "ON journal_entries (transaction_type, reference) "
            "WHERE transaction_type = 'fund_opening'"
        ))
    except Exception as exc:
        logger.warning(
            "[M5.05] تعذّر إنشاء الفهرس الفريد ux_je_fund_opening: %s", exc
        )
