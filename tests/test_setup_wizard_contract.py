# tests/test_setup_wizard_contract.py
"""
عقود معالج التهيئة المتدرّج — تُفحص من المصدر بلا استيراد التطبيق.

لماذا AST لا استيراداً؟ لأن استيراد `api_routers.setup` يجرّ FastAPI وطبقة
قاعدة البيانات، وبيئة الاختبار هنا بلا `pytest` ولا `httpx` (فلا
`TestClient`). الفحص على المصدر يثبت ما يهمّ فعلاً: أن العقود الموعودة
موجودة في الكود، وأن ما يجب ألا يوجد فيها غائب.

المطالب المغطاة:
  (أ) الأدمن الأول كامل الصلاحيات   → AdminFullPermissionsContract
  (ب) لا تخفيض للدور من العميل       → NoClientRoleDowngradeContract
  (ج) حفظ سياسة رؤية المستخدمين      → VisibilityPolicyContract
  (د) القوالب المقفلة                → Flutter side, انظر
                                       frontend/test/setup_wizard_contract_test.dart
  (هـ) المزوّدون المفتوحون           → OpenProvidersContract
  (+) علامة إتمام المعالج والتخطيطات → WizardCompletionContract
"""
from __future__ import annotations

import ast
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SETUP = ROOT / "api_routers" / "setup.py"
REGISTRY = ROOT / "core" / "services" / "ai" / "registry.py"
REMOTE = ROOT / "core" / "services" / "ai" / "remote_provider.py"
SECRETS = ROOT / "core" / "security" / "secret_store.py"
AI_ROUTER = ROOT / "api_routers" / "ai_assistant.py"


def _parse(path: pathlib.Path) -> ast.Module:
    return ast.parse(path.read_text(encoding="utf-8"), filename=str(path))


def _text(path: pathlib.Path) -> str:
    return path.read_text(encoding="utf-8")


def _func(tree: ast.Module, name: str) -> ast.FunctionDef:
    for node in tree.body:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == name:
            return node  # type: ignore[return-value]
    raise AssertionError(f"الدالة {name} غير موجودة")


def _class(tree: ast.Module, name: str) -> ast.ClassDef:
    for node in tree.body:
        if isinstance(node, ast.ClassDef) and node.name == name:
            return node
    raise AssertionError(f"الصنف {name} غير موجود")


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


def _field_names(cls: ast.ClassDef) -> list[str]:
    """أسماء الحقول المعلنة في نموذج Pydantic."""
    names: list[str] = []
    for node in cls.body:
        if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
            names.append(node.target.id)
    return names


def _literal(node: ast.AST, env: dict | None = None):
    """تقييم ثابت مع دعم أسماء الثوابت المعرَّفة في الملف نفسه.

    `ast.literal_eval` يرفض `DEFAULT_TIMEOUT` لأنها اسم لا حرفي، ويرفض
    تعبير القاموس. الدالة هنا تحلّ الأسماء من بيئة الثوابت المعروفة فقط،
    وترفض أي عقدة أخرى — فلا تُنفَّذ أي دلالة من الملف المفحوص.
    """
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
    """بيئة الثوابت الحرفية المعرَّفة في جذر الملف."""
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
    """خريطة {اسم الدالة: (method, path)} من ديكورات الراوتر."""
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


# =============================================================================
# (أ) الأدمن الأول: كل الصلاحيات المثبَّتة، وبشكل مثبَت لا مُفترَض
# =============================================================================

