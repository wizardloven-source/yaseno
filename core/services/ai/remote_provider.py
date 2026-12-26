# core/services/ai/remote_provider.py
"""
مزوّدات الذكاء الاصطناعي عن بُعد — عقد واحد لعدّة خدمات.

القيمة هنا ليست تنفيذاً واحداً لكل شركة، بل **عقد موحّد** تلتزم به كل
المزوّدات: ``provider_id`` + ``base_url`` + ``model`` + ``timeout`` +
``enabled`` + ``fallback_provider_id``. المزوّدون المتوافقون مع OpenAI
(DeepSeek، وكل خدمة تتبنّى نفس شكل ``/chat/completions``) يتشاركون التنفيذ
نفسه ويختلفون في الاسم والعنوان والنموذج الافتراضي فقط.

حدود صريحة:
  • المفتاح لا يُخزَّن هنا: يُقرأ من :mod:`core.security.secret_store` باسم
    مشتقّ من ``provider_id``. لا يُسجَّل ولا يُعاد في أي استجابة.
  • ``enabled=False`` يعني «مزوّد معروف لكنه معطّل» — يظهر في القائمة
    ليعرف المستخدم أنه متاح، ولا يُستخدم في الإكمال.
  • كل فشل شبكي يُترجم إلى :class:`AIConnectionError` بسبب عربي مفهوم؛
    لا نص سائق خام يصل إلى الواجهة.
"""
from __future__ import annotations

import json
import logging
import socket
import urllib.error
import urllib.request
from typing import Any, Dict, List, Optional

#: مرجع موحّد لاستثناء المهلة عبر المنصّات (يُلتقط في ``_post_json``).
_SocketTimeout = getattr(socket, "timeout", TimeoutError)

from core.services.ai.base import (
    AIConnectionError,
    AIProvider,
    AIModelError,
    ChatMessage,
    CompletionResult,
    ModelInfo,
    PromptRequest,
    ProviderInfo,
    ProviderKind,
    is_declared_free_model,
    is_local_endpoint_url,
    preset_models,
)

logger = logging.getLogger(__name__)

__all__ = [
    "PROVIDER_CATALOGUE",
    "FALLBACK_ORDER",
    "ADAPTER_FAMILY_BY_PROVIDER",
    "adapter_family_for",
    "secret_name_for",
    "OpenAICompatibleProvider",
    "DeepSeekHarnessProvider",
    "ClaudeProvider",
    "GptProvider",
    "GeminiProvider",
    "CustomOpenAICompatibleProvider",
    "build_open_providers",
]

#: المهلة الافتراضية للطلبات البعيدة (ثانية) — قابلة للتغيير من الإعدادات.
DEFAULT_TIMEOUT = 60.0

#: ترتيب الاحتياط الافتراضي: مزوّد محلي أولاً (بلا كلفة ولا إنترنت)، ثم
#: السحابي. يُستخدم حين لا يحدّد المستخدم بديلاً صريحاً.
FALLBACK_ORDER = ("opencode", "deepseek_harness", "custom_openai_compatible")

#: عائلة المحوّل (شكل الواجهة البرمجية) لكل مزوّد. الفرق بين المزوّدات
#: ليس في الاسم بل في **شكل الطلب**: OpenAI ``/chat/completions``،
#: Anthropic ``/v1/messages``، Gemini ``:generateContent``، والمحلي
#: ``opencode`` الذي يُدار بعملية تنفيذية لا بعنوان HTTP.
ADAPTER_FAMILY_BY_PROVIDER: Dict[str, str] = {
    "opencode": "local_harness",
    "deepseek_harness": "openai_compatible",
    "gpt": "openai_compatible",
    "custom_openai_compatible": "openai_compatible",
    "claude": "anthropic_messages",
    "gemini": "gemini",
}


def adapter_family_for(provider_id: str) -> str:
    """عائلة المحوّل لمزوّد — ``openai_compatible`` هي الافتراض الآمن."""
    return ADAPTER_FAMILY_BY_PROVIDER.get(str(provider_id or "").strip(), "openai_compatible")


def secret_name_for(provider_id: str) -> str:
    """اسم المفتاح في مخزن الأسرار لمزوّد معيّن."""
    return f"ai_provider_key_{provider_id}"


