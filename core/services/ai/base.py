"""
YAseen ERP — العقد المجرّد لمزوّدي الذكاء الاصطناعي
====================================================

كل مزوّد (OpenCode، Ollama، OpenAI، ... إلخ) ينفّذ :class:`AIProvider`.
الواجهة لا تعرف شيئاً عن التقنية المستخدمة (CLI، HTTP، gRPC) — تعرف فقط:
اكتشاف ← نماذج ← إكمال نصي.

تعريف «مجاني»
-------------
النموذج يُعدّ مجانياً إذا كانت تكلفة الإدخال والإخراج صفراً حسب تصريح
المزوّد. هذا التصنيف **ديناميكي** يُقرأ من المزوّد نفسه في كل جلب، فلا
يتجمد عند إضافة نماذج جديدة لاحقاً.

الكتالوج الاحتياطي
------------------
إلى جانب القراءة الديناميكية يوجد :data:`FREE_MODEL_PRESETS`: قائمة
**احتياطية صريحة** تُستخدم فقط حين يتعذّر على المزوّد أن يعلن نماذجه
(أداة غير مثبّتة، خدمة متوقّفة، أو عنوان/مفتاح غير مضبوط). الغرض منها أن
يرى المستخدم النماذج المجانية المتاحة على جهازه بدل قائمة فارغة. لا تُلغى
القراءة الديناميكية ولا تُقدَّم عليها، ولا يُصنَّف نموذج مدفوع مجانياً:
كل مدخل هنا إمّا نموذج مفتوح الأوزان يعمل محلياً (كلفة صفر)، أو معرّف
بتصنيف ``:free`` معلن من المزوّد نفسه.
"""

from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass, field
from enum import Enum
from typing import Any, Dict, List, Optional
from urllib.parse import urlparse


# =============================================================================
# الأخطاء الموحّدة
# =============================================================================


class AIProviderError(Exception):
    """الأصل المشترك لكل أخطاء طبقة الذكاء الاصطناعي."""

    def __init__(self, message: str, *, reason: str = "provider_error") -> None:
        super().__init__(message)
        self.message = message
        self.reason = reason


class AIConnectionError(AIProviderError):
    """تعذّر الوصول إلى المزوّد (غير مثبت، غير مشغّل، انتهت المهلة)."""

    def __init__(self, message: str, *, reason: str = "not_connected") -> None:
        super().__init__(message, reason=reason)


class AIModelError(AIProviderError):
    """النموذج المطلوب غير متاح أو محجوب بالحوكمة."""

    def __init__(self, message: str, *, reason: str = "model_unavailable") -> None:
        super().__init__(message, reason=reason)


# =============================================================================
# أنواع القيم
# =============================================================================


class ProviderKind(str, Enum):
    """طبيعة المزوّد — تفيد الواجهة في رسم الأيقونة ورسالة الحالة."""

    LOCAL_BINARY = "local_binary"  # ملف تنفيذي محلي (OpenCode CLI)
    LOCAL_SERVER = "local_server"  # خدمة HTTP على الجهاز
    REMOTE_API = "remote_api"  # مزوّد سحابي عبر مفتاح


@dataclass(frozen=True)
class ProviderInfo:
    """بيانات وصفية لمزوّد — تُعرض في شاشة الإعدادات."""

    provider_id: str
    display_name: str
    kind: ProviderKind = ProviderKind.LOCAL_BINARY
    #: هل المزوّد يدعم تبديل النموذج لكل محادثة؟
    supports_model_switch: bool = True
    #: هل يدعم إرفاق صور (للاستخدام المستقبلي في قراءة الفواتير الممسوحة)؟
    supports_vision: bool = False
    description_ar: str = ""