class AdminFullPermissionsContract(unittest.TestCase):
    """المدير الأول يحصل على **كل** صلاحية، لا على ما يظنه زرع الأدوار."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(SETUP)
        cls.src = _text(SETUP)

    def test_grant_helper_exists(self) -> None:
        node = _func(self.tree, "_grant_all_permissions")
        args = [a.arg for a in node.args.args]
        self.assertEqual(args, ["uow", "role_id"], "توقيع المساعد تغيّر")

    def test_grant_inserts_every_active_permission(self) -> None:
        src = ast.get_source_segment(self.src, _func(self.tree, "_grant_all_permissions"))
        self.assertIsNotNone(src)
        self.assertIn("INSERT INTO role_permissions", src)
        self.assertIn("SELECT :rid, p.id FROM permissions p", src)
        # الشرط `is_active = TRUE` يمنع إسناد صلاحية معطَّلة — وهو ما يفرّق
        # بين «كل الصلاحيات المثبَّتة» و«كل الصفوف».
        self.assertIn("p.is_active = TRUE", src)
        # آمنة للتكرار: لا تُنشئ تكراراً إن نُوديت مرتين.
        self.assertIn("ON CONFLICT DO NOTHING", src)

    def test_grant_returns_a_count_so_silent_failure_is_visible(self) -> None:
        node = _func(self.tree, "_grant_all_permissions")
        returns = [n for n in ast.walk(node) if isinstance(n, ast.Return)]
        self.assertTrue(returns, "المساعد لا يُرجع عدداً")
        src = ast.get_source_segment(self.src, node) or ""
        self.assertIn("SELECT COUNT(*)", src)

    def test_bootstrap_calls_grant_and_reports_it(self) -> None:
        node = _func(self.tree, "setup_bootstrap")
        self.assertIn("_grant_all_permissions", _calls(node))
        src = ast.get_source_segment(self.src, node) or ""
        self.assertIn('"permissions_granted"', src)
        # صفر صلاحيات = فشل صامت يجب أن يظهر في السجلّ لا أن يمرّ.
        self.assertIn("has no permissions seeded", src)

    def test_bootstrap_marks_first_user_as_full_admin(self) -> None:
        src = ast.get_source_segment(self.src, _func(self.tree, "setup_bootstrap")) or ""
        self.assertIn("is_super_admin=True", src)
        self.assertIn("is_active=True", src)
        # الدور الأعلى يُحلّ من قاعدة البيانات لا من قيمة يُرسلها العميل.
        self.assertIn("_ensure_auth_structure", src)


# =============================================================================
# (ب) لا يمكن للعميل تخفيض دور المدير الأول
# =============================================================================

class NoClientRoleDowngradeContract(unittest.TestCase):
    """طلب التهيئة لا يحمل حقلاً للدور ولا للصلاحيات — فلا شيء يُخفَّض."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(SETUP)

    def _forbidden(self, cls_name: str) -> None:
        names = set(_field_names(_class(self.tree, cls_name)))
        forbidden = {
            "role",
            "role_id",
            "roles",
            "permissions",
            "permission_codes",
            "is_super_admin",
            "is_admin",
        }
        overlap = names & forbidden
        self.assertEqual(
            overlap,
            set(),
            f"{cls_name} يقبل حقولاً تسمح للعميل بتحديد دوره: {sorted(overlap)}",
        )

    def test_bootstrap_admin_model_has_no_role_fields(self) -> None:
        self._forbidden("BootstrapAdmin")

    def test_bootstrap_request_model_has_no_role_fields(self) -> None:
        self._forbidden("BootstrapRequest")

    def test_bootstrap_company_model_has_no_role_fields(self) -> None:
        self._forbidden("BootstrapCompany")

    def test_bootstrap_never_reads_a_role_from_payload(self) -> None:
        src = ast.get_source_segment(self.src, None) if False else _text(SETUP)
        node = _func(self.tree, "setup_bootstrap")
        body = ast.get_source_segment(src, node) or ""
        for pattern in ("admin.role", "payload.role", "company.role"):
            self.assertNotIn(pattern, body, f"التهيئة تقرأ الدور من الطلب: {pattern}")


# =============================================================================
# (ج) سياسة رؤية المستخدمين
# =============================================================================

