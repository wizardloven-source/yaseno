"""
التنفيذ الفعلي (PostgreSQL) لمستودعات دورة المبيعات.

كانت الواجهات في repositories.py بدون أي تنفيذ فعلي (abstract only).
الواجهات نفسها معرّفة async بينما بقية النظام متزامن (Sync Session عبر
PostgresUnitOfWork)؛ لذلك يوفّر هذا الملف دوال متزامنة تغطي كامل تعاقد
الواجهة، مع الحفاظ على الدوال غير المتزامنة للتوافق مع التعاقد الأصلي.
"""

from datetime import date
from typing import List, Optional

from sqlalchemy import select, func as sa_func, desc
from sqlalchemy.orm import Session, selectinload

from core.domain.sales_cycle.entities import (
    SalesQuotation, QuotationItem,
    SalesOrder, OrderItem,
    DeliveryNote, DeliveryItem,
)
from core.domain.sales_cycle.value_objects import (
    QuotationStatus, OrderStatus, DeliveryStatus, Address,
)
from .models import (
    SalesQuotationModel, QuotationItemModel,
    SalesOrderModel, OrderItemModel,
    DeliveryNoteModel, DeliveryItemModel,
    QuotationStatusEnum, OrderStatusEnum, DeliveryStatusEnum,
)
from .repositories import (
    IQuotationRepository, ISalesOrderRepository, IDeliveryNoteRepository,
)


def _num(value) -> float:
    return float(value) if value is not None else 0.0


