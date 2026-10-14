# api_routers/manufacturing.py
"""M3.5 Manufacturing (MRP) API — thin HTTP layer over ManufacturingFacade.

Powers the four manufacturing screens (BOM editor, WO board, planning grid,
variance report). Every endpoint delegates to the DB-backed facade
("الدليل = صفّ في القاعدة") — no business logic lives here.
"""

from typing import List, Optional

from fastapi import APIRouter, Depends, Query, status, HTTPException
from pydantic import BaseModel
from sqlalchemy import text

from api_routers.shared import bootstrap, logger, ApiResponse, get_current_user

router = APIRouter(prefix="", tags=["manufacturing"])


# --------------------------------------------------------------------- models
class BomLineIn(BaseModel):
    component_code: str
    quantity_per_unit: float
    waste_percent: float = 0


class CreateBomRequest(BaseModel):
    product_code: str
    lines: List[BomLineIn]
    scrap_percent: float = 0
    bom_code: Optional[str] = None


class CreateWorkOrderRequest(BaseModel):
    bom_code: str
    planned_qty: float
    product_code: Optional[str] = None


class CompleteWorkOrderRequest(BaseModel):
    produced_qty: Optional[float] = None
    scrap_qty: float = 0


class ExplodeRequest(BaseModel):
    product_code: str
    qty: float
    available: Optional[dict] = None


def _facade():
    from core.application.manufacturing.manufacturing_facade import ManufacturingFacade
    return ManufacturingFacade()


def _ok(message, data):
    return ApiResponse(success=True, message=message, data=data)


def _err(e):
    logger.error(f"manufacturing error: {e}")
    raise HTTPException(status_code=400, detail=str(e))


# ------------------------------------------------------------------- BOM CRUD
@router.post("/api/manufacturing/boms", response_model=ApiResponse,
             status_code=status.HTTP_201_CREATED)
async def create_bom(request: CreateBomRequest, current_user: dict = Depends(get_current_user)):
    try:
        f = _facade()
        f.ensure_schema()
        code = f.create_bom(request.product_code,
                            [l.model_dump() for l in request.lines],
                            request.scrap_percent, request.bom_code)
        return _ok("تم إنشاء BOM", {"bom_code": code})
    except Exception as e:
        _err(e)