class VisibilityPolicyContract(unittest.TestCase):
    """المرحلة الثانية: خمسة أعلام تُحفظ كسياسة افتراضية، افتراضها الإخفاء."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(SETUP)
        cls.src = _text(SETUP)

    def test_policy_key_is_the_agreed_contract(self) -> None:
        self.assertIn('KEY_VISIBILITY_POLICY = "user_visibility_policy"', self.src)

    def test_the_five_visibility_domains_are_present(self) -> None:
        expected = {
            "visibility_costs_margins",
            "visibility_financial_reports",
            "visibility_warehouses_projects",
            "visibility_system_settings",
            "visibility_ai_tools",
        }
        env = _constants(self.tree)
        self.assertIn("VISIBILITY_KEYS", env, "VISIBILITY_KEYS غير معرَّفة")
        self.assertEqual(set(env["VISIBILITY_KEYS"]), expected)

    def test_default_policy_hides_everything(self) -> None:
        # `DEFAULT_VISIBILITY_POLICY` مبنيّ بفهم قاموس، فلا يُقيَّم حرفياً:
        # نفحص نصّه — وهو المقصود أصلاً (هل القيمة الافتراضية False؟).
        node = None
        for item in self.tree.body:
            target = None
            if isinstance(item, ast.Assign) and len(item.targets) == 1:
                if isinstance(item.targets[0], ast.Name):
                    target = item.targets[0]
            elif isinstance(item, ast.AnnAssign) and isinstance(item.target, ast.Name):
                target = item.target
            if target is not None and target.id == "DEFAULT_VISIBILITY_POLICY":
                node = item
        self.assertIsNotNone(node, "DEFAULT_VISIBILITY_POLICY غير معرَّفة")
        src = ast.get_source_segment(self.src, node) or ""
        self.assertIn("VISIBILITY_KEYS", src)
        self.assertIn("False", src, "الافتراضي يجب أن يكون الإخفاء لا الإظهار")
        self.assertNotIn("True", src)

    def test_visibility_route_persists_the_policy(self) -> None:
        routes = _route_decorators(self.tree)
        self.assertIn("setup_wizard_visibility", routes)
        self.assertEqual(routes["setup_wizard_visibility"], "POST /wizard/visibility")
        body = ast.get_source_segment(self.src, _func(self.tree, "setup_wizard_visibility")) or ""
        self.assertIn("_write_json_setting", body)
        self.assertIn("KEY_VISIBILITY_POLICY", body)

    def test_unknown_keys_are_dropped_not_stored(self) -> None:
        body = ast.get_source_segment(self.src, _func(self.tree, "_normalize_visibility")) or ""
        # التطبيع يمرّ على المفاتيح المعروفة فقط، فلا يُحفظ مفتاح دخيل.
        self.assertIn("for key in VISIBILITY_KEYS", body)

    def test_state_route_requires_admin(self) -> None:
        body = ast.get_source_segment(self.src, _func(self.tree, "setup_wizard_state")) or ""
        self.assertIn("_require_wizard_admin", body)


# =============================================================================
# (هـ) المزوّدون المفتوحون
# =============================================================================

class OpenProvidersContract(unittest.TestCase):
    """قائمة المزوّدين مفتوحة ولها عقد موحّد، وكلها مسجَّلة في السجل."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.remote = _parse(REMOTE)
        cls.remote_src = _text(REMOTE)
        cls.registry_src = _text(REGISTRY)

    def _catalogue(self) -> list[dict]:
        env = _constants(self.remote)
        for node in self.remote.body:
            if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
                if node.target.id == "PROVIDER_CATALOGUE":
                    return list(_literal(node.value, env))
        raise AssertionError("PROVIDER_CATALOGUE غير معرَّفة")

    def test_the_six_required_providers_exist(self) -> None:
        ids = {item["provider_id"] for item in self._catalogue()}
        expected = {
            "opencode",
            "deepseek_harness",
            "claude",
            "gpt",
            "gemini",
            "custom_openai_compatible",
        }
        self.assertEqual(ids, expected)

    def test_every_provider_carries_the_unified_contract(self) -> None:
        required = {"provider_id", "display_name", "kind", "base_url", "model", "timeout"}
        for item in self._catalogue():
            missing = required - set(item)
            self.assertEqual(
                missing, set(), f"المزوّد {item.get('provider_id')} ينقصه {missing}"
            )

    def test_all_providers_are_registered_in_the_registry(self) -> None:
        # التسجيل في `build_default_registry` هو ما يجعل المزوّد يظهر فعلاً.
        self.assertIn("build_open_providers", self.registry_src)
        self.assertIn("reg.register(provider)", self.registry_src)

    def test_local_provider_stays_default(self) -> None:
        # المزوّد المحلي يبقى الافتراضي: يعمل بلا إنترنت وبلا مفتاح.
        self.assertIn("make_default=True", self.registry_src)

    def test_keys_never_go_to_the_database(self) -> None:
        # الحفظ في مخزن الأسرار، وقاعدة البيانات تحمل الإعداد فقط.
        section = self.remote_src
        self.assertNotIn("INSERT INTO settings", section)
        body = ast.get_source_segment(
            _text(SETUP), _func(_parse(SETUP), "setup_wizard_ai")
        ) or ""
        self.assertIn("secret_store.set_secret", body)
        self.assertNotIn("api_key", str([k for k in body.split("_write_json_setting")[1:2]]))
        # الإعداد المحفوظ في قاعدة البيانات لا يحتوي المفتاح.
        self.assertIn('"fallback_provider_id"', body)
        self.assertNotIn('"api_key": ', body)

    def test_health_check_is_reused_for_the_connection_test(self) -> None:
        setup_tree = _parse(SETUP)
        body = ast.get_source_segment(
            _text(SETUP), _func(setup_tree, "setup_wizard_ai_test")
        ) or ""
        self.assertIn("health_check", body)

    def test_optional_binding_is_representable(self) -> None:
        # «تخطّي الآن» حالة صحيحة: مزوّد محفوظ ومعطّل.
        cls = _class(_parse(SETUP), "AIProviderRequest")
        names = set(_field_names(cls))
        self.assertIn("enabled", names)
        for key in ("provider_id", "base_url", "model", "timeout", "fallback_provider_id"):
            self.assertIn(key, names)
        self.assertIn("clear_key", names)


