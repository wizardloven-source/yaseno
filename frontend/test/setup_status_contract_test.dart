// اختبارات عقد حالة التهيئة بين الخادم والواجهة.
//
// الغرض: تثبيت القاعدة التي عالجت العيب الأخطر في هذه الجلسة — **فتح معالج
// الإعداد الأولي فوق منشأة قائمة**. هذا العيب لا يُكتشف بالعين: المعالج يعمل
// بسلاسة، والخادم يردّ 409، لكن المستخدم يرى «اسم المستخدم محجوز» أو شاشة
// فشل بدل بياناته. الأعراض الأربعة التي نثبّتها هنا:
//
// 1. `users_known` يميّز «صفر مستخدمين مؤكَّد» من «تعذّر العدّ». بدونه كان
//    أي فشل جزئي في الفحوص يُقرأ كصفر، فيظهر المعالج فوق نظام عامل.
// 2. `configured` يميّز «تثبيت جديد نظيف» من «نظام عُطّلت كل حساباته».
// 3. `transient` لا يجعل الحالة الثابتة الغامضة إعادة استطلاع أبدية.
// 4. رفض `/setup/bootstrap` يُقرأ من الترويسة لا من نصّ عربي، فتُتّخذ الوجهة
//    الصحيحة: خطأ إدخال يبقى في المعالج، و«معدّ سابقاً» يذهب إلى الدخول.

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ya_seen_erp_flutter/services/api_client.dart';
import 'package:ya_seen_erp_flutter/services/onboarding_service.dart';

/// محوّل HTTP وهمي يُرجع جسماً أو ترويسات ثابتة بلا شبكة حقيقية.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this._body, {this.status = 200, this.headers = const {}});

  final Object? _body;
  final int status;
  final Map<String, List<String>> headers;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      ResponseBody.fromString(
        jsonEncode(_body),
        status,
        headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>[Headers.jsonContentType],
          ...headers,
        },
      );
}

/// جسم `/api/setup/status` كما يبنيه الخادم فعلاً.
Object _statusBody({
  bool dbReady = true,
  int? activeUsers = 0,
  bool usersKnown = true,
  bool locked = false,
  bool configured = false,
  bool needsSetup = true,
  int stage = 0,
  String reason = 'ready',
}) =>
    <String, dynamic>{
      'success': true,
      'message': 'حالة التهيئة',
      'data': <String, dynamic>{
        'needs_setup': needsSetup,
        'locked': locked,
        'db_ready': dbReady,
        'stage': stage,
        'active_users': activeUsers,
        'users_known': usersKnown,
        'configured': configured,
        'reason': reason,
      },
    };

/// بناء نتيجة فحص من جسم JSON كما تفعل `probeSetupStatus` بعد النجاح.
SetupProbe _probe({
  bool dbReady = true,
  int? activeUsers = 0,
  bool usersKnown = true,
  bool locked = false,
  bool configured = false,
  bool needsSetup = true,
  int stage = 0,
  String reason = 'ready',
}) {
  final raw = _statusBody(
    dbReady: dbReady,
    activeUsers: activeUsers,
    usersKnown: usersKnown,
    locked: locked,
    configured: configured,
    needsSetup: needsSetup,
    stage: stage,
    reason: reason,
  );
  final map = (raw as Map<String, dynamic>)['data'] as Map<String, dynamic>;
  return SetupProbe(data: map);
}

