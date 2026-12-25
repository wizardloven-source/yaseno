# core/i18n/utils.py

"""
Utilities for Internationalization (i18n) System
دوال مساعدة لنظام الترجمة والتعريب
الإصدار: 3.0.0 - مستقل عن Qt

ملاحظة معمارية:
    أُزيلت كل تبعيات Qt (PySide6/PyQt6) من هذه الوحدة. الخادم (FastAPI)
    لا يحتاج واجهة رسومية، والواجهة الرسمية للمشروع هي Flutter التي
    تدير اتجاهها (RTL/LTR) بنفسها. الدوال الرسومية القديمة
    (retranslate_children / update_layout_direction / get_locale_for_language)
    حُذفت لأنها كانت تعمل على عناصر Qt فقط ولم يكن يستدعيها سوى كود Qt مهجور.
"""

import json
import logging
from pathlib import Path
from typing import Dict, List, Optional, Any, Tuple
from datetime import datetime, date as date_cls, time as time_cls
from enum import Enum

logger = logging.getLogger(__name__)


# =============================================================================
# دوال تحويل التاريخ والوقت
# =============================================================================

class DateFormat(Enum):
    """تنسيقات التاريخ المدعومة"""
    YYYY_MM_DD = "yyyy-MM-dd"
    DD_MM_YYYY = "dd/MM/yyyy"
    MM_DD_YYYY = "MM/dd/yyyy"
    YYYY_MM_DD_AR = "yyyy/MM/dd"
    DD_MM_YYYY_AR = "dd/MM/yyyy"


def _to_datetime(value: Any) -> Optional[datetime]:
    """
    تحويل مدخلات مختلفة إلى datetime قياسي.

    يدعم: datetime, date, str بصيغ ISO الشائعة.
    """
    if value is None:
        return None

    if isinstance(value, datetime):
        return value

    if isinstance(value, date_cls):
        return datetime(value.year, value.month, value.day)

    if isinstance(value, str):
        raw = value.strip()
        if not raw:
            return None
        # محاولة ISO أولاً، ثم الصيغ الشائعة
        for fmt in (
            None,  # ISO
            "%Y-%m-%d %H:%M:%S",
            "%Y-%m-%d",
            "%d/%m/%Y",
            "%Y/%m/%d",
            "%d/%m/%Y %H:%M:%S",
        ):
            try:
                if fmt is None:
                    return datetime.fromisoformat(raw)
                return datetime.strptime(raw, fmt)
            except ValueError:
                continue
        logger.warning("Failed to parse datetime string '%s'", value)
        return None

    # كائن غير معروف: نحاول strftime إن وُجد
    if hasattr(value, "year") and hasattr(value, "month") and hasattr(value, "day"):
        return datetime(value.year, value.month, value.day)

    return None


def format_date(
    date: Any, lang_code: str = "ar", format_type: str = "default"
) -> str:
    """
    تنسيق التاريخ حسب اللغة.

    Args:
        date: التاريخ (datetime أو date أو نص)
        lang_code: رمز اللغة (ar, en, fr)
        format_type: نوع التنسيق (default, short, long, full)

    Returns:
        التاريخ المنسق كنص، أو نص فارغ عند تعذر التحويل
    """
    if date is None:
        return ""

    dt = _to_datetime(date)
    if dt is None:
        return str(date)

    if lang_code == "ar":
        if format_type == "short":
            formatted = dt.strftime("%d/%m/%Y")
        elif format_type in ("long", "full"):
            formatted = dt.strftime("%d %B %Y")
        else:
            formatted = dt.strftime("%Y-%m-%d")
        return convert_to_arabic_numbers(formatted)

    if lang_code == "fr":
        if format_type == "short":
            return dt.strftime("%d/%m/%Y")
        if format_type == "long":
            return dt.strftime("%d %B %Y")
        return dt.strftime("%d/%m/%Y")

    # الإنجليزية
    if format_type == "short":
        return dt.strftime("%m/%d/%Y")
    if format_type == "long":
        return dt.strftime("%B %d, %Y")
    return dt.strftime("%Y-%m-%d")


