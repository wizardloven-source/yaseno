# api_routers/interop.py
"""M3.10 Excel Interop API — thin HTTP layer over InteropFacade.

Import pipeline (upload → map → validate → preview → confirm) backed by
``import_batches`` / ``import_errors``; streaming Excel export via openpyxl;
API token issuance backed by ``api_tokens`` (hash-only storage).

Rule: "الدليل = صفّ في القاعدة" — every endpoint writes/reads real rows; no
business logic lives in the router.
"""

import base64
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, status, HTTPException
from fastapi.responses import StreamingResponse
from pydantic import BaseModel

from api_routers.shared import bootstrap, logger, ApiResponse, get_current_user

router = APIRouter(prefix="", tags=["interop"])


# --------------------------------------------------------------------- models
class CreateBatchIn(BaseModel):
    import_type: str
    file_name: str = "inline"
    rows: List[Dict[str, Any]] = []
    mapping: Optional[Dict[str, Any]] = None


class ValidateIn(BaseModel):
    rows: List[Dict[str, Any]]
    required: List[str]
    numeric: Optional[List[str]] = None
    natural_key: Optional[str] = None
    target: str = "accounts"


class ConfirmIn(BaseModel):
    rows: List[Dict[str, Any]]
    required: List[str]
    natural_key: str = "code"
    target: str = "accounts"


class ExportIn(BaseModel):
    query: str
    headers: List[str]


class TokenIn(BaseModel):
    name: str
    scopes: List[str] = []


def _facade():
    from core.application.interop.interop_facade import InteropFacade
    return InteropFacade()


def _ok(message, data):
    return ApiResponse(success=True, message=message, data=data)


def _err(e):
    logger.error(f"interop error: {e}")
    raise HTTPException(status_code=400, detail=str(e))


# --------------------------------------------------------------------- import
@router.post("/api/interop/batches", response_model=ApiResponse,
             status_code=status.HTTP_201_CREATED)
async def create_batch(request: CreateBatchIn,
                       current_user: dict = Depends(get_current_user)):
    try:
        bid = _facade().create_batch(
            request.import_type, request.file_name,
            row_count=len(request.rows), mapping=request.mapping)
        return _ok("تم إنشاء دفعة الاستيراد", {"batch_id": bid})
    except Exception as e:
        _err(e)


@router.get("/api/interop/batches", response_model=ApiResponse)
async def list_batches(current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as u:
            rows = u.session.execute(__import__("sqlalchemy").text(
                "SELECT id, import_type, file_name, row_count, status, "
                "created_at FROM import_batches ORDER BY created_at DESC"
            )).mappings().all()
            items = []
            for r in rows:
                d = dict(r)
                d["id"] = str(d["id"])
                d["created_at"] = d["created_at"].isoformat() if d["created_at"] else None
                items.append(d)
        return _ok("دفعات الاستيراد", {"items": items})
    except Exception as e:
        _err(e)


@router.post("/api/interop/batches/{batch_id}/validate", response_model=ApiResponse)
async def validate_batch(batch_id: str, request: ValidateIn,
                         current_user: dict = Depends(get_current_user)):
    try:
        res = _facade().validate(
            batch_id, request.rows, request.required,
            numeric=request.numeric, natural_key=request.natural_key,
            target=request.target)
        return _ok("تم التحقق من الدفعة", res)
    except Exception as e:
        _err(e)


@router.post("/api/interop/batches/{batch_id}/preview", response_model=ApiResponse)
async def preview_batch(batch_id: str, request: ValidateIn,
                        current_user: dict = Depends(get_current_user)):
    try:
        res = _facade().preview(batch_id, request.rows, request.required)
        return _ok("معاينة الاستيراد", res)
    except Exception as e:
        _err(e)


@router.post("/api/interop/batches/{batch_id}/confirm", response_model=ApiResponse)
async def confirm_batch(batch_id: str, request: ConfirmIn,
                        current_user: dict = Depends(get_current_user)):
    try:
        res = _facade().confirm(batch_id, request.rows, request.required,
                                natural_key=request.natural_key,
                                target=request.target)
        return _ok("تم تأكيد الاستيراد", res)
    except Exception as e:
        _err(e)


# --------------------------------------------------------------------- export
@router.post("/api/interop/export", response_model=None)
async def export_xlsx(request: ExportIn,
                      current_user: dict = Depends(get_current_user)):
    try:
        facade = _facade()
        rows = facade.export_rows(request.query)
        payload = facade.export_xlsx(request.headers, rows)
        return StreamingResponse(
            __import__("io").BytesIO(payload),
            media_type="application/vnd.openxmlformats-officedocument"
                       ".spreadsheetml.sheet",
            headers={"Content-Disposition": "attachment; filename=export.xlsx"})
    except Exception as e:
        _err(e)


# --------------------------------------------------------------------- tokens
@router.post("/api/interop/tokens", response_model=ApiResponse,
             status_code=status.HTTP_201_CREATED)
async def create_token(request: TokenIn,
                       current_user: dict = Depends(get_current_user)):
    try:
        res = _facade().create_api_token(request.name, request.scopes)
        return _ok("تم إصدار رمز API (احفظه الآن — لا يُعاد عرضه)", res)
    except Exception as e:
        _err(e)
