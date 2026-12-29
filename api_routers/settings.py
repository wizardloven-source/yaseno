"""
Settings Router - Basic Units, Currency, Sites, Centers, Settings, Branches,
Roles & Permissions, Fiscal Periods, Year-end Closing, Notifications, Audit Log, Opening Balances
"""

import uuid
from decimal import Decimal
from datetime import datetime, date, timedelta, time, timezone
from datetime import date as date_type
from typing import List, Optional, Dict, Any

from fastapi import APIRouter, Depends, Query, status, HTTPException
from pydantic import BaseModel, Field, field_validator, model_validator
from fastapi.responses import FileResponse
import subprocess
import os
import shutil
import glob as _glob
from pathlib import Path

from api_routers.shared import bootstrap, logger, ApiResponse, get_current_user, CloseYearRequest
from api_routers.shared.auth_deps import require_permission

router = APIRouter(prefix="", tags=["settings"])


# =============================================================================
# الإعدادات الموسّعة — مفاتيح مسطّحة مرنة (تُخزن في جدول settings)
# =============================================================================
# ملاحظة: التخزين مسطّح (key/value) ولا يتعارض مع أي إعداد قديم.
# أي مفتاح غير معروف يُحفظ أيضاً كما هو، فلا تفقد البيانات عند الترقية.
ADVANCED_SETTINGS_DEFAULTS: Dict[str, Any] = {
    # ── 1) المنشأة والهوية ──────────────────────────────────────
    "company_name_en": "",
    "company_activity": "",
    "company_phone2": "",
    "company_website": "",
    # ── 2) المحاسبة والعملات ───────────────────────────────────
    "accounting_base_currency": "USD",
    "accounting_decimals": "2",
    "acc_cash_account": "",
    "acc_sales_account": "",
    "acc_purchases_account": "",
    "acc_inventory_account": "",
    "acc_customers_account": "",
    "acc_suppliers_account": "",
    "acc_retained_earnings_account": "",
    "acc_fx_diff_account": "",
    "auto_post_invoices": "false",
    "auto_post_vouchers": "false",
    "block_edit_posted": "true",
    "cost_center_required": "false",
    # ── 3) الفواتير والمبيعات ونقاط البيع ──────────────────────
    "inv_prefix": "INV-",
    "inv_start_number": "1",
    "quote_prefix": "QT-",
    "quote_start_number": "1",
    "pay_prefix": "PAY-",
    "pay_start_number": "1",
    "default_payment_type": "cash",
    "allow_price_edit_invoice": "true",
    "allow_price_edit_pos": "false",
    "allow_line_discount": "true",
    "allow_invoice_discount": "true",
    "max_discount_percent": "0",
    "pos_quick_barcode": "true",
    "credit_limit_warning": "true",
    # ── 4) المخزون والمشتريات ──────────────────────────────────
    "inventory_valuation_method": "weighted_average",
    "allow_negative_stock": "false",
    "min_stock_alert": "true",
    "enable_expiry_tracking": "false",
    "enable_batch_tracking": "false",
    "default_warehouse_id": "",
    # ── 5) الضرائب ─────────────────────────────────────────────
    "tax_enabled": "true",
    "tax_default_rate": "15",
    "tax_inclusive_pricing": "false",
    "tax_tiers": [],
    # ── 6) الطباعة والقوالب والتسميات ──────────────────────────
    "print_paper_size": "A4",
    "print_show_logo": "true",
    "print_show_tax_number": "true",
    "print_show_barcode": "false",
    "print_show_signature": "false",
    "print_footer_text": "",
    "print_copies": "1",
    # اسم الطابعة الافتراضية على هذا الجهاز؛ فارغ = طابعة النظام الافتراضية.
    "print_printer_name": "",
    "term_customer": "العميل",
    "term_supplier": "المورد",
    "term_invoice": "فاتورة",
    "term_item": "صنف",
    # ── 7) المساعد الذكي (AI / OpenCode) ──────────────────────
    # السياسة الافتراضية: مجاني حصراً + مسودات فقط. لا شيء يُرحّل تلقائياً.
    "ai_enabled": "true",
    "ai_provider_id": "opencode",
    "ai_default_model": "",
    "ai_binary_path": "",
    "ai_server_url": "http://127.0.0.1:4096",
    "ai_free_models_only": "true",
    "ai_paid_models_enabled": "false",
    "ai_draft_only_mode": "true",
    "ai_auto_connect": "true",
    "ai_share_customers": "true",
    "ai_share_items": "true",
    "ai_share_accounts": "true",
    "ai_share_balances": "false",
    "ai_temperature": "0.15",
    "ai_max_history": "6",
    # ── 8) تحديثات النظام والإصدار (Safe Update Manager) ──────
    # لا رابط مُدخل مسبقاً: النظام يبقى «غير متصل» حتى يضيف العميل رابطه.
    # التحديث لا يمسّ data/ ولا backups/ ولا المرفقات ولا الإعدادات المحلية.
    "sys_update_manifest_url": "",
    "sys_update_auto_check": "true",
    "sys_update_channel": "stable",
    "sys_update_allow_prerelease": "false",
    "sys_update_keep_backups": "5",
    "sys_update_last_checked_at": "",
    "sys_update_last_version": "",
    # ── 9) قالب النشاط الجاهز (Client Setup Presets) ──────────
    # القالب يعدّل هذه المفاتيح كمسودة فقط، والحفظ بالزرّ الواحد المعتمد.
    # لا يمسّ أي مفتاح محميّ (ضرائب/عملة/دليل حسابات/ترقيم/هوية المنشأة).
    "preset_active": "",
    "preset_custom_fields": [],
    "preset_disabled_modules": [],
    "preset_applied_at": "",
}


def _advanced_to_storable(value: Any) -> str:
    """تحويل أي قيمة إعداد إلى نص قابل للتخزين دون فقدان النوع المنطقي."""
    if value is None:
        return ""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (dict, list)):
        import json as _json
        return _json.dumps(value, ensure_ascii=False)
    return str(value)


def _advanced_from_stored(key: str, raw: Any) -> Any:
    """إرجاع القيمة بالشكل المتوقع للواجهة (قائمة/منطقي/نص)."""
    if raw is None:
        raw = ADVANCED_SETTINGS_DEFAULTS.get(key, "")
    if isinstance(raw, (list, dict)):
        return raw
    text = str(raw)
    default = ADVANCED_SETTINGS_DEFAULTS.get(key)
    if isinstance(default, list):
        import json as _json
        try:
            parsed = _json.loads(text) if text.strip() else []
            return parsed if isinstance(parsed, list) else []
        except Exception:
            return []
    return text



# =============================================================================
# PYDANTIC MODELS
# =============================================================================

# ---------- Currency ----------

class CreateCurrencyRequest(BaseModel):
    code: str
    name: str
    symbol: str = ""
    decimal_places: int = 2
    is_base: bool = False


class UpdateCurrencyRequest(BaseModel):
    name: Optional[str] = None
    symbol: Optional[str] = None
    decimal_places: Optional[int] = None
    is_active: Optional[bool] = None
    is_base: Optional[bool] = None
    version: int = 1


class SetExchangeRateRequest(BaseModel):
    to_currency_code: str
    rate: float


# ---------- Sites ----------

class CreateSiteRequest(BaseModel):
    code: str
    name: str
    site_type: str = "general"
    street: Optional[str] = None
    city: Optional[str] = None
    country: str = "LB"
    phone: Optional[str] = None
    mobile: Optional[str] = None
    email: Optional[str] = None
    contact_person: Optional[str] = None
    notes: Optional[str] = None
    is_default: bool = False


class UpdateSiteRequest(BaseModel):
    name: Optional[str] = None
    site_type: Optional[str] = None
    street: Optional[str] = None
    city: Optional[str] = None
    country: Optional[str] = None
    phone: Optional[str] = None
    mobile: Optional[str] = None
    email: Optional[str] = None
    contact_person: Optional[str] = None
    notes: Optional[str] = None
    is_active: Optional[bool] = None
    version: int = 1


# ---------- Centers ----------

class CreateCenterRequest(BaseModel):
    code: str
    name: str
    center_type: str
    parent_code: Optional[str] = None
    manager_id: Optional[str] = None
    manager_name: Optional[str] = None
    department: Optional[str] = None
    budget_amount: Optional[Decimal] = None
    budget_currency: str = "USD"
    description: Optional[str] = None


class UpdateCenterRequest(BaseModel):
    version: int
    name: Optional[str] = None
    center_type: Optional[str] = None
    parent_code: Optional[str] = None
    manager_id: Optional[str] = None
    manager_name: Optional[str] = None
    department: Optional[str] = None
    budget_amount: Optional[Decimal] = None
    budget_currency: Optional[str] = None
    description: Optional[str] = None
    notes: Optional[str] = None
    tags: Optional[List[str]] = None


class CreateAllocationRequest(BaseModel):
    source_center_code: str
    target_center_codes: List[str]
    amount: Decimal
    period_start: date
    period_end: date
    method: str = "equal"
    percentage: Optional[Decimal] = None
    fixed_amount: Optional[Decimal] = None
    weights: Optional[Dict[str, Decimal]] = None
    description: Optional[str] = None


# ---------- Settings ----------

class UpdateUiSettingsRequest(BaseModel):
    theme: Optional[str] = None
    language: Optional[str] = None
    font_size: Optional[int] = None
    font_family: Optional[str] = None
    animations_enabled: Optional[bool] = None
    animation_speed: Optional[int] = None
    sidebar_collapsed: Optional[bool] = None
    recent_items_count: Optional[int] = None
    confirm_before_close: Optional[bool] = None
    show_tooltips: Optional[bool] = None
    show_status_bar: Optional[bool] = None
    auto_save_interval: Optional[int] = None


class UpdateAllSettingsRequest(BaseModel):
    ui: Optional[Dict[str, Any]] = None
    invoicing: Optional[Dict[str, Any]] = None
    purchasing: Optional[Dict[str, Any]] = None
    products: Optional[Dict[str, Any]] = None
    customers: Optional[Dict[str, Any]] = None
    suppliers: Optional[Dict[str, Any]] = None
    users: Optional[Dict[str, Any]] = None
    notifications: Optional[Dict[str, Any]] = None
    printer: Optional[Dict[str, Any]] = None
    backup: Optional[Dict[str, Any]] = None

    # الإعدادات الموسّعة المسطّحة (7 تبويبات) — تُحفظ كما هي دون فقدان أي مفتاح
    advanced: Optional[Dict[str, Any]] = None

    # بيانات الشركة (تُخزن كمفاتيح مسطحة في فئة system)
    company_name: Optional[str] = None
    company_logo: Optional[str] = None
    company_address: Optional[str] = None
    company_city: Optional[str] = None
    company_country: Optional[str] = None
    company_phone: Optional[str] = None
    company_email: Optional[str] = None
    commercial_registration: Optional[str] = None
    tax_number: Optional[str] = None
    fiscal_year_start_month: Optional[int] = None
    multi_currency_enabled: Optional[bool] = None
    company_name_en: Optional[str] = None
    company_activity: Optional[str] = None
    company_phone2: Optional[str] = None
    company_website: Optional[str] = None


# ---------- Customer Branches ----------

class CreateBranchRequest(BaseModel):
    code: str
    name: str
    customer_name: str
    customer_code: str = ""
    street: Optional[str] = None
    city: Optional[str] = None
    country: str = "LB"
    postal_code: Optional[str] = None
    email: Optional[str] = None
    phone: Optional[str] = None
    mobile: Optional[str] = None
    contact_person: Optional[str] = None
    latitude: Optional[float] = None
    longitude: Optional[float] = None
    tax_number: Optional[str] = None
    is_default: bool = False
    notes: Optional[str] = None
    working_hours: Optional[str] = None
    branch_type: str = "store"


class UpdateBranchRequest(BaseModel):
    version: int
    name: Optional[str] = None
    street: Optional[str] = None
    city: Optional[str] = None
    country: Optional[str] = None
    postal_code: Optional[str] = None
    email: Optional[str] = None
    phone: Optional[str] = None
    mobile: Optional[str] = None
    contact_person: Optional[str] = None
    latitude: Optional[float] = None
    longitude: Optional[float] = None
    tax_number: Optional[str] = None
    is_default: Optional[bool] = None
    notes: Optional[str] = None
    working_hours: Optional[str] = None
    branch_type: Optional[str] = None
    status: Optional[str] = None


