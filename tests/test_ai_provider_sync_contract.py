# tests/test_ai_provider_sync_contract.py
"""
اختبارات حتمية (بلا شبكة) لكتالوج النماذج المجانية الاحتياطي ومزامنة الحزمة.

يُثبت ما يلي:
  1. الكتالوج الاحتياطي لا يقلّب نموذجاً مدفوعاً إلى مجاني.
  2. مزوّد بلا أداة مثبّتة أو بلا عنوان/مفتاح يعرض نماذج مجانية بدل «لا شيء».
  3. الحوكمة كما هي: ``no_free_models`` و ``paid_model_blocked`` لم تُمسّا.
  4. ملفات طبقة الذكاء الاصطناعي في المصدر مطابقة لنظيرتها في حزمة الإصدار.
"""
from __future__ import annotations

import ast
import hashlib
import os
import pathlib
import tempfile
import unittest

from core.services.ai.base import (
    AIModelError,
    AIProvider,
    CompletionResult,
    FREE_ENDPOINT_PRESETS,
    FREE_MODEL_PRESETS,
    ModelInfo,
    PromptRequest,
    ProviderInfo,
    ProviderKind,
    free_endpoint_presets,
    free_model_presets,
    is_declared_free_model,
    is_local_endpoint_url,
    preset_models,
)
from core.services.ai.opencode_provider import OpenCodeProvider
from core.services.ai.remote_provider import (
    CustomOpenAICompatibleProvider,
)

ROOT = pathlib.Path(__file__).resolve().parents[1]

#: الملفات التي يجب أن تطابق نظيرتها داخل حزمة الإصدار.
SYNCED_FILES = (
    "api_routers/ai_assistant.py",
    "core/services/ai/base.py",
    "core/services/ai/opencode_provider.py",
    "core/services/ai/remote_provider.py",
)


def _md5(path: pathlib.Path) -> str:
    return hashlib.md5(path.read_bytes()).hexdigest()


class _PaidOnlyProvider(AIProvider):
    """مزوّد وهمي: كل نماذجه مدفوعة — الحوكمة يجب أن ترفض."""

    provider_id = "fake_paid_only"
    info = ProviderInfo(
        provider_id="fake_paid_only",
        display_name="وهمي مدفوع",
        kind=ProviderKind.REMOTE_API,
    )

    def __init__(self, models):
        self._models = list(models)

    def discover(self, *, manual_path=None):
        return None

    def health_check(self):
        return {"connected": False, "version": "", "endpoint": "", "error_reason": ""}

    def list_models(self):
        return list(self._models)

    def complete(self, request: PromptRequest) -> CompletionResult:
        raise AIModelError("وهمي", reason="unsupported_model")


class FreeModelPresetContract(unittest.TestCase):
    """الكتالوج الاحتياطي: موجود، مجاني فعلاً، ولا يمنح المجان لاسم عشوائي."""

    def test_every_provider_has_presets_with_required_fields(self):
        self.assertTrue(FREE_MODEL_PRESETS, "الكتالوج الاحتياطي فارغ")
        for provider_id, entries in FREE_MODEL_PRESETS.items():
            with self.subTest(provider=provider_id):
                self.assertTrue(entries, f"لا مدخلات لمزوّد «{provider_id}»")
                for preset in entries:
                    self.assertTrue(str(preset.get("model_id") or "").strip())
                    self.assertTrue(str(preset.get("display_name") or "").strip())
                    self.assertTrue(str(preset.get("notes_ar") or "").strip())

    def test_preset_models_are_free_and_qualifed(self):
        for provider_id in FREE_MODEL_PRESETS:
            with self.subTest(provider=provider_id):
                models = preset_models(provider_id, is_local=False)
                self.assertTrue(models)
                for model in models:
                    self.assertIsInstance(model, ModelInfo)
                    self.assertTrue(model.is_free)
                    self.assertEqual(model.cost_input, 0.0)
                    self.assertEqual(model.cost_output, 0.0)
                    self.assertEqual(model.source, "preset")
                    self.assertEqual(
                        model.qualified_id, f"{provider_id}/{model.model_id}"
                    )

    def test_free_model_presets_returns_defensive_copies(self):
        first = free_model_presets("opencode")
        first[0]["model_id"] = "MUTATED"
        second = free_model_presets("opencode")
        self.assertNotEqual(second[0]["model_id"], "MUTATED")

    def test_paid_model_name_is_never_declared_free(self):
        # الخطر الأكبر: تزييف المجان بالاسم. يجب أن يبقى ``False``.
        for provider_id, model_id in (
            ("gpt", "gpt-4o"),
            ("gpt", "gpt-4o-mini"),
            ("claude", "claude-sonnet-4-5"),
            ("deepseek_harness", "deepseek-chat"),
            ("gemini", "gemini-2.0-flash"),
            ("custom_openai_compatible", "openai/gpt-4o"),
            ("", ""),
        ):
            with self.subTest(provider=provider_id, model=model_id):
                self.assertFalse(is_declared_free_model(provider_id, model_id))

    def test_declared_free_matches_preset_and_free_suffix(self):
        self.assertTrue(is_declared_free_model("opencode", "qwen2.5-coder:7b"))
        self.assertTrue(
            is_declared_free_model("opencode", "opencode/qwen2.5-coder:7b")
        )
        self.assertTrue(
            is_declared_free_model(
                "custom_openai_compatible", "prime-intellect/intellect-4:free"
            )
        )
        self.assertTrue(
            is_declared_free_model("custom_openai_compatible", "any/model:free")
        )
        # اللاحقة ``:free`` اصطلاح OpenRouter وحده — لا تُعمَّم على بقية المزوّدات.
        self.assertFalse(is_declared_free_model("gpt", "any/model:free"))
        self.assertFalse(is_declared_free_model("claude", "any/model:free"))


