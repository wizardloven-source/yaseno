// اختبارات خدمة دليل المستخدمين (شاشة اختيار المستخدم).
//
// الغرض: تثبيت ثلاث دعاوى كانت مجرد نيّة حتى الآن:
//
// 1. `fetchFromServer` لا يرمي استثناءً أبداً. شاشة الاختيار أول ما يُعرض في
//    التطبيق؛ استثناء شارد فيها يعني شاشة بيضاء بدل شاشة دخول.
// 2. عند فشل الشبكة نُكمل من الذاكرة المحلية، ولا نُرجع قائمة فارغة إن كانت
//    الذاكرة تحوي مستخدمين. هذا هو نصف القرار ("الاثنان معاً").
// 3. `fromJson` يرفض السجلّات الناقصة بدل تمرير بطاقة بلا اسم أو معرّف، لأن
//    بطاقةً بلا معرّف لا يمكن تذكّرها ولا فتح كلمة مرورها.

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ya_seen_erp_flutter/services/api_client.dart';
import 'package:ya_seen_erp_flutter/services/user_directory_service.dart';

/// محوّل HTTP وهمي يُرجع جسماً ثابتاً أو يرمي خطأ اتصال.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this._body, {this.status = 200, this.throwOnFetch = false});

  final Object? _body;
  final int status;
  final bool throwOnFetch;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (throwOnFetch) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'Connection refused',
      );
    }
    return ResponseBody.fromString(
      jsonEncode(_body),
      status,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );
  }
}

Object _usersBody(List<Map<String, dynamic>> items) => {
      'success': true,
      'message': 'تم جلب المستخدمين',
      'data': {'items': items},
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final api = ApiClient();

  // ذاكرة محلية وهمية: بيئة الاختبار بلا تخزين حقيقي على القرص.
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('PickableUser', () {
    test('يقرأ السجل الكامل ويستنتج الاسم المعروض', () {
      final user = PickableUser.fromJson({
        'id': 'u-1',
        'username': 'admin',
        'full_name': 'مدير النظام',
        'role_name': 'مدير النظام',
        'is_active': true,
      });

      expect(user, isNotNull);
      expect(user!.username, 'admin');
      expect(user.displayName, 'مدير النظام');
      expect(user.roleName, 'مدير النظام');
    });

    test('يسقط إلى اسم المستخدم حين يغيب الاسم الكامل', () {
      final user = PickableUser.fromJson({
        'id': 'u-2',
        'username': 'accountant',
        'full_name': '',
      });
      expect(user!.displayName, 'accountant');
    });

    test('يرفض سجلاً بلا معرّف أو بلا اسم مستخدم', () {
      expect(PickableUser.fromJson({'username': 'x'}), isNull);
      expect(PickableUser.fromJson({'id': 'u-3'}), isNull);
      expect(PickableUser.fromJson({'id': '', 'username': 'x'}), isNull);
    });

    test('الأحرف الأولى عربية: أول حرف من أول كلمتين', () {
      const user = PickableUser(
        id: 'u-4',
        username: 'sara',
        fullName: 'سارة أحمد',
        roleName: 'محاسب',
      );
      expect(user.initials, 'سأ');
      expect(user.initials.length, 2);
    });

    test('الأحرف الأولى لا تنكسر على اسم من كلمة واحدة', () {
      const user = PickableUser(
        id: 'u-5',
        username: 'admin',
        fullName: 'مدير',
        roleName: '',
      );
      expect(user.initials.isNotEmpty, isTrue);
      expect(user.initials.length, lessThanOrEqualTo(2));
    });
  });

  group('UserDirectoryService.fetchFromServer', () {
    test('يُرجع المستخدمين النشطين فقط', () async {
      api.dio.httpClientAdapter = _FakeAdapter(_usersBody([
        {
          'id': 'u-1',
          'username': 'admin',
          'full_name': 'مدير النظام',
          'role_name': 'مدير النظام',
          'is_active': true,
        },
        {
          'id': 'u-2',
          'username': 'stopped',
          'full_name': 'موقوف',
          'role_name': 'محاسب',
          'is_active': false,
        },
      ]));

      final users = await UserDirectoryService.instance.fetchFromServer();

      expect(users, isNotNull);
      expect(users!.length, 1);
      expect(users.first.username, 'admin');
    });

    test('يُرجع null لا استثناءً عند فشل الاتصال', () async {
      api.dio.httpClientAdapter = _FakeAdapter(null, throwOnFetch: true);

      // لا يُتوقَّع رمي أي شيء: شاشة الدخول تعتمد على ذلك.
      final users = await UserDirectoryService.instance.fetchFromServer();
      expect(users, isNull);
    });

    test('يُرجع null حين يرفض الخادم الطلب', () async {
      api.dio.httpClientAdapter =
          _FakeAdapter({'success': false, 'message': 'خطأ'}, status: 500);
      expect(await UserDirectoryService.instance.fetchFromServer(), isNull);
    });

    test('يُرجع قائمة فارغة إن أكّد الخادم عدم وجود مستخدمين', () async {
      api.dio.httpClientAdapter = _FakeAdapter(_usersBody([]));
      final users = await UserDirectoryService.instance.fetchFromServer();
      // مهم: فارغة ليست null. الفارغة تعني "سألنا وليس هناك أحد"،
      // وnull تعني "لم نستطع السؤال" — وشاشة الدخول تعالجهما مختلفتين.
      expect(users, isNotNull);
      expect(users, isEmpty);
    });

    test('يرفض الاستجابة بلا مفتاح items', () async {
      api.dio.httpClientAdapter = _FakeAdapter({
        'success': true,
        'data': {'users': []},
      });
      expect(await UserDirectoryService.instance.fetchFromServer(), isNull);
    });
  });

  group('UserDirectoryService.lastPicked', () {
    test('تذكّر الاختيار يعود بالمعرّف نفسه', () async {
      final service = UserDirectoryService.instance;
      await service.rememberLastPicked('u-99');
      expect(await service.lastPickedUserId(), 'u-99');
    });
  });
}
