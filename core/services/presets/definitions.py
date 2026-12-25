# core/services/presets/definitions.py
"""
YAseen ERP — قوالب النشاط الجاهزة (Client Setup Presets)
=========================================================

الهدف
-----
عند تركيب النظام لعميل جديد، تضيع ساعات في تسمية الحقول وتعطيل الشاشات
غير الملائمة لنشاطه (مخزون لمكتب استشارات، عنابر لمتجر جملة…). هذا الملف
يوفّر **قوالب نشاط جاهزة** تُطبّق كمسودة قابلة للمعاينة.

القاعدة الحاكمة (غير قابلة للتفاوض)
-----------------------------------
1. القالب **لا يكتب شيئاً في قاعدة البيانات** أبداً. لا يوجد أي ``INSERT``
   أو ``UPDATE`` أو ``repo.set()`` في هذا الملف. كل ما ينتجه هو
   :class:`PresetDraft` — وصف مقترح يُعرض على المستخدم.
2. القالب **لا يمسّ البيانات القائمة**: لا حذف فواتير، لا حذف أصناف،
   لا تعديل أرصدة، لا لمس ``data/`` ولا ``backups/``.
3. القالب **لا يمسّ الإعدادات الحسّاسة**: الضرائب، العملة الأساسية،
   بيانات المنشأة، النسخ الاحتياطي، صلاحيات المستخدمين، تحديثات النظام —
   كلها في قائمة :data:`PROTECTED_SETTING_KEYS` وتُعرض للمستخدم كـ
   «محمي — لن يتغيّر».
4. الحفظ الفعلي يحدث **فقط** بالزرّ الواحد «حفظ كافة الإعدادات» في شاشة
   الإعدادات. القالب يعدّل مسودة الواجهة في الذاكرة فقط.

بلا إنترنت، بلا OpenCode
------------------------
الملف بيانات صرفة + قواعد تطابق نصّي. لا يستدعي نموذجاً ولا شبكة، لذلك
يعمل بنفس السلوك الكامل عند غياب الإنترنت أو غياب المساعد الذكي.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass, field
from typing import Any, Dict, Iterable, List, Optional, Tuple

logger = logging.getLogger(__name__)

# =============================================================================
# ثوابت
# =============================================================================

#: القوالب الأربعة المعتمدة.
PRESET_COMMERCIAL = "commercial_wholesale"
PRESET_SERVICE = "service_office"
PRESET_CLINIC = "clinic_veterinary"
PRESET_FARM = "farm_cost_centers"

PRESET_ORDER: Tuple[str, ...] = (
    PRESET_COMMERCIAL,
    PRESET_SERVICE,
    PRESET_CLINIC,
    PRESET_FARM,
)

#: مفاتيح الإعدادات الحسّاسة التي لا يلمسها أي قالب مطلقاً.
PROTECTED_SETTING_KEYS: Tuple[str, ...] = (
    # الضرائب — تغييرها يفسد الفواتير المرحّلة.
    "tax_enabled",
    "tax_default_rate",
    "tax_inclusive_pricing",
    "tax_tiers",
    # العملة والأرقام — تغييرها يعيد تقييم كل الأرصدة.
    "accounting_base_currency",
    "accounting_decimals",
    # دليل الحسابات المرتبط — تغييره يفصل القيود عن حساباتها.
    "acc_cash_account",
    "acc_sales_account",
    "acc_purchases_account",
    "acc_inventory_account",
    "acc_customers_account",
    "acc_suppliers_account",
    "acc_retained_earnings_account",
    "acc_fx_diff_account",
    # الترقيم — تغييره يصنع تكراراً في أرقام الوثائق.
    "inv_prefix",
    "inv_start_number",
    "quote_prefix",
    "quote_start_number",
    "pay_prefix",
    "pay_start_number",
    # بيانات المنشأة القانونية.
    "company_name",
    "company_name_en",
    "company_activity",
    "tax_number",
    "commercial_registration",
    "company_logo",
    "multi_currency_enabled",
    # آليات الترحيل والرقابة.
    "auto_post_invoices",
    "auto_post_vouchers",
    "block_edit_posted",
    "cost_center_required",
    # النسخ الاحتياطي والمساعد الذكي وتحديثات النظام.
    "google_sync_enabled",
)

#: بادئات المفاتيح المحميّة (تُفحص كسلسلة لا كمفتاح تام).
PROTECTED_KEY_PREFIXES: Tuple[str, ...] = (
    "ai_",
    "sys_update_",
    "sec_",
)

#: حدود الأمان: أقصى عدد حقول مخصّصة يقترحها قالب واحد.
MAX_SUGGESTED_FIELDS = 12


# =============================================================================
# النماذج
# =============================================================================


@dataclass
class CustomFieldSpec:
    """حقل إضافي مقترح (يُعرَّف كبيانات، لا يُنشئ عموداً في القاعدة).

    النظام يخزّن الحقول المخصّصة كـ JSON في جدول الإعدادات، لذلك إضافة
    حقل لا تتطلّب ترحيل قاعدة بيانات ولا تُخاطر بفقدان بيانات.
    """

    key: str
    label_ar: str
    target: str  # customer | item | invoice | supplier | branch | cost_center
    field_type: str = "text"  # text | number | date | select | textarea
    required: bool = False
    options: List[str] = field(default_factory=list)
    help_ar: str = ""

    def to_dict(self) -> Dict[str, Any]:
        return {
            "key": self.key,
            "label_ar": self.label_ar,
            "target": self.target,
            "field_type": self.field_type,
            "required": self.required,
            "options": list(self.options),
            "help_ar": self.help_ar,
        }


@dataclass
class ActivityPreset:
    """قالب نشاط واحد: تسميات + وحدات + حقول مقترحة."""

    key: str
    name_ar: str
    summary_ar: str
    icon: str
    #: الخريطة إلى مفاتيح التسميات القائمة (term_*) — عقد ثابت مع الواجهة.
    labels: Dict[str, str] = field(default_factory=dict)
    #: الوحدات التي يجب تعطيلها/إخفاؤها في هذا النشاط.
    disabled_modules: List[str] = field(default_factory=list)
    #: وحدات يُنصح بإبقائها مفعّلة (عرض إرشادي فقط).
    highlighted_modules: List[str] = field(default_factory=list)
    custom_fields: List[CustomFieldSpec] = field(default_factory=list)
    #: مفاتيح إعدادات مقترحة (اختيارية) — تُعرض كتعديل مسودة أيضاً.
    suggested_settings: Dict[str, Any] = field(default_factory=dict)
    notes_ar: List[str] = field(default_factory=list)

    # ------------------------------------------------------------------ أدوات
    def limited_fields(self) -> List[CustomFieldSpec]:
        """الحقول المقترحة بعد تقييد الحدّ الأعلى (لا يتجاوز حجم القالب)."""

        return list(self.custom_fields[:MAX_SUGGESTED_FIELDS])

    def label_items(self) -> List[Dict[str, str]]:
        """التسميات بشكل جاهز للعرض (مفتاح + تسمية عربية + قيمة)."""

        human = {
            "term_customer": "تسمية العميل",
            "term_supplier": "تسمية المورد",
            "term_item": "تسمية الصنف",
            "term_invoice": "تسمية الفاتورة",
            "term_branch": "تسمية الفرع",
            "term_cost_center": "تسمية مركز التكلفة",
            "term_payment": "تسمية الدفعة",
            "term_warehouse": "تسمية المخزن",
        }
        return [
            {
                "key": key,
                "label": human.get(key, key),
                "value": value,
            }
            for key, value in self.labels.items()
        ]

    def to_dict(self) -> Dict[str, Any]:
        return {
            "key": self.key,
            "name_ar": self.name_ar,
            "summary_ar": self.summary_ar,
            "icon": self.icon,
            "labels": dict(self.labels),
            "label_items": self.label_items(),
            "disabled_modules": list(self.disabled_modules),
            "highlighted_modules": list(self.highlighted_modules),
            "custom_fields": [f.to_dict() for f in self.limited_fields()],
            "suggested_settings": dict(self.suggested_settings),
            "notes_ar": list(self.notes_ar),
        }


@dataclass
class PresetChange:
    """تغيير مقترح واحد على مفتاح إعداد قائم."""

    key: str
    label_ar: str
    before: Any
    after: Any
    apply: bool = True

    def to_dict(self) -> Dict[str, Any]:
        return {
            "key": self.key,
            "label_ar": self.label_ar,
            "before": self.before,
            "after": self.after,
            "apply": self.apply,
        }


@dataclass
class PresetDraft:
    """مسودة معاينة — وصف صرف، لا يُكتب شيء منها إلى قاعدة البيانات."""

    preset_key: str
    name_ar: str
    summary_ar: str
    changes: List[PresetChange] = field(default_factory=list)
    custom_fields: List[Dict[str, Any]] = field(default_factory=list)
    disabled_modules: List[str] = field(default_factory=list)
    protected: List[Dict[str, str]] = field(default_factory=list)
    notes_ar: List[str] = field(default_factory=list)
    persisted: bool = False

    def changed_count(self) -> int:
        return sum(1 for c in self.changes if c.apply)

    def values(self) -> Dict[str, Any]:
        """القيم المقترحة النهائية (مفتاح ← قيمة) — للمفاتيح غير المحميّة فقط."""

        return {c.key: c.after for c in self.changes if c.apply}

    def to_dict(self) -> Dict[str, Any]:
        return {
            "ok": True,
            "preset_key": self.preset_key,
            "name_ar": self.name_ar,
            "summary_ar": self.summary_ar,
            "changes": [c.to_dict() for c in self.changes],
            "custom_fields": [dict(f) for f in self.custom_fields],
            "disabled_modules": list(self.disabled_modules),
            "protected": [dict(p) for p in self.protected],
            "notes_ar": list(self.notes_ar),
            "changed_count": self.changed_count(),
            # القيم جاهزة للتطبيق على **مسودة** الإعدادات في الواجهة.
            "values": self.values(),
            # صريح للواجهة: المسودة لم تُحفظ، الحفظ يحتاج الزرّ الواحد.
            "persisted": False,
            "requires_save": True,
        }


# =============================================================================
# القوالب الأربعة
# =============================================================================

_COMMERCIAL = ActivityPreset(
    key=PRESET_COMMERCIAL,
    name_ar="تجاري وجملة وتوزيع",
    summary_ar="متجر أو موزّع: فواتير أصناف، مندوبون، شروط دفع، ومخزون متعدّد.",
    icon="storefront",
    labels={
        "term_customer": "العميل",
        "term_supplier": "المورد",
        "term_item": "الصنف",
        "term_invoice": "الفاتورة",
        "term_branch": "الفرع",
        "term_cost_center": "مركز التكلفة",
        "term_payment": "سند القبض",
        "term_warehouse": "المخزن",
    },
    disabled_modules=[],
    highlighted_modules=[
        "sales",
        "purchasing",
        "partners",
        "reports",
    ],
    custom_fields=[
        CustomFieldSpec(
            key="ref_invoice_number",
            label_ar="رقم الفاتورة المرجعي",
            target="invoice",
            field_type="text",
            help_ar="رقم فاتورة المورد أو أمر الشراء المرجعي (اختياري).",
        ),
        CustomFieldSpec(
            key="sales_rep",
            label_ar="مندوب المبيعات",
            target="invoice",
            field_type="text",
            required=True,
            help_ar="اسم المندوب المسؤول عن البيع — يُستخدم في تقارير العمولة.",
        ),
        CustomFieldSpec(
            key="payment_terms",
            label_ar="شروط الدفع",
            target="customer",
            field_type="select",
            options=["نقداً", "آجل 15 يوم", "آجل 30 يوم", "آجل 60 يوم", "دفعات"],
            help_ar="الشرط الافتراضي لسداد هذا العميل.",
        ),
        CustomFieldSpec(
            key="delivery_zone",
            label_ar="منطقة التوصيل",
            target="customer",
            field_type="text",
            help_ar="منطقة أو خط سير التوصيل (للتوزيع).",
        ),
        CustomFieldSpec(
            key="pack_size",
            label_ar="حجم العبوة",
            target="item",
            field_type="text",
            help_ar="مثال: كرتون 12 حبة — يُسهّل البيع بالجملة.",
        ),
    ],
    suggested_settings={
        "allow_line_discount": "true",
        "allow_invoice_discount": "true",
        "credit_limit_warning": "true",
    },
    notes_ar=[
        "كل الوحدات مفعّلة — النشاط التجاري يستخدم المخزون والمشتريات بالكامل.",
        "لا يُعدّل القالب الضرائب ولا العملة الأساسية ولا دليل الحسابات.",
    ],
)

_SERVICE = ActivityPreset(
    key=PRESET_SERVICE,
    name_ar="خدمي ومكاتب واستشارات",
    summary_ar="مكتب أو مركز استشارات: خدمات بلا مخزون، مدد تنفيذ، ومسؤول متابعة.",
    icon="business_center",
    labels={
        "term_customer": "العميل",
        "term_supplier": "المورد",
        "term_item": "الخدمة",
        "term_invoice": "فاتورة الخدمة",
        "term_branch": "المكتب",
        "term_cost_center": "مركز التكلفة",
        "term_payment": "سند القبض",
        "term_warehouse": "المستودع",
    },
    disabled_modules=[
        "purchasing",
        "/inventory",
        "/inventory/item-card",
        "/products",
        "/categories",
        "/pos",
        "/pos/receipts",
        "/purchase-orders",
        "/purchase/grn",
        "/purchase/matching",
        "/returns/purchases",
        "/returns/sales",
        "/sales/deliveries",
        "/sales/picking",
        "/sales/shipping",
        "/manufacturing",
    ],
    highlighted_modules=["sales", "partners", "reports"],
    custom_fields=[
        CustomFieldSpec(
            key="service_type",
            label_ar="نوع الخدمة",
            target="item",
            field_type="select",
            required=True,
            options=["استشارة", "تدقيق", "تصميم", "برمجة", "تدريب", "صيانة"],
            help_ar="تصنيف الخدمة — يغذّي تقارير الإيراد حسب النوع.",
        ),
        CustomFieldSpec(
            key="delivery_duration",
            label_ar="مدة التنفيذ",
            target="invoice",
            field_type="text",
            help_ar="مثال: 14 يوم عمل من تاريخ التوقيع.",
        ),
        CustomFieldSpec(
            key="follow_up_owner",
            label_ar="مسؤول المتابعة",
            target="invoice",
            field_type="text",
            required=True,
            help_ar="الموظف المسؤول عن متابعة تنفيذ الخدمة.",
        ),
        CustomFieldSpec(
            key="contract_number",
            label_ar="رقم العقد",
            target="customer",
            field_type="text",
            help_ar="رقم العقد أو أمر الشراء الصادر من العميل.",
        ),
        CustomFieldSpec(
            key="deliverable_note",
            label_ar="المُخرَج المتوقّع",
            target="invoice",
            field_type="textarea",
            help_ar="وصف التسليم: تقرير، نظام، تصميم…",
        ),
    ],
    suggested_settings={
        "allow_line_discount": "true",
        "allow_negative_stock": "false",
        "min_stock_alert": "false",
    },
    notes_ar=[
        "شاشات المخزون ونقطة البيع ومشتريات البضاعة تُخفى في هذا القالب.",
        "الفواتير والخدمات تعمل كالمعتاد — الإخفاء تنظيمي لا يمنع الصلاحيات.",
        "لا يُعدّل القالب الضرائب ولا العملة الأساسية ولا دليل الحسابات.",
    ],
)

_CLINIC = ActivityPreset(
    key=PRESET_CLINIC,
    name_ar="عيادات ومراكز طبية وبيطرية",
    summary_ar="عيادة أو مركز: ملف مريض/حيوان، تشخيص وجرعة، ومسؤول حالة.",
    icon="medical_services",
    labels={
        "term_customer": "المريض / المالك",
        "term_supplier": "المورّد",
        "term_item": "الخدمة / الدواء",
        "term_invoice": "فاتورة العلاج",
        "term_branch": "العيادة",
        "term_cost_center": "مركز العلاج",
        "term_payment": "سند القبض",
        "term_warehouse": "مخزن الأدوية",
    },
    disabled_modules=[
        "/manufacturing",
        "/purchase/matching",
        "/sales/quotes",
        "/sales/orders",
    ],
    highlighted_modules=["sales", "partners", "purchasing", "reports"],
    custom_fields=[
        CustomFieldSpec(
            key="medical_file_number",
            label_ar="رقم الملف / الحيوان",
            target="customer",
            field_type="text",
            required=True,
            help_ar="رقم الملف الطبي أو رقم/اسم الحيوان المرتبط بالمالك.",
        ),
        CustomFieldSpec(
            key="diagnosis",
            label_ar="التشخيص",
            target="invoice",
            field_type="textarea",
            help_ar="التشخيص المسجّل في هذه الزيارة.",
        ),
        CustomFieldSpec(
            key="dosage",
            label_ar="الجرعة",
            target="invoice",
            field_type="text",
            help_ar="مثال: 2 مل مرتين يومياً لمدة 5 أيام.",
        ),
        CustomFieldSpec(
            key="attending_staff",
            label_ar="المسؤول / الطبيب",
            target="invoice",
            field_type="text",
            required=True,
            help_ar="الطبيب أو الفنّي المسؤول عن الحالة.",
        ),
        CustomFieldSpec(
            key="next_visit",
            label_ar="الزيارة القادمة",
            target="invoice",
            field_type="date",
            help_ar="موعد المراجعة أو الجرعة التالية.",
        ),
        CustomFieldSpec(
            key="species_breed",
            label_ar="النوع / السلالة",
            target="item",
            field_type="text",
            help_ar="للعيادات البيطرية: نوع الحيوان أو سلالته.",
        ),
    ],
    suggested_settings={
        "enable_expiry_tracking": "true",
        "enable_batch_tracking": "true",
        "min_stock_alert": "true",
    },
    notes_ar=[
        "تتبّع الصلاحية والدفعات مقترح لأن الأدوية تحتاجه.",
        "عروض الأسعار وأوامر البيع تُخفى — الفاتورة المباشرة تكفي في العيادة.",
        "لا يُعدّل القالب الضرائب ولا العملة الأساسية ولا دليل الحسابات.",
    ],
)

_FARM = ActivityPreset(
    key=PRESET_FARM,
    name_ar="مزارع ومشاريع وعنابر",
    summary_ar="مزرعة أو مشروع دواجن/مواشٍ: عنبر وفوج، أوزان وأعداد، ومركز تكلفة.",
    icon="agriculture",
    labels={
        "term_customer": "العميل / المشتري",
        "term_supplier": "المورّد",
        "term_item": "الصنف / البيان",
        "term_invoice": "الفاتورة",
        "term_branch": "المزرعة",
        "term_cost_center": "العنبر",
        "term_payment": "سند القبض",
        "term_warehouse": "مخزن الأعلاف",
    },
    disabled_modules=[
        "/pos",
        "/pos/receipts",
        "/sales/quotes",
        "/manufacturing/boms",
    ],
    highlighted_modules=["purchasing", "partners", "reports", "assets_hr"],
    custom_fields=[
        CustomFieldSpec(
            key="barn_number",
            label_ar="العنبر / الفوج",
            target="invoice",
            field_type="text",
            required=True,
            help_ar="رقم العنبر أو اسم الفوج الذي خرجت منه الكمية.",
        ),
        CustomFieldSpec(
            key="item_category_note",
            label_ar="نوع الصنف / البيان",
            target="item",
            field_type="select",
            options=["دواجن حية", "لحوم", "بيض", "أعلاف", "أدوية بيطرية", "خدمات"],
            help_ar="تصنيف البيان — يغذّي تقارير الإنتاج والتكلفة.",
        ),
        CustomFieldSpec(
            key="weight_kg",
            label_ar="الوزن (كغ)",
            target="invoice",
            field_type="number",
            help_ar="الوزن الصافي للكمية المباعة أو المستلمة.",
        ),
        CustomFieldSpec(
            key="head_count",
            label_ar="العدد",
            target="invoice",
            field_type="number",
            help_ar="عدد الرؤوس أو الطيور — أساس التسعير في المزارع.",
        ),
        CustomFieldSpec(
            key="batch_flock",
            label_ar="رقم الفوج",
            target="customer",
            field_type="text",
            help_ar="الفوج المرتبط بالعميل أو العقد السنوي.",
        ),
        CustomFieldSpec(
            key="feed_consumption",
            label_ar="استهلاك العلف",
            target="cost_center",
            field_type="number",
            help_ar="كمية العلف المستهلكة في الدورة — لحساب معامل التحويل.",
        ),
    ],
    suggested_settings={
        "allow_negative_stock": "false",
        "min_stock_alert": "true",
        "cost_center_required": "true",
    },
    notes_ar=[
        "مركز التكلفة مقترح إلزامياً: كل عنبر مركز تكلفة لفصل تكلفة الدورة.",
        "نقطة البيع تُخفى — البيع في المزارع غالباً بالعقد أو الفاتورة.",
        "لا يُعدّل القالب الضرائب ولا العملة الأساسية ولا دليل الحسابات.",
    ],
)

#: الفهرس الرسمي للقوالب.
PRESETS: Dict[str, ActivityPreset] = {
    PRESET_COMMERCIAL: _COMMERCIAL,
    PRESET_SERVICE: _SERVICE,
    PRESET_CLINIC: _CLINIC,
    PRESET_FARM: _FARM,
}


# =============================================================================
# الأدوات
# =============================================================================


def is_protected_key(key: str) -> bool:
    """هل مفتاح الإعداد محميّاً من أي تعديل يقوم به قالب نشاط؟"""

    if not isinstance(key, str) or not key.strip():
        return True
    name = key.strip()
    if name in PROTECTED_SETTING_KEYS:
        return True
    return any(name.startswith(prefix) for prefix in PROTECTED_KEY_PREFIXES)


def list_presets() -> List[Dict[str, Any]]:
    """كل القوالب بترتيبها المعتمد — بيانات صرفة، لا قاعدة بيانات."""

    return [PRESETS[key].to_dict() for key in PRESET_ORDER if key in PRESETS]


def get_preset(preset_key: str) -> Optional[ActivityPreset]:
    """جلب قالب بالمفتاح مع تقبّل الأسماء العربية والمرادفات الشائعة."""

    if not isinstance(preset_key, str):
        return None
    raw = preset_key.strip()
    if not raw:
        return None
    if raw in PRESETS:
        return PRESETS[raw]

    aliases = {
        "commercial": PRESET_COMMERCIAL,
        "wholesale": PRESET_COMMERCIAL,
        "retail": PRESET_COMMERCIAL,
        "تجاري": PRESET_COMMERCIAL,
        "جملة": PRESET_COMMERCIAL,
        "توزيع": PRESET_COMMERCIAL,
        "service": PRESET_SERVICE,
        "office": PRESET_SERVICE,
        "services": PRESET_SERVICE,
        "خدمي": PRESET_SERVICE,
        "خدمات": PRESET_SERVICE,
        "مكتب": PRESET_SERVICE,
        "clinic": PRESET_CLINIC,
        "medical": PRESET_CLINIC,
        "veterinary": PRESET_CLINIC,
        "عيادة": PRESET_CLINIC,
        "طبي": PRESET_CLINIC,
        "بيطري": PRESET_CLINIC,
        "farm": PRESET_FARM,
        "farms": PRESET_FARM,
        "agriculture": PRESET_FARM,
        "مزرعة": PRESET_FARM,
        "مزارع": PRESET_FARM,
        "عنبر": PRESET_FARM,
    }
    lowered = raw.lower()
    if lowered in aliases:
        return PRESETS.get(aliases[lowered])
    if raw in aliases:
        return PRESETS.get(aliases[raw])

    # مطابقة جزئية أخيرة على المفتاح أو الاسم العربي.
    for key, preset in PRESETS.items():
        if key in lowered or raw in preset.name_ar:
            return preset
    return None


def _as_text(value: Any, default: str = "") -> str:
    if value is None:
        return default
    text = str(value).strip()
    return text if text else default


def _as_bool_text(value: Any, default: str = "false") -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    text = _as_text(value, default).lower()
    if text in ("true", "1", "yes", "on"):
        return "true"
    if text in ("false", "0", "no", "off"):
        return "false"
    return default


def _coerce_for_key(key: str, value: Any) -> Any:
    """تطبيع القيمة المقترحة لتطابق نوع المخزَّن (كل شيء نصّي في التخزين)."""

    if value is None:
        return None
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (list, dict)):
        return value
    return str(value)


def build_draft(
    preset_key: str,
    current: Optional[Dict[str, Any]] = None,
    *,
    include_unchanged: bool = False,
) -> PresetDraft:
    """
    يبني **مسودة معاينة** للقالب مقابل الإعدادات الحالية.

    لا يكتب شيئاً. يعيد الفروق فقط (أو كلها عند ``include_unchanged``)،
    مع قائمة المفاتيح المحميّة التي لن تُمَس، وملاحظات عربية للعرض.
    """

    preset = get_preset(preset_key)
    if preset is None:
        raise KeyError(preset_key)

    snapshot: Dict[str, Any] = dict(current or {})
    draft = PresetDraft(
        preset_key=preset.key,
        name_ar=preset.name_ar,
        summary_ar=preset.summary_ar,
        custom_fields=[f.to_dict() for f in preset.limited_fields()],
        disabled_modules=list(preset.disabled_modules),
        notes_ar=list(preset.notes_ar),
    )

    human_labels = {item["key"]: item["label"] for item in preset.label_items()}

    def add_change(key: str, label_ar: str, proposed: Any) -> None:
        if is_protected_key(key):
            draft.protected.append(
                {
                    "key": key,
                    "label_ar": label_ar,
                    "reason": "إعداد حسّاس — لا يُعدّله أي قالب نشاط.",
                }
            )
            return
        after = _coerce_for_key(key, proposed)
        before_raw = snapshot.get(key)
        if before_raw is None:
            before: Any = "" if not isinstance(after, (list, dict)) else type(after)()
        elif isinstance(before_raw, bool):
            before = "true" if before_raw else "false"
        else:
            before = before_raw
        unchanged = _as_text(before) == _as_text(after)
        if unchanged and not include_unchanged:
            return
        draft.changes.append(
            PresetChange(
                key=key,
                label_ar=label_ar,
                before=before,
                after=after,
                apply=not unchanged,
            )
        )

    # 1) التسميات العربية للكيانات.
    for key, value in preset.labels.items():
        add_change(key, human_labels.get(key, key), value)

    # 2) الإعدادات المقترحة (لا تلمس المحميّ).
    for key, value in preset.suggested_settings.items():
        add_change(key, _SETTING_LABELS.get(key, key), value)

    # 3) بصمة القالب نفسه — تُحفظ مع الحزمة ليعرف النظام القالب النشط.
    add_change("preset_active", "قالب النشاط النشط", preset.key)
    add_change(
        "preset_custom_fields",
        "الحقول المخصّصة المقترحة",
        [f.to_dict() for f in preset.limited_fields()],
    )
    add_change(
        "preset_disabled_modules",
        "الوحدات المخفيّة",
        list(preset.disabled_modules),
    )

    # 4) المفاتيح المحميّة التي كان القالب سيقترحها لو لم تكن محميّة.
    for key in preset.suggested_settings:
        if is_protected_key(key) and not any(p["key"] == key for p in draft.protected):
            draft.protected.append(
                {
                    "key": key,
                    "label_ar": _SETTING_LABELS.get(key, key),
                    "reason": "إعداد حسّاس — لا يُعدّله أي قالب نشاط.",
                }
            )

    return draft


#: تسميات عربية لمفاتيح الإعدادات التي قد تقترحها القوالب.
_SETTING_LABELS: Dict[str, str] = {
    "term_customer": "تسمية العميل",
    "term_supplier": "تسمية المورد",
    "term_item": "تسمية الصنف",
    "term_invoice": "تسمية الفاتورة",
    "term_branch": "تسمية الفرع",
    "term_cost_center": "تسمية مركز التكلفة",
    "term_payment": "تسمية الدفعة",
    "term_warehouse": "تسمية المخزن",
    "allow_line_discount": "خصم السطر",
    "allow_invoice_discount": "خصم الفاتورة",
    "credit_limit_warning": "تنبيه حدّ الائتمان",
    "allow_negative_stock": "السماح بالمخزون السالب",
    "min_stock_alert": "تنبيه الحدّ الأدنى للمخزون",
    "enable_expiry_tracking": "تتبّع تواريخ الصلاحية",
    "enable_batch_tracking": "تتبّع الدفعات",
    "cost_center_required": "مركز التكلفة إلزامي",
    "default_payment_type": "نوع الدفع الافتراضي",
    "preset_active": "قالب النشاط النشط",
    "preset_custom_fields": "الحقول المخصّصة المقترحة",
    "preset_disabled_modules": "الوحدات المخفيّة",
}


def custom_fields_by_target(fields: Iterable[Dict[str, Any]]) -> Dict[str, List[Dict[str, Any]]]:
    """تجميع الحقول المخصّصة حسب الكيان — جاهز للواجهة."""

    grouped: Dict[str, List[Dict[str, Any]]] = {}
    for item in fields or []:
        if not isinstance(item, dict):
            continue
        target = _as_text(item.get("target"), "invoice")
        grouped.setdefault(target, []).append(dict(item))
    return grouped


def summarize_disabled(modules: Iterable[str]) -> List[Dict[str, str]]:
    """وصف عربي مقروء للوحدات المخفيّة (يُعرض في المعاينة)."""

    names = {
        "purchasing": "قسم المشتريات والمخزون",
        "/inventory": "شاشة المخزون",
        "/inventory/item-card": "كشف حركة الصنف",
        "/products": "المنتجات",
        "/categories": "التصنيفات",
        "/pos": "نقطة البيع",
        "/pos/receipts": "إيصالات نقطة البيع",
        "/purchase-orders": "أوامر الشراء",
        "/purchase/grn": "استلام البضاعة",
        "/purchase/matching": "مطابقة الفواتير",
        "/returns/purchases": "مرتجعات المشتريات",
        "/returns/sales": "مرتجعات المبيعات",
        "/sales/quotes": "عروض الأسعار",
        "/sales/orders": "أوامر البيع",
        "/sales/deliveries": "أذون التسليم",
        "/sales/picking": "أوامر التحضير",
        "/sales/shipping": "الشحن",
        "/manufacturing": "قسم التصنيع",
        "/manufacturing/boms": "قوائم المواد",
    }
    out: List[Dict[str, str]] = []
    for item in modules or []:
        token = _as_text(item)
        if not token:
            continue
        out.append({"key": token, "label": names.get(token, token)})
    return out


__all__ = [
    "PRESET_COMMERCIAL",
    "PRESET_FARM",
    "PRESET_ORDER",
    "PRESET_SERVICE",
    "PRESETS",
    "PRESET_CLINIC",
    "PROTECTED_KEY_PREFIXES",
    "PROTECTED_SETTING_KEYS",
    "MAX_SUGGESTED_FIELDS",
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