class SetDefaultBranchRequest(BaseModel):
    customer_id: str


# ---------- Roles & Permissions ----------

class CreateRoleRequest(BaseModel):
    name: str = Field(..., min_length=1, max_length=50)
    display_name: Optional[str] = None
    description: Optional[str] = None
    is_admin: bool = False
    permission_ids: List[str] = []


class UpdateRoleRequest(BaseModel):
    display_name: Optional[str] = None
    description: Optional[str] = None
    is_admin: Optional[bool] = None
    permission_ids: Optional[List[str]] = None


# ---------- Fiscal Periods ----------

class CreatePeriodRequest(BaseModel):
    name: str = Field(..., min_length=1, max_length=100)
    start_date: str = Field(..., description="YYYY-MM-DD")
    end_date: str = Field(..., description="YYYY-MM-DD")
    # fiscal_periods.period_type exists and the domain command accepts it (commands.py:293).
    # This API model omitted it, so the value the client sent was dropped on arrival.
    period_type: str = "month"


# ---------- Year-end Closing ----------

# P1-6: النموذج CloseYearRequest يُستورد من api_routers/shared/models.py
# (يقبل closing_account_code و retained_earnings_code معاً) — لا تعريف مكرر هنا.


# ---------- Opening Balances ----------

class OpeningBalanceLineRequest(BaseModel):
    account_code: str = Field(..., min_length=3, max_length=20)
    debit: Decimal = Field(Decimal("0"), ge=0)
    credit: Decimal = Field(Decimal("0"), ge=0)
    currency: Optional[str] = None

    @field_validator("credit")
    @classmethod
    def _validate_ob_side(cls, v, info):
        debit = info.data.get("debit", Decimal("0"))
        if debit > 0 and v > 0:
            raise ValueError("لا يمكن أن يكون هناك مدين ودائن في نفس الوقت")
        if debit == 0 and v == 0:
            raise ValueError("يجب أن يكون هناك مدين أو دائن")
        return v


class OpeningBalancesRequest(BaseModel):
    opening_date: date_type
    lines: List[OpeningBalanceLineRequest] = Field(..., min_length=1)
    notes: Optional[str] = None

    @model_validator(mode="after")
    def _validate_ob_balanced(self) -> 'OpeningBalancesRequest':
        # P0-2: عملة واحدة لكل الأسطر (أو الضمني USD) — الخلط يُرفض صراحةً قبل
        # الوصول إلى مسار الإنشاء، فلا يُنشأ قيد بعملتين مختلفتين على الإطلاق.
        currency = _resolve_opening_currency(self.lines)
        totals: Dict[str, tuple] = {}
        for line in self.lines:
            code = _ob_line_currency(line) or currency
            debit, credit = totals.get(code, (Decimal("0"), Decimal("0")))
            totals[code] = (debit + line.debit, credit + line.credit)
        unbalanced = {code: pair for code, pair in totals.items() if pair[0] != pair[1]}
        if unbalanced:
            details = "; ".join(
                f"{code}: مدين {debit}, دائن {credit}"
                for code, (debit, credit) in sorted(unbalanced.items())
            )
            raise ValueError(f"الأرصدة الافتتاحية غير متوازنة. {details}")
        return self


# =============================================================================
# HELPER FUNCTIONS
# =============================================================================

def _extract_entry_id(result):
    if result is None:
        return None
    if hasattr(result, "id"):
        return str(result.id)
    if isinstance(result, dict):
        return result.get("id")
    return None


def _find_opening_offset_account(uow):
    from sqlalchemy import text
    row = uow.session.execute(text(
        "SELECT code FROM accounts "
        "WHERE lower(name) LIKE '%opening%' OR name LIKE '%افتتاح%' OR name LIKE '%الافتتاحي%' "
        "ORDER BY code LIMIT 1"
    )).scalar()
    if row:
        return str(row)
    row = uow.session.execute(text(
        "SELECT code FROM accounts WHERE account_type = 'equity' AND is_active = TRUE ORDER BY code LIMIT 1"
    )).scalar()
    if row:
        return str(row)
    return None


def _ob_line_currency(line) -> Optional[str]:
    """عملة السطر مُطبَّعة (أو None إن لم تُحدَّد)."""
    code = (line.currency or "").strip().upper()
    return code or None


def _resolve_opening_currency(lines) -> str:
    """P0-2: عملة واحدة موحَّدة لكل أسطر الأرصدة الافتتاحية.

    - كل الأسطر بلا عملة  -> USD (السلوك القديم محفوظ).
    - سطر بلا عملة مع آخر محدد -> يرث العملة المحددة (توحيد لا خلط).
    - عملتان مختلفتان أو رمز بطول غير 3 -> ValueError (ترجَم إلى 422).
    """
    currencies = set()
    for line in lines:
        code = _ob_line_currency(line)
        if not code:
            continue
        if len(code) != 3:
            raise ValueError(
                f"رمز العملة غير صالح: '{line.currency}' — يجب أن يتكون من 3 أحرف"
            )
        currencies.add(code)
    if len(currencies) > 1:
        raise ValueError(
            "لا يمكن خلط العملات في الأرصدة الافتتاحية: "
            + ", ".join(sorted(currencies))
        )
    if currencies:
        return currencies.pop()
    return "USD"


def _build_opening_balance_lines(request_lines, offset_code: str, currency: str):
    """بناء أسطر القيد كاملةً بعملة واحدة — بما فيها سطر الوساطة."""
    from core.domain.accounting.entities import JournalLine
    from core.domain.shared.value_objects import AccountCode, Money

    zero = lambda: Money(Decimal("0"), currency)
    lines = []
    total_debit = Decimal("0")
    total_credit = Decimal("0")
    for line in request_lines:
        if line.debit > 0:
            lines.append(JournalLine(
                account_code=AccountCode(line.account_code),
                debit=Money(Decimal(line.debit), currency),
                credit=zero(),
            ))
            total_debit += Decimal(line.debit)
        if line.credit > 0:
            lines.append(JournalLine(
                account_code=AccountCode(line.account_code),
                debit=zero(),
                credit=Money(Decimal(line.credit), currency),
            ))
            total_credit += Decimal(line.credit)
    # سطر الوساطة يُضاف **بمقدار الفرق الصافي فقط** وبالعملة نفسها (P0-2).
    # (الطلب المتوازن لا يُنتج سطر وساطة إطلاقاً — لا سطرَي وساطة متساويَين
    #  يُلغيان بعضهما؛ فذلك كان يُنتج مديناً على حساب equity يرفضه المدقّق.)
    if total_debit > total_credit:
        lines.append(JournalLine(
            account_code=AccountCode(offset_code),
            debit=zero(),
            credit=Money(total_debit - total_credit, currency),
        ))
    elif total_credit > total_debit:
        lines.append(JournalLine(
            account_code=AccountCode(offset_code),
            debit=Money(total_credit - total_debit, currency),
            credit=zero(),
        ))
    return lines


def _opening_posting_status(message: str) -> int:
    """تصنيف فشل الترحيل: تعارض حالة (409) مقابل بيانات غير صالحة (422)."""
    text = (message or "").lower()
    conflict_markers = (
        "already posted",
        "closed",
        "fiscal",
        "period",
        "duplicate",
        "unique",
    )
    if any(marker in text for marker in conflict_markers):
        return status.HTTP_409_CONFLICT
    return status.HTTP_422_UNPROCESSABLE_ENTITY


# =============================================================================
# 13. BASIC UNITS - Currency, Sites, Centers, Settings, Branches
# =============================================================================


# =============================================================================
# CURRENCY ENDPOINTS - نقاط نهاية العملات
# =============================================================================

