# api_routers/inventory.py
"""
YAseen ERP - Inventory Router
"""

from datetime import date, datetime, timezone
from decimal import Decimal
from typing import List, Optional

from fastapi import APIRouter, Query, Depends, HTTPException
from pydantic import BaseModel
from sqlalchemy.exc import IntegrityError

from api_routers.shared import (
    bootstrap, logger, ApiResponse, get_current_user,
)
from api_routers.shared.auth_deps import require_permission
from core.application.security.authorization import get_current_user_context

router = APIRouter(prefix="", tags=["inventory"])


def _to_uuid(value: str):
    """Coerce a path string to UUID, or return None when it is not a valid UUID.

    SECURITY (P0-07): returns None rather than raising so a malformed id is
    handled as "not found" by the caller instead of surfacing a 500.
    """
    from uuid import UUID
    try:
        return UUID(str(value))
    except (ValueError, AttributeError, TypeError):
        return None


# =============================================================================
# Inventory - المخزون
# =============================================================================


class StockMovementRequest(BaseModel):
    entity_type: str
    entity_id: str
    movement_type: str
    quantity: Decimal
    unit_cost: Decimal
    currency: str = "USD"
    reference_type: str = ""
    reference_id: str = ""
    batch_number: Optional[str] = None
    serial_numbers: Optional[List[str]] = None
    expiry_date: Optional[date] = None
    location: Optional[str] = None
    notes: str = ""


class PurchaseMovementRequest(BaseModel):
    entity_type: str
    entity_id: str
    quantity: Decimal
    unit_cost: Decimal
    purchase_order_id: str
    currency: str = "USD"
    batch_number: Optional[str] = None
    serial_numbers: Optional[List[str]] = None
    expiry_date: Optional[date] = None
    location: Optional[str] = None
    notes: str = ""


class SaleMovementRequest(BaseModel):
    entity_type: str
    entity_id: str
    quantity: Decimal
    unit_cost: Decimal
    invoice_id: str
    currency: str = "USD"
    batch_number: Optional[str] = None
    serial_numbers: Optional[List[str]] = None
    location: Optional[str] = None
    notes: str = ""


class AdjustmentMovementRequest(BaseModel):
    """
    حركة تسوية مخزون (Physical count / stock adjustment).

    ✅ مُصلح (M3.2): `unit_cost` و `old_quantity` كانا مطلوبَين من العميل،
    بينما شاشة الجرد لا ترسل `unit_cost` أصلاً (كان ينتج عن ذلك خطأ 422)،
    وكان `old_quantity` يُصدَّر من العميل — أي أن العميل يستطيع تزوير رصيد
    الكتاب. الآن كلٌّ منهما اختياري ويُستخرج من النظام على الخادم:
        * old_quantity -> GetStockQuantityQuery (رصيد الدفتر الحقيقي)
        * unit_cost    -> متوسط تكلفة المخزون الحالي (GetStockValuationQuery)
    الإرسال الصريح للقيمتين ما زال مسموحاً للحالات التي يحتاجها المستدعي.
    """
    entity_type: str
    entity_id: str
    old_quantity: Optional[Decimal] = None
    new_quantity: Decimal
    unit_cost: Optional[Decimal] = None
    reason: str
    currency: str = "USD"
    location: Optional[str] = None
    notes: str = ""


class StockBatchRequest(BaseModel):
    entity_type: str
    entity_id: str
    batch_number: str
    quantity: Decimal
    unit_cost: Decimal
    currency: str = "USD"
    production_date: Optional[date] = None
    expiry_date: Optional[date] = None
    location: Optional[str] = None
    notes: str = ""


class ConsumeBatchRequest(BaseModel):
    quantity: Decimal
    reference_type: str
    reference_id: str
    # SECURITY (P0-07): optional entity binding. When supplied, the batch is
    # verified to belong to this entity before any stock is consumed, so a
    # caller cannot consume a batch belonging to a different item.
    entity_type: Optional[str] = None
    entity_id: Optional[str] = None


class StockTransferRequest(BaseModel):
    entity_type: str
    entity_id: str
    quantity: Decimal
    unit_cost: Decimal
    from_location: str
    to_location: str
    currency: str = "USD"
    reference_id: str = ""
    batch_number: Optional[str] = None
    serial_numbers: Optional[List[str]] = None
    notes: str = ""


