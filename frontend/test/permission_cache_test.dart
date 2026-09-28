// اختبارات دلالات ذاكرة الصلاحيات.
//
// الغرض الأساسي: حماية الخلل الذي كاد يمرّ. عند فشل الجلب كان الكود
// يضع _permissionCache = <String>{} (فارغة) بينما الصحيح null
// (غير محمّلة). الفراغ يجعل permissionsLoaded == true، فيسقط
// canPerform إلى hasPermission == false، فتختفي كل الأزرار عن مستخدم
// لم يُخطئ. أما null فتعني "لا نعرف" فتُبقي كل شيء ظاهراً.
//
// ملاحظة مقصودة: hasPermission تبقى fail-closed (null => false)
// لأنها جواب حازم، أما canPerform فهي fail-open لأنها قرار عرض
// فقط، والخادم يبقى مصدر الحقيقة في الحالتين.

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ya_seen_erp_flutter/services/api_client.dart';
import 'package:ya_seen_erp_flutter/utils/error_utils.dart';

/// محوّل HTTP وهمي: يُرجع رداً واحداً لكل الطلبات.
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
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );
  }
}

/// يرمز رد /permissions/me كما يرجعه الخادم.
Object _meBody(List<String> perms, {bool superAdmin = false}) => {
      'success': true,
      'data': {'permissions': perms, 'is_super_admin': superAdmin},
    };

void main() {
  final api = ApiClient();
  _permissionErrorGroup();

  /// يُرجع الحالة إلى "غير محمّلة" بشكل حتمي، بلا الاعتماد على
  /// logout() الذي يحتاج تخزيناً غير متاح في بيئة الاختبار.
  Future<void> resetToUnloaded() async {
    api.dio.httpClientAdapter = _FakeAdapter({'success': false}, status: 500);
    await api.loadMyPermissions();
  }

  setUp(resetToUnloaded);

  test('canPerform fail-opens قبل تحميل الصلاحيات', () {
    expect(api.permissionsLoaded, isFalse);
    expect(api.canPerform('products.delete_product'), isTrue,
        reason: 'قبل التحميل يجب ألا يُخفى شيء');
    expect(api.canPerform('أي.رمز.غير.موجود'), isTrue);
  });

  test('hasPermission تبقى fail-closed قبل التحميل', () {
    expect(api.hasPermission('products.delete_product'), isFalse);
  });

  test('فشل الجلب يُبقي الأزرار ظاهرة (حماية الخلل)', () async {
    api.dio.httpClientAdapter = _FakeAdapter({'success': false}, status: 500);

    final ok = await api.loadMyPermissions();

    expect(ok, isFalse);
    expect(api.permissionsLoaded, isFalse,
        reason: 'الفشل يجب أن يترك الذاكرة null لا فارغة');
    expect(api.canPerform('products.delete_product'), isTrue,
        reason: 'وهذا هو الثابت الذي كاد ينكسر: لا تُخفى أزرار بسبب شبكة');
  });

  test('بعد تحميل ناجح: الممنوح ظاهر وغير الممنوح مخفي', () async {
    api.dio.httpClientAdapter = _FakeAdapter(
      _meBody(['products.delete_product', 'suppliers.delete_supplier']),
    );

    expect(await api.loadMyPermissions(), isTrue);

    expect(api.permissionsLoaded, isTrue);
    expect(api.canPerform('products.delete_product'), isTrue);
    expect(api.canPerform('suppliers.delete_supplier'), isTrue);
    expect(api.canPerform('invoices.delete_invoice'), isFalse);
  });

  test('المدير العام يملك كل الصلاحيات حتى غير المذكورة', () async {
    api.dio.httpClientAdapter =
        _FakeAdapter(_meBody(const [], superAdmin: true));

    expect(await api.loadMyPermissions(), isTrue);

    expect(api.isSuperAdmin, isTrue);
    expect(api.canPerform('رمز.غير.مُعرَّف.أبداً'), isTrue);
  });

  test('الخروج يمسح ذاكرة الصلاحيات', () async {
    api.dio.httpClientAdapter = _FakeAdapter(
      _meBody(['products.delete_product', 'suppliers.delete_supplier']),
    );
    expect(await api.loadMyPermissions(), isTrue);
    expect(api.permissionsLoaded, isTrue);

    // logout() ينظّف الذاكرة قبل لمس التخزين، وFlutterSecureStorage
    // بلا منصة في الاختبار يرمي MissingPluginException. لذلك نُبتلع
    // الخطأ عمداً: المهم هنا أن الذاكرة فُرِّغت، لا نجاح الشبكة.
    // (لو رُتّب التنظيف بعد التخزين، لكان الاختبار يفشل لسبب صحيح.)
    try {
      await api.logout();
    } catch (_) {
      // متوقّع: لا قناة منصة للأمان.
    }

    expect(api.permissionsLoaded, isFalse);
    expect(api.isSuperAdmin, isFalse);
    expect(api.hasPermission('products.delete_product'), isFalse,
        reason: 'صلاحيات المستخدم السابق يجب ألا تنتقل إلى من يليه');
    expect(api.canPerform('products.delete_product'), isTrue,
        reason: 'الذاكرة غير محمّلة = fail-open، لا انعدام صلاحيات');
  });
}

