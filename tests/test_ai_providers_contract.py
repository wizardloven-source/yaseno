# tests/test_ai_providers_contract.py
"""
عقود مزوّدات الذكاء الاصطناعي — تُفحص من المصدر بلا استيراد التطبيق.

لماذا AST؟ لأن استيراد ``api_routers.ai_assistant`` يجرّ FastAPI وطبقة
قاعدة البيانات، والبيئة هنا بلا ``pytest`` ولا ``httpx``. الفحص على
المصدر يثبت ما يهمّ فعلاً: أن العقود الموعودة موجودة، وأن ما يجب ألا
يوجد فيها غائب (مفتاح مسرَّب، مسار بلا حارس، مزوّد بلا محوّل).

المطالب المغطاة:
  (أ) حصر مسارات المساعد وحُرّاسها      → AiRoutesContract
  (ب) حارس الرؤية وحدوده                 → AiVisibilityGuardContract
  (ج) الكتالوج وعائلات المحوّلات          → ProviderCatalogueContract
  (د) شكل بطاقة المزوّد بلا كشف المفتاح    → ProviderPayloadContract
  (هـ) حفظ المزوّد والمفتاح               → AiConfigWriteContract
  (و) تصنيف فشل «اختبار الاتصال»           → AiTestClassificationContract
  (ز) السلسلة البديلة تُبنى من الإعدادات    → AiFallbackContract
  (ح) مخزن الأسرار: DPAPI + الترقية        → SecretVaultRuntimeContract
"""
from __future__ import annotations

import ast
import json
import os
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
AI_ROUTER = ROOT / "api_routers" / "ai_assistant.py"
REMOTE = ROOT / "core" / "services" / "ai" / "remote_provider.py"
SECRETS = ROOT / "core" / "security" / "secret_store.py"

#: الحالات الأربع التي يفهمها المستخدم في «اختبار الاتصال». أي تصنيف
#: خارجها يعني رسالة غامضة في الواجهة.
FAILURE_KINDS = {"auth_error", "unreachable", "unsupported_model", "timeout"}

#: المسارات التنفيذية التي يجب أن تحمل حارس الرؤية (توكن + رؤية الدور).
GUARDED_ROUTES = {
    "POST /api/ai/connect",
    "POST /api/ai/disconnect",
    "GET /api/ai/models",
    "GET /api/ai/providers",
    "POST /api/ai/chat",
    "POST /api/ai/explain-record",
    "GET /api/ai/settings",
    "PUT /api/ai/settings",
    "GET /api/ai/presets",
    "POST /api/ai/presets/{preset_key}/draft",
    "GET /api/ai/whatsapp/templates",
    "GET /api/ai/whatsapp/statement",
}

#: مسارات يكتبها مدير النظام وحده (سياسة المعالج نفسها).
ADMIN_ROUTES = {"PUT /api/ai/config", "POST /api/ai/test"}

#: مسار استكشاف الحالة: توكن صالح يكفي، والرد يحمل علم الرؤية.
STATUS_ROUTE = "GET /api/ai/status"


# =============================================================================
# أدوات AST
# =============================================================================


def _parse(path: pathlib.Path) -> ast.Module:
    return ast.parse(path.read_text(encoding="utf-8"), filename=str(path))


def _text(path: pathlib.Path) -> str:
    return path.read_text(encoding="utf-8")


def _func(tree: ast.Module, name: str) -> ast.FunctionDef:
    for node in tree.body:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == name:
            return node  # type: ignore[return-value]
    raise AssertionError(f"الدالة {name} غير موجودة")


def _calls(node: ast.AST) -> list[str]:
    out: list[str] = []
    for child in ast.walk(node):
        if isinstance(child, ast.Call):
            fn = child.func
            if isinstance(fn, ast.Name):
                out.append(fn.id)
            elif isinstance(fn, ast.Attribute):
                out.append(fn.attr)
    return out


def _names(node: ast.AST) -> set[str]:
    """أسماء كل الكيانات المشار إليها في العقدة (نداءً أو إشارة)."""
    out: set[str] = set()
    for child in ast.walk(node):
        if isinstance(child, ast.Name):
            out.add(child.id)
        elif isinstance(child, ast.Attribute):
            out.add(child.attr)
    return out


