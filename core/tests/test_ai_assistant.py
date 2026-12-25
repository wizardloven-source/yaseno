"""اختبارات طبقة المساعد الذكي (AI / OpenCode) — عقد الـ ERP الثابت.

الغرض: إثبات أن عقد YAseen ERP مع المساعد الذكي لا يعتمد على مزوّد أو
نموذج بعينه، وأن الحوكمة (النماذج المجانية حصراً / وضع المسودات) تُفرض في
الخادم لا في الواجهة.

هذه الاختبارات لا تتصل بـ OpenCode ولا تحتاج تشغيله:
  • سجل المزوّدين يُختبر بمزوّد وهمي (Fake) مسجّل داخل الاختبار.
  • مسار توليد المسودات يُختبر عبر بناء الرد من نص JSON خام.
"""
import json
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from core.services.ai import (  # noqa: E402
    AIProvider,
    AIProviderError,
    AIModelError,
    AIConnectionError,
    AccountingAssistant,
    AccountingContext,
    AssistantReply,
    CompletionResult,
    DRAFT_INVOICE_SALES,
    DRAFT_JOURNAL,
    INTENT_CREATE_SALES_INVOICE,
    INTENT_CREATE_JOURNAL_ENTRY,
    INTENT_GENERAL_HELP,
    ModelInfo,
    PromptRequest,
    ProviderInfo,
    ProviderKind,
    ProviderRegistry,
    VALID_INTENTS,
    build_reply,
    error_message_ar,
    extract_json,
    normalize_draft,
)


# ───────────────────────────────────────────────────────────────────────────
# مزوّد وهمي — يثبت أن السجل يعمل مع أي مزوّد، لا مع OpenCode فقط.
# ───────────────────────────────────────────────────────────────────────────
class FakeProvider(AIProvider):
    """مزوّد اختباري يسلّم نماذج محدّدة ورداً نصياً ثابتاً."""

    def __init__(self, models, reply_text="{}", provider_id="fake", display_name="مزوّد اختباري"):
        self._models = list(models)
        self._reply_text = reply_text
        self.provider_id = provider_id
        self.complete_calls = []
        self.info = ProviderInfo(
            provider_id=provider_id,
            display_name=display_name,
            kind=ProviderKind.REMOTE_API,
            description_ar="مزوّد وهمي للاختبارات",
        )

    def discover(self, *, manual_path=None):
        return f"fake://{self.provider_id}"

    def health_check(self):
        return {"connected": True, "provider": self.provider_id, "error_reason": ""}

    def list_models(self):
        return list(self._models)

    def complete(self, request: PromptRequest) -> CompletionResult:
        self.complete_calls.append(request)
        return CompletionResult(text=self._reply_text, model_id=request.model_id or "fake-1")


def _free(model_id="fake-free-1", provider_id="fake"):
    return ModelInfo(
        provider_id=provider_id,
        model_id=model_id,
        display_name=model_id,
        is_free=True,
        cost_input=0.0,
        cost_output=0.0,
    )


def _paid(model_id="fake-paid-1", provider_id="fake"):
    return ModelInfo(
        provider_id=provider_id,
        model_id=model_id,
        display_name=model_id,
        is_free=False,
        cost_input=3.0,
        cost_output=15.0,
    )


def _ctx(**kwargs):
    return AccountingContext(base_currency="USD", decimals=2, **kwargs)


# ───────────────────────────────────────────────────────────────────────────
# 1) سجل المزوّدين — التوسّع بلا لمس شاشة المحادثة
# ───────────────────────────────────────────────────────────────────────────
def test_registry_accepts_unknown_provider_without_touching_callers():
    """إضافة مزوّد جديد = register() فقط، ولا تتغير أي واجهة."""

    registry = ProviderRegistry()
    registry.register(FakeProvider([_free()]), make_default=True)

    assert registry.default_id == "fake"
    assert registry.ids() == ["fake"]

    provider = registry.require("fake")
    assert provider.list_models()[0].qualified_id == "fake/fake-free-1"


def test_registry_models_are_aggregated_across_providers():
    """النماذج من كل المزوّدين تُجمع في قائمة واحدة للواجهة."""

    registry = ProviderRegistry()
    registry.register(FakeProvider([_free("a-free-1", provider_id="fake-a")], provider_id="fake-a"), make_default=True)
    registry.register(FakeProvider([_free("b-free-1", provider_id="fake-b")], provider_id="fake-b"))

    models = registry.all_models()

    assert len(models) == 2
    assert {m.provider_id for m in models} == {"fake-a", "fake-b"}


