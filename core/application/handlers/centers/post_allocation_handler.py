# core/application/handlers/centers/post_allocation_handler.py
"""
Post Allocation Handler - معالج ترحيل توزيع مصروفات
"""

import logging

from core.domain.centers.services import CenterService
from core.domain.accounting.interfaces import IUnitOfWork

from core.application.handlers.base_handler import BaseHandler
from core.application.security.authorization import UserContext, require_permission, Permission
from core.application.centers.commands import PostAllocationCommand
from core.application.centers.dtos import AllocationDTO
from core.application.centers.converters import allocation_to_dto

logger = logging.getLogger(__name__)

# حساب الوساطة الذي يُقيَّد دائناً عند توزيع مصروفات مركز على مراكز أخرى.
# وجوده يمنع تكرار نفس الحساب على طرفي القيد (مدين = دائن) فيُفقد أثر التوزيع.
ALLOCATION_CLEARING_ACCOUNT = "5190"  # حساب وساطة توزيعات مراكز التكلفة

# الحساب الافتراضي للمركز الذي لم يُربط بعد بحساب أستاذ خاص به.
DEFAULT_CENTER_ACCOUNT = "5060"  # حساب المصروفات الإدارية


class PostAllocationHandler(BaseHandler[PostAllocationCommand, AllocationDTO]):
    """
    معالج ترحيل توزيع مصروفات
    
    يقوم بترحيل التوزيع وإنشاء القيد المحاسبي المرتبط به.
    """
    def __init__(self, uow: IUnitOfWork, posting_engine=None):
        super().__init__(uow)
        # محرك الترحيل لازم: بدونه يُحفظ القيد كمسودة فلا أثر محاسبي
        # للتوزيع رغم أن التوزيع يُعلَّم «مُرحَّلاً».
        self._posting_engine = posting_engine
    
    @property
    def _service(self):
        return CenterService(
            center_repo=self._uow.centers,
            allocation_repo=self._uow.center_allocations,
            rule_repo=self._uow.center_allocation_rules
        )

    @require_permission(Permission.POST_ENTRY)
    def handle(self, command: PostAllocationCommand, 
user_context: UserContext) -> AllocationDTO:
        """
        تنفيذ ترحيل التوزيع
        
        Args:
            command: أمر ترحيل التوزيع
            user_context: سياق المستخدم
        
        Returns:
            AllocationDTO: بيانات التوزيع بعد الترحيل
        """
        logger.info(f"Posting allocation: {command.allocation_id}")

        with self._uow:
            # الحصول على التوزيع
            allocation_repo = self._uow.center_allocations
            allocation = allocation_repo.get_by_id(command.allocation_id)

            if not allocation:
                raise ValueError(f"Allocation not found: {command.allocation_id}")

            if allocation.is_posted:
                raise ValueError(f"Allocation already posted: {command.allocation_id}")

            # التحقق من التوازن
            if not allocation.is_balanced:
                raise ValueError(
                    f"Allocation is not balanced: "
                    f"total={allocation.total_amount}, allocated={allocation.total_allocated}"
                )

            if self._posting_engine is None:
                raise ValueError("محرك الترحيل المحاسبي غير مهيأ — لا يمكن ترحيل التوزيع")

            # إنشاء القيد المحاسبي
            journal_entry_id = self._create_journal_entry(allocation, user_context)

            # ترحيل التوزيع
            allocation = self._service.post_allocation(
                allocation_id=command.allocation_id,
                posted_by=user_context.user_id,
                journal_entry_id=journal_entry_id
            )

            self._commit()

        logger.info(f"Allocation posted: {allocation.id} (Journal: {journal_entry_id})")

        return allocation_to_dto(allocation)

    def _create_journal_entry(self, allocation, user_context: UserContext) -> str:
        """
        إنشاء القيد المحاسبي للتوزيع
        
        يتم إنشاء قيد محاسبي بنظام القيد المزدوج:
        - مدين: حساب كل مركز مستهدف
        - دائن: حساب المصدر
        """
        from core.domain.accounting.entities import JournalEntry, JournalLine
        from core.domain.shared.value_objects import AccountCode, Money
        from core.domain.accounting.value_objects import JournalEntryId
        from decimal import Decimal
        from datetime import datetime, timezone

        # إنشاء أسطر القيد
        lines = []

        # أسطر المدين (المراكز المستهدفة)
        for center_code, amount in allocation.allocations.items():
            if amount > 0:
                debit_account = self._resolve_center_account(center_code, side="debit")
                credit_side = self._resolve_center_account(
                    allocation.source_center_code, side="credit"
                )
                if debit_account == credit_side:
                    raise ValueError(
                        f"لا يمكن ترحيل التوزيع {allocation.id}: "
                        f"حساب المركز {center_code} ({debit_account}) يساوي حساب المصدر — "
                        f"القيد سيكون بلا أثر محاسبي"
                    )
                lines.append(JournalLine(
                    account_code=AccountCode(debit_account),
                    debit=Money(amount, "USD"),
                    credit=Money(Decimal('0'), "USD")
                ))

        # سطر الدائن (المركز المصدر)
        source_account = self._resolve_center_account(
            allocation.source_center_code, side="credit"
        )
        lines.append(JournalLine(
            account_code=AccountCode(source_account),
            debit=Money(Decimal('0'), "USD"),
            credit=Money(allocation.total_amount, "USD")
        ))

        # التحقق من التوازن قبل الحفظ (لا تكفي فحوص الكيان وحدها)
        total_debit = sum(line.debit.amount for line in lines)
        total_credit = sum(line.credit.amount for line in lines)
        if total_debit != total_credit:
            raise ValueError(
                f"لا يمكن ترحيل التوزيع {allocation.id}: "
                f"غير متوازن (مدين={total_debit} دائن={total_credit})"
            )

        # إنشاء القيد
        entry = JournalEntry(
            date=datetime.now(timezone.utc),
            description=f"توزيع مصروفات من {allocation.source_center_code} - {allocation.description or ''}",
            lines=lines
        )

        if not lines:
            raise ValueError(
                f"لا يمكن ترحيل التوزيع {allocation.id}: لا أسطر قيد"
            )

        # حفظ القيد
        self._uow.journal_entries.save(entry)
        self._uow.flush()

        # ترحيل القيد فعلياً — الحفظ وحده يُبقي القيد مسودة
        post_result = self._posting_engine.post(
            entry, str(getattr(user_context, 'user_id', 'system') or 'system'), commit=False
        )
        if not getattr(post_result, 'success', False):
            raise ValueError(
                f"فشل ترحيل قيد التوزيع {allocation.id}: "
                f"{getattr(post_result, 'message', '')}"
            )

        return str(entry.id)

    def _resolve_center_account(self, center_code: str, *, side: str = "debit") -> str:
        """
        تحديد حساب الأستاذ الذي يخدم طرفاً واحداً من القيد.

        المدين: حساب المركز المستهدف (يُقرأ من ربط المركز إن وُجد، وإلا الافتراضي).
        الدائن: حساب الوساطة الموحد — لا يُستخدم حساب المركز دائناً حتى لا يظهر
        نفس الحساب على الطرفين فيُلغى أثر التوزيع.
        """
        from core.domain.centers.value_objects import CenterCode

        if side == "credit":
            return ALLOCATION_CLEARING_ACCOUNT

        center = None
        centers_repo = getattr(self._uow, "centers", None)
        if centers_repo is not None:
            center = centers_repo.get_by_code(CenterCode(center_code))
        if center is None:
            raise ValueError(
                f"Center not found for allocation: {center_code}"
            )

        linked_account = None
        metadata = getattr(center, "center_metadata", None)
        if isinstance(metadata, dict):
            linked_account = metadata.get("account_code")
        if not linked_account:
            linked_account = getattr(center, "account_code", None)
        if not linked_account:
            linked_account = DEFAULT_CENTER_ACCOUNT
        return str(linked_account)