class PostgresQuotationRepository(IQuotationRepository):
    """تنفيذ مستودع عروض الأسعار"""

    def __init__(self, session: Session):
        self.session = session

    # --- التعاقد غير المتزامن ---
    async def create(self, quotation: SalesQuotation) -> SalesQuotation:
        self.save(quotation)
        return quotation

    async def get_by_id(self, quotation_id: str) -> Optional[SalesQuotation]:
        return self.get(quotation_id)

    async def get_by_number(self, number: str) -> Optional[SalesQuotation]:
        return self.find_by_number(number)

    async def update(self, quotation: SalesQuotation) -> SalesQuotation:
        self.save(quotation)
        return quotation

    async def delete(self, quotation_id: str) -> bool:
        return self.remove(quotation_id)

    async def list(self, customer_id=None, status=None, from_date=None,
                   to_date=None, skip: int = 0, limit: int = 100) -> List[SalesQuotation]:
        return self.find_all(customer_id, status, from_date, to_date, skip, limit)

    async def count(self, customer_id=None, status=None,
                    from_date=None, to_date=None) -> int:
        return self.count_all(customer_id, status, from_date, to_date)

    # --- التنفيذ المتزامن ---
    def save(self, quotation: SalesQuotation) -> None:
        model = self.session.get(SalesQuotationModel, quotation.id)
        if model is None:
            model = SalesQuotationModel(id=quotation.id)
            self.session.add(model)

        model.quotation_number = quotation.quotation_number
        model.customer_id = quotation.customer_id
        model.customer_name = quotation.customer_name
        model.currency = quotation.currency
        model.issue_date = quotation.issue_date
        model.expiry_date = quotation.expiry_date
        model.billing_address = quotation.billing_address.to_dict() if quotation.billing_address else None
        model.shipping_address = quotation.shipping_address.to_dict() if quotation.shipping_address else None
        model.status = QuotationStatusEnum[quotation.status.name]
        model.subtotal = quotation.subtotal
        model.total_discount = quotation.total_discount
        model.amount_after_discount = quotation.amount_after_discount
        model.total_tax = quotation.total_tax
        model.grand_total = quotation.grand_total
        model.global_discount_percent = quotation.global_discount_percent
        model.global_discount_amount = quotation.global_discount_amount
        model.notes = quotation.notes
        model.internal_notes = quotation.internal_notes
        model.sent_date = quotation.sent_date
        model.viewed_date = quotation.viewed_date
        model.accepted_date = quotation.accepted_date
        model.rejected_date = quotation.rejected_date
        model.converted_date = quotation.converted_date
        model.created_by = quotation.created_by
        model.sales_person_id = quotation.sales_person_id
        model.sales_person_name = quotation.sales_person_name
        model.branch_id = quotation.branch_id
        model.company_id = quotation.company_id
        model.custom_fields = quotation.custom_fields or {}

        model.items.clear()
        for item in quotation.items:
            model.items.append(QuotationItemModel(
                product_id=item.product_id,
                product_name=item.product_name,
                quantity=item.quantity,
                unit_price=item.unit_price,
                discount_percent=item.discount_percent,
                tax_percent=item.tax_percent,
                unit=item.unit,
                notes=item.notes,
                subtotal=item.subtotal,
                discount_amount=item.discount_amount,
                amount_after_discount=item.amount_after_discount,
                tax_amount=item.tax_amount,
                total=item.total,
            ))
        self.session.flush()

    def get(self, quotation_id: str) -> Optional[SalesQuotation]:
        model = self.session.execute(
            select(SalesQuotationModel)
            .options(selectinload(SalesQuotationModel.items))
            .where(SalesQuotationModel.id == quotation_id)
        ).scalar_one_or_none()
        return self._to_entity(model) if model else None

    def find_by_number(self, number: str) -> Optional[SalesQuotation]:
        model = self.session.execute(
            select(SalesQuotationModel)
            .options(selectinload(SalesQuotationModel.items))
            .where(SalesQuotationModel.quotation_number == number)
        ).scalar_one_or_none()
        return self._to_entity(model) if model else None

    def find_all(self, customer_id=None, status=None, from_date=None,
                 to_date=None, skip: int = 0, limit: int = 100) -> List[SalesQuotation]:
        stmt = select(SalesQuotationModel).options(selectinload(SalesQuotationModel.items))
        if customer_id:
            stmt = stmt.where(SalesQuotationModel.customer_id == customer_id)
        if status:
            stmt = stmt.where(SalesQuotationModel.status == self._status_enum(status))
        if from_date:
            stmt = stmt.where(SalesQuotationModel.issue_date >= from_date)
        if to_date:
            stmt = stmt.where(SalesQuotationModel.issue_date <= to_date)
        stmt = stmt.order_by(desc(SalesQuotationModel.issue_date)).offset(skip).limit(limit)
        return [self._to_entity(m) for m in self.session.execute(stmt).scalars().all()]

    def count_all(self, customer_id=None, status=None, from_date=None, to_date=None) -> int:
        stmt = select(sa_func.count(SalesQuotationModel.id))
        if customer_id:
            stmt = stmt.where(SalesQuotationModel.customer_id == customer_id)
        if status:
            stmt = stmt.where(SalesQuotationModel.status == self._status_enum(status))
        if from_date:
            stmt = stmt.where(SalesQuotationModel.issue_date >= from_date)
        if to_date:
            stmt = stmt.where(SalesQuotationModel.issue_date <= to_date)
        return int(self.session.execute(stmt).scalar_one() or 0)

    def remove(self, quotation_id: str) -> bool:
        model = self.session.get(SalesQuotationModel, quotation_id)
        if model is None:
            return False
        self.session.delete(model)
        self.session.flush()
        return True

    def get_next_number(self) -> str:
        year = date.today().year
        last = self.session.execute(
            select(sa_func.max(SalesQuotationModel.quotation_number))
            .where(SalesQuotationModel.quotation_number.like(f"QT-{year}-%"))
        ).scalar_one_or_none()
        seq = 1
        if last:
            try:
                seq = int(last.split("-")[-1]) + 1
            except (ValueError, IndexError):
                seq = 1
        return f"QT-{year}-{seq:05d}"

    @staticmethod
    def _status_enum(status):
        if isinstance(status, QuotationStatusEnum):
            return status
        if isinstance(status, QuotationStatus):
            return QuotationStatusEnum[status.name]
        return QuotationStatusEnum[str(status).upper()]

    def _to_entity(self, model: SalesQuotationModel) -> SalesQuotation:
        items = [
            QuotationItem(
                product_id=i.product_id,
                product_name=i.product_name,
                quantity=_num(i.quantity),
                unit_price=_num(i.unit_price),
                discount_percent=i.discount_percent or 0.0,
                tax_percent=i.tax_percent or 0.0,
                unit=i.unit or "pcs",
                notes=i.notes,
            )
            for i in model.items
        ]
        return SalesQuotation(
            id=model.id,
            quotation_number=model.quotation_number,
            customer_id=model.customer_id,
            customer_name=model.customer_name,
            issue_date=model.issue_date,
            expiry_date=model.expiry_date,
            currency=model.currency or "SAR",
            billing_address=Address(**model.billing_address) if model.billing_address else None,
            shipping_address=Address(**model.shipping_address) if model.shipping_address else None,
            items=items,
            global_discount_percent=model.global_discount_percent or 0.0,
            global_discount_amount=_num(model.global_discount_amount),
            status=QuotationStatus[model.status.name],
            notes=model.notes,
            internal_notes=model.internal_notes,
            sent_date=model.sent_date,
            viewed_date=model.viewed_date,
            accepted_date=model.accepted_date,
            rejected_date=model.rejected_date,
            converted_date=model.converted_date,
            created_by=model.created_by,
            sales_person_id=model.sales_person_id,
            sales_person_name=model.sales_person_name,
            branch_id=model.branch_id,
            company_id=model.company_id,
            custom_fields=model.custom_fields or {},
            created_at=model.created_at,
            updated_at=model.updated_at,
        )


