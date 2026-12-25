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
"""

from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass, field
from enum import Enum
from typing import Any, Dict, List, Optional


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

    def __post_init__(self) -> None:
        if not self.qualified_id:
            object.__setattr__(
                self, "qualified_id", f"{self.provider_id}/{self.model_id}"
            )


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
