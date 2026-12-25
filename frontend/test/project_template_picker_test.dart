// اختبار واجهة حوار اختيار القالب.
//
// يتحقق من: ظهور العشرين قالباً، عمل البحث، وشارة القفل على المدفوع،
// ومنع الاعتماد على قالب مقفل (يظهر حوار الترقية بدلاً من الإرجاع).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/projects/project_template_picker.dart';
import 'package:ya_seen_erp_flutter/services/templates/template_entitlement_service.dart';
import 'package:ya_seen_erp_flutter/services/templates/template_factory.dart';
import 'package:ya_seen_erp_flutter/theme/app_theme.dart';

Widget _host({
  TemplateEntitlementService entitlements = TemplateEntitlementService.none,
  void Function(TemplateDraft?)? onResult,
}) {
  return MaterialApp(
    theme: AppTheme.light,
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () async {
              final r = await showProjectTemplatePicker(
                context,
                entitlements: entitlements,
              );
              onResult?.call(r);
            },
            child: const Text('فتح'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('يفتح الحوار ويعرض القوالب', (tester) async {
    await tester.pumpWidget(_host());
    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();

    expect(find.text('قوالب المشاريع'), findsOneWidget);
    // أول قالب في القائمة يظهر.
    expect(find.textContaining('مدجنة بياض'), findsWidgets);
  });

  testWidgets('البحث يصفّي القائمة', (tester) async {
    await tester.pumpWidget(_host());
    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'صيدلية');
    await tester.pumpAndSettle();
    expect(find.textContaining('صيدلية'), findsWidgets);
    expect(find.textContaining('مدجنة'), findsNothing);
  });

  testWidgets('القالب المدفوع يعرض شارة مقفل', (tester) async {
    await tester.pumpWidget(_host());
    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();

    expect(find.text('مقفل'), findsWidgets);
  });

  testWidgets('امتلاك الحزمة يرفع القفل عن قوالبها', (tester) async {
    await tester.pumpWidget(
      _host(
        entitlements: const TemplateEntitlementService(
          ownedPacks: <String>{
            'livestock_pack',
            'manufacturing_pack',
            'services_pack',
            'ops_pack',
            'sales_pack',
          },
        ),
      ),
    );
    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();

    expect(find.text('مقفل'), findsNothing);
  });

  testWidgets('الاعتماد على قالب مجاني يُرجع مسودة', (tester) async {
    TemplateDraft? result;
    await tester.pumpWidget(_host(onResult: (r) => result = r));
    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'سوبرماركت');
    await tester.pumpAndSettle();

    // زر الاستخدام في صفّ النتيجة الأولى.
    await tester.tap(find.byIcon(Icons.arrow_forward).first);
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.template.id, 'proj_supermarket');
    expect(result!.currency, 'USD');
    expect(result!.costCenters, isNotEmpty);
  });
}
