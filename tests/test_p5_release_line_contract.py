# tests/test_p5_release_line_contract.py
"""عقد دفعة P5 — واجهة عربية RTL، بوابة طباعة واحدة، وسطر إصدار واحد.

**ما يُثبَّت هنا:**

1. **اتجاه واحد للشجرة كلها:** كان ~18 شاشة تُغلّف نفسها بـ
   ``Directionality(textDirection: TextDirection.rtl)`` بينما ``MaterialApp``
   في ``main.dart`` لا يفرض اتجاهاً. الآن الجذر يفرض الاتجاه مرة واحدة،
   والاتجاه مشتقّ من لغة محفوظة (``ThemeProvider.language``) لا من ثابت،
   فتبديل اللغة من الإعدادات يكفي بلا إعادة تشغيل.
2. **محاذاة اتجاهية لا فيزيائية:** ``TextAlign.left`` و``Alignment.centerLeft``
   و``EdgeInsets.only(left: …)`` في سطحٍ عربيّ تعني «يمين» في RTL. صارت
   ``end/start`` و``AlignmentDirectional`` و``EdgeInsetsDirectional``.
3. **بوابة طباعة واحدة:** ``Printing.layoutPdf`` و``directPrintPdf`` لا
   تُستدعيان إلا من ``print_dispatch.dart``، ومعاينة/طباعة شاشة الإعدادات
   تمرّان بها، فلا يظهر حوار النظام بعد اختيار طابعة افتراضية.
4. **سطر إصدار واحد:** ``1.1.0`` في خدمة التحديث و``1.0.0`` في شاشة البدء
   و``v3.0.0`` في الشريط الجانبي كانت ثلاثة أرقام لمستخدم واحد. المصدر الآن
   ``APP_VERSION = "3.0.0"`` في الخادم و``AppVersion`` في الواجهة، والقيمة
   نفسها في المثبّت و``pubspec.yaml``.

**استثناءات موثّقة (ليست فجوات):**

- ``setup_wizard_screen.dart``: خلية معاينة **قيمة** رقمية تفرض
  ``TextDirection.ltr`` على النص وحده، فالمحاذاة الفيزيائية فيها هي الصحيحة.
- ``app_toast.dart`` و``command_palette.dart`` و``onboarding_screen.dart:883``:
  هوامش متساوية يميناً ويساراً (توسيط بصري)، فلا أثر لتبديل ``left`` بـ
  ``end``.
- ``pdf_*.dart`` تستخدم ``pw.Alignment.centerRight/centerLeft`` وهو محاذاة
  موجّهة بالاتجاه المعلن في المستند (``pw.TextDirection.rtl``)، ليست فيزيائية.

**لماذا تحليل مصدري؟** هذه ملفات Dart لا يستوردها Python؛ نقرأ نصّها ونتحقّق
من البصمة التي تمنع الانحدار. لا يلمس الملف ``data/`` ولا قاعدة بيانات ولا
أي خدمة شبكية، ولا يستورد ``api_routers``.
"""

from __future__ import annotations

import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
LIB = ROOT / "frontend" / "lib"

MAIN_PATH = LIB / "main.dart"
THEME_PROVIDER_PATH = LIB / "presentation" / "providers" / "theme_provider.dart"
APP_TABLE_PATH = LIB / "presentation" / "widgets" / "app_table.dart"
PRINT_DISPATCH_PATH = LIB / "services" / "print_dispatch.dart"
SETTINGS_PATH = LIB / "presentation" / "screens" / "settings" / "settings_screen.dart"
APP_VERSION_PATH = LIB / "utils" / "app_version.dart"
SPLASH_PATH = LIB / "presentation" / "screens" / "auth" / "splash_screen.dart"
LOGIN_PATH = LIB / "presentation" / "screens" / "auth" / "login_screen.dart"
USER_PICKER_PATH = LIB / "presentation" / "screens" / "auth" / "user_picker_screen.dart"
SIDEBAR_PATH = LIB / "presentation" / "widgets" / "sidebar_widget.dart"
PUBSPEC_PATH = ROOT / "frontend" / "pubspec.yaml"
UPDATER_PATH = ROOT / "core" / "services" / "updater_service.py"
SHARED_CONFIG_PATH = ROOT / "api_routers" / "shared" / "config.py"
BUILD_INSTALLER_PATH = ROOT / "tools" / "build_installer.py"
CHANGELOG_PATH = ROOT / "docs" / "CHANGELOG.md"

