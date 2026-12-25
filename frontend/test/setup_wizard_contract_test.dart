// اختبار عقد معالج التهيئة المتدرّج (SetupWizardScreen)
//
// الغرض: إثبات القرارات التي لا تظهر في تحليل ساكن ولا في اختبار خادم:
//   ١) سياسة الرؤية تُحفظ كما اختارها المستخدم (لا انعكاس ولا إسقاط).
//   ٢) القالب المجاني **يُطبَّق** فعل.اً (يصبح المحدَّد هو القالب).
//   ٣) القالب المقفل **لا يُطبَّق** أبداً، ويظهر حوار ترقية بنصّ موحّد.
//   ٤) المعاينة تتبع `PreviewMode` المعلن في القالب (علامة مائية أم هيكل).
//   ٥) «تخطي الآن» يُنهي المعالج بـ`enabled: false` صريح.
//
// نستخدم بوابة وهمية تُنفّذ `SetupWizardGateway` بدل الشبكة — الشاشة مصمّمة
// لذلك صراحةً (`SetupWizardScreen(gateway: ...)`).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ya_seen_erp_flutter/presentation/screens/auth/setup_wizard_screen.dart';
import 'package:ya_seen_erp_flutter/services/templates/template_entitlement_service.dart';
import 'package:ya_seen_erp_flutter/services/templates/template_registry.dart';

/// حالة الخادم الوهمية + كل ما استُدعي فعلياً.
class _FakeGateway implements SetupWizardGateway {
  _FakeGateway({Map<String, dynamic>? state})
      : _state = state ?? _defaultState();

  final Map<String, dynamic> _state;

  final List<Map<String, bool>> visibilityCalls = <Map<String, bool>>[];
  final List<Map<String, dynamic>> aiCalls = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> completeCalls = <Map<String, dynamic>>[];
  int loadCalls = 0;

  static Map<String, dynamic> _defaultState() => <String, dynamic>{
        'wizard_completed': false,
        'current_step': 'visibility',
        'visibility_policy': <String, bool>{
          'visibility_costs_margins': false,
          'visibility_financial_reports': false,
          'visibility_warehouses_projects': false,
          'visibility_system_settings': false,
          'visibility_ai_tools': false,
        },
        'ai_provider_config': <String, dynamic>{
          'provider_id': 'opencode',
          'base_url': 'http://127.0.0.1:4096',
          'model': '',
          'timeout': 60,
          'enabled': false,
        },
        'providers': <Map<String, dynamic>>[
          <String, dynamic>{
            'provider_id': 'opencode',
            'display_name': 'OpenCode (محلي)',
            'kind': 'local_binary',
            'base_url': 'http://127.0.0.1:4096',
            'model': '',
            'timeout': 60,
            'needs_key': false,
            'description_ar': 'يعمل على جهازك بلا مفتاح.',
            'has_key': false,
            'key_masked': '',
          },
          <String, dynamic>{
            'provider_id': 'deepseek_harness',
            'display_name': 'DeepSeek Harness',
            'kind': 'remote_http',
            'base_url': 'https://api.deepseek.com',
            'model': 'deepseek-chat',
            'timeout': 60,
            'needs_key': true,
            'description_ar': 'يحتاج مفتاح وصول.',
            'has_key': false,
            'key_masked': '',
          },
        ],
        'layouts': <String, dynamic>{
          'invoice_layout_id': 'A4',
          'report_layout_id': 'A4',
          'allowed': <String>['A4', '80mm'],
        },
        'steps': <String>['visibility', 'templates', 'ai'],
      };

  @override
  Future<Map<String, dynamic>?> loadState() async {
    loadCalls++;
    return _state;
  }

  @override
  Future<bool> saveVisibilityPolicy(Map<String, bool> policy) async {
    visibilityCalls.add(Map<String, bool>.from(policy));
    return true;
  }

  @override
  Future<bool> saveAiProvider({
    required String providerId,
    required String baseUrl,
    required String model,
    required double timeout,
    required bool enabled,
    required String fallbackProviderId,
    required String apiKey,
    required bool clearKey,
  }) async {
    aiCalls.add(<String, dynamic>{
      'provider_id': providerId,
      'base_url': baseUrl,
      'model': model,
      'timeout': timeout,
      'enabled': enabled,
      'fallback_provider_id': fallbackProviderId,
      'api_key': apiKey,
      'clear_key': clearKey,
    });
    return true;
  }

