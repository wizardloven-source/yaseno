# core/infrastructure/db/models/product_unit_model.py
"""
نماذج وحدات المنتج المتعددة - Product Units & Barcodes

كل منتج له وحدة أساسية واحدة (مثلاً: قطعة)، ويمكن إضافة وحدات فرعية
أو تجميعية له (علبة = 12 قطعة، كرتونة = 144 قطعة) ولكل وحدة باركود
خاص وسعر بيع وسعر جملة مستقل.

⚠️ معامل التحويل (conversion_factor) يُعبّر عن كمية الوحدة الأساسية
داخل وحدة واحدة من هذه الوحدة. فمثلاً إذا كانت الوحدة الأساسية
"قطعة" ومعامل تحويل "الكرتونة" = 144 فإن كرتونة واحدة = 144 قطعة.
"""

from decimal import Decimal
from datetime import datetime
from typing import Optional
from uuid import UUID

from sqlalchemy import (
    Boolean,
    CheckConstraint,
    DateTime,
    ForeignKey,
    Index,
    Integer,
    Numeric,
    String,
    func,
)
from sqlalchemy.dialects.postgresql import UUID as PG_UUID
from sqlalchemy.orm import Mapped, mapped_column, relationship

from .account_model import Base


class ProductUnitModel(Base):
    """وحدة قياس إضافية لمنتج مع باركود وسعر خاص بها"""

    __tablename__ = "product_units"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)

    product_id: Mapped[UUID] = mapped_column(
        PG_UUID(as_uuid=True),
        ForeignKey("products.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )

    # اسم الوحدة: قطعة، علبة، كرتونة ...
    unit_name: Mapped[str] = mapped_column(String(50), nullable=False)

    # معامل التحويل إلى الوحدة الأساسية (12 = علبة من 12 قطعة)
    conversion_factor: Mapped[Decimal] = mapped_column(
        Numeric(18, 6), default=Decimal("1.000000"), nullable=False
    )

    # باركود خاص بهذه الوحدة (فريد على مستوى كل الوحدات)
    barcode: Mapped[Optional[str]] = mapped_column(
        String(50), nullable=True, unique=True, index=True
    )

    # أسعار الوحدة
    sale_price: Mapped[Decimal] = mapped_column(
        Numeric(18, 3), default=Decimal("0.000"), nullable=False
    )
    wholesale_price: Mapped[Decimal] = mapped_column(
        Numeric(18, 3), default=Decimal("0.000"), nullable=False
    )

    # ترتيب العرض + الوحدة الافتراضية للبيع
    display_order: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    is_default_sale: Mapped[bool] = mapped_column(
        Boolean, default=False, nullable=False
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

    product = relationship(
        "ProductModel", back_populates="units", lazy="selectin"
    )

    __table_args__ = (
        CheckConstraint(
            "conversion_factor > 0", name="ck_product_units_positive_factor"
        ),
        Index("idx_product_units_product", "product_id"),
        Index("idx_product_units_barcode", "barcode"),
    )

    def __repr__(self) -> str:  # pragma: no cover - تمثيل تشخيصي
        return (
            f"<ProductUnitModel {self.unit_name!r} "
            f"x{self.conversion_factor} barcode={self.barcode!r}>"
        )