class OpeningStockRequest(BaseModel):
    """طلب تسجيل رصيد افتتاحي للمخزون (P1-7).

    الكمية والتكلفة إلزاميتان وموجبتان: الرصيد الافتتاحي حركة مخزون واردة
    وقيد محاسبي معاً، فلا معنى له بكمية صفر أو تكلفة صفر.
    """
    entity_type: str
    entity_id: str
    quantity: Decimal
    unit_cost: Decimal
    currency: str = "USD"
    location: Optional[str] = None
    opening_date: Optional[date] = None
    notes: str = ""


@router.post("/api/inventory/movements", response_model=ApiResponse)
async def create_stock_movement(
    request: StockMovementRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("inventory.create_movement"),
):
    try:
        from core.application.inventory.commands import CreateStockMovementCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = CreateStockMovementCommand(
            entity_type=request.entity_type,
            entity_id=request.entity_id,
            movement_type=request.movement_type,
            quantity=request.quantity,
            unit_cost=request.unit_cost,
            currency=request.currency,
            reference_type=request.reference_type,
            reference_id=request.reference_id,
            batch_number=request.batch_number,
            serial_numbers=request.serial_numbers,
            expiry_date=request.expiry_date,
            location=request.location,
            notes=request.notes,
            created_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إنشاء حركة المخزون بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error creating stock movement: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/inventory/movements/purchase", response_model=ApiResponse)
async def create_purchase_movement(
    request: PurchaseMovementRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("inventory.create_movement"),
):
    try:
        from core.application.inventory.commands import CreatePurchaseMovementCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = CreatePurchaseMovementCommand(
            entity_type=request.entity_type,
            entity_id=request.entity_id,
            quantity=request.quantity,
            unit_cost=request.unit_cost,
            purchase_order_id=request.purchase_order_id,
            currency=request.currency,
            batch_number=request.batch_number,
            serial_numbers=request.serial_numbers,
            expiry_date=request.expiry_date,
            location=request.location,
            notes=request.notes,
            created_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم تسجيل حركة مشتريات بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error creating purchase movement: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/inventory/movements/sale", response_model=ApiResponse)
async def create_sale_movement(
    request: SaleMovementRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("inventory.create_movement"),
):
    try:
        from core.application.inventory.commands import CreateSaleMovementCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = CreateSaleMovementCommand(
            entity_type=request.entity_type,
            entity_id=request.entity_id,
            quantity=request.quantity,
            unit_cost=request.unit_cost,
            invoice_id=request.invoice_id,
            currency=request.currency,
            batch_number=request.batch_number,
            serial_numbers=request.serial_numbers,
            location=request.location,
            notes=request.notes,
            created_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم تسجيل حركة مبيعات بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error creating sale movement: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/inventory/movements/adjustment", response_model=ApiResponse)
async def create_adjustment_movement(
    request: AdjustmentMovementRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("inventory.create_movement"),
):
    try:
        from core.application.inventory.commands import (
            CreateAdjustmentMovementCommand,
            GetStockQuantityQuery,
            GetStockValuationQuery,
        )
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        command_bus = bootstrap.container.resolve("command_bus")

        # ✅ رصيد الدفتر من النظام — لا يُؤخذ من العميل (وإلا فُسد الحساب).
        old_quantity = request.old_quantity
        if old_quantity is None:
            old_quantity = Decimal(
                str(query_bus.dispatch(GetStockQuantityQuery(
                    entity_type=request.entity_type,
                    entity_id=request.entity_id,
                )))
            )

        # ✅ التكلفة من متوسط تكلفة المخزون الحالي — شاشة الجرد لا ترسلها.
        unit_cost = request.unit_cost
        if unit_cost is None:
            # تاريخ العمل المحلي، لا تاريخ UTC: حركات الساعات الأولى من
            # اليوم المحلي تقع في تاريخ UTC السابق، فاستخدام تاريخ UTC
            # كان يُسقطها من التقييم ويُنتج تكلفة صفرية.
            from core.domain.shared.clock import business_today
            valuation = query_bus.dispatch(GetStockValuationQuery(
                entity_type=request.entity_type,
                entity_id=request.entity_id,
                as_of_date=business_today(),
            ))
            # average_cost is 0 when the item has no stock on hand; a positive
            # adjustment then has no cost basis to carry, which is a real
            # accounting condition rather than an error.
            unit_cost = Decimal(str(getattr(valuation, "average_cost", 0) or 0))

        command = CreateAdjustmentMovementCommand(
            entity_type=request.entity_type,
            entity_id=request.entity_id,
            old_quantity=old_quantity,
            new_quantity=request.new_quantity,
            unit_cost=unit_cost,
            reason=request.reason,
            currency=request.currency,
            location=request.location,
            notes=request.notes,
            created_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم تسجيل حركة تسوية المخزون بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error creating adjustment movement: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/inventory/opening-balances", response_model=ApiResponse)
async def record_opening_stock(
    request: OpeningStockRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("inventory.create_movement"),
):
    """تسجيل رصيد افتتاحي لصنف: حركة مخزون واردة + قيد محاسبي في معاملة واحدة."""
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("inventory.create_movement")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")

    from core.application.handlers.inventory.opening_stock_handler import (
        OpeningStockConflictError,
        InvalidOpeningStockError,
    )
    from core.application.inventory.commands import RecordOpeningStockCommand
    from fastapi.encoders import jsonable_encoder

    try:
        command_bus = bootstrap.container.resolve("command_bus")
        command = RecordOpeningStockCommand(
            entity_type=request.entity_type,
            entity_id=request.entity_id,
            quantity=request.quantity,
            unit_cost=request.unit_cost,
            currency=request.currency,
            location=request.location,
            opening_date=request.opening_date,
            notes=request.notes,
            created_by=current_user["username"],
        )
        result = command_bus.dispatch(command)
        return ApiResponse(
            success=True,
            message="تم تسجيل الرصيد الافتتاحي للمخزون بنجاح",
            data=jsonable_encoder(result),
        )
    except HTTPException:
        raise
    except OpeningStockConflictError as e:
        raise HTTPException(status_code=409, detail=str(e))
    except InvalidOpeningStockError as e:
        raise HTTPException(status_code=422, detail=str(e))
    except IntegrityError as e:
        # سباق متزامن أفلت من فحص المعاملة: الفهرس الفريد ux_sm_opening_balance
        # (أو قيده المحاسبي) هو خط الدفاع الأخير ⇒ 409 لا 500.
        logger.warning(f"Opening stock unique conflict: {e}")
        raise HTTPException(
            status_code=409,
            detail="رصيد افتتاحي مسجّل مسبقاً لهذا الصنف في هذا المخزن",
        )
    except Exception as e:
        logger.error(f"Error recording opening stock: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/inventory/{entity_type}/{entity_id}/quantity", response_model=ApiResponse)
async def get_stock_quantity(
    entity_type: str,
    entity_id: str,
    as_of_date: Optional[date] = Query(None),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.inventory.commands import GetStockQuantityQuery
        query_bus = bootstrap.container.resolve("query_bus")
        query = GetStockQuantityQuery(
            entity_type=entity_type,
            entity_id=entity_id,
            as_of_date=as_of_date,
        )
        quantity = query_bus.dispatch(query)
        return ApiResponse(success=True, message="تم جلب كمية المخزون بنجاح",
                           data={'entity_type': entity_type, 'entity_id': entity_id, 'quantity': float(quantity)})
    except Exception as e:
        logger.error(f"Error getting stock quantity: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/inventory/quantities", response_model=ApiResponse)
async def list_stock_quantities(
    site_id: Optional[str] = Query(None),
    limit: Optional[int] = Query(None, ge=1, le=5000),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    """
    جلب أرصدة جميع الأصناف دفعة واحدة في استعلام SQL مجمع واحد (GROUP BY product_code).
    يزيل مشكلة N+1 في شاشة الجرد الفعلي ويمنع تجميد خيط واجهة المستخدم.

    الترقيم اختياري: بلا ``limit`` يُعاد كل شيء (السلوك التاريخي)، ومع
    ``limit``/``offset`` تُقصّ النتيجة في SQL نفسه.
    """
    try:
        from sqlalchemy import text
        from core.infrastructure.db.models.stock_movement_model import StockMovementModel

        # استعلام واحد مجمع يحسب الرصيد الحالي لكل منتج (واردة موجبة، صادرة سالبة)
        base_sql = """
            SELECT
                entity_id AS product_id,
                SUM(
                    CASE
                        WHEN movement_type IN ('purchase', 'adjustment_in', 'transfer_in') THEN quantity
                        WHEN movement_type IN ('sale', 'adjustment_out', 'transfer_out', 'damage', 'expired') THEN -quantity
                        ELSE 0
                    END
                ) AS current_quantity
            FROM stock_movements
            WHERE movement_date <= NOW()
        """
        params: dict = {}
        if site_id:
            base_sql += " AND (location = :site_id OR location IS NULL)"
            params["site_id"] = site_id

        base_sql += " GROUP BY entity_id"
        base_sql += " ORDER BY entity_id"
        if limit is not None:
            base_sql += " LIMIT :limit OFFSET :offset"
            params["limit"] = limit
            params["offset"] = offset

        with bootstrap.uow() as uow:
            rows = uow.session.execute(text(base_sql), params).mappings().all()

        quantities = {
            row["product_id"]: float(row["current_quantity"] or 0)
            for row in rows
        }

        return ApiResponse(
            success=True,
            message="تم جلب أرصدة المخزون جميعها بنجاح",
            data={
                "quantities": quantities,
                "total_products": len(quantities),
                "site_id": site_id,
                "limit": limit,
                "offset": offset,
            },
        )
    except Exception as e:
        logger.error(f"Error listing stock quantities: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/inventory/{entity_type}/{entity_id}/movements", response_model=ApiResponse)
async def get_stock_movements(
    entity_type: str,
    entity_id: str,
    from_date: Optional[datetime] = Query(None),
    to_date: Optional[datetime] = Query(None),
    movement_type: Optional[str] = Query(None),
    limit: int = Query(100, ge=1, le=1000),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.inventory.commands import GetStockMovementsQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        query = GetStockMovementsQuery(
            entity_type=entity_type,
            entity_id=entity_id,
            from_date=from_date,
            to_date=to_date,
            movement_type=movement_type,
            limit=limit,
            offset=offset,
        )
        movements = query_bus.dispatch(query) or []
        return ApiResponse(success=True, message="تم جلب حركات المخزون بنجاح",
                           data={
                               'items': jsonable_encoder(movements),
                               'count': len(movements),
                               'total': len(movements),
                               'has_more': len(movements) >= limit,
                               'limit': limit,
                               'offset': offset,
                           })
    except Exception as e:
        logger.error(f"Error getting stock movements: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/inventory/{entity_type}/{entity_id}/valuation", response_model=ApiResponse)
async def get_stock_valuation(
    entity_type: str,
    entity_id: str,
    as_of_date: date = Query(...),
    method: str = Query("fifo"),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.inventory.commands import GetStockValuationQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        query = GetStockValuationQuery(
            entity_type=entity_type,
            entity_id=entity_id,
            as_of_date=as_of_date,
            method=method,
        )
        valuation = query_bus.dispatch(query)
        return ApiResponse(success=True, message="تم جلب تقييم المخزون بنجاح", data=jsonable_encoder(valuation))
    except Exception as e:
        logger.error(f"Error getting stock valuation: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/inventory/low-stock", response_model=ApiResponse)
async def get_low_stock(
    threshold: int = Query(10, ge=0),
    limit: int = Query(50, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.inventory.commands import GetLowStockQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        query = GetLowStockQuery(threshold=threshold, limit=limit, offset=offset)
        items = query_bus.dispatch(query) or []
        return ApiResponse(success=True, message="تم جلب المنتجات منخفضة المخزون بنجاح",
                           data={
                               'items': jsonable_encoder(items),
                               'count': len(items),
                               'total': len(items),
                               'has_more': len(items) >= limit,
                               'limit': limit,
                               'offset': offset,
                           })
    except Exception as e:
        logger.error(f"Error getting low stock: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/inventory/batches", response_model=ApiResponse)
async def create_stock_batch(
    request: StockBatchRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("inventory.create_batch"),
):
    try:
        from core.application.inventory.commands import CreateStockBatchCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = CreateStockBatchCommand(
            entity_type=request.entity_type,
            entity_id=request.entity_id,
            batch_number=request.batch_number,
            quantity=request.quantity,
            unit_cost=request.unit_cost,
            currency=request.currency,
            production_date=request.production_date,
            expiry_date=request.expiry_date,
            location=request.location,
            notes=request.notes,
            created_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إنشاء دفعة المخزون بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error creating stock batch: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/inventory/batches/{batch_id}/consume", response_model=ApiResponse)
async def consume_stock_batch(
    batch_id: str,
    request: ConsumeBatchRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("inventory.consume_batch"),
):
    # SECURITY (P0-07, single-tenant reclassification): this system is
    # SINGLE-TENANT (see docs/SINGLE_TENANT_DESIGN.md), so this is NOT a
    # cross-tenant leak. The real defect was an UNVALIDATED FOREIGN KEY: the
    # route accepted any batch_id without confirming the batch exists, so a
    # caller could pass a non-existent or already-foreign batch id straight to
    # the command bus.
    #
    # We now resolve the batch and verify it exists. A missing batch returns the
    # same generic "not found" ApiResponse as a batch that exists but belongs to
    # a different entity, so the endpoint never confirms that some other
    # resource exists. (Note: this returns success=False with HTTP 200, matching
    # the error convention used throughout this router, rather than a 404.)
    #
    # This is a read-only validation inside its own short-lived session; the
    # consume command below opens its own Unit of Work, so no transaction
    # boundary is changed.
    with bootstrap.uow() as uow:
        from core.infrastructure.db.models.inventory_models import StockBatchModel
        from sqlalchemy import select
        batch = uow.session.execute(
            select(StockBatchModel).where(StockBatchModel.id == _to_uuid(batch_id))
        ).scalar_one_or_none()

        if batch is None:
            return ApiResponse(success=False, message="الدفعة غير موجودة")

        if request.entity_id is not None and str(batch.entity_id) != str(request.entity_id):
            return ApiResponse(success=False, message="الدفعة غير موجودة")

        if request.entity_type is not None and str(batch.entity_type) != str(request.entity_type):
            return ApiResponse(success=False, message="الدفعة غير موجودة")

    try:
        from core.application.inventory.commands import ConsumeStockBatchCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = ConsumeStockBatchCommand(
            batch_id=batch_id,
            quantity=request.quantity,
            reference_type=request.reference_type,
            reference_id=request.reference_id,
            consumed_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم استهلاك الدفعة بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error consuming stock batch: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/inventory/transfers", response_model=ApiResponse)
async def create_stock_transfer(
    request: StockTransferRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("inventory.create_transfer"),
):
    try:
        from core.application.inventory.commands import CreateStockTransferCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = CreateStockTransferCommand(
            entity_type=request.entity_type,
            entity_id=request.entity_id,
            quantity=request.quantity,
            unit_cost=request.unit_cost,
            from_location=request.from_location,
            to_location=request.to_location,
            currency=request.currency,
            reference_id=request.reference_id,
            batch_number=request.batch_number,
            serial_numbers=request.serial_numbers,
            notes=request.notes,
            created_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إنشاء تحويل المخزون بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error creating stock transfer: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/inventory/transfers/{transfer_id}/complete", response_model=ApiResponse)
async def complete_stock_transfer(
    transfer_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("inventory.complete_transfer"),
):
    try:
        from core.application.inventory.commands import CompleteStockTransferCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = CompleteStockTransferCommand(transfer_id=transfer_id, completed_by=current_user["username"])
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إكمال تحويل المخزون بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error completing stock transfer: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# كشف حركة الصنف التفصيلي - Item Stock Card
# =============================================================================

_ARABIC_MONTHS = (
    "يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو",
    "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر",
)

# خرائط ترجمة أنواع المستندات إلى مسمّيات عربية مقروءة
_MOVEMENT_LABELS = {
    "purchase": "استلام شراء",
    "sale": "فاتورة بيع",
    "return": "مرتجع",
    "adjustment_in": "جرد - إضافة",
    "adjustment_out": "جرد - صرف",
    "transfer_in": "تحويل وارد",
    "transfer_out": "تحويل صادر",
    "damage": "تالف",
    "expired": "منتهي الصلاحية",
    "production_receipt": "استلام إنتاج",
    "material_issue": "صرف مواد",
}

_INBOUND_TYPES = (
    "purchase",
    "adjustment_in",
    "transfer_in",
    "production_receipt",
    "return",
)


@router.get("/api/inventory/item-card/{product_id}", response_model=ApiResponse)
async def get_item_stock_card(
    product_id: str,
    from_date: Optional[date] = Query(None),
    to_date: Optional[date] = Query(None),
    site_id: Optional[str] = Query(None),
    limit: Optional[int] = Query(None, ge=1, le=5000),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    """
    كشف حركة صنف تفصيلي (Item Stock Card).

    يُرجع رصيد أول المدة قبل تاريخ البداية، ثم كل حركة بالترتيب الزمني
    مع الوارد والصادر والتكلفة والرصيد المتحرك بعد كل حركة.

    الترقيم اختياري: بلا ``limit`` يُعاد الكشف كاملاً (السلوك التاريخي).
    مع الترقيم يُعاد رصيد أول المدة الصحيح للصفحة (الرصيد المتحرك يبدأ من
    رصيد أول المدة + الحركات السابقة للصفوف المُرقَّمة).
    """
    try:
        from sqlalchemy import text

        period_from = from_date or date(1900, 1, 1)
        period_to = to_date or date.today()

        with bootstrap.uow() as uow:
            # البحث يقبل معرّف UUID أو كود الصنف — بعض الحركات القديمة تخزّن الكود
            product = uow.session.execute(
                text(
                    "SELECT id, code, name, base_unit, stock_quantity "
                    "FROM products "
                    "WHERE id::text = :pid OR code = :pid "
                    "LIMIT 1"
                ),
                {"pid": product_id},
            ).mappings().first()
            if not product:
                return ApiResponse(success=False, message="الصنف غير موجود")

            # مطابقة حركات المخزون بالمعرّف أو بالكود (سلوك تاريخي مختلط)
            entity_keys = [str(product["id"])]
            if product["code"]:
                entity_keys.append(str(product["code"]))

            site_clause = ""
            params: dict = {"entity_keys": entity_keys}
            if site_id:
                site_clause = " AND sm.location::text = :site_id "
                params["site_id"] = site_id

            # رصيد وقيمة أول المدة (كل الحركات قبل تاريخ البداية)
            opening = uow.session.execute(
                text(
                    f"""
                    SELECT
                        COALESCE(SUM(
                            CASE WHEN sm.movement_type IN
                                 ('purchase','adjustment_in','transfer_in','production_receipt','return')
                            THEN sm.quantity ELSE -sm.quantity END
                        ), 0) AS qty,
                        COALESCE(SUM(
                            CASE WHEN sm.movement_type IN
                                 ('purchase','adjustment_in','transfer_in','production_receipt','return')
                            THEN sm.quantity * COALESCE(sm.unit_cost, 0)
                            ELSE -sm.quantity * COALESCE(sm.unit_cost, 0) END
                        ), 0) AS val
                    FROM stock_movements sm
                    WHERE sm.entity_type = 'product'
                      AND sm.entity_id = ANY(:entity_keys)
                      AND sm.movement_date < :from_ts
                      {site_clause}
                    """
                ),
                {**params, "from_ts": period_from},
            ).mappings().first()

            opening_qty = Decimal(str(opening["qty"] or 0))
            opening_value = Decimal(str(opening["val"] or 0))

            # ترقيم اختياري لسطور الكشف — رصيد أول المدة المتحرك يُصحَّح بحركات
            # الصفحات السابقة كي لا يبدأ الرصيد الظاهر من قيمة خاطئة.
            page_clause = ""
            page_params: dict = {}
            if limit is not None:
                page_clause = " LIMIT :limit OFFSET :offset"
                page_params = {"limit": limit, "offset": offset}
                if offset > 0:
                    prior = uow.session.execute(
                        text(
                            f"""
                            SELECT
                                COALESCE(SUM(
                                    CASE WHEN sm.movement_type IN
                                         ('purchase','adjustment_in','transfer_in','production_receipt','return')
                                    THEN sm.quantity ELSE -sm.quantity END
                                ), 0) AS qty,
                                COALESCE(SUM(
                                    CASE WHEN sm.movement_type IN
                                         ('purchase','adjustment_in','transfer_in','production_receipt','return')
                                    THEN sm.quantity * COALESCE(sm.unit_cost, 0)
                                    ELSE -sm.quantity * COALESCE(sm.unit_cost, 0) END
                                ), 0) AS val
                            FROM (
                                SELECT sm.*
                                FROM stock_movements sm
                                WHERE sm.entity_type = 'product'
                                  AND sm.entity_id = ANY(:entity_keys)
                                  AND sm.movement_date >= :from_ts
                                  AND sm.movement_date <= :to_ts
                                  {site_clause}
                                ORDER BY sm.movement_date ASC, sm.id ASC
                                LIMIT :offset
                            ) sm
                            """
                        ),
                        {
                            **params,
                            "from_ts": period_from,
                            "to_ts": f"{period_to.isoformat()} 23:59:59",
                            "offset": offset,
                        },
                    ).mappings().first()
                    opening_qty += Decimal(str(prior["qty"] or 0))
                    opening_value += Decimal(str(prior["val"] or 0))

            # الحركات داخل الفترة مرتبة زمنياً
            period_params = {
                **params,
                "from_ts": period_from,
                "to_ts": f"{period_to.isoformat()} 23:59:59",
            }
            movements = uow.session.execute(
                text(
                    f"""
                    SELECT sm.id, sm.movement_date, sm.movement_type,
                           sm.quantity, sm.unit_cost, sm.total_cost,
                           sm.reference_type, sm.reference_id,
                           sm.currency, sm.notes, sm.location,
                           COALESCE(s.name, '') AS warehouse_name
                    FROM stock_movements sm
                    LEFT JOIN sites s ON s.id::text = sm.location::text
                    WHERE sm.entity_type = 'product'
                      AND sm.entity_id = ANY(:entity_keys)
                      AND sm.movement_date >= :from_ts
                      AND sm.movement_date <= :to_ts
                      {site_clause}
                    ORDER BY sm.movement_date ASC, sm.id ASC
                    {page_clause}
                    """
                ),
                {**period_params, **page_params},
            ).mappings().all()

            running_qty = opening_qty
            total_in = Decimal("0")
            total_out = Decimal("0")
            total_in_value = Decimal("0")
            total_out_value = Decimal("0")
            lines: List[dict] = []

            for m in movements:
                qty = Decimal(str(m["quantity"] or 0))
                cost = Decimal(str(m["unit_cost"] or 0))
                is_in = m["movement_type"] in _INBOUND_TYPES
                # قيمة الحركة: تُستخدم القيمة المخزّنة إن وُجدت وإلا الكمية × التكلفة
                value = Decimal(str(m["total_cost"] or 0)) or (qty * cost)

                qty_in = qty if is_in else Decimal("0")
                qty_out = Decimal("0") if is_in else qty
                running_qty += qty_in - qty_out

                if is_in:
                    total_in += qty_in
                    total_in_value += value
                else:
                    total_out += qty_out
                    total_out_value += value

                ref = m["reference_type"] or ""
                ref_id = m["reference_id"]
                lines.append(
                    {
                        "id": m["id"],
                        "date": m["movement_date"].isoformat()
                        if m["movement_date"]
                        else None,
                        "type": m["movement_type"],
                        "type_label": _MOVEMENT_LABELS.get(
                            m["movement_type"], m["movement_type"]
                        ),
                        "document_type": ref,
                        "document_number": str(ref_id) if ref_id else "",
                        "description": (m["notes"] or "")
                        or _MOVEMENT_LABELS.get(m["movement_type"], ""),
                        "warehouse": m["warehouse_name"] or "المستودع الرئيسي",
                        "qty_in": str(qty_in),
                        "qty_out": str(qty_out),
                        "unit_cost": str(cost),
                        "value": str(value),
                        "balance": str(running_qty),
                    }
                )

            average_cost = (
                (opening_value + total_in_value) / (opening_qty + total_in)
                if (opening_qty + total_in)
                else Decimal("0")
            )

            return ApiResponse(
                success=True,
                message="تم جلب كشف حركة الصنف بنجاح",
                data={
                    "product_id": str(product["id"]),
                    "product_code": product["code"],
                    "product_name": product["name"],
                    "base_unit": product["base_unit"],
                    "from_date": period_from.isoformat(),
                    "to_date": period_to.isoformat(),
                    "opening_quantity": str(opening_qty),
                    "opening_value": str(opening_value.quantize(Decimal("0.001"))),
                    "total_in": str(total_in),
                    "total_out": str(total_out),
                    "total_in_value": str(
                        total_in_value.quantize(Decimal("0.001"))
                    ),
                    "total_out_value": str(
                        total_out_value.quantize(Decimal("0.001"))
                    ),
                    "closing_balance": str(running_qty),
                    "average_cost": str(average_cost.quantize(Decimal("0.001"))),
                    "movement_count": len(lines),
                    "has_more": (len(lines) >= limit) if limit is not None else False,
                    "limit": limit,
                    "offset": offset,
                    "lines": lines,
                },
            )
    except Exception as e:
        logger.error(f"Error building item stock card: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])
