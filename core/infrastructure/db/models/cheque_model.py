# core/infrastructure/db/models/cheque_model.py
"""
نماذج الشيكات والأوراق التجارية - Cheques Management

تدعم الشيكات الواردة (من العملاء) والصادرة (للموردين)، مع دورة حياة كاملة:

    in_portfolio → under_collection → collected
                                   ↘ bounced

كل انتقال يُنتج قيداً محاسبياً متوازناً في ``journal_entries``.
"""

from datetime import date, datetime
from decimal import Decimal
from typing import Optional
from uuid import uuid4

from sqlalchemy import (
    CheckConstraint,
    Date,
    DateTime,
    Integer,
    Numeric,
    String,
    Text,
    func,
)
from sqlalchemy.dialects.postgresql import UUID as PG_UUID
from sqlalchemy.orm import Mapped, mapped_column

from .account_model import Base


class ChequeModel(Base):
    """شيك وارد أو صادر مسجَّل في حافظة الشيكات"""

    __tablename__ = "cheques"

    id: Mapped[uuid4] = mapped_column(
        PG_UUID(as_uuid=True), primary_key=True, default=uuid4
    )
    company_id: Mapped[str] = mapped_column(
        String(36), nullable=False, default="default", server_default="default"
    )

    # رقم الشيك كما هو مطبوع على الصك
    cheque_number: Mapped[str] = mapped_column(String(60), nullable=False)
    # incoming = وارد (محصّل لنا) | outgoing = صادر (برسم الدفع)
    cheque_type: Mapped[str] = mapped_column(
        String(20), nullable=False, default="incoming", server_default="incoming"
    )

    bank_name: Mapped[Optional[str]] = mapped_column(String(200), nullable=True)
    branch_name: Mapped[Optional[str]] = mapped_column(String(200), nullable=True)
    # اسم الساحب أو المسحوب عليه
    drawer_name: Mapped[Optional[str]] = mapped_column(String(200), nullable=True)

    amount: Mapped[Decimal] = mapped_column(
        Numeric(18, 2), nullable=False, default=Decimal("0.00"),
        server_default="0",
    )
    currency_code: Mapped[str] = mapped_column(
        String(3), nullable=False, default="USD", server_default="USD"
    )

    issue_date: Mapped[date] = mapped_column(Date, nullable=False)
    due_date: Mapped[date] = mapped_column(Date, nullable=False)

    # customer | supplier
    party_type: Mapped[str] = mapped_column(
        String(20), nullable=False, default="customer", server_default="customer"
    )
    party_id: Mapped[Optional[uuid4]] = mapped_column(
        PG_UUID(as_uuid=True), nullable=True
    )
    party_name: Mapped[Optional[str]] = mapped_column(String(200), nullable=True)

    # الصندوق/البنك الذي يُودَع فيه الشيك أو يُدفع منه
    fund_id: Mapped[Optional[uuid4]] = mapped_column(
        PG_UUID(as_uuid=True), nullable=True
    )

    # in_portfolio | under_collection | collected | bounced | cancelled
    status: Mapped[str] = mapped_column(
        String(20), nullable=False, default="in_portfolio",
        server_default="in_portfolio",
    )

    # قيود المحاسبة لكل انتقال حالة
    journal_entry_id: Mapped[Optional[uuid4]] = mapped_column(
        PG_UUID(as_uuid=True), nullable=True
    )
    collected_entry_id: Mapped[Optional[uuid4]] = mapped_column(
        PG_UUID(as_uuid=True), nullable=True
    )
    bounce_entry_id: Mapped[Optional[uuid4]] = mapped_column(
        PG_UUID(as_uuid=True), nullable=True
    )

    notes: Mapped[Optional[str]] = mapped_column(Text, nullable=True)

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(),
        onupdate=func.now(), nullable=False,
    )
    created_by: Mapped[Optional[str]] = mapped_column(String(100), nullable=True)
    updated_by: Mapped[Optional[str]] = mapped_column(String(100), nullable=True)
    version: Mapped[int] = mapped_column(
        Integer, nullable=False, default=1, server_default="1"
    )

    __table_args__ = (
        CheckConstraint(
            "cheque_type IN ('incoming', 'outgoing')", name="ck_cheques_type"
        ),
        CheckConstraint(
            "party_type IN ('customer', 'supplier')",
            name="ck_cheques_party_type",
        ),
        CheckConstraint(
            "status IN ('in_portfolio', 'under_collection', 'collected', "
            "'bounced', 'cancelled')",
            name="ck_cheques_status",
        ),
        CheckConstraint("amount > 0", name="ck_cheques_amount_positive"),
        CheckConstraint("due_date >= issue_date", name="ck_cheques_due_after_issue"),
    )

    def __repr__(self) -> str:  # pragma: no cover - تمثيل تشخيصي
        return (
            f"<ChequeModel {self.cheque_number!r} {self.cheque_type} "
            f"{self.amount} {self.status}>"
        )