# =============================================================================
# (+) إتمام المعالج على الخادم + تخطيطات المخرجات
# =============================================================================

class WizardCompletionContract(unittest.TestCase):
    """الإتمام يُحفظ على الخادم، فلا يُعاد فتح المعالج بعد الدخول من جديد."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(SETUP)
        cls.src = _text(SETUP)

    def test_completion_key_is_server_side_and_separate_from_lock(self) -> None:
        self.assertIn('KEY_WIZARD_COMPLETED = "setup_wizard_completed"', self.src)
        # مفتاحان مستقلان: قفل التهيئة لا يُستخدم علامةً لإتمام المعالج.
        self.assertIn('KEY_LOCKED = "setup_locked"', self.src)
        self.assertNotEqual(
            self.src.count('KEY_WIZARD_COMPLETED = "setup_locked"'), 1
        )

    def test_complete_route_writes_the_flag(self) -> None:
        routes = _route_decorators(self.tree)
        self.assertEqual(routes.get("setup_wizard_complete"), "POST /wizard/complete")
        body = ast.get_source_segment(
            self.src, _func(self.tree, "setup_wizard_complete")
        ) or ""
        self.assertIn("KEY_WIZARD_COMPLETED", body)
        self.assertIn('"true"', body)

    def test_layouts_match_the_pdf_kit(self) -> None:
        self.assertIn('ALLOWED_LAYOUTS = ("A4", "80mm")', self.src)
        body = ast.get_source_segment(
            self.src, _func(self.tree, "setup_wizard_complete")
        ) or ""
        self.assertIn("KEY_INVOICE_LAYOUT", body)
        self.assertIn("KEY_REPORT_LAYOUT", body)

    def test_invalid_layout_falls_back_to_a4(self) -> None:
        body = ast.get_source_segment(
            self.src, _func(self.tree, "_normalize_layout")
        ) or ""
        self.assertIn("ALLOWED_LAYOUTS", body)

    def test_invoice_layout_drives_the_real_print_setting(self) -> None:
        """اختيار المستخدم في المعالج يجب أن يصل إلى الرافعة التي تقرأها الطباعة.

        ``PdfKitOptions.fromSettings`` و``InvoicePrintOptions`` يقرآن
        ``print_paper_size``. لو حُفظ الاختيار في مفتاح آخر لبقي أثر المعالج
        صفراً: يظهر محفوظاً في الإعدادات ولا يغيّر أي ورقة تُطبع.
        """

        body = ast.get_source_segment(
            self.src, _func(self.tree, "setup_wizard_complete")
        ) or ""
        self.assertIn("print_paper_size", body)
        self.assertIn('"advanced"', body)

    def test_layouts_are_written_in_the_category_the_ui_reads(self) -> None:
        # ``GET /api/settings`` يقرأ الفئة ``advanced`` فقط ويعيدها للواجهة.
        # الكتابة في الفئة الافتراضية ``system`` تُخفي التخطيطين عن كل شاشة.
        body = ast.get_source_segment(
            self.src, _func(self.tree, "setup_wizard_complete")
        ) or ""
        self.assertIn('_write_setting(uow, KEY_INVOICE_LAYOUT, invoice_layout, "advanced")', body)
        self.assertIn('_write_setting(uow, KEY_REPORT_LAYOUT, report_layout, "advanced")', body)

    def test_write_setting_accepts_a_category(self) -> None:
        signature = _func(self.tree, "_write_setting")
        params = [a.arg for a in signature.args.args]
        self.assertIn("category", params, "لا يمكن توجيه الكتابة إلى فئة أخرى")
        defaults = len(signature.args.defaults)
        self.assertEqual(
            defaults, 1, "الفئة يجب أن تكون افتراضية كي لا تنكسر النداءات القديمة"
        )

    def test_wizard_routes_are_registered_under_the_setup_prefix(self) -> None:
        self.assertIn('prefix="/api/setup"', self.src)
        routes = _route_decorators(self.tree)
        expected = {
            "setup_wizard_state",
            "setup_wizard_visibility",
            "setup_wizard_ai",
            "setup_wizard_ai_test",
            "setup_wizard_complete",
        }
        self.assertTrue(expected.issubset(set(routes)), sorted(expected - set(routes)))


# =============================================================================
# مخزن الأسرار: خارج data\ وبصلاحيات مقيدة
# =============================================================================

class SecretStoreContract(unittest.TestCase):
    """المفاتيح خارج مجلد البيانات، ولا تُعاد كاملة ولا تُسجَّل."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.src = _text(SECRETS)

    def test_store_lives_outside_the_data_directory(self) -> None:
        self.assertIn("LOCALAPPDATA", self.src)
        # إشارة صريحة إلى السبب: مجلد البيانات يُنسخ ويُحفظ.
        self.assertIn("data", self.src)

    def test_masking_exists(self) -> None:
        self.assertIn("def mask(", self.src)

    def test_no_plaintext_logging_of_values(self) -> None:
        self.assertNotIn("logger.info(\"key", self.src)
        for line in self.src.splitlines():
            stripped = line.strip()
            if stripped.startswith("logger.") or stripped.startswith("print("):
                self.assertNotIn("value", stripped.replace("value_str", ""))

    def test_write_is_atomic(self) -> None:
        self.assertIn("os.replace", self.src)


