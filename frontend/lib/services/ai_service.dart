/// YAseen ERP — خدمة المساعد الذكي
/// ================================
///
/// كل الاتصالات بالمساعد تمر من هنا. القاعدة الحاكمة:
/// **لا استثناء يتسرّب إلى الشاشة** — كل فشل يتحوّل إلى حالة أو رسالة عربية،
/// لأن المساعد ميزة مساعدة ولا يجوز أن تعطّل ERP أو تُبطئه.
///
/// تعتمد على `ApiClient` القائم (dio + التوكن + العنوان)، فلا إعداد شبكة جديد.
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/models/ai/ai_models.dart';
import 'api_client.dart';

class AiService {
  AiService._();
  static final AiService instance = AiService._();

  static const String _historyKey = 'ai_conversations_v1';
  static const String _activeConversationKey = 'ai_active_conversation_v1';

  // =========================================================================
  // الاتصال والحالة
  // =========================================================================

  /// حالة الاتصال الحالية — لا ترفع استثناء أبداً.
  Future<AiStatus> status() async {
    try {
      final res = await ApiClient().dio.get('/ai/status');
      final data = _unwrap(res.data);
      if (data == null) return AiStatus.initial;
      return AiStatus.fromJson(data);
    } catch (e) {
      _logFailure('AiService.status', e);
      return AiStatus.initial.copyWith(
        errorReason: 'network_error',
        errorMessageAr: _failureMessageAr(e, 'تعذّر الوصول إلى خدمة المساعد الذكي.'),
      );
    }
  }

  /// اتصال بضغطة واحدة — اكتشاف تلقائي أو مسار يدوي.
  Future<AiStatus> connect({String? manualPath, String? providerId}) async {
    try {
      final res = await ApiClient().dio.post(
        '/ai/connect',
        data: {
          if (manualPath != null && manualPath.trim().isNotEmpty)
            'manual_path': manualPath.trim(),
          if (providerId != null) 'provider_id': providerId,
          'save_path': true,
        },
        // الاتصال قد يشغّل خدمة محلية كاملة: مهلة أطول من الافتراضية.
        options: _connectTimeout(),
      );
      final data = _unwrap(res.data);
      if (data == null) return AiStatus.initial;
      return AiStatus.fromJson(data);
    } catch (e) {
      _logFailure('AiService.connect', e);
      return AiStatus.initial.copyWith(
        // الخادم يرسل سبباً دقيقاً (`not_found`/`binary_failed`/`server_*`).
        // قولبة كل شيء إلى `network_error` تُفقد الواجهة قدرة التمييز بين
        // «الملف غير موجود» و«الشبكة سقطت»، وتُظهر إرشاداً خاطئاً.
        errorReason: _errorReasonFrom(e) ?? 'network_error',
        errorMessageAr: _failureMessageAr(e, 'تعذّر تنفيذ طلب الاتصال.'),
      );
    }
  }

  /// قطع الاتصال — لا يحذف الإعدادات.
  Future<AiStatus> disconnect() async {
    try {
      final res = await ApiClient().dio.post('/ai/disconnect');
      final data = _unwrap(res.data);
      if (data == null) return AiStatus.initial;
      return AiStatus.fromJson(data);
    } catch (e) {
      _logFailure('AiService.disconnect', e);
      return AiStatus.initial.copyWith(
        errorReason: 'network_error',
        errorMessageAr: _failureMessageAr(
          e,
          'تعذّر قطع الاتصال بالمساعد الذكي.',
        ),
      );
    }
  }

  /// قائمة النماذج — تُبنى ديناميكياً، فأي نموذج يُضاف يظهر تلقائياً.
  Future<List<AiModel>> models({bool includePaid = true}) async {
    try {
      final res = await ApiClient().dio.get(
        '/ai/models',
        queryParameters: {'include_paid': includePaid},
      );
      final data = _unwrap(res.data);
      if (data == null) return const [];
      final items = data['items'];
      if (items is! List) return const [];
      return items
          .whereType<Map>()
          .map((e) => AiModel.fromJson(Map<String, dynamic>.from(e)))
          .where((m) => m.modelId.isNotEmpty)
          .toList(growable: false);
    } catch (e) {
      _logFailure('AiService.models', e);
      return const [];
    }
  }

