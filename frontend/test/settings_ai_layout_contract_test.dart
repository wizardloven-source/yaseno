// اختبارات عقد «إعادة تقسيم تبويب المساعد» — تحرس المحور الخامس.
//
// التبويب كان كتلة واحدة طويلة بلا عناوين: يبدأ المستخدم في ضبط المزوّد
// وينتهي في سياسة النماذج بلا أن يعرف أين يقف. أُعيد تقسيمه إلى بطاقات
// معنونة، ولكل بطاقة أيقونة واحدة واتجاه RTL واحد. نُثبّت هنا:
// 1. البطاقات الأربع موجودة بعناوينها: الاتصال والمزوّد · النماذج والبديل
//    الاحتياطي · الأمان والمفاتيح · الرؤية والصلاحيات.
// 2. «النموذج الافتراضي» يُختار من قائمة الخادم (_aiModelItems) لا بكتابة
//    يدوية — والقائمة موسومة بتصنيف كل نموذج (tierAr).
// 3. `_aiModelItems` مستعملة فعلاً (تحذير unused_element كان يعني قائمة ميتة).
// 4. الرؤية تحجب المحتوى كله (تُحترم !visible) ولا تبقى بطاقة مكشوفة.
// 5. البطاقات تُبنى داخل التبويب بأيقونات موحّدة من مجموعة outlined.
//
// اختبار نصّي بحت — يُنفَّذ بـ`flutter test --no-pub`.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final String _root = Directory.current.path;

File _src(String rel) => File('$_root/$rel');

String _text(String rel) {
  final file = _src(rel);
  expect(file.existsSync(), isTrue, reason: 'الملف مفقود: $rel');
  return file.readAsStringSync();
}

/// يقتطع جسم أول كتلة `{...}` متوازنة بعد التوقيع (نفس أداة اختبار العقد
/// الأخرى، مع تجاهل أقواس المعاملات المُسمّاة وأنماط النصوص).
String _bodyOf(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, greaterThanOrEqualTo(0), reason: 'التوقيع مفقود: $signature');

  var paren = 0;
  var blockStart = -1;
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
  expect(blockStart, greaterThanOrEqualTo(0), reason: 'لا جسم بعد: $signature');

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

const String _screen =
    'lib/presentation/screens/settings/settings_screen.dart';
const String _models = 'lib/data/models/ai/ai_models.dart';

void main() {
  group('تبويب المساعد — بطاقات معنونة بدل كتلة واحدة', () {
    late String screen;
    late String tab;

    setUpAll(() {
      screen = _text(_screen);
      tab = _bodyOf(screen, 'Widget _buildAiTab()');
    });

    test('العناوين الأربعة الحاكمة موجودة في التبويب', () {
      final card = _bodyOf(screen, 'Widget _aiProviderCard()');
      for (final title in <String>[
        'الاتصال والمزوّد',
        'النماذج والبديل الاحتياطي',
        'الأمان والمفاتيح',
        'الرؤية والصلاحيات',
      ]) {
        final haystack = title == 'الاتصال والمزوّد' || title == 'الرؤية والصلاحيات'
            ? tab
            : card;
        expect(haystack, contains(title), reason: 'عنوان مفقود: $title');
      }
    });

    test('عناوين أخرى باقية: المزوّد النشط، سياسة النماذج، الأمان والخصوصية', () {
      for (final title in <String>[
        'المزوّد النشط',
        'سياسة النماذج',
        'الأمان والخصوصية',
      ]) {
        expect(tab, contains(title), reason: 'عنوان مفقود: $title');
      }
    });

    test('الأيقونات موحّدة من مجموعة outlined', () {
      final card = _bodyOf(screen, 'Widget _aiProviderCard()');
      final all = '$tab\n$card';
      // وحدة أيقونة لكل بطاقة: بلا هذا الوحدة تتناقض أشكال العناوين.
      for (final icon in <String>[
        'Icons.hub_outlined',
        'Icons.dns_outlined',
        'Icons.memory_outlined',
        'Icons.key_outlined',
        'Icons.shield_outlined',
        'Icons.verified_user_outlined',
      ]) {
        expect(all, contains(icon), reason: 'أيقونة مفقودة: $icon');
      }
    });

    test('الرؤية تُحجب كاملة — لا محتوى مكشوفاً لحساب غير مرئي', () {
      expect(tab, contains('!_aiStatus.visible'));
      // البطاقات كلها داخل الفرع المخفي أو بعد الفحص.
      final gate = tab.indexOf('!_aiStatus.visible');
      final connect = tab.indexOf("'الاتصال والمزوّد'");
      expect(gate, greaterThanOrEqualTo(0));
      expect(connect, greaterThan(gate),
          reason: 'بطاقة الاتصال يجب أن تكون بعد حارس الرؤية');
    });
  });

  group('النموذج الافتراضي — قائمة من الخادم لا كتابة يدوية', () {
    late String screen;

    setUpAll(() => screen = _text(_screen));

    test('_aiModelItems لم تعد دالة ميتة: تُستدعى في التبويب', () {
      final tab = _bodyOf(screen, 'Widget _buildAiTab()');
      final card = _bodyOf(screen, 'Widget _aiProviderCard()');
      expect(
        '$tab\n$card',
        contains('_aiModelItems('),
        reason: 'قائمة النماذج يجب أن تُستهلك وإلا فهي كود ميت',
      );
    });

    test('القائمة موسومة بتصنيف الخادم (tierAr) لا بأسماء مجمّدة', () {
      final items = _bodyOf(screen, 'Map<String, String> _aiModelItems(');
      expect(items, contains('model.tierAr'));
      expect(items, contains('model.qualifiedId'));
      // عنصر «تلقائي» أول القائمة لتفادي فرض اختيار.
      expect(items, contains('تلقائي'));
    });

    test('الحقل يُعطَّل للمحلي ويُقرأ من المسودة بلا كتابة', () {
      final card = _bodyOf(screen, 'Widget _aiProviderCard()');
      expect(
        RegExp(r"enabled:\s*canManage\s*&&\s*!_aiProviderBusy\s*&&\s*!isLocal")
            .hasMatch(card),
        isTrue,
      );
      // القيمة تُحفظ بـ_setLive عند الاختيار من القائمة.
      expect(card, contains("_setLive('ai_default_model', value)"));
      // ولا يبقى حقل نصّي حرّ لتسمية النموذج.
      expect(card, isNot(contains("_set('ai_default_model'")));
    });

    test('tierAr يعرض ثلاث حالات: محلي/مجاني/مدفوع', () {
      final source = _text(_models);
      final model = _bodyOf(source, 'class AiModel');
      expect(model, contains("'محلي'"));
      expect(model, contains("'مجاني'"));
      expect(model, contains("'مدفوع'"));
      expect(model, contains("json['is_local'] == true"));
    });
  });

  group('البديل الاحتياطي — قائمة المزوّدين', () {
    test('قائمة البديل تُبنى من مزوّدين محمَّلين من الخادم', () {
      final screen = _text(_screen);
      final card = _bodyOf(screen, 'Widget _aiProviderCard()');
      expect(card, contains('_aiProviderItems'));
      expect(card, contains('_setLive('));
    });
  });
}
