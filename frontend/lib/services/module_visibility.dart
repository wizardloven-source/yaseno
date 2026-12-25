/// YAseen ERP — رؤية الوحدات حسب قالب النشاط
/// ==========================================
///
/// قالب النشاط (Client Setup Presets) قد يُخفي وحدات لا يحتاجها النشاط —
/// مثل قسم المخزون والمشتريات في نشاط خدمي. هذا الملف يقرأ الإعدادات
/// المحفوظة (`preset_disabled_modules`) ويجيب على سؤال واحد:
///
///     هل هذا المسار مخفي في هذا النشاط؟
///
/// ثم تستخدمه القائمة الجانبية (وحرّاس المسارات) حتى لا يصل المستخدم إلى
/// شاشة معطّلة أو رابط ميّت.
///
/// ملاحظات سلامة:
///   • الإخفاء عرضٌ فقط — لا حذف بيانات ولا تعطيل خادم.
///   • إن تعذّر الاتصال تبقى كل الوحدات ظاهرة (لا نُخفي شيئاً بالخطأ).
///   • الإعدادات تُقرأ مرة واحدة وتُحدَّث بعد كل حفظ.
library;

import 'package:flutter/foundation.dart';

import 'api_service.dart';

/// مفاتيح وحدات لا تبدأ بشرطة مائلة، تُترجم إلى بادئات مسارات.
const Map<String, List<String>> _moduleRoutePrefixes = <String, List<String>>{
  'purchasing': <String>[
    '/purchase-orders',
    '/purchase',
    '/inventory',
    '/products',
    '/categories',
    '/returns/purchases',
  ],
  'inventory': <String>['/inventory', '/products', '/categories'],
  'pos': <String>['/pos'],
  'manufacturing': <String>['/manufacturing'],
  'sales': <String>['/invoices', '/sales'],
  'reports': <String>['/reports'],
  'projects': <String>['/projects', '/centers'],
};

/// حالة إخفاء الوحدات — تُحدَّث بعد حفظ الإعدادات.
class ModuleVisibility extends ChangeNotifier {
  ModuleVisibility._();

  static final ModuleVisibility instance = ModuleVisibility._();

  /// البادئات المخفيّة كما وردت من الإعدادات.
  Set<String> _disabledRoutes = <String>{};

  /// مفاتيح الوحدات المخفيّة (غير المسارات).
  Set<String> _disabledModules = <String>{};

  /// القالب النشط (للعرض فقط).
  String _activePreset = '';

  bool _loaded = false;

  String get activePreset => _activePreset;
  bool get loaded => _loaded;
  bool get hasHidden => _disabledRoutes.isNotEmpty || _disabledModules.isNotEmpty;

  /// هل وُجد إخفاء لهذا المسار؟
  bool isHidden(String route) {
    if (!hasHidden || route.isEmpty) return false;
    final path = route.split('?').first;
    // الإعدادات دائماً متاحة حتى يُلغى الإخفاء من نفس الشاشة.
    if (path.startsWith('/settings')) return false;
    for (final prefix in _disabledRoutes) {
      if (_matches(path, prefix)) return true;
    }
    for (final module in _disabledModules) {
      final prefixes = _moduleRoutePrefixes[module];
      if (prefixes == null) continue;
      for (final prefix in prefixes) {
        if (_matches(path, prefix)) return true;
      }
    }
    return false;
  }

  static bool _matches(String path, String prefix) {
    if (prefix.isEmpty) return false;
    final clean = prefix.endsWith('/')
        ? prefix.substring(0, prefix.length - 1)
        : prefix;
    if (clean.isEmpty) return false;
    return path == clean || path.startsWith('$clean/');
  }

  /// يقرأ الإعدادات من الخادم. يتجاهل كل فشل بأمان.
  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    try {
      final res = await ApiService().getSettings();
      final data = res['data'] ?? res;
      final adv = (data is Map ? data['advanced'] : null) as Map? ?? const {};
      applyFromSettings(adv);
    } catch (_) {
      // تعذّر الاتصال: لا نُخفي أي وحدة.
    }
  }

  /// يطبّق القيم من خريطة الإعدادات المتقدّمة مباشرة.
  void applyFromSettings(Map<dynamic, dynamic> advanced) {
    final routes = <String>{};
    final modules = <String>{};
    final raw = advanced['preset_disabled_modules'];
    if (raw is List) {
      for (final item in raw) {
        final token = item?.toString().trim() ?? '';
        if (token.isEmpty) continue;
        if (token.startsWith('/')) {
          routes.add(token);
        } else {
          modules.add(token);
        }
      }
    }
    final preset = advanced['preset_active']?.toString() ?? '';
    _disabledRoutes = routes;
    _disabledModules = modules;
    _activePreset = preset;
    _loaded = true;
    notifyListeners();
  }

  /// يُستخدم عند إلغاء القالب (إظهار كل الوحدات).
  void clear() {
    if (!hasHidden && _activePreset.isEmpty) return;
    _disabledRoutes = <String>{};
    _disabledModules = <String>{};
    _activePreset = '';
    notifyListeners();
  }
}