  /// المزوّدون المسجّلون (للتوسّع المستقبلي).
  Future<List<AiProviderInfo>> providers() async {
    try {
      final res = await ApiClient().dio.get('/ai/providers');
      final data = _unwrap(res.data);
      if (data == null) return const [];
      final items = data['items'];
      if (items is! List) return const [];
      return items
          .whereType<Map>()
          .map((e) => AiProviderInfo.fromJson(Map<String, dynamic>.from(e)))
          .toList(growable: false);
    } catch (e) {
      _logFailure('AiService.providers', e);
      return const [];
    }
  }

  // =========================================================================
  // ضبط المزوّدين — الحفظ والاختبار
  // =========================================================================

  /// سياسة المساعد المحفوظة كما يقرأها الخادم (نفس مفاتيح الإعدادات).
  Future<Map<String, dynamic>> settings() async {
    try {
      final res = await ApiClient().dio.get('/ai/settings');
      return _unwrap(res.data) ?? <String, dynamic>{};
    } catch (e) {
      _logFailure('AiService.settings', e);
      return <String, dynamic>{};
    }
  }

  /// حفظ سياسة المساعد (GET/PUT على المفاتيح نفسها التي يقرأها الخادم).
  ///
  /// لا يرفع استثناء: يعيد `{success, message}` كي تُظهر الشاشة سبباً عربياً.
  Future<Map<String, dynamic>> saveSettings(Map<String, dynamic> values) async {
    try {
      final res = await ApiClient().dio.put('/ai/settings', data: values);
      final body = res.data;
      if (body is Map) {
        return <String, dynamic>{
          'success': body['success'] == true,
          'message': (body['message'] ?? '').toString(),
          'data': _unwrap(body) ?? <String, dynamic>{},
        };
      }
      return <String, dynamic>{'success': false, 'message': ''};
    } catch (e) {
      _logFailure('AiService.saveSettings', e);
      return <String, dynamic>{
        'success': false,
        'message': _failureMessageAr(e, 'تعذّر حفظ إعدادات المساعد الذكي.'),
      };
    }
  }

  /// حفظ إعداد مزوّد واحد + مفتاحه (عبر المخزن الآمن في الخادم).
  ///
  /// [apiKey] الفارغ يعني «أبقِ المفتاح المحفوظ كما هو»، و[clearKey] يمسحه.
  /// يتطلّب صلاحية مدير نظام — الخادم يرفض بغيرها.
  Future<Map<String, dynamic>> saveProviderConfig({
    required String providerId,
    String baseUrl = '',
    String model = '',
    double timeout = 60.0,
    bool enabled = false,
    String fallbackProviderId = '',
    String apiKey = '',
    bool clearKey = false,
  }) async {
    try {
      final res = await ApiClient().dio.put(
        '/ai/config',
        data: {
          'provider_id': providerId,
          'base_url': baseUrl,
          'model': model,
          'timeout': timeout,
          'enabled': enabled,
          'fallback_provider_id': fallbackProviderId,
          if (apiKey.trim().isNotEmpty) 'api_key': apiKey.trim(),
          'clear_key': clearKey,
        },
        options: _connectTimeout(),
      );
      final body = res.data;
      if (body is Map) {
        final data = _unwrap(body) ?? <String, dynamic>{};
        return <String, dynamic>{
          'success': body['success'] == true,
          'message': (body['message'] ?? '').toString(),
          'data': data,
        };
      }
      return <String, dynamic>{'success': false, 'message': ''};
    } catch (e) {
      _logFailure('AiService.saveProviderConfig', e);
      return <String, dynamic>{
        'success': false,
        'message': _failureMessageAr(e, 'تعذّر حفظ إعداد المزوّد.'),
      };
    }
  }