MAIN_SRC = MAIN_PATH.read_text(encoding="utf-8")
THEME_PROVIDER_SRC = THEME_PROVIDER_PATH.read_text(encoding="utf-8")
APP_TABLE_SRC = APP_TABLE_PATH.read_text(encoding="utf-8")
PRINT_DISPATCH_SRC = PRINT_DISPATCH_PATH.read_text(encoding="utf-8")
SETTINGS_SRC = SETTINGS_PATH.read_text(encoding="utf-8")
APP_VERSION_SRC = APP_VERSION_PATH.read_text(encoding="utf-8")
UPDATER_SRC = UPDATER_PATH.read_text(encoding="utf-8")
SHARED_CONFIG_SRC = SHARED_CONFIG_PATH.read_text(encoding="utf-8")
BUILD_INSTALLER_SRC = BUILD_INSTALLER_PATH.read_text(encoding="utf-8")
PUBSPEC_SRC = PUBSPEC_PATH.read_text(encoding="utf-8")
CHANGELOG_SRC = CHANGELOG_PATH.read_text(encoding="utf-8")


def _dart_files() -> list[pathlib.Path]:
    """كل ملفات الواجهة — تُقرأ مرة واحدة للاختبارات المسحية."""
    return sorted(LIB.rglob("*.dart"))


def _src(path: pathlib.Path) -> str:
    return path.read_text(encoding="utf-8")


class RootDirectionalityTest(unittest.TestCase):
    """الاتجاه يُفرض في الجذر مرة واحدة لا في كل شاشة."""

    def test_root_directionality_wraps_the_tree(self) -> None:
        """`MaterialApp.builder` يغلّف الشجرة بـ`Directionality`."""
        self.assertIn("Directionality(", MAIN_SRC)
        self.assertIn("textDirection: rtl ? TextDirection.rtl : TextDirection.ltr",
                      MAIN_SRC)

    def test_locale_comes_from_the_provider_not_a_constant(self) -> None:
        """اللغة من `ThemeProvider.locale` لا `const Locale('ar')` مثبّتة."""
        self.assertIn("locale: themeProvider.locale", MAIN_SRC)
        self.assertNotIn("locale: const Locale('ar')", MAIN_SRC)
        self.assertNotIn("locale: Locale('ar')", MAIN_SRC)

    def test_direction_is_derived_from_the_stored_language(self) -> None:
        """الاتجاه مشتقّ من `themeProvider.language` القابلة للتغيير."""
        self.assertIn("themeProvider.language", MAIN_SRC)

    def test_provider_holds_a_persisted_language(self) -> None:
        """`ThemeProvider` يملك مفتاح تخزين ولغةً افتراضية عربية."""
        self.assertIn("prefsLanguageKey", THEME_PROVIDER_SRC)
        self.assertIn("availableLanguages", THEME_PROVIDER_SRC)
        self.assertIn("Locale get locale", THEME_PROVIDER_SRC)
        self.assertIn("Future<void> setLanguage(", THEME_PROVIDER_SRC)

    def test_english_stays_declared_and_disabled_by_design(self) -> None:
        """الإنجليزية معلنة لكنها معطّلة: لا ملفات l10n بعد."""
        self.assertIn("Locale('en')", MAIN_SRC)
        self.assertIn("enabled: false", SETTINGS_SRC)


