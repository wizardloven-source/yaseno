import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ya_seen_erp_flutter/data/models/ai/ai_models.dart';
import 'package:ya_seen_erp_flutter/services/ai_service.dart';
import 'package:ya_seen_erp_flutter/services/api_client.dart';

const String kBase = 'http://127.0.0.1:8000/api';
final RegExp kArabic = RegExp(r'[\u0600-\u06FF]');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    HttpOverrides.global = null;
    final store = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        final args = (call.arguments as Map?) ?? const {};
        final key = args['key'] as String? ?? '';
        switch (call.method) {
          case 'read':
            return store[key];
          case 'write':
            store[key] = (args['value'] as String?) ?? '';
            return null;
          case 'readAll':
            return Map<String, String>.from(store);
          case 'delete':
            store.remove(key);
            return null;
          case 'deleteAll':
            store.clear();
            return null;
          case 'containsKey':
            return store.containsKey(key);
          default:
            return null;
        }
      },
    );
  });

  Future<ApiClient> auth() async {
    SharedPreferences.setMockInitialValues({});
    final api = ApiClient();
    await api.init();
    api.dio.options.baseUrl = kBase;
    await api.login('admin', 'Admin@123456');
    return api;
  }

  Future<AiStatus> connectWith(String? manualPath) async {
    await auth();
    return AiService.instance.connect(manualPath: manualPath);
  }

  // أسماء ملفات Windows لاتينية بطبيعتها (`opencode.cmd`)، وذكر المسار في
  // رسالة عربية سلوك صحيح ومفيد. الممنوع هو تسريب *رمز تقني* إنجليزي من
  // الخادم مثل `Not Found` أو `binary_failed` كنصّ للواجهة. لذلك نفحص
  // الرموز الممنوعة صراحةً ونشترط وجود عربية، بدل حظر كل حرف لاتيني.
  final RegExp kLeakedToken = RegExp(
    r'Not Found|Internal Server Error|Bad Request|Unauthorized|'
    r'Forbidden|Service Unavailable|binary_failed|binary_timeout|'
    r'server_start_failed|server_unreachable|not_found|unknown_provider|'
    r'network_error|internal_error|Exception|Null check|_TypeError',
  );

  void assertArabicOnly(String text, String label) {
    expect(kArabic.hasMatch(text), isTrue,
        reason: '$label ليس عربياً: «$text»');
    final leaked = kLeakedToken.firstMatch(text);
    expect(leaked, isNull,
        reason: '$label سرّب رمزاً تقنياً إنجليزياً «${leaked?.group(0)}» في: «$text»');
  }

  test('مسار موجود لكنه ليس تنفيذياً — سبب عربي دقيق بلا Not Found', () async {
    // ملف نصّي حقيقي موجود على القرص بامتداد .exe — أسوأ حالة: الخادم
    // يرى الملف موجوداً لكنه ليس PE صالحاً. يجب أن يفشل سريعاً بعربية.
    final fake = File('${Directory.systemTemp.path}\\_fake_not_pe.exe');
    await fake.writeAsString('MZ? no — this is plain text, not a binary');
    addTearDown(() async {
      if (await fake.exists()) await fake.delete();
    });

    final status = await connectWith(fake.path);
    // ignore: avoid_print
    print('NOT_PE | connected=${status.connected} | reason=${status.errorReason} '
        '| msg=${status.errorMessageAr}');

    expect(status.connected, isFalse);
    expect(status.errorMessageAr.trim(), isNotEmpty);
    expect(status.errorMessageAr, isNot(contains('Not Found')));
    assertArabicOnly(status.errorMessageAr, 'رسالة فشل الملف غير التنفيذي');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('مسار غير موجود إطلاقاً — سبب عربي دقيق', () async {
    final missing =
        '${Directory.systemTemp.path}\\_does_not_exist_${DateTime.now().microsecondsSinceEpoch}.cmd';

    final status = await connectWith(missing);
    // ignore: avoid_print
    print('MISSING | connected=${status.connected} | '
        'reason=${status.errorReason} | msg=${status.errorMessageAr}');

    expect(status.connected, isFalse);
    expect(status.errorMessageAr.trim(), isNotEmpty);
    assertArabicOnly(status.errorMessageAr, 'رسالة الملف المفقود');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
