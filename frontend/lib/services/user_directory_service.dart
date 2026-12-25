// lib/services/user_directory_service.dart
//
// دليل المستخدمين لشاشة «اختيار المستخدم» التي تسبق كلمة المرور.
//
// سبب وجود هذا الملف: شاشة الاختيار تُعرض **قبل** تسجيل الدخول، فلا يوجد
// رمز وصول بعد. لذلك نعتمد على نقطة عامة مخصّصة (GET /auth/selectable-users)
// تُرجع الحقول الدنيا فقط، مع ذاكرة محلية بديلة عند تعذّر الاتصال.
//
// وقاعدة صارمة: هذه الطبقة **لا تحمل أي سرّ**. لا بريد، ولا كلمة مرور، ولا
// صلاحيات. الذاكرة المحلية تحفظ ما يعرضه الخادم حرفياً ولا تضيف عليه شيئاً.

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';

/// مستخدم قابل للاختيار قبل الدخول — الحقول التي يرسمها الخادم فقط.
class PickableUser {
  const PickableUser({
    required this.id,
    required this.username,
    required this.fullName,
    required this.roleName,
    this.isActive = true,
  });

  final String id;
  final String username;
  final String fullName;
  final String roleName;
  final bool isActive;

  /// الاسم المعروض: الاسم الكامل إن وُجد، وإلا اسم المستخدم.
  String get displayName => fullName.trim().isNotEmpty ? fullName.trim() : username;

  /// الحرفان الأولان لرسم الصورة الرمزية بلا صورة.
  String get initials {
    final parts = displayName
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList(growable: false);
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.firstChar();
    return '${parts.first.firstChar()}${parts[1].firstChar()}';
  }

  static PickableUser? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = (raw['id'] ?? '').toString();
    final username = (raw['username'] ?? '').toString();
    if (id.isEmpty || username.isEmpty) return null;
    return PickableUser(
      id: id,
      username: username,
      fullName: (raw['full_name'] ?? '').toString(),
      roleName: (raw['role_name'] ?? '').toString(),
      isActive: raw['is_active'] != false,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'full_name': fullName,
        'role_name': roleName,
        'is_active': isActive,
      };
}

extension on String {
  /// أول حرف بأمان (لا نستعمل substring على نصّ فارغ).
  String firstChar() => isEmpty ? '?' : substring(0, 1);
}

class UserDirectoryService {
  UserDirectoryService._();
  static final UserDirectoryService instance = UserDirectoryService._();

  static const String _kCache = 'login_user_directory_v1';
  static const String _kLastPicked = 'login_last_picked_user';
  static const String _kLastUsername = 'login_last_username';

  /// نتيجة الجلب: إمّا قائمة من الخادم، أو `null` إن تعذّر الوصول.
  ///
  /// نُرجع null لا استثناء، لأن الشاشة تعرض رسالة عربية هادئة وتستخدم
  /// الذاكرة المحلية بدل أن تُسقط التطبيق في مسار خطأ.
  Future<List<PickableUser>?> fetchFromServer() async {
    try {
      final res = await ApiClient().dio.get('/auth/selectable-users');
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      final data = body['data'];
      final items = data is Map ? data['items'] : null;
      if (items is! List) return null;

      final users = items
          .map(PickableUser.fromJson)
          .whereType<PickableUser>()
          .where((u) => u.isActive)
          .toList(growable: false);

      await saveCache(users);
      return users;
    } catch (_) {
      return null;
    }
  }

  /// آخر قائمة معروفة من هذا الجهاز (تنجح بلا خادم).
  Future<List<PickableUser>> loadCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kCache);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .map(PickableUser.fromJson)
          .whereType<PickableUser>()
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveCache(List<PickableUser> users) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kCache, jsonEncode(users.map((u) => u.toJson()).toList()));
    } catch (_) {
      // فشل الذاكرة المحلية لا يوقف الدخول — القائمة وصلت من الخادم أصلاً.
    }
  }

  /// إضافة/تحديث مستخدم واحد في الذاكرة (بعد دخول ناجح مثلاً).
  Future<void> rememberUser(PickableUser user) async {
    final cached = await loadCache();
    final next = [
      user,
      ...cached.where((u) => u.id != user.id),
    ];
    await saveCache(next);
  }

  Future<String?> lastPickedUserId() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_kLastPicked);
    } catch (_) {
      return null;
    }
  }

  Future<void> rememberLastPicked(String userId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kLastPicked, userId);
    } catch (_) {
      // تفضيل عرضي فقط.
    }
  }

  /// تذكّر آخر اسم مستخدم دخل بنجاح (يُستعمل عند إعادة ترتيب البطاقات
  /// وحين يصل الدخول من المسار اليدوي بلا معرّف).
  Future<void> rememberLastPickedUsername(String username) async {
    final trimmed = username.trim();
    if (trimmed.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kLastUsername, trimmed);
    } catch (_) {
      // تفضيل عرضي فقط.
    }
    // نربط الاسم بمعرّفه إن كان في الذاكرة، حتى يظهر علامة «آخر دخول».
    final cached = await loadCache();
    for (final u in cached) {
      if (u.username.toLowerCase() == trimmed.toLowerCase()) {
        await rememberLastPicked(u.id);
        return;
      }
    }
  }
}