#: فهرس المزوّدين المفتوح — يُبنى منه السجل ومِنه تُغذّى الواجهة.
#: كل مدخل يوصف بالحقول الستة في العقد، بلا استثناء.
PROVIDER_CATALOGUE: tuple[Dict[str, Any], ...] = (
    {
        "provider_id": "opencode",
        "display_name": "OpenCode (محلي)",
        "kind": "local_binary",
        "adapter_family": "local_harness",
        "base_url": "http://127.0.0.1:4096",
        "model": "",
        "timeout": 180.0,
        "needs_key": False,
        "description_ar": "وكيل محلي يعمل دون إنترنت عند توفّر النماذج.",
    },
    {
        "provider_id": "deepseek_harness",
        "display_name": "DeepSeek",
        "kind": "remote_api",
        "adapter_family": "openai_compatible",
        "base_url": "https://api.deepseek.com",
        "model": "deepseek-chat",
        "timeout": DEFAULT_TIMEOUT,
        "needs_key": True,
        "description_ar": "نماذج DeepSeek عبر واجهة متوافقة مع OpenAI.",
    },
    {
        "provider_id": "claude",
        "display_name": "Claude",
        "kind": "remote_api",
        "adapter_family": "anthropic_messages",
        "base_url": "https://api.anthropic.com",
        "model": "claude-sonnet-4-5",
        "timeout": DEFAULT_TIMEOUT,
        "needs_key": True,
        "description_ar": "نماذج Anthropic Claude عبر واجهتها الخاصة.",
    },
    {
        "provider_id": "gpt",
        "display_name": "GPT",
        "kind": "remote_api",
        "adapter_family": "openai_compatible",
        "base_url": "https://api.openai.com/v1",
        "model": "gpt-4o-mini",
        "timeout": DEFAULT_TIMEOUT,
        "needs_key": True,
        "description_ar": "نماذج OpenAI عبر واجهة المحادثة القياسية.",
    },
    {
        "provider_id": "gemini",
        "display_name": "Gemini",
        "kind": "remote_api",
        "adapter_family": "gemini",
        "base_url": "https://generativelanguage.googleapis.com",
        "model": "gemini-2.0-flash",
        "timeout": DEFAULT_TIMEOUT,
        "needs_key": True,
        "description_ar": "نماذج Google Gemini.",
    },
    {
        "provider_id": "custom_openai_compatible",
        "display_name": "مزوّد متوافق (عنوان يدوي)",
        "kind": "remote_api",
        "adapter_family": "openai_compatible",
        "base_url": "",
        "model": "",
        "timeout": DEFAULT_TIMEOUT,
        "needs_key": True,
        "description_ar": "أي خدمة تتبع واجهة OpenAI: ضع العنوان والمفتاح واسم النموذج.",
    },
)

_CATALOGUE_BY_ID: Dict[str, Dict[str, Any]] = {
    item["provider_id"]: item for item in PROVIDER_CATALOGUE
}


def catalogue_entry(provider_id: str) -> Dict[str, Any]:
    """مدخل الفهرس لمزوّد، أو مدخل عام لمزوّد غير معروف."""
    found = _CATALOGUE_BY_ID.get(provider_id)
    if found is not None:
        return dict(found)
    return {
        "provider_id": provider_id,
        "display_name": provider_id or "مزوّد",
        "kind": "remote_api",
        "adapter_family": adapter_family_for(provider_id),
        "base_url": "",
        "model": "",
        "timeout": DEFAULT_TIMEOUT,
        "needs_key": True,
        "description_ar": "",
    }