class DirectionalAlignmentTest(unittest.TestCase):
    """لا محاذاة فيزيائية في سطح عربي."""

    def test_app_table_uses_directional_alignment(self) -> None:
        """جدول التطبيق: `end/start` و`AlignmentDirectional` لا `left/right`."""
        self.assertNotIn("TextAlign.left", APP_TABLE_SRC)
        self.assertNotIn("TextAlign.right", APP_TABLE_SRC)
        self.assertNotIn("Alignment.centerLeft", APP_TABLE_SRC)
        self.assertNotIn("Alignment.centerRight", APP_TABLE_SRC)
        self.assertIn("AlignmentDirectional", APP_TABLE_SRC)

    def test_directional_insets_replace_physical_horizontal_insets(self) -> None:
        """لا `EdgeInsets.only(left:/right:)` في أي ملف واجهة إلا هوامش متساوية."""
        pattern = re.compile(r"EdgeInsets\.only\([^)]*\b(?:left|right)\s*:", re.S)
        offenders: list[str] = []
        for path in _dart_files():
            text = _src(path)
            for match in pattern.finditer(text):
                # هوامش متساوية يميناً ويساراً = توسيط بصري، لا أثر للاتجاه.
                if match.group(0).count("left") and match.group(0).count("right"):
                    continue
                line = text[: match.start()].count("\n") + 1
                offenders.append(f"{path.relative_to(LIB)}:{line}")
        self.assertEqual([], offenders, "هوامش فيزيائية أحادية الجانب")

    def test_directional_alignment_replaces_physical_alignment(self) -> None:
        """لا `Alignment.centerLeft/Right` في سطح غير مولّد PDF.

        `pw.Alignment.centerRight` مستثنى: محاذاة موجّهة بالاتجاه المعلن في
        المستند (`pw.TextDirection.rtl`)، وليست خاصية فيزيائية في الشجرة.
        """
        allowed = {
            "setup_wizard_screen.dart",  # خلية قيمة تُثبّت LTR
        }
        offenders: list[str] = []
        pattern = re.compile(r"(?<!pw\.)\bAlignment\.center(?:Left|Right)")
        for path in _dart_files():
            if path.name in allowed or path.name.startswith("pdf_"):
                continue
            text = _src(path)
            for match in pattern.finditer(text):
                line = text[: match.start()].count("\n") + 1
                offenders.append(f"{path.relative_to(LIB)}:{line}")
        self.assertEqual([], offenders, "محاذاة فيزيائية بدل اتجاهية")

    def test_text_align_left_is_gone_from_ui_surfaces(self) -> None:
        """`TextAlign.left/right` لا تبقى إلا في استثناء موثّق واحد."""
        allowed = {"setup_wizard_screen.dart"}
        offenders: list[str] = []
        pattern = re.compile(r"TextAlign\.(?:left|right)\b")
        for path in _dart_files():
            if path.name in allowed or path.name.startswith("pdf_"):
                continue
            text = _src(path)
            for match in pattern.finditer(text):
                line = text[: match.start()].count("\n") + 1
                offenders.append(f"{path.relative_to(LIB)}:{line}")
        self.assertEqual([], offenders, "محاذاة نصّية فيزيائية")

    def test_documented_exception_keeps_its_ltr_guard(self) -> None:
        """الاستثناء الوحيد مصحوبٌ بفرض `TextDirection.ltr` — ليس سهواً."""
        wizard = _src(
            LIB / "presentation" / "screens" / "auth" / "setup_wizard_screen.dart"
        )
        self.assertIn("textAlign: TextAlign.left", wizard)
        self.assertIn("textDirection: TextDirection.ltr", wizard)


