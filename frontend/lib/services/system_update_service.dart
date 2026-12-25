// lib/services/system_update_service.dart
// ============================================================================
// خدمة نظام التحديث الآمن — YAseen ERP
// ============================================================================
// تتحدّث مع نقاط النهاية:
//   GET  /system/version            الإصدار الحالي + مسارات البيانات المحمية
//   POST /system/check-update       فحص وجود تحديث (يُدار انقطاع الشبكة بهدوء)
//   POST /system/apply-update       تثبيت تحديث مُنزَّل من الإنترنت
//   POST /system/apply-local-update تثبيت حزمة .zip محلية (بلا إنترنت)
//   GET  /system/update-history     سجل التحديثات
//
// ملاحظات تصميمية:
//   • الخادم يرفض كل طلب بـ success=false بدل رمي 500، والـInterceptor في
//     ApiClient يحوّل success=false إلى DioException. لذلك نستخرج هنا مغلّف
//     الاستجابة من الاستثناء ونعيده كما هو: غياب الإنترنت سلوك طبيعي لا خطأ.
//   • رفع الحزمة يستخدم MultipartFile.fromFile (بثّ) لا تحميلها في الذاكرة،
//     حتى لا يتضخّم استهلاك الذاكرة عند حزمة كبيرة.
//   • لا تُحفظ أي نتيجة هنا؛ الحفظ مسؤولية شاشة الإعدادات وحدها.
// ============================================================================

import 'package:dio/dio.dart';

import 'api_client.dart';

class SystemUpdateService {
  SystemUpdateService({Dio? dio}) : _dio = dio ?? ApiClient().dio;

  final Dio _dio;

  /// مهلة قصيرة للفحص: المستخدم لا ينتظر أكثر من ثوانٍ على شبكة مقطوعة.
  static const Duration checkTimeout = Duration(seconds: 20);

  /// مهلة أطول للتثبيت: تنزيل الحزمة + نسخة احتياطية لقاعدة البيانات.
  static const Duration applyTimeout = Duration(minutes: 10);

  // ─── 1) معلومات الإصدار ───────────────────────────────────────────────────
  Future<Map<String, dynamic>> fetchVersion() async {
    final res = await _dio.get<dynamic>(
      '/system/version',
      options: Options(receiveTimeout: checkTimeout),
    );
    return _unwrap(res.data);
  }

  // ─── 2) فحص التحديث ───────────────────────────────────────────────────────
  /// يعيد دائماً خريطة، ولا يرمي استثناء عند انقطاع الإنترنت.
  Future<Map<String, dynamic>> checkUpdate({String? manifestUrl}) async {
    try {
      final res = await _dio.post<dynamic>(
        '/system/check-update',
        data: <String, dynamic>{
          if (manifestUrl != null && manifestUrl.trim().isNotEmpty)
            'manifest_url': manifestUrl.trim(),
        },
        options: Options(receiveTimeout: checkTimeout),
      );
      return _unwrap(res.data);
    } on DioException catch (e) {
      final body = e.response?.data;
      if (body is Map) {
        final map = _unwrap(body);
        map.putIfAbsent('online', () => false);
        map.putIfAbsent('update_available', () => false);
        return map;
      }
      return <String, dynamic>{
        'ok': false,
        'online': false,
        'update_available': false,
        'configured': (manifestUrl ?? '').trim().isNotEmpty,
        'message': 'لا يوجد اتصال بالإنترنت حالياً. يمكنك تحديث النظام من '
            'ملف محلي (.zip) دون أي مشكلة.',
      };
    }
  }

