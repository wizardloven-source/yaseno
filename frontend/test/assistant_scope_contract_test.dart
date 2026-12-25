// اختبارات عقد «حصرية نافذة المساعد» — تحرس المحور الرابع.
//
// القاعدة المثبَّتة: نافذة المساعد الذكي للمحادثة والتحليل فقط. أدوات
// التشغيل الجاهزة («قالب النشاط الجاهز» و«كشف حساب عميل عبر واتساب») لها
// مواضعها الرسمية:
//   • قالب النشاط الجاهز  → الإعدادات ← تبويب القالب (معاينة + حفظ من الإعدادات)
//   • كشف الحساب عبر واتساب → شاشة العملاء / شاشة كشف الحساب
//
// نُثبّت خمس حقائق:
// 1. `ai_chat_screen.dart` لا يستوردهما ولا يستدعيهما ولا يعرض زرّيهما.
// 2. بقاء دوالّ التوافق الخلفي (`showActivityPresetDialog` و
//    `showWhatsAppStatementPicker`) في ملفَّيهما — لم تُحذف، فقط لم تعد
//    تُستدعى من المساعد.
// 3. بقاء المستهلك الرسمي لكشف الحساب في شاشتَي العملاء وكشف الحساب.
// 4. بقاء مسار الخادم الخلفي `GET /api/ai/whatsapp/statement` (عقد الخادم
//    يقيّده في `tests/test_ai_providers_contract.py`) ومسارَي presets.
// 5. بقاء وظائف المساعد الأصلية: تغيير النموذج، محادثة جديدة، السجل المحفوظ.
//
// اختبار نصّي بحت (لا يستورد التطبيق) — يُنفَّذ بـ`flutter test --no-pub`.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// جذر مشروع Flutter (يعمل الاختبار من `frontend/`).
final String _root = Directory.current.path;

File _src(String rel) => File('$_root/$rel');

String _text(String rel) {
  final file = _src(rel);
  expect(file.existsSync(), isTrue, reason: 'الملف مفقود: $rel');
  return file.readAsStringSync();
}

const String _chat = 'lib/presentation/screens/ai/ai_chat_screen.dart';
const String _activityDialog =
    'lib/presentation/widgets/activity_preset_dialog.dart';
const String _whatsappDialog =
    'lib/presentation/widgets/whatsapp_statement_dialog.dart';
const String _settings =
    'lib/presentation/screens/settings/settings_screen.dart';
const String _customersList =
    'lib/presentation/screens/customers/customers_list_screen.dart';
const String _customerStatement =
    'lib/presentation/screens/customers/customer_statement_screen.dart';

void main() {
  group('نافذة المساعد — محادثة وتحليل فقط', () {
    test('لا تستورد حوار قالب النشاط ولا حوار كشف الحساب', () {
      final source = _text(_chat);
      expect(source, isNot(contains('activity_preset_dialog.dart')));
      expect(source, isNot(contains('whatsapp_statement_dialog.dart')));
    });

    test('لا تستدعي دوالّ الحوارين ولا تعرّف غلافيهما', () {
      final source = _text(_chat);
      for (final banned in <String>[
        'showActivityPresetDialog',
        'showWhatsAppStatementPicker',
        '_openActivityPreset',
        '_openWhatsAppStatement',
      ]) {
        expect(
          source.contains(banned),
          isFalse,
          reason: 'أثر أداة تشغيل داخل نافذة المساعد: $banned',
        );
      }
    });

    test('لا تعرض زرّ «قالب النشاط الجاهز» ولا «كشف حساب عبر واتساب»', () {
      final source = _text(_chat);
      for (final label in <String>[
        'قالب النشاط الجاهز',
        'كشف حساب عبر واتساب',
        'كشف حساب عميل عبر واتساب',
      ]) {
        expect(source.contains(label), isFalse, reason: 'زرّ مقتحم: $label');
      }
    });

    test('ترويسة الملف تُعلن الحصرية صراحةً', () {
      final source = _text(_chat);
      // الحصرية موثّقة في الملف نفسه حتى لا تُعاد الأدوات سهواً.
      expect(source, contains('للمحادثة'));
      expect(source, contains('التحليل'));
    });

    test('تبقى وظائف المساعد الأصلية: النموذج + محادثة جديدة + السجل', () {
      final source = _text(_chat);
      expect(source, contains('محادثة جديدة'));
      expect(source, contains('السجل المحفوظ'));
      expect(source, contains('_buildModelSwitcher'));
    });
  });

  group('توافق خلفي — الحواران باقيان خارج المساعد', () {
    test('حوار قالب النشاط: الملف موجود والدالة باقية للمتوافقين', () {
      final source = _text(_activityDialog);
      expect(source, contains('showActivityPresetDialog'));
      expect(source, contains('قالب النشاط الجاهز'));
    });

    test('حوار كشف الحساب: الملف موجود والدالة باقية للمتوافقين', () {
      final source = _text(_whatsappDialog);
      expect(source, contains('showWhatsAppStatementPicker'));
      expect(source, contains('كشف حساب عبر واتساب'));
    });

    test('المسار الرسمي لكشف الحساب: شاشتا العملاء', () {
      for (final rel in <String>[_customersList, _customerStatement]) {
        final source = _text(rel);
        expect(
          source,
          contains('whatsapp_statement_dialog.dart'),
          reason: 'الشاشة الرسمية يجب أن تبقى مستهلكاً: $rel',
        );
      }
    });

    test('قالب النشاط يُدار من الإعدادات (تبويب القالب)', () {
      final source = _text(_settings);
      expect(source, contains('قالب النشاط الجاهز'));
      expect(source, contains('_buildPresetTab'));
    });
  });

  group('الخادم — المسارات الخلفية لم تُحذف', () {
    test('مسارا الـpresets ومسار كشف الحساب موجودة في الراوتر', () {
      final source = File('$_root/../api_routers/ai_assistant.py');
      expect(source.existsSync(), isTrue, reason: 'راوتر المساعد مفقود');
      final text = source.readAsStringSync();
      expect(text, contains('/api/ai/presets'));
      expect(text, contains('/api/ai/whatsapp/templates'));
      expect(text, contains('/api/ai/whatsapp/statement'));
    });

    test('حارس الرؤية لا يزال على مسار كشف الحساب', () {
      final text =
          File('$_root/../api_routers/ai_assistant.py').readAsStringSync();
      final idx = text.indexOf('/api/ai/whatsapp/statement');
      expect(idx, greaterThan(0));
      // الديكوريتور وأول أسطر الجسم من الدالة التي تحمله.
      final chunk = text.substring(idx, (idx + 1200).clamp(0, text.length));
      expect(
        chunk,
        contains('require_ai_visible'),
        reason: 'مسار تنفيذي بلا حارس رؤية',
      );
    });
  });
}
