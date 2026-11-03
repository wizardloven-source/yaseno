"""
مستودع إرجاع المشتريات - PostgreSQL Implementation
يعمل كطبقة وصول للبيانات لإرجاعات المشتريات

ملاحظة معمارية: النظام بالكامل متزامن (Sync SQLAlchemy Session) عبر
PostgresUnitOfWork. تمت مواءمة هذا المستودع مع الواجهة IPurchaseReturnRepository
(متزامنة) بدلاً من AsyncSession.
"""
from datetime import date, datetime
from decimal import Decimal
from typing import List, Optional

from sqlalchemy import select, func, desc
from sqlalchemy.orm import Session, selectinload

from core.domain.purchasing.entities import PurchaseReturn, PurchaseReturnItem
from core.domain.purchasing.value_objects import (
    PurchaseReturnId, PurchaseReturnNumber, PurchaseReturnStatus,
)
from core.domain.purchasing.interfaces import IPurchaseReturnRepository
from core.domain.shared.value_objects import Money
from core.infrastructure.db.models.purchase_return_model import (
    PurchaseReturnModel, PurchaseReturnItemModel, ReturnCondition,
)


class PostgresPurchaseReturnRepository(IPurchaseReturnRepository):
    """تنفيذ مستودع إرجاع المشتريات باستخدام PostgreSQL"""

    def __init__(self, session: Session):
        self.session = session

    # =========================================================================
    # التحويل من المجال إلى النموذج
    # =========================================================================

    def _apply_to_model(self, model: PurchaseReturnModel, purchase_return: PurchaseReturn) -> None:
        """تحديث حقول النموذج من كيان المجال"""
        model.return_number = str(purchase_return.number) if purchase_return.number else None
        model.supplier_code = purchase_return.supplier_id or ""
        model.supplier_name = purchase_return.supplier_name or ""
        model.original_po_number = purchase_return.purchase_order_number
        model.original_invoice_id = (
            str(purchase_return.purchase_order_id)
            if purchase_return.purchase_order_id else None
        )
        model.return_date = (
            purchase_return.date.date()
            if isinstance(purchase_return.date, datetime) else purchase_return.date
        )
        model.status = purchase_return.status.value
        model.subtotal = purchase_return.subtotal.amount
        model.discount_amount = purchase_return.total_discount.amount
        model.discount_percent = Decimal('0')
        model.tax_amount = purchase_return.total_tax.amount
        model.tax_rate = Decimal('0')
        model.total_amount = purchase_return.total_amount.amount
        model.currency = purchase_return.currency
        model.notes = purchase_return.notes
        model.shipping_method = purchase_return.shipping_method
        model.tracking_number = purchase_return.tracking_number
        model.debit_note_id = (
            str(purchase_return.debit_note_id) if purchase_return.debit_note_id else None
        )
        model.created_by = purchase_return.created_by or "system"
        model.version = purchase_return.version

    def _rebuild_items(self, model: PurchaseReturnModel, purchase_return: PurchaseReturn) -> None:
        """إعادة بناء أصناف الإرجاع"""
        model.items.clear()
        for item in purchase_return.lines:
            condition = item.condition
            if not isinstance(condition, ReturnCondition):
                condition = ReturnCondition(condition or "good")
            model.items.append(PurchaseReturnItemModel(
                product_code=item.product_code,
                product_name=item.product_name,
                quantity=item.quantity,
                unit="",
                unit_price=item.unit_price.amount,
                reason=item.reason,
                condition=condition,
                batch_number=item.batch_number,
                serial_number=(item.serial_numbers[0] if item.serial_numbers else None),
                expiry_date=None,
                discount_percent=item.discount_percent,
                discount_amount=item.discount_amount.amount,
                tax_rate=item.tax_rate,
                tax_amount=item.tax_amount.amount,
                subtotal=item.subtotal.amount,
                total_with_tax=item.total_with_tax.amount,
            ))

    # =========================================================================
    # عمليات واجهة IPurchaseReturnRepository
    # =========================================================================

    def save(self, return_obj: PurchaseReturn) -> None:
        """حفظ إرجاع مشتريات (جديد أو محدث)"""
        if return_obj.number is None:
            return_obj.number = self.get_next_number()

        existing = self.session.execute(
            select(PurchaseReturnModel)
            .options(selectinload(PurchaseReturnModel.items))
            .where(PurchaseReturnModel.id == str(return_obj.id.value))
        ).scalar_one_or_none()

        if existing is None:
            model = PurchaseReturnModel(id=str(return_obj.id.value))
            self._apply_to_model(model, return_obj)
            self._rebuild_items(model, return_obj)
            self.session.add(model)
        else:
            self._apply_to_model(existing, return_obj)
            self._rebuild_items(existing, return_obj)
            existing.updated_at = datetime.utcnow()

        self.session.flush()

    def get_by_id(self, return_id: PurchaseReturnId) -> Optional[PurchaseReturn]:
        """الحصول على إرجاع مشتريات بالمعرف"""
        model = self.session.execute(
            select(PurchaseReturnModel)
            .options(selectinload(PurchaseReturnModel.items))
            .where(PurchaseReturnModel.id == str(return_id.value))
        ).scalar_one_or_none()
        return self._model_to_entity(model) if model else None

    def get_by_number(self, number: PurchaseReturnNumber) -> Optional[PurchaseReturn]:
        """الحصول على إرجاع مشتريات بالرقم"""
        model = self.session.execute(
            select(PurchaseReturnModel)
            .options(selectinload(PurchaseReturnModel.items))
            .where(PurchaseReturnModel.return_number == str(number))
        ).scalar_one_or_none()
        return self._model_to_entity(model) if model else None

    def list_by_supplier(self, supplier_id: str, limit: int = 100) -> List[PurchaseReturn]:
        """قائمة الإرجاعات حسب المورد"""
        models = self.session.execute(
            select(PurchaseReturnModel)
            .options(selectinload(PurchaseReturnModel.items))
            .where(PurchaseReturnModel.supplier_code == supplier_id)
            .order_by(desc(PurchaseReturnModel.return_date))
            .limit(limit)
        ).scalars().all()
        return [self._model_to_entity(m) for m in models]

    def list_by_purchase_order(self, purchase_order_id: str, limit: int = 100) -> List[PurchaseReturn]:
        """قائمة الإرجاعات حسب أمر الشراء"""
        models = self.session.execute(
            select(PurchaseReturnModel)
            .options(selectinload(PurchaseReturnModel.items))
            .where(PurchaseReturnModel.original_invoice_id == purchase_order_id)
            .order_by(desc(PurchaseReturnModel.return_date))
            .limit(limit)
        ).scalars().all()
        return [self._model_to_entity(m) for m in models]

    def list_by_status(self, status: PurchaseReturnStatus, limit: int = 100, offset: int = 0) -> List[PurchaseReturn]:
        """قائمة الإرجاعات حسب الحالة"""
        status_value = status.value if isinstance(status, PurchaseReturnStatus) else str(status)
        models = self.session.execute(
            select(PurchaseReturnModel)
            .options(selectinload(PurchaseReturnModel.items))
            .where(PurchaseReturnModel.status == status_value)
            .order_by(desc(PurchaseReturnModel.return_date))
            .limit(limit)
            .offset(offset)
        ).scalars().all()
        return [self._model_to_entity(m) for m in models]

    def list_all(self, limit: int = 100, offset: int = 0) -> List[PurchaseReturn]:
        """قائمة جميع الإرجاعات"""
        models = self.session.execute(
            select(PurchaseReturnModel)
            .options(selectinload(PurchaseReturnModel.items))
            .order_by(desc(PurchaseReturnModel.return_date))
            .limit(limit)
            .offset(offset)
        ).scalars().all()
        return [self._model_to_entity(m) for m in models]

    def get_next_number(self) -> PurchaseReturnNumber:
        """الحصول على رقم الإرجاع التالي"""
        prefix = "PR"
        current_year = date.today().year
        last_number = self.session.execute(
            select(func.max(PurchaseReturnModel.return_number))
            .where(PurchaseReturnModel.return_number.like(f"{prefix}-{current_year}-%"))
        ).scalar_one_or_none()

        next_seq = 1
        if last_number:
            parts = last_number.split("-")
            if len(parts) == 3:
                try:
                    next_seq = int(parts[2]) + 1
                except ValueError:
                    next_seq = 1
        return PurchaseReturnNumber(f"{prefix}-{current_year}-{next_seq:05d}")

    def delete_draft(self, return_id: PurchaseReturnId) -> bool:
        """حذف إرجاع في حالة المسودة"""
        model = self.session.execute(
            select(PurchaseReturnModel)
            .where(PurchaseReturnModel.id == str(return_id.value))
        ).scalar_one_or_none()

        if model is None or model.status != PurchaseReturnStatus.DRAFT.value:
            return False

        self.session.delete(model)
        self.session.flush()
        return True

    # =========================================================================
    # عمليات إضافية (توافق خلفي مع الراوتر الحالي)
    # =========================================================================

    def get_by_status(self, status: PurchaseReturnStatus) -> List[PurchaseReturn]:
        return self.list_by_status(status)

    def get_by_supplier(self, supplier_code: str) -> List[PurchaseReturn]:
        return self.list_by_supplier(supplier_code)

    def exists_by_number(self, return_number: PurchaseReturnNumber) -> bool:
        found = self.session.execute(
            select(PurchaseReturnModel.id)
            .where(PurchaseReturnModel.return_number == str(return_number))
        ).scalar_one_or_none()
        return found is not None

    def get_next_return_number(self, prefix: str = "PR") -> PurchaseReturnNumber:
        return self.get_next_number()

    # =========================================================================
    # التحويل من النموذج إلى المجال
    # =========================================================================

    def _model_to_entity(self, model: PurchaseReturnModel) -> PurchaseReturn:
        """تحويل نموذج قاعدة البيانات إلى كيان مجال"""
        items = []
        for item_model in model.items:
            items.append(PurchaseReturnItem(
                product_code=item_model.product_code,
                product_name=item_model.product_name,
                quantity=Decimal(str(item_model.quantity)),
                unit_price=Money(Decimal(str(item_model.unit_price)), model.currency),
                reason=item_model.reason or "",
                condition=(
                    item_model.condition.value
                    if hasattr(item_model.condition, "value")
                    else (item_model.condition or "good")
                ),
                batch_number=item_model.batch_number,
                serial_numbers=[item_model.serial_number] if item_model.serial_number else [],
                discount_percent=Decimal(str(item_model.discount_percent or 0)),
                discount_amount=Money(Decimal(str(item_model.discount_amount or 0)), model.currency),
                tax_rate=Decimal(str(item_model.tax_rate or 0)),
                tax_amount=Money(Decimal(str(item_model.tax_amount or 0)), model.currency),
            ))

        return PurchaseReturn(
            id=PurchaseReturnId.from_string(model.id),
            number=PurchaseReturnNumber(model.return_number),
            date=(
                datetime.combine(model.return_date, datetime.min.time())
                if model.return_date else datetime.utcnow()
            ),
            purchase_order_id=model.original_invoice_id,
            purchase_order_number=model.original_po_number,
            supplier_id=model.supplier_code,
            supplier_name=model.supplier_name,
            currency=model.currency,
            lines=items,
            status=PurchaseReturnStatus(model.status),
            debit_note_id=model.debit_note_id,
            notes=model.notes or "",
            warehouse_id=None,
            shipping_method=model.shipping_method,
            tracking_number=model.tracking_number,
            created_at=model.created_at,
            created_by=model.created_by,
            version=model.version or 1,
        )


__all__ = ["PostgresPurchaseReturnRepository"]