def _literal(node: ast.AST, env: dict | None = None):
    """تقييم ثابت للأسماء الحرفية المعرَّفة في الملف نفسه فقط."""
    env = env or {}
    if isinstance(node, ast.Constant):
        return node.value
    if isinstance(node, ast.Name):
        if node.id in env:
            return env[node.id]
        raise AssertionError(f"اسم غير معروف في ثابت: {node.id}")
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, ast.USub):
        return -_literal(node.operand, env)
    if isinstance(node, ast.List):
        return [_literal(item, env) for item in node.elts]
    if isinstance(node, (ast.Tuple, ast.Set)):
        return tuple(_literal(item, env) for item in node.elts)
    if isinstance(node, ast.Dict):
        return {
            _literal(key, env): _literal(value, env)
            for key, value in zip(node.keys, node.values)
        }
    raise AssertionError(f"عقدة غير مدعومة في ثابت: {type(node).__name__}")


def _constants(tree: ast.Module) -> dict:
    env: dict = {}
    for node in tree.body:
        target = None
        value = None
        if isinstance(node, ast.Assign) and len(node.targets) == 1:
            if isinstance(node.targets[0], ast.Name):
                target = node.targets[0].id
                value = node.value
        elif isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
            target = node.target.id
            value = node.value
        if target and value is not None:
            try:
                env[target] = _literal(value, env)
            except AssertionError:
                continue
    return env


def _route_decorators(tree: ast.Module) -> dict[str, str]:
    out: dict[str, str] = {}
    for node in tree.body:
        if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        for decorator in node.decorator_list:
            if not isinstance(decorator, ast.Call):
                continue
            fn = decorator.func
            if not isinstance(fn, ast.Attribute) or fn.attr not in (
                "get",
                "post",
                "put",
                "delete",
                "patch",
            ):
                continue
            route = ""
            if decorator.args and isinstance(decorator.args[0], ast.Constant):
                route = str(decorator.args[0].value)
            out[node.name] = f"{fn.attr.upper()} {route}"
    return out


def _dependency_names(func: ast.FunctionDef) -> set[str]:
    """أسماء التبعيات المعلنة في ``Depends(...)`` بتوقيع المسار."""
    out: set[str] = set()
    defaults = list(func.args.defaults) + [d for d in func.args.kw_defaults if d]
    for default in defaults:
        if not isinstance(default, ast.Call):
            continue
        if not isinstance(default.func, ast.Name) or default.func.id != "Depends":
            continue
        arg = default.args[0] if default.args else None
        if isinstance(arg, ast.Name):
            out.add(arg.id)
        elif isinstance(arg, ast.Call):
            inner = arg.func
            if isinstance(inner, ast.Name):
                out.add(inner.id)
            elif isinstance(inner, ast.Attribute):
                out.add(inner.attr)
    return out


# =============================================================================
# (أ) حصر المسارات وحُرّاسها
# =============================================================================


class AiRoutesContract(unittest.TestCase):
    """كل مسار مساعد محميّ بحارس؛ ولا مسار تنفيذي بلا حارس.

    الحجب في الواجهة وحدها لا يكفي: من يعرف العنوان يصل مباشرة عبر
    الشبكة، فالحراسة يجب أن تكون على الخادم.
    """

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(AI_ROUTER)
        cls.src = _text(AI_ROUTER)
        cls.routes = _route_decorators(cls.tree)
        cls.funcs = {
            node.name: node
            for node in cls.tree.body
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
        }

    def test_the_full_route_map_is_registered(self) -> None:
        expected = GUARDED_ROUTES | ADMIN_ROUTES | {STATUS_ROUTE}
        found = set(self.routes.values())
        self.assertTrue(
            expected.issubset(found), f"مسارات غائبة: {sorted(expected - found)}"
        )

    def test_executable_routes_require_the_visibility_guard(self) -> None:
        for name, route in self.routes.items():
            if route not in GUARDED_ROUTES:
                continue
            deps = _dependency_names(self.funcs[name])
            self.assertIn(
                "require_ai_visible",
                deps,
                f"المسار {route} بلا حارس الرؤية (التبعيات: {sorted(deps)})",
            )

    def test_admin_routes_require_the_admin_guard(self) -> None:
        for name, route in self.routes.items():
            if route not in ADMIN_ROUTES:
                continue
            deps = _dependency_names(self.funcs[name])
            self.assertIn(
                "_require_wizard_admin",
                deps,
                f"المسار {route} بلا حارس مدير النظام (التبعيات: {sorted(deps)})",
            )

    def test_status_route_stays_open_but_reports_visibility(self) -> None:
        # مسار استكشاف الحالة يُستدعى قبل معرفة الرؤية؛ فيُعيد علماً بدل
        # خطأ 403 كي لا تتلقّى الواجهة خطأً وهي تسأل «ماذا أُظهر؟».
        name = next(k for k, v in self.routes.items() if v == STATUS_ROUTE)
        func = self.funcs[name]
        src = ast.get_source_segment(self.src, func) or ""
        self.assertIn("ai_tools_visible", src)
        self.assertIn("_hidden_response", src)
        self.assertIn('"visible"', src)

    def test_no_route_is_left_unguarded(self) -> None:
        for name, route in self.routes.items():
            deps = _dependency_names(self.funcs[name])
            self.assertTrue(
                deps & {"require_ai_visible", "_require_wizard_admin", "get_current_user"},
                f"المسار {route} بلا أي حارس",
            )