def _post_json(
    url: str,
    payload: Dict[str, Any],
    *,
    headers: Dict[str, str],
    timeout: float,
) -> Any:
    """POST JSON بلا استثناءات شبكية — تُترجم كلها لرفض مفهوم.

    نستخدم ``urllib`` لا مكتبة خارجية: المشروع يبني به كل اتصالاته
    (انظر ``opencode_provider``)، وإضافة تبعية شبكية جديدة للحزمة مكسب
    صفر مقابل مخاطرة ترحيل.
    """
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    request = urllib.request.Request(url, data=body, method="POST")
    for name, value in headers.items():
        if value:
            request.add_header(name, value)
    request.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            raw = response.read().decode("utf-8", errors="replace")
        return json.loads(raw) if raw.strip() else {}
    except urllib.error.HTTPError as exc:
        detail = ""
        try:
            detail = exc.read().decode("utf-8", errors="replace")[:300]
        except Exception:  # noqa: BLE001
            detail = ""
        if exc.code in (401, 403):
            raise AIConnectionError(
                "المفتاح مرفوض من المزوّد. تحقّق من صحّته ومن صلاحياته.",
                reason="unauthorized",
            ) from exc
        if exc.code == 404:
            raise AIConnectionError(
                "عنوان الخدمة أو اسم النموذج غير صحيح.",
                reason="not_found",
            ) from exc
        if exc.code == 429:
            raise AIConnectionError(
                "المزوّد يرفض الطلبات المتقاربة أو استُهلك الرصيد. أعد المحاولة لاحقاً.",
                reason="rate_limited",
            ) from exc
        raise AIConnectionError(
            f"رفض المزوّد الطلب (رمز {exc.code})." + (f" {detail}" if detail else ""),
            reason="http_error",
        ) from exc
    except urllib.error.URLError as exc:
        # ``URLError`` يلفّ المهلة أيضاً: نتحقق أولاً كي لا تُصنَّف «تعذّر
        # الوصول» وهي في الحقيقة «انتهت المهلة».
        if isinstance(getattr(exc, "reason", None), (TimeoutError, _SocketTimeout)):
            raise AIConnectionError(
                "انتهت مهلة انتظار المزوّد. جرّب زيادة المهلة أو تحقّق من الشبكة.",
                reason="timeout",
            ) from exc
        raise AIConnectionError(
            "تعذّر الوصول إلى المزوّد. تحقّق من الاتصال بالإنترنت أو من العنوان.",
            reason="unreachable",
        ) from exc
    except (TimeoutError, _SocketTimeout) as exc:
        raise AIConnectionError(
            "انتهت مهلة انتظار المزوّد. جرّب زيادة المهلة أو تحقّق من الشبكة.",
            reason="timeout",
        ) from exc
    except (OSError, ValueError) as exc:
        raise AIConnectionError(
            "تعذّر إكمال الطلب إلى المزوّد.", reason="transport_error"
        ) from exc


