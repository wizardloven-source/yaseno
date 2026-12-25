import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ya_seen_erp_flutter/presentation/screens/auth/first_run_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/auth/setup_processing_screen.dart';
import 'package:ya_seen_erp_flutter/services/api_client.dart';

/// محوّل HTTP وهمي: يردّ بحالة وترويسات محدّدة بلا أي شبكة حقيقية.
class _StubAdapter implements HttpClientAdapter {
  _StubAdapter({this.status = 200, this.body, this.headers = const {}});

  final int status;
  final Object? body;
  final Map<String, List<String>> headers;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final String text = body == null ? '{}' : jsonEncode(body);
    return ResponseBody.fromString(
      text,
      status,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
        ...headers,
      },
    );
  }
}

/// محوّل يرمي فشلاً على مستوى الاتصال (كأن الخادم غير مشغّل).
class _OfflineAdapter implements HttpClientAdapter {
  _OfflineAdapter(this._type);

  final DioExceptionType _type;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    throw DioException(
      requestOptions: options,
      type: _type,
      error: 'simulated failure',
    );
  }
}

const FirstRunPayload _payload = FirstRunPayload(
  companyName: 'شركة الاختبار',
  beneficiaryLabel: 'عميل',
  baseCurrency: 'USD',
  address: 'دمشق',
  city: 'دمشق',
  phone: '0000000',
  adminUsername: 'admin_test',
  adminFullName: 'مدير الاختبار',
  adminPassword: 'StrongPass1234',
);

