"""
YAseen ERP — واجهة برمجة المساعد الذكي
========================================

نقاط النهاية (كلها تحت ``/api/ai``):

- ``GET  /api/ai/status``          — حالة الاتصال + المزوّد + مسار الملف + عدد النماذج.
- ``POST /api/ai/connect``          — اتصال بضغطة واحدة (اكتشاف تلقائي أو مسار يدوي).
- ``POST /api/ai/disconnect``       — قطع الاتصال (لا يعطّل النظام).
- ``GET  /api/ai/models``           — قائمة النماذج مع تصنيف مجاني/مدفوع.
- ``GET  /api/ai/providers``        — سجل المزوّدين (للتوسّع المستقبلي).
- ``POST /api/ai/chat``             — محادثة تُرجع مسودة أو شرحاً.
- ``POST /api/ai/explain-record``   — شرح سجل مالي موجود.
- ``GET  /api/ai/settings``         — سياسة الاستخدام (مجاني/مدفوع/مسودات).
- ``PUT  /api/ai/settings``         — تحديث السياسة بلا مسّ بتبويب الإعدادات.

قواعد السلامة:
1. **كل** نقطة نهاية تُرجع ``ApiResponse`` ولا ترفع استثناء (500) أبداً.
2. غياب OpenCode أو تعطّله = حالة ``connected: false`` + سبب عربي واضح.
3. **الحجب الصارم للنماذج المدفوعة** يتم في الخادم، لا في الواجهة.
4. لا ترحيل تلقائي: المسودة تُعاد للمستخدم فقط.
"""

from __future__ import annotations

import json as _json
import logging
import time
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field

from api_routers.shared import ApiResponse, bootstrap, get_current_user

logger = logging.getLogger(__name__)

router = APIRouter(prefix="", tags=["ai-assistant"])

#: مفاتيح سياسة المساعد في جدول الإعدادات (فئة ``advanced``).
_AI_SETTING_KEYS = (
    "ai_enabled",
    "ai_provider_id",
    "ai_default_model",
    "ai_binary_path",
    "ai_server_url",
    # عقد المزوّدين المفتوحين: عنوان الخدمة والمهلة والمزوّد الاحتياطي.
    # كانت هذه الثلاثة حبيسة ``remote_provider.PROVIDER_CATALOGUE``، فلم
    # يستطع المستخدم تثبيت عنوان خاص بمزوّد متوافق مع OpenAI ولا ضبط مهلة
    # أطول لمزوّد بطيء. صارت الآن جزءاً من سياسة المساعد المحفوظة.
    "ai_base_url",
    "ai_provider_timeout",
    "ai_fallback_provider_id",
    "ai_free_models_only",
    "ai_paid_models_enabled",
    "ai_draft_only_mode",
    "ai_auto_connect",
    "ai_share_customers",
    "ai_share_items",
    "ai_share_accounts",
    "ai_share_balances",
    "ai_temperature",
    "ai_max_history",
)

#: القيم الافتراضية — مجاني حصراً ومسودات فقط.
_AI_DEFAULTS: Dict[str, str] = {
    "ai_enabled": "true",
    "ai_provider_id": "opencode",
    "ai_default_model": "",
    "ai_binary_path": "",
    "ai_server_url": "http://127.0.0.1:4096",
    "ai_base_url": "",
    "ai_provider_timeout": "60",
    "ai_fallback_provider_id": "",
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
}

#: المفاتيح المنطقية التي تُقرأ كـ bool في الواجهة.
_AI_BOOL_KEYS = (
    "ai_enabled",
    "ai_free_models_only",
    "ai_paid_models_enabled",
    "ai_draft_only_mode",
    "ai_auto_connect",
    "ai_share_customers",
    "ai_share_items",
    "ai_share_accounts",
    "ai_share_balances",
)


# =============================================================================
# نماذج الطلبات
# =============================================================================


class AIConnectRequest(BaseModel):
    """طلب اتصال — كل الحقول اختيارية، والاكتشاف تلقائي افتراضياً."""

    manual_path: Optional[str] = Field(
        None, description="مسار opencode.exe المحدد يدوياً"
    )
    provider_id: Optional[str] = Field(None, description="معرّف المزوّد المطلوب")
    server_url: Optional[str] = Field(None, description="عنوان خادم OpenCode المحلي")
    save_path: bool = Field(True, description="حفظ المسار المكتشف في الإعدادات")


class AIChatMessageIn(BaseModel):
    role: str = "user"
    content: str = ""


class AIChatRequest(BaseModel):
    """طلب محادثة مع المساعد المحاسبي."""

    message: str = Field(..., min_length=1, description="نص طلب المستخدم")
    history: List[AIChatMessageIn] = Field(
        default_factory=list, description="سجل المحادثة السابق"
    )
    model_id: Optional[str] = Field(None, description="النموذج المطلوب")
    provider_id: Optional[str] = Field(None, description="المزوّد المطلوب")
    want_draft: bool = Field(True, description="هل نطلب مسودة؟")
    share_context: bool = Field(
        True, description="هل نشارك سياق المنشأة (عملاء/أصناف/حسابات)؟"
    )


class AIExplainRequest(BaseModel):
    """طلب شرح سجل مالي."""

    record_kind: str = Field("invoice", description="invoice|journal_entry|report|customer")
    record_id: Optional[str] = None
    record_summary: Dict[str, Any] = Field(
        default_factory=dict, description="بيانات السجل كما تعرضها الشاشة"
    )
    question: str = Field("", description="سؤال إضافي اختياري")
    model_id: Optional[str] = None
    provider_id: Optional[str] = None


class AISettingsRequest(BaseModel):
    """تحديث سياسة المساعد الذكي."""

    ai_enabled: Optional[bool] = None
    ai_provider_id: Optional[str] = None
    ai_default_model: Optional[str] = None
    ai_binary_path: Optional[str] = None
    ai_server_url: Optional[str] = None
    # حقول المزوّدين المفتوحين — يحتاجها المعالج وشاشة الإعدادات لضبط
    # عنوان الخدمة والنموذج والمهلة، وتفعيل المزوّد أو تعطيله كلياً.
    # ``ai_default_model`` هو حقل النموذج (اسمه القديم بقي للتوافق).
    ai_base_url: Optional[str] = None
    ai_provider_timeout: Optional[float] = Field(default=None, ge=5, le=600)
    ai_fallback_provider_id: Optional[str] = None
    ai_free_models_only: Optional[bool] = None
    ai_paid_models_enabled: Optional[bool] = None
    ai_draft_only_mode: Optional[bool] = None
    ai_auto_connect: Optional[bool] = None
    ai_share_customers: Optional[bool] = None
    ai_share_items: Optional[bool] = None
    ai_share_accounts: Optional[bool] = None
    ai_share_balances: Optional[bool] = None
    ai_temperature: Optional[float] = None
    ai_max_history: Optional[int] = None


class AIConfigRequest(BaseModel):
    """عقد ضبط المزوّد — نفس عقد المعالج كي يتشارك الاثنان حالة واحدة.

    لا نكرّر حقلاً ولا نغيّر اسماً: أي مزوّد يُضبط من المعالج يظهر مضبوطاً
    في الإعدادات والعكس، لأن الاثنين يكتبان في المفاتيح نفسها.
    """

    provider_id: str = Field(default="opencode", max_length=80)
    base_url: str = Field(default="", max_length=500)
    model: str = Field(default="", max_length=200)
    timeout: float = Field(default=60.0, ge=5.0, le=600.0)
    enabled: bool = False
    fallback_provider_id: str = Field(default="", max_length=80)
    #: مفتاح جديد. الفارغ يعني «أبقِ المفتاح المحفوظ كما هو».
    api_key: str = Field(default="", max_length=500)
    #: مسح المفتاح المحفوظ لهذا المزوّد (لا يمسّ مفاتيح غيره).
    clear_key: bool = False


class AITestRequest(BaseModel):
    """طلب اختبار اتصال — كل الحقول اختيارية: يُختبر المحفوظ إن غابت."""

    provider_id: str = Field(default="", max_length=80)
    base_url: str = Field(default="", max_length=500)
    model: str = Field(default="", max_length=200)
    timeout: Optional[float] = Field(default=None, ge=5.0, le=600.0)


