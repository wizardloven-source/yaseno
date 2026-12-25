// lib/services/api_client.dart
import 'package:dio/dio.dart';
import 'package:logger/logger.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'dart:async';

class ApiClient {
  static final ApiClient _instance = ApiClient._internal();
  factory ApiClient() => _instance;
  
  late Dio _dio;
  final Logger _logger = Logger();
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  
  static const String _envBaseUrl = String.fromEnvironment('API_BASE_URL');

  static String get _defaultBaseUrl {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return 'http://10.0.2.2:8000/api';
    }
    return 'http://127.0.0.1:8000/api';
  }

  static String get baseUrl {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return 'http://10.0.2.2:8000/api';
    }
    return 'http://127.0.0.1:8000/api';
  }

  final String _baseUrl = _envBaseUrl.isNotEmpty ? _envBaseUrl : _defaultBaseUrl;
  String? _accessToken;
  String? _refreshToken;
  Completer<void>? _refreshMutex;

  // ---------------------------------------------------------------------------
  // ذاكرة الصلاحيات للمستخدم الحالي (GET /permissions/me)
  //
  // تُستخدم لتعطيل/إخفاء الأزرار قبل إرسال الطلب، بدل انتظار 403.
  // يجب تصفيرها عند الخروج، وإلا ورث المستخدم التالي صلاحيات سابقه داخل
  // الواجهة -- باب مغلق في الخادم لكنه مفتوح على الشاشة.
  // ---------------------------------------------------------------------------
  Set<String>? _permissionCache;
  bool? _isSuperAdminCache;
  
  ApiClient._internal() {
    _dio = Dio(BaseOptions(
      baseUrl: _baseUrl,
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 30),
      headers: {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      },
    ));
    
    // Interceptor لإضافة Token
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (_accessToken != null) {
            options.headers['Authorization'] = 'Bearer $_accessToken';
          }
          return handler.next(options);
        },
        onResponse: (response, handler) {
          if (response.data is Map && response.data['success'] == false) {
            final msg = response.data['message'] ?? 'Request failed';
            final errors = response.data['errors'];
            final detail = errors is List && errors.isNotEmpty ? ': ${errors.join(", ")}' : '';
            return handler.reject(DioException(
              requestOptions: response.requestOptions,
              response: response,
              type: DioExceptionType.badResponse,
              message: '$msg$detail',
            ));
          }
          return handler.next(response);
        },
        onError: (DioException e, handler) async {
          if (e.response?.statusCode == 401 && !e.requestOptions.path.contains('/auth/')) {
            // محاولة تحديث Token مع mutex لمنع التحديث المتزامن
            if (_refreshMutex != null) {
              try {
                await _refreshMutex!.future;
                final options = e.requestOptions;
                options.headers['Authorization'] = 'Bearer $_accessToken';
                final retryResponse = await _dio.fetch(options);
                return handler.resolve(retryResponse);
              } catch (err) {
                return handler.next(e);
              }
            }
            _refreshMutex = Completer<void>();
            try {
              await _refreshTokenCall();
              _refreshMutex!.complete();
              _refreshMutex = null;
              final options = e.requestOptions;
              options.headers['Authorization'] = 'Bearer $_accessToken';
              final retryResponse = await _dio.fetch(options);
              return handler.resolve(retryResponse);
            } catch (err) {
              _refreshMutex!.completeError(err);
              _refreshMutex = null;
              await logout();
              return handler.next(e);
            }
          }
          return handler.next(e);
        },
      ),
    );
  }
  
  Future<void> init() async {
    await _loadTokens();
  }
  
  Future<void> _loadTokens() async {
    _accessToken = await _storage.read(key: 'access_token');
    _refreshToken = await _storage.read(key: 'refresh_token');
  }
  
  Future<void> _saveTokens(String accessToken, String refreshToken) async {
    _accessToken = accessToken;
    _refreshToken = refreshToken;
    await _storage.write(key: 'access_token', value: accessToken);
    await _storage.write(key: 'refresh_token', value: refreshToken);
  }
  
  // =========================================================================
  // Authentication
  // =========================================================================
  
  Future<Map<String, dynamic>> login(String username, String password, {bool rememberMe = false}) async {
    try {
      final response = await _dio.post('/auth/login', data: {
        'username': username,
        'password': password,
        'remember_me': rememberMe,
      });
      
      if (response.statusCode == 200 && response.data['access_token'] != null) {
        await _saveTokens(
          response.data['access_token'],
          response.data['refresh_token'],
        );
        
        return {
          'success': true,
          'user': response.data['user'],
          'message': 'تم تسجيل الدخول بنجاح',
        };
      } else {
        throw Exception(response.data['detail'] ?? 'فشل تسجيل الدخول');
      }
    } on DioException catch (e) {
      throw Exception(e.response?.data['detail'] ?? 'خطأ في الاتصال');
    }
  }
  
  Future<void> logout() async {
    try {
      if (_accessToken != null) {
        await _dio.post('/auth/logout');
      }
    } catch (e) {
      _logger.e('Logout error: $e');
    } finally {
      _accessToken = null;
      _refreshToken = null;
      _permissionCache = null;
      _isSuperAdminCache = null;
      await _storage.delete(key: 'access_token');
      await _storage.delete(key: 'refresh_token');
    }
  }
  
  Future<void> _refreshTokenCall() async {
    if (_refreshToken == null) {
      throw Exception('No refresh token available');
    }
    
    try {
      final response = await _dio.post('/auth/refresh', data: {
        'token': _refreshToken,
      });
      
      if (response.statusCode == 200 && response.data['access_token'] != null) {
        _accessToken = response.data['access_token'];
        _refreshToken = response.data['refresh_token'];
        await _storage.write(key: 'access_token', value: _accessToken);
        await _storage.write(key: 'refresh_token', value: _refreshToken);
      } else {
        throw Exception('Failed to refresh token');
      }
    } on DioException {
      await logout();
      throw Exception('Session expired');
    }
  }
  
  Future<Map<String, dynamic>?> getCurrentUser() async {
    try {
      final response = await _dio.get('/auth/me');
      return response.data;
    } on DioException {
      return null;
    }
  }
  
  Future<void> changePassword(String oldPassword, String newPassword) async {
    try {
      await _dio.post('/auth/change-password', data: {
        'old_password': oldPassword,
        'new_password': newPassword,
      });
    } on DioException catch (e) {
      throw Exception(e.response?.data['detail'] ?? 'فشل تغيير كلمة المرور');
    }
  }
  
  bool get isAuthenticated => _accessToken != null;

  // =========================================================================
  // Current user's permissions
  // =========================================================================

  /// يجلب صلاحيات المستخدم الحالي مرة واحدة ويخزّنها.
  ///
  /// استدعِها بعد تسجيل الدخول، أو عند تغيّر الدور من شاشة الأدوار، حتى
  /// تنعكس التغييرات على الأزرار دون إعادة تشغيل التطبيق.
  Future<bool> loadMyPermissions() async {
    try {
      final response = await _dio.get('/permissions/me');
      final body = response.data;
      if (body is Map && body['success'] == true) {
        final data = body['data'];
        if (data is Map) {
          final list = data['permissions'];
          _permissionCache = list is List
              ? list.map((e) => e.toString()).toSet()
              : <String>{};
          _isSuperAdminCache = data['is_super_admin'] == true;
          return true;
        }
      }
    } on DioException catch (e) {
      _logger.e('loadMyPermissions failed: ${e.response?.statusCode}');
    }
    // عند الفشل: نترك الذاكرة **غير محمّلة** (null) لا فارغة.
    //
    // الفارق جوهري: null يعني permissionsLoaded == false، فيرى canPerform
    // أن التطبيق لا يعرف، ويُبقي كل شيء ظاهراً (fail-open للعرض).
    // أمّا <String>{} الفارغة فتعني Loaded==true، فيسقط canPerform إلى
    // hasPermission == false فيختفي كل إجراء من الواجهة.
    //
    // hasPermission نفسه يبقى fail-closed (يرجع false عند null) لأن مَن
    // يسألها يريد جواباً حازماً. والخادم يبقى الحاكم دائماً.
    _permissionCache = null;
    _isSuperAdminCache = null;
    return false;
  }

  /// هل يملك المستخدم الحالي هذه الصلاحية؟
  ///
  /// فحص سريع للعرض فقط؛ الخادم يبقى مصدر الحقيقة. قبل استدعاء
  /// [loadMyPermissions] يُرجع false لكل شيء عدا المدير العام.
  bool hasPermission(String code) {
    if (_isSuperAdminCache == true) return true;
    return _permissionCache?.contains(code) ?? false;
  }

  bool get isSuperAdmin => _isSuperAdminCache == true;

  bool get permissionsLoaded => _permissionCache != null;

  /// هل يُعرض الإجراء لهذا المستخدم؟
  ///
  /// عن قصد عكسي لفحص الخادم: الخادم **fail-closed** (يمنع عند غياب
  /// الصلاحية)، أما الواجهة **fail-open**: إن لم تُحمَّل الصلاحيات بعد
  /// (مستخدم جديد، فشل شبكة) نُبقي الزر ظاهراً.
  ///
  /// السبب: إخفاء الزر عند عدم اليقين يحجب وظيفة شرعية عن مستخدم لم
  /// يُخطئ، ويبدو كعطل في التطبيق. والخادم يبقى الحاكم: إن ضُغط الزر
  /// فسيُرفض بـ403 مع رسالة واضحة. أما الإخفاء المؤكد فيجب أن يكون
  /// مبنياً على معرفة اليقين بأن الصلاحية غائبة.
  bool canPerform(String code) {
    if (!permissionsLoaded) return true;   // غير محمّل = لا نخفي شيئاً
    return hasPermission(code);
  }

  Dio get dio => _dio;
  
  // =========================================================================
  // Journal Entries
  // =========================================================================
  
  Future<Map<String, dynamic>> getJournalEntries({
    int limit = 100,
    int offset = 0,
    bool? isPosted,
    DateTime? fromDate,
    DateTime? toDate,
  }) async {
    try {
      final queryParams = {
        'limit': limit,
        'offset': offset,
        if (isPosted != null) 'is_posted': isPosted,
        if (fromDate != null) 'from_date': fromDate.toIso8601String().split('T')[0],
        if (toDate != null) 'to_date': toDate.toIso8601String().split('T')[0],
      };
      
      final response = await _dio.get('/journal-entries', queryParameters: queryParams);
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل جلب القيود');
    }
  }
  
  Future<Map<String, dynamic>> getJournalEntry(String entryId) async {
    try {
      final response = await _dio.get('/journal-entries/$entryId');
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل جلب القيد');
    }
  }
  
  Future<Map<String, dynamic>> createJournalEntry({
    required DateTime date,
    required String description,
    required List<Map<String, dynamic>> lines,
    String? transactionType,

  }) async {
    try {
      final response = await _dio.post('/journal-entries', data: {
        'date': date.toIso8601String().split('T')[0],
        'description': description,
        'lines': lines,
        if (transactionType != null) 'transaction_type': transactionType,
      // Removed in 0.2: the server has no notes column and no entity field, so
      // Pydantic dropped it silently. Sending it was a lie to the caller.
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل إنشاء القيد');
    }
  }
  
  Future<Map<String, dynamic>> postJournalEntry(String entryId) async {
    try {
      final response = await _dio.post('/journal-entries/$entryId/post');
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل ترحيل القيد');
    }
  }
  
  Future<Map<String, dynamic>> reverseJournalEntry(String entryId, String reason) async {
    try {
      final response = await _dio.post(
        '/journal-entries/$entryId/reverse',
        queryParameters: {'reason': reason},
      );
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل عكس القيد');
    }
  }
  
  // =========================================================================
  // Accounts
  // =========================================================================
  
  Future<List<Map<String, dynamic>>> getAccounts({
    String? accountType,
    bool includeInactive = false,
  }) async {
    try {
      final response = await _dio.get('/accounts', queryParameters: {
        if (accountType != null) 'account_type': accountType,
        'include_inactive': includeInactive,
      });
      
      return List<Map<String, dynamic>>.from(response.data['data']?['accounts'] ?? []);
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل جلب الحسابات');
    }
  }
  
  Future<Map<String, dynamic>> createAccount({
    required String code,
    required String name,
    required String accountType,
    String? parentCode,
    String? description,
    String currency = 'USD',
    bool isActive = true,
  }) async {
    try {
      final response = await _dio.post('/accounts', data: {
        'code': code,
        'name': name,
        'account_type': accountType,
        if (parentCode != null) 'parent_code': parentCode,
        if (description != null) 'description': description,
        'currency': currency,
        'is_active': isActive,
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل إنشاء الحساب');
    }
  }
  
  // =========================================================================
  // Customers
  // =========================================================================
  
  Future<Map<String, dynamic>> getCustomers({
    int limit = 100,
    int offset = 0,
    String? status,
  }) async {
    try {
      final response = await _dio.get('/customers', queryParameters: {
        'limit': limit,
        'offset': offset,
        if (status != null) 'status': status,
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل جلب العملاء');
    }
  }
  
  Future<Map<String, dynamic>> createCustomer({
    required String code,
    required String name,
    String? email,
    String? phone,
    String? mobile,
    String? street,
    String? city,
    String country = 'LB',
    String? taxNumber,
    double creditLimit = 0,
    String currency = 'USD',
    String? notes,
  }) async {
    try {
      final response = await _dio.post('/customers', data: {
        'code': code,
        'name': name,
        if (email != null) 'email': email,
        if (phone != null) 'phone': phone,
        if (mobile != null) 'mobile': mobile,
        if (street != null) 'street': street,
        if (city != null) 'city': city,
        'country': country,
        if (taxNumber != null) 'tax_number': taxNumber,
        'credit_limit': creditLimit,
        'currency': currency,
        if (notes != null) 'notes': notes,
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل إنشاء العميل');
    }
  }
  
  // =========================================================================
  // Invoices
  // =========================================================================
  
  Future<Map<String, dynamic>> getInvoices({
    int limit = 100,
    int offset = 0,
    String? status,
  }) async {
    try {
      final response = await _dio.get('/invoices', queryParameters: {
        'limit': limit,
        'offset': offset,
        if (status != null) 'status': status,
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل جلب الفواتير');
    }
  }
  
  Future<Map<String, dynamic>> createInvoice({
    required String customerId,
    required String customerName,
    String currency = 'USD',
    String paymentType = 'cash',
    String? siteId,
    String? siteName,
    required List<Map<String, dynamic>> lines,
    String? notes,
  }) async {
    try {
      final response = await _dio.post('/invoices', data: {
        'customer_id': customerId,
        'customer_name': customerName,
        'currency': currency,
        'payment_type': paymentType,
        if (siteId != null) 'site_id': siteId,
        if (siteName != null) 'site_name': siteName,
        'lines': lines,
        if (notes != null) 'notes': notes,
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل إنشاء الفاتورة');
    }
  }

  /// ترحيل الفاتورة — ينشئ قيد اليومية عبر PostingEngine.
  /// يطابق `POST /api/invoices/{invoice_id}/post`.
  Future<Map<String, dynamic>> postInvoice(String invoiceId) async {
    try {
      final response = await _dio.post('/invoices/$invoiceId/post');
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل ترحيل الفاتورة');
    }
  }

  /// إضافة سطر لفاتورة قائمة.
  Future<Map<String, dynamic>> addInvoiceLine(
    String invoiceId,
    Map<String, dynamic> line,
  ) async {
    try {
      final response = await _dio.post('/invoices/$invoiceId/lines', data: line);
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل إضافة السطر');
    }
  }

  // =========================================================================
  // Payments
  // =========================================================================
  
  Future<Map<String, dynamic>> getPayments({
    int limit = 100,
    int offset = 0,
    String? status,
    String? paymentMethod,
  }) async {
    try {
      final response = await _dio.get('/payments', queryParameters: {
        'limit': limit,
        'offset': offset,
        if (status != null) 'status': status,
        if (paymentMethod != null) 'payment_method': paymentMethod,
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل جلب الدفعات');
    }
  }
  
  Future<Map<String, dynamic>> createPayment({
    required String paymentType,
    required String paymentMethod,
    required double amount,
    String currency = 'USD',
    required String fundId,
    String? customerId,
    String? supplierId,
    String? invoiceId,
    String? description,
    DateTime? dueDate,
  }) async {
    try {
      final response = await _dio.post('/payments', data: {
        'payment_type': paymentType,
        'payment_method': paymentMethod,
        'amount': amount,
        'currency': currency,
        'fund_id': fundId,
        if (customerId != null) 'customer_id': customerId,
        if (supplierId != null) 'supplier_id': supplierId,
        if (invoiceId != null) 'invoice_id': invoiceId,
        if (description != null) 'description': description,
        if (dueDate != null) 'due_date': dueDate.toIso8601String().split('T')[0],
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل إنشاء الدفعة');
    }
  }
  
  Future<Map<String, dynamic>> completePayment(String paymentId) async {
    try {
      final response = await _dio.post('/payments/$paymentId/complete');
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل إكمال الدفعة');
    }
  }

  /// إرسال دفعة مسودة للموافقة.
  /// يطابق `POST /api/payments/{payment_id}/submit`.
  Future<Map<String, dynamic>> submitPayment(String paymentId) async {
    try {
      final response = await _dio.post('/payments/$paymentId/submit');
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل إرسال الدفعة');
    }
  }

  /// ربط دفعة بفاتورة (يُنشئ payment_line).
  /// يطابق `POST /api/payments/{payment_id}/allocate`.
  Future<Map<String, dynamic>> allocatePayment(
    String paymentId,
    Map<String, dynamic> allocation,
  ) async {
    try {
      final response =
          await _dio.post('/payments/$paymentId/allocate', data: allocation);
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل ربط الدفعة بالفاتورة');
    }
  }

  /// تحديث دفعة قائمة (DRAFT/PENDING فقط).
  Future<Map<String, dynamic>> updatePayment(
    String paymentId,
    Map<String, dynamic> data,
  ) async {
    try {
      final response = await _dio.put('/payments/$paymentId', data: data);
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل تحديث الدفعة');
    }
  }
  
  // =========================================================================
  // Funds
  // =========================================================================
  
  Future<Map<String, dynamic>> getFunds({
    int limit = 100,
    int offset = 0,
    bool includeInactive = false,
  }) async {
    try {
      final response = await _dio.get('/funds', queryParameters: {
        'limit': limit,
        'offset': offset,
        'include_inactive': includeInactive,
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل جلب الصناديق');
    }
  }
  
  // =========================================================================
  // Products
  // =========================================================================
  
  Future<Map<String, dynamic>> getProducts({
    int limit = 100,
    int offset = 0,
    bool includeInactive = false,
    String? category,
  }) async {
    try {
      final response = await _dio.get('/products', queryParameters: {
        'limit': limit,
        'offset': offset,
        'include_inactive': includeInactive,
        if (category != null) 'category': category,
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل جلب المنتجات');
    }
  }
  
  // =========================================================================
  // Suppliers
  // =========================================================================
  
  Future<Map<String, dynamic>> getSuppliers({
    int limit = 100,
    int offset = 0,
    String? status,
  }) async {
    try {
      final response = await _dio.get('/suppliers', queryParameters: {
        'limit': limit,
        'offset': offset,
        if (status != null) 'status': status,
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل جلب الموردين');
    }
  }
  
  // =========================================================================
  // Purchase Orders
  // =========================================================================
  
  Future<Map<String, dynamic>> getPurchaseOrders({
    int limit = 100,
    int offset = 0,
    String? status,
  }) async {
    try {
      final response = await _dio.get('/purchase-orders', queryParameters: {
        'limit': limit,
        'offset': offset,
        if (status != null) 'status': status,
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل جلب أوامر الشراء');
    }
  }
  
  // =========================================================================
  // Reports
  // =========================================================================
  
  Future<Map<String, dynamic>> getTrialBalance({
    required DateTime asOfDate,
    bool includeZeroBalance = false,
    String currency = 'USD',
  }) async {
    try {
      final response = await _dio.get('/reports/trial-balance', queryParameters: {
        'as_of_date': asOfDate.toIso8601String().split('T')[0],
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل توليد ميزان المراجعة');
    }
  }
  
  Future<Map<String, dynamic>> getIncomeStatement({
    required DateTime startDate,
    required DateTime endDate,
    String currency = 'USD',
  }) async {
    try {
      final response = await _dio.post('/reports/income-statement', data: {
        'period_start': startDate.toIso8601String().split('T')[0],
        'period_end': endDate.toIso8601String().split('T')[0],
        'currency': currency,
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل توليد قائمة الدخل');
    }
  }
  
  Future<Map<String, dynamic>> getBalanceSheet({
    required DateTime asOfDate,
    String currency = 'USD',
  }) async {
    try {
      final response = await _dio.post('/reports/balance-sheet', data: {
        'as_of_date': asOfDate.toIso8601String().split('T')[0],
        'currency': currency,
      });
      
      return response.data;
    } on DioException catch (e) {
      throw Exception(e.response?.data['message'] ?? 'فشل توليد الميزانية العمومية');
    }
  }
  
  // =========================================================================
  // Health Check
  // =========================================================================
  
  Future<bool> checkHealth() async {
    try {
      final response = await _dio.get('/health');
      return response.statusCode == 200 && response.data['success'] == true;
    } catch (e) {
      return false;
    }
  }
  
  Future<bool> checkDatabaseHealth() async {
    try {
      final response = await _dio.get('/health/db');
      return response.statusCode == 200 && response.data['success'] == true;
    } catch (e) {
      return false;
    }
  }

  // =========================================================================
  // التهيئة الأولى (Setup) — تعمل قبل وجود أي حساب
  // =========================================================================

  /// حالة التهيئة. تُرجع null عند تعذّر الوصول إلى الخادم (لا تنشئ
  /// حساباً ولا تفترض «جاهز»).
  Future<Map<String, dynamic>?> fetchSetupStatus() async {
    final probe = await probeSetupStatus();
    return probe.data;
  }

  /// فحص جاهزية النظام مع **سبب الفشل** بدل null أعمى.
  ///
  /// شاشة البداية تحتاج أن تقول للمستخدم *لماذا* لم يجهز النظام بعد:
  /// «الخادم لم يبدأ» يختلف عن «قاعدة البيانات تُجهَّز» يختلف عن
  /// «الطلبات كثيرة جداً». الـ null القديم كان يمحو الفرق كله فيظهر
  /// تأخير عام لا يُشخّص.
  ///
  /// المهلة قصيرة عمداً (ثانيتان) لأن هذا فحص استطلاعي يتكرّر — أي مهلة
  /// أطول من ذلك تُجمّد الاستطلاع وتُوهم بالتأخير.
  Future<SetupProbe> probeSetupStatus() async {
    try {
      final response = await _dio.get(
        '/setup/status',
        options: Options(
          receiveTimeout: const Duration(seconds: 2),
          sendTimeout: const Duration(seconds: 2),
        ),
      );
      if (response.statusCode == 200 && response.data['success'] == true) {
        final raw = response.data['data'];
        if (raw is Map) {
          return SetupProbe(data: Map<String, dynamic>.from(raw));
        }
        return const SetupProbe(failure: SetupProbeFailure.serverStarting);
      }
      return const SetupProbe(failure: SetupProbeFailure.serverStarting);
    } on DioException catch (e) {
      final int? code = e.response?.statusCode;
      if (code == 429) {
        // الخادم حيّ لكنه يرفض الطلبات المتقاربة: ليس فشلاً — نُبطئ فقط.
        return const SetupProbe(failure: SetupProbeFailure.throttled);
      }
      if (code == 503 || code == 502 || code == 504) {
        return const SetupProbe(failure: SetupProbeFailure.serverStarting);
      }
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        return const SetupProbe(failure: SetupProbeFailure.serverStarting);
      }
      return const SetupProbe(failure: SetupProbeFailure.unreachable);
    } catch (_) {
      return const SetupProbe(failure: SetupProbeFailure.unreachable);
    }
  }

  /// تنفيذ التهيئة الأولى: المنشأة + العملة + المدير الأول.
  Future<Map<String, dynamic>> bootstrapSetup({
    required String companyName,
    required String adminUsername,
    required String adminFullName,
    required String adminPassword,
    String baseCurrency = 'USD',
    String beneficiaryLabel = '',
    String address = '',
    String city = '',
    String country = '',
    String phone = '',
    String email = '',
    String adminEmail = '',
  }) async {
    final response = await _dio.post('/setup/bootstrap', data: {
      'company': {
        'name': companyName,
        'beneficiary_label': beneficiaryLabel,
        'base_currency': baseCurrency,
        'address': address,
        'city': city,
        'country': country,
        'phone': phone,
        'email': email,
      },
      'admin': {
        'username': adminUsername,
        'full_name': adminFullName,
        'email': adminEmail,
        'password': adminPassword,
      },
    });
    final data = response.data;
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  // =========================================================================
  // معالج التهيئة المتدرّج (بعد إنشاء المدير) — يحتاج توكن إداري
  // =========================================================================

  /// حالة المعالج كاملة: هل أُتمّ؟ ما الخطوة التالية؟ ما الإعدادات المحفوظة؟
  ///
  /// تُرجع `null` عند تعذّر القراءة بدل حالة مخترعة: شاشة المعالج تفضّل
  /// إظهار «تعذّر التحميل» على فتح خطوة تُعيد كتابة إعدادات صحيحة.
  Future<Map<String, dynamic>?> fetchWizardState() async {
    try {
      final response = await _dio.get('/setup/wizard');
      if (response.statusCode == 200 && response.data['success'] == true) {
        final raw = response.data['data'];
        if (raw is Map) return Map<String, dynamic>.from(raw);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// حفظ سياسة رؤية المستخدمين. تُرجع `true` عند النجاح فقط.
  Future<bool> saveVisibilityPolicy(Map<String, bool> policy) async {
    try {
      final response = await _dio.post('/setup/wizard/visibility', data: policy);
      return response.statusCode == 200 && response.data['success'] == true;
    } catch (_) {
      return false;
    }
  }

  /// حفظ ربط مزوّد الذكاء الاصطناعي.
  ///
  /// المفتاح يُرسل مرة واحدة ويُخزَّن مشفّراً على الخادم؛ لا يُعاد إلينا
  /// أبداً، ولذلك لا يوجد مقابل له في أي استجابة. القيمة الفارغة تعني
  /// «لا تغيير»، و`clearKey` يعني «احذف المفتاح المحفوظ».
  Future<bool> saveAiProviderConfig({
    required String providerId,
    String baseUrl = '',
    String model = '',
    double timeout = 60,
    bool enabled = false,
    String fallbackProviderId = '',
    String apiKey = '',
    bool clearKey = false,
  }) async {
    try {
      final response = await _dio.post('/setup/wizard/ai', data: {
        'provider_id': providerId,
        'base_url': baseUrl,
        'model': model,
        'timeout': timeout,
        'enabled': enabled,
        'fallback_provider_id': fallbackProviderId,
        'api_key': apiKey,
        'clear_key': clearKey,
      });
      return response.statusCode == 200 && response.data['success'] == true;
    } catch (_) {
      return false;
    }
  }

  /// «اختبار الاتصال» — بلا أثر جانبي: لا يحفظ ما اختُبر.
  ///
  /// تُرجع `{connected: bool, message: String, providerId: String}`؛
  /// الفشل الشبكي يصل كـ`connected=false` مع رسالة، لا كاستثناء.
  Future<Map<String, dynamic>> testAiProvider({
    required String providerId,
    String baseUrl = '',
    String model = '',
    double timeout = 60,
    String fallbackProviderId = '',
  }) async {
    try {
      final response = await _dio.post(
        '/setup/wizard/ai/test',
        data: {
          'provider_id': providerId,
          'base_url': baseUrl,
          'model': model,
          'timeout': timeout,
          'enabled': true,
          'fallback_provider_id': fallbackProviderId,
        },
        options: Options(
          // الفحص قد ينتظر مزوّداً بعيداً بطيئاً؛ مهلة الإرسال الافتراضية
          // في `_dio` أقصر من أن تحتمل ذلك.
          receiveTimeout: const Duration(seconds: 40),
          sendTimeout: const Duration(seconds: 25),
        ),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data as Map)
          : <String, dynamic>{};
      final payload = data['data'] is Map
          ? Map<String, dynamic>.from(data['data'] as Map)
          : <String, dynamic>{};
      return {
        'connected': payload['connected'] == true,
        'message': '${data['message'] ?? ''}',
        'providerId': '${payload['provider_id'] ?? providerId}',
        'errorReason': '${payload['error_reason'] ?? ''}',
      };
    } catch (e) {
      return {
        'connected': false,
        'message': 'تعذّر تنفيذ الاختبار. تحقّق من الاتصال ثم أعد المحاولة.',
        'providerId': providerId,
        'errorReason': 'transport',
      };
    }
  }

  /// إتمام المعالج وحفظ تخطيطات المخرجات — العلامة تُحفظ على الخادم.
  Future<bool> completeSetupWizard({
    String invoiceLayoutId = 'A4',
    String reportLayoutId = 'A4',
    List<String> skippedSteps = const [],
  }) async {
    try {
      final response = await _dio.post('/setup/wizard/complete', data: {
        'invoice_layout_id': invoiceLayoutId,
        'report_layout_id': reportLayoutId,
        'skipped_steps': skippedSteps,
      });
      return response.statusCode == 200 && response.data['success'] == true;
    } catch (_) {
      return false;
    }
  }
}

/// سبب تعذّر معرفة حالة النظام — يُترجم في الواجهة إلى جملة عربية مفهومة.
enum SetupProbeFailure {
  /// تعذّر الوصول إلى الخادم إطلاقاً (لم يبدأ، أو المنفذ مغلق).
  unreachable,

  /// الخادم يستجيب لكنه ما زال يفتح قاعدته/جداوله.
  serverStarting,

  /// الخادم حيّ لكنه يرفض الطلبات المتقاربة — ننتظر ونعيد، ليس عطلاً.
  throttled,
}

/// نوع رفض `/setup/bootstrap` كما يعلنه الخادم في ترويسة الاستجابة.
///
/// نقرأ الرمز لا نصّ الرسالة: النصّ العربي عرضٌ يتغيّر، والرمز تعاقد.
enum SetupRejection {
  /// التهيئة تمّت سابقاً — الوجهة: شاشة الدخول.
  locked,

  /// يوجد مستخدمون نشطون — الوجهة: شاشة الدخول.
  hasUsers,

  /// اسم المستخدم محجوز — خطأ إدخال: يبقى المستخدم في المعالج.
  usernameTaken,

  /// النظام لم يكمل تجهيزه بعد — إعادة المحاولة.
  notReady,

  /// رفض آخر أو تعذّر قراءة الرمز.
  unknown,
}

/// استخراج نوع الرفض من خطأ Dio (أو أي خطأ) بلا مطابقة نصوص عربية.
SetupRejection readSetupRejection(Object error) {
  final int? code = error is DioException ? error.response?.statusCode : null;
  if (code != 409) return SetupRejection.unknown;
  final headers = error is DioException ? error.response?.headers : null;
  final raw = headers?.value('x-setup-reason')?.trim().toLowerCase() ?? '';
  switch (raw) {
    case 'setup_locked':
      return SetupRejection.locked;
    case 'has_users':
      return SetupRejection.hasUsers;
    case 'username_taken':
      return SetupRejection.usernameTaken;
    case 'not_ready':
      return SetupRejection.notReady;
  }
  return SetupRejection.unknown;
}

/// نتيجة فحص الجاهزية: إمّا بيانات الحالة، أو سبب واضح للفشل.
class SetupProbe {
  const SetupProbe({this.data, this.failure});

  /// بيانات `/api/setup/status` عند النجاح.
  final Map<String, dynamic>? data;

  /// سبب الفشل عند عدم النجاح.
  final SetupProbeFailure? failure;

  bool get ok => data != null;

  /// النظام جاهز فعلاً (قاعدة البيانات مفتوحة والجداول موجودة).
  bool get dbReady => data?['db_ready'] == true;

  /// يحتاج معالج البداية (لا مستخدم نشط بعد).
  bool get needsSetup => data?['needs_setup'] == true;

  /// مرحلة التجهيز 0..3.
  int get stage {
    final raw = data?['stage'];
    final value = raw is int ? raw : int.tryParse('$raw') ?? 0;
    return value.clamp(0, 3);
  }

  /// عدد المستخدمين النشطين — يحدّد الوجهة بعد الجاهزية.
  int get activeUsers {
    final raw = data?['active_users'];
    return raw is int ? raw : int.tryParse('$raw') ?? 0;
  }

  /// سبب داخلي من الخادم (ready / starting / tables / database).
  String get reason => '${data?['reason'] ?? ''}';

  /// هل انتهى كل شيء؟ (قاعدة جاهزة + تمييز المعالج)
  bool get ready => ok && dbReady;

  /// هل تأكّد عدّ المستخدمين فعلاً؟
  ///
  /// `false` تعني «تعذّر العدّ» لا «صفر مستخدمين». الفرق جوهري: بلا هذا
  /// الحقل كان أي إخفاق في فحوص الحالة يُقرأ كصفر مستخدمين، فيظهر معالج
  /// الإعداد الأولي فوق منشأة قائمة فيها مستخدمون وبيانات.
  bool get usersKnown => data?['users_known'] == true;

  /// التهيئة مقفلة: تمّت سابقاً ولا تتكرّر مطلقاً.
  bool get locked => data?['locked'] == true;

  /// جرت تهيئة سابقة — أي مستخدم (ولو معطَّلاً) أو بيانات منشأة.
  bool get configured => data?['configured'] == true;

  /// النظام معدّ ويجب أن يذهب المستخدم إلى شاشة الدخول.
  ///
  /// الشرط ليس «يوجد مستخدم» فقط: نظام قُفلت تهيئته، أو فيه مستخدمون
  /// معطّلون، أو فيه بيانات منشأة، هو نظام عامل — والمعالج فوقه عيب خطير.
  bool get configuredForLogin =>
      ok && dbReady && (locked || configured || !usersKnown || activeUsers > 0);

  /// حالة غامضة: القاعدة تعمل لكن لا يمكن الجزم بأن النظام جديد تماماً.
  ///
  /// الخيار الآمن هنا هو إتاحة إعادة الفحص أو الانتقال إلى تسجيل الدخول،
  /// لا فتح معالج يكتب فوق بيانات قائمة.
  bool get undetermined => ok && dbReady && !needsSetup && !configuredForLogin;

  /// الفشل المؤقت لا يستحق إظهار زر «تعذّر» — نُبطئ ونعيد المحاولة صامتين.
  ///
  /// تنبيه: `ok && !dbReady` كان يُعدّ مؤقتاً، فيُعيد الاستطلاع بلا نهاية
  /// حتى لو عاد الخادم بحالة ثابتة لا تتغيّر. الحالة الثابتة تُعرض الآن
  /// للمستخدم بخياراتها بدل انتظار أبدي لا ينتهي.
  bool get transient =>
      failure == SetupProbeFailure.throttled ||
      failure == SetupProbeFailure.serverStarting;
}