def test_registry_unknown_provider_raises_connection_error():
    registry = ProviderRegistry()
    with pytest.raises(AIConnectionError) as exc:
        registry.require("does-not-exist")
    assert exc.value.reason == "unknown_provider"


def test_registry_empty_has_no_default_provider():
    """سجل فارغ لا يسلّم مزوّداً — وهذا سبب not_connected في الطبقة الأعلى."""

    registry = ProviderRegistry()
    assert registry.get() is None


# ───────────────────────────────────────────────────────────────────────────
# 2) حوكمة النماذج — الخادم يمنع المدفوع لا الواجهة
# ───────────────────────────────────────────────────────────────────────────
def test_paid_model_is_blocked_when_free_models_only():
    """الطلب المدفوع يُرفض بسبب واضح — لا يُنفَّذ صامتاً."""

    provider = FakeProvider([_free(), _paid()])

    with pytest.raises(AIModelError) as exc:
        provider.resolve_model("fake/fake-paid-1", True)

    assert exc.value.reason == "paid_model_blocked"


def test_paid_model_is_allowed_once_policy_is_off():
    provider = FakeProvider([_free(), _paid()])
    model = provider.resolve_model("fake/fake-paid-1", False)

    assert model is not None
    assert model.is_free is False
    assert model.model_id == "fake-paid-1"


def test_free_model_resolves_under_free_only_policy():
    provider = FakeProvider([_paid(), _free()])
    model = provider.resolve_model(None, True)

    assert model.is_free is True
    assert model.qualified_id == "fake/fake-free-1"


def test_no_free_models_reports_explicit_reason():
    provider = FakeProvider([_paid()])

    with pytest.raises(AIModelError) as exc:
        provider.resolve_model(None, True)

    assert exc.value.reason == "no_free_models"


def test_no_models_reports_explicit_reason():
    provider = FakeProvider([])

    with pytest.raises(AIModelError) as exc:
        provider.resolve_model(None, False)

    assert exc.value.reason == "no_models"


def test_unknown_model_id_reports_model_not_found():
    provider = FakeProvider([_free()])

    with pytest.raises(AIModelError) as exc:
        provider.resolve_model("fake/ghost", False)

    assert exc.value.reason == "model_not_found"


def test_every_policy_reason_has_arabic_message():
    """لا يظهر سبب تقني خام للمستخدم النهائي."""

    for reason in (
        "not_connected",
        "no_models",
        "no_free_models",
        "model_not_found",
        "paid_model_blocked",
        "provider_error",
        "internal_error",
    ):
        message = error_message_ar(reason)
        assert message.strip(), f"reason {reason} has no Arabic message"
        # لا حروف لاتينية متصلة كجملة تقنية داخل الرسالة العربية
        assert not any(ch.isascii() and ch.isalpha() for ch in message) or "OpenCode" in message


# ───────────────────────────────────────────────────────────────────────────
# 3) توليد المسودات — العقد المحاسبي مستقل عن النموذج
# ───────────────────────────────────────────────────────────────────────────
_SALES_JSON = {
    "intent": "create_sales_invoice",
    "confidence": 0.82,
    "explanation_ar": "فاتورة بيع للعميل أبو غضب بقيمة 6.00.",
    "draft_payload": {
        "kind": "sales_invoice",
        "date": "2026-12-01",
        "currency": "USD",
        "customer_name": "أبو غضب",
        "customer_id": "",
        "lines": [
            {"product_code": "COMP-A", "product_name": "جهاز", "quantity": 3, "unit_price": 2}
        ],
        "warnings": ["معرّف الطرف غير محدد"],
    },
}


def test_extract_json_reads_plain_object():
    assert extract_json(json.dumps(_SALES_JSON))["intent"] == "create_sales_invoice"


def test_extract_json_reads_fenced_block():
    raw = "إليك المسودة:\n```json\n" + json.dumps(_SALES_JSON) + "\n```\nشكراً."
    assert extract_json(raw)["confidence"] == 0.82


def test_extract_json_returns_none_for_prose():
    assert extract_json("لا أستطيع إنشاء فاتورة بدون بيانات.") is None


def test_build_reply_produces_valid_sales_draft():
    reply = build_reply(
        json.dumps(_SALES_JSON, ensure_ascii=False),
        default_currency="USD",
        base_currency="USD",
    )

    assert reply.intent == INTENT_CREATE_SALES_INVOICE
    assert reply.draft is not None
    assert reply.draft.kind == DRAFT_INVOICE_SALES
    assert reply.draft.party_name == "أبو غضب"
    assert reply.draft.amount_total == 6.0
    assert len(reply.draft.lines) == 1
    assert reply.draft.lines[0].total == 6.0


