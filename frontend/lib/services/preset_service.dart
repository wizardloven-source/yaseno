/// YAseen ERP — خدمة قوالب النشاط الجاهزة
/// ======================================
///
/// تجلب القوالب الأربعة من الخادم وتبني **مسودة معاينة** مقابل الإعدادات
/// الحالية قبل أي حفظ. القاعدة الحاكمة:
///
///   • لا تكتب شيئاً في قاعدة البيانات — الحفظ يبقى حصراً بزرّ
///     «حفظ كافة الإعدادات» (`PUT /api/settings`).
///   • لا تمسح أي بيانات قائمة، ولا تعدّل مفاتيح محميّة (ضرائب/عملة/
///     دليل حسابات/ترقيم/هوية المنشأة).
///   • تعمل كاملة بلا إنترنت وبلا المساعد الذكي: كل البيانات محليّة في
///     الحزمة، والشبكة إثراء اختياري فقط.
///
/// عند فشل الشبكة تعود الخدمة إلى **نسخة محليّة مطابقة** للقوالب الأربعة
/// حتى لا تظهر رسالة خطأ تقنية للعميل، وتُعلَّم النتيجة `offline: true`.
library;

import 'package:flutter/foundation.dart';

import 'api_client.dart';

// =============================================================================
// النماذج
// =============================================================================

/// حقل مخصّص مقترح من القالب.
class PresetField {
  const PresetField({
    this.key = '',
    this.labelAr = '',
    this.target = '',
    this.fieldType = 'text',
    this.required = false,
    this.options = const <String>[],
    this.helpAr = '',
  });

  final String key;
  final String labelAr;
  final String target;
  final String fieldType;
  final bool required;
  final List<String> options;
  final String helpAr;

  static PresetField fromJson(Map<String, dynamic> json) => PresetField(
        key: '${json['key'] ?? ''}',
        labelAr: '${json['label_ar'] ?? ''}',
        target: '${json['target'] ?? ''}',
        fieldType: '${json['field_type'] ?? 'text'}',
        required: json['required'] == true,
        options: (json['options'] as List? ?? const <dynamic>[])
            .map((e) => '$e')
            .toList(),
        helpAr: '${json['help_ar'] ?? ''}',
      );

  /// اسم الهدف بالعربية للعرض في المعاينة.
  String get targetLabelAr {
    switch (target) {
      case 'customer':
        return 'العميل';
      case 'item':
        return 'الصنف';
      case 'invoice':
        return 'الفاتورة';
      case 'branch':
        return 'الفرع';
      case 'cost_center':
        return 'مركز التكلفة';
      case 'payment':
        return 'الدفعة';
      default:
        return target.isEmpty ? 'عام' : target;
    }
  }
}

/// قالب نشاط جاهز.
class ActivityPreset {
  const ActivityPreset({
    this.key = '',
    this.nameAr = '',
    this.summaryAr = '',
    this.icon = '',
    this.labels = const <String, String>{},
    this.disabledModules = const <String>[],
    this.highlightedModules = const <String>[],
    this.customFields = const <PresetField>[],
    this.suggestedSettings = const <String, dynamic>{},
    this.notesAr = '',
  });

  final String key;
  final String nameAr;
  final String summaryAr;
  final String icon;
  final Map<String, String> labels;
  final List<String> disabledModules;
  final List<String> highlightedModules;
  final List<PresetField> customFields;
  final Map<String, dynamic> suggestedSettings;
  final String notesAr;

  bool get isEmpty => key.isEmpty;