/// شاشة التجهيز داخل مسار حقيقي، ومعه مسارا الدخول والبداية لرصد التنقّل.
Future<void> _pump(WidgetTester tester) async {
  final GoRouter router = GoRouter(
    initialLocation: '/setup',
    routes: <RouteBase>[
      GoRoute(
        path: '/setup',
        builder: (BuildContext context, GoRouterState state) =>
            const SetupProcessingScreen(payload: _payload),
      ),
      GoRoute(
        path: '/login',
        builder: (BuildContext context, GoRouterState state) =>
            const Scaffold(body: Text('شاشة الدخول')),
      ),
      GoRoute(
        path: '/first-run',
        builder: (BuildContext context, GoRouterState state) =>
            const Scaffold(body: Text('معالج البداية')),
      ),
    ],
  );

  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  await tester.pump();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('تصنيف فشل التجهيز — لكل حالة إجراء مختلف', () {
    testWidgets('رفض not_ready يُعرض كعطل تهيئة لا كمرور عابر',
        (WidgetTester tester) async {
      final ApiClient client = ApiClient();
      client.dio.httpClientAdapter = _StubAdapter(
        status: 409,
        body: <String, dynamic>{'success': false},
        headers: const <String, List<String>>{
          'X-Setup-Reason': <String>['not_ready'],
        },
      );

      await _pump(tester);
      await tester.pumpAndSettle(const Duration(seconds: 1));

      // العنوان لم يبقَ «جارٍ تجهيز نظامك»: هذا هو العطل الأصلي نفسه.
      expect(find.text('جارٍ تجهيز نظامك'), findsNothing);
      expect(find.text('لم يكتمل تجهيز النظام'), findsOneWidget);

      // الإجراء المتاح إعادة فحص + تسجيل دخول، لا «إعادة التجهيز» العابثة.
      expect(find.text('إعادة فحص التجهيز'), findsOneWidget);
      expect(find.text('تسجيل الدخول بحساب موجود'), findsOneWidget);
      expect(find.text('إعادة التجهيز'), findsNothing);
      expect(find.text('تعديل البيانات'), findsNothing);

      // النص يشرح أن السبب أدوار/صلاحيات ناقصة على الخادم.
      expect(
        find.textContaining('لم تُنشأ الأدوار'),
        findsOneWidget,
      );
    });

    testWidgets('تعذّر الاتصال يُعرض كعطل وصول مع خيار تعديل البيانات',
        (WidgetTester tester) async {
      ApiClient().dio.httpClientAdapter =
          _OfflineAdapter(DioExceptionType.connectionError);

      await _pump(tester);
      await tester.pumpAndSettle(const Duration(seconds: 1));

      expect(find.text('لم يكتمل تجهيز النظام'), findsOneWidget);
      expect(find.textContaining('تعذّر الوصول إلى خدمة النظام'), findsOneWidget);
      // في تعذّر الوصول تصحيح المدخلات ممكن، فخيار التعديل يبقى مفيداً.
      expect(find.text('إعادة فحص الاتصال'), findsOneWidget);
      expect(find.text('تعديل البيانات'), findsOneWidget);
    });

    testWidgets('انتهاء المهلة يُصنّف كتعذّر وصول لا كخطأ إدخال',
        (WidgetTester tester) async {
      ApiClient().dio.httpClientAdapter =
          _OfflineAdapter(DioExceptionType.receiveTimeout);

      await _pump(tester);
      await tester.pumpAndSettle(const Duration(seconds: 1));

      expect(find.textContaining('تعذّر الوصول إلى خدمة النظام'), findsOneWidget);
      expect(find.text('إعادة فحص الاتصال'), findsOneWidget);
    });

    testWidgets('نظام معدّ سابقاً يُوجَّه تلقائياً إلى الدخول بلا أزرار تجهيز',
        (WidgetTester tester) async {
      ApiClient().dio.httpClientAdapter = _StubAdapter(
        status: 409,
        body: <String, dynamic>{'success': false},
        headers: const <String, List<String>>{
          'X-Setup-Reason': <String>['setup_locked'],
        },
      );

      await _pump(tester);
      // الرفض النهائي ينتظر ٩٠٠ مللي ثم ينقل إلى الدخول.
      await tester.pumpAndSettle(const Duration(seconds: 3));

      expect(find.text('شاشة الدخول'), findsOneWidget);
      expect(find.text('إعادة التجهيز'), findsNothing);
    });

    testWidgets('وجود مستخدمين سابقين يُوجَّه إلى الدخول أيضاً',
        (WidgetTester tester) async {
      ApiClient().dio.httpClientAdapter = _StubAdapter(
        status: 409,
        body: <String, dynamic>{'success': false},
        headers: const <String, List<String>>{
          'X-Setup-Reason': <String>['has_users'],
        },
      );

      await _pump(tester);
      await tester.pumpAndSettle(const Duration(seconds: 3));

      expect(find.text('شاشة الدخول'), findsOneWidget);
    });

    testWidgets('النجاح يعرض الحالة المكتملة ولا يترك نبض تقدّم عالقاً',
        (WidgetTester tester) async {
      ApiClient().dio.httpClientAdapter = _StubAdapter(
        status: 200,
        body: <String, dynamic>{
          'success': true,
          'data': <String, dynamic>{'user_id': 'u-1', 'username': 'admin_test'},
        },
      );

      await _pump(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // إمّا اكتمل العرض أو انتقل للدخول؛ المرفوض أن يبقى «جارٍ التجهيز».
      final bool stillProcessing = find.text('جارٍ تجهيز نظامك').evaluate().isNotEmpty;
      final bool completed = find.text('نظامك جاهز').evaluate().isNotEmpty;
      expect(stillProcessing && !completed, isFalse);
    });
  });

  group('حالة not_ready — النصّ يوجّه الدعم لا يعيد المحاولة بلا نهاية', () {
    testWidgets('يوضّح أن تكرار المحاولة لا يفيد ويذكر السبب الفعلي',
        (WidgetTester tester) async {
      ApiClient().dio.httpClientAdapter = _StubAdapter(
        status: 409,
        body: <String, dynamic>{'success': false},
        headers: const <String, List<String>>{
          'X-Setup-Reason': <String>['not_ready'],
        },
      );

      await _pump(tester);
      await tester.pumpAndSettle(const Duration(seconds: 1));

      // النص القديم كان «أعد المحاولة بعد لحظات» — وعد لا يتحقّق أبداً.
      expect(find.textContaining('أعد المحاولة بعد لحظات'), findsNothing);
      expect(find.textContaining('عطل تهيئة'), findsOneWidget);
    });
  });
}