class PostgresSalesOrderRepository(ISalesOrderRepository):
    """تنفيذ مستودع أوامر البيع"""

    def __init__(self, session: Session):
        self.session = session

    async def create(self, order: SalesOrder) -> SalesOrder:
        self.save(order)
        return order

    async def get_by_id(self, order_id: str) -> Optional[SalesOrder]:
        return self.get(order_id)

    async def get_by_number(self, number: str) -> Optional[SalesOrder]:
        return self.find_by_number(number)

    async def update(self, order: SalesOrder) -> SalesOrder:
        self.save(order)
        return order

    async def delete(self, order_id: str) -> bool:
        return self.remove(order_id)

    async def list(self, customer_id=None, status=None, from_date=None,
                   to_date=None, skip: int = 0, limit: int = 100) -> List[SalesOrder]:
        return self.find_all(customer_id, status, from_date, to_date, skip, limit)

    def save(self, order: SalesOrder) -> None:
        model = self.session.get(SalesOrderModel, order.id)
        if model is None:
            model = SalesOrderModel(id=order.id)
            self.session.add(model)

        model.order_number = order.order_number
        model.customer_id = order.customer_id
        model.customer_name = order.customer_name
        model.currency = order.currency
        model.source_type = order.source_type
        model.source_id = order.source_id
        model.quotation_id = order.quotation_id
        model.order_date = order.order_date
        model.expected_delivery_date = order.expected_delivery_date
        model.actual_delivery_date = order.actual_delivery_date
        model.billing_address = order.billing_address.to_dict() if order.billing_address else None
        model.shipping_address = order.shipping_address.to_dict() if order.shipping_address else None
        model.status = OrderStatusEnum[order.status.name]
        model.priority = order.priority
        model.subtotal = order.subtotal
        model.total_discount = order.total_discount
        model.amount_after_discount = order.amount_after_discount
        model.total_tax = order.total_tax
        model.shipping_cost = order.shipping_cost
        model.global_discount_percent = order.global_discount_percent
        model.global_discount_amount = order.global_discount_amount
        model.grand_total = order.grand_total
        model.shipping_method = order.shipping_method
        model.tracking_number = order.tracking_number
        model.carrier = order.carrier
        model.payment_status = order.payment_status
        model.payment_terms = order.payment_terms
        model.due_date = order.due_date
        model.invoice_id = order.invoice_id
        model.invoice_number = order.invoice_number
        model.invoiced_date = order.invoiced_date
        model.invoiced_amount = order.invoiced_amount
        model.notes = order.notes
        model.internal_notes = order.internal_notes
        model.created_by = order.created_by
        model.sales_person_id = order.sales_person_id
        model.sales_person_name = order.sales_person_name
        model.branch_id = order.branch_id
        model.company_id = order.company_id
        model.warehouse_id = order.warehouse_id
        model.custom_fields = order.custom_fields or {}

        model.items.clear()
        for item in order.items:
            model.items.append(OrderItemModel(
                product_id=item.product_id,
                product_name=item.product_name,
                quantity=item.quantity,
                unit_price=item.unit_price,
                discount_percent=item.discount_percent,
                tax_percent=item.tax_percent,
                unit=item.unit,
                picked_quantity=item.picked_quantity,
                packed_quantity=item.packed_quantity,
                shipped_quantity=item.shipped_quantity,
                delivered_quantity=item.delivered_quantity,
                returned_quantity=item.returned_quantity,
                warehouse_id=item.warehouse_id,
                batch_number=item.batch_number,
                serial_numbers=item.serial_numbers or [],
                notes=item.notes,
                subtotal=item.subtotal,
                discount_amount=item.discount_amount,
                amount_after_discount=item.amount_after_discount,
                tax_amount=item.tax_amount,
                total=item.total,
            ))
        self.session.flush()

    def get(self, order_id: str) -> Optional[SalesOrder]:
        model = self.session.execute(
            select(SalesOrderModel)
            .options(selectinload(SalesOrderModel.items))
            .where(SalesOrderModel.id == order_id)
        ).scalar_one_or_none()
        return self._to_entity(model) if model else None

    def find_by_number(self, number: str) -> Optional[SalesOrder]:
        model = self.session.execute(
            select(SalesOrderModel)
            .options(selectinload(SalesOrderModel.items))
            .where(SalesOrderModel.order_number == number)
        ).scalar_one_or_none()
        return self._to_entity(model) if model else None

    def find_all(self, customer_id=None, status=None, from_date=None,
                 to_date=None, skip: int = 0, limit: int = 100) -> List[SalesOrder]:
        stmt = select(SalesOrderModel).options(selectinload(SalesOrderModel.items))
        if customer_id:
            stmt = stmt.where(SalesOrderModel.customer_id == customer_id)
        if status:
            stmt = stmt.where(SalesOrderModel.status == self._status_enum(status))
        if from_date:
            stmt = stmt.where(SalesOrderModel.order_date >= from_date)
        if to_date:
            stmt = stmt.where(SalesOrderModel.order_date <= to_date)
        stmt = stmt.order_by(desc(SalesOrderModel.order_date)).offset(skip).limit(limit)
        return [self._to_entity(m) for m in self.session.execute(stmt).scalars().all()]

    def count_all(self, customer_id=None, status=None, from_date=None, to_date=None) -> int:
        stmt = select(sa_func.count(SalesOrderModel.id))
        if customer_id:
            stmt = stmt.where(SalesOrderModel.customer_id == customer_id)
        if status:
            stmt = stmt.where(SalesOrderModel.status == self._status_enum(status))
        if from_date:
            stmt = stmt.where(SalesOrderModel.order_date >= from_date)
        if to_date:
            stmt = stmt.where(SalesOrderModel.order_date <= to_date)
        return int(self.session.execute(stmt).scalar_one() or 0)

    def remove(self, order_id: str) -> bool:
        model = self.session.get(SalesOrderModel, order_id)
        if model is None:
            return False
        self.session.delete(model)
        self.session.flush()
        return True

    def get_next_number(self) -> str:
        year = date.today().year
        last = self.session.execute(
            select(sa_func.max(SalesOrderModel.order_number))
            .where(SalesOrderModel.order_number.like(f"SO-{year}-%"))
        ).scalar_one_or_none()
        seq = 1
        if last:
            try:
                seq = int(last.split("-")[-1]) + 1
            except (ValueError, IndexError):
                seq = 1
        return f"SO-{year}-{seq:05d}"

    @staticmethod
    def _status_enum(status):
        if isinstance(status, OrderStatusEnum):
            return status
        if isinstance(status, OrderStatus):
            return OrderStatusEnum[status.name]
        return OrderStatusEnum[str(status).upper()]

    def _to_entity(self, model: SalesOrderModel) -> SalesOrder:
        items = [
            OrderItem(
                product_id=i.product_id,
                product_name=i.product_name,
                quantity=_num(i.quantity),
                unit_price=_num(i.unit_price),
                discount_percent=i.discount_percent or 0.0,
                tax_percent=i.tax_percent or 0.0,
                unit=i.unit or "pcs",
                picked_quantity=_num(i.picked_quantity),
                packed_quantity=_num(i.packed_quantity),
                shipped_quantity=_num(i.shipped_quantity),
                delivered_quantity=_num(i.delivered_quantity),
                returned_quantity=_num(i.returned_quantity),
                warehouse_id=i.warehouse_id,
                batch_number=i.batch_number,
                serial_numbers=i.serial_numbers or [],
                notes=i.notes,
            )
            for i in model.items
        ]
        return SalesOrder(
            id=model.id,
            order_number=model.order_number,
            customer_id=model.customer_id,
            customer_name=model.customer_name,
            order_date=model.order_date,
            currency=model.currency or "SAR",
            source_type=model.source_type,
            source_id=model.source_id,
            quotation_id=model.quotation_id,
            expected_delivery_date=model.expected_delivery_date,
            actual_delivery_date=model.actual_delivery_date,
            billing_address=Address(**model.billing_address) if model.billing_address else None,
            shipping_address=Address(**model.shipping_address) if model.shipping_address else None,
            items=items,
            global_discount_percent=model.global_discount_percent or 0.0,
            global_discount_amount=_num(model.global_discount_amount),
            shipping_method=model.shipping_method,
            shipping_cost=_num(model.shipping_cost),
            tracking_number=model.tracking_number,
            carrier=model.carrier,
            payment_status=model.payment_status or "pending",
            payment_terms=model.payment_terms,
            due_date=model.due_date,
            status=OrderStatus[model.status.name],
            priority=model.priority or "normal",
            notes=model.notes,
            internal_notes=model.internal_notes,
            invoice_id=model.invoice_id,
            invoice_number=model.invoice_number,
            invoiced_date=model.invoiced_date,
            invoiced_amount=_num(model.invoiced_amount),
            created_by=model.created_by,
            sales_person_id=model.sales_person_id,
            sales_person_name=model.sales_person_name,
            branch_id=model.branch_id,
            company_id=model.company_id,
            warehouse_id=model.warehouse_id,
            custom_fields=model.custom_fields or {},
            created_at=model.created_at,
            updated_at=model.updated_at,
        )