def test_build_reply_falls_back_to_general_help_for_prose():
    """نموذج لا يلتزم بالـ JSON لا يُسقط المحادثة."""

    reply = build_reply(
        "أهلاً بك. يمكنني مساعدتك في إنشاء فاتورة.",
        default_currency="USD",
        base_currency="USD",
    )

    assert reply.intent == INTENT_GENERAL_HELP
    assert reply.draft is None
    assert reply.explanation_ar


def test_unknown_intent_degrades_to_general_help():
    payload = dict(_SALES_JSON)
    payload["intent"] = "delete_all_invoices"

    reply = build_reply(
        json.dumps(payload, ensure_ascii=False),
        default_currency="USD",
        base_currency="USD",
    )

    assert reply.intent in VALID_INTENTS
    assert reply.intent == INTENT_GENERAL_HELP


def test_normalize_draft_balances_journal_sides():
    """القيد الناتج يجب أن يكون متوازناً أو يحمل تحذيراً."""

    draft = normalize_draft(
        {
            "currency": "USD",
            "sides": [
                {"account_code": "1100", "account_name": "الصندوق", "debit": 100},
                {"account_code": "4100", "account_name": "إيرادات", "credit": 100},
            ],
        },
        kind=DRAFT_JOURNAL,
        intent=INTENT_CREATE_JOURNAL_ENTRY,
        default_currency="USD",
        base_currency="USD",
    )

    assert draft.kind == DRAFT_JOURNAL
    assert round(sum(s.debit for s in draft.sides), 2) == 100.0
    assert round(sum(s.credit for s in draft.sides), 2) == 100.0
    assert draft.amount_total == 100.0
    assert not [w for w in draft.warnings if "غير متوازن" in w]


def test_unbalanced_journal_draft_is_flagged_not_silently_accepted():
    """الخادم لا يخترع قيداً متوازناً — بل يحذّر صراحةً."""

    draft = normalize_draft(
        {
            "currency": "USD",
            "sides": [
                {"account_code": "1100", "account_name": "الصندوق", "debit": 100},
                {"account_code": "4100", "account_name": "إيرادات", "credit": 70},
            ],
        },
        kind=DRAFT_JOURNAL,
        intent=INTENT_CREATE_JOURNAL_ENTRY,
        default_currency="USD",
        base_currency="USD",
    )

    assert any("غير متوازن" in w for w in draft.warnings)


def test_line_total_is_derived_when_the_model_omits_it():
    """إن لم يُرسل النموذج إجمالي البند يُحسب من الكمية × السعر."""

    draft = normalize_draft(
        {
            "currency": "USD",
            "lines": [{"product_name": "بند", "quantity": 3, "unit_price": 2.5}],
        },
        kind=DRAFT_INVOICE_SALES,
        intent=INTENT_CREATE_SALES_INVOICE,
        default_currency="USD",
        base_currency="USD",
    )

    assert draft.lines[0].total == 7.5
    assert draft.amount_total == 7.5


def test_mismatched_declared_total_is_warned_not_trusted_silently():
    """إجمالي النموذج يُقارن بمجموع البنود، وأي فرق يظهر كتحذير للمستخدم."""

    draft = normalize_draft(
        {
            "currency": "USD",
            "lines": [{"product_name": "بند", "quantity": 3, "unit_price": 2.5}],
            "amount_total": 9999,
        },
        kind=DRAFT_INVOICE_SALES,
        intent=INTENT_CREATE_SALES_INVOICE,
        default_currency="USD",
        base_currency="USD",
    )

    assert any("لا يساوي مجموع البنود" in w for w in draft.warnings)


# ───────────────────────────────────────────────────────────────────────────
# 4) المساعد — يعمل مع أي مزوّد مسجّل، ولا ينهار عند فشله
# ───────────────────────────────────────────────────────────────────────────
def test_assistant_uses_registered_provider_not_a_hardcoded_one():
    provider = FakeProvider(
        [_free()], reply_text=json.dumps(_SALES_JSON, ensure_ascii=False)
    )
    registry = ProviderRegistry()
    registry.register(provider, make_default=True)

    assistant = AccountingAssistant(registry=registry)
    reply = assistant.chat("فاتورة بيع 3 قطع بسعر 2 للعميل أبو غضب", context=_ctx())

    assert isinstance(reply, AssistantReply)
    assert reply.intent == INTENT_CREATE_SALES_INVOICE
    assert provider.complete_calls, "المزوّد المسجّل لم يُستدعَ"


