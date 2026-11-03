# core/application/purchasing/commands.py
"""
Purchase Order Commands & Queries - أوامر واستعلامات أوامر الشراء
Purchase Return Commands - أوامر إرجاع المشتريات

✅ محدث: دعم كامل لدورة حياة إرجاع المشتريات
✅ محدث: دعم Debit Note التلقائي
"""

from dataclasses import dataclass, field
from decimal import Decimal
from datetime import datetime
from typing import Optional, List, Any


# ============================================================================
# Purchase Order Commands - أوامر أوامر الشراء
# ============================================================================

@dataclass
class CreatePurchaseOrderCommand:
    """أمر إنشاء أمر شراء جديد"""
    supplier_id: str
    supplier_name: str = ""
    site_id: Optional[str] = None
    site_name: Optional[str] = None
    currency: str = "USD"
    payment_terms: str = "net_30"
    expected_delivery_date: Optional[datetime] = None
    notes: str = ""


@dataclass
class AddPurchaseLineCommand:
    """أمر إضافة سطر إلى أمر شراء"""
    order_id: str
    product_code: str
    product_name: str
    quantity: Decimal
    unit_price: Decimal
    currency: str = "USD"
    notes: str = ""


@dataclass
class UpdatePurchaseLineCommand:
    """أمر تحديث سطر في أمر شراء"""
    order_id: str
    line_id: str
    quantity: Decimal
    unit_price: Decimal
    notes: str = ""


@dataclass
class RemovePurchaseLineCommand:
    """أمر حذف سطر من أمر شراء"""
    order_id: str
    line_id: str


@dataclass
class ClearPurchaseLinesCommand:
    """أمر حذف جميع أسطر أمر شراء"""
    order_id: str


@dataclass
class PostPurchaseOrderCommand:
    """أمر ترحيل أمر شراء"""
    order_id: str
    posted_by: str = ""


@dataclass
class DeleteDraftPurchaseOrderCommand:
    """أمر حذف أمر شراء مسودة"""
    order_id: str


@dataclass
class ReceivePurchaseLineCommand:
    """أمر استلام سطر من أمر الشراء"""
    order_id: str
    line_id: str
    quantity: Decimal
    location: Optional[str] = None
    batch_number: Optional[str] = None
    serial_numbers: List[str] = field(default_factory=list)
    expiry_date: Optional[datetime] = None


@dataclass
class ReceivePurchaseOrderCommand:
    """أمر استلام جميع بنود أمر الشراء دفعة واحدة"""
    order_id: str
    batch_numbers: dict = field(default_factory=dict)
    serial_numbers: dict = field(default_factory=dict)
    expiry_dates: dict = field(default_factory=dict)
    locations: dict = field(default_factory=dict)


# ============================================================================
# Purchase Order Queries - استعلامات أوامر الشراء
# ============================================================================

@dataclass
class GetPurchaseOrderQuery:
    """استعلام جلب أمر شراء واحد"""
    order_id: str


@dataclass
class ListPurchaseOrdersQuery:
    """استعلام قائمة أوامر الشراء"""
    supplier_id: Optional[str] = None
    status: Optional[str] = None
    from_date: Optional[datetime] = None
    to_date: Optional[datetime] = None
    limit: int = 50
    offset: int = 0


@dataclass
class GetSupplierOrdersQuery:
    """استعلام جلب أوامر شراء مورد محدد"""
    supplier_id: str
    status: Optional[str] = None
    limit: int = 50
    offset: int = 0


# ============================================================================
# Purchase Return Commands - أوامر إرجاع المشتريات
# ============================================================================

@dataclass
class PurchaseReturnItemCommand:
    """أمر سطر إرجاع مشتريات"""
    product_code: str
    product_name: str
    quantity: Decimal
    unit_price: Decimal
    reason: str = ""
    condition: str = "good"  # good, damaged, expired
    batch_number: Optional[str] = None
    serial_numbers: List[str] = field(default_factory=list)
    expiry_date: Optional[datetime] = None
    discount_percent: Decimal = Decimal('0')
    discount_amount: Decimal = Decimal('0')
    tax_rate: Decimal = Decimal('0')


@dataclass
class CreatePurchaseReturnCommand:
    """أمر إنشاء إرجاع مشتريات"""
    purchase_order_id: str
    purchase_order_number: str
    supplier_id: str
    supplier_name: str
    site_id: Optional[str] = None
    site_name: Optional[str] = None
    warehouse_id: Optional[str] = None
    currency: str = "USD"
    notes: str = ""
    reason: str = ""
    shipping_method: Optional[str] = None
    lines: List[PurchaseReturnItemCommand] = field(default_factory=list)
    created_by: str = ""


@dataclass
class SubmitPurchaseReturnCommand:
    """أمر تقديم إرجاع المشتريات للموافقة"""
    return_id: str
    submitted_by: str


@dataclass
class ApprovePurchaseReturnCommand:
    """أمر الموافقة على إرجاع المشتريات"""
    return_id: str
    approved_by: str


@dataclass
class RejectPurchaseReturnCommand:
    """أمر رفض إرجاع المشتريات"""
    return_id: str
    rejected_by: str
    reason: str


@dataclass
class ShipPurchaseReturnCommand:
    """أمر شحن إرجاع المشتريات للمورد"""
    return_id: str
    shipped_by: str
    shipping_method: Optional[str] = None
    tracking_number: Optional[str] = None


@dataclass
class ReceiveBySupplierCommand:
    """أمر تأكيد استلام المورد للإرجاع"""
    return_id: str
    received_by: str


@dataclass
class CompletePurchaseReturnCommand:
    """أمر إكمال إرجاع المشتريات وإنشاء Debit Note"""
    return_id: str
    completed_by: str
    auto_create_debit_note: bool = True


@dataclass
class CancelPurchaseReturnCommand:
    """أمر إلغاء إرجاع المشتريات"""
    return_id: str
    cancelled_by: str
    reason: str