# =============================================================================
# أدوات داخلية
# =============================================================================


def _as_bool(value: Any, default: bool = False) -> bool:
    """تحويل آمن للقيم المنطقية المخزّنة كنصوص."""

    if isinstance(value, bool):
        return value
    if value is None:
        return default
    text = str(value).strip().lower()
    if text in ("true", "1", "yes", "on", "نعم"):
        return True
    if text in ("false", "0", "no", "off", "لا"):
        return False
    return default


def _require_wizard_admin():
    """حارس تعديل سياسة المساعد: مدير النظام وحده.

    مستنسخ من :func:`api_routers.setup._require_wizard_admin` بالشرط نفسه
    حرفياً، لأن شاشة الإعدادات والمعالج يكتبان في المفاتيح نفسها؛ لو
    اختلف الحارسان لصار بإمكان مستخدم عادي تغيير ما منعه المعالج.
    """

    def _dependency(user: Dict[str, Any] = Depends(get_current_user)) -> Dict[str, Any]:
        if user.get("is_super_admin"):
            return user
        roles = {str(r).strip().lower() for r in (user.get("roles") or [])}
        if "admin" in roles:
            return user
        permissions = {str(p).strip().lower() for p in (user.get("permissions") or [])}
        if permissions & {
            "system_config",
            "settings.manage_users",
            "manage_users",
        }:
            return user
        raise HTTPException(
            status_code=403,
            detail="إعداد المساعد الذكي متاح لمدير النظام فقط.",
        )

    return _dependency


#: مفتاح سياسة الرؤية الذي يحكم ظهور أدوات الذكاء الاصطناعي لغير المدير،
#: ومفاتيح السياسة الخمسة كلها — عقد مغلق مع :mod:`api_routers.setup`.
VISIBILITY_POLICY_KEY = "user_visibility_policy"
VISIBILITY_AI_KEY = "visibility_ai_tools"


def _read_visibility_policy() -> Dict[str, Any]:
    """سياسة رؤية المستخدمين كما حفظها المعالج — أو الافتراضي الآمن.

    الافتراضي عند أي عطل: **مخفي**. الضرر من إظهار أدوات الذكاء
    الاصطناعي لدور لا يملكها أكبر من ضرر إخفائها حتى يوسّعها المدير.
    """

    policy: Dict[str, Any] = {VISIBILITY_AI_KEY: False}
    try:
        from core.infrastructure.db.postgres.settings_repository import (
            SettingsRepository,
        )

        stored = SettingsRepository().get_all() or {}
        raw = stored.get(VISIBILITY_POLICY_KEY)
        if isinstance(raw, dict):
            policy.update(raw)
        elif isinstance(raw, str) and raw.strip().startswith("{"):
            parsed = _json.loads(raw)
            if isinstance(parsed, dict):
                policy.update(parsed)
    except Exception:  # noqa: BLE001 — فشل القراءة يعني إخفاءً لا استثناء
        logger.warning("ai.visibility.read_failed", exc_info=True)
    return policy


def ai_tools_visible(user: Optional[Dict[str, Any]]) -> bool:
    """هل يرى هذا المستخدم أدوات الذكاء الاصطناعي؟

    المدير يرى دائماً (سياسة الرؤية تُقيّد غيره)، وغيره يرى فقط إذا
    فُتح المفتاح صراحةً من المعالج. شرط «المدير» هنا هو شرط
    :func:`_require_wizard_admin` حرفياً — لو اختلفا لَما رآها من يملك
    تعديلها، فصارت السياسة عصيّة على من يستطيع توسيعها.
    """

    if not user:
        return False
    if user.get("is_super_admin"):
        return True
    roles = {str(r).strip().lower() for r in (user.get("roles") or [])}
    if "admin" in roles:
        return True
    permissions = {str(p).strip().lower() for p in (user.get("permissions") or [])}
    if permissions & {
        "system_config",
        "settings.manage_users",
        "manage_users",
    }:
        return True
    return _as_bool(_read_visibility_policy().get(VISIBILITY_AI_KEY), False)


#: الرسالة الموحّدة حين تُحجب الأدوات عن دور لا يملكها.
MSG_AI_HIDDEN = (
    "أدوات الذكاء الاصطناعي غير متاحة لدورك. راجع مدير النظام إن كنت تحتاجها."
)


def require_ai_visible(
    user: Dict[str, Any] = Depends(get_current_user),
) -> Dict[str, Any]:
    """تبعية الحراسة: توكن صالح **و** أدوات الذكاء الاصطناعي مرئية للدور.

    تُستخدم على كل مسار تنفيذي (اتصال، محادثة، نماذج، قوالب) فلا يكفي
    أن يُخفي المعالج التبويبَ في الواجهة: من يعرف العنوان يصل مباشرة.
    """

    if not ai_tools_visible(user):
        raise HTTPException(status_code=403, detail=MSG_AI_HIDDEN)
    return user


#: تصنيف أسباب فشل «اختبار الاتصال» إلى أربع حالات يفهمها المستخدم.
#: التصنيف يُشتقّ من ``error_reason`` الذي يُنتجه المزوّد نفسه، فلا
#: نخترع حالة لا وجود لها في الاستجابة الحقيقية.
_TEST_FAILURE_KINDS: Dict[str, str] = {
    "unauthorized": "auth_error",
    "no_key": "auth_error",
    "missing_api_key": "auth_error",
    "auth_error": "auth_error",
    "forbidden": "auth_error",
    "unreachable": "unreachable",
    "no_endpoint": "unreachable",
    "disabled": "unreachable",
    "not_found": "unreachable",
    "dns_error": "unreachable",
    "transport_error": "unreachable",
    "model_unavailable": "unsupported_model",
    "no_model": "unsupported_model",
    "models_unavailable": "unsupported_model",
    "model_not_found": "unsupported_model",
    "no_free_models": "unsupported_model",
    "paid_model_blocked": "unsupported_model",
    "timeout": "timeout",
    "rate_limited": "timeout",
}


def _classify_test_failure(error_reason: str) -> str:
    """يصنّف سبب الفشل في واحدة من أربع حالات معروفة."""

    reason = str(error_reason or "").strip().lower()
    if not reason:
        return ""
    return _TEST_FAILURE_KINDS.get(reason, "unreachable")


def _catalogue_index() -> Dict[str, Dict[str, Any]]:
    """فهرس الكتالوج بحسب ``provider_id`` — فارغ إن تعذّر استيراده."""

    try:
        from core.services.ai.remote_provider import PROVIDER_CATALOGUE

        return {
            str(item.get("provider_id") or ""): dict(item)
            for item in PROVIDER_CATALOGUE
            if isinstance(item, dict)
        }
    except Exception:  # noqa: BLE001
        logger.debug("ai.catalogue.unavailable")
        return {}


def _key_state(provider_id: str) -> Dict[str, Any]:
    """حالة مفتاح مزوّد واحد — بلا كشفه إطلاقاً.

    مفاتيح المزوّدين منفصلة في المخزن باسم مشتقّ من ``provider_id``،
    فتبديل مزوّد لا يمسح مفتاح غيره ولا يستعيره.
    """

    try:
        from core.security import secret_store
        from core.services.ai.remote_provider import secret_name_for

        value = secret_store.get_secret(secret_name_for(provider_id))
        return {"has_key": bool(value), "key_masked": secret_store.mask(value) if value else ""}
    except Exception:  # noqa: BLE001 — غياب المفتاح ليس خطأً
        logger.debug("ai.key_state.unavailable provider=%s", provider_id)
        return {"has_key": False, "key_masked": ""}


