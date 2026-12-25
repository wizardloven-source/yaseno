"""
YAseen ERP — منسّق المساعد الذكي
=================================

هذا الملف هو **نقطة التنسيق الوحيدة** بين:
- المزوّد (OpenCode أو أي مزوّد آخر مسجّل في :mod:`core.services.ai.registry`)
- سياق المحاسبة (:mod:`core.services.ai.context`)
- عقد المسودة (:mod:`core.services.ai.drafts`)
- البرومبت المهيكل (:mod:`core.services.ai.prompts`)

فلسفة الصلابة
--------------
كل دالة هنا **لا ترفع استثناء إلى المستخدم**. أي فشل يتحوّل إلى
``AssistantReply`` يحمل ``error_reason`` ونصاً عربياً مفهوماً.
سبب ذلك: المساعد ميزة مساعدة، لا يجوز أن تُعطّل ERP أو تُظهر Traceback.
"""

from __future__ import annotations

import logging
import time
from typing import Any, Dict, List, Optional

from core.services.ai.base import (
    AIProviderError,
    AIProvider,
    ChatMessage,
    CompletionResult,
)
from core.services.ai.context import AccountingContext, AccountingContextBuilder
from core.services.ai.drafts import (
    INTENT_EXPLAIN_FINANCIAL,
    AssistantReply,
    build_reply,
)
from core.services.ai.prompts import StructuredPromptBuilder
from core.services.ai.registry import ProviderRegistry, registry as default_registry

logger = logging.getLogger(__name__)

#: رسائل عربية موحّدة لحالات الفشل — لا تُظهر مصطلحات تقنية للمستخدم.
_ERROR_MESSAGES_AR: Dict[str, str] = {
    "not_connected": "لم يتم الاتصال بمزوّد الذكاء الاصطناعي بعد. افتح إعدادات «المساعد الذكي» واضغط «اتصال».",
    "not_found": "لم يُعثر على OpenCode على هذا الجهاز. حدّد مسار الملف يدوياً من الإعدادات.",
    "unknown_provider": "مزوّد الذكاء الاصطناعي المحدد غير مسجّل في النظام.",
    "no_models": "لم يُعد المزوّد أي نموذج متاح. تحقق من تسجيل الدخول في OpenCode.",
    "no_free_models": "لا يوجد نموذج مجاني متاح حالياً. عطّل «النماذج المجانية حصراً» أو أضف رصيداً.",
    "paid_model_blocked": "النموذج المطلوب مدفوع، وخيار «النماذج المجانية حصراً» مفعّل.",
    "model_not_found": "النموذج المطلوب لم يعد متاحاً. اختر نموذجاً آخر من القائمة.",
    "model_unavailable": "النموذج المطلوب غير متاح حالياً.",
    "binary_failed": "تعذّر تشغيل OpenCode. تحقق من سلامة التثبيت.",
    "binary_timeout": "انتهت مهلة استجابة OpenCode. حاول مرة أخرى أو اختر نموذجاً أخف.",
    "cli_failed": "فشل تشغيل OpenCode من سطر الأوامر.",
    "empty_response": "أرجع النموذج رداً فارغاً. حاول إعادة صياغة الطلب.",
    "provider_error": "حدث خطأ غير متوقع في مزوّد الذكاء الاصطناعي.",
    "server_error": "تعذّر الاتصال بخادم OpenCode المحلي.",
    "server_failed": "توقّفت خدمة OpenCode المحلية أثناء الإقلاع. الاتصال المباشر عبر الملف التنفيذي ما زال متاحاً.",
    "server_timeout": "لم تجهز خدمة OpenCode المحلية خلال الوقت المتوقع. الاتصال المباشر عبر الملف التنفيذي ما زال متاحاً.",
    "internal_error": "تعذّرت معالجة الطلب. لم يُحفظ أي شيء.",
}


def error_message_ar(reason: str) -> str:
    """رسالة عربية مفهومة لسبب فشل معيّن."""

    return _ERROR_MESSAGES_AR.get(
        reason,
        "تعذّر إكمال الطلب. تحقق من إعدادات المساعد الذكي.",
    )


