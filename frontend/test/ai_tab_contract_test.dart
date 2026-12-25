// اختبارات عقد «تبويب مزوّدات الذكاء الاصطناعي» بين الخادم والواجهة.
//
// الغرض: تثبيت الربط الذي أُضيف في هذه الجولة — الواجهة كانت تعرض حالة
// المساعد فقط ولا تستطيع ضبط مزوّد ولا اختباره ولا حفظ مفتاحه.
//
// نُثبّت هنا خمس حقائق، كل واحدة منها كانت ثغرة فعلية:
// 1. `AiProviderInfo` كان ناقصاً ثمانية حقول يعيدها الخادم فعلاً، فكانت
//    الشاشة تعمل على نموذج «أعمى» لا يعرف هل للمزوّد مفتاح ولا هل هو محلي.
// 2. `AiStatus` لم يكن يقرأ `visible`؛ وسياسة الرؤية في الخادم **مخفي افتراضاً**،
//    فكان تبويب المساعد يُعرض لحساب محجوب.
// 3. `/api/ai/config` و`/api/ai/test` و`/api/ai/settings` لم يكن لها أي مستهلك،
//    أي أن ثلاثة مسارات مخدومة كانت ميتة في الواجهة.
// 4. حقل المفتاح يجب أن يكون «اكتب فقط» (obscureText) وألا يُرسل فارغاً،
//    وإلا مسح الحفظُ التلقائي مفتاحاً محفوظاً.
// 5. زرّ اختيار `opencode.exe` يدوياً يخصّ المزوّد المحلي وحده.
//
// الاختبار نصّي/`ast` بحت: لا يستورد `api_routers` ولا `core.bootstrap`، ولا
// يشغّل التطبيق — يُنفَّذ بـ`flutter test --no-pub`.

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

/// يقتطع جسم دالة/بنية: يبدأ من التوقيع، يتجاهل الأقواس `()` و`{}` التي تظهر
/// داخل قائمة المعاملات (مثل `{this.x}`)، ثم يأخذ أول كتلة `{...}` متوازنة على
/// مستوى العمق صفر. بدونه كان `{` الخاص بالمعاملات يُقرأ جسماً للدالة.
String _bodyOf(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, greaterThanOrEqualTo(0), reason: 'التوقيع مفقود: $signature');

  var paren = 0;
  var blockStart = -1;
  // نبدأ من بداية التوقيع لا من نهايته: أقواس المعاملات المُسمّاة `{this.x}`
  // تقع داخل `(...)` أي عند عمق أقواس > 0، فتُتجاهل تلقائياً.
  for (var i = start; i < source.length; i++) {
    final c = source[i];
    if (c == '(') {
      paren++;
    } else if (c == ')') {
      paren--;
    } else if (c == '{' && paren == 0) {
      blockStart = i;
      break;
    }
  }
  expect(blockStart, greaterThanOrEqualTo(0),
      reason: 'لا جسم بعد: $signature');

  var depth = 0;
  var inString = false;
  var quote = '';
  for (var i = blockStart; i < source.length; i++) {
    final c = source[i];
    if (inString) {
      if (c == r'\') {
        i++;
      } else if (c == quote) {
        inString = false;
      }
      continue;
    }
    if (c == "'" || c == '"') {
      inString = true;
      quote = c;
      continue;
    }
    if (c == '{') depth++;
    if (c == '}') {
      depth--;
      if (depth == 0) return source.substring(blockStart, i + 1);
    }
  }
  fail('لم يُغلق القوس: $signature');
}

const String _models = 'lib/data/models/ai/ai_models.dart';
const String _service = 'lib/services/ai_service.dart';
const String _screen =
    'lib/presentation/screens/settings/settings_screen.dart';