class PostgresDeliveryNoteRepository(IDeliveryNoteRepository):
    """تنفيذ مستودع إشعارات التسليم"""

    def __init__(self, session: Session):
        self.session = session

    async def create(self, delivery: DeliveryNote) -> DeliveryNote:
        self.save(delivery)
        return delivery

    async def get_by_id(self, delivery_id: str) -> Optional[DeliveryNote]:
        return self.get(delivery_id)

    async def get_by_number(self, number: str) -> Optional[DeliveryNote]:
        return self.find_by_number(number)

    async def update(self, delivery: DeliveryNote) -> DeliveryNote:
        self.save(delivery)
        return delivery

    async def delete(self, delivery_id: str) -> bool:
        return self.remove(delivery_id)

    async def list(self, order_id=None, customer_id=None, status=None,
                   skip: int = 0, limit: int = 100) -> List[DeliveryNote]:
        return self.find_all(order_id, customer_id, status, skip, limit)

    def save(self, delivery: DeliveryNote) -> None:
        model = self.session.get(DeliveryNoteModel, delivery.id)
        if model is None:
            model = DeliveryNoteModel(id=delivery.id)
            self.session.add(model)

        model.delivery_number = delivery.delivery_number
        model.order_id = delivery.order_id
        model.order_number = delivery.order_number
        model.customer_id = delivery.customer_id
        model.customer_name = delivery.customer_name
        model.delivery_date = delivery.delivery_date
        model.scheduled_date = delivery.scheduled_date
        model.actual_delivery_time = delivery.actual_delivery_time
        model.delivery_address = delivery.delivery_address.to_dict() if delivery.delivery_address else None
        model.status = DeliveryStatusEnum[delivery.status.name]
        model.carrier = delivery.carrier
        model.vehicle_number = delivery.vehicle_number
        model.driver_name = delivery.driver_name
        model.driver_phone = delivery.driver_phone
        model.received_by = delivery.received_by
        model.received_by_title = delivery.received_by_title
        model.received_date = delivery.received_date
        model.signature_url = delivery.signature_url
        model.notes = delivery.notes
        model.delivery_notes = delivery.delivery_notes
        model.failure_reason = delivery.failure_reason
        model.warehouse_id = delivery.warehouse_id
        model.branch_id = delivery.branch_id
        model.company_id = delivery.company_id
        model.created_by = delivery.created_by
        model.delivered_by = delivery.delivered_by
        model.custom_fields = getattr(delivery, "custom_fields", None) or {}

        model.items.clear()
        for item in delivery.items:
            model.items.append(DeliveryItemModel(
                product_id=item.product_id,
                product_name=item.product_name,
                ordered_quantity=item.ordered_quantity,
                delivered_quantity=item.delivered_quantity,
                unit=item.unit,
                warehouse_id=item.warehouse_id,
                batch_number=item.batch_number,
                serial_numbers=item.serial_numbers or [],
                notes=item.notes,
            ))
        self.session.flush()

    def get(self, delivery_id: str) -> Optional[DeliveryNote]:
        model = self.session.execute(
            select(DeliveryNoteModel)
            .options(selectinload(DeliveryNoteModel.items))
            .where(DeliveryNoteModel.id == delivery_id)
        ).scalar_one_or_none()
        return self._to_entity(model) if model else None

    def find_by_number(self, number: str) -> Optional[DeliveryNote]:
        model = self.session.execute(
            select(DeliveryNoteModel)
            .options(selectinload(DeliveryNoteModel.items))
            .where(DeliveryNoteModel.delivery_number == number)
        ).scalar_one_or_none()
        return self._to_entity(model) if model else None

    def find_all(self, order_id=None, customer_id=None, status=None,
                 skip: int = 0, limit: int = 100) -> List[DeliveryNote]:
        stmt = select(DeliveryNoteModel).options(selectinload(DeliveryNoteModel.items))
        if order_id:
            stmt = stmt.where(DeliveryNoteModel.order_id == order_id)
        if customer_id:
            stmt = stmt.where(DeliveryNoteModel.customer_id == customer_id)
        if status:
            stmt = stmt.where(DeliveryNoteModel.status == self._status_enum(status))
        stmt = stmt.order_by(desc(DeliveryNoteModel.delivery_date)).offset(skip).limit(limit)
        return [self._to_entity(m) for m in self.session.execute(stmt).scalars().all()]

    def count_all(self, order_id=None, customer_id=None, status=None) -> int:
        stmt = select(sa_func.count(DeliveryNoteModel.id))
        if order_id:
            stmt = stmt.where(DeliveryNoteModel.order_id == order_id)
        if customer_id:
            stmt = stmt.where(DeliveryNoteModel.customer_id == customer_id)
        if status:
            stmt = stmt.where(DeliveryNoteModel.status == self._status_enum(status))
        return int(self.session.execute(stmt).scalar_one() or 0)

    def remove(self, delivery_id: str) -> bool:
        model = self.session.get(DeliveryNoteModel, delivery_id)
        if model is None:
            return False
        self.session.delete(model)
        self.session.flush()
        return True

    def get_next_number(self) -> str:
        year = date.today().year
        last = self.session.execute(
            select(sa_func.max(DeliveryNoteModel.delivery_number))
            .where(DeliveryNoteModel.delivery_number.like(f"DN-{year}-%"))
        ).scalar_one_or_none()
        seq = 1
        if last:
            try:
                seq = int(last.split("-")[-1]) + 1
            except (ValueError, IndexError):
                seq = 1
        return f"DN-{year}-{seq:05d}"

    @staticmethod
    def _status_enum(status):
        if isinstance(status, DeliveryStatusEnum):
            return status
        if isinstance(status, DeliveryStatus):
            return DeliveryStatusEnum[status.name]
        return DeliveryStatusEnum[str(status).upper()]

    def _to_entity(self, model: DeliveryNoteModel) -> DeliveryNote:
        items = [
            DeliveryItem(
                product_id=i.product_id,
                product_name=i.product_name,
                ordered_quantity=_num(i.ordered_quantity),
                delivered_quantity=_num(i.delivered_quantity),
                unit=i.unit or "pcs",
                warehouse_id=i.warehouse_id,
                batch_number=i.batch_number,
                serial_numbers=i.serial_numbers or [],
                notes=i.notes,
            )
            for i in model.items
        ]
        return DeliveryNote(
            id=model.id,
            delivery_number=model.delivery_number,
            order_id=model.order_id,
            order_number=model.order_number,
            customer_id=model.customer_id,
            customer_name=model.customer_name,
            delivery_date=model.delivery_date,
            scheduled_date=model.scheduled_date,
            actual_delivery_time=model.actual_delivery_time,
            delivery_address=Address(**model.delivery_address) if model.delivery_address else None,
            items=items,
            status=DeliveryStatus[model.status.name],
            carrier=model.carrier,
            vehicle_number=model.vehicle_number,
            driver_name=model.driver_name,
            driver_phone=model.driver_phone,
            received_by=model.received_by,
            received_by_title=model.received_by_title,
            received_date=model.received_date,
            signature_url=model.signature_url,
            notes=model.notes,
            delivery_notes=model.delivery_notes,
            failure_reason=model.failure_reason,
            warehouse_id=model.warehouse_id,
            branch_id=model.branch_id,
            company_id=model.company_id,
            created_by=model.created_by,
            delivered_by=model.delivered_by,
            created_at=model.created_at,
            updated_at=model.updated_at,
        )


__all__ = [
    "PostgresQuotationRepository",
    "PostgresSalesOrderRepository",
    "PostgresDeliveryNoteRepository",
]