class OpenAICompatibleProvider(AIProvider):
    """مزوّد يعتمد ``/chat/completions`` بصيغة OpenAI.

    يغطّي DeepSeek وGPT وأي خدمة متوافقة، ويُهيّأ من إعدادات المعالج
    (العنوان/النموذج/المهلة) مع قراءة المفتاح من مخزن الأسرار.
    """

    provider_id = "custom_openai_compatible"

    def __init__(
        self,
        *,
        provider_id: Optional[str] = None,
        base_url: str = "",
        model: str = "",
        timeout: float = DEFAULT_TIMEOUT,
        enabled: bool = True,
        fallback_provider_id: str = "",
        http: Any = None,
    ) -> None:
        pid = (provider_id or self.provider_id).strip()
        entry = catalogue_entry(pid)
        self.provider_id = pid
        self._base_url = (base_url or entry.get("base_url") or "").strip()
        self._model = (model or entry.get("model") or "").strip()
        self._timeout = float(timeout or entry.get("timeout") or DEFAULT_TIMEOUT)
        self._enabled = bool(enabled)
        self._fallback_provider_id = (fallback_provider_id or "").strip()
        #: نقطة حقن للنقل — الاختبارات تمرّر دالة بدل الشبكة.
        self._http = http
        self._last_error: Dict[str, Any] = {}
        #: سبب آخر قراءة فاشلة للنماذج حين حلّ الكتالوج الاحتياطي مكانها
        #: (يفيد «اختبار الاتصال» كي لا يُعلن اتصالاً ناجحاً عن قائمة كتالوج).
        self._preset_reason = ""
        self.info = ProviderInfo(
            provider_id=pid,
            display_name=str(entry.get("display_name") or pid),
            kind=ProviderKind.REMOTE_API,
            supports_model_switch=True,
            supports_vision=False,
            description_ar=str(entry.get("description_ar") or ""),
        )

    # ------------------------------------------------------------ خصائص العقد
    @property
    def base_url(self) -> str:
        return self._base_url

    @property
    def model(self) -> str:
        return self._model

    @property
    def timeout(self) -> float:
        return self._timeout

    @property
    def enabled(self) -> bool:
        return self._enabled

    @property
    def fallback_provider_id(self) -> str:
        return self._fallback_provider_id

    def describe(self) -> Dict[str, Any]:
        """وصف المزوّد للواجهة — **بلا المفتاح** إطلاقاً."""
        from core.security import secret_store

        key = secret_store.get_secret(secret_name_for(self.provider_id))
        return {
            "provider_id": self.provider_id,
            "display_name": self.info.display_name,
            "kind": self.info.kind.value,
            "adapter_family": adapter_family_for(self.provider_id),
            "base_url": self._base_url,
            "model": self._model,
            "timeout": self._timeout,
            "enabled": self._enabled,
            "fallback_provider_id": self._fallback_provider_id,
            "description_ar": self.info.description_ar,
            "has_key": bool(key),
            "key_masked": secret_store.mask(key),
            "needs_key": bool(catalogue_entry(self.provider_id).get("needs_key", True)),
        }

    # ---------------------------------------------------------------- الاكتشاف
    def discover(self, *, manual_path: Optional[str] = None) -> Optional[str]:
        """المزوّد البعيد لا يُكتشف: إعداد صريح أو لا شيء."""
        target = (manual_path or self._base_url or "").strip()
        if not target:
            return None
        self._base_url = target
        return target

    # -------------------------------------------------------------- الفحص
    def health_check(self) -> Dict[str, Any]:
        """«اختبار الاتصال»: يكفي أن يعرف المزوّد النماذجَ المتاحة.

        لا نُكمل محادثة كاملة في الفحص — طلب صغير رخيص يكشف المفتاح
        والعنوان والنموذج في ضربة واحدة.
        """
        report: Dict[str, Any] = {
            "connected": False,
            "version": "",
            "endpoint": self._base_url,
            "error_reason": "",
            "message_ar": "",
        }
        if not self._enabled:
            report["error_reason"] = "disabled"
            report["message_ar"] = "هذا المزوّد معطّل من الإعدادات."
            return report
        if not self._base_url:
            report["error_reason"] = "no_endpoint"
            report["message_ar"] = "لم يُضبط عنوان الخدمة لهذا المزوّد."
            return report
        # الخدمة المحلية (على هذا الجهاز) لا تُصدر مفاتيح: طلبها يمنع نجاح
        # الاتصال بلا سبب. المزوّد البعيد وحده يُطلب منه المفتاح.
        if not is_local_endpoint_url(self._base_url):
            from core.security import secret_store

            if not secret_store.get_secret(secret_name_for(self.provider_id)):
                report["error_reason"] = "missing_api_key"
                report["message_ar"] = "لم يُضبط مفتاح الوصول لهذا المزوّد."
                return report
        try:
            models = self.list_models()
        except AIConnectionError as exc:
            report["error_reason"] = str(getattr(exc, "reason", "") or "error")
            report["message_ar"] = str(exc)
            self._last_error = dict(report)
            return report
        except Exception as exc:  # noqa: BLE001 — الفحص لا يرفع أبداً
            report["error_reason"] = "error"
            report["message_ar"] = "تعذّر التحقّق من المزوّد."
            logger.warning("ai.health.failed provider=%s: %s", self.provider_id, exc)
            return report
        if self._preset_reason:
            # الكتالوج الاحتياطي حلّ مكان قراءة المزوّد: القائمة معلومة معروضة
            # لا دليل على اتصال. نعلن سبب الفشل الحقيقي بدل «الاتصال ناجح».
            report["error_reason"] = self._preset_reason
            report["message_ar"] = (
                "تعذّر قراءة نماذج المزوّد؛ تُعرض النماذج المجانية من الكتالوج "
                "الاحتياطي فقط (اختبار الاتصال غير مؤكَّد)."
            )
            self._last_error = dict(report)
            return report
        report["connected"] = True
        report["version"] = str(len(models))
        report["message_ar"] = (
            f"الاتصال ناجح — {len(models)} نموذج متاح."
            if models
            else "الاتصال ناجح."
        )
        self._last_error = {}
        return report

    # --------------------------------------------------------------- النماذج
    def _preset_fallback(self, reason: str = "") -> Optional[List[ModelInfo]]:
        """الكتالوج الاحتياطي — لمزوّد مفتوح النهاية فقط.

        المزوّد المتوافق مع OpenAI قد يكون OpenRouter أو أي خدمة أخرى،
        وعندها لا معنى لإرجاع أسماء نماذج لا يعرفها ذلك العنوان. لذلك
        الاحتياطي محصور في ``custom_openai_compatible`` (المخصّص من المستخدم)
        ولا يشمل مزوّدات بعنوان ثابت مثل Claude أو GPT.
        """

        if self.provider_id != "custom_openai_compatible":
            return None
        # عنوان محلي (Ollama/LM Studio) لا تُعرض له نماذج سحابية احتياطية:
        # القائمة السحابية هنا ليست نماذجه، وعرضها يُوهم بأنه يعمل.
        if is_local_endpoint_url(self._base_url):
            return None
        models = preset_models(self.provider_id, is_local=False)
        if models:
            self._preset_reason = reason
        return models or None

    def list_models(self) -> List[ModelInfo]:
        """قراءة ``/models`` من المزوّد. عند الفشل: النموذج المضبوط فقط.

        لا نرفع استثناءً هنا لأن الواجهة تسأل عن النماذج في كل فتح شاشة،
        وانقطاع الشبكة يجب أن يُظهر «مزوّد غير متاح» لا أن يُسقط الصفحة.
        ترفع فقط عند غياب أي معلومة تسمح بالعمل.
        """
        if not self._enabled:
            return []
        self._preset_reason = ""
        if not self._base_url:
            fallback = self._preset_fallback("no_endpoint")
            if fallback:
                return fallback
            raise AIConnectionError("لم يُضبط عنوان الخدمة.", reason="no_endpoint")
        key = ""
        if not is_local_endpoint_url(self._base_url):
            from core.security import secret_store

            key = secret_store.get_secret(secret_name_for(self.provider_id))
            if not key:
                fallback = self._preset_fallback("missing_api_key")
                if fallback:
                    return fallback
                raise AIConnectionError("لم يُضبط مفتاح الوصول.", reason="missing_api_key")

        url = self._base_url.rstrip("/") + "/models"
        request = urllib.request.Request(url, method="GET")
        if key:
            request.add_header("Authorization", f"Bearer {key}")
        failure_reason = "models_unavailable"
        try:
            with urllib.request.urlopen(request, timeout=self._timeout) as response:
                raw = response.read().decode("utf-8", errors="replace")
            payload = json.loads(raw) if raw.strip() else {}
        except urllib.error.HTTPError as exc:
            # نميّز سبب الفشل كي يصحّ تصنيف «اختبار الاتصال»: مفتاح مرفوض
            # ≠ عنوان خاطئ ≠ نموذج غير مدعوم.
            if exc.code in (401, 403):
                failure_reason = "unauthorized"
            elif exc.code == 404:
                failure_reason = "not_found"
            elif exc.code == 429:
                failure_reason = "rate_limited"
            else:
                failure_reason = "http_error"
            # المفتاح المرفوض والحدّ المسموح فشلان قاطعان: لا يصحّ إخفاؤهما
            # بإرجاع «النموذج المضبوط» كأنّ الاتصال سليم. أمّا 404 فبعض
            # الخدمات لا تنشر ``/models`` أصلاً فنتجاوزها بالنموذج المضبوط.
            if self._model and exc.code not in (401, 403, 429):
                return [self._model_info(self._model)]
            # مفتاح مرفوض أو حدّ مسموح: فشل قاطع لا يُخفى بالكتالوج الاحتياطي.
            if exc.code not in (401, 403, 429):
                fallback = self._preset_fallback(failure_reason)
                if fallback:
                    return fallback
            raise AIConnectionError(
                "تعذّر جلب قائمة النماذج من المزوّد.", reason=failure_reason
            ) from exc
        except urllib.error.URLError as exc:
            if isinstance(getattr(exc, "reason", None), (TimeoutError, _SocketTimeout)):
                failure_reason = "timeout"
            else:
                failure_reason = "unreachable"
            fallback = self._preset_fallback(failure_reason)
            if fallback:
                return fallback
            raise AIConnectionError(
                "تعذّر جلب قائمة النماذج من المزوّد.", reason=failure_reason
            ) from exc
        except (TimeoutError, _SocketTimeout) as exc:
            fallback = self._preset_fallback("timeout")
            if fallback:
                return fallback
            raise AIConnectionError(
                "تعذّر جلب قائمة النماذج من المزوّد.", reason="timeout"
            ) from exc
        except Exception:  # noqa: BLE001 — نتراجع إلى النموذج المضبوط
            if self._model:
                return [self._model_info(self._model)]
            fallback = self._preset_fallback(failure_reason or "unreachable")
            if fallback:
                return fallback
            raise AIConnectionError(
                "تعذّر جلب قائمة النماذج من المزوّد.", reason=failure_reason
            )

        items = payload.get("data") if isinstance(payload, dict) else None
        if not isinstance(items, list):
            if self._model:
                return [self._model_info(self._model)]
            fallback = self._preset_fallback("bad_response")
            if fallback:
                return fallback
            return []
        out: List[ModelInfo] = []
        for item in items:
            if not isinstance(item, dict):
                continue
            model_id = str(item.get("id") or "").strip()
            if not model_id:
                continue
            out.append(self._model_info(model_id))
        if not out:
            fallback = self._preset_fallback("no_models")
            if fallback:
                return fallback
        return out

    def _model_info(self, model_id: str) -> ModelInfo:
        # التصنيف يُقرأ من نوع المزوّد المعلن في الكتالوج، لا من اسم النموذج:
        # مزوّد محلي = بلا كلفة ولا مفتاح، ومزوّد بمفتاح = كلفة على المستخدم.
        # إضافة مزوّد جديد إلى الكتالوج تكفي ليُصنَّف تلقائياً بلا تعديل هنا.
        kind = str(catalogue_entry(self.provider_id).get("kind") or "").strip()
        is_local = kind == "local_binary"
        return ModelInfo(
            model_id=model_id,
            display_name=model_id,
            provider_id=self.provider_id,
            # مزوّد بمفتاح = كلفة على المستخدم، لا ندّعي المجان؛ والمحلي مجاني.
            # الاستثناء الوحيد: معرّف يُعلن المزوّد نفسه أنه مجاني (تصنيف
            # ``:free`` في الكتالوج الاحتياطي) — وإلا بقي مدفوعاً.
            is_free=is_local or is_declared_free_model(self.provider_id, model_id),
            is_local=is_local,
            qualified_id=f"{self.provider_id}/{model_id}",
        )

    # --------------------------------------------------------------- الإكمال
    def _chat_payload(
        self, request: PromptRequest, model_id: str
    ) -> Dict[str, Any]:
        messages: List[Dict[str, str]] = []
        if request.system_prompt:
            messages.append({"role": "system", "content": request.system_prompt})
        for message in request.messages:
            role = "assistant" if message.role == "assistant" else (
                "system" if message.role == "system" else "user"
            )
            messages.append({"role": role, "content": message.content})
        payload: Dict[str, Any] = {
            "model": model_id,
            "messages": messages,
            "temperature": float(request.temperature),
        }
        if request.max_tokens:
            payload["max_tokens"] = int(request.max_tokens)
        if request.json_mode:
            payload["response_format"] = {"type": "json_object"}
        return payload

    def complete(self, request: PromptRequest) -> CompletionResult:
        if not self._enabled:
            raise AIConnectionError(
                "هذا المزوّد معطّل من الإعدادات.", reason="disabled"
            )
        if not self._base_url:
            raise AIConnectionError("لم يُضبط عنوان الخدمة.", reason="no_endpoint")
        key = ""
        if not is_local_endpoint_url(self._base_url):
            from core.security import secret_store

            key = secret_store.get_secret(secret_name_for(self.provider_id))
            if not key:
                raise AIConnectionError("لم يُضبط مفتاح الوصول.", reason="missing_api_key")

        model_id = (request.model_id or self._model or "").strip()
        if not model_id:
            raise AIModelError(
                "لم يُحدَّد اسم النموذج لهذا المزوّد.", reason="no_model"
            )

        url = self._base_url.rstrip("/") + "/chat/completions"
        payload = self._chat_payload(request, model_id)
        post = self._http or _post_json
        data = post(
            url,
            payload,
            headers={"Authorization": f"Bearer {key}"} if key else {},
            timeout=self._timeout,
        )
        if not isinstance(data, dict):
            raise AIConnectionError(
                "استجابة المزوّد غير مفهومة.", reason="bad_response"
            )
        choices = data.get("choices")
        text = ""
        if isinstance(choices, list) and choices:
            first = choices[0]
            if isinstance(first, dict):
                message = first.get("message")
                if isinstance(message, dict):
                    text = str(message.get("content") or "")
                elif isinstance(first.get("text"), str):
                    text = first["text"]
        usage = data.get("usage") if isinstance(data.get("usage"), dict) else {}
        return CompletionResult(
            text=text,
            model_id=str(data.get("model") or model_id),
            provider_id=self.provider_id,
            prompt_tokens=int(usage.get("prompt_tokens") or 0),
            completion_tokens=int(usage.get("completion_tokens") or 0),
            raw={},
        )