def test_assistant_reports_connection_failure_without_raising():
    """غياب المزوّد لا يُسقط الطلب — يُرجع سبباً عربياً واضحاً."""

    registry = ProviderRegistry()  # فارغ
    assistant = AccountingAssistant(registry=registry)

    reply = assistant.chat("فاتورة بيع", context=_ctx())

    assert reply.draft is None
    assert reply.confidence == 0
    assert reply.explanation_ar.strip()
    assert reply.intent == INTENT_GENERAL_HELP
    assert reply.warnings, "يجب أن يحمل الرد تحذيراً يشرح السبب"


def test_assistant_respects_free_only_policy_end_to_end():
    provider = FakeProvider([_paid()])
    registry = ProviderRegistry()
    registry.register(provider, make_default=True)

    assistant = AccountingAssistant(registry=registry)
    reply = assistant.chat("فاتورة بيع", context=_ctx(), free_models_only=True)

    assert reply.draft is None
    assert reply.confidence == 0
    assert not provider.complete_calls, "يجب ألا يُستدعى النموذج المدفوع"


def test_assistant_accepts_explicit_model_and_provider():
    """اختيار النموذج من الواجهة يمرّ دون تغيير العقد."""

    provider = FakeProvider(
        [_free("fake-a"), _free("fake-b")],
        reply_text=json.dumps(_SALES_JSON, ensure_ascii=False),
    )
    registry = ProviderRegistry()
    registry.register(provider, make_default=True)

    assistant = AccountingAssistant(registry=registry)
    reply = assistant.chat(
        "فاتورة بيع",
        context=_ctx(),
        provider_id="fake",
        model_id="fake/fake-b",
    )

    assert reply.draft is not None
    assert provider.complete_calls[0].model_id in ("fake-b", "fake/fake-b")


# ───────────────────────────────────────────────────────────────────────────
# 5) السياق — لا يُشارَك إلا ما سُمح به
# ───────────────────────────────────────────────────────────────────────────
def test_context_omits_entity_sections_when_empty():
    """السياق الفارغ لا يُسرّب كيانات — ولا ينهار."""

    text = _ctx().to_prompt_text()

    assert "USD" in text
    assert "العملاء المطابَقون" not in text
    assert "حسابات الدليل المتاحة" not in text


def test_context_prompt_text_is_stable_for_zero_decimals():
    text = AccountingContext(base_currency="IQD", decimals=0).to_prompt_text()

    assert text.strip()
    assert "IQD" in text


def test_context_public_dict_has_no_prompt_text():
    """الواجهة ترى الأسماء فقط، لا نصوص البرومبت الداخلية."""

    public = _ctx().to_public_dict()

    assert public["base_currency"] == "USD"
    assert "prompt" not in public


# ───────────────────────────────────────────────────────────────────────────
# 6) عقد الـ API — المسارات موجودة في تطبيق FastAPI
# ───────────────────────────────────────────────────────────────────────────
def test_ai_routes_are_registered_in_the_api():
    from api import app

    paths = set(app.openapi().get("paths", {}).keys())
    expected = {
        "/api/ai/status",
        "/api/ai/connect",
        "/api/ai/disconnect",
        "/api/ai/models",
        "/api/ai/chat",
        "/api/ai/explain-record",
    }
    missing = expected - paths
    assert not missing, f"مسارات ناقصة: {missing}"


def test_ai_settings_request_accepts_all_policy_keys():
    """مفاتيح الحوكمة تُقبل من الواجهة كي يحفظها زر واحد."""

    from api_routers.ai_assistant import AISettingsRequest

    model = AISettingsRequest(
        ai_free_models_only=True,
        ai_paid_models_enabled=False,
        ai_draft_only_mode=True,
        ai_default_model="opencode/beam-free",
        ai_share_customers=True,
        ai_share_items=True,
        ai_share_accounts=True,
        ai_share_balances=False,
        ai_temperature=0.15,
        ai_max_history=6,
    )

    assert model.ai_free_models_only is True
    assert model.ai_paid_models_enabled is False
    assert model.ai_draft_only_mode is True


def test_chat_request_requires_a_non_empty_message():
    from pydantic import ValidationError

    from api_routers.ai_assistant import AIChatRequest

    with pytest.raises(ValidationError):
        AIChatRequest(message="")

    assert AIChatRequest(message="فاتورة بيع").message == "فاتورة بيع"


def test_status_and_models_endpoints_are_get_and_chat_is_post():
    """شكل المسارات مقفل — لا تتغير أفعال الـ HTTP على الواجهة."""

    from api import app

    paths = app.openapi().get("paths", {})

    assert "get" in paths["/api/ai/status"]
    assert "get" in paths["/api/ai/models"]
    assert "post" in paths["/api/ai/connect"]
    assert "post" in paths["/api/ai/chat"]
