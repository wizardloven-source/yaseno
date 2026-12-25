# core/infrastructure/db/models/recurring_entry_model.py
"""
نماذج القيود الدورية المجدولة - Recurring Journal Entries

تُستخدم لأتمتة القيود المتكررة (إيجار شهري، رواتب، إهلاك، تأمين سنوي)
بحيث يولّد النظام القيد تلقائياً في موعده دون تدخل يدوي.

⚠️ خطوط القيد تُخزَّن كـ JSON (lines_json) لأنها قالب متكرر لا يُرحَّل
إلى دفتر الأستاذ إلا عند التوليد الفعلي.
"""

from datetime import datetime
from decimal import Decimal
from typing import Optional

from sqlalchemy import (
    Boolean,
    CheckConstraint,
    DateTime,
    Integer,
    Numeric,
    String,
    Text,
    func,
)
from sqlalchemy.orm import Mapped, mapped_column

from .account_model import Base


class RecurringEntryModel(Base):
    """قيد محاسبي دوري مجدول"""

    __tablename__ = "recurring_entries"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)

    # اسم القيد الدوري: إيجار المكتب الشهري، رواتب الموظفين ...
    title: Mapped[str] = mapped_column(String(200), nullable=False, index=True)
    description: Mapped[Optional[str]] = mapped_column(Text, nullable=True)

    # التكرار: monthly | quarterly | yearly
    frequency: Mapped[str] = mapped_column(
        String(20), default="monthly", nullable=False
    )

    # يوم التنفيذ داخل الشهر (1-28 حتى يصلح لكل الأشهر)
    day_of_month: Mapped[int] = mapped_column(
        Integer, default=1, nullable=False
    )

    start_date: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False
    )
    end_date: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    next_run_date: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False, index=True
    )

    is_active: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)

    # true = يُرحَّل القيد مباشرة، false = يُنشأ كمسودة
    auto_post: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)

    # خطوط القيد القالبية كـ JSON
    lines_json: Mapped[str] = mapped_column(Text, nullable=False, default="[]")

    # إجمالي القيد (محسوب ومخزّن للعرض السريع)
    total_amount: Mapped[Decimal] = mapped_column(
        Numeric(18, 3), default=Decimal("0.000"), nullable=False
    )
    currency: Mapped[str] = mapped_column(String(3), default="USD", nullable=False)

    # عدّاد مرات التوليد + آخر تاريخ توليد
    run_count: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    last_run_date: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True), nullable=True
    )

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

    __table_args__ = (
        CheckConstraint(
            "day_of_month BETWEEN 1 AND 28", name="ck_recurring_day_of_month"
        ),
        CheckConstraint(
            "frequency IN ('monthly', 'quarterly', 'yearly')",
            name="ck_recurring_frequency",
        ),
    )

    def __repr__(self) -> str:  # pragma: no cover - تمثيل تشخيصي
        return (
            f"<RecurringEntryModel {self.title!r} {self.frequency} "
            f"next={self.next_run_date} active={self.is_active}>"
        )