class DeepSeekHarnessProvider(OpenAICompatibleProvider):
    """DeepSeek عبر واجهتها المتوافقة — نفس التنفيذ بعنوان ونموذج خاصين."""

    provider_id = "deepseek_harness"


class GptProvider(OpenAICompatibleProvider):
    provider_id = "gpt"


class CustomOpenAICompatibleProvider(OpenAICompatibleProvider):
    provider_id = "custom_openai_compatible"


class ClaudeProvider(OpenAICompatibleProvider):
    """Claude عبر ``/v1/messages`` — تختلف الأسماء عن OpenAI فتُعاد التسمية.

    لماذا لا نستخدم طبقة وسيطة متوافقة؟ لأن المستخدم يضع مفتاحاً حقيقياً
    متوقّعاً أن يعمل مع الخدمة نفسها؛ تحويل الطلب هنا أرخص من إلزامه
    بعنوان وسيط.
    """

    provider_id = "claude"

    def _claude_payload(
        self, request: PromptRequest, model_id: str
    ) -> Dict[str, Any]:
        messages: List[Dict[str, str]] = []
        for message in request.messages:
            if message.role == "system":
                continue
            messages.append(
                {
                    "role": "assistant" if message.role == "assistant" else "user",
                    "content": message.content,
                }
            )
        payload: Dict[str, Any] = {
            "model": model_id,
            "max_tokens": int(request.max_tokens or 1024),
            "temperature": float(request.temperature),
            "messages": messages,
        }
        if request.system_prompt:
            payload["system"] = request.system_prompt
        return payload

    def complete(self, request: PromptRequest) -> CompletionResult:
        if not self._enabled:
            raise AIConnectionError("هذا المزوّد معطّل من الإعدادات.", reason="disabled")
        if not self._base_url:
            raise AIConnectionError("لم يُضبط عنوان الخدمة.", reason="no_endpoint")
        key = ""
        if not is_local_endpoint_url(self._base_url):
            from core.security import secret_store

            key = secret_store.get_secret(secret_name_for(self.provider_id))
            if not key:
                raise AIConnectionError("لم يُضبط مفتاح الوصول.", reason="missing_api_key")
        model_id = (request.model_id or self._model or "").strip()
        if not model_id:
            raise AIModelError("لم يُحدَّد اسم النموذج.", reason="no_model")

        url = self._base_url.rstrip("/") + "/v1/messages"
        payload = self._claude_payload(request, model_id)
        post = self._http or _post_json
        headers = {"anthropic-version": "2023-06-01"}
        if key:
            headers["x-api-key"] = key
        data = post(
            url,
            payload,
            headers=headers,
            timeout=self._timeout,
        )
        if not isinstance(data, dict):
            raise AIConnectionError("استجابة المزوّد غير مفهومة.", reason="bad_response")
        blocks = data.get("content")
        text = ""
        if isinstance(blocks, list):
            text = "".join(
                str(block.get("text") or "")
                for block in blocks
                if isinstance(block, dict) and block.get("type") == "text"
            )
        usage = data.get("usage") if isinstance(data.get("usage"), dict) else {}
        return CompletionResult(
            text=text,
            model_id=str(data.get("model") or model_id),
            provider_id=self.provider_id,
            prompt_tokens=int(usage.get("input_tokens") or 0),
            completion_tokens=int(usage.get("output_tokens") or 0),
            raw={},
        )


