# core/i18n/translator.py - نسخة Python خالصة (بدون Qt)

"""
نظام الترجمة المتكامل - YAseen ERP
الإصدار: 3.0.0 - مستقّل عن Qt

ملاحظة معمارية:
    أُزيلت كل تبعيات Qt (PySide6/PyQt6) من نظام الترجمة لأن الخادم
    (FastAPI) لا يحتاج واجهة رسومية، ولأن Flutter هو الواجهة الرسمية
    للمشروع. الكود القديم كان يفشل عند الاستيراد بـ
    ModuleNotFoundError: No module named 'PySide6'.
    استُبدلت الإشارات (Signals) بنمط المراقب (Observer) العادي.
"""

import json
import logging
from pathlib import Path
from typing import Dict, Optional, List, Callable, Any
from dataclasses import dataclass

# إعداد تسجيل الأخطاء
logger = logging.getLogger(__name__)

# ثابت يمثل النص الذي سيظهر بدلاً من المفتاح المفقود
MISSING_TRANSLATION_MARKER = "🔴 MISSING: {key} 🔴"


@dataclass
class LanguageInfo:
    """معلومات اللغة"""
    code: str
    name: str
    native_name: str
    flag: str
    direction: str = "ltr"

    def __str__(self) -> str:
        return f"{self.flag} {self.native_name}"


# اللغات المدعومة
SUPPORTED_LANGUAGES: Dict[str, LanguageInfo] = {
    "ar": LanguageInfo("ar", "Arabic", "العربية", "🇸🇦", "rtl"),
    "en": LanguageInfo("en", "English", "English", "🇺🇸", "ltr"),
    "fr": LanguageInfo("fr", "French", "Français", "🇫🇷", "ltr"),
}