# =============================================================================
# (ب) حارس الرؤية: من يراه، وما الرسالة
# =============================================================================


class AiVisibilityGuardContract(unittest.TestCase):
    """الحارس يستعمل ``ai_tools_visible`` ويرفض بـ403 لا بخطأ داخلي."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(AI_ROUTER)
        cls.src = _text(AI_ROUTER)
        cls.consts = _constants(cls.tree)

    def test_guard_dependency_is_bound_in_the_router(self) -> None:
        node = _func(self.tree, "require_ai_visible")
        args = [a.arg for a in node.args.args]
        self.assertEqual(args, ["user"], "توقيع الحارس تغيّر")
        self.assertIn("ai_tools_visible", _calls(node))

    def test_guard_rejects_with_403(self) -> None:
        node = _func(self.tree, "require_ai_visible")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("HTTPException", body)
        self.assertIn("status_code=403", body)
        self.assertIn("MSG_AI_HIDDEN", body)

    def test_admin_always_sees_the_tools(self) -> None:
        node = _func(self.tree, "ai_tools_visible")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("is_super_admin", body)
        self.assertIn('"admin"', body)

    def test_permission_holders_are_not_less_than_the_admin_guard(self) -> None:
        # لو اختلف شرط «المدير» في الرؤية عن شرط حارس التعديل لَما رآها
        # من يملك توسيعها — فتصير السياسة عصيّة على صاحبها.
        visibility = ast.get_source_segment(
            self.src, _func(self.tree, "ai_tools_visible")
        ) or ""
        admin = ast.get_source_segment(
            self.src, _func(self.tree, "_require_wizard_admin")
        ) or ""
        for permission in ("system_config", "settings.manage_users", "manage_users"):
            self.assertIn(permission, visibility, f"نقص في الرؤية: {permission}")
            self.assertIn(permission, admin, f"نقص في الحارس: {permission}")

    def test_unknown_state_hides_the_tools(self) -> None:
        # الفشل يُخفي لا يُظهر: القراءة تفشل عند تعطّل قاعدة البيانات.
        node = _func(self.tree, "_read_visibility_policy")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("False", body)
        self.assertIn("VISIBILITY_AI_KEY", body)

    def test_policy_keys_match_the_wizard(self) -> None:
        self.assertEqual(self.consts.get("VISIBILITY_POLICY_KEY"), "user_visibility_policy")
        self.assertEqual(self.consts.get("VISIBILITY_AI_KEY"), "visibility_ai_tools")


# =============================================================================
# (ج) الكتالوج وعائلات المحوّلات
# =============================================================================


class ProviderCatalogueContract(unittest.TestCase):
    """لكل مزوّد في الكتالوج عائلة محوّل مطابقة، ولكل مزوّد مفتاح منفصل."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(REMOTE)
        cls.src = _text(REMOTE)
        cls.consts = _constants(cls.tree)
        cls.catalogue = list(cls.consts.get("PROVIDER_CATALOGUE") or ())

    def test_catalogue_is_not_empty(self) -> None:
        self.assertTrue(self.catalogue, "الكتالوج فارغ")

    def test_every_entry_declares_the_full_contract(self) -> None:
        required = {
            "provider_id",
            "display_name",
            "kind",
            "adapter_family",
            "base_url",
            "model",
            "timeout",
            "needs_key",
            "description_ar",
        }
        for entry in self.catalogue:
            missing = required - set(entry)
            self.assertFalse(
                missing, f"المزوّد {entry.get('provider_id')} ينقصه: {sorted(missing)}"
            )

    def test_adapter_family_map_agrees_with_the_catalogue(self) -> None:
        families = self.consts.get("ADAPTER_FAMILY_BY_PROVIDER") or {}
        for entry in self.catalogue:
            provider_id = entry["provider_id"]
            self.assertEqual(
                families.get(provider_id),
                entry["adapter_family"],
                f"عائلة المحوّل تختلف بين الخريطة والكتالوج: {provider_id}",
            )

    def test_provider_ids_are_unique(self) -> None:
        ids = [entry["provider_id"] for entry in self.catalogue]
        self.assertEqual(len(ids), len(set(ids)), f"معرّف مكرّر: {ids}")

    def test_keys_are_never_stored_for_local_providers(self) -> None:
        for entry in self.catalogue:
            if entry["kind"] == "local_binary":
                self.assertFalse(
                    entry["needs_key"],
                    f"المزوّد المحلي {entry['provider_id']} لا يحتاج مفتاحاً",
                )

    def test_timeout_falls_back_to_the_default(self) -> None:
        self.assertEqual(
            float(self.consts.get("DEFAULT_TIMEOUT")), 60.0, "المهلة الافتراضية تغيّرت"
        )


