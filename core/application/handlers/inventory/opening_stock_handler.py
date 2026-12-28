# core/application/handlers/inventory/opening_stock_handler.py
"""P1-7 — الرصيد الافتتاحي للمخزون: حركة واردة **و** قيد محاسبي في معاملة واحدة.

**المشكلة:** كان بالإمكان كتابة كمية افتتاحية للمخزون بلا أي حركة ولا قيد
مقابل (``_create_product`` في ``api_routers/imports.py`` يضبط
``stock_quantity`` مباشرةً). النتيجة: مخزون في الميزان بلا طرف مقابل ⇒
ميزان مراجعة لا يتوازن، وتكلفة بضاعة بلا مصدر.

**الحل:** الرصيد الافتتاحي ليس رقماً يُكتب، بل **حركة مخزون واردة** من نوع
``adjustment_in`` بمرجع ``opening_balance`` + **قيد محاسبي** (مدين 1030
المخزون / دائن حساب افتتاحي) داخل معاملة الـ UoW نفسها: إمّا الاثنان أو
لا شيء.

**التفرد:** الفهرس الفريد الجزئي ``ux_sm_opening_balance`` على
``(reference_type, reference_id)`` حيث ``reference_type = 'opening_balance'``
يمنع تسجيل رصيدين افتتاحيين للصنف نفسه في المخزن نفسه (طلبَان متزامنان)،
مطابقةً لنمط ``ux_je_fund_opening`` (P1-4). التكرار ⇒ ``DuplicateOpeningStockError``
⇒ 409 في المسار.

**التاريخ:** ``opening_date`` (اختياري) هو تاريخ القيد المحاسبي؛ تاريخ الحركة
يبقى لحظة التسجيل (المستودع يضبط ``movement_date`` تلقائياً).
"""

import logging
from datetime import datetime, timezone
from decimal import Decimal

from core.domain.inventory.value_objects import (
    EntityId,
    StockMovementType,
    Money,
)
from core.domain.accounting.interfaces import IUnitOfWork

from core.application.handlers.base_handler import BaseHandler
from core.application.security.authorization import UserContext, require_permission, Permission
from core.application.inventory.commands import RecordOpeningStockCommand
from core.application.inventory.converters import movement_to_dto

logger = logging.getLogger(__name__)

#: نوع المرجع الذي يخصّ الأرصدة الافتتاحية للمخزون.
OPENING_REFERENCE_TYPE = "opening_balance"

#: سقف طول ``reference_id`` في ``stock_movements`` (String(100))
OPENING_REFERENCE_MAX_LEN = 100

#: حساب المخزون في دليل الحسابات النظامي
INVENTORY_ACCOUNT_CODE = "1030"


class OpeningStockError(Exception):
    """خطأ مجال مسار الرصيد الافتتاحي للمخزون."""


class InvalidOpeningStockError(OpeningStockError):
    """بيانات الرصيد الافتتاحي غير صالحة ⇒ 422."""


class OpeningStockConflictError(OpeningStockError):
    """تعارض حالة: فترة مقفلة أو قيد مُرحّل مسبقاً ⇒ 409."""


class DuplicateOpeningStockError(OpeningStockConflictError):
    """رصيد افتتاحي مسجّل مسبقاً للصنف نفسه ⇒ 409."""


#: مؤشرات تعارض الحالة في رسائل محرّك الترحيل (تُترجَم إلى 409).
_CONFLICT_MARKERS = (
    "already posted",
    "closed",
    "fiscal",
    "period",
    "duplicate",
    "unique",
)


def _is_conflict(message: str) -> bool:
    """هل رسالة فشل الترحيل تعارض حالة (409) أم بيانات غير صالحة (422)؟"""
    lowered = (message or "").lower()
    return any(marker in lowered for marker in _CONFLICT_MARKERS)


def opening_reference_id(entity_type: str, entity_id: str, location: str = None) -> str:
    """مفتاح التفرّد للرصيد الافتتاحي: ``opening:{type}:{id}:{location|-}``.

    المخزن جزء من المفتاح لأن الصنف قد يُفتتح برصيد في أكثر من مخزن.
    """
    return f"opening:{entity_type}:{entity_id}:{location or '-'}"