def format_datetime(
    dt: Any, lang_code: str = "ar", include_time: bool = True
) -> str:
    """
    تنسيق التاريخ والوقت حسب اللغة.

    Args:
        dt: التاريخ والوقت (datetime أو نص)
        lang_code: رمز اللغة
        include_time: هل نعرض الوقت؟

    Returns:
        التاريخ والوقت المنسق
    """
    if dt is None:
        return ""

    parsed = _to_datetime(dt)
    if parsed is None:
        return str(dt)

    if lang_code == "ar":
        date_str = convert_to_arabic_numbers(parsed.strftime("%d/%m/%Y"))
        if include_time:
            time_str = convert_to_arabic_numbers(parsed.strftime("%H:%M:%S"))
            return f"{date_str} {time_str}"
        return date_str

    if lang_code == "fr":
        date_str = parsed.strftime("%d/%m/%Y")
        return f"{date_str} {parsed.strftime('%H:%M:%S')}" if include_time else date_str

    date_str = parsed.strftime("%m/%d/%Y")
    return f"{date_str} {parsed.strftime('%I:%M:%S %p')}" if include_time else date_str


def format_time(time: Any, lang_code: str = "ar") -> str:
    """
    تنسيق الوقت حسب اللغة.

    Args:
        time: الوقت (time أو datetime أو نص)
        lang_code: رمز اللغة

    Returns:
        الوقت المنسق
    """
    if time is None:
        return ""

    parsed: Optional[time_cls] = None

    if isinstance(time, time_cls):
        parsed = time
    elif isinstance(time, datetime):
        parsed = time.time()
    elif isinstance(time, str):
        raw = time.strip()
        for fmt in ("%H:%M:%S", "%H:%M", "%I:%M:%S %p"):
            try:
                parsed = datetime.strptime(raw, fmt).time()
                break
            except ValueError:
                continue
        if parsed is None:
            logger.warning("Failed to parse time string '%s'", time)
            return time
    else:
        return str(time)

    formatted = parsed.strftime("%H:%M:%S")
    if lang_code == "ar":
        return convert_to_arabic_numbers(formatted)
    return formatted


# =============================================================================
# دوال تحويل الأرقام
# =============================================================================

_ARABIC_INDIC_DIGITS = "٠١٢٣٤٥٦٧٨٩"


def convert_to_arabic_numbers(text: str) -> str:
    """
    تحويل الأرقام الإنجليزية إلى أرقام عربية (هندية).

    Args:
        text: النص المراد تحويله

    Returns:
        النص مع أرقام عربية
    """
    if not text:
        return text
    return text.translate(str.maketrans("0123456789", _ARABIC_INDIC_DIGITS))


def convert_to_english_numbers(text: str) -> str:
    """
    تحويل الأرقام العربية إلى أرقام إنجليزية.

    Args:
        text: النص المراد تحويله

    Returns:
        النص مع أرقام إنجليزية
    """
    if not text:
        return text
    return text.translate(str.maketrans(_ARABIC_INDIC_DIGITS, "0123456789"))


def format_number(number: Any, lang_code: str = "ar", decimals: int = 2) -> str:
    """
    تنسيق الأرقام حسب اللغة.

    Args:
        number: الرقم المراد تنسيقه
        lang_code: رمز اللغة
        decimals: عدد الخانات العشرية

    Returns:
        الرقم المنسق كنص
    """
    if number is None:
        return ""

    try:
        num = float(number)
    except (ValueError, TypeError):
        return str(number)

    if lang_code == "ar":
        # فاصل الآلاف عربي (٬) ثم تحويل الأرقام
        formatted = f"{num:,.{decimals}f}"
        formatted = formatted.replace(",", "٬")
        return convert_to_arabic_numbers(formatted)

    if lang_code == "fr":
        # الفرنسية: فاصل الآلاف مسافة، فاصل عشري فاصلة
        formatted = f"{num:,.{decimals}f}".replace(",", " ")
        return formatted.replace(".", ",")

    # الإنجليزية: فاصلة للآلاف ونقطة عشرية
    return f"{num:,.{decimals}f}"


