// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ya_seen_erp_flutter/main.dart';
import 'package:ya_seen_erp_flutter/presentation/providers/auth_provider.dart';
import 'package:ya_seen_erp_flutter/presentation/providers/theme_provider.dart';

void main() {
  testWidgets('App builds smoke test', (WidgetTester tester) async {
    // Build our app and trigger a frame.
    await tester.pumpWidget(
        MyApp(authProvider: AuthProvider(), themeProvider: ThemeProvider()));
    await tester.pump();

    // Verify that the app builds without crashing.
    expect(find.byType(MyApp), findsOneWidget);

    // ─── إنهاء نظيف لمؤقتات شاشة البداية ────────────────────────────────
    // شاشة البداية تُقلع عدّاد 8 ثوانٍ ثم تنتقل، وتُطلق فحص جاهزية الخادم
    // الذي يزرع مؤقتات في طبقة Dio. في الاختبار لا يوجد خادم ولا انتقال،
    // فتظل هذه المؤقتات معلّقة ويُفشل الإطار الاختبار عند التخلّص.
    // نُفرّغ الشجرة أولاً ثم ندفع الساعة الزمنية لتستهلك المؤقتات المتبقية
    // ونتركها تنطفئ من نفسها — بلا تعطيل لأي فحص ولا تغيير في سلوك الإنتاج.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(seconds: 1));
  });
}