def _provider_payload(
    *,
    provider_id: str,
    display_name: str,
    kind: str,
    description_ar: str,
    supports_model_switch: bool,
    supports_vision: bool,
    is_default: bool,
    active_id: str,
    fallback_id: str,
    needs_key: bool,
    default_base_url: str = "",
    default_model: str = "",
) -> Dict[str, Any]:
    """شكل بطاقة المزوّد الذي تقرأه الواجهة — عقد واحد لكل الشاشات."""

    key_state = _key_state(provider_id)
    return {
        "provider_id": provider_id,
        "display_name": display_name,
        "kind": kind,
        "adapter_family": _adapter_family(provider_id),
        "supports_model_switch": supports_model_switch,
        "supports_vision": supports_vision,
        "description_ar": description_ar,
        "is_default": is_default,
        "needs_key": bool(needs_key),
        "has_key": bool(key_state.get("has_key")),
        "key_masked": str(key_state.get("key_masked") or ""),
        "is_active": provider_id == (active_id or ""),
        "is_fallback": provider_id == (fallback_id or ""),
        "default_base_url": default_base_url,
        "default_model": default_model,
    }


def _adapter_family(provider_id: str) -> str:
    """عائلة المحوّل: شكل واجهة المزوّد (OpenAI/Anthropic/Gemini/محلي)."""

    try:
        from core.services.ai.remote_provider import adapter_family_for

        return adapter_family_for(provider_id)
    except Exception:  # noqa: BLE001
        return "openai_compatible"


def _read_ai_settings() -> Dict[str, Any]:
    """قراءة سياسة المساعد من جدول الإعدادات بلا استثناء."""

    merged: Dict[str, Any] = dict(_AI_DEFAULTS)
    try:
        from core.infrastructure.db.postgres.settings_repository import (
            SettingsRepository,
        )

        stored = SettingsRepository().get_all(category="advanced") or {}
        for key in _AI_SETTING_KEYS:
            if key in stored and stored[key] is not None:
                merged[key] = stored[key]
    except Exception:  # noqa: BLE001 — الإعدادات إثراء لا شرط
        logger.warning("ai.settings.read_failed", exc_info=True)

    # المسار المحلي يكمّل قاعدة البيانات: إن غاب أو كان فارغاً نقرأ
    # ``data/local_settings.json`` كي يبقى الاتصال بعد إعادة التشغيل.
    if not str(merged.get("ai_binary_path") or "").strip():
        local_path = _read_local_binary_path()
        if local_path:
            merged["ai_binary_path"] = local_path
            logger.info(
                "ai.settings.local_fallback | key=ai_binary_path | value=%s | "
                "reason=empty_in_database",
                local_path,
            )
        else:
            logger.debug(
                "ai.settings.local_fallback_empty | key=ai_binary_path | "
                "reason=no_saved_path_anywhere",
            )

    result: Dict[str, Any] = {}
    for key, value in merged.items():
        result[key] = _as_bool(value) if key in _AI_BOOL_KEYS else value
    result["ai_temperature"] = _safe_float(result.get("ai_temperature"), 0.15)
    result["ai_max_history"] = _safe_int(result.get("ai_max_history"), 6)
    result["ai_provider_timeout"] = _safe_float(
        result.get("ai_provider_timeout"), 60.0
    )
    return result


def _safe_float(value: Any, default: float) -> float:
    try:
        return float(str(value).strip())
    except (TypeError, ValueError):
        return default


def _safe_int(value: Any, default: int) -> int:
    try:
        return int(float(str(value).strip()))
    except (TypeError, ValueError):
        return default


#: سجل المزوّدين المبني بسياسة المستخدم — يُبنى مرة لكل بصمة إعدادات.
#: إعادة بناء السجل في كل طلب تُنشئ نسخة جديدة من مزوّد OpenCode (بحث عن
#: الملف التنفيذي في كل مرة)، ونتجاهل تكلفة ذلك لأن الإعدادات نادراً ما
#: تتغيّر: البصمة تتغيّر فقط عند حفظها.
_REGISTRY_CACHE: Dict[tuple, Any] = {}


def _provider_configs(settings: Dict[str, Any]) -> Optional[Dict[str, Dict[str, Any]]]:
    """يحوّل سياسة المساعد المحفوظة إلى خريطة إعدادات يفهمها السجل.

    المزوّد المحلي (``opencode``) لا يُمرَّر له شيء: يقرأ موقعه وأرقام
    اتصاله من ملفه المحلي، وأي ``base_url`` هنا قد يفسد اتصاله العامل.
    """

    provider_id = str(settings.get("ai_provider_id") or "").strip()
    if not provider_id or provider_id == "opencode":
        return None
    return {
        provider_id: {
            "base_url": str(settings.get("ai_base_url") or "").strip(),
            "model": str(settings.get("ai_default_model") or "").strip(),
            "timeout": _safe_float(settings.get("ai_provider_timeout"), 60.0),
            "enabled": _as_bool(settings.get("ai_enabled"), True),
            "fallback_provider_id": str(
                settings.get("ai_fallback_provider_id") or ""
            ).strip(),
        }
    }


def _registry(configs: Optional[Dict[str, Dict[str, Any]]]):
    """سجل مزوّدين مبني على ``configs`` — مع تخزين مؤقت بالمحتوى."""

    from core.services.ai.registry import build_default_registry

    key = tuple(
        sorted(
            (pid, tuple(sorted(cfg.items())))
            for pid, cfg in (configs or {}).items()
        )
    )
    cached = _REGISTRY_CACHE.get(key)
    if cached is not None:
        return cached
    built = build_default_registry(configs)
    # حدّ بسيط كي لا تتضخّم الذاكرة عند تبديل الإعدادات كثيراً.
    if len(_REGISTRY_CACHE) >= 8:
        _REGISTRY_CACHE.clear()
    _REGISTRY_CACHE[key] = built
    return built


def _provider():
    """يعيد المزوّد المختار وفق السياسة المحفوظة، أو ``None`` بلا استثناء."""

    settings = _read_ai_settings()
    provider_id = str(settings.get("ai_provider_id") or "opencode")
    try:
        reg = _registry(_provider_configs(settings))
        return reg.get(provider_id) or reg.get(reg.default_id or "")
    except Exception:  # noqa: BLE001
        logger.warning("ai.provider.resolve_failed", exc_info=True)
        return None


def _provider_for(provider_id: str, settings: Dict[str, Any]):
    """مزوّد بعينه: النشط كما هو، وغيره بسجلّ مؤقّت من الفهرس.

    غرضها **الاستعراض** لا التبديل: ترشيح قائمة النماذج لمزوّد غير نشط
    لا يغيّر السياسة المحفوظة ولا يكتب شيئاً في قاعدة البيانات. مزوّد غير
    معروف يعيد ``None`` كي تعرض الواجهة «لا مزوّد» بدل قائمة مضلّلة.
    """

    pid = str(provider_id or "").strip()
    active_id = str(settings.get("ai_provider_id") or "opencode").strip() or "opencode"
    if not pid or pid == active_id:
        return _provider()
    try:
        configs = {
            pid: {
                # بلا عنوان/نموذج محفوظين: تُقرأ افتراضيات الفهرس، والمزوّد
                # المفتوح النهاية يعود إلى كتالوجه الاحتياطي بلا شبكة.
                "base_url": "",
                "model": "",
                "timeout": _safe_float(settings.get("ai_provider_timeout"), 60.0),
                "enabled": True,
                "fallback_provider_id": str(
                    settings.get("ai_fallback_provider_id") or ""
                ).strip(),
            }
        }
        return _registry(configs).get(pid)
    except Exception:  # noqa: BLE001
        logger.warning("ai.provider.resolve_failed provider=%s", pid, exc_info=True)
        return None


def _model_payload(model: Any) -> Dict[str, Any]:
    """يحوّل ``ModelInfo`` إلى قاموس للواجهة."""

    return {
        "model_id": model.model_id,
        "qualified_id": model.qualified_id,
        "display_name": model.display_name,
        "provider_id": model.provider_id,
        "is_free": model.is_free,
        "is_paid": not model.is_free,
        #: يعمل على هذا الجهاز (وكيل محلي): بلا إنترنت ولا مفتاح ولا كلفة.
        #: التصنيف تصريح من المزوّد لا قائمة أسماء مجمّدة — أي مزوّد محلي
        #: جديد يظهر مصنَّفاً تلقائياً.
        "is_local": bool(getattr(model, "is_local", False)),
        "cost_input": model.cost_input,
        "cost_output": model.cost_output,
        "context_window": model.context_window,
        "max_output": model.max_output,
        "supports_reasoning": model.supports_reasoning,
        "supports_toolcall": model.supports_toolcall,
        "supports_vision": model.supports_vision,
        "status": model.status,
    }


