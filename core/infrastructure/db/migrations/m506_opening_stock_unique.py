# core/infrastructure/db/migrations/m506_opening_stock_unique.py
"""M5.06 - رصيد افتتاحي واحد فقط لكل صنف ومخزن (P1-7).

**المشكلة:** تسجيل الرصيد الافتتاحي للمخزون يُنشئ حركة واردة
(``adjustment_in``) بمرجع ``opening_balance`` وقيداً محاسبياً بمقدار
``الكمية × التكلفة``. الفحص داخل المعاملة لا يمنع طلبين متزامنين من
تمريره معاً ⇒ **حركتان افتتاحيتان للصنف نفسه في المخزن نفسه** ⇒ رصيد
مخزون مضاعف وتكلفة بضاعة مفتوحة مضاعفة لا تُكتشف إلا بالجرد.

**الحل:** فهرس فريد جزئي على ``(reference_type, reference_id)`` يخصّ
``opening_balance`` وحده:

    CREATE UNIQUE INDEX ... ON stock_movements (reference_type, reference_id)
        WHERE reference_type = 'opening_balance'

جزئي لأن بقية المراجع (فاتورة، أمر شراء، تحويل…) تتكرّر بلا حد. الفحص
المتزامن الثاني يفشل بـ ``UniqueViolation`` ⇒ يُترجَم في المسار إلى 409
بلا حركة مضاعفة.

**لا تُتلف أي بيانات:** إن وُجد تكرار تاريخي نكتفي بتحذير ونتخطّى إنشاء
الفهرس بدل إسقاط الإقلاع.

نظير ORM: ``StockMovementModel.__table_args__`` في ``inventory_models.py``.
"""

import logging

from sqlalchemy import text

logger = logging.getLogger(__name__)


def ensure_opening_stock_unique_schema(session) -> None:
    """إنشاء الفهرس الفريد الجزئي لرصيد افتتاح المخزون (تكراري وآمن)."""
    duplicates = session.execute(text(
        "SELECT count(*) FROM ("
        "  SELECT reference_id FROM stock_movements "
        "  WHERE reference_type = 'opening_balance' "
        "  GROUP BY reference_id HAVING count(*) > 1"
        ") AS dup"
    )).scalar() or 0

    if duplicates > 0:
        logger.warning(
            "[M5.06] تخطّي الفهرس الفريد ux_sm_opening_balance: "
            "توجد %s أرصدة افتتاحية مكرّرة مسبقاً",
            duplicates,
        )
        return

    try:
        session.execute(text(
            "CREATE UNIQUE INDEX IF NOT EXISTS ux_sm_opening_balance "
            "ON stock_movements (reference_type, reference_id) "
            "WHERE reference_type = 'opening_balance'"
        ))
    except Exception as exc:
        logger.warning(
            "[M5.06] تعذّر إنشاء الفهرس الفريد ux_sm_opening_balance: %s", exc
        )
