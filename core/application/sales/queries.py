# core/application/sales/queries.py
"""
Sales Queries - الاستعلامات لوحدة المبيعات
"""
from dataclasses import dataclass
from datetime import datetime
from typing import Optional, List
from decimal import Decimal


@dataclass
class GetQuotationQuery:
    """استعلام الحصول على عرض السعر بالمعرف"""
    quotation_id: str


@dataclass
class GetOrderQuery:
    """استعلام الحصول على أمر البيع بالمعرف"""
    order_id: str


@dataclass
class GetDeliveryQuery:
    """استعلام الحصول على إشعار التسليم بالمعرف"""
    delivery_id: str


@dataclass
class ListQuotationsQuery:
    """استعلام قائمة عروض الأسعار"""
    status: Optional[str] = None
    customer_id: Optional[str] = None
    date_from: Optional[datetime] = None
    date_to: Optional[datetime] = None
    sales_person_id: Optional[str] = None
    limit: int = 100
    offset: int = 0


@dataclass
class ListOrdersQuery:
    """استعلام قائمة أوامر البيع"""
    status: Optional[str] = None
    customer_id: Optional[str] = None
    date_from: Optional[datetime] = None
    date_to: Optional[datetime] = None
    sales_person_id: Optional[str] = None
    limit: int = 100
    offset: int = 0


@dataclass
class ListDeliveriesQuery:
    """استعلام قائمة إشعارات التسليم"""
    status: Optional[str] = None
    customer_id: Optional[str] = None
    order_id: Optional[str] = None
    date_from: Optional[datetime] = None
    date_to: Optional[datetime] = None
    limit: int = 100
    offset: int = 0