class GeminiProvider(OpenAICompatibleProvider):
    """Gemini عبر ``generateContent`` — المفتاح في الترويسة لا في المسار."""

    provider_id = "gemini"

    def complete(self, request: PromptRequest) -> CompletionResult:
        if not self._enabled:
            raise AIConnectionError("هذا المزوّد معطّل من الإعدادات.", reason="disabled")
        if not self._base_url:
            raise AIConnectionError("لم يُضبط عنوان الخدمة.", reason="no_endpoint")
        key = ""
        if not is_local_endpoint_url(self._base_url):
            from core.security import secret_store

            key = secret_store.get_secret(secret_name_for(self.provider_id))
            if not key:
                raise AIConnectionError("لم يُضبط مفتاح الوصول.", reason="missing_api_key")
        model_id = (request.model_id or self._model or "").strip()
        if not model_id:
            raise AIModelError("لم يُحدَّد اسم النموذج.", reason="no_model")

        url = (
            f"{self._base_url.rstrip('/')}/v1beta/models/"
            f"{model_id}:generateContent"
        )
        parts: List[Dict[str, str]] = []
        for message in request.messages:
            if message.role == "system":
                continue
            parts.append({"text": message.content})
        payload: Dict[str, Any] = {"contents": [{"role": "user", "parts": parts}]}
        if request.system_prompt:
            payload["systemInstruction"] = {
                "parts": [{"text": request.system_prompt}]
            }
        payload["generationConfig"] = {
            "temperature": float(request.temperature),
        }
        if request.max_tokens:
            payload["generationConfig"]["maxOutputTokens"] = int(request.max_tokens)
        if request.json_mode:
            payload["generationConfig"]["responseMimeType"] = "application/json"

        post = self._http or _post_json
        data = post(
            url,
            payload,
            headers={"x-goog-api-key": key} if key else {},
            timeout=self._timeout,
        )
        if not isinstance(data, dict):
            raise AIConnectionError("استجابة المزوّد غير مفهومة.", reason="bad_response")
        candidates = data.get("candidates")
        text = ""
        if isinstance(candidates, list) and candidates:
            first = candidates[0]
            if isinstance(first, dict):
                content = first.get("content")
                if isinstance(content, dict):
                    pieces = content.get("parts")
                    if isinstance(pieces, list):
                        text = "".join(
                            str(piece.get("text") or "")
                            for piece in pieces
                            if isinstance(piece, dict)
                        )
        usage = (
            data.get("usageMetadata")
            if isinstance(data.get("usageMetadata"), dict)
            else {}
        )
        return CompletionResult(
            text=text,
            model_id=model_id,
            provider_id=self.provider_id,
            prompt_tokens=int(usage.get("promptTokenCount") or 0),
            completion_tokens=int(usage.get("candidatesTokenCount") or 0),
            raw={},
        )