// ---------------------------------------------------------------------------
// 403: الرسالة الموحّدة يجب ألّا تكشف رموز الصلاحيات الداخلية
// ---------------------------------------------------------------------------

void _permissionErrorGroup() {
  group('عرض خطأ 403', () {
    test('يُكتشف من DioException ومن النص الخام', () {
      final dioErr = DioException(
        requestOptions: RequestOptions(path: '/api/x'),
        response: Response<dynamic>(
          requestOptions: RequestOptions(path: '/api/x'),
          statusCode: 403,
        ),
      );
      expect(ErrorUtils.isPermissionDenied(dioErr), isTrue);
      expect(ErrorUtils.isPermissionDenied('HTTP 403 Forbidden'), isTrue);
      expect(ErrorUtils.isPermissionDenied(500), isFalse);
      expect(ErrorUtils.isPermissionDenied('خطأ شبكة'), isFalse);
    });

    test('الرسالة الموحّدة لا تحتوي رموزاً داخلية', () {
      // الخادم كان يسرّب "invoicing.post_invoice" في نص 403، فيصل
      // اسم الصلاحية للمستخدم النهائي. الاسم الداخلي يجب ألّا يتسرّب.
      final leaked = DioException(
        requestOptions: RequestOptions(path: '/api/x'),
        response: Response<dynamic>(
          requestOptions: RequestOptions(path: '/api/x'),
          statusCode: 403,
          data: {'detail': 'Missing permission: invoicing.post_invoice'},
        ),
      );

      final shown = ErrorUtils.sanitize(leaked);

      expect(shown, ErrorUtils.permissionDeniedMessage);
      expect(shown, isNot(contains('invoicing.post_invoice')));
      expect(shown, isNot(contains('settings.')));
      expect(shown, isNot(contains('403')));
    });

    test('ضابط: خطأ غير 403 يُظهر تفاصيله (لئلا يكون الاختبار فارغاً)', () {
      // لو كان sanitize يُرجع الرسالة الموحّدة دائماً لكان الاختبار
      // السابق يمر بلا معنى. هنا نثبت أن مسار 403 هو ما يختصر.
      final notDenied = DioException(
        requestOptions: RequestOptions(path: '/api/x'),
        response: Response<dynamic>(
          requestOptions: RequestOptions(path: '/api/x'),
          statusCode: 404,
          data: {'detail': 'Invoice not found'},
        ),
      );

      expect(ErrorUtils.isPermissionDenied(notDenied), isFalse);
      expect(
          ErrorUtils.sanitize(notDenied),
          isNot(ErrorUtils.permissionDeniedMessage),
          reason: 'خطأ غير 403 يجب أن يمرّ كما هو');
    });
  });
}