@router.post("/api/currency", response_model=ApiResponse)
async def create_currency(
    request: CreateCurrencyRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_currencies"),
):
    try:
        from core.application.currency.commands import CreateCurrencyCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = CreateCurrencyCommand(
            code=request.code,
            name=request.name,
            symbol=request.symbol,
            decimal_places=request.decimal_places,
            is_base=request.is_base,
            created_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إنشاء العملة بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error creating currency: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/currency", response_model=ApiResponse)
async def list_currencies(
    include_inactive: bool = Query(False),
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.currency.commands import ListCurrenciesQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        items = query_bus.dispatch(ListCurrenciesQuery(
            include_inactive=include_inactive, limit=limit, offset=offset)) or []
        return ApiResponse(success=True, message="تم جلب العملات بنجاح",
                           data={'items': jsonable_encoder(items), 'total': len(items)})
    except Exception as e:
        logger.error(f"Error listing currencies: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/currency/base", response_model=ApiResponse)
async def get_base_currency(current_user: dict = Depends(get_current_user)):
    try:
        from core.application.currency.commands import GetBaseCurrencyQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        dto = query_bus.dispatch(GetBaseCurrencyQuery())
        return ApiResponse(success=True, message="تم جلب العملة الأساسية بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error getting base currency: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/currency/by-code/{code}", response_model=ApiResponse)
async def get_currency_by_code(
    code: str,
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.currency.commands import GetCurrencyByCodeQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        dto = query_bus.dispatch(GetCurrencyByCodeQuery(code=code))
        return ApiResponse(success=True, message="تم جلب العملة بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error getting currency by code: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/currency/exchange-rate", response_model=ApiResponse)
async def get_exchange_rate(
    from_currency_code: str = Query(...),
    to_currency_code: str = Query(...),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.currency.commands import GetExchangeRateQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        dto = query_bus.dispatch(GetExchangeRateQuery(
            from_currency_code=from_currency_code, to_currency_code=to_currency_code))
        return ApiResponse(success=True, message="تم جلب سعر الصرف بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error getting exchange rate: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/currency/{currency_id}", response_model=ApiResponse)
async def get_currency(
    currency_id: str,
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.currency.commands import GetCurrencyQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        dto = query_bus.dispatch(GetCurrencyQuery(currency_id=uuid.UUID(currency_id)))
        return ApiResponse(success=True, message="تم جلب العملة بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error getting currency: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/currency/{currency_id}", response_model=ApiResponse)
async def update_currency(
    currency_id: str,
    request: UpdateCurrencyRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_currencies"),
):
    try:
        from core.application.currency.commands import UpdateCurrencyCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = UpdateCurrencyCommand(
            currency_id=uuid.UUID(currency_id),
            name=request.name,
            symbol=request.symbol,
            decimal_places=request.decimal_places,
            is_active=request.is_active,
            is_base=request.is_base,
            version=request.version,
            updated_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم تحديث العملة بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error updating currency: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete("/api/currency/{currency_id}", response_model=ApiResponse)
async def delete_currency(
    currency_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_currencies"),
):
    try:
        from core.application.currency.commands import DeleteCurrencyCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        result = command_bus.dispatch(DeleteCurrencyCommand(
            currency_id=uuid.UUID(currency_id), deleted_by=current_user["username"]))
        return ApiResponse(success=True, message="تم حذف العملة بنجاح", data=jsonable_encoder(result))
    except Exception as e:
        logger.error(f"Error deleting currency: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/currency/{currency_id}/base", response_model=ApiResponse)
async def set_base_currency(
    currency_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_currencies"),
):
    try:
        from core.application.currency.commands import SetBaseCurrencyCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(SetBaseCurrencyCommand(
            currency_id=uuid.UUID(currency_id), set_by=current_user["username"]))
        return ApiResponse(success=True, message="تم تعيين العملة الأساسية بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error setting base currency: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/currency/{currency_id}/exchange-rate", response_model=ApiResponse)
async def set_exchange_rate(
    currency_id: str,
    request: SetExchangeRateRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_currencies"),
):
    try:
        from core.application.currency.commands import SetExchangeRateCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(SetExchangeRateCommand(
            from_currency_id=uuid.UUID(currency_id),
            to_currency_code=request.to_currency_code,
            rate=request.rate,
            updated_by=current_user["username"],
        ))
        return ApiResponse(success=True, message="تم تعيين سعر الصرف بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error setting exchange rate: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# SITES ENDPOINTS - نقاط نهاية المواقع
# =============================================================================

@router.post("/api/sites", response_model=ApiResponse)
async def create_site(
    request: CreateSiteRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_sites"),
):
    try:
        from core.application.sites.commands import CreateSiteCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = CreateSiteCommand(
            code=request.code,
            name=request.name,
            site_type=request.site_type,
            street=request.street,
            city=request.city,
            country=request.country,
            phone=request.phone,
            mobile=request.mobile,
            email=request.email,
            contact_person=request.contact_person,
            notes=request.notes,
            is_default=request.is_default,
            created_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إنشاء الموقع بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error creating site: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/sites", response_model=ApiResponse)
async def list_sites(
    site_type: Optional[str] = Query(None),
    include_inactive: bool = Query(False),
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.sites.commands import ListSitesQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        items = query_bus.dispatch(ListSitesQuery(
            site_type=site_type, include_inactive=include_inactive, limit=limit, offset=offset)) or []
        return ApiResponse(success=True, message="تم جلب المواقع بنجاح",
                           data={'items': jsonable_encoder(items), 'total': len(items)})
    except Exception as e:
        logger.error(f"Error listing sites: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/sites/default", response_model=ApiResponse)
async def get_default_site(current_user: dict = Depends(get_current_user)):
    try:
        from core.application.sites.commands import GetDefaultSiteQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        dto = query_bus.dispatch(GetDefaultSiteQuery())
        return ApiResponse(success=True, message="تم جلب الموقع الافتراضي بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error getting default site: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/sites/search", response_model=ApiResponse)
async def search_sites(
    q: str = Query(...),
    limit: int = Query(50, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.sites.commands import SearchSitesQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        items = query_bus.dispatch(SearchSitesQuery(search_text=q, limit=limit, offset=offset)) or []
        return ApiResponse(success=True, message="تم البحث عن المواقع بنجاح",
                           data={'items': jsonable_encoder(items), 'total': len(items)})
    except Exception as e:
        logger.error(f"Error searching sites: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/sites/combo", response_model=ApiResponse)
async def get_sites_for_combo(
    include_inactive: bool = Query(False),
    limit: int = Query(1000, ge=1, le=5000),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.sites.commands import GetSitesForComboQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        items = query_bus.dispatch(GetSitesForComboQuery(
            include_inactive=include_inactive, limit=limit)) or []
        return ApiResponse(success=True, message="تم جلب المواقع للقوائم بنجاح", data=jsonable_encoder(items))
    except Exception as e:
        logger.error(f"Error getting sites for combo: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/sites/{site_id}/statistics", response_model=ApiResponse)
async def get_site_statistics(
    site_id: str,
    from_date: Optional[date] = Query(None),
    to_date: Optional[date] = Query(None),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.sites.commands import GetSiteStatisticsQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        stats = query_bus.dispatch(GetSiteStatisticsQuery(
            site_id=uuid.UUID(site_id), from_date=from_date, to_date=to_date))
        return ApiResponse(success=True, message="تم جلب إحصائيات الموقع بنجاح", data=jsonable_encoder(stats))
    except Exception as e:
        logger.error(f"Error getting site statistics: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/sites/{site_id}", response_model=ApiResponse)
async def get_site(
    site_id: str,
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.sites.commands import GetSiteQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        dto = query_bus.dispatch(GetSiteQuery(site_id=uuid.UUID(site_id)))
        return ApiResponse(success=True, message="تم جلب الموقع بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error getting site: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/sites/{site_id}", response_model=ApiResponse)
async def update_site(
    site_id: str,
    request: UpdateSiteRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_sites"),
):
    try:
        from core.application.sites.commands import UpdateSiteCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = UpdateSiteCommand(
            site_id=uuid.UUID(site_id),
            name=request.name,
            site_type=request.site_type,
            street=request.street,
            city=request.city,
            country=request.country,
            phone=request.phone,
            mobile=request.mobile,
            email=request.email,
            contact_person=request.contact_person,
            notes=request.notes,
            is_active=request.is_active,
            version=request.version,
            updated_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم تحديث الموقع بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error updating site: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete("/api/sites/{site_id}", response_model=ApiResponse)
async def delete_site(
    site_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_sites"),
):
    try:
        from core.application.sites.commands import DeleteSiteCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        result = command_bus.dispatch(DeleteSiteCommand(
            site_id=uuid.UUID(site_id), deleted_by=current_user["username"]))
        return ApiResponse(success=True, message="تم حذف الموقع بنجاح", data=jsonable_encoder(result))
    except Exception as e:
        logger.error(f"Error deleting site: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/sites/{site_id}/default", response_model=ApiResponse)
async def set_default_site(
    site_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_sites"),
):
    try:
        from core.application.sites.commands import SetDefaultSiteCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(SetDefaultSiteCommand(
            site_id=uuid.UUID(site_id), set_by=current_user["username"]))
        return ApiResponse(success=True, message="تم تعيين الموقع الافتراضي بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error setting default site: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# CENTERS ENDPOINTS - نقاط نهاية مراكز التكلفة
# =============================================================================

@router.post("/api/centers", response_model=ApiResponse)
async def create_center(
    request: CreateCenterRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_centers"),
):
    try:
        from core.application.centers.commands import CreateCenterCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = CreateCenterCommand(
            code=request.code,
            name=request.name,
            center_type=request.center_type,
            parent_code=request.parent_code,
            manager_id=request.manager_id,
            manager_name=request.manager_name,
            department=request.department,
            budget_amount=request.budget_amount,
            budget_currency=request.budget_currency,
            description=request.description,
            created_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إنشاء المركز بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error creating center: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/centers", response_model=ApiResponse)
async def list_centers(
    center_type: Optional[str] = Query(None),
    status: Optional[str] = Query(None),
    parent_code: Optional[str] = Query(None),
    include_inactive: bool = Query(False),
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.centers.commands import ListCentersQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        items = query_bus.dispatch(ListCentersQuery(
            center_type=center_type, status=status, parent_code=parent_code,
            include_inactive=include_inactive, limit=limit, offset=offset)) or []
        return ApiResponse(success=True, message="تم جلب المراكز بنجاح",
                           data={'items': jsonable_encoder(items), 'total': len(items)})
    except Exception as e:
        logger.error(f"Error listing centers: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/centers/tree", response_model=ApiResponse)
async def get_center_tree(
    root_code: Optional[str] = Query(None),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.centers.commands import GetCenterTreeQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        tree = query_bus.dispatch(GetCenterTreeQuery(root_code=root_code)) or []
        return ApiResponse(success=True, message="تم جلب شجرة المراكز بنجاح", data=jsonable_encoder(tree))
    except Exception as e:
        logger.error(f"Error getting center tree: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/centers/{center_code}/summary", response_model=ApiResponse)
async def get_center_summary(
    center_code: str,
    from_date: date = Query(...),
    to_date: date = Query(...),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.centers.commands import GetCenterSummaryQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        summary = query_bus.dispatch(GetCenterSummaryQuery(
            center_code=center_code, from_date=from_date, to_date=to_date))
        return ApiResponse(success=True, message="تم جلب ملخص المركز بنجاح", data=jsonable_encoder(summary))
    except Exception as e:
        logger.error(f"Error getting center summary: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/centers/{center_id}", response_model=ApiResponse)
async def get_center(
    center_id: str,
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.centers.commands import GetCenterQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        dto = query_bus.dispatch(GetCenterQuery(center_id=center_id))
        return ApiResponse(success=True, message="تم جلب المركز بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error getting center: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/centers/{center_id}", response_model=ApiResponse)
async def update_center(
    center_id: str,
    request: UpdateCenterRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_centers"),
):
    try:
        from core.application.centers.commands import UpdateCenterCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = UpdateCenterCommand(
            center_id=center_id,
            version=request.version,
            name=request.name,
            center_type=request.center_type,
            parent_code=request.parent_code,
            manager_id=request.manager_id,
            manager_name=request.manager_name,
            department=request.department,
            budget_amount=request.budget_amount,
            budget_currency=request.budget_currency,
            description=request.description,
            notes=request.notes,
            tags=request.tags,
            updated_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم تحديث المركز بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error updating center: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete("/api/centers/{center_id}", response_model=ApiResponse)
async def delete_center(
    center_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_centers"),
):
    try:
        from core.application.centers.commands import DeleteCenterCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        result = command_bus.dispatch(DeleteCenterCommand(
            center_id=center_id, deleted_by=current_user["username"]))
        return ApiResponse(success=True, message="تم حذف المركز بنجاح", data=jsonable_encoder(result))
    except Exception as e:
        logger.error(f"Error deleting center: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/centers/{center_id}/activate", response_model=ApiResponse)
async def activate_center(
    center_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_centers"),
):
    try:
        from core.application.centers.commands import ActivateCenterCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(ActivateCenterCommand(
            center_id=center_id, activated_by=current_user["username"]))
        return ApiResponse(success=True, message="تم تفعيل المركز بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error activating center: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/centers/{center_id}/suspend", response_model=ApiResponse)
async def suspend_center(
    center_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_centers"),
):
    try:
        from core.application.centers.commands import SuspendCenterCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(SuspendCenterCommand(
            center_id=center_id, suspended_by=current_user["username"]))
        return ApiResponse(success=True, message="تم تعليق المركز بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error suspending center: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/centers/{center_id}/close", response_model=ApiResponse)
async def close_center(
    center_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_centers"),
):
    try:
        from core.application.centers.commands import CloseCenterCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(CloseCenterCommand(
            center_id=center_id, closed_by=current_user["username"]))
        return ApiResponse(success=True, message="تم إغلاق المركز بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error closing center: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/centers/allocations", response_model=ApiResponse)
async def create_allocation(
    request: CreateAllocationRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_centers"),
):
    try:
        from core.application.centers.commands import CreateAllocationCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = CreateAllocationCommand(
            source_center_code=request.source_center_code,
            target_center_codes=request.target_center_codes,
            amount=request.amount,
            period_start=request.period_start,
            period_end=request.period_end,
            method=request.method,
            percentage=request.percentage,
            fixed_amount=request.fixed_amount,
            weights=request.weights,
            description=request.description,
            created_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إنشاء التوزيع بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error creating allocation: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/centers/allocations/{allocation_id}/post", response_model=ApiResponse)
async def post_allocation(
    allocation_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_centers"),
):
    try:
        from core.application.centers.commands import PostAllocationCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(PostAllocationCommand(
            allocation_id=allocation_id, posted_by=current_user["username"]))
        return ApiResponse(success=True, message="تم ترحيل التوزيع بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error posting allocation: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# SETTINGS ENDPOINTS - نقاط نهاية الإعدادات
# =============================================================================

@router.get("/api/settings", response_model=ApiResponse)
async def get_settings(current_user: dict = Depends(get_current_user)):
    try:
        from core.application.settings.commands import GetSettingsQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        data = query_bus.dispatch(GetSettingsQuery())

        # إضافة بيانات الشركة المخزنة كمسطحة (متوافقة مع تطبيق الإعدادات)
        if isinstance(data, dict):
            from core.infrastructure.db.postgres.settings_repository import SettingsRepository
            saved = SettingsRepository().get_all(category="system")
            data["company_name"] = saved.get("company_name", "")
            data["company_logo"] = saved.get("company_logo", "")
            data["company_address"] = saved.get("company_address", "")
            data["company_city"] = saved.get("company_city", "")
            data["company_country"] = saved.get("company_country", "LB")
            data["company_phone"] = saved.get("company_phone", "")
            data["company_email"] = saved.get("company_email", "")
            data["commercial_registration"] = saved.get("commercial_registration", "")
            data["tax_number"] = saved.get("tax_number", "")
            data["fiscal_year_start_month"] = saved.get("fiscal_year_start_month", "1")
            data["multi_currency_enabled"] = saved.get("multi_currency_enabled", "false")

            # الإعدادات الموسّعة (7 تبويبات): تُعاد كقاموس مسطّح داخل data["advanced"]
            stored_all = SettingsRepository().get_all(category="advanced")
            advanced: Dict[str, Any] = {}
            for key, default in ADVANCED_SETTINGS_DEFAULTS.items():
                advanced[key] = _advanced_from_stored(key, stored_all.get(key, default))
            # أي مفتاح إضافي محفوظ مسبقاً يُعاد كما هو (لا تفقد البيانات)
            for key, raw in stored_all.items():
                if key not in advanced:
                    advanced[key] = _advanced_from_stored(key, raw)
            data["advanced"] = advanced

            # مرايا مسطّحة للتوافق مع القراءات القديمة لبيانات المنشأة
            data["company_name_en"] = advanced.get("company_name_en", "")
            data["company_activity"] = advanced.get("company_activity", "")
            data["company_phone2"] = advanced.get("company_phone2", "")
            data["company_website"] = advanced.get("company_website", "")

        return ApiResponse(success=True, message="تم جلب الإعدادات بنجاح", data=jsonable_encoder(data))
    except Exception as e:
        logger.error(f"Error getting settings: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/settings/ui", response_model=ApiResponse)
async def get_ui_settings(current_user: dict = Depends(get_current_user)):
    try:
        from core.application.settings.commands import GetUiSettingsQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        data = query_bus.dispatch(GetUiSettingsQuery())
        return ApiResponse(success=True, message="تم جلب إعدادات الواجهة بنجاح", data=jsonable_encoder(data))
    except Exception as e:
        logger.error(f"Error getting UI settings: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/settings/ui", response_model=ApiResponse)
async def update_ui_settings(
    request: UpdateUiSettingsRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.update_settings"),
):
    try:
        from core.application.settings.commands import UpdateUiSettingsCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = UpdateUiSettingsCommand(
            theme=request.theme,
            language=request.language,
            font_size=request.font_size,
            font_family=request.font_family,
            animations_enabled=request.animations_enabled,
            animation_speed=request.animation_speed,
            sidebar_collapsed=request.sidebar_collapsed,
            recent_items_count=request.recent_items_count,
            confirm_before_close=request.confirm_before_close,
            show_tooltips=request.show_tooltips,
            show_status_bar=request.show_status_bar,
            auto_save_interval=request.auto_save_interval,
            updated_by=current_user["username"],
        )
        result = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم تحديث إعدادات الواجهة بنجاح", data=jsonable_encoder(result))
    except Exception as e:
        logger.error(f"Error updating UI settings: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/settings", response_model=ApiResponse)
async def update_all_settings(
    request: UpdateAllSettingsRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.update_settings"),
):
    try:
        from core.application.settings.commands import UpdateAllSettingsCommand
        from fastapi.encoders import jsonable_encoder
        from core.infrastructure.db.postgres.settings_repository import SettingsRepository

        repo = SettingsRepository()

        # ── 1) حفظ بيانات المنشأة والإعدادات الموسّعة أولاً ─────────────
        # (حتى لو تعذّر مسار الـ command bus لا تضيع إعدادات التبويبات الجديدة)
        company_data = {
            "company_name": request.company_name,
            "company_logo": request.company_logo,
            "company_address": request.company_address,
            "company_city": request.company_city,
            "company_country": request.company_country,
            "company_phone": request.company_phone,
            "company_email": request.company_email,
            "commercial_registration": request.commercial_registration,
            "tax_number": request.tax_number,
        }
        company_data.update({
            "company_name_en": request.company_name_en,
            "company_activity": request.company_activity,
            "company_phone2": request.company_phone2,
            "company_website": request.company_website,
        })
        company_data = {k: v for k, v in company_data.items() if v is not None}
        if request.fiscal_year_start_month is not None:
            company_data["fiscal_year_start_month"] = str(request.fiscal_year_start_month)
        if request.multi_currency_enabled is not None:
            company_data["multi_currency_enabled"] = "true" if request.multi_currency_enabled else "false"
        if company_data:
            repo.set_bulk(company_data, category="system")

        saved_advanced = 0
        if request.advanced:
            advanced_data: Dict[str, str] = {}
            for key, value in request.advanced.items():
                if not isinstance(key, str) or not key.strip():
                    continue
                advanced_data[key.strip()] = _advanced_to_storable(value)
            if advanced_data:
                saved_advanced = repo.set_bulk(advanced_data, category="advanced")

        # ── 2) تحديث فئات الإعدادات القديمة (اختياري/متوافق للخلف) ──────
        command_error: Optional[str] = None
        result: Any = {"advanced_saved": saved_advanced}
        sections = [
            request.ui, request.invoicing, request.purchasing, request.products,
            request.customers, request.suppliers, request.users,
            request.notifications, request.printer, request.backup,
        ]
        if any(s for s in sections):
            try:
                command_bus = bootstrap.container.resolve("command_bus")
                command = UpdateAllSettingsCommand(
                    ui=request.ui,
                    invoicing=request.invoicing,
                    purchasing=request.purchasing,
                    products=request.products,
                    customers=request.customers,
                    suppliers=request.suppliers,
                    users=request.users,
                    notifications=request.notifications,
                    printer=request.printer,
                    backup=request.backup,
                    updated_by=current_user["username"],
                )
                result = command_bus.dispatch(command)
            except Exception as ce:
                command_error = str(ce)
                logger.warning(f"Settings sections update failed (advanced still saved): {ce}")

        message = "تم تحديث الإعدادات بنجاح"
        if command_error:
            message = "تم حفظ الإعدادات الأساسية، وتعذّر تحديث بعض الفئات القديمة"
        return ApiResponse(success=True, message=message, data=jsonable_encoder(result))
    except Exception as e:
        logger.error(f"Error updating all settings: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# CUSTOMER BRANCHES ENDPOINTS - نقاط نهاية فروع العملاء
# =============================================================================

@router.post("/api/customers/{customer_id}/branches", response_model=ApiResponse)
async def create_customer_branch(
    customer_id: str,
    request: CreateBranchRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("customers.create_customer"),
):
    try:
        from core.application.customer_branch.commands import CreateBranchCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = CreateBranchCommand(
            code=request.code,
            name=request.name,
            customer_id=customer_id,
            customer_name=request.customer_name,
            customer_code=request.customer_code,
            street=request.street,
            city=request.city,
            country=request.country,
            postal_code=request.postal_code,
            email=request.email,
            phone=request.phone,
            mobile=request.mobile,
            contact_person=request.contact_person,
            latitude=request.latitude,
            longitude=request.longitude,
            tax_number=request.tax_number,
            is_default=request.is_default,
            notes=request.notes,
            working_hours=request.working_hours,
            branch_type=request.branch_type,
            created_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم إنشاء فرع العميل بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error creating customer branch: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/branches", response_model=ApiResponse)
async def list_branches(
    customer_id: Optional[str] = Query(None),
    status: Optional[str] = Query(None),
    include_deleted: bool = Query(False),
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.customer_branch.queries import ListBranchesQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        result = query_bus.dispatch(ListBranchesQuery(
            customer_id=customer_id, status=status,
            include_deleted=include_deleted, limit=limit, offset=offset))
        data = jsonable_encoder(result)
        if isinstance(data, dict):
            items = data.get('branches') or data.get('items') or []
            total = data.get('total_count', len(items) if isinstance(items, list) else None)
        else:
            items = data
            total = len(items) if isinstance(items, list) else None
        return ApiResponse(success=True, message="تم جلب فروع العملاء بنجاح",
                           data={'items': items, 'total': total})
    except Exception as e:
        logger.error(f"Error listing branches: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/branches/search", response_model=ApiResponse)
async def search_branches(
    q: str = Query(...),
    customer_id: Optional[str] = Query(None),
    limit: int = Query(50, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.customer_branch.queries import SearchBranchesQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        items = query_bus.dispatch(SearchBranchesQuery(
            search_text=q, customer_id=customer_id, limit=limit, offset=offset)) or []
        return ApiResponse(success=True, message="تم البحث عن فروع العملاء بنجاح",
                           data={'items': jsonable_encoder(items), 'total': len(items)})
    except Exception as e:
        logger.error(f"Error searching branches: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/branches/by-code/{code}", response_model=ApiResponse)
async def get_branch_by_code(
    code: str,
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.customer_branch.queries import GetBranchByCodeQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        dto = query_bus.dispatch(GetBranchByCodeQuery(code=code))
        return ApiResponse(success=True, message="تم جلب فرع العميل بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error getting branch by code: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/branches/default", response_model=ApiResponse)
async def get_default_branch(
    customer_id: str = Query(...),
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.customer_branch.queries import GetDefaultBranchQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        dto = query_bus.dispatch(GetDefaultBranchQuery(customer_id=customer_id))
        return ApiResponse(success=True, message="تم جلب الفرع الافتراضي بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error getting default branch: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/branches/{branch_id}", response_model=ApiResponse)
async def get_branch(
    branch_id: str,
    current_user: dict = Depends(get_current_user),
):
    try:
        from core.application.customer_branch.queries import GetBranchQuery
        from fastapi.encoders import jsonable_encoder
        query_bus = bootstrap.container.resolve("query_bus")
        dto = query_bus.dispatch(GetBranchQuery(branch_id=branch_id))
        return ApiResponse(success=True, message="تم جلب فرع العميل بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error getting branch: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/branches/{branch_id}", response_model=ApiResponse)
async def update_branch(
    branch_id: str,
    request: UpdateBranchRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_branches"),
):
    try:
        from core.application.customer_branch.commands import UpdateBranchCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        command = UpdateBranchCommand(
            branch_id=branch_id,
            version=request.version,
            name=request.name,
            street=request.street,
            city=request.city,
            country=request.country,
            postal_code=request.postal_code,
            email=request.email,
            phone=request.phone,
            mobile=request.mobile,
            contact_person=request.contact_person,
            latitude=request.latitude,
            longitude=request.longitude,
            tax_number=request.tax_number,
            is_default=request.is_default,
            notes=request.notes,
            working_hours=request.working_hours,
            branch_type=request.branch_type,
            status=request.status,
            updated_by=current_user["username"],
        )
        dto = command_bus.dispatch(command)
        return ApiResponse(success=True, message="تم تحديث فرع العميل بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error updating branch: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete("/api/branches/{branch_id}", response_model=ApiResponse)
async def delete_branch(
    branch_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_branches"),
):
    try:
        from core.application.customer_branch.commands import DeleteBranchCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        result = command_bus.dispatch(DeleteBranchCommand(
            branch_id=branch_id, deleted_by=current_user["username"]))
        return ApiResponse(success=True, message="تم حذف فرع العميل بنجاح", data=jsonable_encoder(result))
    except Exception as e:
        logger.error(f"Error deleting branch: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/branches/{branch_id}/activate", response_model=ApiResponse)
async def activate_branch(
    branch_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_branches"),
):
    try:
        from core.application.customer_branch.commands import ActivateBranchCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(ActivateBranchCommand(
            branch_id=branch_id, activated_by=current_user["username"]))
        return ApiResponse(success=True, message="تم تفعيل فرع العميل بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error activating branch: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/branches/{branch_id}/deactivate", response_model=ApiResponse)
async def deactivate_branch(
    branch_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_branches"),
):
    try:
        from core.application.customer_branch.commands import DeactivateBranchCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(DeactivateBranchCommand(
            branch_id=branch_id, deactivated_by=current_user["username"]))
        return ApiResponse(success=True, message="تم تعطيل فرع العميل بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error deactivating branch: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/branches/{branch_id}/default", response_model=ApiResponse)
async def set_default_branch(
    branch_id: str,
    request: SetDefaultBranchRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_branches"),
):
    try:
        from core.application.customer_branch.commands import SetDefaultBranchCommand
        from fastapi.encoders import jsonable_encoder
        command_bus = bootstrap.container.resolve("command_bus")
        dto = command_bus.dispatch(SetDefaultBranchCommand(
            branch_id=branch_id, customer_id=request.customer_id, set_by=current_user["username"]))
        return ApiResponse(success=True, message="تم تعيين الفرع الافتراضي بنجاح", data=jsonable_encoder(dto))
    except Exception as e:
        logger.error(f"Error setting default branch: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# ROLES & PERMISSIONS (الأدوار والصلاحيات)
# =============================================================================

@router.get("/api/roles", response_model=ApiResponse)
async def list_roles(
    include_inactive: bool = Query(False),
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_users"),
):
    try:
        with bootstrap.uow() as uow:
            from sqlalchemy import text as sa_text
            where = "" if include_inactive else "WHERE r.is_active = TRUE"
            rows = uow.session.execute(sa_text(
                f"SELECT r.id::text, r.name, r.display_name, r.description, "
                f"r.is_admin, r.is_active, r.created_at, r.created_by, r.version "
                f"FROM roles r {where} ORDER BY r.name LIMIT :lim OFFSET :off"
            ), {"lim": limit, "off": offset}).mappings().all()

            items = []
            if rows:
                perms_rows = uow.session.execute(sa_text(
                    "SELECT rp.role_id::text AS role_id, p.id::text, p.code, p.name, p.category "
                    "FROM permissions p "
                    "JOIN role_permissions rp ON rp.permission_id = p.id "
                    "WHERE rp.role_id::text = ANY(:role_ids)"
                ), {"role_ids": [r["id"] for r in rows]}).mappings().all()

                perms_by_role: dict = {}
                for pr in perms_rows:
                    perms_by_role.setdefault(pr["role_id"], []).append({
                        "id": pr["id"], "code": pr["code"],
                        "name": pr["name"], "category": pr["category"],
                    })

                for r in rows:
                    items.append({
                        "id": r["id"],
                        "name": r["name"],
                        "display_name": r["display_name"],
                        "description": r["description"],
                        "is_admin": r["is_admin"],
                        "is_active": r["is_active"],
                        "permissions": perms_by_role.get(r["id"], []),
                        "created_at": str(r["created_at"]) if r["created_at"] else None,
                        "created_by": r["created_by"],
                        "version": r["version"],
                    })

            count = uow.session.execute(sa_text(
                f"SELECT COUNT(*) FROM roles r {where}"
            )).scalar() or 0
            return ApiResponse(success=True, message="تم جلب الأدوار",
                               data={"items": items, "total": count})
    except Exception as e:
        logger.error(f"Error listing roles: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/roles", response_model=ApiResponse)
async def create_role(
    request: CreateRoleRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_users"),
):
    try:
        from sqlalchemy import text as sa_text
        import uuid as _uuid
        with bootstrap.uow() as uow:
            existing = uow.session.execute(sa_text(
                "SELECT id FROM roles WHERE name = :name"
            ), {"name": request.name}).scalar()
            if existing:
                return ApiResponse(success=False, message=f"الدور '{request.name}' موجود مسبقاً")

            role_id = str(_uuid.uuid4())
            uow.session.execute(sa_text(
                "INSERT INTO roles (id, name, display_name, description, is_admin, is_active, created_by, updated_by, version, created_at, updated_at) "
                "VALUES (:id, :name, :dn, :desc, :admin, TRUE, :user, :user, 1, NOW(), NOW())"
            ), {"id": role_id, "name": request.name, "dn": request.display_name or request.name,
                "desc": request.description or "", "admin": request.is_admin,
                "user": current_user.get("username", "system")})

            for pid in request.permission_ids:
                uow.session.execute(sa_text(
                    "INSERT INTO role_permissions (role_id, permission_id) VALUES (:rid, :pid) ON CONFLICT DO NOTHING"
                ), {"rid": role_id, "pid": pid})

            uow.session.commit()
            return ApiResponse(success=True, message=f"تم إنشاء الدور '{request.name}' بنجاح",
                               data={"id": role_id, "name": request.name})
    except Exception as e:
        logger.error(f"Error creating role: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/roles/{role_id}", response_model=ApiResponse)
async def update_role(
    role_id: str,
    request: UpdateRoleRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_users"),
):
    try:
        from sqlalchemy import text as sa_text
        with bootstrap.uow() as uow:
            role = uow.session.execute(sa_text(
                "SELECT id, name, version FROM roles WHERE id::text = :rid"
            ), {"rid": role_id}).mappings().first()
            if not role:
                return ApiResponse(success=False, message="الدور غير موجود")

            new_version = role["version"] + 1
            sets = ["version = :nv", "updated_by = :user"]
            params: dict = {"rid": role_id, "nv": new_version, "user": current_user.get("username", "system")}
            if request.display_name is not None:
                sets.append("display_name = :dn")
                params["dn"] = request.display_name
            if request.description is not None:
                sets.append("description = :desc")
                params["desc"] = request.description
            if request.is_admin is not None:
                sets.append("is_admin = :admin")
                params["admin"] = request.is_admin

            update_result = uow.session.execute(sa_text(
                f"UPDATE roles SET {', '.join(sets)} WHERE id::text = :rid AND version = :ov"
            ), {**params, "ov": role["version"]})

            if update_result.rowcount == 0:
                return ApiResponse(
                    success=False,
                    message="تم تعديل هذا الدور بواسطة مستخدم آخر في وقت متزامن، يرجى تحديث البيانات وإعادة المحاولة",
                )

            if request.permission_ids is not None:
                uow.session.execute(sa_text(
                    "DELETE FROM role_permissions WHERE role_id = :rid"
                ), {"rid": role_id})
                for pid in request.permission_ids:
                    uow.session.execute(sa_text(
                        "INSERT INTO role_permissions (role_id, permission_id) VALUES (:rid, :pid) ON CONFLICT DO NOTHING"
                    ), {"rid": role_id, "pid": pid})

            uow.session.commit()
            return ApiResponse(success=True, message=f"تم تحديث الدور '{role['name']}' بنجاح")
    except Exception as e:
        logger.error(f"Error updating role: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete("/api/roles/{role_id}", response_model=ApiResponse)
async def delete_role(
    role_id: str,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("settings.manage_users"),
):
    try:
        from sqlalchemy import text as sa_text
        with bootstrap.uow() as uow:
            role = uow.session.execute(sa_text(
                "SELECT id, name FROM roles WHERE id::text = :rid"
            ), {"rid": role_id}).mappings().first()
            if not role:
                return ApiResponse(success=False, message="الدور غير موجود")

            user_count = uow.session.execute(sa_text(
                "SELECT COUNT(*) FROM user_roles WHERE role_id = :rid"
            ), {"rid": role_id}).scalar() or 0
            if user_count > 0:
                return ApiResponse(success=False, message=f"لا يمكن حذف الدور: مستخدمه {user_count} مستخدم(ين)")

            uow.session.execute(sa_text(
                "DELETE FROM role_permissions WHERE role_id = :rid"
            ), {"rid": role_id})
            uow.session.execute(sa_text(
                "DELETE FROM roles WHERE id::text = :rid"
            ), {"rid": role_id})
            uow.session.commit()
            return ApiResponse(success=True, message=f"تم حذف الدور '{role['name']}' بنجاح")
    except Exception as e:
        logger.error(f"Error deleting role: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/permissions", response_model=ApiResponse)
async def list_permissions(
    category: Optional[str] = Query(None),
    limit: int = Query(200, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
):
    try:
        with bootstrap.uow() as uow:
            from sqlalchemy import text as sa_text
            where = "WHERE p.is_active = TRUE"
            params: dict = {"lim": limit, "off": offset}
            if category:
                where += " AND p.category = :cat"
                params["cat"] = category
            rows = uow.session.execute(sa_text(
                f"SELECT p.id::text, p.code, p.name, p.description, p.category "
                f"FROM permissions p {where} ORDER BY p.category, p.code LIMIT :lim OFFSET :off"
            ), params).mappings().all()

            count = uow.session.execute(sa_text(
                f"SELECT COUNT(*) FROM permissions p {where}"
            ), params if not category else {"cat": category}).scalar() or 0

            return ApiResponse(success=True, message="تم جلب الصلاحيات",
                               data={"items": [dict(r) for r in rows], "total": count})
    except Exception as e:
        logger.error(f"Error listing permissions: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/permissions/groups", response_model=ApiResponse)
async def list_permission_groups(
    current_user: dict = Depends(get_current_user),
):
    try:
        with bootstrap.uow() as uow:
            from sqlalchemy import text as sa_text
            rows = uow.session.execute(sa_text(
                "SELECT category, COUNT(*) as count "
                "FROM permissions WHERE is_active = TRUE "
                "GROUP BY category ORDER BY category"
            )).mappings().all()
            return ApiResponse(success=True, message="تم جلب مجموعات الصلاحيات",
                               data={"items": [dict(r) for r in rows]})
    except Exception as e:
        logger.error(f"Error listing permission groups: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/permissions/me", response_model=ApiResponse)
async def get_my_permissions(current_user: dict = Depends(get_current_user)):
    """صلاحيات المستخدم الحالي.

    تحتاجها الواجهة لتعطيل الأزرار قبل وصول الطلب إلى الخادم -- مثلاً
    إخفاء زر الحذف لمن لا يملك الصلاحية -- بدل انتظار 403 ثم عرض رسالة خطأ
    بعد أن يشعر المستخدم بأن شيئاً ما قد حدث فعلاً.

    SELF-SCOPED: تتطلب مصادقة فقط ولا تتطلب صلاحية، لأنها تعيد صلاحيات
    صاحب الطلب نفسه ولا بيانات أي مستخدم آخر.

    ملاحظة مهمة: المدير العام يتجاوز كل الفحوص، وقد تكون قائمته
    `permissions` فارغة رغم أنه يملك كل شيء. لذلك نعيد كل الصلاحيات
    المفعّلة في الحالة تلك، وإلا لأظهر عميلُه عناصر الواجهة مخفية.
    """
    from core.application.security.authorization import get_current_user_context

    ctx = get_current_user_context()
    if ctx is None:
        # get_current_user مرّ، لكن لا يوجد سياق مُعبّأ. لا نُعيد قائمة
        # فارغة قد يقرأها العميل على أنها "لا صلاحيات".
        return ApiResponse(
            success=False,
            message="تعذّر تحديد صلاحيات المستخدم الحالي",
            errors=["no_user_context"],
        )

    try:
        permissions = sorted(ctx.permissions)

        if ctx.is_super_admin:
            with bootstrap.uow() as uow:
                from sqlalchemy import text as sa_text
                permissions = sorted(
                    row["code"] for row in uow.session.execute(
                        sa_text("SELECT code FROM permissions WHERE is_active = TRUE")
                    ).mappings().all()
                )

        return ApiResponse(
            success=True,
            message="تم جلب صلاحيات المستخدم الحالي",
            data={
                "username": ctx.username,
                "roles": sorted(ctx.roles),
                "is_super_admin": ctx.is_super_admin,
                "permissions": permissions,
                "count": len(permissions),
            },
        )
    except Exception as e:
        logger.error(f"Error getting my permissions: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# FISCAL PERIODS (الفترات المالية)
# =============================================================================

@router.get("/api/fiscal-periods", response_model=ApiResponse)
async def list_fiscal_periods(current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as uow:
            from sqlalchemy import text
            rows = uow.session.execute(text(
                "SELECT id::text, name, year, period_number, period_type, "
                "start_date, end_date, is_closed, closed_by, closed_at "
                "FROM fiscal_periods ORDER BY year, period_number"
            )).mappings().all()
            items = []
            for r in rows:
                items.append({
                    "id": r["id"],
                    "name": r["name"],
                    "year": r["year"],
                    "period_number": r["period_number"],
                    "period_type": r["period_type"],
                    "start_date": str(r["start_date"].date()) if hasattr(r["start_date"], "date") else str(r["start_date"]),
                    "end_date": str(r["end_date"].date()) if hasattr(r["end_date"], "date") else str(r["end_date"]),
                    "status": "closed" if r["is_closed"] else "open",
                    "is_closed": r["is_closed"],
                    "closed_by": r["closed_by"],
                    "closed_at": str(r["closed_at"]) if r["closed_at"] else None,
                })
            return ApiResponse(success=True, message="تم جلب الفترات المالية",
                               data={"items": items, "total": len(items)})
    except Exception as e:
        logger.error(f"Error listing fiscal periods: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/fiscal-periods", response_model=ApiResponse)
async def create_fiscal_period(request: CreatePeriodRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("settings.manage_fiscal_periods")):
    try:
        from datetime import date as dt_date
        from sqlalchemy import text
        sd = dt_date.fromisoformat(request.start_date)
        ed = dt_date.fromisoformat(request.end_date)
        if ed < sd:
            return ApiResponse(success=False, message="تاريخ النهاية قبل تاريخ البداية")
        year = sd.year
        pn = sd.month
        with bootstrap.uow() as uow:
            exists = uow.session.execute(text(
                "SELECT id FROM fiscal_periods WHERE year=:y AND period_number=:pn"
            ), {"y": year, "pn": pn}).scalar()
            if exists:
                return ApiResponse(success=False, message=f"الفترة {year}-{pn:02d} موجودة مسبقاً")
            uow.session.execute(text(
                "INSERT INTO fiscal_periods (id, name, year, period_number, period_type, "
                "start_date, end_date, is_closed, is_adjustment, version) "
                "VALUES (gen_random_uuid(), :name, :y, :pn, 'MONTH', :sd, :ed, false, false, 1)"
            ), {"name": request.name, "y": year, "pn": pn, "sd": sd, "ed": ed})
            uow.commit()
        return ApiResponse(success=True, message="تم إنشاء الفترة المالية بنجاح")
    except Exception as e:
        logger.error(f"Error creating fiscal period: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/fiscal-periods/{period_id}/close", response_model=ApiResponse)
async def close_fiscal_period(period_id: str, current_user: dict = Depends(get_current_user), _auth: object = require_permission("settings.manage_fiscal_periods")):
    try:
        from sqlalchemy import text
        with bootstrap.uow() as uow:
            period = uow.session.execute(text(
                "SELECT id::text, name, year, period_number, is_closed "
                "FROM fiscal_periods WHERE id::text = :pid"
            ), {"pid": period_id}).mappings().first()
            if not period:
                return ApiResponse(success=False, message="الفترة المالية غير موجودة")
            if period["is_closed"]:
                return ApiResponse(success=False, message="الفترة المالية مقفلة بالفعل")
            period_name = f"{period['year']}-{period['period_number']:02d}"
            closing_service = bootstrap.get_service("closing_service")
            if not closing_service:
                return ApiResponse(success=False, message="Closing service not available")
            # ✅ P4: ربط خدمة الإقفال بمعاملة الطلب — كل قيود الإقفال تُرحّل بلا
            # commit ثم يُنفَّذ commit واحد في نهاية الكتلة، فأي فشل يتراجع عن الكل.
            closing_service.bind_transaction(uow)
            result = closing_service.close_period(period_name, current_user.get("username", "system"), force=True)
            if result.success:
                uow.commit()
                return ApiResponse(success=True, message=f"تم إغلاق الفترة {period_name} بنجاح",
                                   data={"entries_created": result.entries_created})
            uow.rollback()
            return ApiResponse(success=False, message="فشل إغلاق الفترة",
                               errors=result.errors if hasattr(result, 'errors') else [])
    except Exception as e:
        logger.error(f"Error closing fiscal period: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/fiscal-periods/{period_id}/reopen", response_model=ApiResponse)
async def reopen_fiscal_period(period_id: str, current_user: dict = Depends(get_current_user), _auth: object = require_permission("settings.manage_fiscal_periods")):
    try:
        from sqlalchemy import text
        with bootstrap.uow() as uow:
            period = uow.session.execute(text(
                "SELECT id::text, name, year, period_number, is_closed "
                "FROM fiscal_periods WHERE id::text = :pid"
            ), {"pid": period_id}).mappings().first()
            if not period:
                return ApiResponse(success=False, message="الفترة المالية غير موجودة")
            if not period["is_closed"]:
                return ApiResponse(success=False, message="الفترة المالية مفتوحة بالفعل")
            period_name = f"{period['year']}-{period['period_number']:02d}"
            closing_service = bootstrap.get_service("closing_service")
            if not closing_service:
                return ApiResponse(success=False, message="Closing service not available")
            # ✅ P4: نفس النمط — عكس قيود الإقفال وإعادة فتح الفترة في معاملة واحدة.
            closing_service.bind_transaction(uow)
            result = closing_service.reopen_period(
                period_name, current_user.get("username", "system"), reason="Admin reopen"
            )
            if result.get("success"):
                uow.commit()
                return ApiResponse(success=True, message=f"تم إعادة فتح الفترة {period_name} بنجاح")
            uow.rollback()
            return ApiResponse(success=False, message=result.get("message", "فشل إعادة الفتح"))
    except Exception as e:
        logger.error(f"Error reopening fiscal period: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# YEAR-END CLOSING (إقفال السنة المالية)
# =============================================================================

@router.get("/api/fiscal-periods/{period_id}/closing-summary", response_model=ApiResponse)
async def get_fiscal_year_closing_summary(period_id: str, current_user: dict = Depends(get_current_user), _auth: object = require_permission("settings.manage_fiscal_periods")):
    """
    ملخص أرصدة الإيرادات والمصروفات للسنة المالية التابعة للفترة المحددة،
    يُستخدم في معالج الإقفال السنوي لعرض النتيجة قبل التنفيذ.
    """
    try:
        from sqlalchemy import text

        with bootstrap.uow() as uow:
            period = uow.session.execute(text(
                "SELECT id, fiscal_year_id, name, start_date, end_date, is_closed "
                "FROM fiscal_periods WHERE id::text = :pid"
            ), {"pid": period_id}).mappings().first()
            if period is None:
                return ApiResponse(success=False, message="الفترة المالية غير موجودة")

            year = uow.session.execute(text(
                "SELECT id, code, name, start_date, end_date, status "
                "FROM fiscal_years WHERE id::text = :fyid"
            ), {"fyid": str(period["fiscal_year_id"])}).mappings().first()
            if year is None:
                return ApiResponse(success=False, message="السنة المالية غير موجودة")

            year_start = year["start_date"]
            year_end = year["end_date"] or year["start_date"]
            year_start = year_start.date() if hasattr(year_start, "date") else year_start
            year_end = year_end.date() if hasattr(year_end, "date") else year_end

            rev_rows = uow.session.execute(text(
                "SELECT a.code, a.name, "
                "COALESCE(SUM(l.credit_amount), 0) AS credit, "
                "COALESCE(SUM(l.debit_amount), 0) AS debit "
                "FROM ledger_entries l JOIN accounts a ON a.id = l.account_id "
                "JOIN journal_entries j ON j.id = l.journal_entry_id "
                "WHERE a.account_type = 'revenue' AND j.is_posted = TRUE "
                "AND COALESCE(j.transaction_type, '') <> 'year_end_closing' "
                "AND l.entry_date::date >= :start AND l.entry_date::date <= :end "
                "GROUP BY a.code, a.name ORDER BY a.code"
            ), {"start": year_start, "end": year_end}).mappings().all()

            exp_rows = uow.session.execute(text(
                "SELECT a.code, a.name, "
                "COALESCE(SUM(l.debit_amount), 0) AS debit, "
                "COALESCE(SUM(l.credit_amount), 0) AS credit "
                "FROM ledger_entries l JOIN accounts a ON a.id = l.account_id "
                "JOIN journal_entries j ON j.id = l.journal_entry_id "
                "WHERE a.account_type = 'expense' AND j.is_posted = TRUE "
                "AND COALESCE(j.transaction_type, '') <> 'year_end_closing' "
                "AND l.entry_date::date >= :start AND l.entry_date::date <= :end "
                "GROUP BY a.code, a.name ORDER BY a.code"
            ), {"start": year_start, "end": year_end}).mappings().all()

            revenue_total = Decimal("0")
            revenue_items = []
            for r in rev_rows:
                bal = Decimal(r["credit"]) - Decimal(r["debit"])
                revenue_total += bal
                if bal != Decimal("0"):
                    revenue_items.append({
                        "account_code": r["code"],
                        "account_name": r["name"],
                        "amount": float(bal),
                    })

            expense_total = Decimal("0")
            expense_items = []
            for r in exp_rows:
                bal = Decimal(r["debit"]) - Decimal(r["credit"])
                expense_total += bal
                if bal != Decimal("0"):
                    expense_items.append({
                        "account_code": r["code"],
                        "account_name": r["name"],
                        "amount": float(bal),
                    })

            currency_row = uow.session.execute(text(
                "SELECT symbol FROM currencies WHERE is_base = TRUE LIMIT 1"
            )).mappings().first()
            currency_symbol = currency_row["symbol"] if currency_row else "د.ع"

        return ApiResponse(
            success=True,
            message="تم جلب ملخص الإقفال السنوي بنجاح",
            data={
                "period_id": period_id,
                "period_name": period["name"],
                "period_is_closed": bool(period["is_closed"]),
                "fiscal_year_code": year["code"],
                "fiscal_year_name": year["name"],
                "fiscal_year_status": year["status"],
                "start_date": str(year_start),
                "end_date": str(year_end),
                "currency_symbol": currency_symbol,
                "total_revenue": float(revenue_total),
                "total_expense": float(expense_total),
                "net_income": float(revenue_total - expense_total),
                "revenue_items": revenue_items,
                "expense_items": expense_items,
            },
        )
    except Exception as e:
        logger.error(f"Error building fiscal year closing summary: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/fiscal-periods/{period_id}/close-year", response_model=ApiResponse)
async def close_fiscal_year(period_id: str, request: CloseYearRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("settings.manage_fiscal_periods")):
    """إقفال السنة المالية: قيد إقفال مُرحَّل + إغلاق الفترات والسنة في معاملة واحدة.

    P1-15: القيد وترحيله وإغلاق الفترات والسنة كلها داخل UoW واحد (ذرّية)؛
    الفشل في أي خطوة يتراجع عن كل ما سبقها.
    P0-10: لا تخطٍّ لفحص الفترة المالية في مسار الإقفال — الترحيل يمرّ بفحص
    الفترة كاملاً (تاريخ مستقبلي أو فترة مقفلة = رفض).
    """
    try:
        from sqlalchemy import text
        from sqlalchemy.exc import IntegrityError
        from core.domain.accounting.entities import JournalEntry, JournalLine
        from core.domain.shared.value_objects import AccountCode, Money

        username = current_user["username"]
        closing_code = request.closing_account_code
        reference = f"CLOSE-YEAR-{period_id[:8]}"

        with bootstrap.uow() as uow:
            period = uow.session.execute(text(
                "SELECT id, fiscal_year_id, year, name, start_date, end_date, is_closed "
                "FROM fiscal_periods WHERE id::text = :pid"
            ), {"pid": period_id}).mappings().first()
            if period is None:
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail="الفترة المالية غير موجودة",
                )
            if period["is_closed"]:
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail="الفترة المالية مقفلة بالفعل",
                )

            year = uow.session.execute(text(
                "SELECT id, code, name, start_date, end_date, status "
                "FROM fiscal_years WHERE id::text = :fyid"
            ), {"fyid": str(period["fiscal_year_id"])}).mappings().first()
            if year is None:
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail="السنة المالية غير موجودة",
                )
            if year["status"] == "closed":
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail="السنة المالية مقفلة بالفعل",
                )

            retained = uow.session.execute(text(
                "SELECT code, name FROM accounts WHERE code = :code"
            ), {"code": closing_code}).mappings().first()
            if retained is None:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                    detail=f"حساب الأرباح المحتجزة غير موجود: {closing_code}",
                )

            # منع إقفال السنة نفسها مرتين — داخل نفس المعاملة.
            existing = uow.session.execute(text(
                "SELECT id FROM journal_entries WHERE transaction_type = 'year_end_closing' "
                "AND reference = :ref LIMIT 1"
            ), {"ref": reference}).scalar()
            if existing is not None:
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail=f"قيد إقفال هذه السنة موجود مسبقاً (قيد: {existing}) — لا يجوز إقفالها مرتين",
                )

            year_start = year["start_date"]
            year_end = year["end_date"] or year["start_date"]
            year_start = year_start.date() if hasattr(year_start, "date") else year_start
            year_end = year_end.date() if hasattr(year_end, "date") else year_end

            # P2: حراسة تاريخ النهاية — لا تُقفل سنة مالية لم ينتهِ تاريخ نهايتها
            # بعد. الإقفال المبكر كان يُرحّل قيد إقفال بتاريخ مستقبلي (year_end)
            # فيُقفل سنة بلا بياناتها الكاملة، ويكسر تسلسل الفترات اللاحقة.
            today = datetime.now(timezone.utc).date()
            if year_end > today:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                    detail=(
                        f"لا يمكن إقفال السنة المالية {year['code']} قبل انتهاء تاريخ نهايتها "
                        f"({year_end.isoformat()}). تاريخ اليوم: {today.isoformat()}"
                    ),
                )

            rev_rows = uow.session.execute(text(
                "SELECT a.code, COALESCE(SUM(l.credit_amount), 0) AS credit, "
                "COALESCE(SUM(l.debit_amount), 0) AS debit "
                "FROM ledger_entries l JOIN accounts a ON a.id = l.account_id "
                "JOIN journal_entries j ON j.id = l.journal_entry_id "
                "WHERE a.account_type = 'revenue' AND j.is_posted = TRUE "
                "AND COALESCE(j.transaction_type, '') <> 'year_end_closing' "
                "AND l.entry_date::date >= :start AND l.entry_date::date <= :end "
                "GROUP BY a.code"
            ), {"start": year_start, "end": year_end}).mappings().all()

            exp_rows = uow.session.execute(text(
                "SELECT a.code, COALESCE(SUM(l.debit_amount), 0) AS debit, "
                "COALESCE(SUM(l.credit_amount), 0) AS credit "
                "FROM ledger_entries l JOIN accounts a ON a.id = l.account_id "
                "JOIN journal_entries j ON j.id = l.journal_entry_id "
                "WHERE a.account_type = 'expense' AND j.is_posted = TRUE "
                "AND COALESCE(j.transaction_type, '') <> 'year_end_closing' "
                "AND l.entry_date::date >= :start AND l.entry_date::date <= :end "
                "GROUP BY a.code"
            ), {"start": year_start, "end": year_end}).mappings().all()

            # عملة واحدة لكل أسطر القيد — العملة الأساسية للنظام (USD افتراضياً).
            base_row = uow.session.execute(text(
                "SELECT code FROM currencies WHERE is_base = TRUE LIMIT 1"
            )).mappings().first()
            currency = str(base_row["code"]).strip().upper() if base_row else "USD"
            if len(currency) != 3:
                currency = "USD"

            def _zero() -> Money:
                return Money(Decimal("0"), currency)

            lines = []
            summary = []
            total_net = Decimal("0")

            for r in rev_rows:
                bal = Decimal(str(r["credit"])) - Decimal(str(r["debit"]))
                if bal == Decimal("0"):
                    continue
                if bal > 0:
                    # إقفال حساب إيراد دائن: مدين الإيراد / دائن الأرباح المحتجزة
                    lines.append(JournalLine(
                        account_code=AccountCode(r["code"]),
                        debit=Money(bal, currency),
                        credit=_zero(),
                    ))
                    lines.append(JournalLine(
                        account_code=AccountCode(closing_code),
                        debit=_zero(),
                        credit=Money(bal, currency),
                    ))
                else:
                    lines.append(JournalLine(
                        account_code=AccountCode(r["code"]),
                        debit=_zero(),
                        credit=Money(abs(bal), currency),
                    ))
                    lines.append(JournalLine(
                        account_code=AccountCode(closing_code),
                        debit=Money(abs(bal), currency),
                        credit=_zero(),
                    ))
                summary.append({"account_code": r["code"], "type": "revenue", "amount": float(bal)})
                total_net += bal

            for r in exp_rows:
                bal = Decimal(str(r["debit"])) - Decimal(str(r["credit"]))
                if bal == Decimal("0"):
                    continue
                if bal > 0:
                    # إقفال حساب مصروف مدين: دائن المصروف / مدين الأرباح المحتجزة
                    lines.append(JournalLine(
                        account_code=AccountCode(r["code"]),
                        debit=_zero(),
                        credit=Money(bal, currency),
                    ))
                    lines.append(JournalLine(
                        account_code=AccountCode(closing_code),
                        debit=Money(bal, currency),
                        credit=_zero(),
                    ))
                else:
                    lines.append(JournalLine(
                        account_code=AccountCode(r["code"]),
                        debit=Money(abs(bal), currency),
                        credit=_zero(),
                    ))
                    lines.append(JournalLine(
                        account_code=AccountCode(closing_code),
                        debit=_zero(),
                        credit=Money(abs(bal), currency),
                    ))
                summary.append({"account_code": r["code"], "type": "expense", "amount": float(bal)})
                total_net -= bal

            if not lines:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                    detail="لا توجد إيرادات أو مصروفات مرحلة لإقفالها",
                )

            entry = JournalEntry(
                date=datetime.combine(year_end, time.min).replace(tzinfo=timezone.utc),
                description=f"إقفال السنة المالية {year['code']} - {year['name']}",
                lines=lines,
                transaction_type="year_end_closing",
                reference=reference,
                created_by=username,
            )

            # نفس نسخة الـ uow: المحرّك Scoped، وحلّه داخل النطاق يعيد جلسته نفسها.
            engine = bootstrap.container.resolve("posting_engine")
            engine._uow = uow
            result = engine.post(entry, username, commit=False)
            if not result or not result.success:
                message = (getattr(result, "message", None) or "تعذّر ترحيل قيد الإقفال")
                errors = list(getattr(result, "errors", None) or [])
                detail = message if not errors else f"{message} — {'; '.join(str(e) for e in errors)}"
                uow.rollback()
                raise HTTPException(status_code=_opening_posting_status(detail), detail=detail)

            entry_id = str(entry.id)

            # المُستودع المستخدم من المحرّك قد يُسقط transaction_type/reference عند
            # الحفظ، فنثبّتهما صراحةً في نفس المعاملة قبل الـ commit.
            uow.session.execute(
                text("UPDATE journal_entries SET transaction_type = 'year_end_closing', reference = :ref "
                     "WHERE id::text = :eid"),
                {"ref": reference, "eid": entry_id},
            )
            uow.session.execute(
                text("UPDATE fiscal_periods SET is_closed = TRUE, closed_at = now(), closed_by = :by "
                     "WHERE fiscal_year_id::text = :fyid AND is_closed = FALSE"),
                {"by": username, "fyid": str(period["fiscal_year_id"])},
            )
            uow.session.execute(
                text("UPDATE fiscal_years SET status = 'closed', closed_at = now(), closed_by = :by "
                     "WHERE id::text = :fyid"),
                {"by": username, "fyid": str(period["fiscal_year_id"])},
            )

            # commit واحد: القيد + الدفتر + إقفال الفترة والسنة، أو لا شيء منها.
            try:
                uow.commit()
            except IntegrityError as exc:
                uow.rollback()
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail="قيد إقفال هذه السنة موجود مسبقاً — رُفض الإقفال المكرر",
                ) from exc

            return ApiResponse(
                success=True,
                message="تم إقفال السنة المالية بنجاح",
                data={
                    "period_id": period_id,
                    "entry_id": entry_id,
                    "journal_entry_id": entry_id,
                    "entry_number": None,
                    "is_posted": bool(entry.is_posted),
                    "net_income": float(total_net),
                    "entries_created": summary,
                },
            )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Error closing fiscal year: {e}", exc_info=True)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"فشل إقفال السنة المالية: {e}",
        ) from e


# =============================================================================
# NOTIFICATIONS (الإشعارات)
# =============================================================================

@router.get("/api/notifications", response_model=ApiResponse)
async def list_notifications(current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as uow:
            from sqlalchemy import text
            username = current_user.get("username", "")
            rows = uow.session.execute(text(
                "SELECT id::text, title, message, notification_type, is_read, data, created_at, read_at "
                "FROM notifications WHERE user_id = :uid ORDER BY created_at DESC LIMIT 100"
            ), {"uid": username}).mappings().all()
            items = []
            for r in rows:
                items.append({
                    "id": r["id"],
                    "title": r["title"],
                    "message": r["message"],
                    "type": r["notification_type"],
                    "is_read": r["is_read"],
                    "read": r["is_read"],
                    "data": r["data"],
                    "created_at": str(r["created_at"]) if r["created_at"] else None,
                    "read_at": str(r["read_at"]) if r["read_at"] else None,
                })
            return ApiResponse(success=True, message="تم جلب الإشعارات",
                               data={"items": items, "total": len(items)})
    except Exception as e:
        logger.error(f"Error listing notifications: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/notifications/unread-count", response_model=ApiResponse)
async def notifications_unread_count(current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as uow:
            from sqlalchemy import text
            username = current_user.get("username", "")
            count = uow.session.execute(text(
                "SELECT COUNT(*) FROM notifications WHERE user_id = :uid AND is_read = FALSE"
            ), {"uid": username}).scalar() or 0
            return ApiResponse(success=True, message="ok", data={"count": count, "unread_count": count})
    except Exception as e:
        logger.error(f"Error getting unread count: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/notifications/{notif_id}/read", response_model=ApiResponse)
async def mark_notification_read(notif_id: str, current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as uow:
            from sqlalchemy import text
            username = current_user.get("username", "")
            uow.session.execute(text(
                "UPDATE notifications SET is_read = TRUE, read_at = NOW() "
                "WHERE id::text = :nid AND user_id = :uid"
            ), {"nid": notif_id, "uid": username})
            uow.commit()
        return ApiResponse(success=True, message="تم التحديد كمقروء")
    except Exception as e:
        logger.error(f"Error marking notification read: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/notifications/read-all", response_model=ApiResponse)
async def mark_all_notifications_read(current_user: dict = Depends(get_current_user)):
    try:
        with bootstrap.uow() as uow:
            from sqlalchemy import text
            username = current_user.get("username", "")
            uow.session.execute(text(
                "UPDATE notifications SET is_read = TRUE, read_at = NOW() "
                "WHERE user_id = :uid AND is_read = FALSE"
            ), {"uid": username})
            uow.commit()
        return ApiResponse(success=True, message="تم تحديد الكل كمقروء")
    except Exception as e:
        logger.error(f"Error marking all read: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# AUDIT LOG (سجل التدقيق)
# =============================================================================

@router.get("/api/audit", response_model=ApiResponse)
async def list_audit_log(
    entity_type: Optional[str] = None,
    entity_id: Optional[str] = None,
    action: Optional[str] = None,
    performed_by: Optional[str] = None,
    date_from: Optional[date] = None,
    date_to: Optional[date] = None,
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("accounting.view_audit_log"),
):
    try:
        with bootstrap.uow() as uow:
            from sqlalchemy import text
            where_clauses = []
            params: Dict[str, Any] = {"lim": limit, "off": offset}
            if entity_type:
                where_clauses.append("entity_type = :et")
                params["et"] = entity_type
            if entity_id:
                where_clauses.append("entity_id = :eid")
                params["eid"] = entity_id
            if action:
                where_clauses.append("operation = :act")
                params["act"] = action
            if performed_by:
                where_clauses.append("user_id = :pb")
                params["pb"] = performed_by
            if date_from:
                where_clauses.append("created_at::date >= :df")
                params["df"] = date_from
            if date_to:
                where_clauses.append("created_at::date <= :dt")
                params["dt"] = date_to
            where_sql = (" AND ".join(where_clauses)) if where_clauses else "1=1"

            count = uow.session.execute(text(
                f"SELECT COUNT(*) FROM audit_logs WHERE {where_sql}"
            ), params).scalar() or 0

            rows = uow.session.execute(text(
                f"SELECT id, entity_type, entity_id, operation, user_id, user_name, "
                f"old_state, new_state, changes, ip_address, created_at "
                f"FROM audit_logs WHERE {where_sql} ORDER BY created_at DESC LIMIT :lim OFFSET :off"
            ), params).mappings().all()

            items = []
            for r in rows:
                details = r["changes"] or r["new_state"] or r["old_state"] or {}
                items.append({
                    "id": str(r["id"]),
                    "entity_type": r["entity_type"],
                    "entity_id": r["entity_id"],
                    "action": r["operation"],
                    "performed_by": r["user_id"],
                    "user_id": r["user_id"],
                    "user_name": r["user_name"] or r["user_id"],
                    "old_values": r["old_state"],
                    "new_values": r["new_state"],
                    "details": details,
                    "ip_address": r["ip_address"],
                    "created_at": str(r["created_at"]) if r["created_at"] else None,
                })
            return ApiResponse(success=True, message="تم جلب سجل التدقيق",
                               data={"items": items, "total": count})
    except Exception as e:
        logger.error(f"Error listing audit log: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# OPENING BALANCES (الأرصدة الافتتاحية)
# =============================================================================

@router.post("/api/opening-balances", response_model=ApiResponse, status_code=status.HTTP_201_CREATED)
async def create_opening_balances(request: OpeningBalancesRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("accounting.post_entry")):
    """ترحيل الأرصدة الافتتاحية — إنشاء + ترحيل في معاملة واحدة (ذرّية).

    P0-1: لا ابتلاع للأخطاء ولا مسودة عالقة: إما قيد مُرحَّل واحد متوازن أو لا شيء.
    P0-2: عملة واحدة لكل الأسطر بما فيها سطر الوساطة.
    P0-3: منع التكرار داخل المعاملة + فهرس فريد جزئي على مستوى القاعدة.
    """
    try:
        from sqlalchemy import text
        from sqlalchemy.exc import IntegrityError
        from core.domain.accounting.entities import JournalEntry

        # العملة الموحَّدة تُحسم قبل أي لمسٍ لقاعدة البيانات.
        try:
            currency = _resolve_opening_currency(request.lines)
        except ValueError as exc:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=str(exc))

        with bootstrap.uow() as uow:
            # P0-3: فحص التكرار داخل نفس المعاملة — قيد الأرصدة الافتتاحية واحد فقط.
            existing = uow.session.execute(text(
                "SELECT id FROM journal_entries "
                "WHERE transaction_type = 'opening_balance' LIMIT 1"
            )).scalar()
            if existing is not None:
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail=f"توجد أرصدة افتتاحية مُرحَّلة مسبقاً (قيد: {existing}) — لا يجوز ترحيلها مرتين",
                )

            offset_code = _find_opening_offset_account(uow)
            if not offset_code:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                    detail="لا يوجد حساب للأرصدة الافتتاحية، قم بإنشاء حساب equity باسم 'أرصدة افتتاحية' أولاً",
                )

            entry = JournalEntry(
                date=datetime.combine(request.opening_date, time.min).replace(tzinfo=timezone.utc),
                description=request.notes or "ترحيل الأرصدة الافتتاحية",
                lines=_build_opening_balance_lines(request.lines, offset_code, currency),
                transaction_type="opening_balance",
                reference="OPENING-BALANCE",
                created_by=current_user["username"],
            )

            # نفس نسخة الـ uow: المحرّك Scoped، وحلّه داخل النطاق يعيد جلسته نفسها.
            engine = bootstrap.container.resolve("posting_engine")
            engine._uow = uow
            result = engine.post(entry, current_user["username"], commit=False)
            if not result or not result.success:
                message = (getattr(result, "message", None) or "تعذّر ترحيل الأرصدة الافتتاحية")
                errors = list(getattr(result, "errors", None) or [])
                detail = message if not errors else f"{message} — {'; '.join(str(e) for e in errors)}"
                uow.rollback()
                raise HTTPException(status_code=_opening_posting_status(detail), detail=detail)

            # commit واحد يُثبّت القيد وسجلات الدفتر معاً، أو يتراجع عنهما معاً.
            try:
                uow.commit()
            except IntegrityError as exc:
                uow.rollback()
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail="توجد أرصدة افتتاحية مُرحَّلة مسبقاً — رُفض الترحيل المكرر",
                ) from exc

            return ApiResponse(
                success=True,
                message="تم ترحيل الأرصدة الافتتاحية بنجاح",
                data={"entry_id": str(entry.id), "is_posted": bool(entry.is_posted)},
            )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Error creating opening balances: {e}", exc_info=True)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"فشل ترحيل الأرصدة الافتتاحية: {e}",
        ) from e


@router.get("/api/opening-balances", response_model=ApiResponse)
async def get_opening_balances(current_user: dict = Depends(get_current_user), _auth: object = require_permission("accounting.view_account_balance")):
    try:
        from sqlalchemy import text
        with bootstrap.uow() as uow:
            row = uow.session.execute(text(
                "SELECT id FROM journal_entries WHERE transaction_type = 'opening_balance' "
                "ORDER BY entry_date DESC, created_at DESC LIMIT 1"
            )).scalar()
            exists = row is not None
            return ApiResponse(success=True, message="تم جلب الأرصدة الافتتاحية بنجاح",
                               data={"exists": exists, "entry_id": str(row) if row else None})
    except Exception as e:
        logger.error(f"Error getting opening balances: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# BACKUP & RESTORE (النسخ الاحتياطي والاستعادة)
# =============================================================================

BACKUP_DIR = Path(__file__).resolve().parent.parent.parent / "backups"


class BackupResponse(BaseModel):
    success: bool
    message: str
    filename: Optional[str] = None
    file_path: Optional[str] = None
    file_size: Optional[int] = None
    created_at: Optional[str] = None


class BackupFileInfo(BaseModel):
    filename: str
    file_path: str
    size_bytes: int
    size_mb: float
    created_at: str


class RestoreRequest(BaseModel):
    filename: Optional[str] = Field(None, description="اسم ملف النسخة الاحتياطية للاستعادة")


def _ensure_backup_dir() -> Path:
    BACKUP_DIR.mkdir(parents=True, exist_ok=True)
    return BACKUP_DIR


def _get_db_url() -> str:
    import os
    db_url = os.getenv("DATABASE_URL")
    if not db_url:
        raise RuntimeError("DATABASE_URL غير مضبط في البيئة")
    return db_url


def _parse_pg_url(db_url: str) -> dict:
    # postgresql://user:password@host:port/dbname
    from urllib.parse import urlparse
    p = urlparse(db_url)
    return {
        "user": p.username,
        "password": p.password,
        "host": p.hostname,
        "port": p.port or 5432,
        "dbname": p.path.lstrip("/"),
    }


def _run_pg_dump(params: dict, output_path: Path) -> None:
    env = os.environ.copy()
    if params.get("password"):
        env["PGPASSWORD"] = params["password"]
    cmd = [
        "pg_dump",
        "-h", str(params["host"]),
        "-p", str(params["port"]),
        "-U", params["user"],
        "-d", params["dbname"],
        "-F", "c",  # custom format (compressed)
        "-f", str(output_path),
    ]
    result = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=300)
    if result.returncode != 0:
        raise RuntimeError(f"pg_dump فشل: {result.stderr.strip() or result.stdout.strip()}")


def _run_pg_restore(params: dict, input_path: Path) -> None:
    env = os.environ.copy()
    if params.get("password"):
        env["PGPASSWORD"] = params["password"]
    # أولاً قم بحذف وإعادة إنشاء قاعدة البيانات (نبسط عبر drop/create)
    drop_cmd = [
        "dropdb",
        "-h", str(params["host"]),
        "-p", str(params["port"]),
        "-U", params["user"],
        "--if-exists",
        params["dbname"],
    ]
    create_cmd = [
        "createdb",
        "-h", str(params["host"]),
        "-p", str(params["port"]),
        "-U", params["user"],
        params["dbname"],
    ]
    restore_cmd = [
        "pg_restore",
        "-h", str(params["host"]),
        "-p", str(params["port"]),
        "-U", params["user"],
        "-d", params["dbname"],
        "-v",
        str(input_path),
    ]

    for cmd in (drop_cmd, create_cmd, restore_cmd):
        result = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=600)
        if result.returncode != 0:
            raise RuntimeError(f"أمر قاعدة البيانات فشل: {' '.join(cmd)}\n{result.stderr.strip() or result.stdout.strip()}")


@router.post("/api/settings/backup", response_model=ApiResponse, summary="أخذ نسخة احتياطية من قاعدة بيانات PostgreSQL")
async def backup_database(current_user: dict = Depends(get_current_user), _auth: object = require_permission("admin")):
    try:
        backup_dir = _ensure_backup_dir()
        timestamp = datetime.utcnow().strftime("%Y%m%d_%H%M%S")
        filename = f"ya_seen_erp_backup_{timestamp}.dump"
        output_path = backup_dir / filename

        params = _parse_pg_url(_get_db_url())
        _run_pg_dump(params, output_path)

        stat = output_path.stat()
        created_iso = datetime.utcfromtimestamp(stat.st_mtime).isoformat() + "Z"

        return ApiResponse(
            success=True,
            message="تم أخذ النسخة الاحتياطية بنجاح",
            data={
                "filename": filename,
                "file_path": str(output_path),
                "file_size": stat.st_size,
                "size_mb": round(stat.st_size / (1024 * 1024), 2),
                "created_at": created_iso,
            },
        )
    except Exception as e:
        logger.error(f"Backup failed: {e}", exc_info=True)
        return ApiResponse(success=False, message=f"فشل أخذ النسخة الاحتياطية: {str(e)}", errors=[str(e)])


@router.get("/api/settings/backups", response_model=ApiResponse, summary="قائمة بالنسخ الاحتياطية المحفوظة")
async def list_backups(current_user: dict = Depends(get_current_user), _auth: object = require_permission("admin")):
    try:
        backup_dir = _ensure_backup_dir()
        files = []
        for f in sorted(backup_dir.glob("*.dump"), key=lambda p: p.stat().st_mtime, reverse=True):
            stat = f.stat()
            created_iso = datetime.utcfromtimestamp(stat.st_mtime).isoformat() + "Z"
            files.append({
                "filename": f.name,
                "file_path": str(f),
                "size_bytes": stat.st_size,
                "size_mb": round(stat.st_size / (1024 * 1024), 2),
                "created_at": created_iso,
            })
        return ApiResponse(success=True, message="تم جلب النسخ الاحتياطية بنجاح", data={"backups": files, "total": len(files)})
    except Exception as e:
        logger.error(f"List backups failed: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/settings/maintenance-info", response_model=ApiResponse, summary="معلومات الصيانة: مجلد النسخ، حجم القاعدة، عدد الجداول")
async def maintenance_info(current_user: dict = Depends(get_current_user), _auth: object = require_permission("admin")):
    try:
        backup_dir = _ensure_backup_dir()
        info: Dict[str, Any] = {
            "backup_folder": str(backup_dir),
            "backup_count": 0,
            "backup_total_bytes": 0,
            "backup_total_mb": 0.0,
            "db_size": "",
            "db_size_bytes": 0,
            "table_count": 0,
            "db_name": "",
        }
        try:
            dumps = list(backup_dir.glob("*.dump"))
            info["backup_count"] = len(dumps)
            total = sum(f.stat().st_size for f in dumps)
            info["backup_total_bytes"] = total
            info["backup_total_mb"] = round(total / (1024 * 1024), 2)
        except Exception as be:
            logger.warning(f"Backup size scan failed: {be}")

        try:
            db_url = _get_db_url()
            params = _parse_pg_url(db_url)
            info["db_name"] = params.get("dbname") or ""
            import psycopg2
            conn = psycopg2.connect(
                host=params["host"], port=params["port"],
                user=params["user"], password=params["password"],
                dbname=params["dbname"],
            )
            try:
                with conn.cursor() as cur:
                    cur.execute("SELECT pg_database_size(current_database())")
                    row = cur.fetchone()
                    size_bytes = int(row[0]) if row and row[0] is not None else 0
                    info["db_size_bytes"] = size_bytes
                    info["db_size"] = f"{size_bytes / (1024 * 1024):.2f} MB"
                    cur.execute(
                        "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'"
                    )
                    trow = cur.fetchone()
                    info["table_count"] = int(trow[0]) if trow else 0
            finally:
                conn.close()
        except Exception as de:
            logger.warning(f"DB size query failed: {de}")

        return ApiResponse(success=True, message="تم جلب معلومات الصيانة", data=info)
    except Exception as e:
        logger.error(f"Maintenance info failed: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/settings/backup/download/{filename}", response_class=FileResponse, summary="تنزيل نسخة احتياطية")
async def download_backup(filename: str, current_user: dict = Depends(get_current_user), _auth: object = require_permission("admin")):
    backup_dir = _ensure_backup_dir()
    file_path = backup_dir / filename
    if not file_path.exists() or not file_path.is_file():
        raise HTTPException(status_code=404, detail="ملف النسخة الاحتياطية غير موجود")
    return FileResponse(path=str(file_path), filename=filename, media_type="application/octet-stream")


@router.post("/api/settings/restore", response_model=ApiResponse, summary="استعادة نسخة احتياطية (مع أخذ نسخة وقائية تلقائية)")
async def restore_database(request: RestoreRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("admin")):
    try:
        if not request.filename:
            return ApiResponse(success=False, message="يجب تحديد اسم ملف النسخة الاحتياطية", errors=["filename is required"])

        backup_dir = _ensure_backup_dir()
        file_path = backup_dir / request.filename
        if not file_path.exists() or not file_path.is_file():
            return ApiResponse(success=False, message="ملف النسخة الاحتياطية غير موجود", errors=[f"{request.filename} not found"])

        # أخذ نسخة وقائية تلقائية قبل الاستعادة
        safety_timestamp = datetime.utcnow().strftime("%Y%m%d_%H%M%S")
        safety_name = f"ya_seen_erp_safety_before_restore_{safety_timestamp}.dump"
        safety_path = backup_dir / safety_name
        shutil.copy2(file_path, safety_path)

        params = _parse_pg_url(_get_db_url())
        _run_pg_restore(params, file_path)

        return ApiResponse(
            success=True,
            message="تم استعادة النسخة الاحتياطية بنجاح",
            data={
                "restored_from": request.filename,
                "safety_backup": safety_name,
            },
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Restore failed: {e}", exc_info=True)
        return ApiResponse(success=False, message=f"فشل الاستعادة: {str(e)}", errors=[str(e)])