  // ─── 3) تثبيت تحديث من الإنترنت ───────────────────────────────────────────
  Future<Map<String, dynamic>> applyUpdate({
    String? manifestUrl,
    String? downloadUrl,
    String? sha256,
    String? targetVersion,
    String? releaseNotesAr,
  }) async {
    try {
      final res = await _dio.post<dynamic>(
        '/system/apply-update',
        data: <String, dynamic>{
          if (manifestUrl != null && manifestUrl.trim().isNotEmpty)
            'manifest_url': manifestUrl.trim(),
          if (downloadUrl != null && downloadUrl.trim().isNotEmpty)
            'download_url': downloadUrl.trim(),
          if (sha256 != null && sha256.trim().isNotEmpty)
            'sha256': sha256.trim(),
          if (targetVersion != null && targetVersion.trim().isNotEmpty)
            'target_version': targetVersion.trim(),
          if (releaseNotesAr != null && releaseNotesAr.trim().isNotEmpty)
            'release_notes_ar': releaseNotesAr.trim(),
        },
        options: Options(receiveTimeout: applyTimeout),
      );
      return _unwrap(res.data);
    } on DioException catch (e) {
      return _errorEnvelope(e, 'لم يكتمل التحديث. لم تُلمس بياناتك.');
    }
  }

  // ─── 4) تثبيت تحديث من ملف محلي ───────────────────────────────────────────
  Future<Map<String, dynamic>> applyLocalUpdate({
    required String filePath,
    String? filename,
    String? sha256,
    String? targetVersion,
  }) async {
    try {
      final name = (filename ?? filePath.split(RegExp(r'[\\/]')).last).trim();
      final form = FormData.fromMap(<String, dynamic>{
        'file': await MultipartFile.fromFile(
          filePath,
          filename: name.isEmpty ? 'update.zip' : name,
        ),
        if (sha256 != null && sha256.trim().isNotEmpty) 'sha256': sha256.trim(),
        if (targetVersion != null && targetVersion.trim().isNotEmpty)
          'target_version': targetVersion.trim(),
      });
      final res = await _dio.post<dynamic>(
        '/system/apply-local-update',
        data: form,
        options: Options(receiveTimeout: applyTimeout),
      );
      return _unwrap(res.data);
    } on DioException catch (e) {
      return _errorEnvelope(e, 'لم يكتمل التحديث من الملف المحلي.');
    }
  }

  // ─── 5) سجل التحديثات ─────────────────────────────────────────────────────
  Future<List<Map<String, dynamic>>> history({int limit = 10}) async {
    try {
      final res = await _dio.get<dynamic>(
        '/system/update-history',
        queryParameters: <String, dynamic>{'limit': limit},
        options: Options(receiveTimeout: checkTimeout),
      );
      final data = _unwrap(res.data);
      final raw = data['items'];
      if (raw is List) {
        return raw
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(growable: false);
      }
      return const <Map<String, dynamic>>[];
    } on DioException {
      return const <Map<String, dynamic>>[];
    }
  }

  // ─── أدوات داخلية ─────────────────────────────────────────────────────────
  /// استخراج `data` من مغلّف الاستجابة مع الحفاظ على الحقول العلوية.
  static Map<String, dynamic> _unwrap(dynamic body) {
    if (body is! Map) {
      return <String, dynamic>{'data': body};
    }
    final map = Map<String, dynamic>.from(body);
    final data = map['data'];
    if (data is Map) {
      final merged = Map<String, dynamic>.from(data);
      merged.putIfAbsent(
          'success', () => map['success'] is bool ? map['success'] : true);
      if (map['message'] is String &&
          (merged['message'] == null || '${merged['message']}'.isEmpty)) {
        merged['message'] = map['message'];
      }
      return merged;
    }
    if (map.containsKey('success')) {
      map.putIfAbsent('message', () => '');
    }
    return map;
  }

  /// بناء ردّ فشل موحّد من DioException دون تسريب تفاصيل تقنية للمستخدم.
  static Map<String, dynamic> _errorEnvelope(DioException e, String fallback) {
    final body = e.response?.data;
    if (body is Map) {
      final map = _unwrap(body);
      if ('${map['message'] ?? ''}'.trim().isNotEmpty) return map;
    }
    final offline = e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.sendTimeout ||
        e.type == DioExceptionType.receiveTimeout;
    return <String, dynamic>{
      'success': false,
      'applied': false,
      'message': offline
          ? 'تعذّر إكمال العملية بسبب انقطاع الاتصال. لم تُلمس بياناتك، '
              'ولا تزال النسخة الحالية تعمل.'
          : fallback,
      'code': offline ? 'offline' : 'request_failed',
    };
  }
}
