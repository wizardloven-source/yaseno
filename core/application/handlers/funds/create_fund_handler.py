# core/application/handlers/funds/create_fund_handler.py
"""
Create Fund Handler - معالج إنشاء صندوق جديد
"""

import logging
from decimal import Decimal
from uuid import uuid4

from core.domain.funds.entities import Fund
from core.domain.funds.value_objects import FundCode, FundType, FundStatus
from core.domain.funds.exceptions import (
    DuplicateFundCodeError,
    InvalidFundTypeError,
    InvalidTransactionError,
)
from core.domain.accounting.interfaces import IUnitOfWork
from core.domain.accounting.exceptions import InvalidAccountError

from core.application.handlers.base_handler import BaseHandler
from core.application.security.authorization import UserContext, require_permission, Permission
from core.application.funds.commands import CreateFundCommand
from core.application.funds.dtos import FundDTO
from core.application.funds.converters import fund_to_dto

logger = logging.getLogger(__name__)


class CreateFundHandler(BaseHandler[CreateFundCommand, FundDTO]):
    """
    معالج إنشاء صندوق جديد
    
    مسؤولياته:
        1. التحقق من صحة نوع الصندوق
        2. التحقق من عدم وجود كود مكرر
        3. التحقق من صحة الحساب المرتبط (نوعه Asset)
        4. إنشاء كيان الصندوق
        5. ترحيل قيد محاسبي للرصيد الافتتاحي (P1-4)
        6. الحفظ عبر Repository
        7. إرجاع DTO للصندوق الجديد
    """
    
    def __init__(self, uow: IUnitOfWork, posting_engine=None):
        super().__init__(uow)
        # P1-4: محرّك الترحيل يُحقَن من الحاوية. عند غيابه (اختبارات قديمة)
        # يبقى السلوك كما كان بلا قيد محاسبي — لكن المسار الفعلي يمرّ به.
        self._posting_engine = posting_engine

    # =========================================================================
    # P1-4: قيد الرصيد الافتتاحي للصندوق
    # =========================================================================

    def _find_opening_offset_account(self):
        """حساب الطرف المقابل للرصيد الافتتاحي.

        نسخة محلية من منطق ``api_routers.settings._find_opening_offset_account``
        — لا نستورد الـ router هنا (طبقة المجال لا تعرف الـ API، واستيراده
        يجرّ bootstrap ويقلع قاعدة البيانات).
        """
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

    def _opening_entry_exists(self, reference: str) -> bool:
        """هل رُحّل قيد افتتاحي لهذا الصندوق مسبقاً؟

        الفحص عبر SQL مباشر: ``PostgresJournalEntryRepository._model_to_domain``
        لا يعيد transaction_type/reference ⇒ لا يُعتمد على الكيان المُعاد.
        """
        from sqlalchemy import text

        session = getattr(self._uow, "session", None)
        if session is None:
            return False
        found = session.execute(text(
            "SELECT id FROM journal_entries "
            "WHERE transaction_type = 'fund_opening' AND reference = :ref LIMIT 1"
        ), {"ref": reference}).scalar()
        return found is not None

    def _post_opening_balance_entry(self, fund, amount, created_by: str):
        """ترحيل قيد الرصيد الافتتاحي للصندوق داخل معاملة الـ UoW الحالية.

        Returns:
            JournalEntry: القيد المُرحَّل (أو None إن لم يكن هناك مبلغ موجب).

        Raises:
            InvalidAccountError: إن تعذّر تحديد حساب الطرف المقابل.
            InvalidTransactionError: إن فشل محرّك الترحيل.
        """
        if self._posting_engine is None:
            logger.warning(
                "Posting engine not injected: fund %s created WITHOUT an "
                "opening-balance journal entry",
                fund.code.value,
            )
            return None

        amount = Decimal(str(amount))
        if amount <= 0:
            return None

        reference = fund.code.value
        if self._opening_entry_exists(reference):
            # دفاع في العمق: الفهرس الفريد الجزئي ux_je_fund_opening يمنع
            # التكرار على مستوى قاعدة البيانات، وهذا الفحص يعطي رسالة واضحة.
            raise InvalidTransactionError(
                f"قيد افتتاحي مرتّح مسبقاً للصندوق {reference}"
            )

        offset_code = self._find_opening_offset_account()
        if not offset_code:
            raise InvalidAccountError(
                fund.account_code,
                "تعذّر تحديد حساب الطرف المقابل للرصيد الافتتاحي "
                "(حساب افتتاحي أو حساب من نوع equity)",
            )

        from core.domain.accounting.entities import JournalEntry, JournalLine
        from core.domain.shared.value_objects import AccountCode, Money

        currency = fund.currency
        amount_money = Money(amount, currency)
        zero = Money.zero(currency)

        entry = JournalEntry(
            description=f"رصيد افتتاحي للصندوق {reference} - {fund.name}",
            lines=[
                JournalLine(
                    account_code=AccountCode(fund.account_code),
                    debit=amount_money,
                    credit=zero,
                ),
                JournalLine(
                    account_code=AccountCode(offset_code),
                    debit=zero,
                    credit=amount_money,
                ),
            ],
            created_by=created_by,
            transaction_type="fund_opening",
            reference=reference,
        )

        # ربط المحرّك بمستودعات جلسة الـ UoW الحالية — وإلا كتب في جلسة أخرى
        # فلا يكون القيد والصندوق في معاملة واحدة (نمط transfer_funds_handler).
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
            self._rollback()
            raise InvalidTransactionError(detail)

        # ربط الحركة بالقيد حتى يمكن تتبّعها لاحقاً
        for tx in reversed(fund.get_transactions()):
            if tx.transaction_type.value == "opening_balance":
                if tx.metadata is None:
                    tx.metadata = {}
                tx.metadata["journal_entry_id"] = str(entry.id)
                break

        return entry
    
    @require_permission(Permission.CREATE_DRAFT)
    def handle(self, command: CreateFundCommand, user_context: UserContext = None) -> FundDTO:
        with self._uow:
            repo = self._uow.funds
            
            # 1. التحقق من صحة نوع الصندوق
            try:
                fund_type = FundType(command.fund_type)
            except ValueError:
                raise InvalidFundTypeError(command.fund_type)
            
            # 2. التحقق من عدم وجود كود مكرر
            existing = repo.get_by_code(FundCode(command.code))
            if existing:
                raise DuplicateFundCodeError(command.code)
            
            # 3. التحقق من صحة الحساب المرتبط
            account = self._uow.accounts.get_by_code(command.account_code)
            if not account:
                raise InvalidAccountError(command.account_code, "الحساب غير موجود")
            
            if account.account_type != 'asset':
                raise InvalidAccountError(
                    command.account_code,
                    f"الحساب المرتبط يجب أن يكون من نوع 'asset'، النوع الحالي: {account.account_type}"
                )
            
            # 4. تحديد من قام بالإنشاء
            created_by = user_context.user_id if user_context else command.created_by
            
            # 5. إنشاء الصندوق الجديد
            from core.domain.shared.value_objects import Money
            fund = Fund.create(
                code=command.code,
                name=command.name,
                account_code=command.account_code,
                fund_type=fund_type,
                currency=command.currency,
                created_by=created_by,
                daily_limit=command.daily_limit,
                monthly_limit=command.monthly_limit,
                min_balance_alert=command.min_balance_alert,
                max_balance_alert=command.max_balance_alert,
                opening_balance=(
                    Money(command.opening_balance, command.currency)
                    if command.opening_balance else None
                )
            )
            
            # 5.b قيد الرصيد الافتتاحي — قبل الحفظ حتى يبقى كل شيء في معاملة
            # واحدة: إما صندوق + قيد، أو لا شيء (تراجع كامل).
            if command.opening_balance:
                self._post_opening_balance_entry(
                    fund, command.opening_balance, created_by
                )

            # 6. حفظ في قاعدة البيانات
            repo.save(fund)
            self._commit()
            
            logger.info(f"Fund created: {fund.code.value} - {fund.name} by {created_by}")
            
            return fund_to_dto(fund)