@dataclass(frozen=True)
class ModelInfo:
    """نموذج واحد مع تصنيفه وحوكمته وقدراته.

    التصنيف (مجاني/مدفوع) محسوب من تكلفة المزوّد الفعلية، لا من اسم النموذج.
    """

    model_id: str
    display_name: str
    provider_id: str
    is_free: bool = True
    #: ``True`` حين يعمل النموذج على هذا الجهاز (وكيل محلي): لا إنترنت ولا
    #: كلفة ولا مفتاح. التصنيف خاصية معلنة من المزوّد نفسه، لا قائمة أسماء
    #: مجمّدة — أي مزوّد محلي جديد يُصنَّف تلقائياً بمجرّد إعلانه.
    is_local: bool = False
    #: تكلفة كل مليون توكن إدخال (0 = مجاني).
    cost_input: float = 0.0
    #: تكلفة كل مليون توكن إخراج (0 = مجاني).
    cost_output: float = 0.0
    context_window: int = 0
    max_output: int = 0
    supports_reasoning: bool = False
    supports_toolcall: bool = False
    supports_vision: bool = False
    #: معرّف مركّب جاهز للعرض والاختيار: ``provider/model``.
    qualified_id: str = ""
    status: str = "active"
    #: مصدر التصنيف: ``provider`` (قراءة ديناميكية من المزوّد) أو ``preset``
    #: (الكتالوج الاحتياطي :data:`FREE_MODEL_PRESETS`).
    source: str = "provider"

    def __post_init__(self) -> None:
        if not self.qualified_id:
            object.__setattr__(
                self, "qualified_id", f"{self.provider_id}/{self.model_id}"
            )
        if not self.source:
            object.__setattr__(self, "source", "provider")


@dataclass
class ChatMessage:
    """رسالة واحدة في سجل المحادثة."""

    role: str  # user | assistant | system
    content: str

    def to_dict(self) -> Dict[str, str]:
        return {"role": self.role, "content": self.content}


@dataclass
class PromptRequest:
    """طلب إكمال نصي — مجرّد عن المزوّد."""

    messages: List[ChatMessage]
    system_prompt: Optional[str] = None
    model_id: Optional[str] = None
    temperature: float = 0.2
    max_tokens: Optional[int] = None
    #: يُلزم المزوّد بإرجاع JSON صالح فقط (Structured Output).
    json_mode: bool = False


@dataclass
class CompletionResult:
    """نتيجة الإكمال + بيانات الاستخدام للتشخيص."""

    text: str
    model_id: str = ""
    provider_id: str = ""
    prompt_tokens: int = 0
    completion_tokens: int = 0
    cost: float = 0.0
    latency_ms: int = 0
    raw: Dict[str, Any] = field(default_factory=dict)


# =============================================================================
# العقد
# =============================================================================


class AIProvider(ABC):
    """واجهة موحّدة لكل مزوّد ذكاء اصطناعي.

    التنفيذ يجب أن يكون **عديم الحالة** قدر الإمكان (عدا مسار الملف المكتشف
    ومعرّف الجلسة)، كي يمكن استدعاؤه من أكثر من طلب HTTP بأمان.
    """

    #: معرّف فريد ثابت — يُخزَّن في الإعدادات.
    provider_id: str = ""
    info: ProviderInfo

    # ---------------------------------------------------------------- اكتشاف
    @abstractmethod
    def discover(self, *, manual_path: Optional[str] = None) -> Optional[str]:
        """يبحث عن المزوّد ويعيد مساره/عنوانه عند النجاح، و``None`` عند الفشل.

        ``manual_path`` يتجاوز الاكتشاف التلقائي (زر «تحديد مسار يدوي»).
        """

    @abstractmethod
    def health_check(self) -> Dict[str, Any]:
        """يعيد حالة جاهزية بلا استثناء:

        ``{"connected": bool, "version": str, "endpoint": str, "error_reason": str}``
        """

    # ----------------------------------------------------------------- نماذج
    @abstractmethod
    def list_models(self) -> List[ModelInfo]:
        """قائمة النماذج المتاحة **الآن** مع تصنيفها (مجاني/مدفوع)."""

    # ---------------------------------------------------------------- إكمال
    @abstractmethod
    def complete(self, request: PromptRequest) -> CompletionResult:
        """ينفّذ الطلب ويعيد النص. يرفع :class:`AIProviderError` عند الفشل."""

    # ------------------------------------------------------------ مساعدات
    def resolve_model(
        self, requested: Optional[str], allowed_free_only: bool
    ) -> ModelInfo:
        """يختار النموذج الفعلي ويطبّق الحوكمة.

        - إن طُلب نموذج مدفوع و``allowed_free_only`` مفعّل ← :class:`AIModelError`.
        - إن لم يُطلب شيء ← أول نموذج مجاني متاح.
        """

        models = self.list_models()
        if not models:
            raise AIModelError(
                "لا توجد نماذج متاحة من هذا المزوّد.", reason="no_models"
            )

        chosen: Optional[ModelInfo] = None
        if requested:
            key = requested.strip()
            for m in models:
                if key in (m.model_id, m.qualified_id):
                    chosen = m
                    break
            if chosen is None:
                raise AIModelError(
                    f"النموذج «{requested}» غير متاح من المزوّد «{self.provider_id}».",
                    reason="model_not_found",
                )
        else:
            if allowed_free_only:
                free = [m for m in models if m.is_free]
                if not free:
                    raise AIModelError(
                        "لا يوجد نموذج مجاني متاح. فعّل النماذج المدفوعة من الإعدادات.",
                        reason="no_free_models",
                    )
                chosen = free[0]
            else:
                chosen = models[0]

        if allowed_free_only and not chosen.is_free:
            raise AIModelError(
                f"النموذج «{chosen.display_name}» مدفوع. "
                "خيار «النماذج المجانية حصراً» مفعّل — عطّله أو اشترك أولاً.",
                reason="paid_model_blocked",
            )
        return chosen