  @override
  Future<Map<String, dynamic>> testAiProvider({
    required String providerId,
    required String baseUrl,
    required String model,
    required double timeout,
  }) async =>
      <String, dynamic>{
        'provider_id': providerId,
        'connected': true,
        'endpoint': baseUrl,
        'version': 'test',
        'error_reason': '',
      };

  @override
  Future<bool> complete({
    required String invoiceLayoutId,
    required String reportLayoutId,
    required List<String> skippedSteps,
  }) async {
    completeCalls.add(<String, dynamic>{
      'invoice_layout_id': invoiceLayoutId,
      'report_layout_id': reportLayoutId,
      'skipped_steps': List<String>.from(skippedSteps),
    });
    return true;
  }
}

/// يبني المعالج داخل مسار حقيقي كي يعمل `context.go('/')` عند الإتمام.
Future<void> _pump(
  WidgetTester tester,
  _FakeGateway gateway, {
  int initialStep = 0,
}) async {
  final GoRouter router = GoRouter(
    initialLocation: '/first-run/wizard',
    routes: <RouteBase>[
      GoRoute(
        path: '/first-run/wizard',
        builder: (BuildContext context, GoRouterState state) =>
            SetupWizardScreen(gateway: gateway, initialStep: initialStep),
      ),
      GoRoute(
        path: '/',
        builder: (BuildContext context, GoRouterState state) =>
            const Scaffold(body: Center(child: Text('لوحة التحكم'))),
      ),
    ],
  );

  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  await tester.pumpAndSettle();
}

/// القالب المجاني المعتمد في الاختبار، والقالبان المقفلان بوضعَي معاينة مختلفين.
final AppTemplate _freeTemplate = TemplateRegistry.byId('proj_wholesale_food')!;
final AppTemplate _watermarkedTemplate =
    TemplateRegistry.byId('proj_poultry_layers')!;
final AppTemplate _structureTemplate =
    TemplateRegistry.byId('proj_service_agency')!;