def format_currency(
    amount: float, currency: str = "USD", lang_code: str = "ar"
) -> str:
    """
    تنسيق المبالغ المالية حسب اللغة والعملة.

    Args:
        amount: المبلغ
        currency: رمز العملة (USD, EUR, LBP, GBP)
        lang_code: رمز اللغة

    Returns:
        المبلغ المنسق مع العملة
    """
    currency_symbols = {
        "USD": "$",
        "EUR": "€",
        "LBP": "ل.ل",
        "GBP": "£",
    }

    symbol = currency_symbols.get(currency, currency)
    formatted_amount = format_number(amount, lang_code, decimals=2)

    if lang_code == "ar":
        # العربية: العملة بعد المبلغ
        return f"{formatted_amount} {symbol}"
    # الإنجليزية/الفرنسية: العملة قبل المبلغ
    return f"{symbol} {formatted_amount}"


# =============================================================================
# دوال تحويل النصوص
# =============================================================================

def pluralize(word: str, count: int, lang_code: str = "ar") -> str:
    """
    صيغة الجمع حسب اللغة.

    Args:
        word: الكلمة المفردة
        count: العدد
        lang_code: رمز اللغة

    Returns:
        الكلمة بصيغة مناسبة للعدد
    """
    if lang_code == "ar":
        if count == 1:
            return word
        if count == 2:
            return word + "ان"
        return word + "ات"

    if count == 1:
        return word
    if word.endswith("y"):
        return word[:-1] + "ies"
    if word.endswith(("s", "x", "ch", "sh")):
        return word + "es"
    return word + "s"


def capitalize(text: str, lang_code: str = "ar") -> str:
    """
    تحويل أول حرف إلى كبير حسب اللغة.

    Args:
        text: النص المراد تحويله
        lang_code: رمز اللغة

    Returns:
        النص مع أول حرف كبير
    """
    if not text:
        return text

    if lang_code == "ar":
        # العربية: لا يوجد مفهوم للأحرف الكبيرة
        return text

    return text[0].upper() + text[1:]


def truncate(text: str, max_length: int = 50, suffix: str = "...") -> str:
    """
    قص النص إذا تجاوز طولاً معيناً.

    Args:
        text: النص المراد قصه
        max_length: الحد الأقصى للطول
        suffix: النص المضاف في النهاية

    Returns:
        النص المقصوص
    """
    if not text or len(text) <= max_length:
        return text

    return text[: max_length - len(suffix)] + suffix


# =============================================================================
# دوال مساعدة للحصول على إعدادات اللغة
# =============================================================================

def get_rtl_languages() -> List[str]:
    """الحصول على قائمة اللغات التي تكتب من اليمين إلى اليسار"""
    return ["ar", "fa", "he", "ur"]


def is_rtl_language(lang_code: str) -> bool:
    """التحقق مما إذا كانت اللغة تكتب من اليمين إلى اليسار"""
    return lang_code in get_rtl_languages()


# =============================================================================
# دوال تحميل ودمج ملفات الترجمة
# =============================================================================