  /// «اختبار الاتصال» الفعلي — بلا أثر جانبي، ويصنّف الفشل بأربع حالات.
  ///
  /// يعيد القاموس كما أرسله الخادم: `connected`, `error_reason`,
  /// `failure_kind`, `endpoint`, `version`, `has_key`.
  Future<Map<String, dynamic>> testProvider({
    String providerId = '',
    String baseUrl = '',
    String model = '',
    double? timeout,
  }) async {
    try {
      final res = await ApiClient().dio.post(
        '/ai/test',
        data: {
          'provider_id': providerId,
          'base_url': baseUrl,
          'model': model,
          if (timeout != null) 'timeout': timeout,
        },
        options: _connectTimeout(),
      );
      final body = res.data;
      if (body is Map) {
        final data = _unwrap(body) ?? <String, dynamic>{};
        return <String, dynamic>{
          'success': body['success'] == true,
          'message': (body['message'] ?? '').toString(),
          ...data,
        };
      }
      return <String, dynamic>{'connected': false, 'error_reason': 'test_failed'};
    } catch (e) {
      _logFailure('AiService.testProvider', e);
      return <String, dynamic>{
        'connected': false,
        'error_reason': _errorReasonFrom(e) ?? 'test_failed',
        'message': _failureMessageAr(e, 'تعذّر تنفيذ اختبار الاتصال.'),
      };
    }
  }

  // =========================================================================
  // المحادثة والشرح
  // =========================================================================

  /// إرسال طلب للمساعد. تعيد [AiReply] دائماً — حتى عند الفشل أو الإيقاف.
  ///
  /// [cancelToken] يسمح للشاشة بإيقاف الانتظار فوراً بدل تعليق الطلب حتى
  /// انتهاء مهلة الخادم الطويلة (5 دقائق). الإيقاف ليس فشلاً: تُعاد
  /// [AiReply] بـ `cancelled: true` ورسالة عربية محايدة، وتُحقن
  /// `stopped` في التحذيرات كي لا تُترجم إلى «تعذّر الاتصال».
  Future<AiReply> chat({
    required String message,
    List<AiChatMessage> history = const [],
    String? modelId,
    bool wantDraft = true,
    bool shareContext = true,
    CancelToken? cancelToken,
  }) async {
    try {
      final res = await ApiClient().dio.post(
        '/ai/chat',
        data: {
          'message': message,
          'history': history
              .where((m) => m.content.trim().isNotEmpty)
              .map((m) => m.toHistoryJson())
              .toList(),
          if (modelId != null && modelId.isNotEmpty) 'model_id': modelId,
          'want_draft': wantDraft,
          'share_context': shareContext,
        },
        options: _longTimeout(),
        cancelToken: cancelToken,
      );
      final data = _unwrap(res.data);
      if (data == null) {
        return const AiReply(
          explanationAr: 'لم يصل رد من المساعد الذكي. حاول مرة أخرى.',
        );
      }
      return AiReply.fromJson(data);
    } catch (e) {
      _logFailure('AiService.chat', e);
      if (_isCancellation(e)) {
        // إيقاف متعمّد من المستخدم: لا تحذير، لا «تعذّر الاتصال»، لا لون خطر.
        return const AiReply(
          explanationAr: 'أوقفت الطلب. أي شيء أُرسل قبل الإيقاف لم يُحفظ.',
          warnings: ['stopped'],
          cancelled: true,
        );
      }
      return AiReply(
        explanationAr: _failureMessageAr(
          e,
          'تعذّر الاتصال بالمساعد الذكي. النظام يعمل بشكل طبيعي — يمكنك المتابعة يدوياً.',
        ),
        warnings: const ['network_error'],
      );
    }
  }

  /// هل الخطأ ناتج عن إيقاف متعمّد (وليس عن انقطاع شبكة أو رفض خادم)؟
  bool _isCancellation(Object error) {
    if (error is DioException) {
      if (error.type == DioExceptionType.cancel) return true;
      final inner = error.error;
      if (inner is DioException && inner.type == DioExceptionType.cancel) {
        return true;
      }
    }
    return false;
  }