# =============================================================================
# الكتالوج الاحتياطي للنماذج المجانية
# =============================================================================

#: نماذج مجانية **مُعلنة** لكل مزوّد — تُستخدم كاحتياطي حين يتعذّر على المزوّد
#: أن يعلن نماذجه (أداة غير مثبّتة، خدمة متوقّفة، عنوان/مفتاح غير مضبوط).
#:
#: قاعدتان لا تُخالَفان:
#:   1. لا يُدرج هنا إلا ما تكلفته صفر بحكم طبيعته: نموذج مفتوح الأوزان يعمل
#:      محلياً (Ollama/LM Studio)، أو معرّف بتصنيف ``:free`` معلن من المزوّد.
#:   2. الكتالوج **احتياطي** لا بديل: إذا أعاد المزوّد قائمته الحقيقية فهي
#:      المقدَّمة، والتصنيف يُحسب من تكلفته المعلنة لا من هذا الجدول.
FREE_MODEL_PRESETS: Dict[str, tuple] = {
    "opencode": (
        {
            "model_id": "qwen2.5-coder:7b",
            "display_name": "Qwen2.5 Coder 7B (محلي)",
            "context_window": 32768,
            "max_output": 8192,
            "supports_toolcall": True,
            "supports_reasoning": False,
            "supports_vision": False,
            "notes_ar": "نموذج برمجي مفتوح الأوزان يعمل عبر Ollama أو LM Studio على هذا الجهاز.",
        },
        {
            "model_id": "qwen2.5-coder",
            "display_name": "Qwen2.5 Coder (محلي)",
            "context_window": 32768,
            "max_output": 8192,
            "supports_toolcall": True,
            "supports_reasoning": False,
            "supports_vision": False,
            "notes_ar": "الوسم العام لـ Qwen2.5 Coder على Ollama — يستخدم أحدث نسخة مسحوبة.",
        },
        {
            "model_id": "llama3.2:3b",
            "display_name": "Llama 3.2 3B (محلي)",
            "context_window": 131072,
            "max_output": 4096,
            "supports_toolcall": True,
            "supports_reasoning": False,
            "supports_vision": False,
            "notes_ar": "نموذج خفيف يعمل على جهاز واحد بلا إنترنت وبلا كلفة.",
        },
        {
            "model_id": "llama3.2",
            "display_name": "Llama 3.2 (محلي)",
            "context_window": 131072,
            "max_output": 4096,
            "supports_toolcall": True,
            "supports_reasoning": False,
            "supports_vision": False,
            "notes_ar": "الوسم العام لـ Llama 3.2 على Ollama — يستخدم أحدث نسخة مسحوبة.",
        },
    ),
    "custom_openai_compatible": (
        {
            "model_id": "prime-intellect/intellect-4:free",
            "display_name": "Prime Intellect INTELLECT-4 (مجاني عبر OpenRouter)",
            "context_window": 1048576,
            "max_output": 8192,
            "supports_toolcall": True,
            "supports_reasoning": True,
            "supports_vision": False,
            "notes_ar": "معرّف بتصنيف :free معلن من OpenRouter — تكلفة الإدخال والإخراج صفر.",
        },
        {
            "model_id": "recursive/flint-v1.1:free",
            "display_name": "Recursive Flint 1.1 (مجاني عبر OpenRouter)",
            "context_window": 262144,
            "max_output": 8192,
            "supports_toolcall": True,
            "supports_reasoning": True,
            "supports_vision": False,
            "notes_ar": "معرّف بتصنيف :free معلن من OpenRouter — تكلفة الإدخال والإخراج صفر.",
        },
        {
            "model_id": "scaledown/toolcall:free",
            "display_name": "ScaleDown Toolcall (مجاني عبر OpenRouter)",
            "context_window": 1000000,
            "max_output": 8192,
            "supports_toolcall": True,
            "supports_reasoning": False,
            "supports_vision": False,
            "notes_ar": "معرّف بتصنيف :free معلن من OpenRouter — تكلفة الإدخال والإخراج صفر.",
        },
    ),
}