class PrintGatewayTest(unittest.TestCase):
    """الطباعة تمرّ من بوابة واحدة."""

    def test_layout_pdf_lives_only_in_the_dispatcher(self) -> None:
        """`Printing.layoutPdf` لا يُستدعى إلا من `print_dispatch.dart`."""
        offenders: list[str] = []
        for path in _dart_files():
            if path.name == "print_dispatch.dart":
                continue
            text = _src(path)
            if "Printing.layoutPdf(" in text:
                offenders.append(str(path.relative_to(LIB)))
        self.assertEqual([], offenders)

    def test_direct_print_is_centralised(self) -> None:
        """`directPrintPdf` موجود في البوابة فقط."""
        offenders: list[str] = []
        for path in _dart_files():
            if path.name == "print_dispatch.dart":
                continue
            text = _src(path)
            if "Printing.directPrintPdf(" in text:
                offenders.append(str(path.relative_to(LIB)))
        self.assertEqual([], offenders)

    def test_printer_enumeration_is_limited_to_gateway_and_settings(self) -> None:
        """قراءة قائمة الطابعات في البوابة وشاشة الإعدادات فقط."""
        allowed = {"print_dispatch.dart", "settings_screen.dart"}
        offenders: list[str] = []
        for path in _dart_files():
            if path.name in allowed:
                continue
            text = _src(path)
            if "Printing.listPrinters(" in text or "Printing.pickPrinter(" in text:
                offenders.append(str(path.relative_to(LIB)))
        self.assertEqual([], offenders)

    def test_gateway_exposes_both_send_paths(self) -> None:
        """`send` (تفضيل محفوظ) و`sendTo` (اختيار صريح) كلتاهما معرفة."""
        self.assertIn("static Future<bool> send(", PRINT_DISPATCH_SRC)
        self.assertIn("static Future<bool> sendTo(", PRINT_DISPATCH_SRC)

    def test_settings_trial_print_goes_through_the_gateway(self) -> None:
        """المعاينة والطباعة التجريبية تستدعيان `PrintDispatch.send`."""
        self.assertIn("PrintDispatch.send(", SETTINGS_SRC)
        self.assertIn("PrintDispatch.sendTo(", SETTINGS_SRC)

    def test_pdf_pages_declare_rtl_direction(self) -> None:
        """كل مستند PDF معلن الاتجاه العربي (`pw.TextDirection.rtl`)."""
        for path in _dart_files():
            text = _src(path)
            multi = text.count("pw.MultiPage(")
            pages = len(re.findall(r"pw\.Page\(", text))
            if not (multi or pages):
                continue
            with self.subTest(file=path.name):
                self.assertGreater(
                    text.count("pw.TextDirection.rtl"),
                    0,
                    "مستند PDF بلا اتجاه عربي معلن",
                )


class ReleaseLineTest(unittest.TestCase):
    """رقم إصدار واحد لكل الواجهات."""

    def test_app_version_is_three_zero_zero(self) -> None:
        """ثابت الواجهة = 3.0.0."""
        self.assertIn("static const String current = '3.0.0';", APP_VERSION_SRC)

    def test_backend_version_matches(self) -> None:
        """خدمة التحديث = 3.0.0 (كانت 1.1.0)."""
        self.assertRegex(
            UPDATER_SRC,
            r'APP_VERSION:\s*str\s*=\s*\(os\.getenv\("YASEEN_APP_VERSION"\)\s*or\s*"3\.0\.0"\)',
        )

    def test_all_four_version_sources_agree(self) -> None:
        """الخادم والمثبّت وpubspec والواجهة على الرقم نفسه."""
        self.assertIn('"3.0.0"', SHARED_CONFIG_SRC)
        self.assertIn('"3.0.0"', BUILD_INSTALLER_SRC)
        self.assertIn("version: 3.0.0+1", PUBSPEC_SRC)
        self.assertIn("'3.0.0'", APP_VERSION_SRC)

    def test_hardcoded_version_strings_are_gone(self) -> None:
        """لا `1.0.0` ولا `v3.0.0` مكتوبة يدوياً في أربع شاشات."""
        for path in (SPLASH_PATH, LOGIN_PATH, USER_PICKER_PATH, SIDEBAR_PATH):
            text = _src(path)
            with self.subTest(file=path.name):
                self.assertNotIn("1.0.0", text)
                self.assertNotIn("'v3.0.0'", text)

    def test_screens_use_the_shared_label(self) -> None:
        """الشاشات الأربع تقرأ `AppVersion` بدل نصّ محلي."""
        for path in (SPLASH_PATH, LOGIN_PATH, USER_PICKER_PATH):
            with self.subTest(file=path.name):
                self.assertIn("AppVersion.label", _src(path))
        self.assertIn("AppVersion.short", _src(SIDEBAR_PATH))

    def test_changelog_records_the_five_phases(self) -> None:
        """CHANGELOG يذكر الدفعات الأربع السابقة وهذه الدفعة."""
        for sha in ("dcedd60", "f0bb81a", "9547e3d", "5ba1f8a"):
            with self.subTest(sha=sha):
                self.assertIn(sha, CHANGELOG_SRC)
        self.assertIn("P5", CHANGELOG_SRC)
        self.assertIn("3.0.0", CHANGELOG_SRC)


if __name__ == "__main__":
    unittest.main()