  /// شرح سجل مالي موجود.
  Future<String> explainRecord({
    required String recordKind,
    String recordId = '',
    Map<String, dynamic> summary = const {},
    String question = '',
    String? modelId,
  }) async {
    try {
      final res = await ApiClient().dio.post(
        '/ai/explain-record',
        data: {
          'record_kind': recordKind,
          'record_id': recordId,
          'record_summary': summary,
          'question': question,
          if (modelId != null && modelId.isNotEmpty) 'model_id': modelId,
        },
        options: _longTimeout(),
      );
      final data = _unwrap(res.data);
      final text = (data?['explanation_ar'] ?? '').toString();
      return text.isEmpty
          ? 'لم يتمكن المساعد من توليد شرح لهذا السجل.'
          : text;
    } catch (e) {
      _logFailure('AiService.explainRecord', e);
      return _failureMessageAr(
        e,
        'تعذّر توليد الشرح. يمكنك مراجعة تفاصيل السجل مباشرة.',
      );
    }
  }

  // =========================================================================
  // سياسة الاستخدام
  // =========================================================================

  /// سياسة المساعد ككائن مُنمَّط (`AiSettings`) — تُبنى من نفس المسار
  /// `/ai/settings` الذي تقرأه `settings()` أعلاه. الفرق نوع الإرجاع فقط:
  /// هنا `AiSettings` جاهز للشاشات التي تحتاج الحقول، وهناك خريطة خام.
  Future<AiSettings> settingsModel() async {
    try {
      final res = await ApiClient().dio.get('/ai/settings');
      final data = _unwrap(res.data);
      if (data == null) return const AiSettings();
      return AiSettings.fromJson(data);
    } catch (e) {
      // لا نملك قناة سبب في نوع الإرجاع (`AiSettings`)، لكن السجل يجب أن
      // يحمل التفاصيل كاملة كي يُشخّص الفشل بدل أن يضيع في صمت.
      _logFailure('AiService.settingsModel', e);
      return const AiSettings();
    }
  }

  /// حفظ السياسة من كائن مُنمَّط — يُرجع `true` عند النجاح فقط.
  Future<bool> saveSettingsModel(AiSettings settings) async {
    try {
      await ApiClient().dio.put('/ai/settings', data: settings.toJson());
      return true;
    } catch (e) {
      _logFailure('AiService.saveSettingsModel', e);
      return false;
    }
  }

  // =========================================================================
  // سجل المحادثات المحلي
  // =========================================================================