class AccountingAssistant:
    """منسّق المساعد: يستقبل نصاً، يُرجع مسودة أو شرحاً، دون أن يفشل."""

    def __init__(
        self,
        *,
        registry: Optional[ProviderRegistry] = None,
        context_builder: Optional[AccountingContextBuilder] = None,
        prompt_builder: Optional[StructuredPromptBuilder] = None,
    ) -> None:
        self._registry = registry or default_registry
        self._context_builder = context_builder or AccountingContextBuilder()
        self._prompt_builder = prompt_builder or StructuredPromptBuilder()

    # --------------------------------------------------------------- أدوات داخلية
    def _resolve(self, provider_id: Optional[str]) -> AIProvider:
        """يعيد المزوّد المطلوب أو الافتراضي — يرفع فقط لأخطاء التسجيل."""

        if provider_id:
            return self._registry.require(provider_id)
        default_id = self._registry.default_id
        if not default_id:
            raise AIProviderError("no provider", reason="unknown_provider")
        return self._registry.require(default_id)

    @staticmethod
    def _pick_model(
        provider: AIProvider,
        model_id: Optional[str],
        free_only: bool,
    ):
        """يختار النموذج وفق سياسة المجاني/المدفوع."""

        return provider.resolve_model(model_id, free_only)

    def _failure(
        self,
        reason: str,
        *,
        started: float,
        model_id: str = "",
        provider_id: str = "",
        extra_warnings: Optional[List[str]] = None,
    ) -> AssistantReply:
        """يبني رداً فاشلاً بلغة مفهومة بدل رفع استثناء."""

        warnings = [error_message_ar(reason)]
        if extra_warnings:
            warnings.extend(extra_warnings)
        return AssistantReply(
            explanation_ar=error_message_ar(reason),
            confidence=0.0,
            warnings=warnings,
            model_id=model_id,
            provider_id=provider_id,
            latency_ms=int((time.time() - started) * 1000),
        )

    def _fallback_chain(self, provider: AIProvider) -> List[str]:
        """ترتيب المزوّدات البديلة: البديل الصريح أولاً ثم الباقي بلا تكرار.

        لا نستخدم إلا ما هو مسجَّل فعلاً في السجل — مزوّد غير معروف لا
        يُسقط المحادثة، بل يُتخطّى.
        """

        primary = getattr(provider, "provider_id", "") or ""
        ordered: List[str] = []
        explicit = str(getattr(provider, "fallback_provider_id", "") or "").strip()
        candidates = [explicit, *getattr(self._registry, "ids", lambda: [])()]
        for candidate in candidates:
            name = str(candidate or "").strip()
            if not name or name == primary or name in ordered:
                continue
            if self._registry.get(name) is None:
                continue
            ordered.append(name)
        return ordered

    def _attempt(
        self,
        provider: AIProvider,
        *,
        text: str,
        context: AccountingContext,
        model_id: Optional[str],
        free_models_only: bool,
        history: List[ChatMessage],
        want_draft: bool,
    ) -> tuple[Optional[CompletionResult], str, str]:
        """محاولة إكمال واحدة: (النتيجة أو None, модель, سبب الفشل)."""

        try:
            model = self._pick_model(provider, model_id, free_models_only)
        except AIProviderError as exc:
            logger.warning("ai.chat.model_failed reason=%s", exc.reason)
            return None, "", exc.reason
        except Exception:  # noqa: BLE001
            logger.exception("ai.chat.model_unexpected")
            return None, "", "internal_error"

        request = self._prompt_builder.build_chat_request(
            text,
            context,
            history=history,
            model_id=model.model_id,
            want_draft=want_draft,
        )
        try:
            result: CompletionResult = provider.complete(request)
        except AIProviderError as exc:
            logger.warning(
                "ai.chat.complete_failed reason=%s detail=%s", exc.reason, exc.message
            )
            return None, model.model_id, exc.reason
        except Exception:  # noqa: BLE001 — لا Traceback للمستخدم
            logger.exception("ai.chat.unexpected_failure")
            return None, model.model_id, "internal_error"
        return result, model.model_id, ""

    # ---------------------------------------------------------------- المحادثة
    def chat(
        self,
        user_text: str,
        *,
        context: AccountingContext,
        provider_id: Optional[str] = None,
        model_id: Optional[str] = None,
        free_models_only: bool = True,
        history: Optional[List[Dict[str, str]]] = None,
        want_draft: bool = True,
    ) -> AssistantReply:
        """طلب محادثة كامل: سياق + برومبت + مزوّد + تحليل الرد."""

        started = time.time()
        text = (user_text or "").strip()
        if not text:
            return AssistantReply(
                explanation_ar="اكتب طلبك أولاً.",
                warnings=["الطلب فارغ."],
            )

        try:
            provider = self._resolve(provider_id)
        except AIProviderError as exc:
            logger.warning("ai.chat.resolve_failed reason=%s", exc.reason)
            return self._failure(exc.reason, started=started, provider_id=provider_id or "")

        pid = getattr(provider, "provider_id", "") or (provider_id or "")

        history_msgs = [
            ChatMessage(role=str(h.get("role") or "user"), content=str(h.get("content") or ""))
            for h in (history or [])
            if isinstance(h, dict) and str(h.get("content") or "").strip()
        ]

        warnings_extra: List[str] = []
        result, used_model, reason = self._attempt(
            provider,
            text=text,
            context=context,
            model_id=model_id,
            free_models_only=free_models_only,
            history=history_msgs,
            want_draft=want_draft,
        )
        used_provider = pid

        # فشل المزوّد الأساسي: نجرّب البديل الصريح ثم بقية المسجَّل، مع
        # إبقاء المحادثة تعمل. الفشل الكامل يُبلَّغ بلغة مفهومة بلا Traceback.
        if result is None:
            for fallback_id in self._fallback_chain(provider):
                alt = self._registry.get(fallback_id)
                if alt is None:
                    continue
                alt_result, alt_model, alt_reason = self._attempt(
                    alt,
                    text=text,
                    context=context,
                    model_id=model_id,
                    free_models_only=free_models_only,
                    history=history_msgs,
                    want_draft=want_draft,
                )
                if alt_result is not None:
                    result, used_model = alt_result, alt_model
                    used_provider = fallback_id
                    warnings_extra.append(
                        "تمّ استخدام مزوّد بديل بعد تعذّر المزوّد المختار."
                    )
                    reason = ""
                    break
                reason = alt_reason or reason

        if result is None:
            return self._failure(
                reason or "provider_error",
                started=started,
                model_id=used_model,
                provider_id=pid,
                extra_warnings=warnings_extra or None,
            )

        reply = build_reply(
            result.text or "",
            default_currency=context.base_currency,
            base_currency=context.base_currency,
        )
        reply.model_id = result.model_id or used_model
        reply.provider_id = result.provider_id or used_provider
        reply.used_provider_id = used_provider
        reply.fallback_used = bool(used_provider and used_provider != pid)
        if warnings_extra:
            reply.warnings = [*warnings_extra, *list(reply.warnings or [])]
        reply.latency_ms = result.latency_ms or int((time.time() - started) * 1000)
        return reply

    # ------------------------------------------------------------------ الشرح
    def explain(
        self,
        record_kind: str,
        record_summary: Dict[str, Any],
        *,
        context: AccountingContext,
        question: str = "",
        provider_id: Optional[str] = None,
        model_id: Optional[str] = None,
        free_models_only: bool = True,
    ) -> AssistantReply:
        """شرح سجل مالي موجود بنص عربي مبسّط."""

        started = time.time()
        try:
            provider = self._resolve(provider_id)
        except AIProviderError as exc:
            return self._failure(exc.reason, started=started, provider_id=provider_id or "")

        pid = getattr(provider, "provider_id", "") or (provider_id or "")
        try:
            model = self._pick_model(provider, model_id, free_models_only)
        except AIProviderError as exc:
            return self._failure(exc.reason, started=started, provider_id=pid)

        request = self._prompt_builder.build_explanation_request(
            record_kind,
            record_summary,
            context,
            question=question,
            model_id=model.model_id,
        )

        try:
            result = provider.complete(request)
        except AIProviderError as exc:
            logger.warning("ai.explain.complete_failed reason=%s", exc.reason)
            return self._failure(exc.reason, started=started, model_id=model.model_id, provider_id=pid)
        except Exception:  # noqa: BLE001
            logger.exception("ai.explain.unexpected_failure")
            return self._failure("internal_error", started=started, model_id=model.model_id, provider_id=pid)

        text = (result.text or "").strip()
        return AssistantReply(
            intent=INTENT_EXPLAIN_FINANCIAL,
            explanation_ar=text or error_message_ar("empty_response"),
            confidence=0.7 if text else 0.0,
            warnings=[] if text else [error_message_ar("empty_response")],
            model_id=result.model_id or model.model_id,
            provider_id=result.provider_id or pid,
            latency_ms=result.latency_ms or int((time.time() - started) * 1000),
            raw_text=text,
        )


#: نسخة وحيدة مشتركة — بلا حالة قابلة للتغيير تخصّ المستخدم.
assistant = AccountingAssistant()


__all__ = ["AccountingAssistant", "assistant", "error_message_ar"]