  static ActivityPreset fromJson(Map<String, dynamic> json) {
    final labelsRaw = json['labels'];
    final settingsRaw = json['suggested_settings'];
    return ActivityPreset(
      key: '${json['key'] ?? ''}',
      nameAr: '${json['name_ar'] ?? ''}',
      summaryAr: '${json['summary_ar'] ?? ''}',
      icon: '${json['icon'] ?? ''}',
      labels: labelsRaw is Map
          ? <String, String>{
              for (final e in labelsRaw.entries) '${e.key}': '${e.value}',
            }
          : const <String, String>{},
      disabledModules: (json['disabled_modules'] as List? ?? const <dynamic>[])
          .map((e) => '$e')
          .toList(),
      highlightedModules:
          (json['highlighted_modules'] as List? ?? const <dynamic>[])
              .map((e) => '$e')
              .toList(),
      customFields: (json['custom_fields'] as List? ?? const <dynamic>[])
          .whereType<Map>()
          .map((e) => PresetField.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      suggestedSettings: settingsRaw is Map
          ? Map<String, dynamic>.from(settingsRaw)
          : const <String, dynamic>{},
      notesAr: _notesToText(json['notes_ar']),
    );
  }
}

/// `notes_ar` تصل من الخادم قائمةً ومن النسخة المحليّة نصّاً — نُوحّدها.
String _notesToText(Object? raw) {
  if (raw is List) {
    return raw.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).join('\n');
  }
  return '${raw ?? ''}';
}

/// تغيير واحد مقترح في المسودة.
class PresetChange {
  const PresetChange({
    this.key = '',
    this.labelAr = '',
    this.before = '',
    this.after = '',
    this.apply = true,
  });

  final String key;
  final String labelAr;
  final String before;
  final String after;
  final bool apply;

  static PresetChange fromJson(Map<String, dynamic> json) => PresetChange(
        key: '${json['key'] ?? ''}',
        labelAr: '${json['label_ar'] ?? ''}',
        before: '${json['before'] ?? ''}',
        after: '${json['after'] ?? ''}',
        apply: json['apply'] != false,
      );
}

/// مسودة معاينة كاملة — **غير محفوظة**.
class PresetDraft {
  const PresetDraft({
    this.ok = false,
    this.presetKey = '',
    this.nameAr = '',
    this.summaryAr = '',
    this.changes = const <PresetChange>[],
    this.customFields = const <PresetField>[],
    this.disabledModules = const <String>[],
    this.protectedKeys = const <String>[],
    this.messageAr = '',
    this.offline = false,
    this.values = const <String, dynamic>{},
  });

  final bool ok;
  final String presetKey;
  final String nameAr;
  final String summaryAr;
  final List<PresetChange> changes;
  final List<PresetField> customFields;
  final List<String> disabledModules;
  final List<String> protectedKeys;
  final String messageAr;
  final bool offline;

  /// القيم النهائية المقترحة (مفتاح → قيمة) لتطبيقها على مسودة الإعدادات.
  final Map<String, dynamic> values;

  int get changedCount => changes.length;

