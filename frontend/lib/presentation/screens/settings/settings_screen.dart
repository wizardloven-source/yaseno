// ============================================================================
// شاشة الإعدادات — 12 تبويباً + بحث فوري + شريط حفظ موحّد
// ============================================================================
// المعمارية:
//   • كل التبويبات تعدّل «مسودة» محلية (_adv / _company) ولا تحفظ شيئاً.
//   • شريط الإجراءات السفلي هو الوحيد الذي يحفظ:
//       - «حفظ كافة الإعدادات»  → PUT /api/settings مرة واحدة (كل التبويبات).
//       - «إلغاء التغييرات»    → استرجاع آخر قيم محمّلة من الخادم.
//   • لا يُسمح بالمغادرة أو بإعادة التحميل مع وجود تغييرات غير محفوظة:
//       PopScope + حوار تأكيد (يحترم مفتاح ui_confirm_before_close).
//   • الحفظ يرسل:
//       advanced  : ~120 مفتاحاً مسطّحاً (واجهة/أمان/محاسبة/فواتير/مخزون/ضرائب/طباعة/AI)
//       company_* : هوية المنشأة (مفاتيح مسطّحة يقبلها UpdateAllSettingsRequest)
//       ui        : المظهر واللغة (متوافق مع ThemeProvider)
//   • التحقق قبل الإرسال: Form + validators + فحص رقمي مسمّى، ولا استبدال صامت
//     لأي قيمة غير صالحة — يُوقف الحفظ ويُبرز الحقول المخالفة باسمها.
//   • تفضيلات المظهر (حجم الخط/الحركات/اللغة) تُطبَّق فوراً على هذا الجهاز
//     عبر ThemeProvider وتُحفظ أيضاً في الخادم لتبقى مع المستخدم.
//   • تبويب «المساعد الذكي» يقرأ الحالة الحيّة من /api/ai/status فقط للعرض؛
//     الاتصال/قطع الاتصال إجراءات لا تُحفظ، أما مفاتيح السياسة فتُحفظ مع البقية.
//   • المفاتيح المحفوظة التي لا يستهلكها أي مكوّن بعد تُوسم صراحةً بـ
//     «محفوظ — غير مؤثر» وتُعطَّل، بدل إيهام المستخدم بأنها فعّالة.
//   • البحث الفوري يغطي كل التبويبات، ويمكن حصره في التبويب المعروض
//     عبر شريحة «داخل «التبويب الحالي» فقط» أعلى قائمة النتائج.
//   • الصلاحيات: كل زر حسّاس (النسخ/الاستعادة/الحفظ) يتحقق من دور المستخدم
//     وصلاحياته قبل التفعيل، مع بيان السبب في التلميح/الملاحظة — والخادم يبقى
//     هو الفارض النهائي.
//   • الألوان تُقرأ حصراً من نظام الثيم (AppColors.*For(context)) لتعمل
//     الواجهة في الوضعين الفاتح والداكن دون أي لون ثابت.
// ============================================================================

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:decimal/decimal.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../../data/models/ai/ai_models.dart';
import '../../../models/invoicing/invoice_model.dart';
import '../../../services/ai_service.dart';
import '../../../services/api_client.dart';
import '../../../services/api_service.dart';
import '../../../services/branding_store.dart';
import '../../../services/module_visibility.dart';
import '../../../services/onboarding_service.dart';
import '../../../services/pdf_invoice_service.dart';
import '../../../services/print_dispatch.dart';
import '../../../services/preset_service.dart';
import '../../../services/system_update_service.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../utils/currency_helper.dart';
import '../../../utils/error_utils.dart';
import '../../providers/auth_provider.dart';
import '../../providers/theme_provider.dart';
import '../../widgets/app_dialog.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/empty_state.dart';