# =============================================================================
# (د) شكل بطاقة المزوّد: يكفي الواجهة ولا يكشف المفتاح
# =============================================================================


class ProviderPayloadContract(unittest.TestCase):
    """البطاقة تحمل ما تحتاجه الشاشة، ولا تحمل أي مادة مفتاح."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(AI_ROUTER)
        cls.src = _text(AI_ROUTER)

    def test_payload_keys_are_exactly_the_ui_contract(self) -> None:
        node = _func(self.tree, "_provider_payload")
        returned: dict = {}
        for child in ast.walk(node):
            if isinstance(child, ast.Return) and isinstance(child.value, ast.Dict):
                for key, value in zip(child.value.keys, child.value.values):
                    if isinstance(key, ast.Constant):
                        returned[str(key.value)] = ast.dump(value)
        required = {
            "provider_id",
            "display_name",
            "kind",
            "adapter_family",
            "supports_model_switch",
            "supports_vision",
            "description_ar",
            "is_default",
            "needs_key",
            "has_key",
            "key_masked",
            "is_active",
            "is_fallback",
            "default_base_url",
            "default_model",
        }
        self.assertEqual(set(returned), required, "عقد بطاقة المزوّد تغيّر")

    def test_payload_never_carries_a_raw_key(self) -> None:
        node = _func(self.tree, "_provider_payload")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertNotIn("api_key", body)
        self.assertIn("mask", body, "المفتاح يُعرض مقنَّعاً فقط")

    def test_key_state_masks_the_value(self) -> None:
        node = _func(self.tree, "_key_state")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("secret_store.mask", body)
        self.assertIn("has_key", body)

    def test_providers_listing_exposes_active_and_fallback(self) -> None:
        node = _func(self.tree, "ai_providers")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("ai_provider_id", body)
        self.assertIn("ai_fallback_provider_id", body)
        self.assertIn('"active"', body)
        self.assertIn('"fallback_provider_id"', body)

    def test_catalogue_only_providers_still_appear(self) -> None:
        # مزوّد في الكتالوج لم يُسجَّل في السجل الثابت يجب أن يظهر أيضاً،
        # وإلا صار التبديل إليه مستحيلاً من الواجهة.
        node = _func(self.tree, "ai_providers")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("catalogue", body)
        self.assertIn("continue", body)


# =============================================================================
# (هـ) حفظ المزوّد والمفتاح
# =============================================================================


class AiConfigWriteContract(unittest.TestCase):
    """المفتاح يذهب للمخزن المشفّر، والمزوّد المحلي لا يُعاد ضبطه."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(AI_ROUTER)
        cls.src = _text(AI_ROUTER)
        cls.request_cls = next(
            node
            for node in cls.tree.body
            if isinstance(node, ast.ClassDef) and node.name == "AIConfigRequest"
        )

    def test_config_request_carries_the_key_but_not_in_settings(self) -> None:
        fields = [
            node.target.id
            for node in self.request_cls.body
            if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name)
        ]
        for field in ("provider_id", "base_url", "model", "timeout", "enabled",
                      "fallback_provider_id", "api_key", "clear_key"):
            self.assertIn(field, fields, f"الحقل {field} مفقود من AIConfigRequest")

    def test_key_is_written_to_the_secret_store_only(self) -> None:
        node = _func(self.tree, "ai_update_config")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("secret_store.set_secret", body)
        self.assertIn("secret_store.delete_secret", body)
        self.assertIn("secret_name_for", body)

    def test_clearing_the_key_does_not_wipe_other_providers(self) -> None:
        node = _func(self.tree, "ai_update_config")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("secret_name = secret_name_for(provider_id)", body)
        self.assertIn("delete_secret(secret_name)", body)

    def test_local_provider_never_gets_an_endpoint(self) -> None:
        node = _func(self.tree, "ai_update_config")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn('is_local = provider_id == "opencode"', body)
        self.assertIn("if not is_local", body)

    def test_saved_settings_never_include_a_key(self) -> None:
        keys = _constants(self.tree).get("_AI_SETTING_KEYS") or []
        for forbidden in ("api_key", "ai_api_key", "ai_key"):
            self.assertNotIn(forbidden, keys, f"مفتاح {forbidden} لا يُكتب في الإعدادات")

    def test_settings_write_returns_policy_without_secrets(self) -> None:
        node = _func(self.tree, "ai_update_settings")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertNotIn("secret_store", body, "سياسة المساعد لا تلمس المخزن")

    def test_secret_failure_aborts_the_whole_write(self) -> None:
        # إن تعذّر حفظ المفتاح فلا نُكمل: حفظ مزوّد بلا مفتاح يبدو ناجحاً
        # وهو فاشل عند أول استخدام.
        node = _func(self.tree, "ai_update_config")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("لم يُغيَّر أي إعداد", body)