  /// يحمّل المحادثات المحفوظة على هذا الجهاز.
  Future<List<AiConversation>> loadConversations() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_historyKey);
      if (raw == null || raw.trim().isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => AiConversation.fromStorageJson(
                Map<String, dynamic>.from(e),
              ))
          .where((c) => c.id.isNotEmpty)
          .toList();
    } catch (e) {
      debugPrint('AiService.loadConversations failed: $e');
      return const [];
    }
  }

  /// يحفظ آخر 50 محادثة على القرص.
  Future<void> saveConversations(List<AiConversation> conversations) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final trimmed = conversations.take(50).toList();
      final encoded = jsonEncode(
        trimmed.map((c) => c.toStorageJson()).toList(),
      );
      await prefs.setString(_historyKey, encoded);
    } catch (e) {
      debugPrint('AiService.saveConversations failed: $e');
    }
  }

  Future<void> clearConversations() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_historyKey);
      await prefs.remove(_activeConversationKey);
    } catch (e) {
      debugPrint('AiService.clearConversations failed: $e');
    }
  }

  /// يتذكّر المحادثة المفتوحة كي تعود كما هي عند مغادرة الشاشة والعودة إليها.
  Future<void> saveActiveConversationId(String? conversationId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (conversationId == null || conversationId.isEmpty) {
        await prefs.remove(_activeConversationKey);
      } else {
        await prefs.setString(_activeConversationKey, conversationId);
      }
    } catch (e) {
      debugPrint('AiService.saveActiveConversationId failed: $e');
    }
  }

  /// يعيد معرّف المحادثة التي كانت مفتوحة آخر مرة، أو `null` إن لم توجد.
  Future<String?> loadActiveConversationId() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final id = prefs.getString(_activeConversationKey);
      if (id == null || id.trim().isEmpty) return null;
      return id;
    } catch (e) {
      debugPrint('AiService.loadActiveConversationId failed: $e');
      return null;
    }
  }

  // =========================================================================
  // مساعدات داخلية
  // =========================================================================

  /// يفتح الغلاف الموحّد `{success, message, data, errors}` ويعيد `data`.
  Map<String, dynamic>? _unwrap(dynamic body) {
    if (body is Map<String, dynamic>) {
      final data = body['data'];
      if (data is Map<String, dynamic>) return data;
      if (body.containsKey('connected') ||
          body.containsKey('items') ||
          body.containsKey('explanation_ar')) {
        return body;
      }
      return null;
    }
    return null;
  }

  /// يستخرج سبب الخطأ الدقيق الذي أرسله الخادم، أو `null` إن لم يُرسل شيئاً.
  ///
  /// نقرأه من `data.error_reason` ثم `error_reason` ثم `errors[0]`، ونقبله
  /// فقط إن كان رمزاً معروفاً. حصر القائمة مقصود: رمز مجهول قادم من خادم
  /// أحدث لا يجب أن يتسرّب إلى منطق الواجهة التي تبني عليه قراراتها.
  String? _errorReasonFrom(Object error) {
    if (error is! DioException) return null;
    final body = error.response?.data;
    if (body is! Map) return null;

    final data = body['data'];
    final candidates = <dynamic>[
      if (data is Map) data['error_reason'],
      body['error_reason'],
      if (body['errors'] is List && (body['errors'] as List).isNotEmpty)
        (body['errors'] as List).first,
    ];
    for (final value in candidates) {
      if (value is! String) continue;
      final reason = value.trim();
      if (_knownErrorReasons.contains(reason)) return reason;
    }
    return null;
  }

  /// رموز أسباب الخطأ التي تعرفها الواجهة (مطابقة لعقد الخادم).
  static const Set<String> _knownErrorReasons = {
    'not_found',
    'binary_failed',
    'binary_timeout',
    'server_start_failed',
    'server_unreachable',
    'unknown_provider',
    'unauthorized',
    'internal_error',
  };

  /// مهلة أطول: النموذج المحلي قد يحتاج عشرات الثواني.
  Options _longTimeout() => Options(
        receiveTimeout: const Duration(minutes: 5),
        sendTimeout: const Duration(minutes: 2),
      );

  /// مهلة الاتصال: الخادم قد يشغّل ``opencode serve`` كاملاً وينتظر جاهزيته
  /// (حتى 25 ثانية) قبل أن يجيب. المهلة الافتراضية 30 ثانية قريبة جداً من
  /// هذا السقف، فأي إقلاع بطيء كان ينتهي برسالة عامة مضلّلة. نمنح هامشاً
  /// واضحاً فوق مهلة الخادم كي تصل رسالته العربية الدقيقة دائماً.
  Options _connectTimeout() => Options(
        receiveTimeout: const Duration(minutes: 2),
        sendTimeout: const Duration(minutes: 2),
      );

  /// يسجّل سبب الفشل الحقيقي في الطرفية كي لا يضيع في رسالة عامة.
  void _logFailure(String where, Object error) {
    if (error is DioException) {
      final status = error.response?.statusCode;
      final body = error.response?.data;
      debugPrint(
        '$where failed: type=${error.type} status=${status ?? '-'} '
        'url=${error.requestOptions.uri} message=${error.message}',
      );
      debugPrint('$where response body: $body');
      return;
    }
    debugPrint('$where failed: ${error.runtimeType}: $error');
  }

  /// يبني رسالة عربية دقيقة من استجابة الخادم نفسها.
  ///
  /// الخادم يرسل `message` و`data.error_message_ar` و`detail`؛ نفضّل الأخصّ
  /// منها، فلا نخفي السبب الحقيقي خلف نصّ عام. لا نُظهر أي رمز تقني إنجليزي.
  ///
  /// تنبيه مهم: بعض ردود FastAPI الافتراضية تحمل نصّاً إنجليزياً خالصاً
  /// (مثل `"Not Found"` لمسار غير موجود). تمرير ذلك إلى الواجهة يخالف
  /// قاعدة «لا رموز تقنية إنجليزية»، ولذلك نرفض أي قيمة لا تحوي حرفاً
  /// عربياً ونسقط إلى رسالة مبنية على رمز الحالة.
  String _failureMessageAr(Object error, String fallback) {
    if (error is DioException) {
      final candidate = _arabicMessageFrom(error.response?.data);
      if (candidate != null) return candidate;

      // فشل شبكة صريح: نُسمّي الحالة بدقّة بدل النص العام.
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
          return '$fallback انتهت مهلة الانتظار قبل وصول رد المساعد.';
        case DioExceptionType.connectionError:
          return '$fallback تعذّر الاتصال بالمساعد. تأكّد من أن البرنامج يعمل ثم أعد المحاولة.';
        default:
          break;
      }

      // يستجيب الخادم لكن بخطأ: نشرح الحالة بلغة عربية بدل «Not Found».
      final status = error.response?.statusCode;
      if (status != null) {
        switch (status) {
          case 401:
          case 403:
            return '$fallback انتهت صلاحية الجلسة أو لا تملك الإذن. '
                'أعد تسجيل الدخول ثم حاول مجدداً.';
          case 404:
            return '$fallback لم يُعثر على خدمة المساعد على هذا النظام. '
                'تأكّد من أن النظام محدَّث وأن العنوان صحيح.';
          case 409:
            return '$fallback الخدمة مشغولة بطلب آخر. أعد المحاولة بعد لحظات.';
          case 422:
            return '$fallback البيانات المُرسلة غير مقبولة.';
          case 500:
          case 502:
          case 503:
          case 504:
            return '$fallback النظام لم يتمكّن من إتمام الطلب. '
                'راجع سجل النظام لمعرفة السبب.';
          default:
            break;
        }
      }
    }
    return fallback;
  }

  /// يستخرج أوّل رسالة عربية صالحة من جسم الردّ، أو `null`.
  ///
  /// نمرّ على المواضع المحتملة بالترتيب نفسه الذي يتوقّعه عقد الـAPI:
  /// `data.error_message_ar` ← `data.message_ar` ← `data.message` ←
  /// `message` ← `detail` ← `error_message_ar`.
  String? _arabicMessageFrom(dynamic body) {
    if (body is! Map) return null;

    final ordered = <String?>[];
    final data = body['data'];
    if (data is Map) {
      for (final key in const ['error_message_ar', 'message_ar', 'message']) {
        final value = data[key];
        if (value is String) ordered.add(value);
      }
    }
    for (final key in const ['message', 'detail', 'error_message_ar']) {
      final value = body[key];
      if (value is String) ordered.add(value);
    }

    for (final value in ordered) {
      final text = (value ?? '').trim();
      if (text.isNotEmpty && _containsArabic(text)) return text;
    }
    return null;
  }

  /// هل يحوي النصّ حرفاً عربياً؟ (نطاق Unicode العربي الأساسي والملحقات)
  bool _containsArabic(String text) {
    for (final rune in text.runes) {
      if ((rune >= 0x0600 && rune <= 0x06FF) || // عربي أساسي
          (rune >= 0x0750 && rune <= 0x077F) || // عربي ملحق
          (rune >= 0x08A0 && rune <= 0x08FF) || // عربي ممتد-A
          (rune >= 0xFB50 && rune <= 0xFDFF) || // أشكال عرض-A
          (rune >= 0xFE70 && rune <= 0xFEFF)) {
        // أشكال عرض-B
        return true;
      }
    }
    return false;
  }
}