def build_open_providers(
    configs: Optional[Dict[str, Dict[str, Any]]] = None
) -> Dict[str, AIProvider]:
    """يبني مزوّدات المعالج من الفهرس، ويطبّق ما حفظه المستخدم.

    ``configs`` شكلها ``{provider_id: {base_url, model, timeout, enabled,
    fallback_provider_id}}``. المزوّد غير المذكور يبقى على افتراضياته،
    و``opencode`` لا يُعاد بناؤه هنا (له تنفيذ محلي خاص في السجل).
    """
    classes = {
        "deepseek_harness": DeepSeekHarnessProvider,
        "claude": ClaudeProvider,
        "gpt": GptProvider,
        "gemini": GeminiProvider,
        "custom_openai_compatible": CustomOpenAICompatibleProvider,
    }
    out: Dict[str, AIProvider] = {}
    for provider_id, cls in classes.items():
        entry = catalogue_entry(provider_id)
        settings = (configs or {}).get(provider_id) or {}
        enabled = settings.get("enabled")
        out[provider_id] = cls(
            provider_id=provider_id,
            base_url=str(settings.get("base_url") or entry.get("base_url") or ""),
            model=str(settings.get("model") or entry.get("model") or ""),
            timeout=float(settings.get("timeout") or entry.get("timeout") or DEFAULT_TIMEOUT),
            enabled=True if enabled is None else bool(enabled),
            fallback_provider_id=str(settings.get("fallback_provider_id") or ""),
        )
    return out
