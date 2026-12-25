"""
YAseen ERP — سجل مزوّدي الذكاء الاصطناعي
==========================================

سجل مركزي يجعل إضافة مزوّد جديد عملية **تسجيل واحد** بلا أي تعديل في
شاشة المحادثة أو منطق المسودات أو ملفات الـ API.

كيف تضيف مزوّداً جديداً لاحقاً (مثلاً Ollama المحلي أو OpenAI السحابي):

1. أنشئ صنفاً يرث :class:`~core.services.ai.base.AIProvider` وينفّذ
   ``discover`` و``health_check`` و``list_models`` و``complete``.
2. سجّله هنا بسطر واحد داخل :func:`build_default_registry`:

   .. code-block:: python

       reg.register(OllamaProvider())

3. لا شيء آخر. الواجهة تقرأ ``GET /api/ai/providers`` فيظهر المزوّد
   الجديد تلقائياً في القائمة المنسدلة، وتعمل معه كل الشاشات كما هي.

لا حاجة لأي تعديل في ``ai_chat_screen.dart`` ولا ``ai_assistant.py``.
"""

from __future__ import annotations

import logging
from typing import Any, Dict, List, Optional

from core.services.ai.base import (
    AIProvider,
    AIConnectionError,
    ModelInfo,
    ProviderInfo,
)

logger = logging.getLogger(__name__)

#: المزوّد الافتراضي عند أول تشغيل.
DEFAULT_PROVIDER_ID = "opencode"


class ProviderRegistry:
    """يحتفظ بالمزوّدين المتاحين ويختار النشط منهم."""

    def __init__(self) -> None:
        self._providers: Dict[str, AIProvider] = {}
        self._default_id: str = DEFAULT_PROVIDER_ID

    # ------------------------------------------------------------- تسجيل
    def register(self, provider: AIProvider, *, make_default: bool = False) -> None:
        pid = provider.provider_id or provider.info.provider_id
        if not pid:
            raise ValueError("المزوّد يحتاج provider_id غير فارغ.")
        self._providers[pid] = provider
        if make_default or self._default_id not in self._providers:
            self._default_id = pid
        logger.info("ai.provider.registered id=%s", pid)

    def unregister(self, provider_id: str) -> None:
        self._providers.pop(provider_id, None)

    # -------------------------------------------------------------- قراءة
    def get(self, provider_id: Optional[str] = None) -> Optional[AIProvider]:
        if provider_id:
            return self._providers.get(provider_id)
        return self._providers.get(self._default_id)

    def require(self, provider_id: Optional[str] = None) -> AIProvider:
        provider = self.get(provider_id)
        if provider is None:
            raise AIConnectionError(
                f"المزوّد «{provider_id or self._default_id}» غير مسجّل في النظام.",
                reason="unknown_provider",
            )
        return provider

    def infos(self) -> List[ProviderInfo]:
        return [p.info for p in self._providers.values()]

    def ids(self) -> List[str]:
        return list(self._providers.keys())

    @property
    def default_id(self) -> str:
        return self._default_id

    # ------------------------------------------------------- مساعدات موحّدة
    def all_models(self, provider_id: Optional[str] = None) -> List[ModelInfo]:
        """نماذج مزوّد واحد، أو نماذج كل المزوّدين المسجّلين."""

        if provider_id:
            provider = self.get(provider_id)
            if provider is None:
                return []
            try:
                return provider.list_models()
            except Exception:  # noqa: BLE001 — مزوّد معطّل لا يعطّل البقية
                logger.warning("ai.models.failed provider=%s", provider_id, exc_info=True)
                return []

        out: List[ModelInfo] = []
        for provider in self._providers.values():
            try:
                out.extend(provider.list_models())
            except Exception:  # noqa: BLE001
                logger.warning(
                    "ai.models.failed provider=%s", provider.provider_id, exc_info=True
                )
        return out


def build_default_registry(
    configs: Optional[Dict[str, Dict[str, Any]]] = None,
) -> ProviderRegistry:
    """السجل الافتراضي — تبدأ هنا كل إضافات المزوّدين المستقبلية.

    المزوّد المحلي (OpenCode) يبقى الافتراضي دائماً: يعمل بلا إنترنت وبلا
    مفتاح، فهو أفضل ما يُقترح على مستخدم لم يُكمل إعداد الذكاء الاصطناعي.
    المزوّدون البعيدون يُسجّلون دائماً — ولو معطّلين — كي تظهر القائمة
    كاملة في المعالج ويستطيع المستخدم تفعيل ما يشاء لاحقاً.
    """

    from core.services.ai.opencode_provider import OpenCodeProvider
    from core.services.ai.remote_provider import build_open_providers

    reg = ProviderRegistry()
    reg.register(OpenCodeProvider(), make_default=True)
    for provider in build_open_providers(configs).values():
        reg.register(provider)
    return reg


#: السجل المشترك على مستوى التطبيق.
registry: ProviderRegistry = build_default_registry()