class RecordOpeningStockHandler(BaseHandler[RecordOpeningStockCommand, dict]):
    """معالج تسجيل رصيد افتتاحي للمخزون (حركة + قيد)."""

    def __init__(self, uow: IUnitOfWork, stock_service, posting_engine=None):
        super().__init__(uow)
        self._uow = uow
        self._stock_service = stock_service
        self._posting_engine = posting_engine

    # =========================================================================
    # التحقق
    # =========================================================================

    def _validate(self, command: RecordOpeningStockCommand, currency: str):
        """التحقق من صحة الأرقام قبل إنشاء أي شيء ⇒ ``(quantity, unit_cost)``."""
        if not command.entity_type or not command.entity_id:
            raise InvalidOpeningStockError("نوع ورقم الصنف إلزاميان للرصيد الافتتاحي")

        quantity = Decimal(str(command.quantity))
        unit_cost = Decimal(str(command.unit_cost))
        if quantity <= 0:
            raise InvalidOpeningStockError("كمية الرصيد الافتتاحي يجب أن تكون أكبر من صفر")
        if unit_cost <= 0:
            raise InvalidOpeningStockError("تكلفة وحدة الرصيد الافتتاحي يجب أن تكون أكبر من صفر")

        if not currency or len(currency.strip()) != 3:
            raise InvalidOpeningStockError("عملة الرصيد الافتتاحي يجب أن تكون رمزاً ثلاثياً")

        return quantity, unit_cost

    def _opening_movement_exists(self, reference_id: str) -> bool:
        """هل سُجّل رصيد افتتاحي بهذا المرجع مسبقاً؟ (دفاع في العمق)."""
        from sqlalchemy import text

        session = getattr(self._uow, "session", None)
        if session is None:
            return False
        found = session.execute(text(
            "SELECT id FROM stock_movements "
            "WHERE reference_type = :rtype AND reference_id = :rid LIMIT 1"
        ), {"rtype": OPENING_REFERENCE_TYPE, "rid": reference_id}).scalar()
        return found is not None

    def _find_opening_offset_account(self):
        """حساب الطرف المقابل: حساب افتتاحي، وإلا أول حساب من نوع equity."""
        from sqlalchemy import text

        session = getattr(self._uow, "session", None)
        if session is None:
            return None
        row = session.execute(text(
            "SELECT code FROM accounts "
            "WHERE lower(name) LIKE '%opening%' OR name LIKE '%افتتاح%' "
            "OR name LIKE '%الافتتاحي%' ORDER BY code LIMIT 1"
        )).scalar()
        if row:
            return str(row)
        row = session.execute(text(
            "SELECT code FROM accounts WHERE account_type = 'equity' "
            "AND is_active = TRUE ORDER BY code LIMIT 1"
        )).scalar()
        if row:
            return str(row)
        return None

    # =========================================================================
    # القيد
    # =========================================================================

    def _post_opening_entry(self, command, reference_id: str, quantity: Decimal,
                            unit_cost: Decimal, currency: str, created_by: str):
        """ترحيل قيد الرصيد الافتتاحي داخل معاملة الـ UoW الحالية."""
        if self._posting_engine is None:
            logger.warning(
                "Posting engine not injected: opening stock %s recorded "
                "WITHOUT a journal entry", reference_id
            )
            return None

        offset_code = self._find_opening_offset_account()
        if not offset_code:
            self._rollback()
            raise InvalidOpeningStockError(
                "تعذّر تحديد حساب الطرف المقابل للرصيد الافتتاحي "
                "(حساب افتتاحي أو حساب من نوع equity)"
            )

        from core.domain.accounting.entities import JournalEntry, JournalLine
        from core.domain.shared.value_objects import AccountCode

        total = quantity * unit_cost
        amount = Money(total, currency)
        zero = Money.zero(currency)

        # تاريخ الحركة/القيد: تاريخ الافتتاح المطلوب إن مُرّر، وإلا اللحظة الحالية.
        when = datetime.now(timezone.utc)
        opening_date = getattr(command, "opening_date", None)
        if opening_date is not None:
            when = datetime(
                opening_date.year, opening_date.month, opening_date.day,
                tzinfo=timezone.utc,
            )

        entry = JournalEntry(
            description=(
                f"رصيد افتتاحي للمخزون {command.entity_type}:{command.entity_id} "
                f"- {quantity} × {unit_cost}"
            ),
            date=when,
            lines=[
                JournalLine(
                    account_code=AccountCode(INVENTORY_ACCOUNT_CODE),
                    debit=amount,
                    credit=zero,
                ),
                JournalLine(
                    account_code=AccountCode(offset_code),
                    debit=zero,
                    credit=amount,
                ),
            ],
            created_by=created_by,
            transaction_type="inventory_opening",
            reference=reference_id,
        )

        # ربط المحرّك بمستودعات جلسة الـ UoW الحالية — وإلا كتب في جلسة أخرى
        # فلا تكون الحركة والقيد في معاملة واحدة (نمط create_fund_handler).
        engine = self._posting_engine
        engine._journal_repo = self._uow.journal_entries
        engine._ledger_repo = self._uow.ledger
        engine._period_repo = self._uow.periods
        engine._account_repo = self._uow.accounts
        engine._uow = self._uow

        result = engine.post(entry, created_by, commit=False)
        if not result or not result.success:
            message = getattr(result, "message", "") or "فشل ترحيل قيد الرصيد الافتتاحي"
            errors = getattr(result, "errors", None) or []
            detail = message if not errors else f"{message}: {', '.join(str(e) for e in errors)}"
            logger.warning("Opening stock entry rejected: %s", detail)
            self._rollback()
            if _is_conflict(detail):
                raise OpeningStockConflictError(detail)
            raise InvalidOpeningStockError(detail)

        return entry

    # =========================================================================
    # التنفيذ
    # =========================================================================

    @require_permission(Permission.MODIFY_DRAFT)
    def handle(self, command: RecordOpeningStockCommand, user_context: UserContext = None) -> dict:
        created_by = user_context.user_id if user_context else command.created_by

        with self._uow:
            # rebind the singleton service repo to the current UoW session
            self._stock_service._repo = self._uow.stock_movements

            currency = (command.currency or "").strip().upper()
            quantity, unit_cost = self._validate(command, currency)

            reference_id = opening_reference_id(
                command.entity_type, command.entity_id, command.location
            )
            if len(reference_id) > OPENING_REFERENCE_MAX_LEN:
                raise InvalidOpeningStockError(
                    f"مفتاح الرصيد الافتتاحي يتجاوز {OPENING_REFERENCE_MAX_LEN} حرفاً"
                )

            if self._opening_movement_exists(reference_id):
                raise DuplicateOpeningStockError(
                    f"رصيد افتتاحي مسجّل مسبقاً للمرجع {reference_id}"
                )

            # 1) الحركة الواردة (FIFO يحتسبها تلقائياً كـ adjustment_in)
            movement = self._stock_service.create_inbound_movement(
                entity=EntityId(command.entity_type, command.entity_id),
                quantity=quantity,
                unit_cost=Money(unit_cost, currency),
                movement_type=StockMovementType.ADJUSTMENT_IN,
                reference_type=OPENING_REFERENCE_TYPE,
                reference_id=reference_id,
                location=command.location,
                notes=command.notes or "رصيد افتتاحي للمخزون",
                created_by=created_by,
            )

            # 2) القيد المحاسبي — في المعاملة نفسها
            entry = self._post_opening_entry(
                command, reference_id, quantity, unit_cost, currency, created_by
            )

            self._commit()

            logger.info(
                "Opening stock recorded: %s %s: %s × %s %s",
                reference_id, command.entity_type, command.entity_id,
                quantity, currency,
            )
            return {
                "movement": movement_to_dto(movement),
                "journal_entry_id": str(entry.id) if entry is not None else None,
                "reference_id": reference_id,
            }