/// يفتح قالباً من شبكة القوالب (الشبكة أطول من الشاشة، فلا بدّ من إظهاره أولاً).
Future<void> _tapTemplate(WidgetTester tester, AppTemplate template) async {
  final Finder tile = find.text(template.titleAr).first;
  await tester.ensureVisible(tile);
  await tester.pumpAndSettle();
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('القالب المجاني مقابل المقفل — القرار ليس شكلياً', () {
    test('القوالب المستخدمة في الاختبار تحمل الاستحقاق المتوقّع', () {
      expect(_freeTemplate.entitlement.isPaid, isFalse);
      expect(_watermarkedTemplate.entitlement.isPaid, isTrue);
      expect(_structureTemplate.entitlement.isPaid, isTrue);
    });

    test('القالبان المقفلان يعلنان وضعَي معاينة مختلفين', () {
      expect(_watermarkedTemplate.entitlement.previewMode,
          PreviewMode.watermarked);
      expect(_structureTemplate.entitlement.previewMode,
          PreviewMode.structureOnly);
    });

    testWidgets('القالب المجاني يُطبَّق: يصبح هو المحدَّد في المعالج',
        (WidgetTester tester) async {
      final _FakeGateway gateway = _FakeGateway();
      await _pump(tester, gateway, initialStep: 1);

      // قبل النقر: لا قالب محدَّد.
      expect(find.byType(Chip), findsNothing);

      await _tapTemplate(tester, _freeTemplate);

      // بعد النقر: الشريحة تحمل اسم القالب المختار، ولم يُفتح أي حوار.
      expect(find.widgetWithText(Chip, _freeTemplate.titleAr), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('القالب المقفل لا يُطبَّق: يُفتح حوار ترقية ولا تحديد',
        (WidgetTester tester) async {
      final _FakeGateway gateway = _FakeGateway();
      await _pump(tester, gateway, initialStep: 1);

      await _tapTemplate(tester, _watermarkedTemplate);

      // القالب المقفل يفتح ورقة معاينة أولاً، ولا يصبح هو المحدَّد.
      expect(find.widgetWithText(Chip, _watermarkedTemplate.titleAr),
          findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('إغلاق'), findsOneWidget);

      // زرّ الترقية داخل الورقة ينقل إلى الحوار الذي يحمل النص الموحّد.
      await tester.tap(find.textContaining('تفعيل').first);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);

      final TemplateAccessDecision decision =
          TemplateEntitlementService.none.evaluate(_watermarkedTemplate);
      expect(
        find.text(TemplateEntitlementService.upgradeMessage(decision)),
        findsOneWidget,
      );
      expect(find.text(decision.upgradeTitle), findsOneWidget);
    });

    testWidgets('المعاينة تتبع PreviewMode: علامة مائية لا تظهر في structureOnly',
        (WidgetTester tester) async {
      final _FakeGateway gateway = _FakeGateway();
      await _pump(tester, gateway, initialStep: 1);

      // `watermarked`: يظهر وسم «معاينة» فوق المحتوى.
      await _tapTemplate(tester, _watermarkedTemplate);
      expect(find.text('معاينة'), findsOneWidget);

      // إغلاق الورقة السفلية قبل الانتقال إلى قالب آخر.
      await tester.tap(find.text('إغلاق'));
      await tester.pumpAndSettle();

      // `structureOnly`: لا محتوى بياني ولا وسم معاينة، بل كتل هيكلية.
      await _tapTemplate(tester, _structureTemplate);
      expect(find.text('معاينة'), findsNothing);
      expect(find.text(_structureTemplate.titleAr), findsWidgets);
      await tester.tap(find.text('إغلاق'));
      await tester.pumpAndSettle();
    });
  });

  group('سياسة الرؤية — تُحفظ كما اختارها المستخدم', () {
    testWidgets('المفتاح المبدَّل يُرسل إلى الخادم ومن ثَمّ إلى خطوة القوالب',
        (WidgetTester tester) async {
      final _FakeGateway gateway = _FakeGateway();
      await _pump(tester, gateway);

      // كل البنود مقفلة ابتداءً (الافتراضي الآمن).
      final SwitchListTile initial = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey<String>('visibility_visibility_costs_margins')),
      );
      expect(initial.value, isFalse);

      await tester
          .tap(find.byKey(const ValueKey<String>('visibility_visibility_costs_margins')));
      await tester.pumpAndSettle();

      // الزرّ أسفل الشاشة في نافذة الاختبار الافتراضية (600px).
      await tester.ensureVisible(find.text('التالي'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('التالي'));
      await tester.pumpAndSettle();

      expect(gateway.visibilityCalls, hasLength(1));
      final Map<String, bool> sent = gateway.visibilityCalls.single;
      expect(sent['visibility_costs_margins'], isTrue);
      expect(sent['visibility_financial_reports'], isFalse);
      expect(sent['visibility_system_settings'], isFalse);
      expect(sent.keys, hasLength(5));

      // بعد الحفظ يُنتقل تلقائياً إلى خطوة القوالب.
      expect(find.text('من أي قطاع تعمل؟'), findsOneWidget);
    });
  });

  group('إتمام المعالج — العلامة على الخادم والتخطي', () {
    testWidgets('«تخطي الآن» يُرسل enabled=false ثم يُتمّ المعالج',
        (WidgetTester tester) async {
      final _FakeGateway gateway = _FakeGateway();
      await _pump(tester, gateway, initialStep: 2);

      await tester.tap(find.text('تخطي الآن'));
      await tester.pumpAndSettle();

      expect(gateway.aiCalls, hasLength(1));
      expect(gateway.aiCalls.single['enabled'], isFalse);
      expect(gateway.completeCalls, hasLength(1));
      expect(gateway.completeCalls.single['skipped_steps'],
          contains('ai'));

      // التنقّل إلى لوحة التحكم بعد نجاح الإتمام.
      expect(find.text('لوحة التحكم'), findsOneWidget);
    });

    testWidgets('«إنهاء الإعداد» يرسل القوالب المختارة ويُتمّ على الخادم',
        (WidgetTester tester) async {
      final _FakeGateway gateway = _FakeGateway();
      await _pump(tester, gateway, initialStep: 2);

      await tester.tap(find.text('إنهاء الإعداد'));
      await tester.pumpAndSettle();

      expect(gateway.completeCalls, hasLength(1));
      final Map<String, dynamic> call = gateway.completeCalls.single;
      expect(call['invoice_layout_id'], 'A4');
      expect(call['report_layout_id'], 'A4');
      expect((call['skipped_steps'] as List), isEmpty);
    });
  });
}