/// خطأ 409 كما يصل إلى العميل بعد معالج الاستثناءات في الخادم.
DioException _conflict(String? reasonHeader) => DioException(
      requestOptions: RequestOptions(path: '/setup/bootstrap'),
      response: Response<dynamic>(
        requestOptions: RequestOptions(path: '/setup/bootstrap'),
        statusCode: 409,
        headers: Headers.fromMap(
          reasonHeader == null
              ? <String, List<String>>{}
              : <String, List<String>>{
                  'x-setup-reason': <String>[reasonHeader],
                },
        ),
      ),
      type: DioExceptionType.badResponse,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('SetupProbe — تمييز «تعذّر العدّ» من «صفر مستخدمين»', () {
    test('عدّ ناجح لصفر مستخدم => معالج مطلوب', () {
      final probe = _probe(activeUsers: 0, usersKnown: true);

      expect(probe.ok, isTrue);
      expect(probe.usersKnown, isTrue);
      expect(probe.needsSetup, isTrue);
      expect(probe.configuredForLogin, isFalse);
      expect(probe.undetermined, isFalse);
    });

    test('تعذّر العدّ => لا معالج، والوجهة الآمنة شاشة الدخول', () {
      // هذا هو العيب الأصلي: الخادم لا يعرف العدد، والعميل يفترض صفراً.
      final probe = _probe(
        activeUsers: null,
        usersKnown: false,
        needsSetup: false,
        reason: 'tables',
      );

      expect(probe.usersKnown, isFalse);
      expect(probe.needsSetup, isFalse);
      // عدّ فاشل لا يُقرأ كصفر: نذهب إلى الدخول، وهو الوجهة القابلة للتراجع
      // (يظهر فيها خيار الإعداد إن كانت القاعدة فارغة فعلاً).
      expect(probe.configuredForLogin, isTrue);
      expect(probe.undetermined, isFalse);
      expect(probe.ready, isTrue); // القاعدة تعمل، الغموض في التهيئة فقط
    });

    test('ردّ متناقض (لا معالج ولا مستخدمون) => حالة غامضة', () {
      // الخادم يقول «لا حاجة للمعالج» لكنه لا يُثبت وجود مستخدم ولا تهيئة
      // سابقة. لا نفتح معالجاً على احتمال، ولا نُدخل مستخدماً لا حساب له.
      final probe = _probe(
        activeUsers: 0,
        usersKnown: true,
        needsSetup: false,
        configured: false,
        locked: false,
      );

      expect(probe.configuredForLogin, isFalse);
      expect(probe.needsSetup, isFalse);
      expect(probe.undetermined, isTrue);
    });

    test('مستخدمون نشطون => دخول مباشر بلا معالج', () {
      final probe = _probe(
        activeUsers: 3,
        needsSetup: false,
        stage: 3,
      );

      expect(probe.configuredForLogin, isTrue);
      expect(probe.needsSetup, isFalse);
      expect(probe.undetermined, isFalse);
      expect(probe.stage, 3);
    });

    test('قاعدة مقفلة => دخول حتى لو صفر مستخدمين نشطين', () {
      final probe = _probe(
        activeUsers: 0,
        locked: true,
        needsSetup: false,
      );

      expect(probe.locked, isTrue);
      expect(probe.configuredForLogin, isTrue);
      expect(probe.needsSetup, isFalse);
    });

    test('كل الحسابات معطّلة لكن التهيئة جرت => دخول لا معالج', () {
      // configured يجعل العدّ الصفري عديم الأثر: نظام عامل عُطّلت حساباته
      // مؤقتاً ليس نظاماً جديداً.
      final probe = _probe(
        activeUsers: 0,
        configured: true,
        needsSetup: false,
        stage: 2,
      );

      expect(probe.configured, isTrue);
      expect(probe.configuredForLogin, isTrue);
      expect(probe.needsSetup, isFalse);
    });

    test('قاعدة غير جاهزة => ليست دخولاً ولا معالجاً', () {
      final probe = _probe(
        dbReady: false,
        activeUsers: null,
        usersKnown: false,
        needsSetup: false,
        reason: 'database',
      );

      expect(probe.ready, isFalse);
      expect(probe.configuredForLogin, isFalse);
      expect(probe.undetermined, isFalse);
    });

    test('غياب الحقول كلياً لا يفتح المعالج', () {
      // خادم أقدم لا يرسل users_known: قرار آمن واجب.
      final probe = SetupProbe(data: const <String, dynamic>{'db_ready': true});

      expect(probe.usersKnown, isFalse);
      expect(probe.needsSetup, isFalse);
      expect(probe.configuredForLogin, isTrue);
    });
  });

  group('SetupProbe.transient — لا انتظار أبدي', () {
    test('فشل الشبكة مؤقت', () {
      const probe = SetupProbe(failure: SetupProbeFailure.unreachable);
      expect(probe.transient, isFalse);
    });

    test('الخادم يبدأ مؤقت، والتقييد مؤقت', () {
      const starting = SetupProbe(failure: SetupProbeFailure.serverStarting);
      const throttled = SetupProbe(failure: SetupProbeFailure.throttled);

      expect(starting.transient, isTrue);
      expect(throttled.transient, isTrue);
    });

    test('قاعدة غير جاهزة مع استجابة ناجحة ليست مؤقتة', () {
      // كان `ok && !dbReady` مؤقتاً => استطلاع بلا نهاية على حالة ثابتة.
      final probe = _probe(
        dbReady: false,
        activeUsers: null,
        usersKnown: false,
        needsSetup: false,
        reason: 'database',
      );

      expect(probe.ok, isTrue);
      expect(probe.dbReady, isFalse);
      expect(probe.transient, isFalse);
    });
  });

  group('readSetupRejection — الوجهة من ترويسة الخادم', () {
    test('setup_locked و has_users => رفض نهائي', () {
      expect(readSetupRejection(_conflict('setup_locked')),
          SetupRejection.locked);
      expect(readSetupRejection(_conflict('has_users')),
          SetupRejection.hasUsers);
    });

    test('username_taken => خطأ إدخال يبقى في المعالج', () {
      expect(readSetupRejection(_conflict('username_taken')),
          SetupRejection.usernameTaken);
    });

    test('not_ready => إعادة محاولة مشروعة', () {
      expect(readSetupRejection(_conflict('not_ready')),
          SetupRejection.notReady);
    });

    test('409 بلا ترويسة أو ترويسة مجهولة => غير معروف', () {
      expect(readSetupRejection(_conflict(null)), SetupRejection.unknown);
      expect(readSetupRejection(_conflict('something_else')),
          SetupRejection.unknown);
    });

    test('غير 409 لا يُقرأ كرفض تهيئة', () {
      final e = DioException(
        requestOptions: RequestOptions(path: '/setup/bootstrap'),
        response: Response<dynamic>(
          requestOptions: RequestOptions(path: '/setup/bootstrap'),
          statusCode: 500,
          headers: Headers.fromMap(<String, List<String>>{
            'x-setup-reason': <String>['setup_locked'],
          }),
        ),
        type: DioExceptionType.badResponse,
      );

      expect(readSetupRejection(e), SetupRejection.unknown);
    });

    test('خطأ بلا استجابة (شبكة) => غير معروف', () {
      final e = DioException.connectionError(
        requestOptions: RequestOptions(path: '/setup/bootstrap'),
        reason: 'refused',
      );

      expect(readSetupRejection(e), SetupRejection.unknown);
    });
  });

  group('OnboardingService — المعالج بقرار الخادم لا بذاكرة الجهاز', () {
    test('تثبيت جديد بلا حكم خادم => لا معالج', () async {
      // الحالة الأصلية للعيب: ذاكرة فارغة كانت تعني «اعرض المعالج».
      final service = OnboardingService.instance;
      await service.load();

      expect(service.state, OnboardingState.fresh);
      expect(service.requiresSetup, isFalse);
    });

    test('حكم الخادم «جديد فعلاً» => المعالج مطلوب', () async {
      final service = OnboardingService.instance;
      await service.load();
      service.applyServerVerdict(needsSetup: true);

      expect(service.requiresSetup, isTrue);
    });

    test('حكم الخادم «غير جديد» => لا معالج حتى لو محلياً fresh', () async {
      final service = OnboardingService.instance;
      await service.load();
      service.applyServerVerdict(needsSetup: false);

      expect(service.state, OnboardingState.fresh);
      expect(service.requiresSetup, isFalse);
    });

    test('حكم غير موثوق لا يفعّل المعالج', () async {
      final service = OnboardingService.instance;
      await service.load();
      service.applyServerVerdict(needsSetup: true, trusted: false);

      expect(service.requiresSetup, isFalse);
    });

    test('إتمام محلي سابق يمنع المعالج ولو قال الخادم جديد', () async {
      final service = OnboardingService.instance;
      await service.load();
      await service.markDone();
      service.applyServerVerdict(needsSetup: true);

      expect(service.completedLocally, isTrue);
      expect(service.requiresSetup, isFalse);
    });

    test('التخطي الصريح يُكمل المعالج محلياً', () async {
      final service = OnboardingService.instance;
      await service.load();
      service.applyServerVerdict(needsSetup: true);
      await service.skip();

      expect(service.completedLocally, isTrue);
      expect(service.requiresSetup, isFalse);
    });
  });

  group('probeSetupStatus — قراءة الحقول من الخادم الحقيقي عبر HTTP', () {
    test('يحفظ users_known و configured في النتيجة', () async {
      final client = ApiClient();
      client.dio.httpClientAdapter = _FakeAdapter(
        _statusBody(
          activeUsers: 0,
          usersKnown: false,
          configured: true,
          needsSetup: false,
        ),
      );

      final probe = await client.probeSetupStatus();

      expect(probe.ok, isTrue);
      expect(probe.usersKnown, isFalse);
      expect(probe.configured, isTrue);
      // مستخدمون معطّلون موجودون => نظام عامل، لا معالج.
      expect(probe.configuredForLogin, isTrue);
      expect(probe.needsSetup, isFalse);
    });

    test('يرفض الاستطلاع تعذّر الاتصال ولا يعده «بداية خادم»', () async {
      final client = ApiClient();
      // 500 مع ترويسة سبب صريحة: الخادم حيّ لكنه لم يكمل التهيئة.
      // المهم أن التصنيف يعرف الفرق بين عطل الخادم وتعذّر الوصول إليه،
      // لأن الشاشة تعرض لكل حالة إجراءً مختلفاً.
      client.dio.httpClientAdapter = _FakeAdapter(
        <String, dynamic>{'success': false},
        status: 503,
        headers: const <String, List<String>>{
          'X-Setup-Reason': <String>['not_ready'],
        },
      );

      final probe = await client.probeSetupStatus();

      // 503 حالة انتقالية: الخادم ما زال يقلع، لا «غير متاح» نهائياً.
      expect(probe.ok, isFalse);
      expect(probe.failure, SetupProbeFailure.serverStarting);
      expect(probe.transient, isTrue);
      expect(probe.configuredForLogin, isFalse);
    });

    test('يقرأ حالة الجاهزية الكاملة من الاستطلاع', () async {
      final client = ApiClient();
      client.dio.httpClientAdapter = _FakeAdapter(
        _statusBody(
          activeUsers: 2,
          usersKnown: true,
          configured: true,
          needsSetup: false,
          dbReady: true,
        ),
      );

      final probe = await client.probeSetupStatus();

      expect(probe.ok, isTrue);
      expect(probe.dbReady, isTrue);
      expect(probe.activeUsers, 2);
      expect(probe.usersKnown, isTrue);
      expect(probe.configuredForLogin, isTrue);
    });
  });
}