def _status_payload(provider: Any, settings: Dict[str, Any]) -> Dict[str, Any]:
    """يجمع حالة الاتصال الكاملة المعروضة في شاشة الإعدادات والمحادثة."""

    payload: Dict[str, Any] = {
        "connected": False,
        "provider": settings.get("ai_provider_id") or "opencode",
        "provider_name": "OpenCode",
        "binary_path": "",
        "endpoint": "",
        "version": "",
        "transport": "",
        "available_models": 0,
        "free_models": 0,
        "paid_models": 0,
        "free_models_only": bool(settings.get("ai_free_models_only", True)),
        "paid_models_enabled": bool(settings.get("ai_paid_models_enabled", False)),
        "draft_only_mode": bool(settings.get("ai_draft_only_mode", True)),
        "default_model": settings.get("ai_default_model") or "",
        "error_reason": "",
        "error_message_ar": "",
        "is_available": False,
        "local_models": 0,
    }

    if provider is None:
        payload["error_reason"] = "unknown_provider"
        payload["error_message_ar"] = "مزوّد الذكاء الاصطناعي غير مسجّل."
        return payload

    try:
        health = provider.health_check() or {}
    except Exception:  # noqa: BLE001
        logger.warning("ai.status.health_failed", exc_info=True)
        health = {}

    payload.update(
        {
            "connected": bool(health.get("connected")),
            "binary_path": health.get("binary_path") or "",
            "endpoint": health.get("endpoint") or "",
            "version": health.get("version") or "",
            "transport": health.get("transport") or "",
            "error_reason": health.get("error_reason") or "",
        }
    )

    if payload["connected"]:
        try:
            models = provider.list_models() or []
        except Exception:  # noqa: BLE001
            logger.warning("ai.status.models_failed", exc_info=True)
            models = []
        payload["available_models"] = len(models)
        payload["free_models"] = sum(1 for m in models if m.is_free)
        payload["paid_models"] = sum(1 for m in models if not m.is_free)
        payload["local_models"] = sum(
            1 for m in models if bool(getattr(m, "is_local", False))
        )

    from core.services.ai.assistant import error_message_ar

    payload["error_message_ar"] = (
        error_message_ar(payload["error_reason"]) if payload["error_reason"] else ""
    )
    # «متاح» يعني: مزوّد مسجّل + نموذج قابل للاستخدام ضمن السياسة الحالية.
    payload["is_available"] = bool(payload["connected"]) and (
        payload["free_models"] > 0 if payload["free_models_only"] else payload["available_models"] > 0
    )
    return payload


def _save_settings(values: Dict[str, Any]) -> int:
    """يحفظ مفاتيح السياسة في فئة ``advanced`` ويعيد عدد المحفوظ."""

    clean: Dict[str, str] = {}
    for key, value in values.items():
        if key not in _AI_SETTING_KEYS or value is None:
            continue
        if isinstance(value, bool):
            clean[key] = "true" if value else "false"
        else:
            clean[key] = str(value)
    if not clean:
        return 0
    from core.infrastructure.db.postgres.settings_repository import SettingsRepository

    return int(SettingsRepository().set_bulk(clean, category="advanced") or 0)


def _read_local_binary_path() -> str:
    """يقرأ ``ai_binary_path`` من ``data/local_settings.json`` — أو ``""``."""

    try:
        from core import paths as core_paths

        local_file = getattr(core_paths, "LOCAL_SETTINGS_FILE", None)
        if not local_file:
            return ""
        data = core_paths.read_json(local_file, default={}) or {}
        if not isinstance(data, dict):
            return ""
        return str(data.get("ai_binary_path") or "").strip()
    except Exception:  # noqa: BLE001 — القراءة المحلية إثراء لا شرط
        logger.debug("ai.connect.local_settings_read_failed")
        return ""


def _persist_binary_path(resolved_path: str) -> None:
    """يحفظ مسار OpenCode المُطبَّع في الموضعين معاً كي يصمد بعد إعادة التشغيل.

    1. ``data/local_settings.json`` — عبر :mod:`core.paths` (منطقة البيانات
       المعزولة)، وهو الملف الذي يقرأه المزوّد قبل الاكتشاف التلقائي.
    2. جدول الإعدادات (فئة ``advanced``) — كي تبقى القيمة مع النسخ الاحتياطية.

    لا يرفع استثناءً أبداً: كل كتابة معزولة بحدّها.
    """

    path_text = str(resolved_path or "").strip()
    if not path_text:
        return

    # (1) الملف المحلي.
    try:
        from core import paths as core_paths

        local_file = getattr(core_paths, "LOCAL_SETTINGS_FILE", None)
        if local_file:
            current = core_paths.read_json(local_file, default={}) or {}
            if not isinstance(current, dict):
                current = {}
            current["ai_binary_path"] = path_text
            current["ai_binary_path_updated_at"] = time.strftime(
                "%Y-%m-%dT%H:%M:%S"
            )
            if not core_paths.write_json(local_file, current):
                logger.warning("ai.connect.local_settings_write_failed")
    except Exception:  # noqa: BLE001 — الحفظ المحلي إثراء لا شرط
        logger.warning("ai.connect.local_settings_failed", exc_info=True)

    # (2) قاعدة البيانات.
    try:
        _save_settings({"ai_binary_path": path_text})
    except Exception:  # noqa: BLE001
        logger.warning("ai.connect.settings_write_failed", exc_info=True)


def _build_context(user_text: str, *, share_context: bool):
    """يبني سياق المحاسبة من قاعدة البيانات بلا استثناء."""

    from core.services.ai.context import AccountingContext, AccountingContextBuilder

    context_builder = AccountingContextBuilder()
    if not share_context:
        # المستخدم أغلق مشاركة السياق: العملة والتسميات فقط، بلا بيانات عملاء.
        return context_builder.build(user_text, uow=None)

    try:
        with bootstrap.uow() as uow:
            return context_builder.build(user_text, uow=uow)
    except Exception:  # noqa: BLE001 — السياق إثراء لا شرط
        logger.warning("ai.context.build_failed", exc_info=True)
        return AccountingContext(base_currency="USD")


# =============================================================================
# نقاط النهاية
# =============================================================================


def _hidden_response() -> ApiResponse:
    """ردّ موحّد حين تُحجب أدوات الذكاء الاصطناعي عن دور المستخدم.

    ``success=False`` هنا مقصود: الطلب لم يُنفَّذ أصلاً، وإظهار نجاح وهمي
    كان سيجعل الواجهة تعرض «تم» بلا أي عمل.
    """

    return ApiResponse(
        success=False,
        message=MSG_AI_HIDDEN,
        data={"visible": False, "error_reason": "not_visible"},
        errors=["not_visible"],
    )


@router.get("/api/ai/status", response_model=ApiResponse)
def ai_status(current_user: dict = Depends(get_current_user)):
    """حالة الاتصال بمزوّد الذكاء الاصطناعي — لا يفشل أبداً."""

    try:
        if not ai_tools_visible(current_user):
            return _hidden_response()
        settings = _read_ai_settings()
        payload = _status_payload(_provider(), settings)
        payload["visible"] = True
        message = (
            "المساعد الذكي متصل" if payload["connected"] else "المساعد الذكي غير متصل"
        )
        return ApiResponse(success=True, message=message, data=payload)
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.status.failed")
        return ApiResponse(
            success=True,
            message="تعذّر قراءة حالة المساعد الذكي",
            data={
                "connected": False,
                "provider": "opencode",
                "provider_name": "OpenCode",
                "available_models": 0,
                "free_models": 0,
                "paid_models": 0,
                "error_reason": "internal_error",
                "error_message_ar": "تعذّر قراءة حالة المساعد الذكي.",
                "is_available": False,
            },
            errors=[str(exc)],
        )