class ProviderFallbackContract(unittest.TestCase):
    """ مزوّد بلا أداة/عنوان/مفتاح يعرض الكتالوج بدل قائمة فارغة."""

    def test_opencode_without_binary_lists_local_free_presets(self):
        provider = OpenCodeProvider()
        provider.invalidate_models()
        models = provider.list_models()
        self.assertTrue(models)
        for model in models:
            self.assertTrue(model.is_free)
            self.assertTrue(model.is_local)
            self.assertEqual(model.cost_input, 0.0)
            self.assertEqual(model.cost_output, 0.0)

    def test_opencode_resolve_model_when_governed_to_free_only(self):
        provider = OpenCodeProvider()
        provider.invalidate_models()
        chosen = provider.resolve_model(None, True)
        self.assertTrue(chosen.is_free)
        self.assertTrue(chosen.is_local)
        self.assertIn(chosen.model_id, [p["model_id"] for p in FREE_MODEL_PRESETS["opencode"]])

    def test_opencode_unknown_model_stays_model_not_found(self):
        provider = OpenCodeProvider()
        provider.invalidate_models()
        with self.assertRaises(AIModelError) as ctx:
            provider.resolve_model("لا-يوجد-هكذا-نموذج", True)
        self.assertEqual(ctx.exception.reason, "model_not_found")

    def test_custom_provider_without_endpoint_lists_free_presets(self):
        provider = CustomOpenAICompatibleProvider(base_url="", model="")
        provider._base_url = ""
        models = provider.list_models()
        self.assertTrue(models)
        for model in models:
            self.assertTrue(model.is_free)
            self.assertFalse(model.is_local)
            self.assertEqual(model.source, "preset")

    def test_custom_provider_fallback_does_not_claim_connection(self):
        # الكتالوج معلومة معروضة لا دليل اتصال: «اختبار الاتصال» يجب أن يفشل.
        provider = CustomOpenAICompatibleProvider(base_url="", model="")
        provider._base_url = ""
        report = provider.health_check()
        self.assertFalse(report.get("connected"))


class GovernanceUnchangedContract(unittest.TestCase):
    """ الحوكمة القديمة تعمل كما هي — الكتالوج لم يفتح ثغرة."""

    def test_paid_only_provider_reports_no_free_models(self):
        paid = ModelInfo(
            model_id="gpt-4o",
            display_name="GPT-4o",
            provider_id="fake_paid_only",
            is_free=False,
        )
        provider = _PaidOnlyProvider([paid])
        with self.assertRaises(AIModelError) as ctx:
            provider.resolve_model(None, True)
        self.assertEqual(ctx.exception.reason, "no_free_models")

    def test_paid_model_blocked_when_explicitly_requested(self):
        paid = ModelInfo(
            model_id="gpt-4o",
            display_name="GPT-4o",
            provider_id="fake_paid_only",
            is_free=False,
        )
        provider = _PaidOnlyProvider([paid])
        with self.assertRaises(AIModelError) as ctx:
            provider.resolve_model("gpt-4o", True)
        self.assertEqual(ctx.exception.reason, "paid_model_blocked")

    def test_paid_model_allowed_when_governance_relaxed(self):
        paid = ModelInfo(
            model_id="gpt-4o",
            display_name="GPT-4o",
            provider_id="fake_paid_only",
            is_free=False,
        )
        provider = _PaidOnlyProvider([paid])
        chosen = provider.resolve_model("gpt-4o", False)
        self.assertEqual(chosen.model_id, "gpt-4o")