def free_model_presets(provider_id: Optional[str] = None) -> List[Dict[str, Any]]:
    """مدخلات الكتالوج الاحتياطي — نسخ مستقلة كي لا يعدّلها مستدعٍ بالخطأ."""

    pid = str(provider_id or "").strip()
    keys = [pid] if pid else list(FREE_MODEL_PRESETS)
    out: List[Dict[str, Any]] = []
    for key in keys:
        for preset in FREE_MODEL_PRESETS.get(key, ()):  # pragma: no branch
            out.append(dict(preset))
    return out


def is_declared_free_model(provider_id: str, model_id: str) -> bool:
    """هل هذا المعرّف مُعلن مجانياً في الكتالوج الاحتياطي؟

    المطابقة على ``model_id`` أو على ``qualified_id`` حرفياً. إضافةً إلى ذلك
    يعتمد ``custom_openai_compatible`` (OpenRouter وحده) اصطلاح ``:free`` في
    اسم المعرّف — وهو تصنيف يعلنه المزوّد نفسه لا اجتهاداً من عندنا.

    أي معرّف آخر يعيد ``False``: لا يُصنَّف نموذج مدفوع مجانياً بالاسم.
    """

    pid = str(provider_id or "").strip()
    mid = str(model_id or "").strip()
    if not pid or not mid:
        return False
    for preset in FREE_MODEL_PRESETS.get(pid, ()):
        candidate = str(preset.get("model_id") or "").strip()
        if mid in (candidate, f"{pid}/{candidate}"):
            return True
    if pid == "custom_openai_compatible":
        if mid == "openrouter/free" or mid.startswith("openrouter/free:"):
            return True
        if mid.lower().endswith(":free"):
            return True
    return False


def model_info_from_preset(
    preset: Dict[str, Any], *, provider_id: str, is_local: bool
) -> Optional[ModelInfo]:
    """يحوّل مدخل كتالوج إلى :class:`ModelInfo` بلا أي كلفة معلنة."""

    mid = str((preset or {}).get("model_id") or "").strip()
    if not mid:
        return None
    return ModelInfo(
        model_id=mid,
        display_name=str(preset.get("display_name") or mid),
        provider_id=provider_id,
        #: النموذج في الكتالوج مجاني بحكم طبيعته (محلي أو مُعلن بتصنيف :free).
        is_free=True,
        is_local=bool(is_local),
        cost_input=0.0,
        cost_output=0.0,
        context_window=int(preset.get("context_window") or 0),
        max_output=int(preset.get("max_output") or 0),
        supports_reasoning=bool(preset.get("supports_reasoning")),
        supports_toolcall=bool(preset.get("supports_toolcall")),
        supports_vision=bool(preset.get("supports_vision")),
        qualified_id=f"{provider_id}/{mid}",
        status="active",
        source="preset",
    )


def preset_models(provider_id: str, *, is_local: bool) -> List[ModelInfo]:
    """قائمة :class:`ModelInfo` من الكتالوج الاحتياطي لمزوّد بعينه."""

    out: List[ModelInfo] = []
    for preset in free_model_presets(provider_id):
        info = model_info_from_preset(preset, provider_id=provider_id, is_local=is_local)
        if info is not None:
            out.append(info)
    return out


# =============================================================================
# قوالب عناوين الخدمات الجاهزة
# =============================================================================

