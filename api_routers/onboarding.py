# api_routers/onboarding.py
"""
Onboarding Router - معالج البداية (بيانات الشركة والإعدادات المالية)
يخزن بيانات مرحلة الإعداد في KV Settings (فئة system) ليتشاركها تطبيق الإعدادات.
"""
from typing import Optional, Dict, Any
from fastapi import APIRouter, Depends
from pydantic import BaseModel

from api_routers.shared import bootstrap, logger, ApiResponse, get_current_user
from api_routers.shared.auth_deps import require_permission

router = APIRouter(prefix="/api/onboarding", tags=["onboarding"])

# نفس الفئة التي يكتب بها تعاقد الإعدادات حتى تظهر بيانات الشركة في تطبيق الإعدادات
CATEGORY = "system"

COMPANY_KEYS = {
    "name": "company_name",
    "logo": "company_logo",
    "address": "company_address",
    "city": "company_city",
    "country": "company_country",
    "phone": "company_phone",
    "email": "company_email",
    "commercial_registration": "commercial_registration",
}

# مفاتيح تُقرأ من فئة system لأغراض العرض المسبق
PREFILL_KEYS = (
    "invoice_prefix",
    "invoice_number_length",
    "auto_generate_number",
    "enable_system_notifications",
)


def _get_repo():
    from core.infrastructure.db.postgres.settings_repository import SettingsRepository
    return SettingsRepository()


def _parse_bool(value: Any, default: bool = False) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        return value.lower() in ("true", "1", "yes", "on")
    return default


# =============================================================================
# نماذج الطلبات
# =============================================================================

class CompanyInfoRequest(BaseModel):
    name: str = ""
    logo: str = ""
    address: str = ""
    city: str = ""
    country: str = ""
    phone: str = ""
    email: str = ""
    commercial_registration: str = ""


class FinancialInfoRequest(BaseModel):
    fiscal_start_month: int = 1
    multi_currency_enabled: bool = False


class SaveOnboardingRequest(BaseModel):
    company: Optional[Dict[str, Any]] = None
    financial: Optional[Dict[str, Any]] = None


# =============================================================================
# جلب حالة الإعداد الحالية
# =============================================================================

@router.get("", response_model=ApiResponse)
async def get_onboarding(current_user: dict = Depends(get_current_user)):
    try:
        repo = _get_repo()
        saved = repo.get_all(category=CATEGORY)

        company = {
            "name": saved.get("company_name", ""),
            "logo": saved.get("company_logo", ""),
            "address": saved.get("company_address", ""),
            "city": saved.get("company_city", ""),
            "country": saved.get("company_country", "LB"),
            "phone": saved.get("company_phone", ""),
            "email": saved.get("company_email", ""),
            "commercial_registration": saved.get("commercial_registration", ""),
        }
        financial = {
            "fiscal_start_month": int(saved.get("fiscal_year_start_month", 1) or 1),
            "multi_currency_enabled": _parse_bool(saved.get("multi_currency_enabled", False)),
        }

        # قيم مسبقة من الإعدادات الحالية لعرضها في الخيارات المتقدمة
        prefill = {key: saved.get(key) for key in PREFILL_KEYS}
        if prefill.get("invoice_number_length") is not None:
            try:
                prefill["invoice_number_length"] = int(prefill["invoice_number_length"])
            except (TypeError, ValueError):
                prefill["invoice_number_length"] = 5
        if prefill.get("invoice_prefix") is None:
            prefill["invoice_prefix"] = "INV"
        for key in ("auto_generate_number", "enable_system_notifications"):
            value = prefill.get(key)
            prefill[key] = _parse_bool(value) if value is not None else True

        return ApiResponse(success=True, message="تم جلب بيانات الإعداد",
                           data={"company": company, "financial": financial, "prefill": prefill})
    except Exception as e:
        logger.error(f"Error reading onboarding: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# حفظ بيانات الإعداد
# =============================================================================

@router.post("", response_model=ApiResponse)
async def save_onboarding(request: SaveOnboardingRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("settings.update_settings")):
    try:
        repo = _get_repo()
        data: Dict[str, Any] = {}

        if request.company:
            for key, saved_key in COMPANY_KEYS.items():
                value = request.company.get(key, "")
                data[saved_key] = value if value is not None else ""

        if request.financial:
            month = request.financial.get("fiscal_start_month")
            if month is None:
                month = 1
            data["fiscal_year_start_month"] = str(int(month))
            data["multi_currency_enabled"] = "true" if bool(
                request.financial.get("multi_currency_enabled", False)) else "false"

        if data:
            repo.set_bulk(data, category=CATEGORY)

        return ApiResponse(success=True, message="تم حفظ بيانات الإعداد بنجاح")
    except Exception as e:
        logger.error(f"Error saving onboarding: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])