class EndpointPresetContract(unittest.TestCase):
    """قوالب العناوين الجاهزة: روابط سليمة، بلا أسرار، وتصنيف محلي صحيح."""

    def test_every_preset_has_required_fields_and_a_plain_url(self):
        self.assertTrue(FREE_ENDPOINT_PRESETS)
        for preset in FREE_ENDPOINT_PRESETS:
            with self.subTest(preset=preset.get("id")):
                for key in ("id", "display_name", "base_url", "auth_required", "is_local", "notes_ar"):
                    self.assertIn(key, preset)
                self.assertTrue(str(preset["id"]).strip())
                self.assertTrue(str(preset["display_name"]).strip())
                self.assertTrue(str(preset["notes_ar"]).strip())
                url = str(preset["base_url"])
                self.assertTrue(
                    url.startswith("http://") or url.startswith("https://"),
                    f"عنوان غير صالح: {url}",
                )
                # رابط وحده: لا معرّف حساب ولا مفتاح مدسوس في الاستعلام أو المسار.
                for forbidden in ("?", "sk-", "api_key=", "key=", "token=", "@"):
                    self.assertNotIn(forbidden, url, f"القالب يحمل أثر سرّ: {url}")

    def test_local_presets_never_require_a_key(self):
        local = [p for p in FREE_ENDPOINT_PRESETS if p["is_local"]]
        self.assertTrue(local, "لا قالب محلي — Ollama/LM Studio يجب أن يكونا حاضرين")
        for preset in local:
            with self.subTest(preset=preset["id"]):
                self.assertFalse(preset["auth_required"])
                self.assertTrue(is_local_endpoint_url(preset["base_url"]))
        for preset in FREE_ENDPOINT_PRESETS:
            if preset["auth_required"]:
                self.assertFalse(is_local_endpoint_url(preset["base_url"]))
                self.assertFalse(preset["is_local"])

    def test_free_endpoint_presets_returns_defensive_copies(self):
        first = free_endpoint_presets()
        self.assertEqual(len(first), len(FREE_ENDPOINT_PRESETS))
        first[0]["base_url"] = "http://example.invalid"
        first[0].setdefault("example_models", []).append("x")
        second = free_endpoint_presets()
        self.assertEqual(second[0]["base_url"], FREE_ENDPOINT_PRESETS[0]["base_url"])
        self.assertNotIn("x", second[0].get("example_models") or [])
        self.assertEqual(len(free_endpoint_presets(str(FREE_ENDPOINT_PRESETS[0]["id"]))), 1)
        self.assertEqual(free_endpoint_presets("لا-يوجد-هكذا"), [])

    def test_openrouter_preset_examples_are_declared_free(self):
        openrouter = [p for p in FREE_ENDPOINT_PRESETS if p["id"] == "openrouter"]
        self.assertEqual(len(openrouter), 1)
        provider_id = "custom_openai_compatible"
        for model_id in openrouter[0]["example_models"]:
            self.assertTrue(
                is_declared_free_model(provider_id, model_id),
                f"مثال غير مصنَّف مجانياً: {model_id}",
            )


class ProviderScopingContract(unittest.TestCase):
    """ترشيح النماذج لمزوّد بعينه — بلا شبكة وبلا مفاتيح."""

    def setUp(self) -> None:
        # مخزن أسرار مؤقّت فارغ: لا مفتاح حقيقي على الجهاز يُستعمل، ولا شبكة.
        self._tmp = tempfile.mkdtemp(prefix="yaseen-sync-secrets-")
        self._old_env = os.environ.get("YASEEN_SECRETS_DIR")
        os.environ["YASEEN_SECRETS_DIR"] = self._tmp

    def tearDown(self) -> None:
        if self._old_env is None:
            os.environ.pop("YASEEN_SECRETS_DIR", None)
        else:
            os.environ["YASEEN_SECRETS_DIR"] = self._old_env
        try:
            for item in pathlib.Path(self._tmp).glob("*"):
                item.unlink(missing_ok=True)
            os.rmdir(self._tmp)
        except OSError:
            pass

    def test_custom_provider_scope_lists_only_the_free_presets(self):
        provider = CustomOpenAICompatibleProvider(base_url="", model="")
        provider._base_url = ""
        models = provider.list_models()
        self.assertTrue(models)
        declared = {p["model_id"] for p in free_model_presets("custom_openai_compatible")}
        self.assertEqual({m.model_id for m in models}, declared)
        self.assertEqual(len(models), 3)
        for model in models:
            self.assertTrue(model.is_free)

    def test_local_endpoint_does_not_borrow_cloud_presets(self):
        # عنوان محلي (Ollama/LM Studio) لا تُعرض له نماذج سحابية: ليست نماذجه.
        provider = CustomOpenAICompatibleProvider(
            base_url="http://127.0.0.1:11434/v1", model=""
        )
        self.assertTrue(is_local_endpoint_url(provider.base_url))
        self.assertIsNone(provider._preset_fallback("no_key"))

    def test_cloud_endpoint_without_key_is_missing_api_key_not_unreachable(self):
        provider = CustomOpenAICompatibleProvider(
            provider_id="gpt",
            base_url="https://api.openai.com/v1",
            model="gpt-4o-mini",
        )
        report = provider.health_check()
        self.assertFalse(report.get("connected"))
        self.assertEqual(report.get("error_reason"), "missing_api_key")

    def test_local_endpoint_never_reports_missing_api_key(self):
        provider = CustomOpenAICompatibleProvider(
            base_url="http://127.0.0.1:11434/v1", model="llama3.2"
        )
        report = provider.health_check()
        self.assertFalse(report.get("connected"))
        self.assertNotEqual(report.get("error_reason"), "missing_api_key")
        self.assertTrue(report.get("error_reason"))

    def test_missing_api_key_is_classified_as_auth_error(self):
        source = (ROOT / "api_routers" / "ai_assistant.py").read_text(encoding="utf-8")
        tree = ast.parse(source)
        table = None
        for node in ast.walk(tree):
            if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
                if node.target.id == "_TEST_FAILURE_KINDS":
                    table = ast.literal_eval(node.value)
        self.assertIsNotNone(table, "جدول تصنيف أسباب الفشل غير موجود")
        self.assertEqual(table.get("missing_api_key"), "auth_error")
        self.assertEqual(set(table.values()), {
            "auth_error", "unreachable", "unsupported_model", "timeout",
        })