@router.post("/api/ai/connect", response_model=ApiResponse)
def ai_connect(
    request: AIConnectRequest,
    current_user: dict = Depends(require_ai_visible),
):
    """اتصال بضغطة واحدة: اكتشاف تلقائي، أو مسار يدوي عند الحاجة."""

    try:
        from core.services.ai.assistant import error_message_ar

        settings = _read_ai_settings()
        provider_id = request.provider_id or settings.get("ai_provider_id") or "opencode"
        # السجل يُبنى بسياسة المستخدم المحفوظة (عنوان/نموذج/مهلة).
        # الاعتماد على السجل المشترك كان يُهمل ما حفظه المستخدم من
        # ``/api/ai/config`` فيتصل المزوّد بعنوانه الافتراضي دائماً.
        ai_registry = _registry(_provider_configs(settings))
        try:
            provider = ai_registry.require(provider_id)
        except Exception:  # noqa: BLE001
            provider = ai_registry.get(ai_registry.default_id or "opencode")
        if provider is None:
            return ApiResponse(
                success=False,
                message="مزوّد الذكاء الاصطناعي غير مسجّل في النظام.",
                data={
                    "connected": False,
                    "error_reason": "unknown_provider",
                    "error_message_ar": "مزوّد الذكاء الاصطناعي غير مسجّل في النظام.",
                },
                errors=["unknown_provider"],
            )

        # 1) المسار اليدوي يتقدّم على الاكتشاف التلقائي.
        manual = (request.manual_path or "").strip() or None
        if manual is None:
            # المسار المحفوظ مسبقاً يُجرَّب أولاً (الأسرع والأدق).
            saved = str(settings.get("ai_binary_path") or "").strip()
            manual = saved or None

        # 2) خادم محلي محدد يدوياً.
        if request.server_url:
            try:
                provider.set_server_url(request.server_url)  # type: ignore[attr-defined]
            except Exception:  # noqa: BLE001
                logger.debug("ai.connect.server_url_unsupported")

        # 3) الاتصال الكامل: تطبيع ← تحقّق بـ``--version`` ← تشغيل الخدمة
        #    المحلية عند الحاجة ← تأكيد الجاهزية. لا يرفع استثناءً أبداً.
        if hasattr(provider, "ensure_connected"):
            report = provider.ensure_connected(  # type: ignore[attr-defined]
                manual_path=manual, start_server=True, wait_seconds=25.0
            )
        else:
            # مزوّد بسيط بلا الطبقة الجديدة: نكتفي بالفحص الموحّد.
            report = {}
            try:
                provider.discover(manual_path=manual)  # type: ignore[attr-defined]
            except Exception:  # noqa: BLE001
                logger.warning("ai.connect.discover_failed", exc_info=True)
            health = {}
            try:
                health = provider.health_check() or {}
            except Exception:  # noqa: BLE001
                logger.warning("ai.connect.health_failed", exc_info=True)
            report = {
                "connected": bool(health.get("connected")),
                "binary_path": str(health.get("binary_path") or ""),
                "endpoint": str(health.get("endpoint") or ""),
                "transport": str(health.get("transport") or ""),
                "version": str(health.get("version") or ""),
                "error_reason": str(health.get("error_reason") or ""),
                "message_ar": "",
                "normalized_path": "",
            }

        if not report.get("connected"):
            reason = str(report.get("error_reason") or "not_found")
            payload = _status_payload(provider, settings)
            payload["connected"] = False
            payload["error_reason"] = reason
            payload["error_message_ar"] = str(
                report.get("message_ar") or error_message_ar(reason)
            )
            # تفاصيل التشخيص تُعرض في الواجهة كي يعرف المستخدم السبب بدقة.
            payload["normalized_path"] = str(report.get("normalized_path") or "")
            payload["launcher"] = str(
                (report.get("probe") or {}).get("launcher") or ""
            )
            payload["server_started"] = bool(report.get("server_started"))
            return ApiResponse(
                success=False,
                message=payload["error_message_ar"],
                data=payload,
                errors=[reason],
            )

        # 4) حفظ المسار المُطبَّع كي يكون الاتصال التالي فورياً — في
        #    ``data/local_settings.json`` (محلي) وجدول الإعدادات (دائم) معاً.
        resolved_path = str(
            report.get("normalized_path") or report.get("binary_path") or ""
        ).strip()
        if request.save_path and resolved_path:
            try:
                _persist_binary_path(resolved_path)
            except Exception:  # noqa: BLE001
                logger.warning("ai.connect.save_path_failed", exc_info=True)

        payload = _status_payload(provider, _read_ai_settings())
        payload["normalized_path"] = resolved_path
        payload["server_started"] = bool(report.get("server_started"))
        payload["launcher"] = str((report.get("probe") or {}).get("launcher") or "")
        logger.info(
            "ai.connect.ok | binary=%s | endpoint=%s | transport=%s | "
            "version=%s | models=%s | free=%s | launcher=%s | server_started=%s",
            resolved_path or "-",
            str(payload.get("endpoint") or "-"),
            str(payload.get("transport") or "-"),
            str(payload.get("version") or "-"),
            payload.get("available_models"),
            payload.get("free_models"),
            payload["launcher"] or "-",
            payload["server_started"],
        )
        return ApiResponse(
            success=True,
            message=f"تم الاتصال بنجاح — {payload['available_models']} نموذج متاح.",
            data=payload,
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.connect.failed")
        return ApiResponse(
            success=False,
            message="تعذّر الاتصال بمزوّد الذكاء الاصطناعي.",
            data={
                "connected": False,
                "error_reason": "internal_error",
                "error_message_ar": "تعذّر الاتصال بمزوّد الذكاء الاصطناعي.",
            },
            errors=[str(exc)],
        )


@router.post("/api/ai/disconnect", response_model=ApiResponse)
def ai_disconnect(current_user: dict = Depends(require_ai_visible)):
    """قطع الاتصال — لا يعطّل ERP ولا يمحو الإعدادات."""

    try:
        provider = _provider()
        if provider is not None:
            try:
                provider.disconnect()  # type: ignore[attr-defined]
            except Exception:  # noqa: BLE001 — بعض المزوّدين بلا حالة
                logger.debug("ai.disconnect.noop")
            for name in ("invalidate_models", "clear_connection"):
                method = getattr(provider, name, None)
                if callable(method):
                    try:
                        method()
                    except Exception:  # noqa: BLE001
                        logger.debug("ai.disconnect.%s_failed", name)

        payload = _status_payload(provider, _read_ai_settings())
        payload["connected"] = False
        return ApiResponse(
            success=True,
            message="تم قطع الاتصال بالمساعد الذكي.",
            data=payload,
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.disconnect.failed")
        return ApiResponse(
            success=False,
            message="تعذّر قطع الاتصال.",
            errors=[str(exc)],
        )


@router.get("/api/ai/models", response_model=ApiResponse)
def ai_models(
    free_only: bool = False,
    include_paid: bool = True,
    provider_id: str = "",
    current_user: dict = Depends(require_ai_visible),
):
    """قائمة النماذج مع تصنيف مجاني/مدفوع — تتوسّع تلقائياً عند إضافة نماذج.

    ``provider_id`` ترشيح **للاستعراض**: يمرّر نفس جسم الإعدادات إلى سجلّ
    مؤقّت بدل قراءة المزوّد النشط فقط، فلا يمسّ السياسة المحفوظة.
    """

    try:
        settings = _read_ai_settings()
        requested_id = str(provider_id or "").strip()
        provider = _provider_for(requested_id, settings)
        if provider is None:
            return ApiResponse(
                success=True,
                message=(
                    "مزوّد غير مسجّل."
                    if requested_id
                    else "لا يوجد مزوّد مسجّل."
                ),
                data={"items": [], "total": 0, "free_count": 0, "paid_count": 0},
            )

        try:
            models = provider.list_models() or []
        except Exception:  # noqa: BLE001
            logger.warning("ai.models.list_failed", exc_info=True)
            models = []

        policy_free_only = bool(settings.get("ai_free_models_only", True))
        paid_allowed = bool(settings.get("ai_paid_models_enabled", False))

        # الفهرس يعرض **كل** نموذج مع تصنيفه (مجاني/مدفوع/محلي) ولا يُفرغ
        # القائمة أبداً: مزوّد بمفتاح كانت قائمته تعود فارغة فيظهر للمستخدم
        # «لا نماذج» بلا سبب. الحوكمة الحقيقية تُنفَّذ عند الاستخدام في
        # ``resolve_model`` (paid_model_blocked)، وهنا نعلن ``selectable`` فقط.
        policy_blocks_paid = bool(policy_free_only or free_only or not include_paid or not paid_allowed)

        items = []
        for model in models:
            item = _model_payload(model)
            item["selectable"] = bool(item["is_free"] or not policy_blocks_paid)
            items.append(item)
        default_model = str(settings.get("ai_default_model") or "")
        return ApiResponse(
            success=True,
            message=f"{len(items)} نموذج متاح",
            data={
                "items": items,
                "total": len(items),
                "free_count": sum(1 for i in items if i["is_free"]),
                "paid_count": sum(1 for i in items if not i["is_free"]),
                "local_count": sum(1 for i in items if i["is_local"]),
                "selectable_count": sum(1 for i in items if i["selectable"]),
                "default_model": default_model,
                "free_models_only": policy_free_only,
                "paid_models_enabled": paid_allowed,
                "provider_id": str(
                    getattr(provider, "provider_id", "") or requested_id or ""
                ),
            },
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.models.failed")
        return ApiResponse(
            success=True,
            message="تعذّر جلب النماذج.",
            data={"items": [], "total": 0, "free_count": 0, "paid_count": 0},
            errors=[str(exc)],
        )


@router.get("/api/ai/providers", response_model=ApiResponse)
def ai_providers(current_user: dict = Depends(require_ai_visible)):
    """قائمة المزوّدين مع النشط والاحتياطي وحالة المفتاح.

    هذه هي البطاقة التي تقرأها الواجهة لتبني منها قائمة التبديل: كل مزوّد
    يُرجع ``adapter_family`` (شكل واجهته)، و``has_key`` (هل له مفتاح
    محفوظ — بلا كشفه)، و``is_active`` (هل هو المختار حالياً).
    """

    try:
        settings = _read_ai_settings()
        active_id = str(settings.get("ai_provider_id") or "").strip()
        fallback_id = str(settings.get("ai_fallback_provider_id") or "").strip()
        catalogue = _catalogue_index()
        # السجل يُبنى بسياسة المستخدم المحفوظة، فيعكس ``default_base_url``
        # و«مفعّل/معطّل» ما حفظه فعلاً بدل افتراضيات الكتالوج.
        ai_registry = _registry(_provider_configs(settings))

        infos: List[Dict[str, Any]] = []
        seen = set()
        for info in ai_registry.infos():
            entry = catalogue.get(info.provider_id) or {}
            infos.append(
                _provider_payload(
                    provider_id=info.provider_id,
                    display_name=info.display_name,
                    kind=getattr(info.kind, "value", str(info.kind)),
                    description_ar=info.description_ar,
                    supports_model_switch=info.supports_model_switch,
                    supports_vision=info.supports_vision,
                    is_default=info.provider_id == ai_registry.default_id,
                    active_id=active_id,
                    fallback_id=fallback_id,
                    needs_key=bool(entry.get("needs_key", True)),
                    default_base_url=str(entry.get("base_url") or ""),
                    default_model=str(entry.get("model") or ""),
                )
            )
            seen.add(info.provider_id)

        # مزوّدات الكتالوج غير المسجَّلة في السجل الحالي (المفتوح منها
        # يُبنى عند الطلب) تظهر أيضاً كي يستطيع المستخدم تبديلها.
        for provider_id, entry in catalogue.items():
            if provider_id in seen:
                continue
            infos.append(
                _provider_payload(
                    provider_id=provider_id,
                    display_name=str(entry.get("display_name") or provider_id),
                    kind=str(entry.get("kind") or "remote_api"),
                    description_ar=str(entry.get("description_ar") or ""),
                    supports_model_switch=True,
                    supports_vision=False,
                    is_default=False,
                    active_id=active_id,
                    fallback_id=fallback_id,
                    needs_key=bool(entry.get("needs_key", True)),
                    default_base_url=str(entry.get("base_url") or ""),
                    default_model=str(entry.get("model") or ""),
                )
            )

        return ApiResponse(
            success=True,
            message=f"{len(infos)} مزوّد مسجّل",
            data={
                "items": infos,
                "total": len(infos),
                "default": ai_registry.default_id,
                "active": active_id or ai_registry.default_id,
                "fallback_provider_id": fallback_id,
            },
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.providers.failed")
        return ApiResponse(
            success=True,
            message="تعذّر جلب المزوّدين.",
            data={"items": [], "total": 0},
            errors=[str(exc)],
        )


@router.post("/api/ai/chat", response_model=ApiResponse)
def ai_chat(
    request: AIChatRequest,
    current_user: dict = Depends(require_ai_visible),
):
    """محادثة المساعد المحاسبي — تُرجع شرحاً عربياً و/أو مسودة قابلة للمراجعة."""

    try:
        settings = _read_ai_settings()
        if not settings.get("ai_enabled", True):
            return ApiResponse(
                success=False,
                message="المساعد الذكي معطّل من الإعدادات.",
                errors=["disabled"],
            )

        context = _build_context(request.message, share_context=request.share_context)

        from core.services.ai.assistant import AccountingAssistant

        # السجل يجب أن يحمل المزوّد المضبوط في الإعدادات، وإلا صار
        # «المزوّد المختار» غير معروف والسلسلة البديلة فارغة.
        engine = AccountingAssistant(registry=_registry(_provider_configs(settings)))
        reply = engine.chat(
            request.message,
            context=context,
            provider_id=request.provider_id or settings.get("ai_provider_id"),
            model_id=request.model_id or (settings.get("ai_default_model") or None),
            free_models_only=bool(settings.get("ai_free_models_only", True)),
            history=[m.model_dump() for m in request.history],
            want_draft=request.want_draft,
        )

        data = reply.to_dict()
        data["context_used"] = context.to_public_dict()
        data["usage"] = {
            "model_id": reply.model_id,
            "provider_id": reply.provider_id,
            "used_provider_id": reply.used_provider_id or reply.provider_id,
            "fallback_used": bool(reply.fallback_used),
            "latency_ms": reply.latency_ms,
        }

        # فشل المزوّد يُعرض كرسالة مساعد لا كخطأ HTTP (لا يُعطّل الواجهة).
        return ApiResponse(
            success=True,
            message=(reply.explanation_ar or "تم الرد")[:120],
            data=data,
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.chat.failed")
        return ApiResponse(
            success=True,
            message="تعذّرت معالجة الطلب.",
            data={
                "intent": "general_help",
                "explanation_ar": "تعذّرت معالجة الطلب. لم يُحفظ أي شيء.",
                "draft": None,
                "confidence": 0.0,
                "warnings": ["internal_error"],
            },
            errors=[str(exc)],
        )


@router.post("/api/ai/explain-record", response_model=ApiResponse)
def ai_explain_record(
    request: AIExplainRequest,
    current_user: dict = Depends(require_ai_visible),
):
    """شرح سجل مالي موجود بنص عربي مبسّط للمستخدم غير المحاسب."""

    try:
        settings = _read_ai_settings()
        if not settings.get("ai_enabled", True):
            return ApiResponse(
                success=False,
                message="المساعد الذكي معطّل من الإعدادات.",
                errors=["disabled"],
            )

        summary = dict(request.record_summary or {})
        context = _build_context(
            str(summary.get("description") or summary.get("customer_name") or ""),
            share_context=True,
        )

        from core.services.ai.assistant import AccountingAssistant

        engine = AccountingAssistant(registry=_registry(_provider_configs(settings)))
        reply = engine.explain(
            request.record_kind,
            summary,
            context=context,
            question=request.question,
            provider_id=request.provider_id or settings.get("ai_provider_id"),
            model_id=request.model_id or (settings.get("ai_default_model") or None),
            free_models_only=bool(settings.get("ai_free_models_only", True)),
        )

        return ApiResponse(
            success=True,
            message="تم توليد الشرح",
            data={
                "record_kind": request.record_kind,
                "record_id": request.record_id,
                "explanation_ar": reply.explanation_ar,
                "model_id": reply.model_id,
                "provider_id": reply.provider_id,
                "latency_ms": reply.latency_ms,
                "warnings": reply.warnings,
            },
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.explain.failed")
        return ApiResponse(
            success=True,
            message="تعذّر توليد الشرح.",
            data={
                "explanation_ar": "تعذّر توليد الشرح حالياً. تحقق من حالة الاتصال.",
                "warnings": ["internal_error"],
            },
            errors=[str(exc)],
        )


@router.get("/api/ai/settings", response_model=ApiResponse)
def ai_get_settings(current_user: dict = Depends(require_ai_visible)):
    """سياسة المساعد: مجاني حصراً، مدفوع، مسودات فقط، مشاركة السياق."""

    try:
        return ApiResponse(
            success=True,
            message="تم جلب إعدادات المساعد الذكي",
            data=_read_ai_settings(),
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.settings.get_failed")
        return ApiResponse(
            success=False, message="تعذّر جلب إعدادات المساعد.", errors=[str(exc)]
        )


@router.put("/api/ai/settings", response_model=ApiResponse)
def ai_update_settings(
    request: AISettingsRequest,
    current_user: dict = Depends(require_ai_visible),
):
    """تحديث سياسة المساعد — لا يمسّ باقي تبويبات الإعدادات."""

    try:
        values = {
            key: getattr(request, key)
            for key in _AI_SETTING_KEYS
            if getattr(request, key, None) is not None
        }
        # منع حالة متناقضة: مدفوع مفعّل مع «مجاني حصراً».
        if values.get("ai_paid_models_enabled") is True and values.get(
            "ai_free_models_only"
        ) is None:
            values["ai_free_models_only"] = False

        saved = _save_settings(values)
        return ApiResponse(
            success=True,
            message=f"تم حفظ {saved} إعداداً للمساعد الذكي",
            data=_read_ai_settings(),
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.settings.put_failed")
        return ApiResponse(
            success=False, message="تعذّر حفظ إعدادات المساعد.", errors=[str(exc)]
        )


# =============================================================================
# قوالب النشاط الجاهزة (Client Setup Presets)
# =============================================================================


@router.put("/api/ai/config", response_model=ApiResponse)
def ai_update_config(
    request: AIConfigRequest,
    _admin: Dict[str, Any] = Depends(_require_wizard_admin()),
):
    """ضبط المزوّد النشط — نفس مفاتيح المعالج كي تتشارك الشاشتان الحالة.

    حفظ المفتاح منفصل تماماً عن قاعدة البيانات: يذهب إلى المخزن المشفّر
    باسم مشتقّ من ``provider_id``، فتبديل المزوّد لا يمسّ مفاتيح غيره.
    """

    provider_id = (request.provider_id or "").strip()
    if not provider_id:
        return ApiResponse(
            success=False, message="مزوّد الذكاء الاصطناعي مطلوب.", errors=["provider_id"]
        )

    key_saved = False
    key_state: Dict[str, Any] = {}
    try:
        from core.security import secret_store
        from core.services.ai.remote_provider import secret_name_for

        secret_name = secret_name_for(provider_id)
        if request.clear_key:
            secret_store.delete_secret(secret_name)
        elif (request.api_key or "").strip():
            key_saved = bool(secret_store.set_secret(secret_name, request.api_key.strip()))
        key_state = _key_state(provider_id)
    except Exception as exc:  # noqa: BLE001 — لا نكمل بلا حفظ آمن للمفتاح
        logger.error("ai.config.secret_write_failed: %s", exc)
        return ApiResponse(
            success=False,
            message="تعذّر حفظ مفتاح الوصول بشكل آمن. لم يُغيَّر أي إعداد.",
            errors=[str(exc)],
        )

    # المزوّد المحلي لا يُكتب له عنوان ولا نموذج: قيمه تأتي من ملفه المحلي،
    # وتمرير عنوان هنا قد يُفسد اتصاله العامل.
    is_local = provider_id == "opencode"
    values: Dict[str, Any] = {
        "ai_provider_id": provider_id,
        "ai_enabled": bool(request.enabled),
        "ai_fallback_provider_id": (request.fallback_provider_id or "").strip(),
        "ai_provider_timeout": float(request.timeout),
    }
    if not is_local:
        values["ai_base_url"] = (request.base_url or "").strip()
        values["ai_default_model"] = (request.model or "").strip()

    try:
        saved = _save_settings(values)
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.config.save_failed")
        return ApiResponse(
            success=False,
            message="تعذّر حفظ إعداد المزوّد.",
            errors=[str(exc)],
        )

    settings = _read_ai_settings()
    return ApiResponse(
        success=True,
        message=(
            "تم حفظ إعداد المزوّد."
            if request.enabled
            else "تم حفظ الإعداد دون تفعيل المزوّد."
        ),
        data={
            "provider_id": provider_id,
            "adapter_family": _adapter_family(provider_id),
            "is_local": is_local,
            "key_saved": key_saved,
            "has_key": bool(key_state.get("has_key")),
            "key_masked": str(key_state.get("key_masked") or ""),
            "saved": saved,
            "config": {
                "provider_id": provider_id,
                "base_url": values.get("ai_base_url", settings.get("ai_base_url", "")),
                "model": values.get("ai_default_model", settings.get("ai_default_model", "")),
                "timeout": settings.get("ai_provider_timeout"),
                "enabled": bool(settings.get("ai_enabled", True)),
                "fallback_provider_id": settings.get("ai_fallback_provider_id", ""),
            },
            "settings": settings,
        },
    )


@router.post("/api/ai/test", response_model=ApiResponse)
def ai_test_provider(
    request: AITestRequest,
    _admin: Dict[str, Any] = Depends(_require_wizard_admin()),
):
    """«اختبار الاتصال» الفعلي — بلا أي أثر جانبي.

    يبني مزوّداً مؤقتاً بالإعداد المُرسل (أو المحفوظ إن غاب) ويستدعي
    ``health_check`` الحقيقي، ثم يصنّف الفشل في واحدة من أربع حالات
    يفهمها المستخدم: مفتاح مرفوض، تعذّر الوصول، نموذج غير مدعوم، مهلة.
    """

    from core.services.ai.base import AIProviderError

    settings = _read_ai_settings()
    provider_id = (
        (request.provider_id or "").strip()
        or str(settings.get("ai_provider_id") or "opencode").strip()
        or "opencode"
    )

    base_url = (request.base_url or "").strip()
    model = (request.model or "").strip()
    if provider_id == str(settings.get("ai_provider_id") or "").strip():
        base_url = base_url or str(settings.get("ai_base_url") or "").strip()
        model = model or str(settings.get("ai_default_model") or "").strip()
    if provider_id == "opencode":
        # المزوّد المحلي يقرأ موقعه بنفسه.
        base_url, model = "", ""

    timeout = request.timeout if request.timeout is not None else _safe_float(
        settings.get("ai_provider_timeout"), 60.0
    )

    try:
        from core.services.ai.registry import build_default_registry

        configs = {
            provider_id: {
                "base_url": base_url,
                "model": model,
                "timeout": float(timeout),
                "enabled": True,
                "fallback_provider_id": str(settings.get("ai_fallback_provider_id") or "").strip(),
            }
        }
        active = build_default_registry(configs).get(provider_id)
        if active is None:
            return ApiResponse(
                success=False,
                message="مزوّد غير معروف.",
                data={
                    "provider_id": provider_id,
                    "connected": False,
                    "error_reason": "unknown_provider",
                    "failure_kind": "unreachable",
                },
            )
        report = active.health_check() or {}
    except AIProviderError as exc:  # type: ignore[name-defined]
        reason = str(getattr(exc, "reason", "") or "error")
        return ApiResponse(
            success=True,
            message=str(exc),
            data={
                "provider_id": provider_id,
                "connected": False,
                "error_reason": reason,
                "failure_kind": _classify_test_failure(reason),
            },
        )
    except Exception as exc:  # noqa: BLE001 — الاختبار لا يُسقط الشاشة أبداً
        logger.warning("ai.test.failed provider=%s: %s", provider_id, exc)
        return ApiResponse(
            success=True,
            message="تعذّر تنفيذ الاختبار. راجع العنوان والمفتاح ثم أعد المحاولة.",
            data={
                "provider_id": provider_id,
                "connected": False,
                "error_reason": "test_failed",
                "failure_kind": "unreachable",
            },
        )

    connected = bool(report.get("connected"))
    error_reason = str(report.get("error_reason") or "")
    return ApiResponse(
        success=True,
        message=str(
            report.get("message_ar")
            or ("الاتصال ناجح." if connected else "تعذّر الاتصال.")
        ),
        data={
            "provider_id": provider_id,
            "adapter_family": _adapter_family(provider_id),
            "connected": connected,
            "endpoint": str(report.get("endpoint") or ""),
            "version": str(report.get("version") or ""),
            "error_reason": error_reason,
            "failure_kind": "" if connected else _classify_test_failure(error_reason),
            "has_key": bool(_key_state(provider_id).get("has_key")),
        },
    )


class PresetDraftRequest(BaseModel):
    """طلب معاينة قالب نشاط — ``current`` لقطة إعدادات الواجهة الحالية."""

    current: Optional[Dict[str, Any]] = Field(default=None)
    include_unchanged: bool = Field(default=False)


@router.get("/api/ai/presets", response_model=ApiResponse)
def ai_list_presets(current_user: dict = Depends(require_ai_visible)):
    """
    القوالب الأربعة الجاهزة (تجاري/خدمي/طبي بيطري/زراعي).

    بيانات صرفة من ``core.services.presets`` — لا تقرأ قاعدة البيانات ولا
    تكتب فيها، لذلك تعمل بلا إنترنت ولا تحتاج المساعد الذكي.
    """

    try:
        from core.services.presets import list_presets

        presets = list_presets()
        return ApiResponse(
            success=True,
            message=f"تم جلب {len(presets)} قالب نشاط جاهز",
            data={
                "presets": presets,
                "count": len(presets),
                # صريح للواجهة: القالب مسودة، والحفظ بالزرّ الواحد فقط.
                "draft_only": True,
                "requires_save": True,
            },
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.presets.list_failed")
        return ApiResponse(
            success=False,
            message="تعذّر جلب قوالب النشاط.",
            data={"presets": [], "count": 0, "draft_only": True, "requires_save": True},
            errors=[str(exc)],
        )


@router.get("/api/ai/endpoint-presets", response_model=ApiResponse)
def ai_endpoint_presets(current_user: dict = Depends(require_ai_visible)):
    """
    عناوين خدمات جاهزة يملأ المستخدم منها ``ai_base_url`` بضغطة واحدة.

    بيانات صرفة من ``core.services.ai.base`` — لا شبكة ولا قاعدة بيانات.
    القالب **معلومة معروضة** لا اتصال مؤكَّد: لا يُعلن أي قالب «متصل»،
    والحكم للاختبار الحقيقي ``POST /api/ai/test``. ولا يحمل أي قالب مفتاحاً
    ولا رمزاً — المفتاح يبقى في مخزن الأسرار وحده.
    """

    try:
        from core.services.ai.base import free_endpoint_presets

        presets = free_endpoint_presets()
        return ApiResponse(
            success=True,
            message=f"تم جلب {len(presets)} عنوان خدمة جاهز",
            data={
                "presets": presets,
                "count": len(presets),
                # صريح للواجهة: القالب عنوان يُملأ، والاتصال يُختبر منفصلاً.
                "requires_test": True,
                "contains_secrets": False,
            },
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.endpoint_presets.list_failed")
        return ApiResponse(
            success=False,
            message="تعذّر جلب عناوين الخدمات.",
            data={"presets": [], "count": 0, "requires_test": True, "contains_secrets": False},
            errors=[str(exc)],
        )


@router.post("/api/ai/presets/{preset_key}/draft", response_model=ApiResponse)
def ai_preset_draft(
    preset_key: str,
    request: PresetDraftRequest,
    current_user: dict = Depends(require_ai_visible),
):
    """
    يبني **مسودة معاينة** للقالب مقابل الإعدادات الحالية.

    لا يكتب شيئاً في قاعدة البيانات ولا يحذف أي بيانات. يعيد الفروق
    المقترحة + الحقول المخصّصة + الوحدات المخفيّة + المفاتيح المحميّة.
    الحفظ الفعلي يبقى بالزرّ الواحد «حفظ كافة الإعدادات».
    """

    try:
        from core.services.presets import build_draft

        current = {str(k): v for k, v in (request.current or {}).items()}
        draft = build_draft(
            preset_key,
            current,
            include_unchanged=bool(request.include_unchanged),
        )
        payload = draft.to_dict()
        return ApiResponse(
            success=True,
            message=(
                f"مسودة القالب «{draft.name_ar}»: "
                f"{draft.changed_count()} تغييراً مقترحاً — لم يُحفظ شيء بعد"
            ),
            data=payload,
        )
    except KeyError:
        logger.info("ai.presets.unknown_key", extra={"preset_key": preset_key})
        return ApiResponse(
            success=False,
            message="قالب النشاط المطلوب غير معروف.",
            errors=["unknown_preset"],
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.presets.draft_failed")
        return ApiResponse(
            success=False,
            message="تعذّر بناء مسودة القالب.",
            errors=[str(exc)],
        )


# =============================================================================
# كشف الحساب عبر واتساب (WhatsApp Statement Templates)
# =============================================================================


@router.get("/api/ai/whatsapp/templates", response_model=ApiResponse)
def ai_whatsapp_templates(current_user: dict = Depends(require_ai_visible)):
    """أنواع قوالب الرسالة الثلاثة — بيانات صرفة تعمل بلا اتصال."""

    try:
        from core.services.ai.whatsapp_statements import template_catalog

        templates = template_catalog()
        return ApiResponse(
            success=True,
            message=f"تم جلب {len(templates)} قالب رسالة",
            data={"templates": templates, "count": len(templates)},
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("ai.whatsapp.templates_failed")
        return ApiResponse(
            success=False,
            message="تعذّر جلب قوالب الرسالة.",
            data={"templates": [], "count": 0},
            errors=[str(exc)],
        )


@router.get("/api/ai/whatsapp/statement", response_model=ApiResponse)
def ai_whatsapp_statement(
    customer_id: str,
    template: str = "brief",
    from_date: Optional[str] = None,
    to_date: Optional[str] = None,
    current_user: dict = Depends(require_ai_visible),
):
    """
    يولّد نص كشف حساب جاهز للإرسال عبر واتساب بأرقام دقيقة من القاعدة.

    - الأرقام تأتي من ``invoices`` و``payments`` بجمع ``Decimal`` مطابق
      تماماً لمنطق كشف الحساب المعتمد.
    - يعمل بلا إنترنت وبلا المساعد الذكي: لا يُستدعى أي نموذج لغوي.
    - عند غياب رقم هاتف صالح يعود النص جاهزاً + تحذير عربي واضح،
      وتنسخه الواجهة يدوياً بلا أي خطأ تقني.
    """

    template_key = "brief"
    try:
        from datetime import date as _date

        from core.services.ai.whatsapp_statements import (
            build_statement,
            normalize_template,
        )

        template_key = normalize_template(template)

        def _parse(value: Optional[str]):
            if not value:
                return None
            try:
                return _date.fromisoformat(str(value).strip()[:10])
            except ValueError:
                return None

        started = _parse(from_date)
        ended = _parse(to_date)

        with bootstrap.uow() as uow:
            result = build_statement(
                uow.session,
                customer_id,
                template=template_key,
                from_date=started,
                to_date=ended,
            )
        payload = result.to_dict()
        return ApiResponse(
            success=bool(result.ok),
            message=result.message_ar or "تم توليد كشف الحساب.",
            data=payload,
            errors=[] if result.ok else [result.message_ar],
        )
    except Exception as exc:  # noqa: BLE001 — لا نسرّب استثناءً تقنياً
        logger.exception("ai.whatsapp.statement_failed")
        return ApiResponse(
            success=False,
            message="تعذّر توليد كشف الحساب الآن. حاول مرة أخرى بعد لحظات.",
            data={"ok": False, "template": template_key, "text": "", "whatsapp_url": ""},
            errors=[str(exc)],
        )


__all__ = ["router"]
