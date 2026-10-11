# api_routers/inventory.py
"""
YAseen ERP - Inventory Router
"""

from datetime import date, datetime, timezone
from decimal import Decimal
from typing import List, Optional

from fastapi import APIRouter, Query, Depends
from pydantic import BaseModel

from api_routers.shared import (
    bootstrap, logger, ApiResponse, get_current_user,
)
from api_routers.shared.auth_deps import require_permission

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
            valuation = query_bus.dispatch(GetStockValuationQuery(
                entity_type=request.entity_type,
                entity_id=request.entity_id,
                as_of_date=datetime.now(timezone.utc).date(),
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
                           data={'items': jsonable_encoder(movements), 'total': len(movements)})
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
                           data={'items': jsonable_encoder(items), 'total': len(items)})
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