void main() {
  group('AiProviderInfo — الحقول التي كان الخادم يرسلها ولا يقرأها النموذج', () {
    test('يحمل الحقول الثمانية + isLocal', () {
      final source = _text(_models);
      final body = _bodyOf(source, 'class AiProviderInfo');

      for (final field in <String>[
        'adapterFamily',
        'needsKey',
        'hasKey',
        'keyMasked',
        'isActive',
        'isFallback',
        'defaultBaseUrl',
        'defaultModel',
      ]) {
        expect(body, contains('final '), reason: 'الحقول تُعرَّف final');
        expect(
          RegExp('final\\s+\\w+[?]?\\s+$field\\s*;').hasMatch(body),
          isTrue,
          reason: 'الحقل مفقود: $field',
        );
      }

      expect(
        body.contains("bool get isLocal => kind == 'local_binary'"),
        isTrue,
        reason: 'isLocal يجب أن يشتقّ من kind/adapterFamily لا أن يُرسله الخادم',
      );
      expect(body, contains("adapterFamily == 'local_harness'"));
    });

    test('fromJson يستعمل الافتراض الآمن لكل حقل', () {
      final source = _text(_models);
      final body = _bodyOf(source, 'class AiProviderInfo');
      final fromJson = _bodyOf(body, 'factory AiProviderInfo.fromJson');

      // يحتاج مفتاحاً إلا إذا صرّح الخادم بخلاف ذلك.
      expect(fromJson, contains("json['needs_key'] != false"));
      // يملك مفتاحاً فقط إذا صرّح الخادم بذلك.
      expect(fromJson, contains("json['has_key'] == true"));
      // مفتاح مُقنَّع أو فارغ — لا يُفترض شيء.
      expect(fromJson, contains("json['key_masked']"));
      expect(fromJson, contains("json['default_base_url']"));
      expect(fromJson, contains("json['default_model']"));
    });
  });

  group('AiStatus — سياسة الرؤية', () {
    test('يقرأ visible وافتراضه «مرئي» عند الغياب', () {
      final source = _text(_models);
      final body = _bodyOf(source, 'class AiStatus');
      final fromJson = _bodyOf(body, 'factory AiStatus.fromJson');

      expect(RegExp(r'final\s+bool\s+visible\s*;').hasMatch(body), isTrue);
      expect(body, contains('this.visible = true'));
      expect(fromJson, contains("json['visible'] != false"),
          reason: 'غياب الحقل يعني «مرئي» — الخادم يرسله في المسار الناجح فقط');
      expect(body, contains('visible: visible ?? this.visible'),
          reason: 'copyWith يجب أن يحفظ الرؤية');
    });
  });

  group('AiService — المسارات الثلاثة التي لم يكن لها مستهلك', () {
    test('settings/saveSettings/saveProviderConfig/testProvider موجودة', () {
      final source = _text(_service);
      for (final name in <String>[
        'settings()',
        'saveSettings(',
        'saveProviderConfig(',
        'testProvider(',
      ]) {
        expect(source, contains(name), reason: 'الدالة مفقودة: $name');
      }
    });

    test('كل دالة تشير إلى مسارها الصحيح', () {
      final source = _text(_service);

      expect(
        _bodyOf(source, 'Future<Map<String, dynamic>> settings()'),
        contains("'/ai/settings'"),
      );
      expect(
        _bodyOf(source, 'Future<Map<String, dynamic>> saveSettings('),
        contains("'/ai/settings'"),
      );
      final saveCfg = _bodyOf(source, 'Future<Map<String, dynamic>> saveProviderConfig(');
      expect(saveCfg, contains("'/ai/config'"));
      expect(saveCfg, contains("'provider_id'"));
      expect(saveCfg, contains("'base_url'"));
      expect(saveCfg, contains("'model'"));
      expect(saveCfg, contains("'timeout'"));
      expect(saveCfg, contains("'enabled'"));
      expect(saveCfg, contains("'fallback_provider_id'"));

      final testPrv = _bodyOf(source, 'Future<Map<String, dynamic>> testProvider(');
      expect(testPrv, contains("'/ai/test'"));
      expect(testPrv, contains("'provider_id'"));
    });

    test('المفتاح لا يُرسل فارغاً أبداً، وclear_key يُرسل دائماً', () {
      final source = _text(_service);
      final saveCfg = _bodyOf(source, 'Future<Map<String, dynamic>> saveProviderConfig(');

      // حقل api_key مشروط بكونه غير فارغ — وإلا مُسح المفتاح المحفوظ.
      expect(
        RegExp(r"if\s*\(\s*apiKey\.trim\(\)\.isNotEmpty\s*\)\s*'api_key'")
            .hasMatch(saveCfg),
        isTrue,
        reason: 'api_key يجب أن يُرسل فقط عند إدخال قيمة جديدة',
      );
      // clear_key غير مشروط — يُرسل false صراحةً ليعرف الخادم أنه لم يُطلب مسح.
      expect(saveCfg, contains("'clear_key': clearKey"));
      expect(saveCfg.contains("if (clearKey"), isFalse);
    });

    test('الحكم على نتيجة الاختبار بconnected لا بsuccess', () {
      final source = _text(_service);
      final testPrv = _bodyOf(source, 'Future<Map<String, dynamic>> testProvider(');

      // الخادم يعيد success=true دائماً؛ الحقيقة في connected.
      expect(testPrv, contains("'connected': false"));
      expect(testPrv, contains("'error_reason'"));
      // المسار الناجح يبسط بيانات الخادم في الأعلى (لا يُلفّها بمفتاح data).
      expect(testPrv, contains('...data'));
    });
  });

  group('شاشة الإعدادات — بطاقة المزوّدين وربطها بالخدمة', () {
    late String screen;

    setUpAll(() => screen = _text(_screen));

    test('البطاقة معروضة داخل تبويب المساعد', () {
      final tab = _bodyOf(screen, 'Widget _buildAiTab()');
      expect(tab, contains('_aiProviderCard()'),
          reason: 'البطاقة معرّفة وغير موضوعة في التبويب = لا أثر لها');
    });

    test('البطاقة تستدعي الدوال الثلاث المرتبطة بالخدمة', () {
      final card = _bodyOf(screen, 'Widget _aiProviderCard()');
      expect(card, contains('_aiTestProvider'));
      expect(card, contains('_aiSaveProvider'));
      expect(card, contains('_aiKeyStateLabel'));
      expect(card, contains('_aiTestFailureLabel'));
      // حقل المفتاح يُقرأ من وحدة تحكّم لا من المسودة.
      expect(card, contains('_aiKeyCtrl'));
      expect(card, contains('obscureText: true'));
      // ولا يُرسل المفتاح عبر مسار المسودة العادي.
      expect(card, contains('_aiKeyClear'));
    });

    test('_aiSaveProvider يرسل المفتاح والوقت والإعدادات ثم يعيد التحميل', () {
      final save = _bodyOf(screen, 'Future<void> _aiSaveProvider()');
      expect(save, contains('saveProviderConfig('));
      expect(save, contains('apiKey:'));
      expect(save, contains('clearKey:'));
      expect(save, contains('providerId:'));
      expect(save, contains('fallbackProviderId:'));
      expect(save, contains('_loadAiProviders()'));
      expect(save, contains('_loadAiStatus()'));
      // النجاح وحده يُصفّر حقل المفتاح.
      expect(save, contains('_aiKeyCtrl.clear()'));
    });

    test('_aiTestProvider يحكم على connected لا على success', () {
      final test = _bodyOf(screen, 'Future<void> _aiTestProvider()');
      expect(test, contains("report['connected'] == true"));
      expect(test, contains('testProvider('));
      expect(test, contains('_aiTestTarget'));
    });

    test('الرؤية تحجب محتوى التبويب', () {
      final tab = _bodyOf(screen, 'Widget _buildAiTab()');
      expect(tab, contains('!_aiStatus.visible'));
      expect(tab, contains('غير مُتاح لحسابك'));
    });

    test('أزرار الجهاز المحلي تظهر لمزوّد opencode وحده', () {
      final tab = _bodyOf(screen, 'Widget _buildAiTab()');
      for (final label in <String>[
        "'اتصال'",
        "'قطع الاتصال'",
        'opencode.exe يدوياً',
      ]) {
        expect(tab, contains(label), reason: 'الزر مفقود: $label');
      }
      expect(
        RegExp(r"if\s*\(\s*_aiSelectedProviderId\s*==\s*'opencode'\s*\)")
            .hasMatch(tab),
        isTrue,
        reason: 'أزرار الاكتشاف التلقائي يجب أن تُشترط بكون المزوّد محلياً',
      );
    });

    test('تعديل المزوّدين محجوب بصلاحية', () {
      final card = _bodyOf(screen, 'Widget _aiProviderCard()');
      expect(card, contains('_aiCanManage'));
      expect(card, contains('_aiDenyReason'));
      // الزرّان يُعطَّلان (null) عند غياب الصلاحية.
      expect(
        RegExp(r'onPressed:\s*\(canManage\s*&&\s*!_aiProviderBusy\)\s*\?\s*_aiTestProvider\s*:\s*null')
            .hasMatch(card),
        isTrue,
      );
      expect(
        RegExp(r'onPressed:\s*\(canManage\s*&&\s*!_aiProviderBusy\)\s*\?\s*_aiSaveProvider\s*:\s*null')
            .hasMatch(card),
        isTrue,
      );
    });

    test('_aiCanManage يطابق سياسة الخادم (_require_wizard_admin)', () {
      final can = _bodyOf(screen, 'bool get _aiCanManage {');
      expect(can, contains('isSuperAdmin'));
      expect(can, contains("hasRole('admin')"));
      for (final perm in <String>[
        'system_config',
        'settings.manage_users',
        'manage_users',
      ]) {
        expect(can, contains(perm),
            reason: 'الخادم يقبل هذه الصلاحية الثلاثية: $perm');
      }
    });

    test('قائمة المزوّدين تُحمَّل في initState وتُحرَّر وحدة التحكّم', () {
      final initState = _bodyOf(screen, 'void initState()');
      expect(initState, contains('_loadAiProviders()'));
      final dispose = _bodyOf(screen, 'void dispose()');
      expect(dispose, contains('_aiKeyCtrl.dispose()'));
    });

    test('عنوان المزوّد والنموذج معطّلان للمزوّد المحلي', () {
      final card = _bodyOf(screen, 'Widget _aiProviderCard()');
      expect(card, contains('isLocal'));
      // الحقول الثلاثة تُعطَّل عند المحلي (العنوان والنموذج) وتُبقى للمهلة.
      expect(
        RegExp(r'enabled:\s*canManage\s*&&\s*!_aiProviderBusy\s*&&\s*!isLocal')
            .hasMatch(card),
        isTrue,
      );
    });
  });
}