  static PresetDraft fromJson(
    Map<String, dynamic> json, {
    bool offline = false,
  }) {
    final valuesRaw = json['values'];
    return PresetDraft(
      ok: json['ok'] != false,
      presetKey: '${json['preset_key'] ?? json['key'] ?? ''}',
      nameAr: '${json['name_ar'] ?? ''}',
      summaryAr: '${json['summary_ar'] ?? ''}',
      changes: (json['changes'] as List? ?? const <dynamic>[])
          .whereType<Map>()
          .map((e) => PresetChange.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      customFields: (json['custom_fields'] as List? ?? const <dynamic>[])
          .whereType<Map>()
          .map((e) => PresetField.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      disabledModules:
          (json['disabled_modules'] as List? ?? const <dynamic>[])
              .map((e) => '$e')
              .toList(),
      protectedKeys: _protectedKeysFrom(json),
      messageAr: '${json['message_ar'] ?? ''}',
      offline: offline,
      values: valuesRaw is Map
          ? Map<String, dynamic>.from(valuesRaw)
          : const <String, dynamic>{},
    );
  }
}

/// الخادم يُرسل المفاتيح المحميّة كقائمة سجلات (`protected`)، ونسخة محليّة
/// قد ترسل `protected_keys` كقائمة نصّية — ندعم الشكلين.
List<String> _protectedKeysFrom(Map<String, dynamic> json) {
  final out = <String>[];
  final plain = json['protected_keys'];
  final records = json['protected'];
  for (final source in <Object?>[plain, records]) {
    if (source is! List) continue;
    for (final item in source) {
      if (item is Map) {
        final key = '${item['key'] ?? ''}'.trim();
        if (key.isNotEmpty && !out.contains(key)) out.add(key);
      } else {
        final key = '${item ?? ''}'.trim();
        if (key.isNotEmpty && !out.contains(key)) out.add(key);
      }
    }
  }
  return out;
}

// =============================================================================
// الخدمة
// =============================================================================

class PresetService {
  PresetService._();
  static final PresetService instance = PresetService._();

  /// كاش القوالب في الذاكرة — القوالب ثابتة مع الإصدار.
  List<ActivityPreset> _cached = const <ActivityPreset>[];

  /// قالب مطلوب فتحه في شاشة الإعدادات بعد التنقّل إليها (من المساعد الذكي).
  /// لا يُحفظ هنا — مجرد تلميح للواجهة كي تعرض المعاينة مباشرة.
  String? pendingPresetKey;

  /// جلب القوالب الأربعة. لا يرفع استثناء أبداً.
  Future<List<ActivityPreset>> presets({bool force = false}) async {
    if (!force && _cached.isNotEmpty) return _cached;
    try {
      final res = await ApiClient().dio.get('/ai/presets');
      final body = res.data;
      final data = body is Map ? body['data'] : null;
      final list = data is Map ? data['presets'] : null;
      if (list is List) {
        final parsed = list
            .whereType<Map>()
            .map((e) => ActivityPreset.fromJson(Map<String, dynamic>.from(e)))
            .where((p) => !p.isEmpty)
            .toList();
        if (parsed.isNotEmpty) {
          _cached = parsed;
          return parsed;
        }
      }
    } catch (e) {
      debugPrint('PresetService.presets failed: $e');
    }
    if (_cached.isEmpty) {
      _cached = _fallbackPresets();
    }
    return _cached;
  }

  /// بناء مسودة معاينة مقابل الإعدادات الحالية.
  ///
  /// `current` لقطة مسطّحة من مسودة الإعدادات في الواجهة؛ تُرسَل للخادم
  /// ليحسب الفروق ويعيدها. عند تعذّر الوصول يحسب الفروق محلياً بلا فقدان
  /// سلوك: المسودة تبقى معاينة، ولا يُحفظ شيء.
  Future<PresetDraft> draft({
    required String presetKey,
    required Map<String, dynamic> current,
  }) async {
    if (presetKey.trim().isEmpty) {
      return const PresetDraft(messageAr: 'لم يتم اختيار قالب النشاط.');
    }
    try {
      final res = await ApiClient().dio.post(
        '/ai/presets/${Uri.encodeComponent(presetKey)}/draft',
        data: {'current': current, 'include_unchanged': false},
      );
      final body = res.data;
      final data = body is Map ? body['data'] : null;
      if (data is Map) {
        return PresetDraft.fromJson(Map<String, dynamic>.from(data));
      }
    } catch (e) {
      debugPrint('PresetService.draft failed: $e');
    }
    return _fallbackDraft(presetKey, current);
  }

  // ─── مسار احتياطي محلي (بلا شبكة) ────────────────────────────────────────

  void _remember(List<ActivityPreset> presets) => _cached = presets;

  /// يضمن أن الكاش مملوء قبل أي حساب محلي.
  Future<void> warmUp() async {
    if (_cached.isEmpty) await presets();
  }

  List<ActivityPreset> _fallbackPresets() => _localPresets;

  PresetDraft _fallbackDraft(
    String presetKey,
    Map<String, dynamic> current,
  ) {
    final preset = _cached.firstWhere(
      (p) => p.key == presetKey,
      orElse: () => const ActivityPreset(),
    );
    if (preset.isEmpty) {
      return const PresetDraft(
        offline: true,
        messageAr: 'تعذّر تحميل قوالب النشاط. أعد المحاولة بعد لحظات.',
      );
    }
    final changes = <PresetChange>[];
    final values = <String, dynamic>{};
    for (final entry in preset.labels.entries) {
      final before = '${current[entry.key] ?? ''}';
      if (before == entry.value) continue;
      changes.add(PresetChange(
        key: entry.key,
        labelAr: entry.key,
        before: before,
        after: entry.value,
      ));
      values[entry.key] = entry.value;
    }
    for (final entry in preset.suggestedSettings.entries) {
      final before = '${current[entry.key] ?? ''}';
      final after = '${entry.value}';
      if (before == after) continue;
      changes.add(PresetChange(
        key: entry.key,
        labelAr: entry.key,
        before: before,
        after: after,
      ));
      values[entry.key] = entry.value;
    }
    values['preset_active'] = preset.key;
    values['preset_custom_fields'] = preset.customFields
        .map((f) => <String, dynamic>{
              'key': f.key,
              'label_ar': f.labelAr,
              'target': f.target,
              'field_type': f.fieldType,
              'required': f.required,
              'options': f.options,
              'help_ar': f.helpAr,
            })
        .toList();
    values['preset_disabled_modules'] = preset.disabledModules;
    changes.add(PresetChange(
      key: 'preset_active',
      labelAr: 'قالب النشاط',
      before: '${current['preset_active'] ?? ''}',
      after: preset.key,
    ));
    return PresetDraft(
      ok: true,
      presetKey: preset.key,
      nameAr: preset.nameAr,
      summaryAr: preset.summaryAr,
      changes: changes,
      customFields: preset.customFields,
      disabledModules: preset.disabledModules,
      offline: true,
      values: values,
      messageAr: 'تمت المعاينة محلياً (بلا اتصال) — لم يُحفظ شيء بعد.',
    );
  }

  /// يُبقي الكاش متزامناً عند إعادة الجلب.
  void replaceCache(List<ActivityPreset> presets) => _remember(presets);
}

/// أيقونة القالب بحسب رمزه النصّي القادم من الخادم.
const Map<String, String> _presetIconNames = <String, String>{
  'commercial_wholesale': 'storefront',
  'service_office': 'business_center',
  'clinic_veterinary': 'medical_services',
  'farm_cost_centers': 'agriculture',
};

/// اسم الأيقونة لقالب معيّن (تستخدمه شاشة الإعدادات لاختيار الأيقونة).
String presetIconName(String key) => _presetIconNames[key] ?? 'tune';

// =============================================================================
// نسخة محليّة مطابقة للقوالب الأربعة — تعمل بلا شبكة ولا خادم
// =============================================================================
//
// مصدر الحقيقة يبقى `core/services/presets/definitions.py`. هذه نسخة عرض
// احتياطية تُستخدم فقط عند تعذّر الوصول إلى الخادم، وتُبنى بنفس المفاتيح
// والقيم والتسميات وعدد الحقول حتى تبقى تجربة العميل متطابقة تماماً.

const List<ActivityPreset> _localPresets = <ActivityPreset>[
  ActivityPreset(
    key: 'commercial_wholesale',
    nameAr: 'تجاري وجملة وتوزيع',
    summaryAr: 'متجر أو موزّع: فواتير أصناف، مندوبون، شروط دفع، '
        'ومخزون متعدّد.',
    icon: 'storefront',
    labels: <String, String>{
      'term_customer': 'العميل',
      'term_supplier': 'المورد',
      'term_item': 'الصنف',
      'term_invoice': 'الفاتورة',
      'term_branch': 'الفرع',
      'term_cost_center': 'مركز التكلفة',
      'term_payment': 'سند القبض',
      'term_warehouse': 'المخزن',
    },
    highlightedModules: <String>[
      'sales',
      'purchasing',
      'partners',
      'reports',
    ],
    customFields: <PresetField>[
      PresetField(
        key: 'ref_invoice_number',
        labelAr: 'رقم الفاتورة المرجعي',
        target: 'invoice',
        fieldType: 'text',
        helpAr: 'رقم فاتورة المورد أو أمر الشراء المرجعي (اختياري).',
      ),
      PresetField(
        key: 'sales_rep',
        labelAr: 'مندوب المبيعات',
        target: 'invoice',
        fieldType: 'text',
        required: true,
        helpAr: 'اسم المندوب المسؤول عن البيع — يُستخدم في تقارير '
            'العمولة.',
      ),
      PresetField(
        key: 'payment_terms',
        labelAr: 'شروط الدفع',
        target: 'customer',
        fieldType: 'select',
        options: <String>[
          'نقداً',
          'آجل 15 يوم',
          'آجل 30 يوم',
          'آجل 60 يوم',
          'دفعات',
        ],
        helpAr: 'الشرط الافتراضي لسداد هذا العميل.',
      ),
      PresetField(
        key: 'delivery_zone',
        labelAr: 'منطقة التوصيل',
        target: 'customer',
        fieldType: 'text',
        helpAr: 'منطقة أو خط سير التوصيل (للتوزيع).',
      ),
      PresetField(
        key: 'pack_size',
        labelAr: 'حجم العبوة',
        target: 'item',
        fieldType: 'text',
        helpAr: 'مثال: كرتون 12 حبة — يُسهّل البيع بالجملة.',
      ),
    ],
    suggestedSettings: <String, String>{
      'allow_line_discount': 'true',
      'allow_invoice_discount': 'true',
      'credit_limit_warning': 'true',
    },
    notesAr: 'كل الوحدات مفعّلة — النشاط التجاري يستخدم المخزون '
        'والمشتريات بالكامل.'
        '\n'
        'لا يُعدّل القالب الضرائب ولا العملة الأساسية ولا دليل '
        'الحسابات.',
  ),
  ActivityPreset(
    key: 'service_office',
    nameAr: 'خدمي ومكاتب واستشارات',
    summaryAr: 'مكتب أو مركز استشارات: خدمات بلا مخزون، مدد تنفيذ، '
        'ومسؤول متابعة.',
    icon: 'business_center',
    labels: <String, String>{
      'term_customer': 'العميل',
      'term_supplier': 'المورد',
      'term_item': 'الخدمة',
      'term_invoice': 'فاتورة الخدمة',
      'term_branch': 'المكتب',
      'term_cost_center': 'مركز التكلفة',
      'term_payment': 'سند القبض',
      'term_warehouse': 'المستودع',
    },
    disabledModules: <String>[
      'purchasing',
      '/inventory',
      '/inventory/item-card',
      '/products',
      '/categories',
      '/pos',
      '/pos/receipts',
      '/purchase-orders',
      '/purchase/grn',
      '/purchase/matching',
      '/returns/purchases',
      '/returns/sales',
      '/sales/deliveries',
      '/sales/picking',
      '/sales/shipping',
      '/manufacturing',
    ],
    highlightedModules: <String>[
      'sales',
      'partners',
      'reports',
    ],
    customFields: <PresetField>[
      PresetField(
        key: 'service_type',
        labelAr: 'نوع الخدمة',
        target: 'item',
        fieldType: 'select',
        required: true,
        options: <String>[
          'استشارة',
          'تدقيق',
          'تصميم',
          'برمجة',
          'تدريب',
          'صيانة',
        ],
        helpAr: 'تصنيف الخدمة — يغذّي تقارير الإيراد حسب النوع.',
      ),
      PresetField(
        key: 'delivery_duration',
        labelAr: 'مدة التنفيذ',
        target: 'invoice',
        fieldType: 'text',
        helpAr: 'مثال: 14 يوم عمل من تاريخ التوقيع.',
      ),
      PresetField(
        key: 'follow_up_owner',
        labelAr: 'مسؤول المتابعة',
        target: 'invoice',
        fieldType: 'text',
        required: true,
        helpAr: 'الموظف المسؤول عن متابعة تنفيذ الخدمة.',
      ),
      PresetField(
        key: 'contract_number',
        labelAr: 'رقم العقد',
        target: 'customer',
        fieldType: 'text',
        helpAr: 'رقم العقد أو أمر الشراء الصادر من العميل.',
      ),
      PresetField(
        key: 'deliverable_note',
        labelAr: 'المُخرَج المتوقّع',
        target: 'invoice',
        fieldType: 'textarea',
        helpAr: 'وصف التسليم: تقرير، نظام، تصميم…',
      ),
    ],
    suggestedSettings: <String, String>{
      'allow_line_discount': 'true',
      'allow_negative_stock': 'false',
      'min_stock_alert': 'false',
    },
    notesAr: 'شاشات المخزون ونقطة البيع ومشتريات البضاعة تُخفى في '
        'هذا القالب.'
        '\n'
        'الفواتير والخدمات تعمل كالمعتاد — الإخفاء تنظيمي لا '
        'يمنع الصلاحيات.'
        '\n'
        'لا يُعدّل القالب الضرائب ولا العملة الأساسية ولا دليل '
        'الحسابات.',
  ),
  ActivityPreset(
    key: 'clinic_veterinary',
    nameAr: 'عيادات ومراكز طبية وبيطرية',
    summaryAr: 'عيادة أو مركز: ملف مريض/حيوان، تشخيص وجرعة، ومسؤول '
        'حالة.',
    icon: 'medical_services',
    labels: <String, String>{
      'term_customer': 'المريض / المالك',
      'term_supplier': 'المورّد',
      'term_item': 'الخدمة / الدواء',
      'term_invoice': 'فاتورة العلاج',
      'term_branch': 'العيادة',
      'term_cost_center': 'مركز العلاج',
      'term_payment': 'سند القبض',
      'term_warehouse': 'مخزن الأدوية',
    },
    disabledModules: <String>[
      '/manufacturing',
      '/purchase/matching',
      '/sales/quotes',
      '/sales/orders',
    ],
    highlightedModules: <String>[
      'sales',
      'partners',
      'purchasing',
      'reports',
    ],
    customFields: <PresetField>[
      PresetField(
        key: 'medical_file_number',
        labelAr: 'رقم الملف / الحيوان',
        target: 'customer',
        fieldType: 'text',
        required: true,
        helpAr: 'رقم الملف الطبي أو رقم/اسم الحيوان المرتبط بالمالك.',
      ),
      PresetField(
        key: 'diagnosis',
        labelAr: 'التشخيص',
        target: 'invoice',
        fieldType: 'textarea',
        helpAr: 'التشخيص المسجّل في هذه الزيارة.',
      ),
      PresetField(
        key: 'dosage',
        labelAr: 'الجرعة',
        target: 'invoice',
        fieldType: 'text',
        helpAr: 'مثال: 2 مل مرتين يومياً لمدة 5 أيام.',
      ),
      PresetField(
        key: 'attending_staff',
        labelAr: 'المسؤول / الطبيب',
        target: 'invoice',
        fieldType: 'text',
        required: true,
        helpAr: 'الطبيب أو الفنّي المسؤول عن الحالة.',
      ),
      PresetField(
        key: 'next_visit',
        labelAr: 'الزيارة القادمة',
        target: 'invoice',
        fieldType: 'date',
        helpAr: 'موعد المراجعة أو الجرعة التالية.',
      ),
      PresetField(
        key: 'species_breed',
        labelAr: 'النوع / السلالة',
        target: 'item',
        fieldType: 'text',
        helpAr: 'للعيادات البيطرية: نوع الحيوان أو سلالته.',
      ),
    ],
    suggestedSettings: <String, String>{
      'enable_expiry_tracking': 'true',
      'enable_batch_tracking': 'true',
      'min_stock_alert': 'true',
    },
    notesAr: 'تتبّع الصلاحية والدفعات مقترح لأن الأدوية تحتاجه.'
        '\n'
        'عروض الأسعار وأوامر البيع تُخفى — الفاتورة المباشرة '
        'تكفي في العيادة.'
        '\n'
        'لا يُعدّل القالب الضرائب ولا العملة الأساسية ولا دليل '
        'الحسابات.',
  ),
  ActivityPreset(
    key: 'farm_cost_centers',
    nameAr: 'مزارع ومشاريع وعنابر',
    summaryAr: 'مزرعة أو مشروع دواجن/مواشٍ: عنبر وفوج، أوزان وأعداد، '
        'ومركز تكلفة.',
    icon: 'agriculture',
    labels: <String, String>{
      'term_customer': 'العميل / المشتري',
      'term_supplier': 'المورّد',
      'term_item': 'الصنف / البيان',
      'term_invoice': 'الفاتورة',
      'term_branch': 'المزرعة',
      'term_cost_center': 'العنبر',
      'term_payment': 'سند القبض',
      'term_warehouse': 'مخزن الأعلاف',
    },
    disabledModules: <String>[
      '/pos',
      '/pos/receipts',
      '/sales/quotes',
      '/manufacturing/boms',
    ],
    highlightedModules: <String>[
      'purchasing',
      'partners',
      'reports',
      'assets_hr',
    ],
    customFields: <PresetField>[
      PresetField(
        key: 'barn_number',
        labelAr: 'العنبر / الفوج',
        target: 'invoice',
        fieldType: 'text',
        required: true,
        helpAr: 'رقم العنبر أو اسم الفوج الذي خرجت منه الكمية.',
      ),
      PresetField(
        key: 'item_category_note',
        labelAr: 'نوع الصنف / البيان',
        target: 'item',
        fieldType: 'select',
        options: <String>[
          'دواجن حية',
          'لحوم',
          'بيض',
          'أعلاف',
          'أدوية بيطرية',
          'خدمات',
        ],
        helpAr: 'تصنيف البيان — يغذّي تقارير الإنتاج والتكلفة.',
      ),
      PresetField(
        key: 'weight_kg',
        labelAr: 'الوزن (كغ)',
        target: 'invoice',
        fieldType: 'number',
        helpAr: 'الوزن الصافي للكمية المباعة أو المستلمة.',
      ),
      PresetField(
        key: 'head_count',
        labelAr: 'العدد',
        target: 'invoice',
        fieldType: 'number',
        helpAr: 'عدد الرؤوس أو الطيور — أساس التسعير في المزارع.',
      ),
      PresetField(
        key: 'batch_flock',
        labelAr: 'رقم الفوج',
        target: 'customer',
        fieldType: 'text',
        helpAr: 'الفوج المرتبط بالعميل أو العقد السنوي.',
      ),
      PresetField(
        key: 'feed_consumption',
        labelAr: 'استهلاك العلف',
        target: 'cost_center',
        fieldType: 'number',
        helpAr: 'كمية العلف المستهلكة في الدورة — لحساب معامل '
            'التحويل.',
      ),
    ],
    suggestedSettings: <String, String>{
      'allow_negative_stock': 'false',
      'min_stock_alert': 'true',
      'cost_center_required': 'true',
    },
    notesAr: 'مركز التكلفة مقترح إلزامياً: كل عنبر مركز تكلفة لفصل '
        'تكلفة الدورة.'
        '\n'
        'نقطة البيع تُخفى — البيع في المزارع غالباً بالعقد أو '
        'الفاتورة.'
        '\n'
        'لا يُعدّل القالب الضرائب ولا العملة الأساسية ولا دليل '
        'الحسابات.',
  ),
];