@router.get("/api/manufacturing/boms", response_model=ApiResponse)
async def list_boms(current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as u:
            boms = u.session.execute(text(
                "SELECT bom_code, product_code, standard_cost, scrap_percent, "
                "status, is_active FROM boms ORDER BY product_code"
            )).mappings().all()
            items = []
            for b in boms:
                lines = u.session.execute(text(
                    "SELECT component_code, quantity_per_unit, waste_percent, "
                    "line_order FROM bom_lines l JOIN boms bb ON bb.id = l.bom_id "
                    "WHERE bb.bom_code = :c ORDER BY line_order"
                ), {"c": b["bom_code"]}).mappings().all()
                items.append({"bom_code": b["bom_code"],
                              "product_code": b["product_code"],
                              "standard_cost": float(b["standard_cost"]),
                              "scrap_percent": float(b["scrap_percent"]),
                              "status": b["status"], "is_active": b["is_active"],
                              "lines": [dict(l) for l in lines]})
        return _ok("تم جلب قوائم المواد", {"items": items})
    except Exception as e:
        _err(e)


@router.get("/api/manufacturing/boms/{bom_code}", response_model=ApiResponse)
async def get_bom(bom_code: str, current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as u:
            b = u.session.execute(text(
                "SELECT bom_code, product_code, standard_cost, scrap_percent "
                "FROM boms WHERE bom_code = :c"
            ), {"c": bom_code}).mappings().first()
            if not b:
                return _err(ValueError(f"BOM {bom_code} not found"))
            lines = u.session.execute(text(
                "SELECT component_code, quantity_per_unit, waste_percent, line_order "
                "FROM bom_lines l JOIN boms bb ON bb.id = l.bom_id "
                "WHERE bb.bom_code = :c ORDER BY line_order"
            ), {"c": bom_code}).mappings().all()
            d = dict(b)
            d["lines"] = [dict(l) for l in lines]
        return _ok("BOM", d)
    except Exception as e:
        _err(e)

# --------------------------------------------------------------------- explode
@router.post("/api/manufacturing/explode", response_model=ApiResponse)
async def explode(request: ExplodeRequest, current_user: dict = Depends(get_current_user)):
    try:
        result = _facade().explode(request.product_code, request.qty, request.available)
        return _ok("تم فكّ قائمة المواد", {"requirements":
                    {k: float(v) for k, v in result.items()}})
    except Exception as e:
        _err(e)


# ---------------------------------------------------------------- work orders
@router.post("/api/manufacturing/work-orders", response_model=ApiResponse,
             status_code=status.HTTP_201_CREATED)
async def create_work_order(request: CreateWorkOrderRequest,
                            current_user: dict = Depends(get_current_user)):
    try:
        wo = _facade().create_work_order(request.bom_code, request.planned_qty,
                                         request.product_code)
        return _ok("تم إنشاء أمر العمل", {"work_order_number": wo})
    except Exception as e:
        _err(e)


@router.get("/api/manufacturing/work-orders", response_model=ApiResponse)
async def list_work_orders(status_filter: Optional[str] = Query(None, alias="status"),
                           current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as u:
            q = ("SELECT work_order_number, product_code, planned_qty, produced_qty, "
                 "scrap_qty, status, priority, std_cost, total_actual_cost, "
                 "scheduled_start, actual_end FROM work_orders")
            params = {}
            if status_filter:
                q += " WHERE status = :st"
                params["st"] = status_filter
            q += " ORDER BY priority, created_at DESC"
            rows = u.session.execute(text(q), params).mappings().all()
            items = []
            for r in rows:
                d = dict(r)
                for k in ("planned_qty", "produced_qty", "scrap_qty", "std_cost",
                          "total_actual_cost"):
                    d[k] = float(d[k]) if d[k] is not None else 0.0
                for k in ("scheduled_start", "actual_end"):
                    d[k] = d[k].isoformat() if d[k] else None
                items.append(d)
        return _ok("أوامر العمل", {"items": items})
    except Exception as e:
        _err(e)


@router.post("/api/manufacturing/work-orders/{wo_number}/release", response_model=ApiResponse)
async def release_work_order(wo_number: str, current_user: dict = Depends(get_current_user)):
    try:
        _facade().release_work_order(wo_number)
        return _ok("تم تحرير أمر العمل", {"work_order_number": wo_number})
    except Exception as e:
        _err(e)


@router.post("/api/manufacturing/work-orders/{wo_number}/start", response_model=ApiResponse)
async def start_work_order(wo_number: str, current_user: dict = Depends(get_current_user)):
    try:
        _facade().start_work_order(wo_number)
        return _ok("بدأ التنفيذ", {"work_order_number": wo_number})
    except Exception as e:
        _err(e)


@router.post("/api/manufacturing/work-orders/{wo_number}/complete", response_model=ApiResponse)
async def complete_work_order(wo_number: str, request: CompleteWorkOrderRequest,
                              current_user: dict = Depends(get_current_user)):
    try:
        res = _facade().complete_work_order(wo_number, request.produced_qty,
                                            request.scrap_qty)
        return _ok("تم إنهاء أمر العمل", res)
    except Exception as e:
        _err(e)


@router.post("/api/manufacturing/work-orders/{wo_number}/cancel", response_model=ApiResponse)
async def cancel_work_order(wo_number: str, current_user: dict = Depends(get_current_user)):
    try:
        _facade().cancel_work_order(wo_number)
        return _ok("تم إلغاء أمر العمل", {"work_order_number": wo_number})
    except Exception as e:
        _err(e)


# ------------------------------------------------------------------- variance
@router.get("/api/manufacturing/variance", response_model=ApiResponse)
async def variance_report(current_user: dict = Depends(get_current_user)):
    try:
        rows = _facade().variance_report()
        out = [{k: (float(v) if not isinstance(v, str) else v)
                for k, v in r.items()} for r in rows]
        return _ok("تقرير الفروقات", {"items": out})
    except Exception as e:
        _err(e)


# ------------------------------------------------------------------- planning
@router.get("/api/manufacturing/planning", response_model=ApiResponse)
async def planning_grid(current_user: dict = Depends(get_current_user)):
    """MRP-lite planning grid: component demand from open work orders vs stock.

    One row per component: required (open WO BOM demand), on hand, shortage
    (max(0, required − on_hand)) — the replenishment signal.
    """
    try:
        with bootstrap.uow() as u:
            rows = u.session.execute(text(
                "WITH open_wo AS ("
                "  SELECT w.bom_id, (w.planned_qty - w.produced_qty) AS remaining "
                "  FROM work_orders w "
                "  WHERE w.status IN ('planned','released','in_progress')"
                "), demand AS ("
                "  SELECT bl.component_code, "
                "         SUM(o.remaining * bl.quantity_per_unit * "
                "             (1 + bl.waste_percent/100)) AS required "
                "  FROM open_wo o JOIN bom_lines bl ON bl.bom_id = o.bom_id "
                "  GROUP BY bl.component_code"
                ") "
                "SELECT d.component_code, d.required, "
                "       COALESCE(p.stock_quantity, 0) AS on_hand, "
                "       COALESCE(p.name, d.component_code) AS product_name, "
                "       GREATEST(d.required - COALESCE(p.stock_quantity, 0), 0) "
                "         AS shortage "
                "FROM demand d LEFT JOIN products p ON p.code = d.component_code "
                "ORDER BY shortage DESC, d.component_code"
            )).mappings().all()
            items = [{"component_code": r["component_code"],
                      "product_name": r["product_name"],
                      "required": float(r["required"]),
                      "on_hand": float(r["on_hand"]),
                      "shortage": float(r["shortage"])} for r in rows]
        return _ok("شبكة التخطيط", {"items": items})
    except Exception as e:
        _err(e)

