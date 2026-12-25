// اختبار عقد مسارات الواجهة — يمنع تكرار خلل «/api/api/...».
//
// الخلل الذي كاد يمرّ: `dio` يبني العنوان بالدمج النصّي المحض
// (`url = baseUrl + url`)، ولا يعامل الشرطة المائلة الأولى كمسار مطلق.
// و`ApiClient` أساسه ينتهي بـ`/api`، فكل مسار يبدأ بـ`/api/` كان يصير
// `/api/api/...` فيردّ الخادم 404 «Not Found» — وهي رسالة تُترجم إلى
// «تعذّر تنفيذ طلب الاتصال»، فيضيع السبب الحقيقي عن المستخدم تماماً.
//
// ولهذا الاختبار وجهان:
//  1. يوثّق دلالات dio الفعلية (لئلا نعتمد على فهم خاطئ لها).
//  2. يمنع أي مسار جديد يبدأ بـ`/api/` في طبقة الخدمات من المرور.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ya_seen_erp_flutter/services/api_client.dart';
import 'package:ya_seen_erp_flutter/services/ai_service.dart';

/// محوّل وهمي: يُرجع ردّاً واحداً لكل الطلبات (نفس نمط بقية الاختبارات).
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this._body, {this.status = 200});

  final Object? _body;
  final int status;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      jsonEncode(_body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }
}

void main() {
  group('دلالات دمج العناوين في dio', () {
    late BaseOptions base;

    /// نفس ما يفعله dio داخلياً: ``Options.compose`` ثم قراءة ``uri``.
    /// (المفتاح هنا هو أن ``uri`` يبني النصّ بالدمج المحض، لا بمنطق URI).
    Uri resolve(String path) =>
        Options().compose(base, path).uri;

    setUp(() {
      base = BaseOptions(baseUrl: 'http://127.0.0.1:8000/api');
    });

    test('المسار النسبي يُدمج فوق الأساس كما يتوقّع الخادم', () {
      expect(resolve('/ai/connect').toString(),
          'http://127.0.0.1:8000/api/ai/connect');
    });

    test('المسار الذي يبدأ بـ/api/ يُضاعف البادئة — وهذا هو الخلل', () {
      // الردّ الفعلي لهذا العنوان من الخادم الحقيقي كان 404.
      expect(resolve('/api/ai/connect').toString(),
          'http://127.0.0.1:8000/api/api/ai/connect');
    });

    test('المسار بلا شرطة أولى يلتصق بالأساس — خلل ثانٍ محتمل', () {
      expect(resolve('pos/sessions').toString(),
          'http://127.0.0.1:8000/apipos/sessions');
    });
  });

  group('مسارات طبقة الخدمات', () {
    test('لا مسار يبدأ بـ/api/ في أي خدمة (البادئة يضيفها ApiClient)', () {
      final servicesDir = Directory('lib/services');
      expect(
        servicesDir.existsSync(),
        isTrue,
        reason: 'يُشغَّل هذا الاختبار من مجلّد frontend',
      );

      final offenders = <String>[];
      final callPattern = RegExp(r"""dio\.(get|post|put|patch|delete)\(\s*'(/[^']*)'""");

      for (final entity in servicesDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = entity.readAsStringSync();
        for (final match in callPattern.allMatches(source)) {
          final path = match.group(2) ?? '';
          if (path.startsWith('/api/')) {
            offenders.add('${entity.path}: $path');
          }
        }
      }

      expect(
        offenders,
        isEmpty,
        reason: 'هذه المسارات ستُضاعف البادئة وتعيد 404:\n${offenders.join('\n')}',
      );
    });

    test('كل مسار في طبقة الخدمات يبدأ بشرطة مائلة واحدة', () {
      final servicesDir = Directory('lib/services');
      final offenders = <String>[];
      final callPattern = RegExp(r"""dio\.(get|post|put|patch|delete)\(\s*'([^']*)'""");

      for (final entity in servicesDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = entity.readAsStringSync();
        for (final match in callPattern.allMatches(source)) {
          final path = match.group(2) ?? '';
          if (!path.startsWith('/')) {
            offenders.add('${entity.path}: $path');
          }
        }
      }

      expect(
        offenders,
        isEmpty,
        reason:
            'المسار بلا شرطة يلتصق بالأساس (‎/apipos/...) فيعيد 404:\n'
            '${offenders.join('\n')}',
      );
    });
  });

  group('رسالة الفشل العربية', () {
    final api = ApiClient();

    test('404 بردّ FastAPI الإنجليزي لا يُظهر "Not Found" للمستخدم', () async {
      // هذا هو ردّ FastAPI الحقيقي الذي رصده الاختبار الحيّ:
      // {"success":false,"message":"Not Found"}
      api.dio.httpClientAdapter = _FakeAdapter(
        {'success': false, 'message': 'Not Found'},
        status: 404,
      );

      final status = await AiService.instance.status();

      expect(status.connected, isFalse);
      expect(status.errorMessageAr, isNot(contains('Not Found')));
      expect(status.errorMessageAr, contains('خدمة'));
      // القاعدة الحاكمة: لا نصّ إنجليزي يصل الشاشة.
      expect(
        RegExp(r'[A-Za-z]{3,}').hasMatch(status.errorMessageAr),
        isFalse,
        reason: 'ظهر رمز إنجليزي: ${status.errorMessageAr}',
      );
    });

    test('رسالة الخادم العربية تُعرض كما هي بلا تغيير', () async {
      const detail = 'لم يُعثر على ملف OpenCode لتشغيل الخدمة المحلية.';
      api.dio.httpClientAdapter = _FakeAdapter(
        {
          'success': false,
          'message': detail,
          'data': {'error_message_ar': detail, 'connected': false},
        },
        status: 400,
      );

      final status = await AiService.instance.status();

      expect(status.errorMessageAr, detail);
    });

    test('فشل الاتصال الشبكي يُسمّى بدقّة لا بنصّ عام', () async {
      api.dio.httpClientAdapter = _FakeAdapter(
        {'success': false},
        status: 500,
      );

      final status = await AiService.instance.status();

      expect(status.connected, isFalse);
      expect(RegExp(r'[A-Za-z]{3,}').hasMatch(status.errorMessageAr), isFalse);
    });
  });
}