# =============================================================================
# (و) تصنيف فشل «اختبار الاتصال»
# =============================================================================


class AiTestClassificationContract(unittest.TestCase):
    """أسباب الفشل تُصنَّف في الحالات الأربع التي تفهمها الواجهة."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(AI_ROUTER)
        cls.src = _text(AI_ROUTER)
        cls.kinds = dict(_constants(cls.tree).get("_TEST_FAILURE_KINDS") or {})

    def test_kinds_table_is_closed(self) -> None:
        self.assertTrue(self.kinds, "جدول التصنيف فارغ")
        unknown = {v for v in self.kinds.values() if v not in FAILURE_KINDS}
        self.assertFalse(unknown, f"تصنيفات خارج العقد: {sorted(unknown)}")

    def test_unknown_reason_degrades_to_unreachable(self) -> None:
        self.assertIn("unreachable", FAILURE_KINDS)
        node = _func(self.tree, "_classify_test_failure")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("unreachable", body)
        self.assertIn("return", body)

    def test_empty_reason_is_not_classified(self) -> None:
        # النجاح لا يحمل تصنيفاً؛ لو أعطينا "" تصنيفاً لظهر فشل وهمي.
        node = _func(self.tree, "_classify_test_failure")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn('return ""', body)

    def test_test_endpoint_never_raises_to_the_ui(self) -> None:
        node = _func(self.tree, "ai_test_provider")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("health_check", body)
        self.assertIn("_classify_test_failure", body)
        self.assertIn("except Exception", body)

    def test_test_endpoint_reads_the_saved_policy_as_default(self) -> None:
        node = _func(self.tree, "ai_test_provider")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("_read_ai_settings", body)
        self.assertIn("build_default_registry", body)


# =============================================================================
# (ز) السلسلة البديلة تُبنى من الإعدادات المحفوظة
# =============================================================================


class AiFallbackContract(unittest.TestCase):
    """الفشل لا يُسقط المحادثة: مزوّد بديل يلتقط الطلب ويُبلَّغ عنه."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(AI_ROUTER)
        cls.src = _text(AI_ROUTER)

    def test_chat_builds_the_engine_from_saved_settings(self) -> None:
        node = _func(self.tree, "ai_chat")
        called = _calls(node)
        self.assertIn("AccountingAssistant", called)
        self.assertIn("_provider_configs", called)
        self.assertIn("_registry", called)

    def test_chat_reports_the_provider_that_actually_answered(self) -> None:
        node = _func(self.tree, "ai_chat")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("used_provider_id", body)
        self.assertIn("fallback_used", body)

    def test_explain_record_uses_the_same_binding(self) -> None:
        node = _func(self.tree, "ai_explain_record")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("_provider_configs", body)
        self.assertIn("AccountingAssistant", body)

    def test_local_provider_is_never_reconfigured(self) -> None:
        node = _func(self.tree, "_provider_configs")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn('"opencode"', body)
        self.assertIn("None", body)

    def test_disabled_assistant_refuses_to_chat(self) -> None:
        node = _func(self.tree, "ai_chat")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn("ai_enabled", body)
        self.assertIn('errors=["disabled"]', body)

    def test_chat_failure_is_not_an_http_error(self) -> None:
        # خطأ 500 يُعطّل الشاشة؛ الفشل هنا رسالة مساعد مفهومة.
        node = _func(self.tree, "ai_chat")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertNotIn("HTTPException", body)
        self.assertIn("except Exception", body)