/// فهارس التبويبات — مرجع واحد يمنع أخطاء الأرقام الصريحة.
abstract final class TabIdx {
  static const int company = 0;
  static const int appearance = 1;
  static const int accounting = 2;
  static const int invoicing = 3;
  static const int inventory = 4;
  static const int tax = 5;
  static const int printing = 6;
  static const int security = 7;
  static const int backup = 8;
  static const int ai = 9;
  static const int update = 10;
  static const int preset = 11;
  static const int count = 12;
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with SingleTickerProviderStateMixin {
  final ApiService _api = ApiService();

  // ─── حالة الشاشة ────────────────────────────────────────────────────────
  bool _isLoading = true;
  String? _error;
  bool _isSaving = false;
  bool _dirty = false;
  int _draftVersion = 0;
  int _tierVersion = 0;
  late TabController _tabCtrl;

  /// البحث الفوري في أسماء الحقول العربية ومفاتيحها الإنجليزية.
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  String _query = '';

  /// حصر نتائج البحث في التبويب المعروض حالياً (تصفية داخل التبويب).
  bool _searchCurrentTabOnly = false;

  /// المستودعات (من جدول sites) لاختيار المستودع الافتراضي الحقيقي.
  List<Map<String, dynamic>> _warehouses = <Map<String, dynamic>>[];
  bool _warehousesLoading = false;

  /// الطابعات المتاحة من النظام (لاختيار الطابعة الافتراضية).
  List<String> _printers = <String>[];
  bool _printersLoading = false;
  String? _printersError;

  /// عملية طباعة/معاينة جارية.
  bool _trialBusy = false;

  /// إزاحة التمرير لكل تبويب — تُحفظ عند تبديل التبويبات.
  final Map<int, double> _tabOffsets = <int, double>{};
  final Map<int, ScrollController> _scrollControllers =
      <int, ScrollController>{};
  int _lastTabIndex = 0;

  /// التحقق قبل الحفظ.
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  /// المسودة القابلة للتعديل لكل المفاتيح المسطّحة.
  Map<String, dynamic> _adv = <String, dynamic>{};

  /// نسخة مرجعية لآخر قيم محمّلة (لإعادة التعيين).
  Map<String, dynamic> _advOriginal = <String, dynamic>{};

  /// هوية المنشأة (مفاتيح مسطّحة في جذر طلب الحفظ).
  Map<String, dynamic> _company = <String, dynamic>{};
  Map<String, dynamic> _companyOriginal = <String, dynamic>{};

  int _fiscalMonth = 1;
  bool _multiCurrency = false;

  List<Map<String, dynamic>> _accounts = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _currencies = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _tiers = <Map<String, dynamic>>[];

  // ─── النسخ الاحتياطي والصيانة ────────────────────────────────────────────
  bool _backupBusy = false;
  Map<String, dynamic>? _backupInfo;
  List<Map<String, dynamic>> _backups = <Map<String, dynamic>>[];
  bool _backupsLoading = false;
  bool _maintenanceLoading = false;
  Map<String, dynamic> _maintenance = <String, dynamic>{};
  final TextEditingController _restoreFilenameCtrl = TextEditingController();
  bool _restoreBusy = false;

  // ─── مزامنة Google Drive ────────────────────────────────────────────────
  Map<String, dynamic> _googleSync = <String, dynamic>{};
  /// حالة المزامنة المحفوظة آخر مرة — لكشف التغيير قبل الحفظ.
  bool _googleSyncSaved = false;
  bool _googleBusy = false;

  // ─── المساعد الذكي (AI / OpenCode) ──────────────────────────────────────
  /// حالة الاتصال الحيّة كما يعيدها الخادم (لا تُحفظ، للعرض فقط).
  AiStatus _aiStatus = AiStatus.initial;

  /// النماذج المتاحة بعد تطبيق سياسة المجاني/المدفوع.
  List<AiModel> _aiModels = <AiModel>[];

  /// حالة الفحص الجاري (نقطة الاتصال أو تحديث القائمة).
  bool _aiChecking = false;

  /// حالة إجراء الاتصال الجاري (زر «اتصال»).
  bool _aiConnecting = false;

  /// رسالة خطأ محلية إن فشل الاتصال اليدوي.
  String _aiError = '';

  /// مزوّدات الذكاء الاصطناعي كما يعيدها الخادم (لكل مزوّد: العائلة وشكل
  /// الواجهة وحالة المفتاح والنشاط).
  List<AiProviderInfo> _aiProviders = <AiProviderInfo>[];

  /// مؤشر تحميل قائمة المزوّدين.
  bool _aiProvidersLoading = false;

  /// حقل المفتاح الجديد — لا يُحفظ في مسودة الإعدادات أبداً؛ يُرسل مباشرة
  /// إلى المخزن الآمن في الخادم عند الضغط على «حفظ إعداد المزوّد».
  final TextEditingController _aiKeyCtrl = TextEditingController();

  /// طلب مسح المفتاح المحفوظ (يُرسل مع الحفظ ثم يُصفَّر).
  bool _aiKeyClear = false;

  /// إجراء مزوّد جارٍ (حفظ أو اختبار) — يمنع الضغط المزدوج.
  bool _aiProviderBusy = false;

  /// نتيجة آخر اختبار اتصال (كما أعادها الخادم) والمعرّف الذي اختُبر.
  Map<String, dynamic> _aiTestReport = <String, dynamic>{};
  String _aiTestTarget = '';

  // ─── تحديثات النظام والإصدار ─────────────────────────────────────────────
  /// خدمة التحديث (تنقّل بين نقطة النهاية والخادم المحلي).
  final SystemUpdateService _updater = SystemUpdateService();

  /// معلومات الإصدار الحالي كما يعيدها الخادم.
  Map<String, dynamic> _sysVersion = <String, dynamic>{};
  bool _sysVersionLoading = false;

  /// إصدار التطبيق الحقيقي بدل رقم ثابت في الواجهة.
  String get _appVersionLabel {
    final version = '${_sysVersion['app_version'] ?? ''}'.trim();
    if (version.isEmpty || version == 'null' || version == '—') {
      return _sysVersionLoading ? 'جارٍ القراءة…' : 'غير معروف';
    }
    return version;
  }

  /// نتيجة آخر فحص للتحديثات (null = لم يُفحص بعد).
  Map<String, dynamic>? _sysCheck;

  /// مؤشرات الانشغال: فحص / تثبيت من الإنترنت / تثبيت من ملف محلي.
  bool _sysChecking = false;
  bool _sysApplying = false;
  bool _sysLocalApplying = false;

  /// مسار الحزمة المختارة من الجهاز (يُرفع عند الضغط على «تثبيت»).
  String? _sysLocalPath;
  String? _sysLocalName;

  /// بصمة SHA256 المدخلة يدوياً للحزمة المحلية (اختيارية).
  String _sysLocalSha = '';

  /// سجل آخر التحديثات المطبّقة.
  List<Map<String, dynamic>> _sysHistory = <Map<String, dynamic>>[];

  // ─── قالب النشاط الجاهز (Client Setup Presets) ───────────────────────────
  /// القوالب الأربعة كما يجلبها الخادم (أو النسخة المحليّة عند انقطاعه).
  List<ActivityPreset> _presets = <ActivityPreset>[];

  /// مؤشر تحميل القوالب.
  bool _presetsLoading = false;

  /// القالب المختار حالياً (مفتاح) — لا يُطبَّق إلا بالمعاينة ثم الحفظ.
  String _presetSelected = '';

  /// مسودة المعاينة الحالية (null = لا معاينة بعد).
  PresetDraft? _presetDraft;

  /// مؤشر بناء المعاينة.
  bool _presetBusy = false;

  // ════════════════════════════════════════════════════════════════════════
  // القيم الافتراضية — لا تُغيّر أسماء المفاتيح (عقد مع الواجهة الخلفية)
  // ════════════════════════════════════════════════════════════════════════
  /// الحدود الرقمية لكل مفتاح + اسم عربي مقروء لرسالة الخطأ.
  static const Map<String, ({double min, double max, String label})>
      _numericRules = <String, ({double min, double max, String label})>{
    'ui_auto_save_interval': (min: 5, max: 3600, label: 'مهلة الحفظ التلقائي'),
    'sec_password_min_length': (min: 6, max: 64, label: 'أقل طول لكلمة المرور'),
    'sec_session_timeout_minutes': (min: 5, max: 1440, label: 'مهلة الجلسة'),
    'sec_max_login_attempts': (min: 1, max: 20, label: 'محاولات الدخول'),
    'accounting_decimals': (min: 0, max: 4, label: 'عدد الخانات العشرية'),
    'inv_start_number': (min: 1, max: 1000000, label: 'رقم بداية الفواتير'),
    'quote_start_number': (min: 1, max: 1000000, label: 'رقم بداية عروض الأسعار'),
    'pay_start_number': (min: 1, max: 1000000, label: 'رقم بداية السندات'),
    'max_discount_percent': (min: 0, max: 100, label: 'أقصى نسبة خصم'),
    'tax_default_rate': (min: 0, max: 100, label: 'نسبة الضريبة الافتراضية'),
    'print_copies': (min: 1, max: 20, label: 'عدد النسخ المطبوعة'),
    'ai_temperature': (min: 0, max: 2, label: 'درجة إبداع المساعد'),
    'ai_max_history': (min: 0, max: 50, label: 'حدود سجل المحادثة'),
    'sys_update_keep_backups': (min: 0, max: 20, label: 'عدد النسخ المحفوظة'),
  };

  /// المفاتيح التي لا يستهلكها أي مكوّن بعد (لا واجهة ولا خلفية).
  /// تُوسم «محفوظ — غير مؤثر» وتُعطَّل كي لا تُوهم المستخدم.
  static const Set<String> _inertKeys = <String>{
    'ui_sidebar_collapsed',
    'ui_show_tooltips',
    'ui_language',
    'ui_auto_save_interval',
    'sec_require_strong_password',
    'sec_password_min_length',
    'sec_session_timeout_minutes',
    'sec_max_login_attempts',
    'sec_audit_log_enabled',
    'inv_prefix',
    'inv_start_number',
    'quote_prefix',
    'quote_start_number',
    'pay_prefix',
    'pay_start_number',
    'allow_price_edit_invoice',
    'allow_price_edit_pos',
    'inventory_valuation_method',
    'pos_quick_barcode',
  };

  static const Map<String, dynamic> _defaults = <String, dynamic>{
    // ─── الواجهة ───
    'ui_theme': 'system',
    'ui_language': 'ar',
    'ui_font_scale': '1.0',
    'ui_font_family': 'Cairo',
    'ui_animation_speed': '1',
    'ui_sidebar_collapsed': 'false',
    'ui_show_tooltips': 'true',
    'ui_animations_enabled': 'true',
    'ui_confirm_before_close': 'true',
    'ui_auto_save_interval': '30',
    // ─── مظهر الطباعة والاختصارات ───
    'print_printer_name': '',
    // ─── الأمان والجلسات ───
    'sec_require_strong_password': 'true',
    'sec_password_min_length': '8',
    'sec_session_timeout_minutes': '60',
    'sec_max_login_attempts': '5',
    'sec_audit_log_enabled': 'true',
    // ─── المحاسبة والعملات ───
    'accounting_base_currency': 'USD',
    'accounting_decimals': '2',
    'acc_cash_account': '',
    'acc_sales_account': '',
    'acc_purchases_account': '',
    'acc_inventory_account': '',
    'acc_customers_account': '',
    'acc_suppliers_account': '',
    'acc_retained_earnings_account': '',
    'acc_fx_diff_account': '',
    'auto_post_invoices': 'false',
    'auto_post_vouchers': 'false',
    'block_edit_posted': 'true',
    'cost_center_required': 'false',
    // ─── الفواتير والمبيعات ونقاط البيع ───
    'inv_prefix': 'INV-',
    'inv_start_number': '1',
    'quote_prefix': 'QT-',
    'quote_start_number': '1',
    'pay_prefix': 'PAY-',
    'pay_start_number': '1',
    'default_payment_type': 'cash',
    'allow_price_edit_invoice': 'true',
    'allow_price_edit_pos': 'false',
    'allow_line_discount': 'true',
    'allow_invoice_discount': 'true',
    'max_discount_percent': '0',
    'pos_quick_barcode': 'true',
    'credit_limit_warning': 'true',
    // ─── المخزون والمشتريات ───
    'inventory_valuation_method': 'weighted_average',
    'allow_negative_stock': 'false',
    'min_stock_alert': 'true',
    'enable_expiry_tracking': 'false',
    'enable_batch_tracking': 'false',
    'default_warehouse_id': '',
    // ─── الضرائب ───
    'tax_enabled': 'true',
    'tax_default_rate': '15',
    'tax_inclusive_pricing': 'false',
    'tax_tiers': <dynamic>[],
    // ─── الطباعة والقوالب والتسميات ───
    'print_paper_size': 'A4',
    'print_show_logo': 'true',
    'print_show_tax_number': 'true',
    'print_show_barcode': 'false',
    'print_show_signature': 'false',
    'print_footer_text': '',
    'print_copies': '1',
    'term_customer': 'العميل',
    'term_supplier': 'المورد',
    'term_invoice': 'فاتورة',
    'term_item': 'صنف',
    // ─── مفاتيح مسطّحة في جذر الطلب ───
    'multi_currency_enabled': 'false',
    // ─── النسخ الاحتياطي السحابي ───
    'google_sync_enabled': 'false',
    // ─── المساعد الذكي (AI / OpenCode) ───
    // السياسة الافتراضية: مجاني حصراً + مسودات فقط (لا ترحيل تلقائي).
    'ai_enabled': 'true',
    'ai_provider_id': 'opencode',
    'ai_default_model': '',
    'ai_binary_path': '',
    'ai_server_url': 'http://127.0.0.1:4096',
    'ai_free_models_only': 'true',
    'ai_paid_models_enabled': 'false',
    'ai_draft_only_mode': 'true',
    'ai_auto_connect': 'true',
    'ai_share_customers': 'true',
    'ai_share_items': 'true',
    'ai_share_accounts': 'true',
    'ai_share_balances': 'false',
    'ai_temperature': '0.15',
    'ai_max_history': '6',
    // ─── تحديثات النظام والإصدار (Safe Update Manager) ───
    // لا رابط مُدخل مسبقاً: النظام يبقى «غير متصل» حتى يضيف العميل رابطه.
    // التحديث لا يمسّ data/ ولا backups/ ولا المرفقات ولا الإعدادات المحلية.
    'sys_update_manifest_url': '',
    'sys_update_auto_check': 'true',
    'sys_update_channel': 'stable',
    'sys_update_allow_prerelease': 'false',
    'sys_update_keep_backups': '5',
    'sys_update_last_checked_at': '',
    'sys_update_last_version': '',
    // ─── قالب النشاط الجاهز (Client Setup Presets) ───
    // هذه المفاتيح تُعدّل كمسودة فقط، والحفظ بالزرّ الواحد أسفل الشاشة.
    // القالب لا يمسّ الضرائب ولا العملة ولا دليل الحسابات ولا الترقيم
    // ولا هوية المنشأة — كلها محميّة في الخادم والواجهة معاً.
    'preset_active': '',
    'preset_custom_fields': <dynamic>[],
    'preset_disabled_modules': <dynamic>[],
    'preset_applied_at': '',
  };

  static const List<String> _companyKeys = <String>[
    'company_name',
    'company_name_en',
    'company_activity',
    'tax_number',
    'commercial_registration',
    'company_phone',
    'company_phone2',
    'company_email',
    'company_website',
    'company_address',
    'company_city',
    'company_country',
    'company_logo',
  ];

  static const List<String> _numericKeys = <String>[
    'ui_auto_save_interval',
    'sec_password_min_length',
    'sec_session_timeout_minutes',
    'sec_max_login_attempts',
    'accounting_decimals',
    'inv_start_number',
    'quote_start_number',
    'pay_start_number',
    'max_discount_percent',
    'tax_default_rate',
    'print_copies',
    'ai_temperature',
    'ai_max_history',
    'sys_update_keep_backups',
  ];

  // ════════════════════════════════════════════════════════════════════════
  // دورة الحياة
  // ════════════════════════════════════════════════════════════════════════
  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: TabIdx.count, vsync: this);
    _tabCtrl.addListener(_onTabChanged);
    _loadAccounts();
    _loadWarehouses();
    _loadBackups();
    _loadMaintenanceInfo();
    _loadGoogleSync();
    _loadAiStatus();
    _loadAiProviders();
    _loadSystemVersion();
    _loadPrinters();
    // القوالب تُحمَّل بعد وصول الإعدادات كي تُحسب المعاينة مقابل قيم حقيقية.
    _loadAll().whenComplete(() {
      if (mounted) _loadPresets();
    });
  }

  @override
  void dispose() {
    _tabCtrl.removeListener(_onTabChanged);
    _tabCtrl.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _restoreFilenameCtrl.dispose();
    _aiKeyCtrl.dispose();
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    _scrollControllers.clear();
    super.dispose();
  }

  /// يحفظ إزاحة التمرير للتبويب قبل مغادرته.
  void _onTabChanged() {
    if (_tabCtrl.indexIsChanging) return;
    final from = _lastTabIndex;
    final to = _tabCtrl.index;
    if (from == to) return;
    final controller = _scrollFor(from);
    if (controller.hasClients) _tabOffsets[from] = controller.offset;
    _lastTabIndex = to;
    if (_query.isNotEmpty) {
      setState(() {
        _query = '';
        _searchCurrentTabOnly = false;
      });
      _searchCtrl.clear();
    }
  }

  /// متحكّم تمرير ثابت لكل تبويب (يحفظ الموضع عند التبديل بينها).
  ScrollController _scrollFor(int index) {
    return _scrollControllers.putIfAbsent(index, ScrollController.new);
  }

  // ════════════════════════════════════════════════════════════════════════
  // التحميل
  // ════════════════════════════════════════════════════════════════════════
  Future<void> _loadAll({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final response = await _api.getSettings();
      final raw = response['data'] ?? response;
      final map = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};

      // ─── المفاتيح المسطّحة (المتقدمة) ───
      final advRaw = map['advanced'];
      final adv = advRaw is Map
          ? Map<String, dynamic>.from(advRaw)
          : <String, dynamic>{};
      for (final entry in _defaults.entries) {
        adv.putIfAbsent(entry.key, () => entry.value);
      }
      _adv = adv;
      _advOriginal = Map<String, dynamic>.from(adv);

      // ─── هوية المنشأة ───
      _company = <String, dynamic>{
        for (final key in _companyKeys) key: '${map[key] ?? ''}',
      };
      _companyOriginal = Map<String, dynamic>.from(_company);
      _fiscalMonth = int.tryParse('${map['fiscal_year_start_month'] ?? 1}') ?? 1;
      _multiCurrency = map['multi_currency_enabled'] == true ||
          '${map['multi_currency_enabled']}' == 'true';
      _adv['multi_currency_enabled'] = _multiCurrency ? 'true' : 'false';
      _advOriginal['multi_currency_enabled'] = _adv['multi_currency_enabled'];

      // ─── الشرائح الضريبية ───
      _tiers = _readTiers(_adv['tax_tiers']);

      // ─── المظهر ───
      final theme = _s('ui_theme', fallback: 'system');
      if (mounted) {
        final themeProvider = context.read<ThemeProvider>();
        await themeProvider.setMode(theme);
        // حجم الخط/العائلة/الحركات محفوظة أيضاً على الخادم لتبقى مع المستخدم
        // على أي جهاز — تُطبَّق هنا فقط إن اختلفت عن القيمة المحليّة.
        final fontScale = double.tryParse(_s('ui_font_scale'));
        if (fontScale != null && fontScale != themeProvider.fontScale) {
          await themeProvider.setFontScale(fontScale);
        }
        final fontFamily = _s('ui_font_family');
        if (fontFamily.isNotEmpty && fontFamily != themeProvider.fontFamily) {
          await themeProvider.setFontFamily(fontFamily);
        }
        final animations = _b('ui_animations_enabled', fallback: true);
        if (animations != themeProvider.animationsEnabled) {
          await themeProvider.setAnimationsEnabled(animations);
        }
        final speed = int.tryParse(_s('ui_animation_speed'));
        if (speed != null && speed != themeProvider.animationSpeed) {
          await themeProvider.setAnimationSpeed(speed);
        }
        // التباين العالي راية مستقلة عن `ThemeMode`؛ يُزامَن هنا كي لا يظهر
        // المفتاح مفعّلاً بينما العرض ما زال عادياً (أو العكس) بعد فتح الشاشة.
        final highContrast = _b('ui_high_contrast', fallback: false);
        if (highContrast != themeProvider.highContrast) {
          await themeProvider.setHighContrast(highContrast);
        }
      }

      await CurrencyHelper.load();
      _currencies = CurrencyHelper.currencies;

      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = null;
        _dirty = false;
        _draftVersion++;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _loadAccounts() async {
    try {
      final res = await _api.get(
        'accounts',
        queryParameters: <String, dynamic>{'include_inactive': false},
      );
      dynamic raw = res['accounts'];
      if (raw is! List) {
        final data = res['data'];
        raw = data is Map ? data['accounts'] : (data is List ? data : const []);
      }
      if (raw is! List) return;
      final list = <Map<String, dynamic>>[];
      for (final item in raw) {
        if (item is Map) {
          final code = '${item['code'] ?? ''}'.trim();
          if (code.isEmpty) continue;
          list.add(<String, dynamic>{
            'code': code,
            'name': '${item['name'] ?? ''}'.trim(),
          });
        }
      }
      list.sort((a, b) => '${a['code']}'.compareTo('${b['code']}'));
      if (!mounted) return;
      setState(() => _accounts = list);
    } catch (_) {
      // تعذّر جلب دليل الحسابات لا يجب أن يمنع فتح الإعدادات.
    }
  }

  List<Map<String, dynamic>> _readTiers(dynamic raw) {
    dynamic source = raw;
    if (source is String) {
      final text = source.trim();
      if (text.isEmpty) return <Map<String, dynamic>>[];
      try {
        source = jsonDecode(text);
      } catch (_) {
        return <Map<String, dynamic>>[];
      }
    }
    if (source is! List) return <Map<String, dynamic>>[];
    final out = <Map<String, dynamic>>[];
    for (final item in source) {
      if (item is Map) {
        out.add(<String, dynamic>{
          'name': '${item['name'] ?? ''}',
          'rate': '${item['rate'] ?? ''}',
        });
      }
    }
    return out;
  }

  /// المستودعات تأتي من جدول المواقع (sites) — لا توجد نقطة نهاية /warehouses.
  Future<void> _loadWarehouses() async {
    if (!mounted) return;
    setState(() => _warehousesLoading = true);
    try {
      final sites = await _api.getSites();
      if (!mounted) return;
      setState(() {
        _warehouses = sites;
        _warehousesLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _warehousesLoading = false);
    }
  }

  /// الطابعات المتاحة على جهاز المستخدم (لا على الخادم) عبر حزمة printing.
  Future<void> _loadPrinters() async {
    if (!mounted) return;
    setState(() {
      _printersLoading = true;
      _printersError = null;
    });
    try {
      final list = await Printing.listPrinters();
      if (!mounted) return;
      final names = list
          .where((p) => p.isAvailable)
          .map((p) => p.name.trim())
          .where((n) => n.isNotEmpty)
          .toList()
        ..sort();
      setState(() {
        _printers = names;
        _printersLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _printersLoading = false;
        _printersError = ErrorUtils.sanitize(e);
      });
    }
  }

  /// فتح حوار اختيار الطابعة الافتراضية من قائمة النظام.
  Future<void> _pickPrinter() async {
    if (_printers.isEmpty) await _loadPrinters();
    if (!mounted) return;
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('اختيار الطابعة الافتراضية'),
          content: SizedBox(
            width: 380,
            child: _printersLoading
                ? const SizedBox(
                    height: 80,
                    child: Center(child: CircularProgressIndicator()),
                  )
                : _printersError != null
                    ? Text(
                        'تعذّر قراءة قائمة الطابعات: $_printersError',
                        style: TextStyle(color: AppColors.dangerFor(ctx)),
                      )
                    : _printers.isEmpty
                        ? Text(
                            'لا توجد طابعات متاحة على هذا الجهاز. '
                            'ثبّت الطابعة في النظام ثم أعد المحاولة.',
                            style: TextStyle(
                              color: AppColors.textMutedFor(ctx),
                            ),
                          )
                        : RadioGroup<String>(
                            groupValue: _s('print_printer_name'),
                            onChanged: (v) => Navigator.of(ctx).pop(v),
                            child: ListView(
                              shrinkWrap: true,
                              children: <Widget>[
                                for (final name in _printers)
                                  RadioListTile<String>(
                                    dense: true,
                                    value: name,
                                    title: Text(name),
                                  ),
                              ],
                            ),
                          ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('إلغاء'),
            ),
            TextButton(
              onPressed: () {
                _loadPrinters();
                Navigator.of(ctx).pop();
              },
              child: const Text('إعادة القراءة'),
            ),
          ],
        );
      },
    );
    if (chosen != null && mounted) {
      _setLive('print_printer_name', chosen);
    }
  }

  /// معاينة تجريبية: يبني فاتورة نموذجية بنفس خيارات الطباعة الحالية.
  Future<void> _previewTrialPdf() async {
    setState(() => _trialBusy = true);
    try {
      final bytes = await PdfInvoiceService.instance.generateInvoicePdfBytes(
        _sampleInvoice('PREVIEW-0001'),
        companyInfo: _company,
        options: _currentPrintOptions(),
      );
      if (!mounted) return;
      // المعاينة تمرّ عبر الأداة الموحّدة بلا إرسال مباشر: تبقى حواراً
      // للمستخدم (`direct: false`) لكنها لا تُكرّر شيفرة `Printing` هنا.
      await PrintDispatch.send(
        bytes: bytes,
        documentName:
            'yaseen_preview_${DateTime.now().millisecondsSinceEpoch}.pdf',
        direct: false,
      );
    } catch (e) {
      if (!mounted) return;
      AppToast.error(
        context,
        'تعذّرت معاينة الطباعة',
        details: ErrorUtils.sanitize(e),
      );
    } finally {
      if (mounted) setState(() => _trialBusy = false);
    }
  }

  /// طباعة تجريبية مباشرة على الطابعة المختارة.
  Future<void> _printTrial() async {
    setState(() => _trialBusy = true);
    try {
      final printer = await Printing.pickPrinter(
        context: context,
        title: 'اختيار طابعة الطباعة التجريبية',
      );
      if (!mounted) return;
      if (printer == null) {
        // أُلغيت العملية — لا نُظهر خطأً.
        setState(() => _trialBusy = false);
        return;
      }
      final bytes = await PdfInvoiceService.instance.generateInvoicePdfBytes(
        _sampleInvoice('TEST-0001'),
        companyInfo: _company,
        options: _currentPrintOptions(),
      );
      // الطباعة التجريبية تذهب إلى الطابعة التي اختارها المستخدم الآن — لا
      // إلى «الطابعة الافتراضية» المحفوظة — لذا تُمرَّر باسمها صراحةً.
      final sent = await PrintDispatch.sendTo(
        bytes: bytes,
        documentName: 'yaseen_print_test.pdf',
        printerName: printer.name,
      );
      if (!sent) {
        // اختفت الطابعة بين الاختيار والإرسال: نُبلّغ بدل ادّعاء النجاح.
        if (!mounted) return;
        AppToast.warning(
          context,
          'الطابعة «${printer.name}» لم تعد متاحة',
        );
        return;
      }
      if (!mounted) return;
      AppToast.success(context, 'تم إرسال صفحة الاختبار إلى «${printer.name}»');
    } catch (e) {
      if (!mounted) return;
      AppToast.error(
        context,
        'تعذّرت الطباعة التجريبية',
        details: ErrorUtils.sanitize(e),
      );
    } finally {
      if (mounted) setState(() => _trialBusy = false);
    }
  }

  /// فاتورة نموذجية للمعاينة — تعكس التسميات والنسخ الحالية دون لمس البيانات.
  InvoiceModel _sampleInvoice(String number) {
    final itemLabel = _s('term_item', fallback: 'صنف');
    final code = CurrencyHelper.baseCurrency.isEmpty
        ? 'USD'
        : CurrencyHelper.baseCurrency;
    return InvoiceModel(
      id: 'sample',
      number: number,
      date: DateTime.now(),
      customerId: '',
      customerName: _s('term_customer', fallback: 'العميل'),
      currency: code,
      paymentCurrency: code,
      paymentType: 'cash',
      status: 'draft',
      subtotal: Decimal.fromInt(1150),
      taxAmount: Decimal.fromInt(150),
      total: Decimal.fromInt(1300),
      createdAt: DateTime.now(),
      createdBy: '',
      notes: 'هذه معاينة تجريبية — لا تُحتسب محاسبياً.',
      lines: <InvoiceLineModel>[
        InvoiceLineModel(
          lineId: 'sample-1',
          productCode: 'S-001',
          productName: '$itemLabel تجريبي 1',
          quantity: Decimal.fromInt(2),
          unitPrice: Decimal.fromInt(250),
          total: Decimal.fromInt(500),
          currency: code,
        ),
        InvoiceLineModel(
          lineId: 'sample-2',
          productCode: 'S-002',
          productName: '$itemLabel تجريبي 2',
          quantity: Decimal.fromInt(1),
          unitPrice: Decimal.fromInt(650),
          total: Decimal.fromInt(650),
          currency: code,
        ),
      ],
    );
  }

  /// خيارات الطباعة كما هي في المسودة الحالية (لضمان أن المعاينة تعكس التعديلات).
  InvoicePrintOptions _currentPrintOptions() {
    return InvoicePrintOptions(
      paperSize: _s('print_paper_size', fallback: 'A4'),
      showLogo: _b('print_show_logo', fallback: true),
      showTaxNumber: _b('print_show_tax_number', fallback: true),
      showBarcode: _b('print_show_barcode'),
      showSignature: _b('print_show_signature'),
      footerText: _s('print_footer_text'),
      copies: int.tryParse(_s('print_copies', fallback: '1')) ?? 1,
      termCustomer: _s('term_customer', fallback: 'العميل'),
      termSupplier: _s('term_supplier', fallback: 'المورد'),
      termInvoice: _s('term_invoice', fallback: 'فاتورة'),
      termItem: _s('term_item', fallback: 'صنف'),
      logoPath: '${_company['company_logo'] ?? ''}',
    );
  }

  /// عناصر قائمة المستودع الافتراضي: قيمة فارغة + المواقع الحقيقية.
  Map<String, String> get _warehouseItems {
    final items = <String, String>{'': '— بدون تحديد (المستودع الرئيسي) —'};
    for (final site in _warehouses) {
      final id = '${site['id'] ?? ''}'.trim();
      if (id.isEmpty) continue;
      final code = '${site['code'] ?? ''}'.trim();
      final name = '${site['name'] ?? ''}'.trim();
      items[id] = <String>[
        if (code.isNotEmpty) code,
        if (name.isNotEmpty) name,
      ].join(' — ');
    }
    final current = _s('default_warehouse_id');
    if (current.isNotEmpty && !items.containsKey(current)) {
      items[current] = '$current — (مستودع غير موجود)';
    }
    return items;
  }

  // ════════════════════════════════════════════════════════════════════════
  // صلاحيات المستخدم الحالي
  // ════════════════════════════════════════════════════════════════════════
  AuthProvider? get _auth {
    try {
      return context.read<AuthProvider>();
    } catch (_) {
      return null;
    }
  }

  /// يُرجع true إن لم تكن هناك جلسة/صلاحيات محدّدة (الخادم يفرضها على أي حال).
  bool _can(String permission) {
    final auth = _auth;
    if (auth == null || auth.user == null) return true;
    return auth.isSuperAdmin || auth.hasPermission(permission);
  }

  /// سبب تعطيل الإجراء — يُعرض للمستخدم بدل تعطيل صامت.
  String? _denyReason(String permission) {
    final auth = _auth;
    if (auth == null || auth.user == null || _can(permission)) return null;
    final role = auth.roles.isEmpty ? null : auth.roles.first;
    return role == null || role.isEmpty
        ? 'لا تملك صلاحية $permission'
        : 'لا تملك صلاحية $permission (دورك: $role)';
  }

  /// النسخ الاحتياطي والاستعادة محصورة بدور admin على الخادم.
  String? get _denyAdminReason {
    final auth = _auth;
    if (auth == null || auth.user == null) return null;
    if (auth.isSuperAdmin || auth.hasRole('admin')) return null;
    final role = auth.roles.isEmpty ? null : auth.roles.first;
    return role == null || role.isEmpty
        ? 'هذا الإجراء متاح لدور admin فقط.'
        : 'هذا الإجراء متاح لدور admin فقط (دورك: $role).';
  }

  // ════════════════════════════════════════════════════════════════════════
  // التحقق من القيم قبل الحفظ
  // ════════════════════════════════════════════════════════════════════════
  /// رسالة الخطأ لمفتاح رقمي (أو null إن كان صالحاً).
  String? _numericError(String key) {
    final rule = _numericRules[key];
    if (rule == null) return null;
    final text = '${_adv[key] ?? ''}'.trim();
    if (text.isEmpty) return '${rule.label}: مطلوب — لا يمكن تركه فارغاً.';
    final value = double.tryParse(text.replaceAll(',', '.'));
    if (value == null) {
      return '${rule.label}: يجب أن يكون رقماً صحيحاً (المُدخل: «$text»).';
    }
    if (value < rule.min || value > rule.max) {
      final minText = rule.min == rule.min.roundToDouble()
          ? '${rule.min.toInt()}'
          : '${rule.min}';
      final maxText = rule.max == rule.max.roundToDouble()
          ? '${rule.max.toInt()}'
          : '${rule.max}';
      return '${rule.label}: يجب أن يكون بين $minText و $maxText.';
    }
    return null;
  }

  /// كل الأخطاء الرقمية المسمّاة — تُعرض قبل الحفظ وتوقف العملية.
  List<String> _numericErrors() {
    final errors = <String>[];
    for (final key in _numericKeys) {
      final error = _numericError(key);
      if (error != null) errors.add(error);
    }
    final companyError = _companyFieldError('company_name');
    if (companyError != null) errors.add(companyError);
    final emailError = _companyFieldError('company_email');
    if (emailError != null) errors.add(emailError);
    final phoneError = _companyFieldError('company_phone');
    if (phoneError != null) errors.add(phoneError);
    final webError = _companyFieldError('company_website');
    if (webError != null) errors.add(webError);
    for (int i = 0; i < _tiers.length; i++) {
      final rate = '${_tiers[i]['rate'] ?? ''}'.trim();
      final name = '${_tiers[i]['name'] ?? ''}'.trim();
      if (name.isEmpty) {
        errors.add('الشريحة الضريبية #${i + 1}: الاسم مطلوب.');
        continue;
      }
      final value = double.tryParse(rate.replaceAll(',', '.'));
      if (value == null) {
        errors.add('الشريحة «$name»: النسبة يجب أن تكون رقماً.');
      } else if (value < 0 || value > 100) {
        errors.add('الشريحة «$name»: النسبة يجب أن تكون بين 0 و 100.');
      }
    }
    return errors;
  }

  /// خطأ حقل منشأة محدّد (اسم/بريد/هاتف/موقع).
  String? _companyFieldError(String key) {
    final value = '${_company[key] ?? ''}'.trim();
    switch (key) {
      case 'company_name':
        return value.isEmpty ? 'اسم المنشأة (عربي): مطلوب.' : null;
      case 'company_email':
        if (value.isEmpty) return null;
        final ok = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]{2,}$').hasMatch(value);
        return ok ? null : 'البريد الإلكتروني: صيغة غير صحيحة.';
      case 'company_phone':
        if (value.isEmpty) return null;
        final ok = RegExp(r'^[0-9+\-\s()]{6,20}$').hasMatch(value);
        return ok ? null : 'الهاتف الرئيسي: أرقام ورموز + - ( ) فقط.';
      case 'company_website':
        if (value.isEmpty) return null;
        final ok = RegExp(r'^(https?://)?[^\s]+\.[^\s]{2,}$').hasMatch(value);
        return ok ? null : 'الموقع الإلكتروني: صيغة غير صحيحة.';
      case 'company_phone2':
        if (value.isEmpty) return null;
        final ok = RegExp(r'^[0-9+\-\s()]{6,20}$').hasMatch(value);
        return ok ? null : 'هاتف بديل: أرقام ورموز + - ( ) فقط.';
      case 'tax_number':
      case 'commercial_registration':
        if (value.isEmpty) return null;
        final ok = RegExp(r'^[0-9]{3,20}$').hasMatch(value);
        return ok ? null : 'يجب أن يتكوّن من أرقام فقط (3–20 رقماً).';
      default:
        return null;
    }
  }

  /// ينتقل إلى التبويب الذي يحتوي على أوّل خطأ.
  void _focusErrorTab(List<String> errors) {
    if (errors.isEmpty) return;
    final first = errors.first;
    int index = TabIdx.company;
    if (first.contains('الشريحة') || first.contains('الضريبة')) {
      index = TabIdx.tax;
    } else if (first.contains('الخصم') ||
        first.contains('بداية الفواتير') ||
        first.contains('بداية عروض') ||
        first.contains('النسخ المطبوعة')) {
      index = TabIdx.invoicing;
    } else if (first.contains('درجة إبداع') || first.contains('المساعد')) {
      index = TabIdx.ai;
    } else if (first.contains('النسخ المحفوظة') ||
        first.contains('الحفظ التلقائي')) {
      index = TabIdx.update;
    } else if (first.contains('كلمة المرور') || first.contains('الجلسة')) {
      index = TabIdx.security;
    }
    if (!mounted) return;
    setState(() {
      _query = '';
      _searchCurrentTabOnly = false;
      _draftVersion++;
    });
    _searchCtrl.clear();
    _tabCtrl.animateTo(index);
  }

  // ════════════════════════════════════════════════════════════════════════
  // أدوات المسودة
  // ════════════════════════════════════════════════════════════════════════
  String _s(String key, {String fallback = ''}) {
    final value = _adv[key];
    if (value == null) return fallback;
    final text = value.toString();
    return text.isEmpty ? fallback : text;
  }

  bool _b(String key, {bool fallback = false}) {
    final value = _adv[key];
    if (value is bool) return value;
    if (value is num) return value != 0;
    final text = value?.toString().toLowerCase().trim();
    if (text == null || text.isEmpty) return fallback;
    if (text == 'true' || text == '1' || text == 'yes' || text == 'on') return true;
    if (text == 'false' || text == '0' || text == 'no' || text == 'off') return false;
    return fallback;
  }

  /// تحديث قيمة نصية بدون إعادة بناء كامل (يكفي مؤشر التغيير).
  void _set(String key, dynamic value) {
    _adv[key] = value;
    _markDirty();
  }

  /// تحديث قيمة تحتاج إعادة بناء (مفاتيح التبديل والقوائم).
  void _setLive(String key, dynamic value) {
    setState(() {
      _adv[key] = value;
      _dirty = true;
    });
  }

  void _setCompany(String key, String value) {
    _company[key] = value;
    _markDirty();
  }

  void _setCompanyLive(String key, String value) {
    setState(() {
      _company[key] = value;
      _dirty = true;
    });
  }

  void _markDirty() {
    if (_dirty) return;
    if (!mounted) return;
    setState(() => _dirty = true);
  }

  void _resetDraft() {
    setState(() {
      _adv = Map<String, dynamic>.from(_advOriginal);
      _company = Map<String, dynamic>.from(_companyOriginal);
      _tiers = _readTiers(_adv['tax_tiers']);
      _dirty = false;
      _draftVersion++;
      _tierVersion++;
    });
    AppToast.info(context, 'تم إلغاء التغييرات غير المحفوظة');
  }

  // ════════════════════════════════════════════════════════════════════════
  // الحفظ الموحّد — نقطة الحفظ الوحيدة في الشاشة
  // ════════════════════════════════════════════════════════════════════════
  Future<void> _saveAll() async {
    if (_isSaving) return;

    // ─── حاجز الصلاحية ───
    final deny = _denyReason('settings.update_settings');
    if (deny != null) {
      AppToast.error(context, 'لا تملك صلاحية حفظ الإعدادات', details: deny);
      return;
    }

    // ─── حاجز التحقق: أي قيمة غير صحيحة توقف الحفظ وتُسمّى الحقول ───
    final errors = _numericErrors();
    if (errors.isNotEmpty) {
      setState(() => _draftVersion++);
      AppToast.error(
        context,
        'تعذّر الحفظ: ${errors.length} حقل يحتاج تصحيحاً',
        details: errors.take(4).join('\n'),
      );
      _focusErrorTab(errors);
      return;
    }

    setState(() => _isSaving = true);
    try {
      _adv['tax_tiers'] = _tiers;

      // مفتاح المزامنة السحابية له نقطة نهاية مستقلة — لا يُرسل مع الحزمة.
      final googleSync = _b('google_sync_enabled');
      final googleSyncChanged = googleSync != _googleSyncSaved;
      final advancedPayload =
          Map<String, dynamic>.from(_adv)..remove('google_sync_enabled');

      // المظهر محلي أصلاً (ThemeProvider) لكن يُنسخ إلى الخادم ضمن `advanced`
      // ليبقى مع المستخدم عند تبديل الجهاز؛ المصدر الموثوق يبقى المحلي.
      try {
        final tp = context.read<ThemeProvider>();
        advancedPayload['ui_theme'] = tp.modeAsString;
        advancedPayload['ui_font_scale'] =
            tp.fontScale.toStringAsFixed(2);
        advancedPayload['ui_font_family'] = tp.fontFamily;
        advancedPayload['ui_animations_enabled'] =
            tp.animationsEnabled ? 'true' : 'false';
        advancedPayload['ui_animation_speed'] = '${tp.animationSpeed}';
        advancedPayload['ui_high_contrast'] =
            tp.highContrast ? 'true' : 'false';
        // لغة الواجهة تُحفظ محلياً أيضاً (مصدر `locale` في main.dart)،
        // فتُنسخ هنا كي تتبع المستخدم عند تبديل الجهاز مثل بقية `ui_*`.
        advancedPayload['ui_language'] = tp.language;
      } catch (_) {}

      final payload = <String, dynamic>{
        'advanced': advancedPayload,
        'ui': <String, dynamic>{
          'theme': _s('ui_theme', fallback: 'system'),
          'language': _s('ui_language', fallback: 'ar'),
        },
        'fiscal_year_start_month': _fiscalMonth,
        'multi_currency_enabled':
            _b('multi_currency_enabled', fallback: _multiCurrency),
      };
      for (final key in _companyKeys) {
        payload[key] = '${_company[key] ?? ''}';
      }

      final res = await _api.updateSettings(payload);
      if (!mounted) return;

      if (res['success'] == true) {
        // المزامنة السحابية تُحفظ عبر نقطة نهايتها المخصّصة، وفشلها لا يُفقد
        // بقية الإعدادات — يُبلَّغ عنه بشكل منفصل.
        String? syncWarning;
        if (googleSyncChanged) {
          final syncRes =
              await OnboardingService.instance.setGoogleSyncEnabled(googleSync);
          if (syncRes['success'] != true) {
            syncWarning = syncRes['message']?.toString() ??
                'تعذّر تحديث حالة المزامنة السحابية';
          } else {
            _googleSyncSaved = googleSync;
          }
        }

        setState(() {
          _dirty = false;
          _advOriginal = Map<String, dynamic>.from(_adv);
          _companyOriginal = Map<String, dynamic>.from(_company);
        });
        // تحديث رؤية الوحدات في القائمة الجانبية بعد حفظ قالب النشاط.
        ModuleVisibility.instance.applyFromSettings(_adv);
        if (!mounted) return;
        if (syncWarning != null) {
          AppToast.warning(
            context,
            'حُفظت الإعدادات، لكن مزامنة Google Drive لم تُحدَّث',
            details: syncWarning,
          );
        } else {
          AppToast.success(
            context,
            'تم حفظ كافة الإعدادات بنجاح',
            details: 'المنشأة • المظهر • المحاسبة • الفواتير • المخزون • '
                'الضرائب • الطباعة • الأمان • المساعد الذكي',
          );
        }
        await _loadAll(silent: true);
      } else {
        final resErrors = res['errors'];
        AppToast.error(
          context,
          res['message']?.toString() ?? 'تعذّر حفظ الإعدادات',
          details: resErrors is List && resErrors.isNotEmpty
              ? resErrors.first.toString()
              : null,
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(
          context,
          'تعذّر حفظ الإعدادات',
          details: ErrorUtils.sanitize(e),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // ════════════════════════════════════════════════════════════════════════
  // بناء الشاشة
  // ════════════════════════════════════════════════════════════════════════
  @override
  Widget build(BuildContext context) {
    final confirmBeforeClose = _b('ui_confirm_before_close', fallback: true);
    return PopScope<Object?>(
      canPop: !_dirty || !confirmBeforeClose,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final shouldLeave = await _confirmDiscardChanges();
        if (!shouldLeave || !mounted) return;
        setState(() => _dirty = false);
        if (context.mounted) Navigator.of(context).maybePop();
      },
      child: Scaffold(
        backgroundColor: AppColors.scaffoldFor(context),
        appBar: AppBar(
          title: const Text('الإعدادات'),
          centerTitle: false,
          actions: <Widget>[
            IconButton(
              tooltip: 'إعادة تحميل الإعدادات',
              icon: const Icon(Icons.refresh),
              onPressed: _isSaving ? null : _reloadWithConfirm,
            ),
            const SizedBox(width: AppDimens.s2),
          ],
          bottom: TabBar(
            controller: _tabCtrl,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelStyle:
                const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
            unselectedLabelStyle:
                const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            indicatorColor: AppColors.primaryFor(context),
            labelColor: AppColors.fieldLabelFor(context),
            unselectedLabelColor: AppColors.textMutedFor(context),
            tabs: _tabDefs
                .map(
                  (tab) => Tab(
                    icon: Icon(tab.icon, size: 18),
                    text: tab.title,
                  ),
                )
                .toList(growable: false),
          ),
        ),
        body: Column(
          children: <Widget>[
            if (_error != null)
              MaterialBanner(
                backgroundColor: AppColors.warningContainerFor(context),
                leading: Icon(
                  Icons.warning_amber_rounded,
                  color: AppColors.warningFor(context),
                ),
                content: Text(
                  'تعذّر تحميل الإعدادات: $_error',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textFor(context),
                  ),
                ),
                actions: <Widget>[
                  TextButton(
                    onPressed: () => _reloadWithConfirm(),
                    child: const Text('إعادة المحاولة'),
                  ),
                ],
              ),
            _buildSearchBar(),
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _query.isEmpty
                      ? Form(
                          key: _formKey,
                          child: TabBarView(
                            controller: _tabCtrl,
                            children: <Widget>[
                              _buildCompanyTab(),
                              _buildAppearanceTab(),
                              _buildAccountingTab(),
                              _buildInvoicingTab(),
                              _buildInventoryTab(),
                              _buildTaxTab(),
                              _buildPrintingTab(),
                              _buildSecurityTab(),
                              _buildBackupTab(),
                              _buildAiTab(),
                              _buildUpdateTab(),
                              _buildPresetTab(),
                            ],
                          ),
                        )
                      : _buildSearchResults(),
            ),
            _buildStickyBar(context),
          ],
        ),
      ),
    );
  }

  // ─── تعريف التبويبات (يُستخدم في TabBar وفي البحث) ──────────────────────
  static const List<({String title, IconData icon})> _tabDefs =
      <({String title, IconData icon})>[
    (title: 'المنشأة والهوية', icon: Icons.business_outlined),
    (title: 'المظهر والواجهة', icon: Icons.palette_outlined),
    (title: 'المحاسبة والعملات', icon: Icons.account_balance_outlined),
    (title: 'الفواتير والمبيعات', icon: Icons.receipt_long_outlined),
    (title: 'المخزون والمشتريات', icon: Icons.inventory_2_outlined),
    (title: 'الضرائب', icon: Icons.percent_outlined),
    (title: 'الطباعة والقوالب', icon: Icons.print_outlined),
    (title: 'الأمان والجلسات', icon: Icons.shield_outlined),
    (title: 'النسخ الاحتياطي والصيانة', icon: Icons.backup_outlined),
    (title: 'المساعد الذكي', icon: Icons.auto_awesome),
    (title: 'تحديثات النظام', icon: Icons.system_update_alt),
    (title: 'قالب النشاط', icon: Icons.tune),
  ];

  // ─── البحث الفوري + الانتقال السريع ─────────────────────────────────────
  /// حصر البحث في التبويب الحالي — يظهر فقط أثناء وجود نص بحث.
  Widget _buildScopeChip() {
    if (_query.isEmpty) return const SizedBox.shrink();
    final current = _tabCtrl.index;
    final label = _tabDefs[current].title;
    return FilterChip(
      selected: _searchCurrentTabOnly,
      avatar: Icon(
        _searchCurrentTabOnly
            ? Icons.filter_alt
            : Icons.filter_alt_outlined,
        size: 16,
        color: _searchCurrentTabOnly
            ? AppColors.primaryTextFor(context)
            : AppColors.textMutedFor(context),
      ),
      label: Text(
        'داخل «$label» فقط',
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
      ),
      visualDensity: VisualDensity.compact,
      showCheckmark: false,
      onSelected: (value) => setState(() => _searchCurrentTabOnly = value),
    );
  }

  Widget _buildSearchBar() {
    return Container(
      color: AppColors.surfaceFor(context),
      padding: const EdgeInsets.fromLTRB(
        AppDimens.s4,
        AppDimens.s2,
        AppDimens.s4,
        AppDimens.s2,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final field = TextField(
            controller: _searchCtrl,
            focusNode: _searchFocus,
            textInputAction: TextInputAction.search,
            onChanged: (value) => setState(() => _query = value.trim()),
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: AppColors.fieldTextFor(context),
            ),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'ابحث عن إعداد… (بالعربية أو بالمفتاح الإنجليزي)',
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'مسح البحث',
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() {
                          _query = '';
                          _searchCurrentTabOnly = false;
                        });
                        _searchFocus.requestFocus();
                      },
                    ),
            ),
          );
          final chip = _buildScopeChip();
          if (constraints.maxWidth < 620) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                field,
                if (_query.isNotEmpty) ...<Widget>[
                  const SizedBox(height: AppDimens.s2),
                  Align(alignment: AlignmentDirectional.centerStart, child: chip),
                ],
              ],
            );
          }
          return Row(
            children: <Widget>[
              Expanded(child: field),
              if (_query.isNotEmpty) ...<Widget>[
                const SizedBox(width: AppDimens.s2),
                chip,
              ],
            ],
          );
        },
      ),
    );
  }

  /// مؤشر مطابقة البحث: العنوان العربي أو المفتاح الإنجليزي أو التبويب.
  bool _matches(String haystack) {
    if (_query.isEmpty) return true;
    final needle = _query.toLowerCase();
    return haystack.toLowerCase().contains(needle);
  }

  /// فهرس البحث: اسم عربي + المفتاح الإنجليزي + تبويب الوجهة.
  static const List<({String label, String key, int tab})> _searchIndex =
      <({String label, String key, int tab})>[
    (label: 'اسم المنشأة (عربي)', key: 'company_name', tab: TabIdx.company),
    (label: 'اسم المنشأة (إنجليزي)', key: 'company_name_en', tab: TabIdx.company),
    (label: 'نشاط المنشأة', key: 'company_activity', tab: TabIdx.company),
    (label: 'الرقم الضريبي', key: 'tax_number', tab: TabIdx.company),
    (label: 'رقم السجل التجاري', key: 'commercial_registration', tab: TabIdx.company),
    (label: 'الهاتف الرئيسي', key: 'company_phone', tab: TabIdx.company),
    (label: 'هاتف بديل', key: 'company_phone2', tab: TabIdx.company),
    (label: 'البريد الإلكتروني', key: 'company_email', tab: TabIdx.company),
    (label: 'الموقع الإلكتروني', key: 'company_website', tab: TabIdx.company),
    (label: 'العنوان', key: 'company_address', tab: TabIdx.company),
    (label: 'المدينة', key: 'company_city', tab: TabIdx.company),
    (label: 'الدولة', key: 'company_country', tab: TabIdx.company),
    (label: 'شعار المنشأة', key: 'company_logo', tab: TabIdx.company),
    (label: 'بداية السنة المالية', key: 'fiscal_year_start_month', tab: TabIdx.company),
    (label: 'تفعيل العملات المتعددة', key: 'multi_currency_enabled', tab: TabIdx.company),
    (label: 'مظهر التطبيق (فاتح/داكن)', key: 'ui_theme', tab: TabIdx.appearance),
    (label: 'لغة الواجهة', key: 'ui_language', tab: TabIdx.appearance),
    (label: 'حجم الخط', key: 'ui_font_scale', tab: TabIdx.appearance),
    (label: 'نوع الخط', key: 'ui_font_family', tab: TabIdx.appearance),
    (label: 'تفعيل الحركات', key: 'ui_animations_enabled', tab: TabIdx.appearance),
    (label: 'سرعة الحركات', key: 'ui_animation_speed', tab: TabIdx.appearance),
    (label: 'التباين العالي', key: 'ui_high_contrast', tab: TabIdx.appearance),
    (label: 'مهلة الحفظ التلقائي', key: 'ui_auto_save_interval', tab: TabIdx.appearance),
    (label: 'تأكيد قبل إغلاق الشاشة', key: 'ui_confirm_before_close', tab: TabIdx.appearance),
    (label: 'إظهار التلميحات', key: 'ui_show_tooltips', tab: TabIdx.appearance),
    (label: 'تصغير القائمة الجانبية', key: 'ui_sidebar_collapsed', tab: TabIdx.appearance),
    (label: 'العملة الأساسية', key: 'accounting_base_currency', tab: TabIdx.accounting),
    (label: 'الخانات العشرية', key: 'accounting_decimals', tab: TabIdx.accounting),
    (label: 'الترحيل التلقائي للفواتير', key: 'auto_post_invoices', tab: TabIdx.accounting),
    (label: 'الترحيل التلقائي للسندات', key: 'auto_post_vouchers', tab: TabIdx.accounting),
    (label: 'منع تعديل القيود المرحّلة', key: 'block_edit_posted', tab: TabIdx.accounting),
    (label: 'إلزام مركز التكلفة', key: 'cost_center_required', tab: TabIdx.accounting),
    (label: 'بادئة الفواتير', key: 'inv_prefix', tab: TabIdx.invoicing),
    (label: 'رقم بداية الفواتير', key: 'inv_start_number', tab: TabIdx.invoicing),
    (label: 'بادئة عروض الأسعار', key: 'quote_prefix', tab: TabIdx.invoicing),
    (label: 'رقم بداية عروض الأسعار', key: 'quote_start_number', tab: TabIdx.invoicing),
    (label: 'بادئة سندات القبض', key: 'pay_prefix', tab: TabIdx.invoicing),
    (label: 'رقم بداية السندات', key: 'pay_start_number', tab: TabIdx.invoicing),
    (label: 'نوع الدفع الافتراضي', key: 'default_payment_type', tab: TabIdx.invoicing),
    (label: 'السماح بتعديل السعر في الفاتورة', key: 'allow_price_edit_invoice', tab: TabIdx.invoicing),
    (label: 'السماح بتعديل السعر في نقطة البيع', key: 'allow_price_edit_pos', tab: TabIdx.invoicing),
    (label: 'السماح بخصم السطر', key: 'allow_line_discount', tab: TabIdx.invoicing),
    (label: 'السماح بخصم الفاتورة', key: 'allow_invoice_discount', tab: TabIdx.invoicing),
    (label: 'أقصى نسبة خصم', key: 'max_discount_percent', tab: TabIdx.invoicing),
    (label: 'تحذير حد الائتمان', key: 'credit_limit_warning', tab: TabIdx.invoicing),
    (label: 'الباركود السريع في نقطة البيع', key: 'pos_quick_barcode', tab: TabIdx.invoicing),
    (label: 'طريقة تقييم المخزون', key: 'inventory_valuation_method', tab: TabIdx.inventory),
    (label: 'السماح بالمخزون السالب', key: 'allow_negative_stock', tab: TabIdx.inventory),
    (label: 'تنبيه الحد الأدنى للمخزون', key: 'min_stock_alert', tab: TabIdx.inventory),
    (label: 'تتبع تواريخ الانتهاء', key: 'enable_expiry_tracking', tab: TabIdx.inventory),
    (label: 'تتبع الدفعات', key: 'enable_batch_tracking', tab: TabIdx.inventory),
    (label: 'المستودع الافتراضي', key: 'default_warehouse_id', tab: TabIdx.inventory),
    (label: 'تفعيل الضريبة', key: 'tax_enabled', tab: TabIdx.tax),
    (label: 'نسبة الضريبة الافتراضية', key: 'tax_default_rate', tab: TabIdx.tax),
    (label: 'الشرائح الضريبية', key: 'tax_tiers', tab: TabIdx.tax),
    (label: 'مقاس الطباعة الافتراضي', key: 'print_paper_size', tab: TabIdx.printing),
    (label: 'عدد النسخ المطبوعة', key: 'print_copies', tab: TabIdx.printing),
    (label: 'إظهار الشعار في الفاتورة', key: 'print_show_logo', tab: TabIdx.printing),
    (label: 'إظهار الرقم الضريبي', key: 'print_show_tax_number', tab: TabIdx.printing),
    (label: 'إظهار الباركود', key: 'print_show_barcode', tab: TabIdx.printing),
    (label: 'إظهار التوقيع', key: 'print_show_signature', tab: TabIdx.printing),
    (label: 'نص تذييل الفاتورة', key: 'print_footer_text', tab: TabIdx.printing),
    (label: 'الطابعة الافتراضية', key: 'print_printer_name', tab: TabIdx.printing),
    (label: 'مصطلح العميل', key: 'term_customer', tab: TabIdx.printing),
    (label: 'مصطلح المورد', key: 'term_supplier', tab: TabIdx.printing),
    (label: 'مصطلح الفاتورة', key: 'term_invoice', tab: TabIdx.printing),
    (label: 'مصطلح البند', key: 'term_item', tab: TabIdx.printing),
    (label: 'إلزام كلمة مرور قوية', key: 'sec_require_strong_password', tab: TabIdx.security),
    (label: 'أقل طول لكلمة المرور', key: 'sec_password_min_length', tab: TabIdx.security),
    (label: 'مهلة الجلسة', key: 'sec_session_timeout_minutes', tab: TabIdx.security),
    (label: 'محاولات الدخول', key: 'sec_max_login_attempts', tab: TabIdx.security),
    (label: 'سجل التدقيق', key: 'sec_audit_log_enabled', tab: TabIdx.security),
    (label: 'النسخ الاحتياطي', key: 'backup_database', tab: TabIdx.backup),
    (label: 'استعادة نسخة احتياطية', key: 'restore_database', tab: TabIdx.backup),
    (label: 'مزامنة Google Drive', key: 'google_sync_enabled', tab: TabIdx.backup),
    (label: 'المساعد الذكي', key: 'ai_enabled', tab: TabIdx.ai),
    (label: 'درجة إبداع المساعد', key: 'ai_temperature', tab: TabIdx.ai),
    (label: 'حدود سجل المحادثة', key: 'ai_max_history', tab: TabIdx.ai),
    (label: 'النموذج الافتراضي', key: 'ai_default_model', tab: TabIdx.ai),
    (label: 'تحديثات النظام', key: 'sys_update_auto_check', tab: TabIdx.update),
    (label: 'الإصدار الحالي', key: 'app_version', tab: TabIdx.update),
    (label: 'قالب النشاط', key: 'preset_active', tab: TabIdx.preset),
  ];

  /// نتائج البحث — تُعرض بدل التبويبات أثناء الكتابة.
  /// يمكن حصرها في التبويب الحالي عبر [_searchCurrentTabOnly].
  List<({String label, String key, int tab})> get _searchResults {
    if (_query.isEmpty) return const <({String label, String key, int tab})>[];
    final current = _tabCtrl.index;
    return _searchIndex
        .where((e) => !_searchCurrentTabOnly || e.tab == current)
        .where((e) => _matches('${e.label} ${e.key} ${_tabDefs[e.tab].title}'))
        .toList(growable: false);
  }

  Widget _buildSearchResults() {
    final results = _searchResults;
    if (results.isEmpty) {
      final scope = _searchCurrentTabOnly
          ? 'داخل تبويب «${_tabDefs[_tabCtrl.index].title}»'
          : 'في كل التبويبات';
      return EmptyState(
        icon: Icons.search_off_rounded,
        title: 'لا يوجد إعداد مطابق',
        message: 'لم نجد إعداداً يطابق «$_query» $scope. جرّب كلمة من الاسم '
            'العربي أو جزءاً من المفتاح الإنجليزي مثل company_email، '
            'أو ألغِ حصر التبويب من الزر أعلاه.',
        actionLabel: _searchCurrentTabOnly ? 'إلغاء حصر التبويب' : 'مسح البحث',
        onAction: () {
          if (_searchCurrentTabOnly) {
            setState(() => _searchCurrentTabOnly = false);
            return;
          }
          _searchCtrl.clear();
          setState(() => _query = '');
        },
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppDimens.s4,
            AppDimens.s3,
            AppDimens.s4,
            0,
          ),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.manage_search_rounded,
                size: 16,
                color: AppColors.textMutedFor(context),
              ),
              const SizedBox(width: AppDimens.s1),
              Expanded(
                child: Text(
                  '${results.length} نتيجة'
                  '${_searchCurrentTabOnly ? ' داخل «${_tabDefs[_tabCtrl.index].title}»' : ' في كل التبويبات'}'
                  ' — اضغط أي نتيجة للانتقال إلى تبويبها.',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textMutedFor(context),
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.all(AppDimens.s4),
            itemCount: results.length,
            separatorBuilder: (context, index) => Divider(
              height: 1,
              color: AppColors.borderFor(context),
            ),
            itemBuilder: (context, index) {
              final item = results[index];
              final inert = _inertKeys.contains(item.key);
              return ListTile(
                dense: true,
                leading: Icon(
                  _tabDefs[item.tab].icon,
                  size: 20,
                  color: AppColors.primaryTextFor(context),
                ),
                title: Text(
                  item.label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.fieldLabelFor(context),
                  ),
                ),
                subtitle: Text(
                  '${item.key} • ${_tabDefs[item.tab].title}'
                  '${inert ? ' • محفوظ — غير مؤثر' : ''}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textMutedFor(context),
                  ),
                ),
                trailing: const Icon(Icons.arrow_back_ios_new, size: 14),
                onTap: () => _goToSetting(item.tab),
              );
            },
          ),
        ),
      ],
    );
  }

  /// الانتقال إلى تبويب معيّن مع إنهاء وضع البحث.
  void _goToSetting(int tab) {
    _searchCtrl.clear();
    setState(() {
      _query = '';
      _searchCurrentTabOnly = false;
    });
    _tabCtrl.animateTo(tab);
  }

  /// إعادة التحميل مع تأكيد إن كانت هناك تغييرات غير محفوظة.
  Future<void> _reloadWithConfirm() async {
    if (_dirty) {
      final ok = await _confirmDiscardChanges(
        message: 'لديك تغييرات غير محفوظة. إعادة التحميل ستتجاهلها وتستعيد '
            'القيم المحفوظة في النظام.',
      );
      if (!ok || !mounted) return;
      setState(() => _dirty = false);
    }
    await _loadAll();
  }

  /// حوار تأكيد فقدان التغييرات — يُستخدم للخروج وإعادة التحميل.
  Future<bool> _confirmDiscardChanges({String? message}) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('تغييرات غير محفوظة'),
        content: Text(
          message ??
              'لديك تغييرات لم تُحفظ بعد. إن خرجت الآن ستفقد كل التعديلات '
                  'التي أجريتها في هذه الجلسة.',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: AppColors.textFor(dialogContext),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('متابعة التعديل'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('تجاهل والخروج'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  // ─── شريط الإجراءات السفلي الثابت (نقطة الحفظ الوحيدة) ─────────────────
  Widget _buildStickyBar(BuildContext context) {
    final isDark = AppColors.isDark(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceFor(context),
        border: Border(
          top: BorderSide(color: AppColors.borderFor(context)),
        ),
        boxShadow: isDark
            ? null
            : <BoxShadow>[
                BoxShadow(
                  color: scheme.shadow.withValues(alpha: 0.07),
                  blurRadius: 16,
                  offset: const Offset(0, -4),
                ),
              ],
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.s4,
        vertical: AppDimens.s3,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final status = <Widget>[
            Icon(
              _dirty ? Icons.edit_note : Icons.check_circle_outline,
              size: 20,
              color: _dirty
                  ? AppColors.warningFor(context)
                  : AppColors.successFor(context),
            ),
            const SizedBox(width: AppDimens.s2),
            Flexible(
              child: Text(
                _dirty
                    ? 'لديك تغييرات غير محفوظة'
                    : 'كافة الإعدادات محفوظة ومتزامنة',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: _dirty
                      ? AppColors.warningFor(context)
                      : AppColors.textMutedFor(context),
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ];
          final actions = <Widget>[
            AppButton(
              label: 'إلغاء التغييرات',
              icon: Icons.undo_rounded,
              variant: AppButtonVariant.cancel,
              compact: true,
              onPressed: _dirty && !_isSaving ? _resetDraft : null,
            ),
            AppButton(
              label: 'حفظ كافة الإعدادات',
              icon: Icons.save_rounded,
              variant: AppButtonVariant.primary,
              compact: true,
              loading: _isSaving,
              onPressed: _isSaving ? null : _saveAll,
            ),
          ];
          // الشريط السفلي: عموديّ على الشاشات الضيقة وسَطريّ على الواسعة،
          // مع التفاف الأزرار كي لا يحدث فائض أفقي عند أي عرض.
          if (constraints.maxWidth < 720) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(children: status),
                const SizedBox(height: AppDimens.s2),
                LayoutBuilder(
                  builder: (context, inner) {
                    final half = (inner.maxWidth - AppDimens.s2) / 2;
                    return Wrap(
                      spacing: AppDimens.s2,
                      runSpacing: AppDimens.s2,
                      children: <Widget>[
                        for (final action in actions)
                          SizedBox(width: half, child: action),
                      ],
                    );
                  },
                ),
              ],
            );
          }
          return Row(
            children: <Widget>[
              ...status,
              const SizedBox(width: AppDimens.s3),
              ...actions,
            ],
          );
        },
      ),
    );
  }

  // ════════════════════════════════════════════════════════════════════════
  // مكوّنات مساعدة للنماذج
  // ════════════════════════════════════════════════════════════════════════
  Widget _tabBody(int index, List<Widget> cards) {
    final controller = _scrollFor(index);
    final saved = _tabOffsets[index];
    if (saved != null && !controller.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (controller.hasClients && controller.offset == 0) {
          controller.jumpTo(
            saved.clamp(0.0, controller.position.maxScrollExtent),
          );
        }
      });
    }
    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: ListView(
        key: PageStorageKey<String>('settings-tab-$index'),
        controller: controller,
        padding: const EdgeInsets.all(AppDimens.s4),
        children: <Widget>[
          for (final card in cards) ...<Widget>[
            card,
            const SizedBox(height: AppDimens.s4),
          ],
        ],
      ),
    );
  }

  Widget _card({
    required String title,
    required IconData icon,
    String? subtitle,
    required List<Widget> children,
  }) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 20, color: AppColors.primaryTextFor(context)),
              const SizedBox(width: AppDimens.s2),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: AppColors.fieldLabelFor(context),
                  ),
                ),
              ),
            ],
          ),
          if (subtitle != null) ...<Widget>[
            const SizedBox(height: AppDimens.s1),
            Text(
              subtitle,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: AppColors.textMutedFor(context),
              ),
            ),
          ],
          const SizedBox(height: AppDimens.s3),
          Divider(color: AppColors.borderFor(context), height: 1),
          const SizedBox(height: AppDimens.s3),
          ...children,
        ],
      ),
    );
  }

  /// شبكة الحقول: عمود واحد على الشاشات الضيقة، 2–3 أعمدة على العريضة.
  Widget _grid(List<Widget> fields) {
    if (fields.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = AppDimens.formColumns(constraints.maxWidth);
        if (columns <= 1) {
          return Column(
            children: <Widget>[
              for (final field in fields) ...<Widget>[
                field,
                const SizedBox(height: AppDimens.s3),
              ],
            ],
          );
        }
        const spacing = AppDimens.s4;
        final width =
            (constraints.maxWidth - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: AppDimens.s3,
          children: <Widget>[
            for (final field in fields) SizedBox(width: width, child: field),
          ],
        );
      },
    );
  }

  Widget _field(
    String label,
    String value,
    ValueChanged<String> onChanged, {
    String? hint,
    IconData? icon,
    int maxLines = 1,
    bool numeric = false,
    String? errorText,
    bool required = false,
    bool enabled = true,
    String? storageKey,
    TextInputAction? textInputAction,
    List<TextInputFormatter>? inputFormatters,
  }) {
    final effectiveAction = textInputAction ??
        (maxLines > 1 ? TextInputAction.newline : TextInputAction.next);
    final inert = storageKey != null && _inertKeys.contains(storageKey);
    return TextFormField(
      key: ValueKey<String>('f-$label-$_draftVersion'),
      initialValue: value,
      maxLines: maxLines,
      enabled: enabled && !inert,
      onChanged: onChanged,
      // يُبقي الحقل فوق لوحة المفاتيح عند التمرير (شاشات ضيقة).
      scrollPadding: const EdgeInsets.only(bottom: 140, top: 24),
      // لمس أي مكان خارج الحقل يطوي لوحة المفاتيح بدل تعليق التركيز.
      onTapOutside: (event) => FocusScope.of(context).unfocus(),
      keyboardType: numeric
          ? const TextInputType.numberWithOptions(decimal: true)
          : (maxLines > 1 ? TextInputType.multiline : TextInputType.text),
      textInputAction: effectiveAction,
      // الأرقام دائماً LTR حتى لا تُقلَب في الواجهة العربية (RTL).
      textDirection: numeric ? TextDirection.ltr : null,
      // `end` لا `right`: الحقل الرقمي نفسه LTR (أعلاه)، فـ`end` تعني يميناً
      // بصرياً في الحالتين، وتبقى المعنى الاتجاهي صريحاً في الكود.
      textAlign: numeric ? TextAlign.end : TextAlign.start,
      inputFormatters: inputFormatters ??
          (numeric
              ? <TextInputFormatter>[
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.\-]')),
                ]
              : null),
      autovalidateMode: AutovalidateMode.onUserInteraction,
      validator: (raw) {
        final text = (raw ?? '').trim();
        if (required && text.isEmpty) return 'هذا الحقل مطلوب';
        if (numeric && text.isNotEmpty && double.tryParse(text) == null) {
          return 'أدخل رقماً صحيحاً';
        }
        return null;
      },
      forceErrorText: errorText,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: AppColors.fieldTextFor(context),
      ),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        isDense: true,
        helperText: inert
            ? 'محفوظ في النظام — لا يوجد مستهلك فعلي بعد.'
            : null,
        helperMaxLines: 2,
        prefixIcon: icon == null ? null : Icon(icon, size: 18),
      ),
    );
  }

  Widget _dropdown(
    String label,
    String value,
    Map<String, String> items,
    ValueChanged<String> onChanged, {
    IconData? icon,
    bool enabled = true,
    String? storageKey,
  }) {
    final safeValue = items.containsKey(value)
        ? value
        : (items.isEmpty ? null : items.keys.first);
    final inert = storageKey != null && _inertKeys.contains(storageKey);
    return DropdownButtonFormField<String>(
      key: ValueKey<String>('d-$label-$_draftVersion'),
      initialValue: safeValue,
      isExpanded: true,
      onChanged: enabled && !inert
          ? (selected) {
              if (selected != null) onChanged(selected);
            }
          : null,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: AppColors.fieldTextFor(context),
      ),
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        helperText: inert
            ? 'محفوظ في النظام — لا يوجد مستهلك فعلي بعد.'
            : null,
        helperMaxLines: 2,
        prefixIcon: icon == null ? null : Icon(icon, size: 18),
      ),
      items: <DropdownMenuItem<String>>[
        for (final entry in items.entries)
          DropdownMenuItem<String>(
            value: entry.key,
            child: Text(
              entry.value,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppColors.fieldTextFor(context),
              ),
            ),
          ),
      ],
    );
  }

  Widget _switchRow(
    String title,
    String key, {
    String? subtitle,
    String? storageKey,
    bool disabled = false,
    ValueChanged<bool>? onLocalChange,
  }) {
    final effectiveKey = storageKey ?? key;
    final inert = _inertKeys.contains(effectiveKey);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppDimens.s1),
      child: SwitchListTile(
        key: ValueKey<String>('s-$effectiveKey-$_draftVersion'),
        value: _b(effectiveKey),
        onChanged: (disabled || inert)
            ? null
            : (value) {
                _setLive(effectiveKey, value ? 'true' : 'false');
                onLocalChange?.call(value);
              },
        dense: true,
        contentPadding: EdgeInsets.zero,
        activeThumbColor: AppColors.primaryTextFor(context),
        title: Text(
          title,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: (disabled || inert)
                ? AppColors.textMutedFor(context)
                : AppColors.fieldLabelFor(context),
          ),
        ),
        subtitle: (subtitle == null && !inert)
            ? null
            : Text(
                <String>[
                  if (subtitle != null) subtitle,
                  if (inert) 'محفوظ في النظام — لا يوجد مستهلك فعلي بعد.',
                ].join('\n'),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: AppColors.textMutedFor(context),
                ),
              ),
      ),
    );
  }

  Widget _hint(String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: AppColors.textMutedFor(context),
      ),
    );
  }

  /// مسار قابل للتحديد والنسخ (SelectableText) مع زر نسخ صريح.
  Widget _copyablePath(String path, {String? label}) {
    final value = path.trim();
    if (value.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.s2,
        vertical: AppDimens.s1,
      ),
      decoration: BoxDecoration(
        color: AppColors.scaffoldFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(color: AppColors.borderFor(context)),
      ),
      child: Row(
        children: <Widget>[
          if (label != null) ...<Widget>[
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: AppColors.textMutedFor(context),
              ),
            ),
            const SizedBox(width: AppDimens.s2),
          ],
          Expanded(
            child: SelectableText(
              value,
              textDirection: TextDirection.ltr,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.fieldTextFor(context),
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'نسخ المسار',
            icon: const Icon(Icons.copy_all_outlined, size: 16),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: value));
              if (mounted) {
                AppToast.info(context, 'تم نسخ المسار');
              }
            },
          ),
        ],
      ),
    );
  }

  Map<String, String> _accountItems(String current) {
    final items = <String, String>{'': '— بدون تحديد —'};
    for (final account in _accounts) {
      final code = '${account['code']}';
      final name = '${account['name']}';
      items[code] = name.isEmpty ? code : '$code — $name';
    }
    if (current.isNotEmpty && !items.containsKey(current)) {
      items[current] = '$current — (غير موجود في دليل الحسابات)';
    }
    return items;
  }

  Map<String, String> get _currencyItems {
    // الترتيب المعتمد: الدولار أولاً (العملة الأساسية)، ثم الليرة السورية
    // والريال السعودي والدينار الكويتي، ثم بقية العملات.
    const preferred = <String>[
      'USD', 'SYP', 'SAR', 'KWD',
    ];
    const others = <String>[
      'AED', 'EGP', 'JOD', 'QAR', 'OMR', 'BHD', 'IQD',
      'TRY', 'EUR', 'GBP',
    ];

    // فهرس الأسماء القادمة من الخادم حتى تبقى التسميات العربية ظاهرة.
    final names = <String, String>{};
    for (final currency in _currencies) {
      final code = '${currency['code'] ?? ''}'.trim();
      if (code.isEmpty) continue;
      final name = '${currency['name'] ?? ''}'.trim();
      names[code] = name.isEmpty ? code : '$code — $name';
    }

    final items = <String, String>{};
    for (final code in [...preferred, ...others]) {
      items[code] = names[code] ?? code;
    }
    // أي عملة مخصّصة أضافها المستخدم تُضاف في النهاية دون أن تُفقد.
    for (final entry in names.entries) {
      items.putIfAbsent(entry.key, () => entry.value);
    }
    final base = _s('accounting_base_currency', fallback: 'USD');
    items.putIfAbsent(base, () => base);
    return items;
  }

  Widget _accountField(String label, String key) {
    return _dropdown(
      label,
      _s(key),
      _accountItems(_s(key)),
      (value) => _setLive(key, value),
      icon: Icons.account_tree_outlined,
    );
  }

  // ════════════════════════════════════════════════════════════════════════
  // 1) المنشأة والهوية
  // ════════════════════════════════════════════════════════════════════════
  Widget _buildCompanyTab() {
    return _tabBody(TabIdx.company, <Widget>[
      _card(
        title: 'بيانات المنشأة',
        icon: Icons.business_outlined,
        subtitle: 'تظهر هذه البيانات في ترويسة الفواتير والتقارير الرسمية.',
        children: <Widget>[
          _grid(<Widget>[
            _field(
              'اسم المنشأة (عربي) *',
              '${_company['company_name'] ?? ''}',
              (v) => _setCompany('company_name', v),
              icon: Icons.storefront_outlined,
              required: true,
              textInputAction: TextInputAction.next,
              errorText: _companyFieldError('company_name'),
            ),
            _field(
              'اسم المنشأة (إنجليزي)',
              '${_company['company_name_en'] ?? ''}',
              (v) => _setCompany('company_name_en', v),
              icon: Icons.translate_outlined,
            ),
            _field(
              'نشاط المنشأة',
              '${_company['company_activity'] ?? ''}',
              (v) => _setCompany('company_activity', v),
              hint: 'تجارة عامة، مقاولات، خدمات…',
              icon: Icons.category_outlined,
            ),
            _field(
              'الرقم الضريبي',
              '${_company['tax_number'] ?? ''}',
              (v) => _setCompany('tax_number', v),
              icon: Icons.badge_outlined,
              errorText: _companyFieldError('tax_number'),
            ),
            _field(
              'رقم السجل التجاري',
              '${_company['commercial_registration'] ?? ''}',
              (v) => _setCompany('commercial_registration', v),
              icon: Icons.assignment_ind_outlined,
              errorText: _companyFieldError('commercial_registration'),
            ),
            _field(
              'الهاتف الرئيسي',
              '${_company['company_phone'] ?? ''}',
              (v) => _setCompany('company_phone', v),
              icon: Icons.phone_outlined,
              errorText: _companyFieldError('company_phone'),
            ),
            _field(
              'هاتف بديل',
              '${_company['company_phone2'] ?? ''}',
              (v) => _setCompany('company_phone2', v),
              icon: Icons.phone_iphone_outlined,
              errorText: _companyFieldError('company_phone2'),
            ),
            _field(
              'البريد الإلكتروني',
              '${_company['company_email'] ?? ''}',
              (v) => _setCompany('company_email', v),
              icon: Icons.email_outlined,
              errorText: _companyFieldError('company_email'),
            ),
            _field(
              'الموقع الإلكتروني',
              '${_company['company_website'] ?? ''}',
              (v) => _setCompany('company_website', v),
              icon: Icons.public_outlined,
              errorText: _companyFieldError('company_website'),
            ),
            _field(
              'العنوان',
              '${_company['company_address'] ?? ''}',
              (v) => _setCompany('company_address', v),
              icon: Icons.location_on_outlined,
            ),
            _field(
              'المدينة',
              '${_company['company_city'] ?? ''}',
              (v) => _setCompany('company_city', v),
              icon: Icons.location_city_outlined,
            ),
            _field(
              'الدولة',
              '${_company['company_country'] ?? ''}',
              (v) => _setCompany('company_country', v),
              icon: Icons.flag_outlined,
              // آخر حقل نصّي في الشبكة: زر «تم» يطوي لوحة المفاتيح.
              textInputAction: TextInputAction.done,
            ),
            _dropdown(
              'بداية السنة المالية',
              '$_fiscalMonth',
              const <String, String>{
                '1': 'يناير', '2': 'فبراير', '3': 'مارس', '4': 'أبريل',
                '5': 'مايو', '6': 'يونيو', '7': 'يوليو', '8': 'أغسطس',
                '9': 'سبتمبر', '10': 'أكتوبر', '11': 'نوفمبر', '12': 'ديسمبر',
              },
              (value) => setState(() {
                _fiscalMonth = int.tryParse(value) ?? 1;
                _dirty = true;
              }),
              icon: Icons.event_outlined,
            ),
          ]),
        ],
      ),
      _card(
        title: 'شعار المنشأة',
        icon: Icons.image_outlined,
        subtitle: 'يُستخدم في ترويسة الفواتير والتقارير المطبوعة.',
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: AppColors.scaffoldFor(context),
                  borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
                  border: Border.all(color: AppColors.borderFor(context)),
                ),
                clipBehavior: Clip.antiAlias,
                child: _logoPreview(),
              ),
              const SizedBox(width: AppDimens.s3),
              Expanded(
                child: _field(
                  'مسار ملف الشعار',
                  '${_company['company_logo'] ?? ''}',
                  (v) => _setCompany('company_logo', v),
                  hint: 'اتركه فارغاً لاستخدام الشعار الافتراضي',
                  icon: Icons.folder_open_outlined,
                ),
              ),
              const SizedBox(width: AppDimens.s2),
              AppButton(
                label: 'اختيار صورة',
                icon: Icons.upload_file_outlined,
                variant: AppButtonVariant.secondary,
                onPressed: _pickLogo,
              ),
              if ('${_company['company_logo'] ?? ''}'.isNotEmpty) ...<Widget>[
                const SizedBox(width: AppDimens.s2),
                IconButton(
                  tooltip: 'إزالة الشعار',
                  icon: Icon(
                    Icons.close,
                    color: AppColors.dangerFor(context),
                  ),
                  onPressed: () => _setCompanyLive('company_logo', ''),
                ),
              ],
            ],
          ),
          if ('${_company['company_logo'] ?? ''}'.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: AppDimens.s2),
            _copyablePath(
              '${_company['company_logo'] ?? ''}',
              label: BrandingStore.isManagedRef(
                      '${_company['company_logo'] ?? ''}')
                  ? 'معرّف الشعار (منسوخ داخل بيانات البرنامج):'
                  : 'المسار الحالي:',
            ),
          ],
          const SizedBox(height: AppDimens.s2),
          _switchRow(
            'تفعيل العملات المتعددة',
            'multi_currency',
            subtitle: 'يسمح بإصدار الفواتير والقيود بعملات غير العملة الأساسية.',
            storageKey: 'multi_currency_enabled',
          ),
        ],
      ),
      _card(
        title: 'روابط سريعة مرتبطة بالمنشأة',
        icon: Icons.link_rounded,
        subtitle: 'الإعدادات التي لها شاشة إدارة مستقلة تُدار من هناك لا من هنا.',
        children: <Widget>[
          Wrap(
            spacing: AppDimens.s2,
            runSpacing: AppDimens.s2,
            children: <Widget>[
              _linkChip('الفروع', Icons.store_outlined, '/branches', 'settings.manage_branches'),
              _linkChip('المواقع والمستودعات', Icons.warehouse_outlined, '/sites', 'settings.manage_sites'),
              _linkChip('مراكز التكلفة', Icons.hub_outlined, '/centers', 'settings.manage_centers'),
              _linkChip('العملات وأسعار الصرف', Icons.currency_exchange, '/currencies', 'settings.manage_currencies'),
              _linkChip('السنوات المالية', Icons.event_note_outlined, '/fiscal-periods', 'settings.manage_fiscal_periods'),
              _linkChip('المستخدمون', Icons.people_alt_outlined, '/users', 'settings.manage_users'),
              _linkChip('الأدوار والصلاحيات', Icons.admin_panel_settings_outlined, '/roles', null),
              _linkChip('سجل التدقيق', Icons.history_rounded, '/audit', 'accounting.view_audit_log'),
              _linkChip('مركز الاستيراد', Icons.upload_file_rounded, '/import-center', null),
            ],
          ),
          const SizedBox(height: AppDimens.s2),
          _hint(
            'لماذا؟ لأن هذه البيانات تُستخدم في شاشات أخرى وتحتاج صلاحيات خاصة '
            'وسجلات تدقيق مستقلة؛ تعديلها من هنا قد يتجاوز قواعد التحقق.',
          ),
        ],
      ),
      _card(
        title: 'معالج التهيئة',
        icon: Icons.rocket_launch_outlined,
        subtitle: 'لإدخال بيانات المنشأة الأولى والحسابات الافتراضية خطوة بخطوة.',
        children: <Widget>[
          AppButton(
            label: 'فتح معالج الإعداد الأولي',
            icon: Icons.arrow_forward,
            variant: AppButtonVariant.secondary,
            onPressed: () => context.go('/setup'),
          ),
        ],
      ),
    ]);
  }

  /// شريحة رابط إلى شاشة إدارة مستقلة، مع تعطيل مبرَّر عند نقص الصلاحية.
  Widget _linkChip(String label, IconData icon, String route, String? perm) {
    final reason = perm == null ? null : _denyReason(perm);
    return Tooltip(
      message: reason ?? 'انتقل إلى $label',
      child: ActionChip(
        avatar: Icon(
          icon,
          size: 16,
          color: reason == null
              ? AppColors.primaryTextFor(context)
              : AppColors.textMutedFor(context),
        ),
        label: Text(label),
        labelStyle: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: reason == null
              ? AppColors.fieldLabelFor(context)
              : AppColors.textMutedFor(context),
        ),
        onPressed: reason == null ? () => context.go(route) : null,
      ),
    );
  }

  Widget _logoPreview() {
    final raw = '${_company['company_logo'] ?? ''}'.trim();
    if (raw.isEmpty) {
      return Icon(
        Icons.image_outlined,
        color: AppColors.textMutedFor(context).withValues(alpha: 0.6),
        size: 28,
      );
    }
    // القيمة قد تكون معرّفاً محكومًا أو مساراً مطلقاً قديماً.
    final path = BrandingStore.syncPath(raw);
    if (path == null) {
      return Icon(
        Icons.broken_image_outlined,
        color: AppColors.dangerFor(context),
        size: 28,
      );
    }
    final file = File(path);
    if (!file.existsSync()) {
      return Icon(
        Icons.broken_image_outlined,
        color: AppColors.dangerFor(context),
        size: 28,
      );
    }
    return Image.file(
      file,
      fit: BoxFit.contain,
      errorBuilder: (_, __, ___) => Icon(
        Icons.broken_image_outlined,
        color: AppColors.dangerFor(context),
        size: 28,
      ),
    );
  }

  Future<void> _pickLogo() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: <String>['png', 'jpg', 'jpeg', 'webp'],
      );
      final path = picked?.files.single.path;
      if (path == null) return;
      // نسخ الشعار إلى مسار محكوم مملوك للتطبيق؛ يُحفظ معرّف الملف فقط
      // حتى لا يضيع الشعار عند نقل الملف الأصلي أو تغيير الجهاز.
      final stored = await BrandingStore.adopt(path);
      if (!mounted) return;
      _setCompanyLive('company_logo', stored);
      AppToast.info(context, 'تم اختيار الشعار — لا تنسَ الحفظ');
    } catch (e) {
      if (mounted) {
        AppToast.error(context, 'تعذّر اختيار الشعار',
            details: ErrorUtils.sanitize(e));
      }
    }
  }

  // ════════════════════════════════════════════════════════════════════════
  // 2) المظهر والواجهة
  // ════════════════════════════════════════════════════════════════════════
  Widget _buildAppearanceTab() {
    return Consumer<ThemeProvider>(
      builder: (context, themeProvider, _) {
        return _tabBody(TabIdx.appearance, <Widget>[
          _card(
            title: 'المظهر العام',
            icon: Icons.brightness_6_outlined,
            subtitle: 'يُطبَّق فوراً على هذا الجهاز ويُحفظ للمستخدم الحالي.',
            children: <Widget>[
              Text(
                'مظهر التطبيق',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.fieldLabelFor(context),
                ),
              ),
              const SizedBox(height: AppDimens.s2),
              SegmentedButton<String>(
                segments: const <ButtonSegment<String>>[
                  ButtonSegment<String>(
                    value: 'system',
                    label: Text('حسب النظام'),
                    icon: Icon(Icons.brightness_auto_outlined, size: 16),
                  ),
                  ButtonSegment<String>(
                    value: 'light',
                    label: Text('فاتح'),
                    icon: Icon(Icons.light_mode_outlined, size: 16),
                  ),
                  ButtonSegment<String>(
                    value: 'dark',
                    label: Text('داكن'),
                    icon: Icon(Icons.dark_mode_outlined, size: 16),
                  ),
                ],
                selected: <String>{themeProvider.modeAsString},
                showSelectedIcon: false,
                onSelectionChanged: (selection) {
                  final value = selection.first;
                  _setLive('ui_theme', value);
                  themeProvider.setMode(value);
                },
              ),
              const SizedBox(height: AppDimens.s4),
              Text(
                'لغة الواجهة',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.fieldLabelFor(context),
                ),
              ),
              const SizedBox(height: AppDimens.s2),
              SegmentedButton<String>(
                segments: const <ButtonSegment<String>>[
                  ButtonSegment<String>(value: 'ar', label: Text('العربية')),
                  ButtonSegment<String>(
                    value: 'en',
                    label: Text('English'),
                    enabled: false,
                  ),
                ],
                // المصدر `ThemeProvider` لا ثابت: تبديل اللغة يجب أن يُعيد
                // بناء `MaterialApp` بالاتجاه الجديد فوراً.
                selected: <String>{themeProvider.language},
                showSelectedIcon: false,
                onSelectionChanged: (selection) {
                  final value = selection.first;
                  _setLive('ui_language', value);
                  themeProvider.setLanguage(value);
                },
              ),
              const SizedBox(height: AppDimens.s2),
              _hint(
                'الإنجليزية غير مفعّلة بعد: نصوص الواجهة مكتوبة بالعربية مباشرة '
                'ولا توجد ملفات ترجمة (l10n) في التطبيق، لذا اختيار English '
                'سيعرض الواجهة عربية. عند إضافة الترجمة سيُفعَّل الخيار تلقائياً.',
              ),
            ],
          ),
          _card(
            title: 'الخطوط وحجم النص',
            icon: Icons.format_size_rounded,
            subtitle: 'يؤثر على كل الشاشات فور الحفظ بلا إعادة تشغيل.',
            children: <Widget>[
              _dropdown(
                'نوع الخط',
                themeProvider.fontFamily,
                const <String, String>{
                  'Cairo': 'Cairo (الافتراضي — مضمّن في التطبيق)',
                },
                (value) {
                  _setLive('ui_font_family', value);
                  themeProvider.setFontFamily(value);
                },
                icon: Icons.font_download_outlined,
              ),
              const SizedBox(height: AppDimens.s2),
              _hint(
                'الخط الوحيد المضمّن مع التطبيق هو Cairo؛ إضافة خطوط أخرى تتطلب '
                'تضمين ملفاتها في حزمة التطبيق.',
              ),
              const SizedBox(height: AppDimens.s3),
              Row(
                children: <Widget>[
                  Text(
                    'حجم الخط: ${(themeProvider.fontScale * 100).round()}%',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.fieldLabelFor(context),
                    ),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () {
                      _setLive('ui_font_scale', '1.0');
                      themeProvider.setFontScale(1.0);
                    },
                    child: const Text('إعادة للافتراضي'),
                  ),
                ],
              ),
              Slider(
                value: themeProvider.fontScale,
                min: ThemeProvider.minFontScale,
                max: ThemeProvider.maxFontScale,
                divisions: 9,
                label: '${(themeProvider.fontScale * 100).round()}%',
                onChanged: (value) {
                  _adv['ui_font_scale'] = value.toStringAsFixed(2);
                  themeProvider.setFontScale(value);
                  _markDirty();
                },
              ),
              _hint(
                'النطاق المسموح '
                '${(ThemeProvider.minFontScale * 100).round()}%–'
                '${(ThemeProvider.maxFontScale * 100).round()}% '
                'حفظاً لتناسق التخطيط ومنع القص.',
              ),
            ],
          ),
          _card(
            title: 'الحركات والاستجابة',
            icon: Icons.animation_rounded,
            subtitle: 'الحركات معطّلة تلقائياً إن كان النظام يطلب تقليل الحركة.',
            children: <Widget>[
              _switchRow(
                'وضع التباين العالي',
                'ui_high_contrast',
                subtitle: 'يشدّ النصوص والحدود والخلفيات إلى أقصى تباين (نص أسود '
                    'على أبيض أو أبيض على أسود) — مفيد لضعف البصر وشاشات '
                    'الإضاءة القوية. يعمل فوق الوضع الفاتح والداكن معاً، '
                    'ويُطبَّق فوراً على كل الشاشات.',
                onLocalChange: (value) => themeProvider.setHighContrast(value),
              ),
              const SizedBox(height: AppDimens.s2),
              _switchRow(
                'تفعيل الحركات والانتقالات',
                'ui_animations_enabled',
                subtitle: 'إيقافها يجعل التنقل فورياً وأخف على الأجهزة الضعيفة.',
                onLocalChange: (value) =>
                    themeProvider.setAnimationsEnabled(value),
              ),
              const SizedBox(height: AppDimens.s3),
              _dropdown(
                'سرعة الحركات',
                '${themeProvider.animationSpeed}',
                const <String, String>{
                  '0': 'بطيئة — انتقال ناعم',
                  '1': 'عادية — مُوصى بها',
                  '2': 'سريعة — استجابة فورية',
                },
                (value) {
                  final speed = int.tryParse(value) ?? 1;
                  _setLive('ui_animation_speed', value);
                  themeProvider.setAnimationSpeed(speed);
                },
                icon: Icons.speed_rounded,
              ),
              const SizedBox(height: AppDimens.s3),
              _grid(<Widget>[
                _field(
                  'مهلة الحفظ التلقائي (ثانية)',
                  _s('ui_auto_save_interval', fallback: '30'),
                  (v) => _set('ui_auto_save_interval', v),
                  numeric: true,
                  icon: Icons.timer_outlined,
                  storageKey: 'ui_auto_save_interval',
                ),
              ]),
              const SizedBox(height: AppDimens.s1),
              _switchRow(
                'طيّ القائمة الجانبية افتراضياً',
                'ui_sidebar_collapsed',
                subtitle: 'يُحفظ في النظام؛ الشريط الجانبي الحالي يتبع عرض '
                    'الشاشة فقط.',
                storageKey: 'ui_sidebar_collapsed',
              ),
              _switchRow(
                'إظهار التلميحات التوضيحية',
                'ui_show_tooltips',
                subtitle: 'يُحفظ في النظام؛ التلميحات تظهر دائماً في الواجهة '
                    'الحالية.',
                storageKey: 'ui_show_tooltips',
              ),
              _switchRow(
                'تأكيد قبل إغلاق النافذة',
                'ui_confirm_before_close',
                subtitle: 'يُطلب تأكيد عند الخروج من شاشة بها تعديلات غير محفوظة.',
              ),
              _switchRow(
                'إظهار شريط الحالة السفلي',
                'ui_show_status_bar',
                subtitle: 'غير مفعّل بعد — لا يوجد شريط حالة في الواجهة الحالية.',
                disabled: true,
              ),
            ],
          ),
        ]);
      },
    );
  }

  // ════════════════════════════════════════════════════════════════════════
  // 3) المحاسبة والعملات
  // ════════════════════════════════════════════════════════════════════════
  Widget _buildAccountingTab() {
    return _tabBody(TabIdx.accounting, <Widget>[
      _card(
        title: 'العملة الأساسية',
        icon: Icons.payments_outlined,
        subtitle: 'العملة التي تُخزَّن بها كل القيود والأرصدة في النظام.',
        children: <Widget>[
          _grid(<Widget>[
            _dropdown(
              'العملة الأساسية',
              _s('accounting_base_currency', fallback: 'USD'),
              _currencyItems,
              (value) => _setLive('accounting_base_currency', value),
              icon: Icons.attach_money_outlined,
            ),
            _dropdown(
              'عدد الخانات العشرية',
              _s('accounting_decimals', fallback: '2'),
              const <String, String>{
                '2': 'خانتان (0.00) — الأنسب للدينار والدولار',
                '3': 'ثلاث خانات (0.000) — للأسعار الدقيقة',
              },
              (value) => _setLive('accounting_decimals', value),
              icon: Icons.straighten_outlined,
            ),
          ]),
          const SizedBox(height: AppDimens.s2),
          _hint(
            'يُطبَّق عدد الخانات على عرض المبالغ وتقريبها في الفواتير والتقارير.',
          ),
        ],
      ),
      _card(
        title: 'الحسابات الافتراضية',
        icon: Icons.account_tree_outlined,
        subtitle: 'تُستخدم تلقائياً عند ترحيل الفواتير والقيود والسندات.',
        children: <Widget>[
          if (_accounts.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: AppDimens.s2),
              child: _hint('تعذّر تحميل دليل الحسابات — يمكنك إدخال رمز الحساب يدوياً.'),
            ),
          _grid(<Widget>[
            _accountField('حساب الصندوق الرئيسي', 'acc_cash_account'),
            _accountField('حساب المبيعات', 'acc_sales_account'),
            _accountField('حساب المشتريات', 'acc_purchases_account'),
            _accountField('حساب المخزون', 'acc_inventory_account'),
            _accountField('حساب العملاء (المدينون)', 'acc_customers_account'),
            _accountField('حساب الموردون (الدائنون)', 'acc_suppliers_account'),
            _accountField('حساب الأرباح المُبقاة', 'acc_retained_earnings_account'),
            _accountField('حساب فروق العملة', 'acc_fx_diff_account'),
          ]),
        ],
      ),
      _card(
        title: 'الترحيل والرقابة المحاسبية',
        icon: Icons.rule_outlined,
        subtitle: 'تحكم في طريقة توليد القيود وحماية القيود المرحّلة.',
        children: <Widget>[
          _switchRow(
            'ترحيل قيود الفواتير تلقائياً عند الحفظ',
            'auto_post_invoices',
            subtitle: 'إن أُوقف، تبقى الفاتورة مسودة حتى تُرحَّل يدوياً.',
          ),
          _switchRow(
            'ترحيل قيود السندات تلقائياً عند الحفظ',
            'auto_post_vouchers',
          ),
          _switchRow(
            'منع تعديل القيود المرحّلة',
            'block_edit_posted',
            subtitle: 'يلزم عكس القيد بدل تعديله — حماية لسلامة الدفاتر.',
          ),
          _switchRow(
            'إلزام مركز التكلفة في القيود',
            'cost_center_required',
          ),
        ],
      ),
    ]);
  }

  // ════════════════════════════════════════════════════════════════════════
  // 3) الفواتير والمبيعات ونقاط البيع
  // ════════════════════════════════════════════════════════════════════════
  Widget _buildInvoicingTab() {
    return _tabBody(TabIdx.invoicing, <Widget>[
      _card(
        title: 'ترقيم المستندات',
        icon: Icons.confirmation_number_outlined,
        subtitle: 'البادئة + الرقم الابتدائي لكل نوع مستند.',
        children: <Widget>[
          _grid(<Widget>[
            _field('بادئة الفواتير', _s('inv_prefix', fallback: 'INV-'),
                (v) => _set('inv_prefix', v),
                icon: Icons.receipt_outlined, storageKey: 'inv_prefix'),
            _field('رقم الفاتورة الابتدائي',
                _s('inv_start_number', fallback: '1'),
                (v) => _set('inv_start_number', v),
                numeric: true,
                icon: Icons.tag_outlined,
                storageKey: 'inv_start_number'),
            _field('بادئة عروض الأسعار', _s('quote_prefix', fallback: 'QT-'),
                (v) => _set('quote_prefix', v),
                icon: Icons.request_quote_outlined,
                storageKey: 'quote_prefix'),
            _field('رقم العرض الابتدائي',
                _s('quote_start_number', fallback: '1'),
                (v) => _set('quote_start_number', v),
                numeric: true,
                icon: Icons.tag_outlined,
                storageKey: 'quote_start_number'),
            _field('بادئة سندات القبض', _s('pay_prefix', fallback: 'PAY-'),
                (v) => _set('pay_prefix', v),
                icon: Icons.payments_outlined,
                storageKey: 'pay_prefix'),
            _field('رقم السند الابتدائي',
                _s('pay_start_number', fallback: '1'),
                (v) => _set('pay_start_number', v),
                numeric: true,
                icon: Icons.tag_outlined,
                storageKey: 'pay_start_number'),
          ]),
        ],
      ),
      _card(
        title: 'سياسة الدفع والتعديل',
        icon: Icons.tune_outlined,
        subtitle: 'صلاحيات تعديل الأسعار والخصومات وطريقة الدفع الافتراضية.',
        children: <Widget>[
          _grid(<Widget>[
            _dropdown(
              'نوع الدفع الافتراضي',
              _s('default_payment_type', fallback: 'cash'),
              const <String, String>{
                'cash': 'نقدي',
                'credit': 'آجل',
              },
              (value) => _setLive('default_payment_type', value),
              icon: Icons.credit_card_outlined,
            ),
            _field('الحد الأقصى للخصم (%)',
                _s('max_discount_percent', fallback: '0'),
                (v) => _set('max_discount_percent', v),
                numeric: true, icon: Icons.percent_outlined),
          ]),
          const SizedBox(height: AppDimens.s2),
          _switchRow(
            'السماح بتعديل سعر البيع يدوياً في الفاتورة',
            'allow_price_edit_invoice',
            subtitle: 'سياسة تُحفظ في النظام، لكن شاشة الفاتورة الحالية لا '
                'تقرأها بعد — التعديل اليدوي متاح دائماً.',
            storageKey: 'allow_price_edit_invoice',
          ),
          _switchRow(
            'السماح بتعديل السعر يدوياً في نقطة البيع',
            'allow_price_edit_pos',
            subtitle: 'سياسة تُحفظ في النظام، وشاشة نقطة البيع الحالية لا '
                'تقرأها بعد.',
            storageKey: 'allow_price_edit_pos',
          ),
          _switchRow(
            'السماح بخصم على مستوى السطر',
            'allow_line_discount',
          ),
          _switchRow(
            'السماح بخصم على مستوى الفاتورة',
            'allow_invoice_discount',
          ),
          _switchRow(
            'البيع السريع بالباركود في نقطة البيع',
            'pos_quick_barcode',
            subtitle: 'يُحفظ في النظام لميزة الباركود القادمة في نقطة البيع؛ '
                'الشاشة الحالية تعمل بالبحث اليدوي.',
            storageKey: 'pos_quick_barcode',
          ),
          _switchRow(
            'تحذير عند تجاوز سقف الائتمان للعميل',
            'credit_limit_warning',
          ),
        ],
      ),
    ]);
  }

  // ════════════════════════════════════════════════════════════════════════
  // 4) المخزون والمشتريات
  // ════════════════════════════════════════════════════════════════════════
  Widget _buildInventoryTab() {
    return _tabBody(TabIdx.inventory, <Widget>[
      _card(
        title: 'تقييم المخزون',
        icon: Icons.inventory_outlined,
        subtitle: 'طريقة احتساب كلفة البضاعة المباعة وقيمة المخزون.',
        children: <Widget>[
          _grid(<Widget>[
            _dropdown(
              'طريقة التقييم',
              _s('inventory_valuation_method', fallback: 'weighted_average'),
              const <String, String>{
                'weighted_average': 'المتوسط المرجّح',
                'fifo': 'الوارد أولاً صادر أولاً (FIFO)',
              },
              (value) => _setLive('inventory_valuation_method', value),
              icon: Icons.calculate_outlined,
              storageKey: 'inventory_valuation_method',
            ),
            _dropdown(
              'المستودع الافتراضي',
              _s('default_warehouse_id'),
              _warehouseItems,
              (value) => _setLive('default_warehouse_id', value),
              icon: Icons.warehouse_outlined,
            ),
          ]),
          if (_warehousesLoading)
            Padding(
              padding: const EdgeInsets.only(top: AppDimens.s2),
              child: Row(
                children: <Widget>[
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: AppDimens.s2),
                  _hint('جارٍ تحميل المستودعات…'),
                ],
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(top: AppDimens.s2),
              child: _hint(
                _warehouses.isEmpty
                    ? 'لا توجد مستودعات/مواقع معرّفة — أضفها من شاشة المواقع ثم أعد التحميل.'
                    : 'القائمة من شاشة «المواقع والمستودعات» — تُستخدم افتراضياً '
                        'في الفواتير والقيود الجديدة.',
              ),
            ),
        ],
      ),
      _card(
        title: 'ضوابط الرصيد والصلاحية',
        icon: Icons.shield_outlined,
        subtitle: 'تنبيهات المخزون وتتبّع الدفعات وتواريخ الانتهاء.',
        children: <Widget>[
          _switchRow(
            'السماح بالرصيد السالب',
            'allow_negative_stock',
            subtitle: 'يُمكِّن البيع عند نفاد الكمية — يُنصح بإيقافه للرقابة الصارمة.',
          ),
          _switchRow(
            'تنبيه المخزون المنخفض / حد الطلب',
            'min_stock_alert',
          ),
          _switchRow(
            'تتبّع تواريخ الانتهاء',
            'enable_expiry_tracking',
          ),
          _switchRow(
            'تتبّع أرقام الدفعات (Batch)',
            'enable_batch_tracking',
          ),
        ],
      ),
    ]);
  }

  // ════════════════════════════════════════════════════════════════════════
  // 5) الضرائب
  // ════════════════════════════════════════════════════════════════════════
  Widget _buildTaxTab() {
    return _tabBody(TabIdx.tax, <Widget>[
      _card(
        title: 'الضريبة على القيمة المضافة',
        icon: Icons.percent_outlined,
        subtitle: 'التفعيل العام والنسبة الافتراضية وطريقة احتساب السعر.',
        children: <Widget>[
          _switchRow(
            'تفعيل الضريبة في الفواتير والمشتريات',
            'tax_enabled',
          ),
          const SizedBox(height: AppDimens.s2),
          _grid(<Widget>[
            _field(
              'نسبة الضريبة الافتراضية (%)',
              _s('tax_default_rate', fallback: '15'),
              (v) => _set('tax_default_rate', v),
              numeric: true,
              icon: Icons.percent_outlined,
            ),
          ]),
          const SizedBox(height: AppDimens.s2),
          Text(
            'طريقة احتساب السعر',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.fieldLabelFor(context),
            ),
          ),
          const SizedBox(height: AppDimens.s2),
          SegmentedButton<String>(
            segments: const <ButtonSegment<String>>[
              ButtonSegment<String>(
                value: 'false',
                label: Text('السعر غير شامل الضريبة'),
              ),
              ButtonSegment<String>(
                value: 'true',
                label: Text('السعر شامل الضريبة'),
              ),
            ],
            selected: <String>{_b('tax_inclusive_pricing') ? 'true' : 'false'},
            showSelectedIcon: false,
            onSelectionChanged: (selection) =>
                _setLive('tax_inclusive_pricing', selection.first),
          ),
        ],
      ),
      _card(
        title: 'الشرائح الضريبية',
        icon: Icons.stacked_line_chart_outlined,
        subtitle: 'شرائح نسبية تُختار عند إدخال بنود الفاتورة (مثال: 15% / إعفاء).',
        children: <Widget>[
          if (_tiers.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: AppDimens.s2),
              child: _hint('لا توجد شرائح مضافة — تُستخدم النسبة الافتراضية أعلاه.'),
            ),
          for (int i = 0; i < _tiers.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: AppDimens.s2),
              child: Row(
                children: <Widget>[
                  Expanded(
                    flex: 3,
                    child: TextFormField(
                      key: ValueKey<String>('tier-name-$i-$_tierVersion'),
                      initialValue: '${_tiers[i]['name'] ?? ''}',
                      onChanged: (v) => _updateTier(i, 'name', v),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppColors.fieldTextFor(context),
                      ),
                      decoration: const InputDecoration(
                        labelText: 'اسم الشريحة',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppDimens.s2),
                  Expanded(
                    flex: 2,
                    child: TextFormField(
                      key: ValueKey<String>('tier-rate-$i-$_tierVersion'),
                      initialValue: '${_tiers[i]['rate'] ?? ''}',
                      onChanged: (v) => _updateTier(i, 'rate', v),
                      keyboardType: TextInputType.number,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppColors.fieldTextFor(context),
                      ),
                      decoration: const InputDecoration(
                        labelText: 'النسبة (%)',
                        isDense: true,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'حذف الشريحة',
                    icon: Icon(Icons.delete_outline,
                        color: AppColors.dangerFor(context)),
                    onPressed: () => _removeTier(i),
                  ),
                ],
              ),
            ),
          const SizedBox(height: AppDimens.s2),
          AppButton(
            label: 'إضافة شريحة ضريبية',
            icon: Icons.add,
            variant: AppButtonVariant.secondary,
            onPressed: _addTier,
          ),
        ],
      ),
    ]);
  }

  void _addTier() {
    setState(() {
      _tiers = <Map<String, dynamic>>[
        ..._tiers,
        <String, dynamic>{'name': '', 'rate': ''},
      ];
      _dirty = true;
      _tierVersion++;
    });
  }

  void _removeTier(int index) {
    if (index < 0 || index >= _tiers.length) return;
    setState(() {
      final next = List<Map<String, dynamic>>.from(_tiers)..removeAt(index);
      _tiers = next;
      _dirty = true;
      _tierVersion++;
    });
  }

  void _updateTier(int index, String field, String value) {
    if (index < 0 || index >= _tiers.length) return;
    _tiers[index][field] = value;
    _markDirty();
  }

  // ════════════════════════════════════════════════════════════════════════
  // 6) الطباعة والقوالب والتسميات
  // ════════════════════════════════════════════════════════════════════════
  Widget _buildPrintingTab() {
    return _tabBody(TabIdx.printing, <Widget>[
      _card(
        title: 'مقاس الطباعة الافتراضي',
        icon: Icons.print_outlined,
        subtitle: 'A4 للمستندات الرسمية، 80mm لطابعات الإيصالات الحرارية.',
        children: <Widget>[
          SegmentedButton<String>(
            segments: const <ButtonSegment<String>>[
              ButtonSegment<String>(
                value: 'A4',
                label: Text('A4'),
                icon: Icon(Icons.description_outlined, size: 16),
              ),
              ButtonSegment<String>(
                value: '80mm',
                label: Text('80mm'),
                icon: Icon(Icons.receipt_outlined, size: 16),
              ),
            ],
            selected: <String>{_s('print_paper_size', fallback: 'A4')},
            showSelectedIcon: false,
            onSelectionChanged: (selection) =>
                _setLive('print_paper_size', selection.first),
          ),
          const SizedBox(height: AppDimens.s3),
          _grid(<Widget>[
            _field(
              'عدد النسخ المطبوعة',
              _s('print_copies', fallback: '1'),
              (v) => _set('print_copies', v),
              numeric: true,
              icon: Icons.copy_outlined,
            ),
          ]),
        ],
      ),
      _card(
        title: 'الطابعة الافتراضية والاختبار',
        icon: Icons.print_rounded,
        subtitle: 'تُقرأ الطابعات من نظام التشغيل على هذا الجهاز.',
        children: <Widget>[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppDimens.s3),
            decoration: BoxDecoration(
              color: AppColors.scaffoldFor(context),
              borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
              border: Border.all(color: AppColors.borderFor(context)),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.print_outlined,
                  size: 18,
                  color: AppColors.textMutedFor(context),
                ),
                const SizedBox(width: AppDimens.s2),
                Expanded(
                  child: Text(
                    _s('print_printer_name').isEmpty
                        ? 'لم تُحدَّد طابعة — سيُستخدم حوار الطباعة في النظام.'
                        : _s('print_printer_name'),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.fieldTextFor(context),
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: AppDimens.s2),
                AppButton(
                  label: 'اختيار طابعة',
                  icon: Icons.devices_other_outlined,
                  variant: AppButtonVariant.secondary,
                  compact: true,
                  onPressed: _printersLoading ? null : _pickPrinter,
                ),
                if (_s('print_printer_name').isNotEmpty) ...<Widget>[
                  const SizedBox(width: AppDimens.s1),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'مسح الطابعة المحدّدة',
                    icon: const Icon(Icons.clear, size: 16),
                    onPressed: () => _setLive('print_printer_name', ''),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppDimens.s2),
          Wrap(
            spacing: AppDimens.s2,
            runSpacing: AppDimens.s2,
            children: <Widget>[
              AppButton(
                label: 'معاينة PDF تجريبية',
                icon: Icons.picture_as_pdf_outlined,
                variant: AppButtonVariant.secondary,
                compact: true,
                loading: _trialBusy,
                onPressed: _trialBusy ? null : _previewTrialPdf,
              ),
              AppButton(
                label: 'طباعة تجريبية',
                icon: Icons.print_outlined,
                compact: true,
                loading: _trialBusy,
                onPressed: _trialBusy ? null : _printTrial,
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s2),
          _hint(
            'الاختبار يستخدم فاتورة نموذجية بالتسميات والمقاس الحاليين — '
            'لا يُنشئ أي مستند محاسبي ولا يمسّ بياناتك.',
          ),
          if (_printersError != null) ...<Widget>[
            const SizedBox(height: AppDimens.s1),
            Text(
              'تعذّر قراءة الطابعات: $_printersError',
              style: TextStyle(fontSize: 11.5, color: AppColors.dangerFor(context)),
            ),
          ],
        ],
      ),
      _card(
        title: 'عناصر ترويسة وتذييل الفاتورة',
        icon: Icons.fact_check_outlined,
        subtitle: 'تحكم في العناصر الظاهرة على المستند المطبوع.',
        children: <Widget>[
          _switchRow('طباعة شعار المنشأة', 'print_show_logo'),
          _switchRow('طباعة الرقم الضريبي', 'print_show_tax_number'),
          _switchRow('طباعة باركود الفاتورة', 'print_show_barcode'),
          _switchRow('مساحة توقيع المستلم', 'print_show_signature'),
          const SizedBox(height: AppDimens.s2),
          _field(
            'نص التذييل المخصص',
            _s('print_footer_text'),
            (v) => _set('print_footer_text', v),
            hint: 'مثال: البضاعة المباعة لا تُرد ولا تُستبدل بعد 3 أيام',
            maxLines: 3,
          ),
        ],
      ),
      _card(
        title: 'مصطلحات الأطراف والبنود',
        icon: Icons.text_fields_outlined,
        subtitle: 'يظهر المصطلح في كل الشاشات والمستندات المطبوعة.',
        children: <Widget>[
          _grid(<Widget>[
            _field(
              'تسمية الطرف المدين (العميل)',
              _s('term_customer', fallback: 'العميل'),
              (v) => _set('term_customer', v),
              hint: 'العميل / المستفيد / المريض',
              icon: Icons.person_outline,
            ),
            _field(
              'تسمية المورد',
              _s('term_supplier', fallback: 'المورد'),
              (v) => _set('term_supplier', v),
              icon: Icons.local_shipping_outlined,
            ),
            _field(
              'تسمية المستند (فاتورة)',
              _s('term_invoice', fallback: 'فاتورة'),
              (v) => _set('term_invoice', v),
              icon: Icons.receipt_long_outlined,
            ),
            _field(
              'تسمية البند (صنف)',
              _s('term_item', fallback: 'صنف'),
              (v) => _set('term_item', v),
              icon: Icons.category_outlined,
            ),
          ]),
        ],
      ),
      _card(
        title: 'معاينة سريعة',
        icon: Icons.preview_outlined,
        subtitle: 'ملخّص ما سيظهر على المستند المطبوع.',
        children: <Widget>[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppDimens.s3),
            decoration: BoxDecoration(
              color: AppColors.scaffoldFor(context),
              borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
              border: Border.all(color: AppColors.borderFor(context)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '${_company['company_name'] ?? 'اسم المنشأة'} — '
                  '${_s('term_invoice', fallback: 'فاتورة')}',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: AppColors.fieldLabelFor(context),
                  ),
                ),
                const SizedBox(height: AppDimens.s1),
                _hint(
                  'المقاس: ${_s('print_paper_size', fallback: 'A4')} • '
                  'النسخ: ${_s('print_copies', fallback: '1')} • '
                  '${_b('print_show_logo') ? 'الشعار ظاهر' : 'بدون شعار'} • '
                  '${_b('print_show_tax_number') ? 'الرقم الضريبي ظاهر' : 'بدون رقم ضريبي'}',
                ),
                const SizedBox(height: AppDimens.s1),
                _hint(
                  'الطرف: ${_s('term_customer', fallback: 'العميل')} • '
                  'البند: ${_s('term_item', fallback: 'صنف')}',
                ),
                if (_s('print_footer_text').isNotEmpty) ...<Widget>[
                  const SizedBox(height: AppDimens.s2),
                  Text(
                    _s('print_footer_text'),
                    style: TextStyle(
                      fontSize: 12,
                      fontStyle: FontStyle.italic,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textMutedFor(context),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    ]);
  }

  // ════════════════════════════════════════════════════════════════════════
  // 7) النسخ الاحتياطي والصيانة
  // ════════════════════════════════════════════════════════════════════════
  Widget _buildBackupTab() {
    return _tabBody(TabIdx.backup, <Widget>[
      _card(
        title: 'حالة النظام والتخزين',
        icon: Icons.monitor_heart_outlined,
        subtitle: 'معلومات مباشرة عن النظام والبيانات.',
        children: <Widget>[
          Row(
            children: <Widget>[
              if (_maintenanceLoading)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              const Spacer(),
              TextButton.icon(
                onPressed: _maintenanceLoading ? null : _loadMaintenanceInfo,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('تحديث'),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s2),
          _grid(<Widget>[
            _infoTile('مجلد النسخ الاحتياطي',
                '${_maintenance['backup_folder'] ?? 'E:\\backups'}',
                Icons.folder_outlined, copyable: true),
            _infoTile('حجم البيانات',
                '${_maintenance['db_size'] ?? '—'}', Icons.storage_outlined),
            _infoTile('عدد الجداول',
                '${_maintenance['table_count'] ?? '—'}', Icons.table_chart_outlined),
            _infoTile('عدد النسخ الاحتياطية',
                '${_maintenance['backup_count'] ?? '0'}', Icons.inventory_outlined),
          ]),
        ],
      ),
      _card(
        title: 'إنشاء نسخة احتياطية',
        icon: Icons.cloud_download_outlined,
        subtitle: 'نسخة مضغوطة من بيانات النظام تُحفظ في مجلد النسخ.',
        children: <Widget>[
          if (_denyAdminReason != null)
            _hint('$_denyAdminReason — سيبقى النظام يفرض ذلك.'),
          AppButton(
            label: 'إنشاء نسخة احتياطية الآن',
            icon: Icons.backup_outlined,
            variant: AppButtonVariant.primary,
            expanded: true,
            loading: _backupBusy,
            onPressed: _denyAdminReason == null ? _createBackup : null,
          ),
          if (_backupInfo != null) ...<Widget>[
            const SizedBox(height: AppDimens.s3),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppDimens.s3),
              decoration: BoxDecoration(
                color: AppColors.successContainerFor(context),
                borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
                border: Border.all(
                  color: AppColors.successFor(context).withValues(alpha: 0.3),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.check_circle,
                        color: AppColors.successFor(context),
                        size: 18,
                      ),
                      const SizedBox(width: AppDimens.s2),
                      Expanded(
                        child: Text(
                          'تم إنشاء النسخة: ${_backupInfo!['filename'] ?? '–'}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: AppColors.fieldLabelFor(context),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppDimens.s1),
                  _hint('الحجم: ${_backupInfo!['size_mb'] ?? 0} ميغابايت'),
                  _hint('تاريخ الإنشاء: ${_backupInfo!['created_at'] ?? '–'}'),
                ],
              ),
            ),
          ],
        ],
      ),
      _card(
        title: 'النسخ الاحتياطية المحفوظة',
        icon: Icons.list_alt_outlined,
        subtitle: 'يمكنك تنزيل أي نسخة أو استعادتها مباشرة.',
        children: <Widget>[
          if (_backupsLoading)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(AppDimens.s3),
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else if (_backups.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppDimens.s3),
              child: Column(
                children: <Widget>[
                  Icon(
                    Icons.inbox_outlined,
                    size: 44,
                    color: AppColors.textMutedFor(context).withValues(alpha: 0.5),
                  ),
                  const SizedBox(height: AppDimens.s2),
                  _hint('لا توجد نسخ احتياطية متاحة'),
                ],
              ),
            )
          else
            for (final backup in _backups)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.backup_outlined,
                    color: AppColors.primaryTextFor(context)),
                title: Text(
                  '${backup['filename'] ?? '–'}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.fieldLabelFor(context),
                  ),
                ),
                subtitle: _hint(
                  'الحجم: ${backup['size_mb'] ?? 0} MB • ${backup['created_at'] ?? '–'}',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    IconButton(
                      tooltip: _denyAdminReason ?? 'تنزيل النسخة',
                      icon: const Icon(Icons.download_outlined),
                      onPressed: _denyAdminReason == null
                          ? () => _downloadBackup(backup['filename'])
                          : null,
                    ),
                    IconButton(
                      tooltip: _denyAdminReason ?? 'استعادة هذه النسخة',
                      icon: Icon(
                        Icons.restore,
                        color: _denyAdminReason == null
                            ? AppColors.warningFor(context)
                            : AppColors.textMutedFor(context),
                      ),
                      onPressed: _denyAdminReason == null
                          ? () => _confirmRestore(backup['filename'])
                          : null,
                    ),
                  ],
                ),
              ),
        ],
      ),
      _card(
        title: 'استعادة نسخة احتياطية',
        icon: Icons.settings_backup_restore_outlined,
        subtitle: 'تحذير: تكتب فوق جميع البيانات الحالية — تُؤخذ نسخة وقائية قبلها تلقائياً.',
        children: <Widget>[
          Builder(
            builder: (context) {
              final available = _backups
                  .map((b) => '${b['filename'] ?? ''}')
                  .where((f) => f.isNotEmpty)
                  .toList(growable: false);
              final typed = _restoreFilenameCtrl.text.trim();
              final valid = typed.isNotEmpty && available.contains(typed);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _restoreFilenameCtrl,
                          onChanged: (_) => setState(() {}),
                          textDirection: TextDirection.ltr,
                          textInputAction: TextInputAction.done,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppColors.fieldTextFor(context),
                          ),
                          decoration: const InputDecoration(
                            labelText: 'اسم ملف النسخة المراد استعادتها',
                            hintText:
                                'مثال: ya_seen_erp_backup_20261124_120000.dump',
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppDimens.s2),
                      IconButton(
                        tooltip: _denyAdminReason ??
                            'اختيار ملف من الجهاز',
                        icon: const Icon(Icons.folder_open_outlined),
                        onPressed: _denyAdminReason == null
                            ? _pickRestoreFile
                            : null,
                      ),
                    ],
                  ),
                  const SizedBox(height: AppDimens.s2),
                  if (available.isNotEmpty)
                    _dropdown(
                      'أو اختر من النسخ الموجودة على هذا الجهاز',
                      valid ? typed : '',
                      <String, String>{
                        '': '— اختر نسخة —',
                        for (final name in available) name: name,
                      },
                      (value) {
                        setState(() {
                          _restoreFilenameCtrl.text = value;
                        });
                      },
                      icon: Icons.list_alt_outlined,
                    ),
                  const SizedBox(height: AppDimens.s2),
                  if (typed.isNotEmpty && !valid)
                    Row(
                      children: <Widget>[
                        Icon(
                          Icons.error_outline,
                          size: 16,
                          color: AppColors.dangerFor(context),
                        ),
                        const SizedBox(width: AppDimens.s1),
                        Expanded(
                          child: Text(
                            'لا توجد نسخة بهذا الاسم على هذا الجهاز — تأكد من '
                            'الاسم أو ارفع الملف أولاً إلى مجلد النسخ.',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppColors.dangerFor(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(height: AppDimens.s3),
                  AppButton(
                    label: 'استعادة النسخة المختارة',
                    icon: Icons.restore,
                    variant: AppButtonVariant.danger,
                    expanded: true,
                    loading: _restoreBusy,
                    onPressed:
                        valid && _denyAdminReason == null ? _restoreBackup : null,
                  ),
                  if (_denyAdminReason != null) ...<Widget>[
                    const SizedBox(height: AppDimens.s2),
                    _hint('$_denyAdminReason — سيبقى النظام يفرض ذلك.'),
                  ],
                  const SizedBox(height: AppDimens.s3),
                  _hint(
                    'دائماً تُؤخذ نسخة أمان تلقائية قبل الكتابة، '
                    'تُسمّى ya_seen_erp_safety_before_restore_<التاريخ>.dump '
                    'وتُحفظ في مجلد النسخ نفسه — يمكنك الرجوع إليها إن فشلت '
                    'الاستعادة أو أردت التراجع.',
                  ),
                ],
              );
            },
          ),
        ],
      ),
      _card(
        title: 'مزامنة Google Drive',
        icon: Icons.cloud_outlined,
        subtitle: 'رفع النسخ الاحتياطية إلى السحابة ومزامنتها تلقائياً.',
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                _googleSync['auth_status'] == 'connected'
                    ? Icons.check_circle
                    : Icons.link_off,
                size: 18,
                color: _googleSync['auth_status'] == 'connected'
                    ? AppColors.successFor(context)
                    : AppColors.textMutedFor(context).withValues(alpha: 0.7),
              ),
              const SizedBox(width: AppDimens.s2),
              Expanded(
                child: _hint(
                  _googleSync['auth_status'] == 'connected'
                      ? 'الحساب مرتبط — آخر مزامنة: ${_googleSync['last_sync_at'] ?? 'لا يوجد'}'
                      : 'الحساب غير مرتبط — ارفع ملف بيانات الاعتماد ثم ابدأ التفويض.',
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s2),
          _googleBusy
              ? const Padding(
                  padding: EdgeInsets.all(AppDimens.s3),
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              : Wrap(
                  spacing: AppDimens.s2,
                  runSpacing: AppDimens.s2,
                  children: <Widget>[
                    AppButton(
                      label: 'رفع بيانات الاعتماد (JSON)',
                      icon: Icons.upload_file_outlined,
                      variant: AppButtonVariant.secondary,
                      onPressed: _pickAndUploadGoogleCredentials,
                    ),
                    AppButton(
                      label: 'بدء التفويض',
                      icon: Icons.login_outlined,
                      variant: AppButtonVariant.secondary,
                      onPressed: _startGoogleAuth,
                    ),
                    AppButton(
                      label: 'مزامنة الآن',
                      icon: Icons.sync_outlined,
                      variant: AppButtonVariant.secondary,
                      onPressed: _syncNow,
                    ),
                    AppButton(
                      label: 'إعادة تعيين / إلغاء الربط',
                      icon: Icons.link_off,
                      variant: AppButtonVariant.cancel,
                      onPressed: _resetGoogleAuth,
                    ),
                  ],
                ),
          const SizedBox(height: AppDimens.s2),
          _switchRow(
            'تفعيل المزامنة التلقائية مع Google Drive',
            'google_sync',
            storageKey: 'google_sync_enabled',
          ),
        ],
      ),
      _card(
        title: 'معلومات النظام',
        icon: Icons.info_outline,
        children: <Widget>[
          _hint('النظام: YAseen ERP لسطح المكتب • '
              'البيانات: محفوظة على هذا الجهاز • '
              'اللغة: العربية'),
          const SizedBox(height: AppDimens.s1),
          _hint('الإصدار: $_appVersionLabel — © 2026 YAseen ERP. جميع الحقوق محفوظة.'),
          const SizedBox(height: AppDimens.s1),
          _hint(
            'بطاقة «الأمان والجلسات» انتقلت إلى تبويب مستقل لتجميع '
            'سياسات الحماية معاً — راجع تبويب الأمان.',
          ),
        ],
      ),
    ]);
  }

  // ════════════════════════════════════════════════════════════════════════
  // تبويب الأمان والجلسات
  // ════════════════════════════════════════════════════════════════════════
  Widget _buildSecurityTab() {
    final linked = _googleSync['auth_status'] == 'connected';
    return _tabBody(TabIdx.security, <Widget>[
      _card(
        title: 'كلمات المرور',
        icon: Icons.password_outlined,
        subtitle: 'تنطبق على إنشاء الحسابات وتغيير كلمة المرور من شاشة المستخدمين.',
        children: <Widget>[
          _switchRow(
            'إلزام كلمة مرور قوية',
            'sec_require_strong_password',
            subtitle: 'حروف كبيرة وصغيرة وأرقام ورموز بحد أدنى للطول.',
            storageKey: 'sec_require_strong_password',
          ),
          const SizedBox(height: AppDimens.s2),
          _grid(<Widget>[
            _field(
              'أقل طول لكلمة المرور',
              _s('sec_password_min_length', fallback: '8'),
              (v) => _set('sec_password_min_length', v),
              numeric: true,
              errorText: _numericError('sec_password_min_length'),
              icon: Icons.password_outlined,
              storageKey: 'sec_password_min_length',
            ),
            _field(
              'عدد محاولات الدخول المسموحة',
              _s('sec_max_login_attempts', fallback: '5'),
              (v) => _set('sec_max_login_attempts', v),
              numeric: true,
              errorText: _numericError('sec_max_login_attempts'),
              icon: Icons.lock_reset_outlined,
              storageKey: 'sec_max_login_attempts',
            ),
          ]),
        ],
      ),
      _card(
        title: 'الجلسات',
        icon: Icons.timer_outlined,
        subtitle: 'إغلاق تلقائي للجلسة الخاملة حمايةً للأجهزة المشتركة.',
        children: <Widget>[
          _grid(<Widget>[
            _field(
              'مهلة الجلسة (دقيقة)',
              _s('sec_session_timeout_minutes', fallback: '60'),
              (v) => _set('sec_session_timeout_minutes', v),
              numeric: true,
              errorText: _numericError('sec_session_timeout_minutes'),
              icon: Icons.timer_outlined,
              storageKey: 'sec_session_timeout_minutes',
            ),
          ]),
          const SizedBox(height: AppDimens.s2),
          _hint(
            'التسجيل في النظام يفرض مهلة أيضاً؛ القيمة هنا للعرض '
            'والتنبيه المبكر في الواجهة.',
          ),
          const SizedBox(height: AppDimens.s3),
          AppButton(
            label: 'الخروج من الجلسة الحالية',
            icon: Icons.logout_rounded,
            variant: AppButtonVariant.cancel,
            onPressed: () => context.go('/login'),
          ),
        ],
      ),
      _card(
        title: 'سجل التدقيق',
        icon: Icons.history_rounded,
        subtitle: 'كل تعديل إعداد يُسجَّل مع المستخدم والوقت — للمراجعة والمساءلة.',
        children: <Widget>[
          _switchRow(
            'تفعيل سجل التغييرات',
            'sec_audit_log_enabled',
            subtitle: 'إيقافه يقلّل حجم البيانات لكنه يفقدك أثر التغييرات.',
            storageKey: 'sec_audit_log_enabled',
          ),
          const SizedBox(height: AppDimens.s2),
          Wrap(
            spacing: AppDimens.s2,
            runSpacing: AppDimens.s2,
            children: <Widget>[
              _linkChip(
                'فتح سجل التدقيق',
                Icons.history_rounded,
                '/audit',
                'accounting.view_audit_log',
              ),
              _linkChip(
                'الأدوار والصلاحيات',
                Icons.admin_panel_settings_outlined,
                '/roles',
                null,
              ),
              _linkChip(
                'المستخدمون',
                Icons.people_alt_outlined,
                '/users',
                'settings.manage_users',
              ),
            ],
          ),
        ],
      ),
      _card(
        title: 'المزامنة السحابية والأمان',
        icon: Icons.cloud_outlined,
        subtitle: 'حالة الربط بـ Google Drive وتأثيرها على خصوصية البيانات.',
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                linked ? Icons.check_circle : Icons.link_off,
                size: 18,
                color: linked
                    ? AppColors.successFor(context)
                    : AppColors.textMutedFor(context).withValues(alpha: 0.7),
              ),
              const SizedBox(width: AppDimens.s2),
              Expanded(
                child: _hint(
                  linked
                      ? 'الحساب مرتبط — آخر مزامنة: ${_googleSync['last_sync_at'] ?? 'لا يوجد'}'
                      : 'الحساب غير مرتبط — اربطه من تبويب النسخ الاحتياطي.',
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s2),
          _hint(
            'النسخ الاحتياطية تحتوي بيانات المنشأة الكاملة؛ ربط حساب سحابي '
            'يعني خروجها من جهازك. راجع سياسة الجهاز قبل التفعيل.',
          ),
        ],
      ),
      _card(
        title: 'حدود هذه الشاشة',
        icon: Icons.info_outline,
        children: <Widget>[
          _hint(
            'سياسات كلمات المرور والجلسات معروضة هنا للحفظ والتوثيق، وتُفرَض '
            'الحدود الحاسمة للنظام. ما يظهر بوسم «محفوظ — غير مؤثر» يُخزَّن '
            'في النظام دون أن يقرأه أي مكوّن بعد.',
          ),
        ],
      ),
    ]);
  }

  // ════════════════════════════════════════════════════════════════════════
  // تبويب المساعد الذكي (AI / OpenCode)
  // ════════════════════════════════════════════════════════════════════════
  // ثلاث بطاقات فقط:
  //   1) الاتصال: الحالة + المسار المكتشَف + اتصال/قطع/اختيار يدوي.
  //   2) الخطط والنماذج: مجاني حصراً + المدفوعة + النموذج الافتراضي.
  //   3) الأمان والخصوصية: وضع المسودات الإلزامي + ما يُشاركه السياق.
  // لا يوجد زر حفظ هنا — الشريط السفلي «حفظ كافة الإعدادات» هو الوحيد.
  // ════════════════════════════════════════════════════════════════════════

  /// بطاقة «مزوّدات الذكاء الاصطناعي»: اختيار المزوّد، عنوانه ونموذجه،
  /// مفتاحه (يُخزَّن مشفَّراً في الخادم ولا يُعاد أبداً)، ثم اختبار وحفظ.
  Widget _aiProviderCard() {
    final selected = _aiSelectedProvider;
    final providerId = _aiSelectedProviderId;
    final isLocal = selected?.isLocal == true;
    final canManage = _aiCanManage;
    final timeoutText = _s('ai_provider_timeout');

    // قائمة المزوّدين: تُحمَّل مرّة عند فتح الشاشة ومرّة بعد كل حفظ.
    if (_aiProviders.isNotEmpty) {
      final items = _aiProviderItems;
      // انحدار: المزوّد المحفوظ لم يعد ضمن القائمة.
      if (!items.containsKey(_s('ai_provider_id'))) {
        _adv['ai_provider_id'] = items.keys.first;
      }
    }
    final providerValue =
        _aiProviderItems.containsKey(_s('ai_provider_id')) ? _s('ai_provider_id') : '';

    final report = _aiTestReport;
    final tested = _aiTestTarget == providerId && report.isNotEmpty;
    final testConnected = report['connected'] == true;

    // البطاقة مقسّمة إلى ثلاث بطاقات فرعية (نفس المحتوى وبنفس الترتيب، بلا
    // فقدان أي حقل أو زرّ): «الاتصال والمزوّد» ← «الأمان والمفاتيح» ←
    // «النماذج والبديل الاحتياطي». التقسيم هنا (لا في `_buildAiTab`) حتى
    // يبقى التبويب يقرأ كقائمة أقسام واضحة وتبقى البطاقة قابلة للاختبار.
    final List<Widget> connectionChildren = <Widget>[
      if (_aiCanManage == false && _aiDenyReason.isNotEmpty) ...<Widget>[
        _hint(_aiDenyReason),
        const SizedBox(height: AppDimens.s2),
      ],
        if (_aiProvidersLoading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppDimens.s2),
            child: Row(
              children: <Widget>[
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: AppDimens.s2),
                Text(
                  'جاري تحميل قائمة المزوّدين…',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textMutedFor(context),
                  ),
                ),
              ],
            ),
          ),
        if (_aiProviders.isEmpty && !_aiProvidersLoading) ...<Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: _hint('تعذّر تحميل قائمة المزوّدين. أعد المحاولة.'),
              ),
              const SizedBox(width: AppDimens.s2),
              IconButton(
                tooltip: 'إعادة تحميل المزوّدين',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.refresh, size: 18),
                onPressed: _aiProviderBusy ? null : _loadAiProviders,
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s2),
        ],
        _grid(<Widget>[
          _dropdown(
            'مزوّد الذكاء الاصطناعي',
            providerValue,
            _aiProviderItems,
            (value) {
              setState(() {
                _adv['ai_provider_id'] = value;
                _dirty = true;
                _aiTestReport = <String, dynamic>{};
                _aiTestTarget = '';
                _aiKeyClear = false;
                _draftVersion++;
              });
            },
            icon: Icons.dns_outlined,
            enabled: canManage && !_aiProviderBusy,
          ),
          _field(
            'عنوان المزوّد (Base URL)',
            _s('ai_base_url'),
            (v) => _set('ai_base_url', v.trim()),
            hint: isLocal
                ? 'يُدار محلياً — لا يحتاج عنواناً'
                : (selected?.defaultBaseUrl.isNotEmpty == true
                    ? 'الافتراضي: ${selected?.defaultBaseUrl}'
                    : 'https://…'),
            icon: Icons.link_outlined,
            enabled: canManage && !_aiProviderBusy && !isLocal,
          ),
          _field(
            'مهلة الاتصال (ثانية)',
            timeoutText,
            (v) => _set('ai_provider_timeout', v.trim()),
            hint: 'من 5 إلى 600 ثانية',
            icon: Icons.timer_outlined,
            numeric: true,
            enabled: canManage && !_aiProviderBusy,
          ),
        ]),
        const SizedBox(height: AppDimens.s2),
        _switchRow(
          'تفعيل المزوّد المختار',
          'ai_enabled',
          subtitle: 'عند الإيقاف يبقى الإعداد محفوظاً لكن لا يُستخدم في المحادثة.',
          disabled: !canManage || _aiProviderBusy,
        ),
        const SizedBox(height: AppDimens.s2),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _card(
          title: 'المزوّد النشط (نوعه وعنوانه ومهلته)',
          icon: Icons.dns_outlined,
          subtitle: 'يعمل النظام مع المزوّد المحلي أو أي مزوّد سحابي. المفتاح '
              'يُخزَّن مشفَّراً على هذا الجهاز ولا يُعاد عرضه أبداً.',
          children: <Widget>[
            ...connectionChildren,
          ],
        ),
        const SizedBox(height: AppDimens.s4),
        _card(
          title: 'النماذج والبديل الاحتياطي',
          icon: Icons.memory_outlined,
          subtitle: 'النموذج الافتراضي يُستخدم في المحادثة، والمزوّد الاحتياطي '
              'لا يُستدعى إلا إذا فشل المزوّد النشط.',
          children: <Widget>[
            // اختيار النموذج الافتراضي من قائمة الخادم الحقيقية مع تصنيف
            // كل نموذج (محلي/مجاني/مدفوع) — لا كتابة يدوية لاسم نموذج.
            _dropdown(
              'النموذج الافتراضي',
              _s('ai_default_model'),
              _aiModelItems(_s('ai_default_model')),
              (value) => _setLive('ai_default_model', value),
              icon: Icons.memory_outlined,
              enabled: canManage && !_aiProviderBusy && !isLocal,
            ),
            if (isLocal) ...<Widget>[
              const SizedBox(height: AppDimens.s1),
              _hint('المزوّد المحلي يحدّد نموذجه بنفسه — لا حاجة لاختيار يدوي.'),
            ] else if (selected?.defaultModel.isNotEmpty == true) ...<Widget>[
              const SizedBox(height: AppDimens.s1),
              _hint('الافتراضي المعلَن من المزوّد: ${selected?.defaultModel}'),
            ],
            const SizedBox(height: AppDimens.s2),
            _dropdown(
              'المزوّد الاحتياطي عند فشل النشط',
              _s('ai_fallback_provider_id'),
              <String, String>{
                '': '— بلا مزوّد احتياطي —',
                ..._aiProviderItems,
              },
              (value) => _setLive('ai_fallback_provider_id', value),
              icon: Icons.swap_horiz_outlined,
              enabled: canManage && !_aiProviderBusy,
            ),
          ],
        ),
        const SizedBox(height: AppDimens.s4),
        _card(
          title: 'الأمان والمفاتيح',
          icon: Icons.key_outlined,
          subtitle: 'المفتاح لا يُحفظ في مسودة الإعدادات ولا يُعاد إليك أبداً — '
              'يُرسل مرّة واحدة إلى المخزن المشفَّر على الخادم.',
          children: <Widget>[
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppDimens.s3),
          decoration: BoxDecoration(
            color: AppColors.scaffoldFor(context),
            borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
            border: Border.all(color: AppColors.borderFor(context)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(
                    selected?.hasKey == true
                        ? Icons.verified_user_outlined
                        : Icons.key_off_outlined,
                    size: 18,
                    color: selected?.hasKey == true
                        ? AppColors.successFor(context)
                        : AppColors.textMutedFor(context),
                  ),
                  const SizedBox(width: AppDimens.s2),
                  Expanded(
                    child: Text(
                      _aiKeyStateLabel(selected),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textFor(context),
                      ),
                    ),
                  ),
                  if (selected != null && selected.needsKey)
                    Text(
                      _aiKeyClear ? 'سيُمسح عند الحفظ' : '',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.dangerFor(context),
                      ),
                    ),
                ],
              ),
              if (selected?.needsKey == true) ...<Widget>[
                const SizedBox(height: AppDimens.s2),
                TextField(
                  key: ValueKey<String>('ai-key-$_draftVersion'),
                  controller: _aiKeyCtrl,
                  obscureText: true,
                  enabled: canManage && !_aiProviderBusy,
                  textInputAction: TextInputAction.done,
                  onTapOutside: (_) => FocusScope.of(context).unfocus(),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.fieldTextFor(context),
                  ),
                  decoration: InputDecoration(
                    labelText: 'مفتاح وصول جديد',
                    hintText: selected?.hasKey == true
                        ? 'اتركه فارغاً للإبقاء على المفتاح المحفوظ'
                        : 'الصق المفتاح هنا',
                    isDense: true,
                    prefixIcon: const Icon(Icons.key_outlined, size: 18),
                  ),
                ),
                const SizedBox(height: AppDimens.s1),
                _hint('الحقل لا يُحفظ في مسودة الإعدادات؛ يُرسل مباشرة إلى '
                    'المخزن المشفَّر عند الضغط على «حفظ إعداد المزوّد».'),
                if (selected?.hasKey == true) ...<Widget>[
                  const SizedBox(height: AppDimens.s1),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: (canManage && !_aiProviderBusy)
                          ? () => setState(() => _aiKeyClear = !_aiKeyClear)
                          : null,
                      icon: Icon(
                        _aiKeyClear
                            ? Icons.undo_outlined
                            : Icons.delete_outline,
                        size: 16,
                      ),
                      label: Text(_aiKeyClear
                          ? 'إلغاء مسح المفتاح'
                          : 'مسح المفتاح المحفوظ'),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
        const SizedBox(height: AppDimens.s2),
        if (tested) ...<Widget>[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppDimens.s2),
            decoration: BoxDecoration(
              color: AppColors.scaffoldFor(context),
              borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
              border: Border.all(
                color: testConnected
                    ? AppColors.successFor(context)
                    : AppColors.dangerFor(context),
              ),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  testConnected ? Icons.check_circle_outline : Icons.error_outline,
                  size: 18,
                  color: testConnected
                      ? AppColors.successFor(context)
                      : AppColors.dangerFor(context),
                ),
                const SizedBox(width: AppDimens.s2),
                Expanded(
                  child: Text(
                    testConnected
                        ? 'الاتصال ناجح'
                            '${(report['version'] ?? '').toString().isEmpty ? '' : ' · الإصدار ${report['version']}'}'
                        : 'تعذّر الاتصال: ${_aiTestFailureLabel(report)}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: testConnected
                          ? AppColors.successFor(context)
                          : AppColors.dangerFor(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppDimens.s2),
        ],
        Wrap(
          spacing: AppDimens.s3,
          runSpacing: AppDimens.s2,
          children: <Widget>[
            AppButton(
              label: 'اختبار الاتصال',
              icon: Icons.network_check_outlined,
              variant: AppButtonVariant.secondary,
              loading: _aiProviderBusy,
              onPressed: (canManage && !_aiProviderBusy) ? _aiTestProvider : null,
            ),
            AppButton(
              label: 'حفظ إعداد المزوّد',
              icon: Icons.save_outlined,
              variant: AppButtonVariant.primary,
              loading: _aiProviderBusy,
              onPressed: (canManage && !_aiProviderBusy) ? _aiSaveProvider : null,
            ),
          ],
        ),
        const SizedBox(height: AppDimens.s2),
        _hint('المزوّد المحلي لا يحتاج مفتاحاً ولا عنواناً — يكتشف النظام '
            'ملفه التنفيذي تلقائياً. أما المزوّد السحابي فيحتاج مفتاحاً واحداً '
            'على الأقل.'),
          ],
        ),
      ],
    );
  }

  Widget _buildAiTab() {
    final freeOnly = _b('ai_free_models_only', fallback: true);
    final paidEnabled = _b('ai_paid_models_enabled', fallback: false);
    final draftOnly = _b('ai_draft_only_mode', fallback: true);
    final connected = _aiStatus.connected;

    return _tabBody(TabIdx.ai, <Widget>[
      // الرؤية يحكمها الخادم: عند `visible == false` يبقى التبويب ظاهراً في
      // شريط التبويبات (تفادي كسر ترقيم `TabIdx`) لكن محتواه يُستبدل برسالة
      // واحدة — فلا تظهر حقول سياسة ولا أزرار اتصال لغير المخوّلين.
      if (!_aiStatus.visible)
        _card(
          title: 'المساعد الذكي غير مُتاح لحسابك',
          icon: Icons.lock_outline,
          subtitle: 'سياسة الرؤية في النظام تحجب أدوات المساعد الذكي عن حسابك. '
              'تواصل مع مدير النظام لتفعيلها.',
          children: <Widget>[
            _hint(
              _aiStatus.errorMessageAr.isNotEmpty
                  ? _aiStatus.errorMessageAr
                  : 'لا تُعرض أي إعدادات أو مفاتيح لهذا الحساب.',
            ),
          ],
        )
      else ...[
      // ─── 1) الاتصال والمزوّد ──────────────────────────────────────────
      _card(
        title: 'الاتصال والمزوّد',
        icon: Icons.hub_outlined,
        subtitle: 'يبحث النظام تلقائياً في: المسار المحفوظ ← مسارات النظام ← المواقع '
            'الشائعة ← العنوان المحلي الافتراضي. YAseen ERP يبقى مستقلاً '
            'تماماً حتى لو لم يكن OpenCode مثبتاً.',
        children: <Widget>[
          // صف الحالة
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppDimens.s3),
            decoration: BoxDecoration(
              color: (connected
                      ? AppColors.successFor(context)
                      : AppColors.dangerFor(context))
                  .withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
              border: Border.all(
                color: (connected
                        ? AppColors.successFor(context)
                        : AppColors.dangerFor(context))
                    .withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              children: <Widget>[
                if (_aiChecking || _aiConnecting)
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.primaryTextFor(context),
                    ),
                  )
                else
                  Icon(
                    connected ? Icons.check_circle : Icons.link_off,
                    size: 18,
                    color: connected
                        ? AppColors.successFor(context)
                        : AppColors.dangerFor(context),
                  ),
                const SizedBox(width: AppDimens.s2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        _aiChecking || _aiConnecting
                            ? 'جاري الفحص…'
                            : _aiStatus.statusLabelAr,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textFor(context),
                        ),
                      ),
                      if (connected)
                        Text(
                          'النقل: ${_aiStatus.transport}'
                          '${_aiStatus.version.isEmpty ? '' : ' · الإصدار ${_aiStatus.version}'}'
                          ' · النماذج: ${_aiStatus.availableModels}'
                          ' (مجاني ${_aiStatus.freeModels} / مدفوع ${_aiStatus.paidModels})',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textMutedFor(context),
                          ),
                        )
                      else if (_aiError.isNotEmpty)
                        Text(
                          _aiError,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textMutedFor(context),
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'إعادة الفحص',
                  onPressed: (_aiChecking || _aiConnecting) ? null : _loadAiStatus,
                  icon: const Icon(Icons.refresh, size: 18),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppDimens.s3),

          // المسار المكتشَف + الخادم
          _grid(<Widget>[
            _aiReadOnlyTile(
              label: 'مسار OpenCode المكتشَف',
              value: _aiStatus.binaryPath.isEmpty
                  ? (_s('ai_binary_path').isEmpty
                      ? '— لم يُكتشف بعد —'
                      : _s('ai_binary_path'))
                  : _aiStatus.binaryPath,
              icon: Icons.terminal_outlined,
            ),
            _aiReadOnlyTile(
              label: 'العنوان المحلي',
              value: _aiEndpointLabel(),
              icon: Icons.dns_outlined,
            ),
          ]),
          const SizedBox(height: AppDimens.s3),

          // أزرار الإجراءات — خاصة بالمزوّد المحلي (OpenCode) فقط.
          // المزوّدات السحابية تُضبط من بطاقة «مزوّدات الذكاء الاصطناعي»
          // أعلاه (عنوان + مفتاح + «اختبار الاتصال»)، فلا معنى لأزرار
          // الاكتشاف التلقائي واختيار الملف التنفيذي معها.
          if (_aiSelectedProviderId != 'opencode')
            Padding(
              padding: const EdgeInsets.only(bottom: AppDimens.s2),
              child: _hint('المزوّد المختار سحابي — اضبط عنوانه ومفتاحه من بطاقة '
                  '«مزوّدات الذكاء الاصطناعي» أعلاه، ثم استخدم «اختبار الاتصال». '
                  'أزرار الاكتشاف التلقائي تخصّ المزوّد المحلي (OpenCode) وحده.'),
            ),
          if (_aiSelectedProviderId == 'opencode')
            Wrap(
              spacing: AppDimens.s3,
              runSpacing: AppDimens.s2,
              children: <Widget>[
                AppButton(
                  label: 'اتصال',
                  icon: Icons.link,
                  variant: AppButtonVariant.primary,
                  loading: _aiConnecting,
                  onPressed: _aiConnecting ? null : () => _aiConnect(),
                ),
                AppButton(
                  label: 'قطع الاتصال',
                  icon: Icons.link_off,
                  variant: AppButtonVariant.cancel,
                  onPressed:
                      (!connected || _aiConnecting) ? null : _aiDisconnect,
                ),
                AppButton(
                  label: 'اختيار ملف opencode.exe يدوياً',
                  icon: Icons.folder_open_outlined,
                  variant: AppButtonVariant.secondary,
                  onPressed: _aiConnecting ? null : _aiPickBinary,
                ),
              ],
            ),
          const SizedBox(height: AppDimens.s3),
          _hint('المسار اليدوي يُستخدم فقط عند فشل الاكتشاف التلقائي. '
              'لا يحتاج النظام إلى OpenCode ليعمل — الميزة إضافية بالكامل.'),
        ],
      ),

      // ─── 2) المزوّد النشط + النماذج والبديل الاحتياطي + الأمان والمفاتيح
      _aiProviderCard(),

      // ─── 3) سياسة النماذج (مجاني/مدفوع) ───────────────────────────────
      _card(
        title: 'سياسة النماذج (مجاني/مدفوع)',
        icon: Icons.workspace_premium_outlined,
        subtitle: 'الافتراضي: النماذج المجانية حصراً. النماذج المدفوعة تُحجب '
            'من المصدر ولا تظهر في المحادثة إلا بتفعيل صريح.',
        children: <Widget>[
          _switchRow(
            'استخدام النماذج المجانية حصراً (Free Models Only)',
            'ai_free_models_only',
            subtitle: 'يمنع أي نموذج مدفوع على مستوى الواجهة الخلفية — '
                'ليس إخفاءً بصرياً فقط.',
          ),
          _switchRow(
            'تفعيل النماذج المدفوعة (عند الاشتراك)',
            'ai_paid_models_enabled',
            subtitle: 'لا تُفعّله إلا بعد الاشتراك في مزوّد الخدمة. '
                'تفعيله يلغي تلقائياً قيد «المجاني حصراً».',
          ),
          if (!freeOnly && paidEnabled)
            Padding(
              padding: const EdgeInsets.only(top: AppDimens.s1),
              child: Text(
                'تنبيه: النماذج المدفوعة مفعّلة — قد تُحتسب تكلفة على حسابك.',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.warningFor(context),
                ),
              ),
            ),
          const SizedBox(height: AppDimens.s3),
          Divider(color: AppColors.borderFor(context), height: 1),
          const SizedBox(height: AppDimens.s3),
          _hint('قائمة النماذج تُبنى تلقائياً — كل نموذج جديد يظهر هنا دون '
              'تحديث البرنامج، وتصنيفه (محلي / مجاني / مدفوع) يأتي من '
              'المزوّد نفسه لا من قائمة أسماء مجمّدة. اختيار النموذج '
              'الافتراضي في بطاقة «النماذج والبديل الاحتياطي» أعلاه.'),
          if (connected && _aiModels.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppDimens.s2),
            Text(
              'محلي: ${_aiModels.where((m) => m.isLocal).length}'
              ' · مجاني: ${_aiModels.where((m) => m.isFree && !m.isLocal).length}'
              ' · مدفوع: ${_aiModels.where((m) => !m.isFree).length}'
              '${freeOnly ? ' — المدفوع محجوب بالسياسة.' : ' — الكل متاح.'} '
              'الإجمالي ${_aiModels.length} نموذجاً.',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: AppColors.textFor(context),
              ),
            ),
          ],
        ],
      ),

      // ─── 4) الأمان والخصوصية ──────────────────────────────────────────
      _card(
        title: 'الأمان والخصوصية',
        icon: Icons.shield_outlined,
        subtitle: 'المساعد يقترح مسودات فقط — لا يُرحّل ولا يحفظ أي قيد أو '
            'فاتورة من تلقاء نفسه.',
        children: <Widget>[
          _switchRow(
            'وضع المسودات الإلزامي (Draft-Only Mode)',
            'ai_draft_only_mode',
            subtitle: 'يمنع أي ترحيل تلقائي. المراجعة والحفظ يدويان دائماً.',
          ),
          Padding(
            padding: const EdgeInsets.only(top: AppDimens.s1),
            child: Text(
              draftOnly
                  ? 'مفعّل: كل مخرجات المساعد مسودات فقط، ولا يُكتب شيء في '
                      'بيانات النظام قبل مراجعتك وحفظك يدوياً.'
                  : 'ملاحظة: حتى مع إيقاف هذا الخيار، لا يقوم YAseen ERP بأي '
                      'ترحيل تلقائي — الحفظ يبقى يدوياً في شاشة الفاتورة/القيد.',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: draftOnly
                    ? AppColors.textMutedFor(context)
                    : AppColors.warningFor(context),
              ),
            ),
          ),
          const SizedBox(height: AppDimens.s2),
          Divider(color: AppColors.borderFor(context), height: 1),
          const SizedBox(height: AppDimens.s2),
          Text(
            'ما يُشارَك مع النموذج كسياق (دليل التسميات، نوع النشاط، العملة '
            'الأساسية، والحسابات مطابقة الأسماء):',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: AppColors.fieldLabelFor(context),
            ),
          ),
          const SizedBox(height: AppDimens.s1),
          _switchRow('مشاركة أسماء العملاء', 'ai_share_customers',
              subtitle: 'لازم لمطابقة «العميل» في طلبك بمعرّف حقيقي.'),
          _switchRow('مشاركة الأصناف والأسعار', 'ai_share_items',
              subtitle: 'لازم لبناء بنود الفاتورة بأسعار صحيحة.'),
          _switchRow('مشاركة دليل الحسابات', 'ai_share_accounts',
              subtitle: 'لازم لأطراف القيد المحاسبي.'),
          _switchRow('مشاركة الأرصدة المالية', 'ai_share_balances',
              subtitle: 'اختياري — اتركه مغلقاً إلا للحاجة (بيانات حسّاسة).'),
          const SizedBox(height: AppDimens.s2),
          Divider(color: AppColors.borderFor(context), height: 1),
          const SizedBox(height: AppDimens.s3),
          _grid(<Widget>[
            _field(
              'درجة الإبداع (Temperature)',
              _s('ai_temperature', fallback: '0.15'),
              (value) => _set('ai_temperature', value),
              hint: '0.0 – 1.0 — الأقل أدقّ للمحاسبة',
              icon: Icons.thermostat_outlined,
              numeric: true,
            ),
            _field(
              'حدّ سجل المحادثة',
              _s('ai_max_history', fallback: '6'),
              (value) => _set('ai_max_history', value),
              hint: 'عدد الرسائل السابقة المُرسَلة كسياق',
              icon: Icons.history_outlined,
              numeric: true,
            ),
          ]),
          const SizedBox(height: AppDimens.s3),
          Row(
            children: <Widget>[
              Expanded(child: _hint('يمكنك تجربة المساعد الآن بعد الحفظ.')),
              TextButton.icon(
                onPressed: () => context.go('/ai-assistant'),
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('فتح المساعد الذكي'),
              ),
            ],
          ),
        ],
      ),

      // ─── 5) الرؤية والصلاحيات (للقراءة فقط) ───────────────────────────
      _card(
        title: 'الرؤية والصلاحيات (للقراءة فقط)',
        icon: Icons.verified_user_outlined,
        subtitle: 'هذه البطاقة للعرض فقط: رؤية المساعد تُدار من معالج التهيئة '
            '(مفتاح visibility_ai_tools)، وصلاحية ضبط المزوّد تُدار من '
            'إدارة المستخدمين.',
        children: <Widget>[
          _grid(<Widget>[
            _aiReadOnlyTile(
              label: 'رؤية المساعد الذكي لهذا الحساب',
              value: _aiStatus.visible ? 'مسموحة' : 'محجوبة',
              icon: _aiStatus.visible
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
            ),
            _aiReadOnlyTile(
              label: 'ضبط المزوّد والمفاتيح',
              value: _aiCanManage
                  ? 'مسموح لك بضبط المزوّد وتخزين مفتاحه'
                  : (_aiDenyReason.isEmpty
                      ? 'مقصور على مدير النظام'
                      : _aiDenyReason),
              icon: _aiCanManage
                  ? Icons.lock_open_outlined
                  : Icons.lock_outline,
            ),
          ]),
          const SizedBox(height: AppDimens.s3),
          _hint('تُخزَّن المفاتيح مشفَّرة بمفتاح Windows (DPAPI) على هذا الجهاز '
              'ولا تُعاد إلى الواجهة أبداً. لا تُغيَّر هذه البطاقة من هنا — '
              'هي تعرض ما يراه الخادم فعلياً لحسابك.'),
        ],
      ),
      ],
    ]);
  }

  // ════════════════════════════════════════════════════════════════════════
  // 9) تحديثات النظام والإصدار (Safe Update Manager)
  // ════════════════════════════════════════════════════════════════════════
  Widget _buildUpdateTab() {
    final version = '${_sysVersion['app_version'] ?? '—'}';
    final buildDate = '${_sysVersion['build_date'] ?? '—'}';
    final dataDir = '${_sysVersion['data_dir'] ?? '—'}';
    final backupsDir = '${_sysVersion['backups_dir'] ?? '—'}';
    final backupsCount = '${_sysVersion['backups_count'] ?? '0'}';
    final runtimeLabel =
        _sysVersion['frozen'] == true ? 'نسخة تنفيذية' : 'تشغيل تطويري';
    final busy = _sysChecking || _sysApplying || _sysLocalApplying;
    return _tabBody(TabIdx.update, <Widget>[
      // ─── 1) الإصدار الحالي ────────────────────────────────────────────
      _card(
        title: 'الإصدار الحالي للنظام',
        icon: Icons.info_outline,
        subtitle: 'التحديث يستبدل ملفات البرنامج فقط. البيانات والنسخ '
            'الاحتياطية والمرفقات والإعدادات المحلية محصّنة تماماً ولا تُلمس.',
        children: <Widget>[
          Row(
            children: <Widget>[
              if (_sysVersionLoading)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              const Spacer(),
              TextButton.icon(
                onPressed: (_sysVersionLoading || busy) ? null : _loadSystemVersion,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('تحديث المعلومات'),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s2),
          _grid(<Widget>[
            _infoTile('الإصدار المثبّت', version, Icons.tag_outlined),
            _infoTile('تاريخ البناء', buildDate, Icons.event_outlined),
            _infoTile('عدد النسخ الاحتياطية', backupsCount, Icons.inventory_outlined),
            _infoTile('حالة التشغيل', runtimeLabel, Icons.memory_outlined),
          ]),
          const SizedBox(height: AppDimens.s3),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppDimens.s3),
            decoration: BoxDecoration(
              color: AppColors.successContainerFor(context),
              borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
              border: Border.all(
                  color: AppColors.successFor(context).withValues(alpha: 0.3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(Icons.verified_user_outlined,
                        size: 18, color: AppColors.successFor(context)),
                    const SizedBox(width: AppDimens.s2),
                    Expanded(
                      child: Text(
                        'حماية البيانات مضمونة 100%',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: AppColors.fieldLabelFor(context),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppDimens.s1),
                _copyablePath(dataDir, label: 'مجلد البيانات'),
                _copyablePath(backupsDir, label: 'مجلد النسخ الاحتياطية'),
                _hint('لا يكتب التحديث ولا يحذف أي ملف داخل هذين المجلدين، '
                    'ولا داخل ملفات .env وبيانات الاعتماد والإعدادات المحلية.'),
              ],
            ),
          ),
        ],
      ),

      // ─── 2) فحص التحديث ───────────────────────────────────────────────
      _card(
        title: 'التحقق من وجود تحديثات',
        icon: Icons.cloud_sync_outlined,
        subtitle: 'اترك رابط ملف التحديثات فارغاً للعمل دون إنترنت — النظام '
            'يبقى مستقلاً تماماً ولا يعرض أي خطأ تقني.',
        children: <Widget>[
          _field(
            'رابط ملف التحديثات (Update Manifest URL)',
            _s('sys_update_manifest_url'),
            (value) => _set('sys_update_manifest_url', value),
            hint: 'https://example.com/yaseen/version.json',
            icon: Icons.link_outlined,
          ),
          const SizedBox(height: AppDimens.s2),
          _switchRow(
            'الفحص التلقائي عند بدء التشغيل',
            'sys_update_auto_check',
            subtitle: 'يُجرى الفحص في الخلفية بهدوء. تعطيله يمنع أي اتصال '
                'بالإنترنت من هذه الشاشة.',
          ),
          const SizedBox(height: AppDimens.s2),
          _grid(<Widget>[
            _dropdown(
              'قناة التحديث',
              _s('sys_update_channel', fallback: 'stable'),
              const <String, String>{
                'stable': 'مستقرة (Stable) — الموصى بها',
                'beta': 'تجريبية (Beta) — للاختبار فقط',
              },
              (value) => _setLive('sys_update_channel', value),
              icon: Icons.tune_outlined,
            ),
            _field(
              'عدد النسخ الاحتياطية المحفوظة قبل التحديث',
              _s('sys_update_keep_backups', fallback: '5'),
              (value) => _set('sys_update_keep_backups', value),
              hint: '5',
              icon: Icons.inventory_2_outlined,
              numeric: true,
            ),
          ]),
          const SizedBox(height: AppDimens.s3),
          AppButton(
            label: 'التحقق من وجود تحديثات',
            icon: Icons.search_outlined,
            variant: AppButtonVariant.primary,
            expanded: true,
            loading: _sysChecking,
            onPressed: busy ? null : _checkUpdate,
          ),
          if (_sysCheck != null) ...<Widget>[
            const SizedBox(height: AppDimens.s3),
            _buildUpdateResultPanel(),
          ],
        ],
      ),

      // ─── 3) التحديث من ملف محلي ───────────────────────────────────────
      _card(
        title: 'التحديث من ملف محلي (.zip)',
        icon: Icons.upload_file_outlined,
        subtitle: 'الخيار المعتمد للفروع بدون إنترنت — انقل ملف الحزمة إلى '
            'الجهاز الرئيسي ثم ثبّته من هنا.',
        children: <Widget>[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppDimens.s3),
            decoration: BoxDecoration(
              color: AppColors.scaffoldFor(context),
              borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
              border: Border.all(color: AppColors.borderFor(context)),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  _sysLocalPath == null
                      ? Icons.folder_zip_outlined
                      : Icons.check_circle_outline,
                  size: 18,
                  color: _sysLocalPath == null
                      ? AppColors.textMutedFor(context)
                      : AppColors.successFor(context),
                ),
                const SizedBox(width: AppDimens.s2),
                Expanded(
                  child: Text(
                    _sysLocalName ?? 'لم يتم اختيار أي حزمة تحديث بعد',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textFor(context),
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: busy ? null : _pickLocalPackage,
                  icon: const Icon(Icons.folder_open_outlined, size: 16),
                  label: const Text('اختيار ملف'),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppDimens.s2),
          _field(
            'بصمة SHA256 (اختياري — للتحقق من سلامة الحزمة)',
            _sysLocalSha,
            (value) => _sysLocalSha = value,
            hint: 'يُترك فارغاً إن لم تُعرف البصمة',
            icon: Icons.fingerprint_outlined,
          ),
          const SizedBox(height: AppDimens.s3),
          AppButton(
            label: 'تثبيت التحديث من الملف المحلي',
            icon: Icons.system_update_alt,
            variant: AppButtonVariant.success,
            expanded: true,
            loading: _sysLocalApplying,
            onPressed: (busy || _sysLocalPath == null) ? null : _applyLocalUpdate,
          ),
          const SizedBox(height: AppDimens.s2),
          _hint('الترتيب الإلزامي قبل أي استبدال: تحقّق من الحزمة ← نسخة '
              'احتياطية كاملة لبيانات النظام ← استبدال ملفات البرنامج فقط ← '
              'إعادة تشغيل.'),
        ],
      ),

      // ─── 4) سجل التحديثات ─────────────────────────────────────────────
      if (_sysHistory.isNotEmpty)
        _card(
          title: 'سجل التحديثات الأخيرة',
          icon: Icons.history_outlined,
          subtitle: 'أحدث عمليات التحديث المطبّقة على هذا الجهاز.',
          children: <Widget>[
            for (final item in _sysHistory)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppDimens.s1),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.check_circle_outline,
                        size: 16, color: AppColors.successFor(context)),
                    const SizedBox(width: AppDimens.s2),
                    Expanded(
                      child: Text(
                        '${item['from_version'] ?? '—'} ← ${item['to_version'] ?? '—'}'
                        '  ·  ${item['source'] == 'local' ? 'ملف محلي' : 'إنترنت'}'
                        '  ·  ${item['files_replaced'] ?? 0} ملفاً',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textFor(context),
                        ),
                      ),
                    ),
                    Text(
                      '${item['applied_at'] ?? ''}',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textMutedFor(context),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
    ]);
  }

  /// لوحة نتيجة الفحص: تُظهر تحديثاً متاحاً أو تأكيد الحداثة أو رسالة هادئة.
  Widget _buildUpdateResultPanel() {
    final check = _sysCheck ?? <String, dynamic>{};
    final available = check['update_available'] == true;
    final online = check['online'] != false;
    final ok = check['success'] != false && check['ok'] != false;
    final latest = '${check['latest_version'] ?? ''}'.trim();
    final notes = '${check['release_notes_ar'] ?? ''}'.trim();
    final message = '${check['message'] ?? ''}'.trim();
    final resultMessage = message.isNotEmpty
        ? message
        : (available ? 'راجع ملاحظات الإصدار ثم ثبّت التحديث.' : 'لا حاجة إلى أي إجراء.');
    final sizeMb = check['file_size'] == null
        ? ''
        : (() {
            final bytes = num.tryParse('${check['file_size']}') ?? 0;
            return bytes <= 0
                ? ''
                : 'حجم الحزمة: ${(bytes / (1024 * 1024)).toStringAsFixed(1)} ميغابايت';
          })();

    final Color accent = available
        ? AppColors.infoFor(context)
        : (online && ok
            ? AppColors.successFor(context)
            : AppColors.warningFor(context));
    final IconData icon = available
        ? Icons.new_releases_outlined
        : (online && ok ? Icons.check_circle : Icons.wifi_off_outlined);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 18, color: accent),
              const SizedBox(width: AppDimens.s2),
              Expanded(
                child: Text(
                  available
                      ? 'يتوفّر إصدار أحدث: $latest'
                      : (online && ok
                          ? 'النظام محدَّث بالكامل'
                          : 'لا يمكن التحقق الآن — لا مشكلة'),
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.fieldLabelFor(context),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s1),
          _hint(resultMessage),
          if (available) ...<Widget>[
            if ('${check['current_version'] ?? ''}'.trim().isNotEmpty)
              _hint('الإصدار الحالي: ${check['current_version']} ← '
                  'الإصدار الجديد: $latest'),
            if (sizeMb.isNotEmpty) _hint(sizeMb),
            if (notes.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppDimens.s2),
              Text(
                'ملاحظات الإصدار:',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: AppColors.fieldLabelFor(context),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                notes,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textFor(context),
                ),
              ),
            ],
            const SizedBox(height: AppDimens.s3),
            AppButton(
              label: 'تثبيت التحديث الآن',
              icon: Icons.system_update_alt,
              variant: AppButtonVariant.success,
              expanded: true,
              loading: _sysApplying,
              onPressed: (_sysApplying || _sysLocalApplying) ? null : _applyUpdate,
            ),
            const SizedBox(height: AppDimens.s2),
            _hint('سيأخذ النظام نسخة احتياطية كاملة لبياناتك قبل '
                'استبدال أي ملف. عند أي فشل يبقى كل شيء كما هو.'),
          ],
        ],
      ),
    );
  }

  /// بلاطة عرض للقراءة فقط (لا تُعدَّل يدوياً — تأتي من الاكتشاف).
  /// وصف مقروء لعنوان المساعد بدل إظهار عنوان شبكي خام للمستخدم.
  String _aiEndpointLabel() {
    if (!_aiStatus.connected) return '— غير متصل —';
    final transport = _aiStatus.transport.trim();
    if (transport.isNotEmpty) {
      switch (transport.toLowerCase()) {
        case 'http':
        case 'http/sse':
          return 'اتصال محلي مباشر';
        case 'stdio':
          return 'اتصال مباشر عبر المسار المحلي';
        default:
          return 'اتصال محلي مباشر';
      }
    }
    return 'اتصال محلي مباشر';
  }

  Widget _aiReadOnlyTile({
    required String label,
    required String value,
    required IconData icon,
  }) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: AppColors.scaffoldFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(color: AppColors.borderFor(context)),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 18, color: AppColors.primaryTextFor(context)),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textMutedFor(context),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textFor(context),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoTile(
    String label,
    String value,
    IconData icon, {
    bool copyable = false,
  }) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: AppColors.scaffoldFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(color: AppColors.borderFor(context)),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 18, color: AppColors.primaryTextFor(context)),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textMutedFor(context),
                  ),
                ),
                const SizedBox(height: 2),
                if (copyable && value.trim().isNotEmpty && value != '—')
                  SelectableText(
                    value,
                    maxLines: 2,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: AppColors.fieldLabelFor(context),
                    ),
                  )
                else
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: AppColors.fieldLabelFor(context),
                    ),
                  ),
              ],
            ),
          ),
          if (copyable && value.trim().isNotEmpty && value != '—')
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'نسخ',
              icon: const Icon(Icons.copy_all_outlined, size: 16),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: value));
                if (mounted) AppToast.info(context, 'تم النسخ');
              },
            ),
        ],
      ),
    );
  }

  // ════════════════════════════════════════════════════════════════════════
  // عمليات النسخ الاحتياطي
  // ════════════════════════════════════════════════════════════════════════
  Future<void> _loadMaintenanceInfo() async {
    setState(() => _maintenanceLoading = true);
    try {
      final res = await _api.get('settings/maintenance-info');
      if (!mounted) return;
      final data = res['data'];
      setState(() {
        _maintenance = data is Map
            ? Map<String, dynamic>.from(data)
            : Map<String, dynamic>.from(res);
        _maintenanceLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _maintenanceLoading = false);
    }
  }

  Future<void> _createBackup() async {
    setState(() => _backupBusy = true);
    try {
      final res = await _api.post('settings/backup', data: <String, dynamic>{});
      if (!mounted) return;
      final data = res['data'];
      final info = data is Map
          ? Map<String, dynamic>.from(data)
          : Map<String, dynamic>.from(res);
      final failed = res['success'] == false || info['filename'] == null;
      if (failed) {
        AppToast.error(
          context,
          res['message']?.toString() ?? 'فشل إنشاء النسخة الاحتياطية',
        );
        return;
      }
      setState(() => _backupInfo = info);
      AppToast.success(
        context,
        res['message']?.toString() ?? 'تم إنشاء النسخة الاحتياطية بنجاح',
      );
      await _loadBackups();
      await _loadMaintenanceInfo();
    } catch (e) {
      if (mounted) {
        AppToast.error(context, 'تعذّر إنشاء النسخة الاحتياطية',
            details: ErrorUtils.sanitize(e));
      }
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  Future<void> _loadBackups() async {
    setState(() => _backupsLoading = true);
    try {
      final res = await _api.get('settings/backups');
      dynamic raw = res['backups'];
      if (raw is! List) {
        final data = res['data'];
        raw = data is Map ? data['backups'] : (data is List ? data : const []);
      }
      final list = <Map<String, dynamic>>[];
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) list.add(Map<String, dynamic>.from(item));
        }
      }
      if (!mounted) return;
      setState(() {
        _backups = list;
        _backupsLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _backupsLoading = false);
    }
  }

  Future<void> _downloadBackup(dynamic filename) async {
    final name = '${filename ?? ''}'.trim();
    if (name.isEmpty) return;
    try {
      final url = '${ApiClient.baseUrl}/settings/backup/download/$name';
      await launchUrlString(url, mode: LaunchMode.externalApplication);
    } catch (e) {
      if (mounted) {
        AppToast.error(context, 'تعذّر تنزيل النسخة',
            details: ErrorUtils.sanitize(e));
      }
    }
  }

  Future<void> _confirmRestore(dynamic filename) async {
    final name = '${filename ?? ''}'.trim();
    if (name.isEmpty) return;
    final confirmed = await AppDialog.confirm(
      context,
      title: 'تأكيد الاستعادة',
      message:
          'سيُعاد ملف البيانات إلى الحالة المحفوظة في النسخة المختارة. يأخذ النظام نسخة وقائية تلقائية قبل الاستعادة. هل أنت متأكد؟',
      confirmLabel: 'استعادة',
      icon: Icons.restore_page_outlined,
      danger: true,
    );
    if (!mounted) return;
    if (confirmed == true) {
      _restoreFilenameCtrl.text = name;
      await _restoreBackup();
    }
  }

  /// اختيار ملف نسخة من الجهاز: يُقرأ اسمه ويُتحقَّق من مطابقته لنسخة موجودة
  /// على الخادم، لأن نقطة الاستعادة تعمل بالاسم داخل مجلد النسخ لا بالرفع.
  Future<void> _pickRestoreFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: <String>['dump', 'sql', 'backup'],
      );
      final path = picked?.files.single.path;
      final name = picked?.files.single.name;
      if (path == null || name == null || name.trim().isEmpty) return;
      final fileName = name.trim();

      final available = _backups
          .map((b) => '${b['filename'] ?? ''}')
          .where((f) => f.isNotEmpty)
          .toSet();

      if (!mounted) return;
      setState(() => _restoreFilenameCtrl.text = fileName);

      if (!available.contains(fileName)) {
        AppToast.warning(
          context,
          'الملف المختار غير موجود على هذا الجهاز',
          details: 'اسم الملف: $fileName\n'
              'الاستعادة تعمل على ملفات مجلد النسخ الاحتياطية في هذا الجهاز. '
              'انقل الملف إلى المجلد المذكور في بطاقة «حالة النظام والتخزين» '
              'ثم اضغط «تحديث» قبل المحاولة.',
        );
        return;
      }
      AppToast.info(context, 'تم اختيار: $fileName');
    } catch (e) {
      if (mounted) {
        AppToast.error(
          context,
          'تعذّر اختيار الملف',
          details: ErrorUtils.sanitize(e),
        );
      }
    }
  }

  Future<void> _restoreBackup() async {
    final filename = _restoreFilenameCtrl.text.trim();
    if (filename.isEmpty) {
      AppToast.warning(context, 'يرجى تحديد اسم ملف النسخة');
      return;
    }
    final available = _backups
        .map((b) => '${b['filename'] ?? ''}')
        .where((f) => f.isNotEmpty)
        .toSet();
    if (available.isNotEmpty && !available.contains(filename)) {
      AppToast.error(
        context,
        'لا توجد نسخة بهذا الاسم على هذا الجهاز',
        details: 'اختر نسخة من القائمة أو صحّح الاسم قبل المحاولة.',
      );
      return;
    }
    setState(() => _restoreBusy = true);
    try {
      final res = await _api.post(
        'settings/restore',
        data: <String, dynamic>{'filename': filename},
      );
      if (!mounted) return;
      if (res['success'] == false) {
        AppToast.error(context, res['message']?.toString() ?? 'فشل الاستعادة');
        return;
      }
      final data = res['data'];
      final safety = data is Map ? '${data['safety_backup'] ?? ''}'.trim() : '';
      AppToast.success(
        context,
        res['message']?.toString() ?? 'تمت الاستعادة بنجاح',
        details: safety.isEmpty
            ? null
            : 'نسخة الأمان قبل الاستعادة: $safety\n'
                'احتفظ بها للرجوع إليها إن لزم الأمر.',
      );
      await _loadBackups();
      await _loadMaintenanceInfo();
    } catch (e) {
      if (mounted) {
        AppToast.error(context, 'تعذّرت الاستعادة',
            details: ErrorUtils.sanitize(e));
      }
    } finally {
      if (mounted) setState(() => _restoreBusy = false);
    }
  }

  // ════════════════════════════════════════════════════════════════════════
  // مزامنة Google Drive
  // ════════════════════════════════════════════════════════════════════════
  Future<void> _loadGoogleSync() async {
    setState(() => _googleBusy = true);
    try {
      final res = await OnboardingService.instance.googleSyncStatus();
      if (!mounted) return;
      setState(() {
        _googleSync = res['data'] is Map
            ? Map<String, dynamic>.from(res['data'] as Map)
            : <String, dynamic>{};
        final enabled = _googleSync['sync_enabled'] == true;
        _adv['google_sync_enabled'] = enabled ? 'true' : 'false';
        // تُحفظ القيمة الأصلية كي يعرف الحفظ هل تغيّرت فعلاً.
        _advOriginal['google_sync_enabled'] = _adv['google_sync_enabled'];
        _googleSyncSaved = enabled;
        _googleBusy = false;
      });
    } catch (_) {
      if (mounted) setState(() => _googleBusy = false);
    }
  }

  Future<void> _pickAndUploadGoogleCredentials() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: <String>['json'],
      );
      final path = picked?.files.single.path;
      if (path == null) {
        if (mounted) AppToast.warning(context, 'لا يمكن قراءة الملف المختار');
        return;
      }
      final contents = await File(path).readAsString();
      if (!mounted) return;
      setState(() => _googleBusy = true);
      final res = await OnboardingService.instance.uploadGoogleCredentials(contents);
      if (!mounted) return;
      setState(() => _googleBusy = false);
      if (res['success'] == true) {
        AppToast.success(context, 'تم حفظ بيانات الاعتماد بنجاح');
        await _loadGoogleSync();
      } else {
        AppToast.error(
          context,
          'تعذّر حفظ بيانات الاعتماد',
          details: res['message']?.toString(),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _googleBusy = false);
        AppToast.error(context, 'تعذّر حفظ بيانات الاعتماد',
            details: ErrorUtils.sanitize(e));
      }
    }
  }

  // ════════════════════════════════════════════════════════════════════════
  // المساعد الذكي (AI / OpenCode)
  // ════════════════════════════════════════════════════════════════════════
  // كل الاستدعاءات «ملطّفة»: فشل الاتصال لا يوقف فتح الإعدادات ولا يُظهر
  // استثناءات — بل يترك الحالة «غير متصل» مع سبب عربي واضح.

  Future<void> _loadAiStatus() async {
    if (!mounted) return;
    setState(() => _aiChecking = true);
    try {
      final status = await AiService.instance.status();
      if (!mounted) return;
      setState(() {
        _aiStatus = status;
        _aiChecking = false;
        _aiError = status.connected ? '' : status.errorMessageAr;
      });
      if (status.connected) {
        await _loadAiModels();
      }
    } catch (_) {
      if (mounted) setState(() => _aiChecking = false);
    }
  }

  Future<void> _loadAiModels() async {
    try {
      final models = await AiService.instance.models(
        includePaid: !_b('ai_free_models_only', fallback: true),
      );
      if (!mounted) return;
      setState(() => _aiModels = models);
    } catch (_) {
      if (mounted) setState(() => _aiModels = <AiModel>[]);
    }
  }

  Future<void> _aiConnect({String? manualPath}) async {
    if (_aiConnecting) return;
    setState(() {
      _aiConnecting = true;
      _aiChecking = true;
      _aiError = '';
    });
    try {
      final status = await AiService.instance.connect(manualPath: manualPath);
      if (!mounted) return;
      setState(() {
        _aiStatus = status;
        _aiConnecting = false;
        _aiChecking = false;
        _aiError = status.connected ? '' : status.errorMessageAr;
      });
      if (status.connected) {
        // ثبّت المسار المكتشَف في الإعدادات ليُحفظ مع بقية المفاتيح.
        if (status.binaryPath.isNotEmpty && _s('ai_binary_path').isEmpty) {
          setState(() => _adv['ai_binary_path'] = status.binaryPath);
          _markDirty();
        }
        await _loadAiModels();
        if (!mounted) return;
        AppToast.success(
          context,
          'تم الاتصال بالمساعد الذكي',
          details: 'النماذج المتاحة: ${status.availableModels} '
              '(مجاني: ${status.freeModels})',
        );
      } else {
        AppToast.warning(
          context,
          'تعذّر الاتصال بالمساعد الذكي',
          details: status.errorMessageAr.isEmpty ? null : status.errorMessageAr,
        );
      }
    } catch (e) {
      if (!mounted) return;
      final reason = ErrorUtils.sanitize(e);
      setState(() {
        _aiConnecting = false;
        _aiChecking = false;
        _aiError = reason;
      });
      // بدون هذا التنبيه كان الفشل يظهر كنصّ صغير داخل البطاقة فقط، فيبدو
      // الزرّ «لم يفعل شيئاً». السبب نفسه المعروض في البطاقة يُعرض هنا.
      AppToast.warning(
        context,
        'تعذّر الاتصال بالمساعد الذكي',
        details: reason.isEmpty ? null : reason,
      );
    }
  }

  Future<void> _aiDisconnect() async {
    setState(() => _aiChecking = true);
    try {
      final status = await AiService.instance.disconnect();
      if (!mounted) return;
      setState(() {
        _aiStatus = status;
        _aiModels = <AiModel>[];
        _aiChecking = false;
      });
      AppToast.info(context, 'تم قطع الاتصال — النظام يعمل بشكل طبيعي');
    } catch (_) {
      if (mounted) setState(() => _aiChecking = false);
    }
  }

  Future<void> _aiPickBinary() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        dialogTitle: 'اختيار ملف opencode.exe',
        type: FileType.custom,
        allowedExtensions: <String>['exe', 'cmd', 'bat'],
      );
      final path = picked?.files.single.path;
      if (path == null || path.trim().isEmpty) return;
      if (!mounted) return;
      setState(() => _adv['ai_binary_path'] = path);
      _markDirty();
      await _aiConnect(manualPath: path);
    } catch (e) {
      if (mounted) {
        AppToast.error(context, 'تعذّر اختيار الملف',
            details: ErrorUtils.sanitize(e));
      }
    }
  }

  /// قائمة النماذج المتاحة كخيارات قائمة منسدلة (مفتاح → تسمية).
  Map<String, String> _aiModelItems(String current) {
    final items = <String, String>{'': '— تلقائي (الأول المتاح) —'};
    for (final model in _aiModels) {
      // التصنيف يأتي من الخادم (محلي/مجاني/مدفوع) — لا قائمة أسماء هنا.
      items[model.qualifiedId] = '${model.modelId}  · ${model.tierAr}';
    }
    if (current.isNotEmpty && !items.containsKey(current)) {
      items[current] = '$current  · (غير متاح حالياً)';
    }
    return items;
  }

  // ─── مزوّدات الذكاء الاصطناعي: الجلب والحفظ والاختبار ───────────────────

  /// يجلب قائمة المزوّدين مع شكل واجهة كل مزوّد وحالة مفتاحه ونشاطه.
  Future<void> _loadAiProviders() async {
    if (!mounted) return;
    setState(() => _aiProvidersLoading = true);
    try {
      final providers = await AiService.instance.providers();
      if (!mounted) return;
      setState(() {
        _aiProviders = providers;
        _aiProvidersLoading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _aiProviders = <AiProviderInfo>[];
          _aiProvidersLoading = false;
        });
      }
    }
  }

  /// المزوّد المختار حالياً في المسودة (أو الأول المتاح).
  String get _aiSelectedProviderId {
    final current = _s('ai_provider_id', fallback: 'opencode');
    if (_aiProviders.any((p) => p.providerId == current)) return current;
    return _aiProviders.isEmpty ? current : _aiProviders.first.providerId;
  }

  /// بطاقة المزوّد المختار (null إن لم تُحمَّل القائمة بعد).
  AiProviderInfo? get _aiSelectedProvider {
    for (final provider in _aiProviders) {
      if (provider.providerId == _aiSelectedProviderId) return provider;
    }
    return null;
  }

  /// خيارات قائمة المزوّدين (معرّف → تسمية عربية).
  Map<String, String> get _aiProviderItems {
    final items = <String, String>{};
    for (final provider in _aiProviders) {
      final marks = <String>[
        if (provider.isDefault) 'افتراضي',
        if (provider.isActive) 'نشط',
        if (provider.isFallback) 'احتياطي',
      ];
      items[provider.providerId] = marks.isEmpty
          ? provider.displayName
          : '${provider.displayName}  · ${marks.join(' / ')}';
    }
    if (items.isEmpty) {
      items[_aiSelectedProviderId] = _aiSelectedProviderId;
    }
    return items;
  }

  /// هل يملك المستخدم صلاحية ضبط المزوّدين؟ الخادم يفرضها على أي حال.
  bool get _aiCanManage {
    final auth = _auth;
    if (auth == null || auth.user == null) return true;
    return auth.isSuperAdmin ||
        auth.hasRole('admin') ||
        auth.hasPermission('system_config') ||
        auth.hasPermission('settings.manage_users') ||
        auth.hasPermission('manage_users');
  }

  /// سبب منع ضبط المزوّد — يُعرض بدل تعطيل صامت.
  String get _aiDenyReason {
    final auth = _auth;
    if (auth == null || auth.user == null || _aiCanManage) return '';
    final role = auth.roles.isEmpty ? '' : auth.roles.first;
    return role.isEmpty
        ? 'ضبط المزوّد متاح لمدير النظام فقط.'
        : 'ضبط المزوّد متاح لمدير النظام فقط (دورك: $role).';
  }

  /// حفظ إعداد المزوّد المختار + مفتاحه إن كُتب مفتاح جديد.
  Future<void> _aiSaveProvider() async {
    if (_aiProviderBusy) return;
    final provider = _aiSelectedProvider;
    final providerId = provider?.providerId ?? _aiSelectedProviderId;
    final baseUrl = provider?.isLocal == true ? '' : _s('ai_base_url');
    final model = provider?.isLocal == true ? '' : _s('ai_default_model');
    final timeout = double.tryParse(_s('ai_provider_timeout')) ?? 60.0;
    final newKey = _aiKeyCtrl.text.trim();

    setState(() => _aiProviderBusy = true);
    try {
      final result = await AiService.instance.saveProviderConfig(
        providerId: providerId,
        baseUrl: baseUrl,
        model: model,
        timeout: timeout.clamp(5.0, 600.0),
        enabled: _b('ai_enabled', fallback: true),
        fallbackProviderId: _s('ai_fallback_provider_id'),
        apiKey: newKey,
        clearKey: _aiKeyClear,
      );
      if (!mounted) return;
      final ok = result['success'] == true;
      setState(() {
        _aiProviderBusy = false;
        if (ok) {
          _aiKeyCtrl.clear();
          _aiKeyClear = false;
        }
      });
      if (ok) {
        AppToast.success(
          context,
          result['message'].toString().isEmpty
              ? 'تم حفظ إعداد المزوّد'
              : result['message'].toString(),
        );
        await _loadAiProviders();
        await _loadAiStatus();
      } else {
        AppToast.error(
          context,
          'تعذّر حفظ إعداد المزوّد',
          details: result['message'].toString().isEmpty
              ? null
              : result['message'].toString(),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _aiProviderBusy = false);
      AppToast.error(context, 'تعذّر حفظ إعداد المزوّد',
          details: ErrorUtils.sanitize(e));
    }
  }

  /// اختبار الاتصال الفعلي بالمزوّد المختار — بلا حفظ.
  ///
  /// الحكم هو `connected` لا `success`: الخادم يعيد `success=true` حتى عند
  /// فشل الاتصال، ويصنّف السبب في `failure_kind`.
  Future<void> _aiTestProvider() async {
    if (_aiProviderBusy) return;
    final provider = _aiSelectedProvider;
    final providerId = provider?.providerId ?? _aiSelectedProviderId;
    final timeout = double.tryParse(_s('ai_provider_timeout')) ?? 60.0;

    setState(() {
      _aiProviderBusy = true;
      _aiTestReport = <String, dynamic>{};
      _aiTestTarget = providerId;
    });
    try {
      final report = await AiService.instance.testProvider(
        providerId: providerId,
        baseUrl: provider?.isLocal == true ? '' : _s('ai_base_url'),
        model: provider?.isLocal == true ? '' : _s('ai_default_model'),
        timeout: timeout.clamp(5.0, 600.0),
      );
      if (!mounted) return;
      setState(() {
        _aiProviderBusy = false;
        _aiTestReport = report;
      });
      final connected = report['connected'] == true;
      if (connected) {
        AppToast.success(context, 'الاتصال ناجح');
      } else {
        AppToast.warning(
          context,
          'تعذّر الاتصال بالمزوّد',
          details: _aiTestFailureLabel(report),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _aiProviderBusy = false);
      AppToast.error(context, 'تعذّر تنفيذ الاختبار',
          details: ErrorUtils.sanitize(e));
    }
  }

  /// وصف عربي لحالة فشل الاختبار وفق `failure_kind` الذي يعيده الخادم.
  String _aiTestFailureLabel(Map<String, dynamic> report) {
    final message = (report['message'] ?? '').toString().trim();
    if (message.isNotEmpty) return message;
    switch ((report['failure_kind'] ?? '').toString()) {
      case 'auth_error':
        return 'المفتاح غير صحيح أو مفقود.';
      case 'unsupported_model':
        return 'النموذج المحدد غير متاح لهذا المزوّد.';
      case 'timeout':
        return 'انتهت المهلة دون ردّ من المزوّد.';
      case 'unreachable':
        return 'تعذّر الوصول إلى عنوان المزوّد.';
      default:
        return 'تعذّر الاتصال.';
    }
  }

  /// حالة المفتاح كما تُعرض: مقنّع إن حُفظ، أو «لا يحتاج مفتاح» للمحلي.
  String _aiKeyStateLabel(AiProviderInfo? provider) {
    if (provider == null) return '—';
    if (!provider.needsKey) return 'لا يحتاج مفتاح وصول';
    if (provider.hasKey) {
      return provider.keyMasked.isEmpty
          ? 'مفتاح محفوظ'
          : 'مفتاح محفوظ: ${provider.keyMasked}';
    }
    return 'لا يوجد مفتاح محفوظ';
  }

  Future<void> _startGoogleAuth() async {
    setState(() => _googleBusy = true);
    try {
      final res = await OnboardingService.instance.startGoogleAuth();
      if (!mounted) return;
      setState(() => _googleBusy = false);
      if (res['success'] != true) {
        AppToast.error(context, 'تعذّر بدء التفويض',
            details: res['message']?.toString());
        return;
      }
      final data = res['data'] is Map ? res['data'] as Map : null;
      final authUrl = data?['auth_url']?.toString();
      if (authUrl != null && authUrl.isNotEmpty) {
        try {
          await launchUrlString(authUrl, mode: LaunchMode.externalApplication);
        } catch (_) {}
        if (!mounted) return;
        AppToast.info(context, 'تم فتح المتصفح — أكمل تسجيل الدخول ثم ارجع للتطبيق');
      } else {
        final verificationUrl = data?['verification_url'];
        final userCode = data?['user_code'];
        if (verificationUrl != null && userCode != null) {
          AppToast.info(context, 'افتح $verificationUrl وأدخل الرمز $userCode');
        } else {
          AppToast.info(context, 'تم بدء التفويض — أكمل العملية في المتصفح');
        }
      }
      await _loadGoogleSync();
    } catch (e) {
      if (mounted) {
        setState(() => _googleBusy = false);
        AppToast.error(context, 'تعذّر بدء التفويض',
            details: ErrorUtils.sanitize(e));
      }
    }
  }

  Future<void> _syncNow() async {
    setState(() => _googleBusy = true);
    try {
      final res = await OnboardingService.instance.googleSyncNow();
      if (!mounted) return;
      setState(() => _googleBusy = false);
      if (res['success'] == true) {
        AppToast.success(context, 'تمت المزامنة بنجاح');
        await _loadGoogleSync();
      } else {
        AppToast.error(context, 'فشلت المزامنة',
            details: res['message']?.toString());
      }
    } catch (e) {
      if (mounted) {
        setState(() => _googleBusy = false);
        AppToast.error(context, 'فشلت المزامنة', details: ErrorUtils.sanitize(e));
      }
    }
  }

  Future<void> _resetGoogleAuth() async {
    setState(() => _googleBusy = true);
    try {
      final res = await OnboardingService.instance.resetGoogleAuth();
      if (!mounted) return;
      setState(() => _googleBusy = false);
      if (res['success'] == true) {
        AppToast.success(context, 'تمت إعادة التعيين');
        await _loadGoogleSync();
      } else {
        AppToast.error(context, 'تعذّر إعادة التعيين',
            details: res['message']?.toString());
      }
    } catch (e) {
      if (mounted) {
        setState(() => _googleBusy = false);
        AppToast.error(context, 'تعذّر إعادة التعيين',
            details: ErrorUtils.sanitize(e));
      }
    }
  }

  // ════════════════════════════════════════════════════════════════════════
  // عمليات التحديث الآمن
  // ════════════════════════════════════════════════════════════════════════
  Future<void> _loadSystemVersion() async {
    setState(() => _sysVersionLoading = true);
    try {
      final info = await _updater.fetchVersion();
      if (!mounted) return;
      setState(() {
        _sysVersion = info;
        _sysVersionLoading = false;
      });
      // السجل يُقرأ مرة واحدة مع معلومات الإصدار (قراءة غير حاجزة).
      final history = await _updater.history(limit: 5);
      if (!mounted) return;
      setState(() => _sysHistory = history);
    } catch (_) {
      if (mounted) setState(() => _sysVersionLoading = false);
    }
  }

  Future<void> _checkUpdate() async {
    setState(() => _sysChecking = true);
    try {
      final url = _s('sys_update_manifest_url').trim();
      final result = await _updater.checkUpdate(manifestUrl: url);
      if (!mounted) return;
      setState(() {
        _sysCheck = result;
        _sysChecking = false;
      });
      final available = result['update_available'] == true;
      if (available) {
        AppToast.info(
          context,
          'يتوفّر إصدار أحدث: ${result['latest_version'] ?? ''}',
          details: 'راجع ملاحظات الإصدار ثم ثبّت التحديث الآن.',
        );
      } else if (result['online'] == false) {
        // انقطاع الشبكة سلوك طبيعي — لا يُعرض كخطأ تقني.
        AppToast.info(context, 'لا يوجد اتصال بالإنترنت');
      } else if (result['success'] != false) {
        AppToast.success(context, 'النظام محدَّث بالكامل');
      } else {
        AppToast.warning(
          context,
          '${result['message'] ?? 'تعذّر التحقق من التحديثات'}',
        );
      }
    } finally {
      if (mounted && _sysChecking) setState(() => _sysChecking = false);
    }
  }

  Future<void> _applyUpdate() async {
    final check = _sysCheck ?? <String, dynamic>{};
    final latest = '${check['latest_version'] ?? ''}'.trim();
    final confirmed = await AppDialog.confirm(
      context,
      title: 'تأكيد تثبيت التحديث',
      message: 'سيُنشئ النظام نسخة احتياطية كاملة لبياناتك أولاً، ثم '
          'يستبدل ملفات البرنامج فقط. بياناتك ونسخك ومرفقاتك لن تُمسّ. '
          'سيُطلب إعادة تشغيل النظام بعد الانتهاء.\n\n'
          'الإصدار الجديد: ${latest.isEmpty ? '—' : latest}',
      confirmLabel: 'تثبيت الآن',
      icon: Icons.system_update_alt,
    );
    if (!mounted || confirmed != true) return;

    setState(() => _sysApplying = true);
    try {
      final res = await _updater.applyUpdate(
        manifestUrl: _s('sys_update_manifest_url').trim(),
        downloadUrl: '${check['download_url'] ?? ''}',
        sha256: '${check['sha256'] ?? ''}',
        targetVersion: latest,
        releaseNotesAr: '${check['release_notes_ar'] ?? ''}',
      );
      if (!mounted) return;
      final applied = res['applied'] == true;
      if (applied) {
        AppToast.success(
          context,
          'تم تثبيت التحديث — أعد تشغيل النظام لإكمال الترقية',
          details: 'الإصدار الجديد: ${res['to_version'] ?? latest} · '
              'الملفات المستبدلة: ${res['files_replaced'] ?? 0}',
        );
        await _loadSystemVersion();
      } else {
        AppToast.error(
          context,
          '${res['message'] ?? 'لم يكتمل التحديث. لم تُلمس بياناتك.'}',
        );
      }
    } finally {
      if (mounted && _sysApplying) setState(() => _sysApplying = false);
    }
  }

  Future<void> _pickLocalPackage() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        dialogTitle: 'اختيار حزمة تحديث (.zip)',
        type: FileType.custom,
        allowedExtensions: <String>['zip'],
      );
      final path = picked?.files.single.path;
      if (path == null || path.trim().isEmpty) return;
      if (!mounted) return;
      setState(() {
        _sysLocalPath = path;
        _sysLocalName = picked!.files.single.name;
      });
    } catch (e) {
      if (mounted) {
        AppToast.error(context, 'تعذّر اختيار الحزمة',
            details: ErrorUtils.sanitize(e));
      }
    }
  }

  Future<void> _applyLocalUpdate() async {
    final path = _sysLocalPath;
    if (path == null || path.trim().isEmpty) {
      AppToast.warning(context, 'يرجى اختيار ملف الحزمة أولاً');
      return;
    }
    final confirmed = await AppDialog.confirm(
      context,
      title: 'تأكيد التحديث من ملف محلي',
      message: 'سيُتحقَّق من سلامة الحزمة أولاً، ثم تُؤخذ نسخة احتياطية كاملة '
          'لبياناتك، ثم تُستبدل ملفات البرنامج فقط. بياناتك محصّنة '
          'تماماً ولن تُمسّ.\n\n'
          'الحزمة: ${_sysLocalName ?? ''}',
      confirmLabel: 'تثبيت الآن',
      icon: Icons.upload_file_outlined,
    );
    if (!mounted || confirmed != true) return;

    setState(() => _sysLocalApplying = true);
    try {
      final res = await _updater.applyLocalUpdate(
        filePath: path,
        filename: _sysLocalName,
        sha256: _sysLocalSha,
      );
      if (!mounted) return;
      final applied = res['applied'] == true;
      if (applied) {
        AppToast.success(
          context,
          'تم تثبيت التحديث من الملف المحلي — أعد تشغيل النظام',
          details: 'الإصدار الجديد: ${res['to_version'] ?? '—'} · '
              'الملفات المستبدلة: ${res['files_replaced'] ?? 0}',
        );
        setState(() {
          _sysLocalPath = null;
          _sysLocalName = null;
          _sysLocalSha = '';
        });
        await _loadSystemVersion();
      } else {
        AppToast.error(
          context,
          '${res['message'] ?? 'لم يكتمل التحديث من الملف المحلي.'}',
        );
      }
    } finally {
      if (mounted && _sysLocalApplying) {
        setState(() => _sysLocalApplying = false);
      }
    }
  }

  // ════════════════════════════════════════════════════════════════════════
  // 10) قالب النشاط الجاهز — معاينة فقط، والحفظ بالزرّ الواحد أسفل الشاشة
  // ════════════════════════════════════════════════════════════════════════

  Future<void> _loadPresets() async {
    setState(() => _presetsLoading = true);
    // قالب مطلوب من شاشة أخرى (المساعد الذكي) — معاينة فقط، بلا حفظ.
    final pending = PresetService.instance.pendingPresetKey;
    try {
      final list = await PresetService.instance.presets();
      if (!mounted) return;
      final requested = (pending != null && list.any((p) => p.key == pending))
          ? pending
          : '';
      setState(() {
        _presets = list;
        _presetsLoading = false;
        if (_presetSelected.isEmpty && list.isNotEmpty) {
          final active = _s('preset_active');
          _presetSelected = active.isNotEmpty &&
                  list.any((p) => p.key == active)
              ? active
              : '';
        }
        if (requested.isNotEmpty) _presetSelected = requested;
      });
      if (requested.isNotEmpty) {
        PresetService.instance.pendingPresetKey = null;
        // تبويب «قالب النشاط» هو المرجع الرسمي للقالب — لا تبويب المساعد.
        _tabCtrl.index = TabIdx.preset;
        await _previewPreset(requested);
      }
    } catch (_) {
      if (mounted) setState(() => _presetsLoading = false);
    }
  }

  /// بناء مسودة المعاينة للقالب المختار — لا يمسّ أي بيانات محفوظة.
  Future<void> _previewPreset(String presetKey) async {
    if (_presetBusy) return;
    setState(() {
      _presetBusy = true;
      _presetSelected = presetKey;
      _presetDraft = null;
    });
    try {
      final draft = await PresetService.instance.draft(
        presetKey: presetKey,
        current: Map<String, dynamic>.from(_adv),
      );
      if (!mounted) return;
      setState(() {
        _presetDraft = draft;
        _presetBusy = false;
      });
      if (!draft.ok) {
        AppToast.warning(
          context,
          draft.messageAr.isEmpty
              ? 'تعذّر تجهيز مسودة القالب.'
              : draft.messageAr,
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _presetBusy = false);
      AppToast.warning(context, 'تعذّر تجهيز مسودة القالب. حاول مرة أخرى.');
    }
  }

  /// تطبيق المسودة على **مسودة الإعدادات المحلية** فقط.
  ///
  /// لا يُحفظ شيء في قاعدة البيانات هنا؛ الزرّ الواحد أسفل الشاشة هو
  /// نقطة الحفظ الوحيدة. المفاتيح المحميّة لا تُلمس.
  void _applyPresetDraft() {
    final draft = _presetDraft;
    if (draft == null || !draft.ok) {
      AppToast.warning(context, 'لا توجد مسودة قالب جاهزة للتطبيق.');
      return;
    }
    if (draft.changes.isEmpty) {
      AppToast.info(context, 'الإعدادات الحالية مطابقة لهذا القالب بالفعل.');
      return;
    }
    setState(() {
      for (final entry in draft.values.entries) {
        if (_protectedPresetKeys.contains(entry.key)) continue;
        _adv[entry.key] = entry.value;
      }
      _adv['preset_active'] = draft.presetKey;
      // تُخزَّن الحقول كاملةً (بيانات وصفية + تسمية عربية) كي تبقى قابلة
      // للعرض والاستعادة لاحقاً دون الرجوع إلى القالب.
      _adv['preset_custom_fields'] = draft.customFields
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
      _adv['preset_disabled_modules'] = draft.disabledModules;
      _dirty = true;
      _draftVersion++;
      _tierVersion++;
    });
    AppToast.success(
      context,
      'تم تطبيق قالب «${draft.nameAr}» على المسودة',
      details: 'لم يُحفظ شيء بعد — راجع التغييرات ثم اضغط «حفظ كافة الإعدادات».',
    );
  }

  void _discardPresetDraft() {
    setState(() {
      _presetDraft = null;
      _presetSelected = _s('preset_active');
    });
  }

  /// المفاتيح التي لا يمسّها أي قالب نشاط (تطابق المحمي في الخادم).
  static const Set<String> _protectedPresetKeys = <String>{
    'tax_enabled',
    'tax_default_rate',
    'tax_inclusive_pricing',
    'tax_tiers',
    'accounting_base_currency',
    'accounting_decimals',
    'inv_prefix',
    'inv_start_number',
    'quote_prefix',
    'quote_start_number',
    'pay_prefix',
    'pay_start_number',
    'company_name',
    'company_name_en',
    'company_activity',
    'tax_number',
    'commercial_registration',
    'company_logo',
    'multi_currency_enabled',
    'auto_post_invoices',
    'auto_post_vouchers',
    'block_edit_posted',
    'google_sync_enabled',
    'acc_cash_account',
    'acc_sales_account',
    'acc_purchases_account',
    'acc_inventory_account',
    'acc_customers_account',
    'acc_suppliers_account',
    'acc_retained_earnings_account',
    'acc_fx_diff_account',
  };

  IconData _presetIcon(String name) {
    switch (name) {
      case 'storefront':
        return Icons.storefront_outlined;
      case 'business_center':
        return Icons.business_center_outlined;
      case 'medical_services':
      case 'health_and_safety':
        return Icons.medical_services_outlined;
      case 'agriculture':
        return Icons.agriculture_outlined;
      default:
        return Icons.tune;
    }
  }

  Widget _buildPresetTab() {
    if (_presetsLoading && _presets.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    final active = _s('preset_active');
    return _tabBody(TabIdx.preset, <Widget>[
      _card(
        title: 'قالب النشاط الجاهز',
        icon: Icons.tune,
        subtitle: 'اختر نشاط منشأتك ليجهّز النظام التسميات والوحدات والحقول '
            'المخصّصة المناسبة. التطبيق معاينة فقط — لا يُحفظ شيء إلا بزرّ '
            '«حفظ كافة الإعدادات» أسفل الشاشة.',
        children: <Widget>[
          if (_presets.isEmpty)
            _hint('تعذّر تحميل قوالب النشاط. اضغط «إعادة تحميل» أعلى الشاشة.')
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 980;
                final cards = <Widget>[
                  for (final preset in _presets) _presetCard(preset, active, wide),
                ];
                if (wide) {
                  return Wrap(
                    spacing: AppDimens.s3,
                    runSpacing: AppDimens.s3,
                    children: <Widget>[
                      for (final card in cards)
                        SizedBox(
                          width: (constraints.maxWidth - AppDimens.s3 * 3) / 4,
                          child: card,
                        ),
                    ],
                  );
                }
                return Column(
                  children: <Widget>[
                    for (final card in cards) ...<Widget>[
                      card,
                      const SizedBox(height: AppDimens.s3),
                    ],
                  ],
                );
              },
            ),
          const SizedBox(height: AppDimens.s2),
          _hint('لا يغيّر القالب أي بيانات مسجّلة، ولا يمسّ الضرائب أو العملة '
              'أو دليل الحسابات أو ترقيم المستندات أو هوية المنشأة.'),
        ],
      ),
      if (_presetDraft != null) _presetPreviewCard(_presetDraft!),
      _card(
        title: 'الحقول المخصّصة المقترحة',
        icon: Icons.list_alt_outlined,
        subtitle: 'حقول تُضاف لبطاقات العملاء والأصناف والفواتير بحسب النشاط.',
        children: <Widget>[
          ..._presetFieldRows(),
        ],
      ),
    ]);
  }

  Widget _presetCard(ActivityPreset preset, String active, bool compact) {
    final isActive = preset.key == active;
    final isSelected = preset.key == _presetSelected;
    return InkWell(
      onTap: _presetBusy ? null : () => _previewPreset(preset.key),
      borderRadius: BorderRadius.circular(AppDimens.radiusCard),
      child: Container(
        padding: const EdgeInsets.all(AppDimens.s3),
        decoration: BoxDecoration(
          color: AppColors.scaffoldFor(context),
          borderRadius: BorderRadius.circular(AppDimens.radiusCard),
          border: Border.all(
            color: isSelected
                ? AppColors.primaryFor(context)
                : (isActive
                    ? AppColors.successFor(context)
                    : AppColors.borderFor(context)),
            width: isSelected || isActive ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  _presetIcon(preset.icon),
                  size: 20,
                  color: isSelected
                      ? AppColors.primaryTextFor(context)
                      : AppColors.textMutedFor(context),
                ),
                const SizedBox(width: AppDimens.s2),
                Expanded(
                  child: Text(
                    preset.nameAr,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: AppColors.fieldLabelFor(context),
                    ),
                  ),
                ),
                if (isActive)
                  Icon(Icons.verified_outlined,
                      size: 16, color: AppColors.successFor(context)),
              ],
            ),
            const SizedBox(height: AppDimens.s2),
            Text(
              preset.summaryAr,
              maxLines: compact ? 4 : 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: AppColors.textMutedFor(context),
              ),
            ),
            const SizedBox(height: AppDimens.s2),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '${preset.customFields.length} حقلاً · '
                    '${preset.disabledModules.length} وحدة مخفيّة',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textMutedFor(context),
                    ),
                  ),
                ),
                const SizedBox(width: AppDimens.s2),
                if (isSelected)
                  Text(
                    'معاينة',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: AppColors.primaryTextFor(context),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _presetPreviewCard(PresetDraft draft) {
    return _card(
      title: 'معاينة التغييرات — ${draft.nameAr}',
      icon: Icons.preview_outlined,
      subtitle: draft.offline
          ? 'عُرضت المعاينة محلياً (بلا اتصال). لم يُحفظ شيء.'
          : 'هذه معاينة فقط. لم يُحفظ شيء في النظام بعد.',
      children: <Widget>[
        if (draft.changes.isEmpty)
          _hint('لا تغييرات: الإعدادات الحالية مطابقة لهذا القالب.')
        else
          ...<Widget>[
            for (final change in draft.changes.take(20))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.chevron_left, size: 16,
                        color: AppColors.textMutedFor(context)),
                    Expanded(
                      child: Text(
                        change.labelAr.isEmpty ? change.key : change.labelAr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.fieldLabelFor(context),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppDimens.s2),
                    Expanded(
                      child: Text(
                        '${change.before.isEmpty ? '—' : change.before} ← '
                        '${change.after.isEmpty ? '—' : change.after}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppColors.totalAccentFor(context),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (draft.changes.length > 20)
              Padding(
                padding: const EdgeInsets.only(top: AppDimens.s2),
                child: _hint('و ${draft.changes.length - 20} تغييراً آخر…'),
              ),
          ],
        if (draft.protectedKeys.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppDimens.s3),
          _hint('مفاتيح محميّة لن يمسّها القالب: '
              '${draft.protectedKeys.length} مفتاحاً (ضرائب/عملة/ترقيم/هوية).'),
        ],
        if (draft.disabledModules.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppDimens.s2),
          _hint('وحدات ستُخفى من القائمة الجانبية: '
              '${draft.disabledModules.length} شاشة.'),
        ],
        const SizedBox(height: AppDimens.s3),
        Row(
          children: <Widget>[
            Expanded(
              child: AppButton(
                label: 'تطبيق على المسودة',
                icon: Icons.check_circle_outline,
                onPressed: draft.changes.isEmpty ? null : _applyPresetDraft,
              ),
            ),
            const SizedBox(width: AppDimens.s3),
            SizedBox(
              width: 140,
              child: AppButton(
                label: 'إلغاء المعاينة',
                variant: AppButtonVariant.secondary,
                onPressed: _discardPresetDraft,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// أسماء أنواع الحقول بالعربية (لا تُعرض الرموز الإنجليزية للعميل).
  static const Map<String, String> _fieldTypeAr = <String, String>{
    'text': 'نصّ',
    'textarea': 'نصّ طويل',
    'number': 'رقم',
    'date': 'تاريخ',
    'select': 'قائمة اختيار',
    'checkbox': 'نعم/لا',
  };

  List<Widget> _presetFieldRows() {
    final preset = _presets.where((p) => p.key == _presetSelected).toList();
    final fields = preset.isEmpty
        ? (_presetDraft?.customFields ?? const <PresetField>[])
        : preset.first.customFields;
    if (fields.isEmpty) {
      return <Widget>[
        _hint('اختر قالب نشاط من الأعلى لعرض الحقول المقترحة.'),
      ];
    }
    return <Widget>[
      for (final field in fields)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppDimens.s1),
          child: Row(
            children: <Widget>[
              Icon(Icons.add_circle_outline, size: 16,
                  color: AppColors.primaryTextFor(context)),
              const SizedBox(width: AppDimens.s2),
              Expanded(
                child: Text(
                  field.labelAr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.fieldLabelFor(context),
                  ),
                ),
              ),
              const SizedBox(width: AppDimens.s2),
              Expanded(
                child: Text(
                  '${field.targetLabelAr} · '
                  '${_fieldTypeAr[field.fieldType] ?? 'نصّ'}'
                  '${field.required ? ' · إلزامي' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textMutedFor(context),
                  ),
                ),
              ),
            ],
          ),
        ),
    ];
  }
}
