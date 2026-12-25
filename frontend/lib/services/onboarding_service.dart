// lib/services/onboarding_service.dart
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ya_seen_erp_flutter/services/api_client.dart';

/// حالات معالج البداية (تُخزَّن محلياً على الجهاز)
class OnboardingState {
  static const String fresh = 'fresh';
  static const String inProgress = 'in_progress';
  static const String skipped = 'skipped';
  static const String done = 'done';
}

class OnboardingService {
  OnboardingService._();
  static final OnboardingService instance = OnboardingService._();

  static const String _kState = 'onboarding_state';
  static const String _kStep = 'onboarding_step';
  static const String _kData = 'onboarding_data';

  String _state = OnboardingState.fresh;
  int _step = 0;
  bool _loaded = false;

  String get state => _loaded ? _state : OnboardingState.fresh;
  int get savedStep => _loaded ? _step : 0;

  /// هل يحقّ لهذه النسخة من الواجهة أن تعرض معالج البداية؟
  ///
  /// 🔴 هذا الشرط كان «الحالة المحلية fresh أو inProgress» وحده، فكان
  /// **كل جهاز جديد أو كل تثبيت جديد** يُجبَر على المعالج لأن ذاكرته
  /// المحلية `fresh` — حتى لو كان الخادم عامراً بمستخدمين وبيانات.
  /// الذاكرة المحلية تصف هذا الجهاز لا حالة المنشأة، فلا تصلح وحدها قراراً.
  ///
  /// القاعدة الآن: المعالج مطلوب فقط حين يؤكّد **الخادم** أن النظام جديد
  /// فعلاً، ولم يكن مكتملاً على هذا الجهاز بالفعل. أي شكّ = لا معالج.
  bool get requiresSetup =>
      _loaded && _serverConfirmsFresh && !completedLocally;

  /// آخر حكم صادر عن الخادم بخصوص الحاجة للمعالج.
  ///
  /// False افتراضياً: غياب الحكم يعني «لا تفرض المعالج». فرض المعالج
  /// بالخطأ يحبس المستخدم خارج نظامه العامل؛ وعدم فرضه بالخطأ يعرض
  /// عليه شاشة دخول لا حساب له فيها — والثاني أقلّ ضرراً بكثير.
  bool _serverConfirmsFresh = false;

  /// يُستدعى من فحص الحالة في شاشة البداية: حكم الخادم يُحفظ هنا.
  void applyServerVerdict({required bool needsSetup, bool trusted = true}) {
    _serverConfirmsFresh = trusted && needsSetup;
  }

  /// المعالج مكتمل على هذا الجهاز (بعد نجاح التهيئة أو بتخطٍّ صريح).
  bool get completedLocally =>
      _loaded && (state == OnboardingState.done || state == OnboardingState.skipped);

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _state = prefs.getString(_kState) ?? OnboardingState.fresh;
    _step = prefs.getInt(_kStep) ?? 0;
    _loaded = true;
  }

  Future<void> saveStep(int step) async {
    _step = step;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kStep, step);
    if (_state == OnboardingState.fresh) {
      _state = OnboardingState.inProgress;
      await prefs.setString(_kState, _state);
    }
  }

  Future<void> markDone() async {
    _state = OnboardingState.done;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kState, _state);
    await prefs.setInt(_kStep, 0);
  }

  Future<void> skip() async {
    _state = OnboardingState.skipped;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kState, _state);
  }

  Future<void> saveData(Map<String, dynamic> data) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await loadData();
    current.addAll(data);
    await prefs.setString(_kData, jsonEncode(current));
  }

  Future<Map<String, dynamic>> loadData() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kData);
    if (raw == null || raw.isEmpty) return {};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  // =========================================================================
  // API - معالج البداية
  // =========================================================================

  Future<Map<String, dynamic>> fetchOnboarding() async {
    try {
      final res = await ApiClient().dio.get('/onboarding');
      final data = res.data;
      if (data is Map && data['data'] is Map) {
        return Map<String, dynamic>.from(data['data'] as Map);
      }
      return {};
    } catch (_) {
      return {};
    }
  }

  Future<bool> saveOnboarding({
    Map<String, dynamic>? company,
    Map<String, dynamic>? financial,
  }) async {
    try {
      await ApiClient().dio.post('/onboarding', data: {
        if (company != null) 'company': company,
        if (financial != null) 'financial': financial,
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  /// لغة الواجهة المحفوظة (ui.language) - 'ar' افتراضياً
  Future<String> fetchLanguage() async {
    try {
      final res = await ApiClient().dio.get('/settings/ui');
      final data = res.data;
      final body = data is Map ? (data['data'] ?? data) : data;
      final lang = body is Map ? body['language'] : null;
      return lang is String && lang.isNotEmpty ? lang : 'ar';
    } catch (_) {
      return 'ar';
    }
  }

  Future<Map<String, dynamic>> updateSettings({
    Map<String, dynamic>? invoicing,
    Map<String, dynamic>? notifications,
  }) async {
    try {
      final res = await ApiClient().dio.put('/settings', data: {
        if (invoicing != null) 'invoicing': invoicing,
        if (notifications != null) 'notifications': notifications,
      });
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      return {'success': false};
    }
  }

  Future<Map<String, dynamic>> createRole({
    required String name,
    String? displayName,
    String? description,
    bool isAdmin = false,
  }) async {
    try {
      final res = await ApiClient().dio.post('/roles', data: {
        'name': name,
        if (displayName != null) 'display_name': displayName,
        if (description != null) 'description': description,
        'is_admin': isAdmin,
        'permission_ids': <String>[],
      });
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  Future<Map<String, dynamic>> createSite({
    required String code,
    required String name,
    String siteType = 'general',
    bool isDefault = false,
  }) async {
    try {
      final res = await ApiClient().dio.post('/sites', data: {
        'code': code,
        'name': name,
        'site_type': siteType,
        'is_default': isDefault,
      });
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  Future<Map<String, dynamic>> createUser({
    required String username,
    required String password,
    String? fullName,
    String? email,
  }) async {
    try {
      final res = await ApiClient().dio.post('/auth/users', data: {
        'username': username,
        'password': password,
        if (fullName != null && fullName.isNotEmpty) 'first_name': fullName,
        if (email != null && email.isNotEmpty) 'email': email,
        'is_active': true,
      });
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  // =========================================================================
  // API - مزامنة Google Drive
  // =========================================================================

  Future<Map<String, dynamic>> uploadGoogleCredentials(String credentialsJson) async {
    try {
      final res = await ApiClient().dio.put(
        '/google-sync/credentials',
        data: {'credentials_json': credentialsJson},
      );
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  Future<Map<String, dynamic>> googleSyncStatus() async {
    try {
      final res = await ApiClient().dio.get('/google-sync/status');
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  Future<Map<String, dynamic>> startGoogleAuth() async {
    try {
      final res = await ApiClient().dio.post('/google-sync/auth/start');
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  Future<Map<String, dynamic>> resetGoogleAuth() async {
    try {
      final res = await ApiClient().dio.post('/google-sync/auth/reset');
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  Future<Map<String, dynamic>> setGoogleSyncEnabled(bool enabled) async {
    try {
      final res = await ApiClient().dio.post(
        '/google-sync/toggle',
        data: {'enabled': enabled},
      );
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  Future<Map<String, dynamic>> googleSyncNow() async {
    try {
      final res = await ApiClient().dio.post('/google-sync/sync-now');
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }
}