class TranslationManager:
    """
    مدير الترجمة المركزي.

    يستخدم نمط المراقب بدلاً من Qt Signals:
        - add_listener/remove_listener للاستماع لتغيّر اللغة.
        - سجلات المفاتيح المفقودة لأغراض التطوير.
    """

    _instance: Optional["TranslationManager"] = None

    def __new__(cls):
        if cls._instance is None:
            cls._instance = super().__new__(cls)
            cls._instance._initialized = False
        return cls._instance

    def __init__(self):
        if getattr(self, "_initialized", False):
            return
        self._initialized = True

        self._current_language: str = "ar"
        self._translations: Dict[str, Dict[str, str]] = {}
        self._listeners: List[Callable[[str], None]] = []
        self._tr_cache: Dict[str, str] = {}

        # إعدادات التطوير
        self._enable_missing_key_logging: bool = False
        self._missing_keys_log: Dict[str, List[str]] = {}

        # تحميل ملفات الترجمة ثم اللغة المحفوظة
        self._load_all_translations()
        self._load_saved_language()

        logger.info(
            "TranslationManager initialized with language: %s",
            self._current_language,
        )

    # ========================================================================
    # تحميل الترجمات
    # ========================================================================

    def _get_locale_path(self) -> Path:
        """الحصول على مسار ملفات الترجمة"""
        return Path(__file__).parent / "locale"

    def _load_all_translations(self) -> None:
        """تحميل جميع ملفات الترجمة"""
        locale_path = self._get_locale_path()

        for lang_code in SUPPORTED_LANGUAGES:
            lang_file = locale_path / f"{lang_code}.json"

            loaded: Optional[Dict[str, str]] = None

            # الملف الفارغ يُعامل كملف غير موجود (بعض اللغات قيد الترجمة)
            if lang_file.exists() and lang_file.stat().st_size > 0:
                try:
                    with open(lang_file, "r", encoding="utf-8") as f:
                        loaded = self._flatten_dict(json.load(f))
                except Exception as e:  # noqa: BLE001 - تحميل ملفات خارجية
                    logger.error("Failed to load %s.json: %s", lang_code, e)

            if loaded is None:
                # لا يوجد ملف صالح: نستخدم الترجمات الافتراضية المضمنة
                loaded = self._get_default_translations(lang_code)

            self._translations[lang_code] = loaded

        self._tr_cache.clear()

    def _flatten_dict(
        self, d: Dict[str, Any], parent_key: str = ""
    ) -> Dict[str, str]:
        """تحويل قاموس متداخل إلى قاموس مسطح"""
        items: List[tuple] = []
        for k, v in d.items():
            new_key = f"{parent_key}.{k}" if parent_key else k
            if isinstance(v, dict):
                items.extend(self._flatten_dict(v, new_key).items())
            else:
                items.append((new_key, v))
        return dict(items)

    def _get_default_translations(self, lang_code: str) -> Dict[str, str]:
        """الحصول على الترجمات الافتراضية (fallback)"""
        if lang_code == "ar":
            return self._get_default_arabic()
        return self._get_default_english()

    def _get_default_arabic(self) -> Dict[str, str]:
        """الترجمات العربية الافتراضية"""
        return {
            "common.save": "حفظ",
            "common.cancel": "إلغاء",
            "common.delete": "حذف",
            "common.edit": "تعديل",
            "common.view": "عرض",
            "common.add": "إضافة",
            "common.search": "بحث",
            "common.loading": "جاري التحميل...",
            "common.error": "خطأ",
            "common.success": "نجاح",
            "common.ready": "جاهز",
            "common.processing": "جاري المعالجة...",
            "common.unknown": "غير معروف",
            "navigation.dashboard": "لوحة التحكم",
            "navigation.invoices": "الفواتير",
            "navigation.products": "المنتجات",
            "navigation.customers": "العملاء",
            "navigation.suppliers": "الموردين",
            "navigation.settings": "الإعدادات",
            "payments.receive": "قبض",
            "payments.pay": "دفع",
            "payments.transfer": "تحويل",
            "payment.cash": "نقدي",
            "payment.check": "شيك",
            "payment.transfer": "تحويل بنكي",
            "payment.credit": "آجل",
            "payment.card": "بطاقة",
        }

    def _get_default_english(self) -> Dict[str, str]:
        """الترجمات الإنجليزية الافتراضية"""
        return {
            "common.save": "Save",
            "common.cancel": "Cancel",
            "common.delete": "Delete",
            "common.edit": "Edit",
            "common.view": "View",
            "common.add": "Add",
            "common.search": "Search",
            "common.loading": "Loading...",
            "common.error": "Error",
            "common.success": "Success",
            "common.ready": "Ready",
            "common.processing": "Processing...",
            "common.unknown": "Unknown",
            "navigation.dashboard": "Dashboard",
            "navigation.invoices": "Invoices",
            "navigation.products": "Products",
            "navigation.customers": "Customers",
            "navigation.suppliers": "Suppliers",
            "navigation.settings": "Settings",
            "payments.receive": "Receive",
            "payments.pay": "Pay",
            "payments.transfer": "Transfer",
            "payment.cash": "Cash",
            "payment.check": "Check",
            "payment.transfer": "Bank Transfer",
            "payment.credit": "Credit",
            "payment.card": "Card",
        }

    def _load_saved_language(self) -> None:
        """تحميل اللغة المحفوظة من الإعدادات (إن وُجدت قاعدة بيانات)"""
        try:
            from core.infrastructure.db.postgres.settings_repository import (
                SettingsRepository,
            )

            repo = SettingsRepository()
            saved_lang = repo.get("app_language", "ar")
            if saved_lang in SUPPORTED_LANGUAGES:
                self._current_language = saved_lang
        except Exception as e:  # noqa: BLE001 - الإعدادات قد لا تكون متاحة
            logger.debug("Could not load saved language: %s", e)

    def _save_language(self, lang_code: str) -> None:
        """حفظ اللغة المختارة"""
        try:
            from core.infrastructure.db.postgres.settings_repository import (
                SettingsRepository,
            )

            repo = SettingsRepository()
            repo.set("app_language", lang_code)
        except Exception as e:  # noqa: BLE001 - الإعدادات قد لا تكون متاحة
            logger.debug("Could not save language: %s", e)

    # ========================================================================
    # الترجمة
    # ========================================================================

    def tr(self, key: str, **kwargs) -> str:
        """ترجمة مفتاح إلى النص الحالي"""
        cache_key = f"{self._current_language}:{key}"

        if cache_key in self._tr_cache:
            text = self._tr_cache[cache_key]
        else:
            lang_dict = self._translations.get(self._current_language, {})

            if key in lang_dict:
                text = lang_dict[key]
            elif key in self._translations.get("en", {}):
                text = self._translations["en"][key]
                self._log_missing_key(key)
            elif key in self._translations.get("ar", {}):
                text = self._translations["ar"][key]
                self._log_missing_key(key)
            else:
                text = MISSING_TRANSLATION_MARKER.format(key=key)
                self._log_missing_key(key)

            self._tr_cache[cache_key] = text

        if kwargs:
            try:
                text = text.format(**kwargs)
            except (KeyError, IndexError):
                pass

        return text

    def _log_missing_key(self, key: str) -> None:
        """تسجيل المفتاح المفقود"""
        if not self._enable_missing_key_logging:
            return

        bucket = self._missing_keys_log.setdefault(self._current_language, [])
        if key not in bucket:
            bucket.append(key)
            logger.warning(
                "Missing translation key: '%s' for language '%s'",
                key,
                self._current_language,
            )

    def get_missing_keys_report(self) -> Dict[str, List[str]]:
        return {k: list(v) for k, v in self._missing_keys_log.items()}

    def enable_missing_key_logging(self, enabled: bool = True) -> None:
        self._enable_missing_key_logging = enabled
        if not enabled:
            self._missing_keys_log.clear()

    # ========================================================================
    # إدارة اللغة
    # ========================================================================

    def get_language(self) -> str:
        return self._current_language

    def get_language_info(self) -> LanguageInfo:
        return SUPPORTED_LANGUAGES.get(
            self._current_language, SUPPORTED_LANGUAGES["ar"]
        )

    def get_all_languages(self) -> List[LanguageInfo]:
        return list(SUPPORTED_LANGUAGES.values())

    def is_rtl(self) -> bool:
        """هل اللغة الحالية تُكتب من اليمين إلى اليسار؟"""
        return self.get_language_info().direction == "rtl"

    def set_language(self, lang_code: str, apply_to_ui: bool = True) -> bool:
        """
        تغيير اللغة الحالية.

        معامل apply_to_ui محفوظ للتوافق الخلفي فقط: الواجهة الرسمية
        هي Flutter وتدير اتجاهها بنفسها، فلا يوجد عنصر Qt لتحديثه.
        """
        if lang_code not in SUPPORTED_LANGUAGES:
            logger.warning("Language %s not supported", lang_code)
            return False

        if self._current_language == lang_code:
            return True

        old_lang = self._current_language
        self._current_language = lang_code

        self._tr_cache.clear()
        self._save_language(lang_code)

        logger.info("Language changed: %s -> %s", old_lang, lang_code)

        for listener in list(self._listeners):
            try:
                listener(lang_code)
            except Exception as e:  # noqa: BLE001 - لا نُسقط المستمعين
                logger.error("Error in language listener: %s", e)

        return True

    def add_listener(self, callback: Callable[[str], None]) -> None:
        if callback not in self._listeners:
            self._listeners.append(callback)

    def remove_listener(self, callback: Callable[[str], None]) -> None:
        if callback in self._listeners:
            self._listeners.remove(callback)

    def reload_translations(self) -> None:
        self._load_all_translations()

    def clear_cache(self) -> None:
        self._tr_cache.clear()

    @staticmethod
    def instance() -> "TranslationManager":
        return TranslationManager()


# دالة مساعدة للوصول السريع
_translator: Optional[TranslationManager] = None


def tr(key: str, **kwargs) -> str:
    """دالة مساعدة للترجمة السريعة"""
    global _translator
    if _translator is None:
        _translator = TranslationManager.instance()
    return _translator.tr(key, **kwargs)


def get_translator() -> TranslationManager:
    """الحصول على مدير الترجمة"""
    global _translator
    if _translator is None:
        _translator = TranslationManager.instance()
    return _translator
