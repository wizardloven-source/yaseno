# core/themes/__init__.py
"""
Themes System - نظام الثيمات الموحد للتطبيق

ملاحظة معمارية:
    حُذف theme_manager.py لأنه كان يعتمد على PyQt6 (واجهة مهجورة).
    الواجهة الرسمية للمشروع هي Flutter، وثيماتها تُدار في
    frontend/lib/theme/app_theme.dart. هذا المجلد يحتفظ فقط
    بتعريفات الألوان والمسافات القابلة لإعادة الاستخدام في الخادم
    (مثل توليد تقارير PDF/Excel).
"""

from .base_theme import BaseTheme
from .light_theme import LightTheme
from .dark_theme import DarkTheme
from .theme_constants import Colors, Spacing, Typography, BorderRadius

# نحاول استيراد ModernTheme إذا كان موجودًا
try:
    from .modern_theme import ModernTheme
except ImportError:  # noqa: BLE001 - وحدة اختيارية
    ModernTheme = None  # type: ignore[assignment]

__all__ = [
    "BaseTheme",
    "LightTheme",
    "DarkTheme",
    "Colors",
    "Spacing",
    "Typography",
    "BorderRadius",
]

if ModernTheme:
    __all__.append("ModernTheme")