def load_translation_file(file_path: Path) -> Dict[str, Any]:
    """
    تحميل ملف ترجمة JSON.

    Args:
        file_path: مسار ملف JSON

    Returns:
        قاموس الترجمة
    """
    if not file_path.exists():
        return {}

    try:
        with open(file_path, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception as e:  # noqa: BLE001 - ملفات خارجية
        logger.error("Error loading %s: %s", file_path, e)
        return {}


def merge_translations(base: Dict, override: Dict) -> Dict:
    """
    دمج ترجمتين (الترجمة الأساسية + ترجمة مخصصة).

    Args:
        base: القاموس الأساسي
        override: القاموس المعدل

    Returns:
        القاموس المدمج
    """
    result = base.copy()

    for key, value in override.items():
        if isinstance(value, dict) and isinstance(result.get(key), dict):
            result[key] = merge_translations(result[key], value)
        else:
            result[key] = value

    return result


def flatten_translations(
    translations: Dict, parent_key: str = ""
) -> Dict[str, str]:
    """
    تحويل قاموس ترجمة متداخل إلى قاموس مسطح.

    Args:
        translations: القاموس المتداخل
        parent_key: المفتاح الأب الحالي

    Returns:
        قاموس مسطح بالمفاتيح المسقطة
    """
    items: List[tuple] = []

    for key, value in translations.items():
        new_key = f"{parent_key}.{key}" if parent_key else key

        if isinstance(value, dict):
            items.extend(flatten_translations(value, new_key).items())
        else:
            items.append((new_key, value))

    return dict(items)


def unflatten_translations(flat_dict: Dict[str, str]) -> Dict[str, Any]:
    """
    تحويل قاموس ترجمة مسطح إلى قاموس متداخل.

    Args:
        flat_dict: القاموس المسطح (مفاتيح مثل "common.save")

    Returns:
        القاموس المتداخل
    """
    result: Dict[str, Any] = {}

    for key, value in flat_dict.items():
        parts = key.split(".")
        current = result

        for i, part in enumerate(parts):
            if i == len(parts) - 1:
                current[part] = value
            else:
                current = current.setdefault(part, {})

    return result


# =============================================================================
# دوال التحقق من صحة ملفات الترجمة
# =============================================================================

def validate_translation_keys(
    base_keys: set, target_keys: set, lang_name: str
) -> List[str]:
    """
    التحقق من صحة مفاتيح الترجمة.

    Args:
        base_keys: المفاتيح الأساسية (العربية عادة)
        target_keys: المفاتيح المستهدفة
        lang_name: اسم اللغة للتقارير

    Returns:
        قائمة بالمفاتيح المفقودة
    """
    missing = base_keys - target_keys
    extra = target_keys - base_keys

    errors: List[str] = []

    if missing:
        errors.append(
            f"[{lang_name}] Missing keys ({len(missing)}): {list(missing)[:10]}..."
        )

    if extra:
        errors.append(
            f"[{lang_name}] Extra keys ({len(extra)}): {list(extra)[:10]}..."
        )

    return errors


def validate_translation_file(
    file_path: Path, reference_keys: set
) -> Tuple[bool, List[str]]:
    """
    التحقق من صحة ملف ترجمة مقابل مفاتيح مرجعية.

    Args:
        file_path: مسار ملف الترجمة
        reference_keys: المفاتيح المرجعية

    Returns:
        (صحة, قائمة الأخطاء)
    """
    translations = load_translation_file(file_path)
    flat = flatten_translations(translations)

    current_keys = set(flat.keys())
    errors = validate_translation_keys(reference_keys, current_keys, file_path.stem)

    return len(errors) == 0, errors


# =============================================================================
# دوال مساعدة لتوليد معرفات الترجمة
# =============================================================================

def generate_key_id(*parts: str) -> str:
    """
    توليد معرف ترجمة من أجزاء.

    Args:
        *parts: أجزاء المفتاح

    Returns:
        المفتاح الكامل (مثل "invoices.new_invoice")
    """
    return ".".join(parts)


def extract_key_parts(key: str) -> List[str]:
    """
    استخراج أجزاء المفتاح.

    Args:
        key: المفتاح الكامل

    Returns:
        قائمة الأجزاء
    """
    return key.split(".")


def get_key_category(key: str) -> str:
    """
    الحصول على فئة المفتاح (الجزء الأول).

    Args:
        key: المفتاح الكامل

    Returns:
        الفئة (مثل "invoices")
    """
    parts = extract_key_parts(key)
    return parts[0] if parts else ""


# =============================================================================
# دوال مساعدة للتطوير
# =============================================================================

def generate_translation_report(translations_dir: Path) -> Dict[str, Any]:
    """
    إنشاء تقرير عن حالة الترجمة.

    Args:
        translations_dir: المسار الذي يحتوي على ملفات JSON

    Returns:
        قاموس يحتوي على التقرير
    """
    report: Dict[str, Any] = {
        "total_languages": 0,
        "languages": {},
        "missing_keys": {},
        "completion_percentage": {},
    }

    if not translations_dir.exists():
        return report

    files: Dict[str, Dict] = {}
    for file_path in translations_dir.glob("*.json"):
        files[file_path.stem] = load_translation_file(file_path)

    if not files:
        return report

    # استخدام العربية كمرجع
    reference_flat = flatten_translations(files.get("ar", {}))
    reference_keys = set(reference_flat.keys())

    report["total_languages"] = len(files)

    for lang_code, data in files.items():
        flat = flatten_translations(data)
        current_keys = set(flat.keys())

        missing = reference_keys - current_keys
        extra = current_keys - reference_keys

        completion = (
            len(current_keys & reference_keys) / len(reference_keys) * 100
            if reference_keys
            else 0
        )

        report["languages"][lang_code] = {
            "total_keys": len(flat),
            "completion": round(completion, 2),
            "missing_count": len(missing),
            "extra_count": len(extra),
        }

        if missing:
            report["missing_keys"][lang_code] = list(missing)[:20]

        report["completion_percentage"][lang_code] = round(completion, 2)

    return report


def print_translation_report(translations_dir: Path) -> None:
    """طباعة تقرير الترجمة في وحدة التحكم"""
    report = generate_translation_report(translations_dir)

    print("\n" + "=" * 60)
    print("📊 TRANSLATION STATUS REPORT")
    print("=" * 60)

    print(f"\n📁 Directory: {translations_dir}")
    print(f"🌐 Languages: {report['total_languages']}")

    print("\n📈 Completion percentages:")
    for lang, percentage in report.get("completion_percentage", {}).items():
        filled = int(percentage / 5)
        bar = "█" * filled + "░" * (20 - filled)
        print(f"   {lang}: {bar} {percentage}%")

    if report.get("missing_keys"):
        print("\n⚠️ Missing keys:")
        for lang, missing in report["missing_keys"].items():
            if missing:
                print(f"   {lang}: {len(missing)} keys missing")
                for key in missing[:5]:
                    print(f"      - {key}")
                if len(missing) > 5:
                    print(f"      ... and {len(missing) - 5} more")

    print("\n" + "=" * 60)


def get_translation_stats(translations_dir: Path) -> Dict[str, int]:
    """
    الحصول على إحصائيات الترجمة.

    Args:
        translations_dir: مسار مجلد الترجمة

    Returns:
        قاموس بالإحصائيات
    """
    stats: Dict[str, Any] = {
        "total_keys": 0,
        "total_translations": 0,
        "languages": {},
        "largest_file": "",
        "largest_size": 0,
    }

    for file_path in translations_dir.glob("*.json"):
        data = load_translation_file(file_path)
        flat = flatten_translations(data)
        size = len(json.dumps(data, ensure_ascii=False))

        stats["languages"][file_path.stem] = {"keys": len(flat), "size": size}

        if size > stats["largest_size"]:
            stats["largest_size"] = size
            stats["largest_file"] = file_path.stem

    if stats["languages"]:
        stats["total_keys"] = max(v["keys"] for v in stats["languages"].values())
        stats["total_translations"] = sum(
            v["keys"] for v in stats["languages"].values()
        )

    return stats


# =============================================================================
# مثال الاستخدام
# =============================================================================

if __name__ == "__main__":
    print("Testing i18n utilities...")

    print("\nFormat number (1234567.89):")
    print(f"  English: {format_number(1234567.89, 'en')}")
    print(f"  Arabic: {format_number(1234567.89, 'ar')}")
    print(f"  French: {format_number(1234567.89, 'fr')}")

    print("\nFormat currency (1234.56 USD):")
    print(f"  English: {format_currency(1234.56, 'USD', 'en')}")
    print(f"  Arabic: {format_currency(1234.56, 'USD', 'ar')}")

    today = datetime.now()
    print(f"\nFormat date ({today:%Y-%m-%d}):")
    print(f"  English: {format_date(today, 'en')}")
    print(f"  Arabic: {format_date(today, 'ar')}")

    print("\nPluralize:")
    print(f"  {pluralize('product', 1, 'en')}")
    print(f"  {pluralize('product', 5, 'en')}")

    print("\n✅ All tests completed!")
