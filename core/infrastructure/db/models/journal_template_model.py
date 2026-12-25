# core/infrastructure/db/models/journal_template_model.py
"""
نماذج قوالب القيود المحاسبية - Journal Entry Templates

تُستخدم لتخزين قوالب جاهزة للقيود المتكررة (مثل: قيد رواتب، قيد إهلاك،
قيد تسوية بنكية) بحيث يستوردها المحاسب بضغطة واحدة ويعبّئ المبالغ فقط.
"""

from decimal import Decimal
from datetime import datetime
from typing import List, Optional

from sqlalchemy import (
    Boolean,
    DateTime,
    ForeignKey,
    Integer,
    Numeric,
    String,
    Text,
    func,
)
from sqlalchemy.orm import Mapped, mapped_column, relationship

from .account_model import Base


class JournalTemplateModel(Base):
    """قالب قيد محاسبي"""

    __tablename__ = "journal_templates"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)

    name: Mapped[str] = mapped_column(
        String(200), nullable=False, unique=True, index=True
    )
    description: Mapped[Optional[str]] = mapped_column(Text, nullable=True)

    # التصنيف الاختياري: رواتب، إهلاك، تسويات، أخرى
    category: Mapped[Optional[str]] = mapped_column(String(50), nullable=True)

    # هل يجب أن يتوازن القيد قبل الحفظ؟
    require_balance: Mapped[bool] = mapped_column(
        Boolean, default=True, nullable=False
    )
    is_active: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        onupdate=func.now(),
        nullable=False,
    )
    created_by: Mapped[Optional[str]] = mapped_column(String(100), nullable=True)

    lines: Mapped[List["JournalTemplateLineModel"]] = relationship(
        "JournalTemplateLineModel",
        back_populates="template",
        cascade="all, delete-orphan",
        order_by="JournalTemplateLineModel.line_order",
    )

    def __repr__(self) -> str:  # pragma: no cover - تمثيل تشخيصي
        return f"<JournalTemplateModel {self.id} {self.name!r}>"


class JournalTemplateLineModel(Base):
    """بند داخل قالب قيد"""

    __tablename__ = "journal_template_lines"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)

    template_id: Mapped[int] = mapped_column(
        Integer,
        ForeignKey("journal_templates.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )

    account_code: Mapped[str] = mapped_column(String(20), nullable=False, index=True)
    account_name: Mapped[Optional[str]] = mapped_column(String(200), nullable=True)

    debit_amount: Mapped[Decimal] = mapped_column(
        Numeric(18, 3), default=Decimal("0.000"), nullable=False
    )
    credit_amount: Mapped[Decimal] = mapped_column(
        Numeric(18, 3), default=Decimal("0.000"), nullable=False
    )

    currency: Mapped[str] = mapped_column(String(3), default="USD", nullable=False)
    description: Mapped[Optional[str]] = mapped_column(String(200), nullable=True)
    line_order: Mapped[int] = mapped_column(Integer, default=0, nullable=False)

    template: Mapped[JournalTemplateModel] = relationship(
        "JournalTemplateModel", back_populates="lines"
    )

    def __repr__(self) -> str:  # pragma: no cover - تمثيل تشخيصي
        return (
            f"<JournalTemplateLineModel {self.account_code!r} "
            f"D={self.debit_amount} C={self.credit_amount}>"
        )
