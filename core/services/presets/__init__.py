# core/services/presets/__init__.py
"""
YAseen ERP — حزمة قوالب النشاط (Client Setup Presets)
=====================================================

قوالب جاهزة تُختصر بها تهيئة عميل جديد: تسميات الكيانات، الوحدات
المخفية، والحقول المخصّصة المقترحة — لنشاط تجاري، خدمي، طبي/بيطري،
أو زراعي.

المبدأ الحاكم
-------------
**معاينة فقط.** القوالب هنا بيانات صرفة (``PRESETS``) ودوالّ بناء مسودة
(``build_draft``). لا يوجد في هذه الحزمة أي كتابة في قاعدة البيانات،
ولا حذف بيانات، ولا لمس لأي إعداد حسّاس. التطبيق الفعلي يتمّ في الواجهة
على **مسودة الذاكرة**، ولا يُحفظ إلا بالزرّ الواحد «حفظ كافة الإعدادات»
(``PUT /api/settings``). وبذلك يبقى مسار الحفظ واحداً ومرئياً للمستخدم.

الاستخدام من الواجهة الأمامية
-----------------------------
    GET  /api/ai/presets                 → قائمة القوالب الأربعة
    POST /api/ai/presets/{key}/draft     → مسودة معاينة مقابل الإعدادات الحالية
"""

from __future__ import annotations

from core.services.presets.definitions import (  # noqa: F401
    MAX_SUGGESTED_FIELDS,
    PRESET_CLINIC,
    PRESET_COMMERCIAL,
    PRESET_FARM,
    PRESET_ORDER,
    PRESET_SERVICE,
    PRESETS,
    PROTECTED_KEY_PREFIXES,
    PROTECTED_SETTING_KEYS,
    ActivityPreset,
    CustomFieldSpec,
    PresetChange,
    PresetDraft,
    build_draft,
    custom_fields_by_target,
    get_preset,
    is_protected_key,
    list_presets,
    summarize_disabled,
)

__all__ = [
    "MAX_SUGGESTED_FIELDS",
    "PRESET_CLINIC",
    "PRESET_COMMERCIAL",
    "PRESET_FARM",
    "PRESET_ORDER",
    "PRESET_SERVICE",
    "PRESETS",
    "PROTECTED_KEY_PREFIXES",
    "PROTECTED_SETTING_KEYS",
    "ActivityPreset",
    "CustomFieldSpec",
    "PresetChange",
    "PresetDraft",
    "build_draft",
    "custom_fields_by_target",
    "get_preset",
    "is_protected_key",
    "list_presets",
    "summarize_disabled",
]