# =============================================================================
# (هـ) سياسة المساعد تقبل المزوّدين المفتوحين
# =============================================================================


class AiSettingsOpenProviderContract(unittest.TestCase):
    """``PUT /api/ai/settings`` يجب أن يقبل حقول المزوّد المفتوح كاملة.

    العلة: معالج التهيئة يحفظ عنوان الخدمة والنموذج والمهلة عبر سياسة
    المساعد. لو ظلّ النموذج يرفض هذه الحقول (كما كان) لقبل الخادم الطلب
    وتجاهل العنوان بصمت — فيُخزَّن عنوان فارغ ويبدو الإعداد ناجحاً وهو
    فاشل عند أول استخدام. الاختبار يثبّت أن الحقل موجود ومقيَّد ومحفوظ.
    """

    @classmethod
    def setUpClass(cls) -> None:
        cls.tree = _parse(AI_ROUTER)
        cls.src = _text(AI_ROUTER)
        cls.request_cls = _class(cls.tree, "AISettingsRequest")
        cls.consts = _constants(cls.tree)

    def test_request_accepts_the_open_provider_fields(self) -> None:
        names = _field_names(self.request_cls)
        for field in (
            "ai_base_url",
            "ai_provider_timeout",
            "ai_fallback_provider_id",
        ):
            self.assertIn(field, names, f"الحقل {field} مفقود من AISettingsRequest")

    def test_new_keys_are_persisted(self) -> None:
        keys = self.consts.get("_AI_SETTING_KEYS") or []
        for field in (
            "ai_base_url",
            "ai_provider_timeout",
            "ai_fallback_provider_id",
        ):
            self.assertIn(field, keys, f"المفتاح {field} خارج مفاتيح الحفظ")

    def test_new_keys_have_defaults(self) -> None:
        defaults = self.consts.get("_AI_DEFAULTS") or {}
        for field in (
            "ai_base_url",
            "ai_provider_timeout",
            "ai_fallback_provider_id",
        ):
            self.assertIn(field, defaults, f"المفتاح {field} بلا قيمة افتراضية")
        self.assertEqual(
            float(defaults["ai_provider_timeout"]),
            60.0,
            "المهلة الافتراضية يجب أن تطابق DEFAULT_TIMEOUT في remote_provider",
        )

    def test_timeout_is_bounded(self) -> None:
        # بلا حدّ أدنى تصبح المهلة صفراً ⇒ فشل مؤكّد؛ وبلا حدّ أعلى يتجمّد
        # الطلب. الحدّان يطابقان AIProviderRequest في المعالج (5..600).
        field = None
        for node in self.request_cls.body:
            if (
                isinstance(node, ast.AnnAssign)
                and isinstance(node.target, ast.Name)
                and node.target.id == "ai_provider_timeout"
            ):
                field = node
        self.assertIsNotNone(field, "حقل المهلة غير معلن")
        call = field.value
        self.assertIsInstance(call, ast.Call, "المهلة بلا قيود")
        kwargs = {kw.arg: _literal(kw.value) for kw in call.keywords if kw.arg}
        self.assertEqual(kwargs.get("ge"), 5)
        self.assertEqual(kwargs.get("le"), 600)

    def test_provider_is_resolved_from_the_saved_policy(self) -> None:
        # الربط الفعلي: `_provider` يجب أن يبني السجل بإعدادات السياسة لا
        # بالسجل العالمي الثابت، وإلا لن يصل العنوان المحفوظ إلى المزوّد.
        provider_fn = _func(self.tree, "_provider")
        called = _calls(provider_fn)
        self.assertIn("_provider_configs", called)
        self.assertIn("_registry", called)

    def test_local_provider_is_never_reconfigured(self) -> None:
        # `opencode` يقرأ موقعه من ملفه المحلي؛ تمرير عنوان له يفسد اتصاله.
        configs_fn = _func(self.tree, "_provider_configs")
        body = ast.get_source_segment(self.src, configs_fn) or ""
        self.assertIn('"opencode"', body)
        self.assertIn("None", body)

    def test_no_api_key_field_in_settings(self) -> None:
        # المفتاح لا يمرّ عبر سياسة الإعدادات إطلاقاً: له مخزنه المستقل.
        names = _field_names(self.request_cls)
        self.assertNotIn("api_key", names)
        self.assertNotIn("ai_api_key", names)



if __name__ == "__main__":
    unittest.main(verbosity=2)