# =============================================================================
# (ح) مخزن الأسرار — تشغيل حقيقي على مجلد مؤقت
# =============================================================================


class SecretVaultRuntimeContract(unittest.TestCase):
    """غلاف DPAPI يعمل فعلاً، ويقرأ الملف النصّي القديم ثم يرقّيه."""

    def setUp(self) -> None:
        self._tmp = tempfile.mkdtemp(prefix="yaseen-secrets-")
        self._old_env = os.environ.get("YASEEN_SECRETS_DIR")
        os.environ["YASEEN_SECRETS_DIR"] = self._tmp
        from core.security import secret_store
        self.store = secret_store
        self.path = secret_store.secrets_file()

    def tearDown(self) -> None:
        if self._old_env is None:
            os.environ.pop("YASEEN_SECRETS_DIR", None)
        else:
            os.environ["YASEEN_SECRETS_DIR"] = self._old_env
        try:
            self.path.unlink(missing_ok=True)
        except OSError:
            pass
        try:
            os.rmdir(self._tmp)
        except OSError:
            pass

    def test_round_trip(self) -> None:
        self.assertTrue(self.store.set_secret("ai_provider_key_gpt", "sk-test-1234567890"))
        self.assertEqual(
            self.store.get_secret("ai_provider_key_gpt"), "sk-test-1234567890"
        )
        self.assertTrue(self.store.has_secret("ai_provider_key_gpt"))
        self.assertIn("ai_provider_key_gpt", self.store.list_secret_names())
        self.assertTrue(self.store.delete_secret("ai_provider_key_gpt"))
        self.assertEqual(self.store.get_secret("ai_provider_key_gpt"), "")

    def test_value_is_not_plaintext_on_disk(self) -> None:
        self.store.set_secret("ai_provider_key_deepseek", "sk-secret-value-987654")
        raw = self.path.read_text(encoding="utf-8")
        self.assertNotIn("sk-secret-value-987654", raw)
        if self.store.dpapi_available():
            data = json.loads(raw)
            self.assertIn(self.store._VAULT_MARKER, data)
            self.assertEqual(data.get("scheme"), "dpapi")

    def test_plaintext_file_is_read_then_upgraded(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.write_text(
            json.dumps({"ai_provider_key_gemini": "legacy-key-123456"}),
            encoding="utf-8",
        )
        self.assertEqual(
            self.store.get_secret("ai_provider_key_gemini"), "legacy-key-123456"
        )
        self.store.set_secret("ai_provider_key_gemini", "legacy-key-123456")
        raw = self.path.read_text(encoding="utf-8")
        self.assertNotIn("legacy-key-123456", raw)
        if self.store.dpapi_available():
            self.assertIn(self.store._VAULT_MARKER, json.loads(raw))

    def test_corrupt_file_does_not_crash(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.write_text("{ not json", encoding="utf-8")
        self.assertEqual(self.store.get_secret("anything"), "")
        self.assertTrue(self.store.set_secret("ai_provider_key_x", "k-123456"))

    def test_mask_hides_all_but_the_tail(self) -> None:
        masked = self.store.mask("sk-abcdefghijkl9876")
        self.assertTrue(masked.endswith("9876"))
        self.assertNotIn("abcdefghijkl", masked)

    def test_store_is_outside_the_data_directory(self) -> None:
        self.assertNotIn("data", str(self.store.secrets_dir()).lower().split(os.sep)[-1:])


# =============================================================================
# (ط) تصنيف مجاني/محلي/مدفوع — من إعلان المزوّد لا من قائمة أسماء
# =============================================================================


class ModelTierContract(unittest.TestCase):
    """الفهرس يميّز المجاني والمحلي والمدفوع دون تجميد أسماء نماذج.

    القاعدة: التصنيف خاصية يعلنها المزوّد (تكلفة/نوع الكتالوج) ثم يُمرَّر في
    الحمولة. لا يوجد في الخادم ولا في الواجهة جدول أسماء نماذج «مجانية».
    """

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(AI_ROUTER)
        cls.src = _text(AI_ROUTER)
        cls.remote = _text(REMOTE)
        cls.base = _text(ROOT / "core" / "services" / "ai" / "base.py")
        cls.opencode = _text(ROOT / "core" / "services" / "ai" / "opencode_provider.py")

    def test_model_info_declares_is_local(self) -> None:
        self.assertIn("is_local: bool = False", self.base)
        self.assertIn("is_free: bool = True", self.base)

    def test_remote_provider_classifies_from_the_catalogue_not_names(self) -> None:
        node = next(
            (
                n
                for n in ast.walk(_parse(REMOTE))
                if isinstance(n, ast.FunctionDef) and n.name == "_model_info"
            ),
            None,
        )
        self.assertIsNotNone(node, "الدالة _model_info غير موجودة في المزوّد البعيد")
        body = ast.get_source_segment(self.remote, node) or ""
        self.assertIn('catalogue_entry(self.provider_id)', body)
        self.assertIn('== "local_binary"', body)
        self.assertIn("is_local=is_local", body)
        self.assertIn("is_free=is_local", body)

    def test_local_provider_marks_its_models_local(self) -> None:
        self.assertIn("is_local=True", self.opencode)
        self.assertIn("is_free=self._model_is_free(m)", self.opencode)

    def test_model_payload_adds_is_local_and_keeps_is_free(self) -> None:
        node = _func(self.tree, "_model_payload")
        returned = self._payload_keys(node)
        required = {
            "model_id",
            "qualified_id",
            "display_name",
            "provider_id",
            "is_free",
            "is_paid",
            "is_local",
            "cost_input",
            "cost_output",
            "context_window",
            "max_output",
            "supports_reasoning",
            "supports_toolcall",
            "supports_vision",
            "status",
        }
        self.assertEqual(set(returned), required, "عقد حمولة النموذج تغيّر")

    def test_models_endpoint_never_empties_the_list_silently(self) -> None:
        node = _func(self.tree, "ai_models")
        body = ast.get_source_segment(self.src, node) or ""
        # الفهرس يعرض كل النماذج مع تصنيفها؛ الحجب يُعلَن بـ selectable
        # بدل حذف الصفوف (وإلا ظهرت «لا نماذج» بلا سبب لمزوّد بمفتاح).
        self.assertNotIn("[m for m in models if m.is_free]", body)
        self.assertIn('item["selectable"]', body)
        self.assertIn('i["is_local"]', body)
        self.assertIn('"selectable_count"', body)
        self.assertIn('"local_count"', body)
        self.assertIn("policy_blocks_paid", body)

    def test_status_payload_counts_local_models(self) -> None:
        node = _func(self.tree, "_status_payload")
        body = ast.get_source_segment(self.src, node) or ""
        self.assertIn('"local_models": 0', body)
        self.assertIn('payload["local_models"]', body)
        self.assertIn('getattr(m, "is_local", False)', body)

    def test_free_policy_is_still_enforced_at_use_time(self) -> None:
        # الإبقاء على كل الصفوف في الفهرس لا يُلغي الحوكمة: القرار عند
        # الاستخدام في resolve_model (paid_model_blocked / no_free_models).
        self.assertIn("paid_model_blocked", self.base)
        self.assertIn("no_free_models", self.base)
        self.assertIn("if allowed_free_only and not chosen.is_free", self.base)

    @staticmethod
    def _payload_keys(node: ast.AST) -> list[str]:
        keys: list[str] = []
        for child in ast.walk(node):
            if isinstance(child, ast.Return) and isinstance(child.value, ast.Dict):
                for key in child.value.keys:
                    if isinstance(key, ast.Constant):
                        keys.append(str(key.value))
        return keys


if __name__ == "__main__":
    unittest.main(verbosity=2)