#: عناوين جاهزة تُملأ منها شاشة الإعداد بدل كتابة العنوان يدوياً.
#:
#: قاعدتان:
#:   1. القالب **معلومة معروضة** لا اتصال: اختياره يملأ ``base_url`` فقط،
#:      و«اختبار الاتصال» يبقى الأسوأ احتمالاً حتى تستجيب الخدمة فعلاً.
#:   2. القالب المحلي (loopback) لا يطلب مفتاحاً؛ والسحابي يطلبه صراحةً
#:      ويُخزَّن في :mod:`core.security.secret_store` وحده.
#:   3. لا مفتاح ولا رمز ولا معرّف حساب في أي عنوان — الرابط وحده.
FREE_ENDPOINT_PRESETS: tuple[Dict[str, Any], ...] = (
    {
        "id": "openrouter",
        "display_name": "OpenRouter (نماذج بتصنيف :free)",
        "base_url": "https://openrouter.ai/api/v1",
        "auth_required": True,
        "is_local": False,
        "example_models": [
            "prime-intellect/intellect-4:free",
            "recursive/flint-v1.1:free",
            "scaledown/toolcall:free",
        ],
        "notes_ar": (
            "واجهة متوافقة مع OpenAI. النماذج الموسومة :free تكلفتها صفر "
            "بحسب تصنيف المزوّد نفسه. يحتاج مفتاح وصول."
        ),
    },
    {
        "id": "groq",
        "display_name": "Groq (واجهة متوافقة مع OpenAI)",
        "base_url": "https://api.groq.com/openai/v1",
        "auth_required": True,
        "is_local": False,
        "example_models": [],
        "notes_ar": "طبقة استخدام مجانية بحدود بعد إصدار مفتاح من لوحة المزوّد.",
    },
    {
        "id": "gemini_openai",
        "display_name": "Google Gemini (توافق OpenAI)",
        "base_url": "https://generativelanguage.googleapis.com/v1beta/openai",
        "auth_required": True,
        "is_local": False,
        "example_models": [],
        "notes_ar": "طبقة Gemini المتوافقة مع OpenAI — تحتاج مفتاح وصول.",
    },
    {
        "id": "ollama",
        "display_name": "Ollama (محلي)",
        "base_url": "http://127.0.0.1:11434/v1",
        "auth_required": False,
        "is_local": True,
        "example_models": [],
        "notes_ar": (
            "خدمة على هذا الجهاز: بلا إنترنت وبلا مفتاح وبلا كلفة. "
            "يلزم تثبيت الخدمة وسحب نموذج قبل أن ينجح الاتصال."
        ),
    },
    {
        "id": "lm_studio",
        "display_name": "LM Studio (محلي)",
        "base_url": "http://127.0.0.1:1234/v1",
        "auth_required": False,
        "is_local": True,
        "example_models": [],
        "notes_ar": (
            "خادم محلي من LM Studio: بلا إنترنت وبلا مفتاح وبلا كلفة. "
            "يلزم تشغيل الخادم وتحميل نموذج قبل أن ينجح الاتصال."
        ),
    },
)


def free_endpoint_presets(endpoint_id: Optional[str] = None) -> List[Dict[str, Any]]:
    """قوالب العناوين الجاهزة — نسخ مستقلة كي لا يعدّلها مستدعٍ بالخطأ."""

    eid = str(endpoint_id or "").strip()
    out: List[Dict[str, Any]] = []
    for preset in FREE_ENDPOINT_PRESETS:
        if eid and str(preset.get("id") or "") != eid:
            continue
        copy = dict(preset)
        copy["example_models"] = list(preset.get("example_models") or [])
        out.append(copy)
    return out


def is_local_endpoint_url(url: str) -> bool:
    """هل العنوان يشير إلى هذا الجهاز؟ (loopback ⇒ لا مفتاح ولا إنترنت)

    الخدمة المحلية (Ollama، LM Studio) لا تُصدر مفاتيح ولا تقبل Internet،
    فطلب مفتاح لها يمنع تشغيلها بلا سبب. والعنوان البعيد عكس ذلك تماماً.
    """

    raw = str(url or "").strip()
    if not raw:
        return False
    host = ""
    try:
        host = (urlparse(raw).hostname or "").strip().lower()
    except Exception:  # noqa: BLE001 — عنوان مشوّه يعني «ليس محلياً»
        host = ""
    if not host:
        remainder = raw.split("://", 1)[-1]
        host = remainder.split("/", 1)[0].split(":", 1)[0].strip().lower()
    return host in ("127.0.0.1", "localhost", "::1", "0.0.0.0")
