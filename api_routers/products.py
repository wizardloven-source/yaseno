# api_routers/products.py
"""
YAseen ERP - Products Router
"""

from decimal import Decimal
from typing import Optional

from fastapi import APIRouter, Query, Depends, status, HTTPException, HTTPException
from sqlalchemy import text
from starlette.status import HTTP_201_CREATED

from api_routers.shared import (
    bootstrap, logger, ApiResponse, CreateProductRequest, get_current_user,
    filter_fields,
)
from api_routers.shared.deletion_guard import check_deletion_guard
from core.application.security.authorization import get_current_user_context
from api_routers.shared.auth_deps import require_permission

router = APIRouter(prefix="", tags=["products"])


@router.get("/api/products", response_model=ApiResponse)
async def list_products(
    include_inactive: bool = Query(False),
    category: Optional[str] = Query(None),
    q: Optional[str] = Query(None),
    limit: int = Query(100, ge=1, le=1000),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        with bootstrap.uow() as uow:
            products = uow.products.list_all(
                include_inactive=include_inactive,
                category=category,
                limit=limit,
                offset=offset,
            )
            if q:
                ql = q.lower()
                products = [p for p in products if ql in str(p.code).lower() or ql in (p.name or '').lower()]
            result = []
            for p in products:
                result.append({
                    'id': str(p.id.value),
                    'code': str(p.code),
                    'name': p.name,
                    'unit_price': float(p.unit_price.amount),
                    'currency': p.unit_price.currency,
                    'tax_rate': float(p.tax_rate),
                    'category': p.category,
                    'stock_quantity': p.stock_quantity,
                    'low_stock_threshold': p.low_stock_threshold,
                    'barcode': getattr(p, 'barcode', None),
                    'base_unit': getattr(p, 'base_unit', 'قطعة'),
                    'purchase_price': float(getattr(p, 'purchase_price', 0) or 0),
                    'wholesale_price': float(getattr(p, 'wholesale_price', 0) or 0),
                    'min_stock': float(getattr(p, 'min_stock', 0) or 0),
                    'max_stock': float(getattr(p, 'max_stock', 0) or 0),
                    'status': p.status.value if hasattr(p.status, 'value') else str(p.status),
                })
            return ApiResponse(success=True, message="تم جلب المنتجات بنجاح",
                               data={'items': result, 'total': len(result)})
    except Exception as e:
        logger.error(f"Error listing products: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/products", response_model=ApiResponse, status_code=HTTP_201_CREATED)
async def create_product(request: CreateProductRequest, current_user: dict = Depends(get_current_user)):
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("products.create_product")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.domain.products.entities import Product
        from core.domain.products.value_objects import ProductCode
        from core.domain.shared.value_objects import Money

        with bootstrap.uow() as uow:
            existing = uow.products.get_by_code(ProductCode(request.code))
            if existing:
                return ApiResponse(success=False, message=f"كود المنتج '{request.code}' مستخدم مسبقاً", errors=[f"كود المنتج '{request.code}' مستخدم مسبقاً"])

        product = Product.create(
            code=ProductCode(request.code),
            name=request.name,
            unit_price=Money(request.unit_price, request.currency),
            tax_rate=request.tax_rate,
            description=request.description,
            category=request.category,
            stock_quantity=request.stock_quantity,
            low_stock_threshold=request.low_stock_threshold,
            created_by=current_user["username"],
            barcode=request.barcode,
            base_unit=request.base_unit or "قطعة",
            purchase_price=request.purchase_price,
            wholesale_price=request.wholesale_price,
            min_stock=request.min_stock,
            max_stock=request.max_stock,
        )
        with bootstrap.uow() as uow:
            uow.products.save(product)
            uow.commit()
        return ApiResponse(success=True, message="تم إنشاء المنتج بنجاح",
                           data={
                               'id': str(product.id.value),
                               'code': str(product.code),
                               'name': product.name,
                               'unit_price': float(product.unit_price.amount),
                               'currency': product.unit_price.currency,
                               'tax_rate': float(product.tax_rate),
                               'barcode': getattr(product, 'barcode', None),
                               'base_unit': getattr(product, 'base_unit', 'قطعة'),
                               'purchase_price': float(getattr(product, 'purchase_price', 0) or 0),
                               'wholesale_price': float(getattr(product, 'wholesale_price', 0) or 0),
                               'min_stock': float(getattr(product, 'min_stock', 0) or 0),
                               'max_stock': float(getattr(product, 'max_stock', 0) or 0),
                               'stock_quantity': product.stock_quantity,
                               'low_stock_threshold': product.low_stock_threshold,
                           })
    except Exception as e:
        logger.error(f"Error creating product: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/products/low-stock", response_model=ApiResponse)
async def get_low_stock_products(
    threshold: int = Query(10, ge=1),
    current_user: dict = Depends(get_current_user),
):
    try:
        with bootstrap.uow() as uow:
            repo = uow.products
            all_products = repo.get_all() if hasattr(repo, 'get_all') else []
            result = []
            for p in all_products:
                if getattr(p, 'stock_quantity', 0) <= threshold:
                    result.append({
                        'id': str(getattr(p, 'id', '')),
                        'code': str(getattr(p, 'code', '')),
                        'name': getattr(p, 'name', ''),
                        'stock_quantity': getattr(p, 'stock_quantity', 0),
                    })
            return ApiResponse(success=True, message="تم جلب المنتجات منخفضة المخزون بنجاح",
                               data={'items': result, 'total': len(result)})
    except Exception as e:
        logger.error(f"Error getting low stock products: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/products/barcode-lookup", response_model=ApiResponse)
async def lookup_product_by_barcode(
    barcode: str = Query(..., min_length=1),
    current_user: dict = Depends(get_current_user),
):
    """
    البحث عن صنف بالباركود مع دعم باركودات الوحدات الفرعية.

    يُرجع الوحدة المطابقة ومعامل التحويل والسعر الخاص بها حتى يستطيع
    كاشير نقاط البيع أو شاشة الفاتورة إدراج الكمية بالوحدة الصحيحة.
    """
    try:
        from sqlalchemy import text

        code = barcode.strip()
        if not code:
            return ApiResponse(success=False, message="الباركود مطلوب")

        with bootstrap.uow() as uow:
            # 1) البحث في باركودات الوحدات الفرعية أولاً
            unit_row = uow.session.execute(
                text(
                    """
                    SELECT u.id AS unit_id, u.unit_name, u.conversion_factor,
                           u.sale_price, u.wholesale_price,
                           p.id AS product_id, p.code, p.name, p.base_unit,
                           p.unit_price, p.stock_quantity
                    FROM product_units u
                    JOIN products p ON p.id = u.product_id
                    WHERE u.barcode = :bc AND u.is_active = TRUE
                    LIMIT 1
                    """
                ),
                {"bc": code},
            ).mappings().first()

            if unit_row:
                factor = unit_row["conversion_factor"] or Decimal("1")
                sale = unit_row["sale_price"] or Decimal("0")
                return ApiResponse(
                    success=True,
                    message="تم العثور على الوحدة بالباركود",
                    data={
                        "matched_on": "unit",
                        "barcode": code,
                        "unit_id": unit_row["unit_id"],
                        "unit_name": unit_row["unit_name"],
                        "conversion_factor": str(factor),
                        "sale_price": str(sale),
                        "wholesale_price": str(unit_row["wholesale_price"] or 0),
                        "product_id": str(unit_row["product_id"]),
                        "product_code": unit_row["code"],
                        "product_name": unit_row["name"],
                        "base_unit": unit_row["base_unit"],
                        "unit_price": str(unit_row["unit_price"] or 0),
                        "stock_quantity": str(unit_row["stock_quantity"] or 0),
                        "stock_in_units": str(
                            (
                                (unit_row["stock_quantity"] or Decimal("0")) / factor
                            ).quantize(Decimal("0.001"))
                        ),
                    },
                )

            # 2) البحث في باركود المنتج الأساسي
            prod_row = uow.session.execute(
                text(
                    """
                    SELECT id, code, name, base_unit, unit_price, stock_quantity
                    FROM products
                    WHERE barcode = :bc
                    LIMIT 1
                    """
                ),
                {"bc": code},
            ).mappings().first()

            if prod_row:
                return ApiResponse(
                    success=True,
                    message="تم العثور على المنتج بالباركود",
                    data={
                        "matched_on": "product",
                        "barcode": code,
                        "unit_id": None,
                        "unit_name": prod_row["base_unit"] or "قطعة",
                        "conversion_factor": "1",
                        "sale_price": str(prod_row["unit_price"] or 0),
                        "wholesale_price": "0",
                        "product_id": str(prod_row["id"]),
                        "product_code": prod_row["code"],
                        "product_name": prod_row["name"],
                        "base_unit": prod_row["base_unit"],
                        "unit_price": str(prod_row["unit_price"] or 0),
                        "stock_quantity": str(prod_row["stock_quantity"] or 0),
                        "stock_in_units": str(prod_row["stock_quantity"] or 0),
                    },
                )

        return ApiResponse(success=False, message="لا يوجد صنف بهذا الباركود")
    except Exception as e:
        logger.error(f"Error looking up barcode: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/products/{product_id}", response_model=ApiResponse)
async def get_product(product_id: str, current_user: dict = Depends(get_current_user)):
    try:
        from core.domain.products.value_objects import ProductId
        with bootstrap.uow() as uow:
            product = uow.products.get_by_id(ProductId.from_string(product_id))
            if not product:
                return ApiResponse(success=False, message="المنتج غير موجود")
            data = {
                'id': str(product.id.value),
                'code': str(product.code),
                'name': product.name,
                'unit_price': float(product.unit_price.amount),
                'currency': product.unit_price.currency,
                'tax_rate': float(product.tax_rate),
                'description': product.description,
                'category': product.category,
                'stock_quantity': product.stock_quantity,
                'low_stock_threshold': product.low_stock_threshold,
                'barcode': getattr(product, 'barcode', None),
                'base_unit': getattr(product, 'base_unit', 'قطعة'),
                'purchase_price': float(getattr(product, 'purchase_price', 0) or 0),
                'wholesale_price': float(getattr(product, 'wholesale_price', 0) or 0),
                'min_stock': float(getattr(product, 'min_stock', 0) or 0),
                'max_stock': float(getattr(product, 'max_stock', 0) or 0),
                'status': product.status.value if hasattr(product.status, 'value') else str(product.status),
                'version': product.version,
            }
            return ApiResponse(success=True, message="تم جلب المنتج بنجاح", data=data)
    except Exception as e:
        logger.error(f"Error getting product: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/products/{product_id}", response_model=ApiResponse)
async def update_product(product_id: str, request: dict, current_user: dict = Depends(get_current_user)):
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("products.update_product")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.domain.shared.value_objects import Money
        data = filter_fields(request, [
            "name", "unit_price", "is_active", "stock_quantity", "status",
            "currency", "tax_rate", "description", "category",
            "barcode", "base_unit", "purchase_price", "wholesale_price",
            "min_stock", "max_stock", "low_stock_threshold",
        ])
        with bootstrap.uow() as uow:
            repo = uow.products
            product = repo.get_by_id(product_id) if hasattr(repo, 'get_by_id') else None
            if not product:
                return ApiResponse(success=False, message="المنتج غير موجود")
            if 'name' in data:
                product.name = data['name']
            if 'unit_price' in data:
                val = data['unit_price']
                if isinstance(val, str):
                    val = Decimal(val)
                elif isinstance(val, (int, float)):
                    val = Decimal(str(val))
                curr = data.get('currency') or (product.unit_price.currency if hasattr(product.unit_price, 'currency') else 'USD')
                product.unit_price = Money(val, curr)
            if 'is_active' in data:
                product.is_active = bool(data['is_active'])
            if 'status' in data:
                from core.domain.products.value_objects import ProductStatus
                status_map = {s.value: s for s in ProductStatus}
                new_status = data['status']
                if new_status in status_map:
                    product.status = status_map[new_status]
                    product.is_active = (new_status == 'active')
            if 'stock_quantity' in data:
                product.stock_quantity = int(data['stock_quantity'])
            if 'tax_rate' in data:
                product.tax_rate = Decimal(str(data['tax_rate']))
            if 'description' in data:
                product.description = data['description']
            if 'category' in data:
                product.category = data['category']
            if 'barcode' in data:
                product.barcode = data['barcode'] or None
            if 'base_unit' in data:
                product.base_unit = data['base_unit'] or "قطعة"
            if 'purchase_price' in data:
                product.purchase_price = Decimal(str(data['purchase_price'] or 0))
            if 'wholesale_price' in data:
                product.wholesale_price = Decimal(str(data['wholesale_price'] or 0))
            if 'min_stock' in data:
                product.min_stock = Decimal(str(data['min_stock'] or 0))
            if 'max_stock' in data:
                product.max_stock = Decimal(str(data['max_stock'] or 0))
            if 'low_stock_threshold' in data:
                product.low_stock_threshold = int(data['low_stock_threshold'])
            product.updated_by = current_user["username"]
            repo.save(product)
            uow.commit()
            return ApiResponse(success=True, message="تم تحديث المنتج بنجاح")
    except Exception as e:
        logger.error(f"Error updating product: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/products/{product_id}/stock", response_model=ApiResponse)
async def update_product_stock(product_id: str, request: dict, current_user: dict = Depends(get_current_user), _auth: object = require_permission("products.update_stock")):
    try:
        data = filter_fields(request, ["quantityChange"])
        with bootstrap.uow() as uow:
            repo = uow.products
            product = repo.get_by_id(product_id) if hasattr(repo, 'get_by_id') else None
            if not product:
                return ApiResponse(success=False, message="المنتج غير موجود")
            quantity_change = data.get('quantityChange', 0)
            product.stock_quantity = getattr(product, 'stock_quantity', 0) + quantity_change
            product.updated_by = current_user["username"]
            repo.save(product)
            uow.commit()
            return ApiResponse(success=True, message="تم تحديث المخزون بنجاح")
    except Exception as e:
        logger.error(f"Error updating product stock: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete("/api/products/{product_id}", response_model=ApiResponse)
async def delete_product(product_id: str, current_user: dict = Depends(get_current_user)):
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("products.delete_product")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        with bootstrap.uow() as uow:
            repo = uow.products
            product = repo.get_by_id(product_id) if hasattr(repo, 'get_by_id') else None
            if not product:
                return ApiResponse(success=False, message="المنتج غير موجود")

            # حماية من الحذف العشوائي
            check_deletion_guard(uow, "product", product_id)

            repo.delete(product_id)
            uow.commit()
            return ApiResponse(success=True, message="تم حذف المنتج بنجاح")
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Error deleting product: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# ============================================================
# 4. وحدات المنتج المتعددة والباركودات الفرعية
# ============================================================


def _unit_to_dict(unit) -> dict:
    """تحويل نموذج وحدة المنتج إلى قاموس للعرض"""
    from decimal import Decimal as _D

    factor = unit.conversion_factor or _D("1")
    return {
        'id': unit.id,
        'product_id': str(unit.product_id),
        'unit_name': unit.unit_name,
        'conversion_factor': str(factor),
        'barcode': unit.barcode,
        'sale_price': str(unit.sale_price or 0),
        'wholesale_price': str(unit.wholesale_price or 0),
        'display_order': unit.display_order,
        'is_default_sale': bool(unit.is_default_sale),
        'is_active': bool(unit.is_active),
    }


@router.get("/api/products/{product_id}/units", response_model=ApiResponse)
async def list_product_units(
    product_id: str,
    current_user: dict = Depends(get_current_user),
):
    """جلب وحدات القياس الإضافية لمنتج مع باركوداتها وأسعارها"""
    try:
        from core.infrastructure.db.models.product_unit_model import ProductUnitModel
        from sqlalchemy import select

        with bootstrap.uow() as uow:
            # البحث يقبل معرّف UUID أو كود الصنف، ويُحوَّل دائماً إلى UUID
            product_row = uow.session.execute(
                text(
                    "SELECT id FROM products "
                    "WHERE id::text = :pid OR code = :pid "
                    "LIMIT 1"
                ),
                {"pid": product_id},
            ).first()
            if not product_row:
                return ApiResponse(success=False, message="المنتج غير موجود")

            resolved_product_id = str(product_row[0])
            rows = uow.session.execute(
                select(ProductUnitModel)
                .where(ProductUnitModel.product_id == resolved_product_id)
                .order_by(
                    ProductUnitModel.display_order,
                    ProductUnitModel.id,
                )
            ).scalars().all()
            items = [_unit_to_dict(u) for u in rows]
        return ApiResponse(
            success=True,
            message="تم جلب وحدات المنتج بنجاح",
            data={'items': items, 'total': len(items)},
        )
    except Exception as e:
        logger.error(f"Error listing product units: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/products/{product_id}/units", response_model=ApiResponse)
async def create_product_unit(
    product_id: str,
    request: dict,
    current_user: dict = Depends(get_current_user),
):
    """إضافة وحدة قياس جديدة لمنتج (علبة، كرتونة ...) مع باركود خاص"""
    try:
        from core.infrastructure.db.models.product_unit_model import ProductUnitModel
        from sqlalchemy import select

        from api_routers.shared.models import CreateProductUnitRequest

        payload = CreateProductUnitRequest(**request)

        with bootstrap.uow() as uow:
            # البحث يقبل معرّف UUID أو كود الصنف، ويُحوَّل دائماً إلى UUID
            product_row = uow.session.execute(
                text(
                    "SELECT id FROM products "
                    "WHERE id::text = :pid OR code = :pid "
                    "LIMIT 1"
                ),
                {"pid": product_id},
            ).first()
            if not product_row:
                return ApiResponse(success=False, message="المنتج غير موجود")

            resolved_product_id = str(product_row[0])

            # منع تكرار اسم الوحدة على نفس المنتج
            dup_name = uow.session.execute(
                select(ProductUnitModel.id).where(
                    ProductUnitModel.product_id == resolved_product_id,
                    ProductUnitModel.unit_name == payload.unit_name,
                )
            ).first()
            if dup_name:
                return ApiResponse(
                    success=False,
                    message=f"الوحدة «{payload.unit_name}» مضافة مسبقاً لهذا المنتج",
                )

            # منع تكرار الباركود بين كل الوحدات
            if payload.barcode:
                dup_bc = uow.session.execute(
                    select(ProductUnitModel.id).where(
                        ProductUnitModel.barcode == payload.barcode
                    )
                ).first()
                if dup_bc:
                    return ApiResponse(
                        success=False,
                        message=f"الباركود {payload.barcode} مستخدم في وحدة أخرى",
                    )
                dup_product_bc = uow.session.execute(
                    text("SELECT 1 FROM products WHERE barcode = :bc LIMIT 1"),
                    {"bc": payload.barcode},
                ).first()
                if dup_product_bc:
                    return ApiResponse(
                        success=False,
                        message=f"الباركود {payload.barcode} مخصص للمنتج الأساسي",
                    )

            if payload.is_default_sale:
                uow.session.execute(
                    text(
                        "UPDATE product_units SET is_default_sale = FALSE "
                        "WHERE product_id = :pid"
                    ),
                    {"pid": resolved_product_id},
                )

            unit = ProductUnitModel(
                product_id=resolved_product_id,
                unit_name=payload.unit_name,
                conversion_factor=payload.conversion_factor,
                barcode=payload.barcode,
                sale_price=payload.sale_price,
                wholesale_price=payload.wholesale_price,
                display_order=payload.display_order,
                is_default_sale=payload.is_default_sale,
                is_active=payload.is_active,
                created_by=getattr(current_user, 'username', None)
                or (current_user.get('username') if isinstance(current_user, dict) else None),
            )
            uow.session.add(unit)
            uow.session.flush()
            result = _unit_to_dict(unit)
            uow.commit()

        return ApiResponse(
            success=True, message="تمت إضافة الوحدة بنجاح", data=result
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Error creating product unit: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete("/api/products/units/{unit_id}", response_model=ApiResponse)
async def delete_product_unit(
    unit_id: int,
    current_user: dict = Depends(get_current_user),
):
    """حذف وحدة قياس إضافية من منتج"""
    try:
        from core.infrastructure.db.models.product_unit_model import ProductUnitModel
        from sqlalchemy import select

        with bootstrap.uow() as uow:
            unit = uow.session.execute(
                select(ProductUnitModel).where(ProductUnitModel.id == unit_id)
            ).scalars().first()
            if not unit:
                return ApiResponse(success=False, message="الوحدة غير موجودة")
            unit_name = unit.unit_name
            uow.session.delete(unit)
            uow.commit()

        return ApiResponse(
            success=True, message=f"تم حذف الوحدة «{unit_name}» بنجاح"
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Error deleting product unit: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/products/{product_id}/warehouse-stock", response_model=ApiResponse)
async def get_product_warehouse_stock(
    product_id: str,
    current_user: dict = Depends(get_current_user),
):
    """
    أرصدة المنتج موزَّعة على المستودعات (المواقع) مع تكلفة كل مستودع
    والقيمة الإجمالية للمخزون.
    """
    try:
        with bootstrap.uow() as uow:
            # البحث يقبل معرّف UUID أو كود الصنف — بعض الحركات القديمة تخزّن الكود
            product_row = uow.session.execute(
                text(
                    "SELECT id, code, name, base_unit, stock_quantity "
                    "FROM products "
                    "WHERE id::text = :pid OR code = :pid "
                    "LIMIT 1"
                ),
                {"pid": product_id},
            ).mappings().first()
            if not product_row:
                return ApiResponse(success=False, message="المنتج غير موجود")

            # مطابقة حركات المخزون بالمعرّف أو بالكود (سلوك تاريخي مختلط)
            entity_keys = [str(product_row["id"])]
            if product_row["code"]:
                entity_keys.append(str(product_row["code"]))

            rows = uow.session.execute(
                text(
                    """
                    SELECT
                        sm.location AS location_id,
                        COALESCE(s.name, 'المستودع الرئيسي') AS warehouse_name,
                        COALESCE(s.code, 'MAIN') AS warehouse_code,
                        SUM(
                            CASE
                                WHEN sm.movement_type IN
                                     ('purchase', 'adjustment_in', 'transfer_in', 'production_receipt')
                                THEN sm.quantity
                                ELSE -sm.quantity
                            END
                        ) AS balance,
                        SUM(
                            CASE
                                WHEN sm.movement_type IN
                                     ('purchase', 'adjustment_in', 'transfer_in', 'production_receipt')
                                THEN sm.quantity * COALESCE(sm.unit_cost, 0)
                                ELSE -sm.quantity * COALESCE(sm.unit_cost, 0)
                            END
                        ) AS total_value,
                        SUM(
                            CASE
                                WHEN sm.movement_type IN
                                     ('purchase', 'adjustment_in', 'transfer_in', 'production_receipt')
                                THEN sm.quantity
                                ELSE 0
                            END
                        ) AS qty_in,
                        SUM(
                            CASE
                                WHEN sm.movement_type IN
                                     ('purchase', 'adjustment_in', 'transfer_in', 'production_receipt')
                                THEN 0
                                ELSE sm.quantity
                            END
                        ) AS qty_out
                    FROM stock_movements sm
                    LEFT JOIN sites s ON s.id::text = sm.location::text
                    WHERE sm.entity_type = 'product'
                      AND sm.entity_id = ANY(:entity_keys)
                    GROUP BY sm.location, s.name, s.code
                    ORDER BY balance DESC
                    """
                ),
                {"entity_keys": entity_keys},
            ).mappings().all()

            items = []
            grand_qty = Decimal("0")
            grand_value = Decimal("0")
            for r in rows:
                qty = Decimal(str(r["balance"] or 0))
                value = Decimal(str(r["total_value"] or 0))
                avg_cost = (value / qty) if qty else Decimal("0")
                grand_qty += qty
                grand_value += value
                items.append(
                    {
                        "site_id": str(r["location_id"]) if r["location_id"] else None,
                        "warehouse_name": r["warehouse_name"],
                        "warehouse_code": r["warehouse_code"],
                        "quantity": str(qty),
                        "qty_in": str(Decimal(str(r["qty_in"] or 0))),
                        "qty_out": str(Decimal(str(r["qty_out"] or 0))),
                        "average_cost": str(avg_cost.quantize(Decimal("0.001"))),
                        "total_value": str(value.quantize(Decimal("0.001"))),
                    }
                )

            return ApiResponse(
                success=True,
                message="تم جلب أرصدة المستودعات بنجاح",
                data={
                    "product_id": str(product_row["id"]),
                    "product_code": product_row["code"],
                    "product_name": product_row["name"],
                    "base_unit": product_row["base_unit"],
                    "total_quantity": str(grand_qty),
                    "total_value": str(grand_value.quantize(Decimal("0.001"))),
                    "average_cost": str(
                        (grand_value / grand_qty).quantize(Decimal("0.001"))
                        if grand_qty
                        else Decimal("0")
                    ),
                    "warehouses": items,
                },
            )
    except Exception as e:
        logger.error(f"Error getting warehouse stock: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])
