// اختبار حيّ: يضغط «اتصال» فعلياً في طبقة الخدمة كما تضغطها الواجهة.
//
// لا يمكن لـ`dart run` المصادقة لأن الرمز يُحفظ في FlutterSecureStorage،
// لذلك نُشغّل هذا كـ`flutter test` ونزرع الرموز في المخزن الوهمي.
//
// نطلب من الخادم الحقيقي على 127.0.0.1:8000 ونؤكّد أن ما يعود هو «متصل»
// مع نماذج مجانية — أي أن زر الاتصال يعمل من طرف إلى طرف.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ya_seen_erp_flutter/services/ai_service.dart';
import 'package:ya_seen_erp_flutter/services/api_client.dart';

const String kBase = 'http://127.0.0.1:8000/api';

// نستخدم `HttpClient` من `dart:io` بدل `package:http`: الأخيرة تبعية عابرة
// غير معلنة في pubspec، فالمحلّل يحذّر من استيرادها. و`HttpClient` يعطي نفس
// التحقّق بلا اعتماد إضافي.
Future<Map<String, dynamic>> login() async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse('$kBase/auth/login'));
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({'username': 'admin', 'password': 'Admin@123456'}));
    final res = await req.close();
    final body = await res.transform(utf8.decoder).join();
    expect(res.statusCode, 200, reason: 'تعذّر تسجيل الدخول: $body');
    return Map<String, dynamic>.from(jsonDecode(body) as Map);
  } finally {
    client.close(force: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // `flutter test` يزرع HttpOverrides يُرجع 400 لكل طلب. نُلغيها كي يصل
  // الاختبار إلى الخادم الحقيقي — وهذا مقصود ولا يمسّ أي اختبار آخر لأن
  // كل ملف اختبار يعمل في عملية معزولة.
  setUpAll(() {
    HttpOverrides.global = null;

    // `flutter_secure_storage` لا تنفيذ أصلي لها داخل `flutter test`، فترمي
    // MissingPluginException عند أوّل قراءة. نُسجّل قناة وهمية تحفظ في
    // الذاكرة، فيبقى مسار ApiClient الحقيقي (كتابة الرمز ثم قراءته) مُختبَراً.
    final store = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        final args = (call.arguments as Map?) ?? const {};
        switch (call.method) {
          case 'read':
            return store[args['key'] as String? ?? ''];
          case 'write':
            store[args['key'] as String? ?? ''] =
                (args['value'] as String?) ?? '';
            return null;
          case 'readAll':
            return Map<String, String>.from(store);
          case 'delete':
            store.remove(args['key'] as String? ?? '');
            return null;
          case 'deleteAll':
            store.clear();
            return null;
          case 'containsKey':
            return store.containsKey(args['key'] as String? ?? '');
          default:
            return null;
        }
      },
    );
  });

  test('زر «اتصال» يصل بالمساعد الذكي فعلياً ويعرض النماذج المجانية', () async {
    // 1) سجّل الدخول واحفظ الرمز في المخزن الذي يقرأه ApiClient.
    final auth = await login();
    final token = (auth['access_token'] ?? '').toString();
    expect(token, isNotEmpty, reason: 'لم يُرجع الخادم رمزاً: $auth');

    SharedPreferences.setMockInitialValues({});
    final api = ApiClient();
    await api.init();
    // داخل `flutter test` تُبلّغ `defaultTargetPlatform` عن android، فيختار
    // ApiClient عنوان المحاكي 10.0.2.2. نُثبّت العنوان المحلي الحقيقي هنا
    // كي يخاطب الاختبار الخادم على الجهاز نفسه — لا تغيير في كود المنتج.
    api.dio.options.baseUrl = kBase;
    // ApiClient يقرأ الرمز من FlutterSecureStorage؛ نزرعه عبر واجهته
    // العامة الوحيدة المتاحة (تسجيل الدخول) كي يكون المسار حقيقياً.
    try {
      await api.login('admin', 'Admin@123456');
    } catch (e) {
      // ignore: avoid_print
      print('LOGIN_FAIL | type=${e.runtimeType} | $e');
      rethrow;
    }

    // 2) اضغط «اتصال» — نفس الدالّة التي يناديها الزر.
    final status = await AiService.instance.connect();

    // 3) المؤكّدات الظاهرة للمستخدم.
    expect(
      status.connected,
      isTrue,
      reason: 'فشل الاتصال. السبب من الخادم: ${status.errorMessageAr}',
    );
    expect(status.errorMessageAr.trim(), isEmpty,
        reason: 'يجب ألا تظهر رسالة خطأ عند نجاح الاتصال');
    expect(status.availableModels, greaterThan(0));
    expect(status.freeModels, greaterThan(0),
        reason: 'المستخدم يجب أن يرى نماذج مجانية');
    expect(status.transport, isNotEmpty);

    // 4) النماذج المجانية تُجلب فعلاً من الخادم.
    final models = await AiService.instance.models(includePaid: false);
    expect(models, isNotEmpty, reason: 'لا نماذج مجانية في القائمة');

    // 5) لا رسالة خطأ تُعرض للمستخدم عند النجاح.
    expect(status.errorReason.trim().isEmpty, isTrue,
        reason: 'بقي سبب خطأ عالقاً: ${status.errorReason}');

    // 6) القاعدة الحاكمة: لا رمز تقني إنجليزي في أي نصّ عربي.
    final arabicFields = <String>[
      status.errorMessageAr,
      if (status.errorReason.isNotEmpty) status.errorReason,
    ];
    for (final field in arabicFields) {
      expect(
        RegExp(r'[A-Za-z]{3,}').hasMatch(field),
        isFalse,
        reason: 'ظهر رمز إنجليزي في واجهة عربية: $field',
      );
    }

    // ignore: avoid_print
    print('CONNECT_OK | connected=${status.connected} | '
        'models=${status.availableModels} | free=${status.freeModels} | '
        'transport=${status.transport} | version=${status.version} | '
        'endpoint=${status.endpoint}');
  }, timeout: const Timeout(Duration(minutes: 4)));
}
