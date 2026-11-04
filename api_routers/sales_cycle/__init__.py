"""
Sales Cycle API Routes
✅ محدث: إضافة إرجاع المبيعات
"""

from fastapi import APIRouter

from .quotations_router import router as quotations_router
from .orders_router import router as orders_router
from .deliveries_router import router as deliveries_router
from .returns_router import router as returns_router

# المسار الأساسي التاريخي لدورة المبيعات
router = APIRouter(prefix="/sales", tags=["Sales Cycle"])

router.include_router(quotations_router, prefix="/quotations")
router.include_router(orders_router, prefix="/orders")
router.include_router(deliveries_router, prefix="/deliveries")
router.include_router(returns_router, prefix="/returns")

# اسم بديل تحت /api ليتوافق مع بقية وحدات النظام وعميل Flutter
# (baseUrl = "/api")؛ لا يُلغي المسار الأصلي /sales.
api_alias_router = APIRouter(prefix="/api/sales", tags=["Sales Cycle"])

api_alias_router.include_router(quotations_router, prefix="/quotations")
api_alias_router.include_router(orders_router, prefix="/orders")
api_alias_router.include_router(deliveries_router, prefix="/deliveries")
api_alias_router.include_router(returns_router, prefix="/returns")

__all__ = ["router", "api_alias_router"]