class EndpointPresetsRouteContract(unittest.TestCase):
    """المسار مُعلن، ومحميّ، ولا يُرجع مفاتيح."""

    def setUp(self) -> None:
        self.source = (ROOT / "api_routers" / "ai_assistant.py").read_text(encoding="utf-8")
        self.tree = ast.parse(self.source)

    def _function(self, name: str):
        for node in self.tree.body:
            if isinstance(node, ast.FunctionDef) and node.name == name:
                return node
        return None

    def test_endpoint_presets_route_is_registered_and_guarded(self) -> None:
        self.assertIn('@router.get("/api/ai/endpoint-presets"', self.source)
        node = self._function("ai_endpoint_presets")
        self.assertIsNotNone(node, "دالة المسار غير موجودة")
        segment = ast.get_source_segment(self.source, node) or ""
        self.assertTrue(
            "require_ai_visible" in segment or "_require_wizard_admin()" in segment,
            "المسار بلا تبعية حماية",
        )
        self.assertIn("free_endpoint_presets", segment)
        self.assertIn("contains_secrets", segment)
        self.assertIn("requires_test", segment)

    def test_models_route_accepts_a_provider_filter(self) -> None:
        node = self._function("ai_models")
        self.assertIsNotNone(node)
        args = [a.arg for a in node.args.args]
        self.assertIn("provider_id", args)
        segment = ast.get_source_segment(self.source, node) or ""
        self.assertIn("_provider_for(", segment)
        # لا يُفرغ القائمة أبداً: العرض كامل والتصنيف هو ما يتغيّر.
        self.assertIn("selectable_count", segment)
        self.assertIn("local_count", segment)
        self.assertNotIn("[m for m in models if m.is_free]", segment)

    def test_provider_lookup_never_writes_policy(self) -> None:
        node = self._function("_provider_for")
        self.assertIsNotNone(node, "دالة اختيار مزوّد للاستعراض غير موجودة")
        segment = ast.get_source_segment(self.source, node) or ""
        for forbidden in ("_save_settings", "set_secret", "delete_secret", "INSERT", "UPDATE "):
            self.assertNotIn(forbidden, segment, f"الترشيح يجب ألا يكتب: {forbidden}")
        self.assertIn("_registry(", segment)


class ReleaseSyncContract(unittest.TestCase):
    """ نسخة المصدر ونسخة حزمة الإصدار ملف واحد لا ملفان. """

    def setUp(self):
        self.dist = ROOT / "dist" / "YAseen_ERP_Release"
        if not self.dist.is_dir():
            self.skipTest("حزمة الإصدار غير موجودة في هذه البيئة")

    def test_ai_files_match_release_package(self):
        for relative in SYNCED_FILES:
            with self.subTest(file=relative):
                source = ROOT / relative
                packaged = self.dist / relative
                self.assertTrue(source.is_file(), f"مفقود في المصدر: {relative}")
                self.assertTrue(packaged.is_file(), f"مفقود في الحزمة: {relative}")
                self.assertEqual(
                    _md5(source),
                    _md5(packaged),
                    f"الحزمة متأخرة عن المصدر في: {relative}",
                )


if __name__ == "__main__":
    unittest.main()
