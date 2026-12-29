import 'package:flutter/foundation.dart';
import 'package:decimal/decimal.dart';
import '../../services/api_service.dart';
import '../../data/models/accounting/account.dart';
import '../../data/models/accounting/journal_dashboard_card.dart';
import '../../domain/entities/journal_entry.dart';
import '../../utils/error_utils.dart';

class AccountingProvider extends ChangeNotifier {
  final ApiService _apiService = ApiService();
  
  List<JournalEntry> _journalEntries = [];
  List<Account> _accounts = [];
  List<JournalEntry> _recentEntries = [];
  List<JournalDashboardCard> _dashboardCards = [];
  int _dashboardTotal = 0;
  int _dashboardOffset = 0;
  bool _dashboardHasMore = false;
  String? _dashboardCurrency;
  DateTime? _dashboardFromDate;
  DateTime? _dashboardToDate;
  
  bool _isLoading = false;
  String? _error;
  JournalEntry? _selectedEntry;

  List<JournalEntry> get journalEntries => _journalEntries;
  List<Account> get accounts => _accounts;
  List<JournalEntry> get recentEntries => _recentEntries;
  List<JournalDashboardCard> get dashboardCards => _dashboardCards;
  int get dashboardTotal => _dashboardTotal;
  int get dashboardOffset => _dashboardOffset;
  bool get dashboardHasMore => _dashboardHasMore;
  String? get dashboardCurrency => _dashboardCurrency;
  DateTime? get dashboardFromDate => _dashboardFromDate;
  DateTime? get dashboardToDate => _dashboardToDate;
  bool get isLoading => _isLoading;
  String? get error => _error;
  JournalEntry? get selectedEntry => _selectedEntry;

  int get totalEntries => _journalEntries.length;
  int get postedEntries => _journalEntries.where((e) => e.isPosted).length;
  int get draftEntries => _journalEntries.where((e) => !e.isPosted).length;
  Decimal get totalDebit => _journalEntries.fold(Decimal.zero, (sum, e) => sum + e.totalDebit);
  Decimal get totalCredit => _journalEntries.fold(Decimal.zero, (sum, e) => sum + e.totalCredit);

  Future<void> loadJournalEntries({
    int limit = 100,
    int offset = 0,
    bool? isPosted,
    DateTime? fromDate,
    DateTime? toDate,
    String? currency,
    String? kind,
  }) async {
    _setLoading(true);
    
    try {
      final query = <String, dynamic>{
        'limit': limit,
        'offset': offset,
        if (isPosted != null) 'is_posted': isPosted,
        if (currency != null && currency.isNotEmpty) 'currency': currency,
        // نوع الدفتر (مبيعات/مشتريات/صندوق/بنك) بنفس تصنيف اللوحة، حتى
        // تطابق القائمة المُفتَّحة من بطاقة ما عُدَّ فيها.
        if (kind != null && kind.isNotEmpty) 'kind': kind,
        if (fromDate != null) 'from_date': fromDate.toIso8601String().split('T')[0],
        if (toDate != null) 'to_date': toDate.toIso8601String().split('T')[0],
      };
      
      _journalEntries = await _apiService.getJournalEntries(query);
      _error = null;
    } catch (e) {
      _error = ErrorUtils.sanitize(e);
    } finally {
      _setLoading(false);
    }
  }

  Future<JournalEntry?> getJournalEntry(String entryId) async {
    try {
      final response = await _apiService.get('/journal-entries/$entryId');
      return JournalEntry.fromJson(response);
    } catch (e) {
      _error = ErrorUtils.sanitize(e);
      return null;
    }
  }

  /// جلب بطاقات لوحة المحاسبة (دفتر لكل نوع قيد).
  ///
  /// الفلاتر المتاحة: العملة ونطاق التاريخ، والصفحات عبر offset/limit. تُحفظ
  /// الفلاتر في الحالة كي تنقلها شاشة التفصيل إلى قائمة القيود كما هي.
  Future<void> loadJournalDashboard({
    int limit = 10,
    int offset = 0,
    String? currency,
    DateTime? fromDate,
    DateTime? toDate,
  }) async {
    _setLoading(true);

    try {
      final query = <String, dynamic>{
        'limit': limit,
        'offset': offset,
        if (currency != null && currency.isNotEmpty) 'currency': currency,
        if (fromDate != null) 'from_date': _isoDate(fromDate),
        if (toDate != null) 'to_date': _isoDate(toDate),
      };

      final response = await _apiService.get(
        '/accounting/journal-dashboard',
        queryParameters: query,
      );

      final rawItems = response['items'];
      _dashboardCards = (rawItems is List ? rawItems : [])
          .whereType<Map>()
          .map((item) =>
              JournalDashboardCard.fromJson(Map<String, dynamic>.from(item)))
          .toList();
      _dashboardTotal = _asInt(response['total']);
      // نُبقي الإزاحة التي طلبناها إن لم يُرسلها الردّ، حتى تعمل أزرار
      // «التالي/السابق» في الشاشة دون الرجوع إلى الخادم مرة أخرى.
      _dashboardOffset = response['offset'] == null
          ? offset
          : _asInt(response['offset']);
      _dashboardHasMore = response['has_more'] == true;
      _dashboardCurrency = currency;
      _dashboardFromDate = fromDate;
      _dashboardToDate = toDate;
      _error = null;
    } catch (e) {
      _error = ErrorUtils.sanitize(e);
    } finally {
      _setLoading(false);
    }
  }

  String _isoDate(DateTime value) => value.toIso8601String().split('T')[0];

  int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? 0;
    return 0;
  }

  Future<bool> createJournalEntry({
    required DateTime date,
    required String description,
    required List<Map<String, dynamic>> lines,
    String? transactionType,
    String? referenceId,
    bool post = false,
  }) async {
    _setLoading(true);
    
    try {
      final response = await _apiService.post('/journal-entries', data: {
        'date': date.toIso8601String().split('T')[0],
        'description': description,
        'lines': lines,
        if (transactionType != null) 'transaction_type': transactionType,
        if (referenceId != null) 'reference_id': referenceId,
      });

      if (post) {
        // The id lives under "data", not at the top level. Reading
        // response['id'] always yielded null, so creating and posting in one
        // step always failed with "could not obtain the entry id" -- while
        // creating alone appeared to work.
        final payload = response;
        final data = payload['data'];
        final entryId = data is Map ? data['id']?.toString() : null;
        if (entryId == null || entryId.isEmpty) {
          _error = 'تعذر الحصول على معرف القيد لترحيله';
          return false;
        }
        return await postJournalEntry(entryId);
      }

      await loadJournalEntries();
      return true;
    } catch (e) {
      _error = ErrorUtils.sanitize(e);
      return false;
    } finally {
      _setLoading(false);
    }
  }

  Future<bool> postJournalEntry(String entryId) async {
    _setLoading(true);
    
    try {
      await _apiService.post('/journal-entries/$entryId/post');
      await loadJournalEntries();
      return true;
    } catch (e) {
      _error = ErrorUtils.sanitize(e);
      return false;
    } finally {
      _setLoading(false);
    }
  }

  Future<bool> reverseJournalEntry(String entryId, String reason) async {
    _setLoading(true);
    
    try {
      await _apiService.post(
        '/journal-entries/$entryId/reverse',
        data: {'reason': reason},
      );
      await loadJournalEntries();
      return true;
    } catch (e) {
      _error = ErrorUtils.sanitize(e);
      return false;
    } finally {
      _setLoading(false);
    }
  }

  Future<void> loadAccounts({
    String? accountType,
    bool includeInactive = false,
  }) async {
    _setLoading(true);
    
    try {
      final response = await _apiService.get('/accounts', queryParameters: {
        if (accountType != null) 'account_type': accountType,
        'include_inactive': includeInactive,
      });
      
      final accountsList = response['accounts'] ?? response['items'] ?? [];
      _accounts = (accountsList is List ? accountsList : [])
          .map((item) => Account.fromJson(item as Map<String, dynamic>))
          .toList();
      _error = null;
    } catch (e) {
      _error = ErrorUtils.sanitize(e);
    } finally {
      _setLoading(false);
    }
  }

  Future<bool> createAccount({
    required String code,
    required String name,
    required String accountType,
    String? parentCode,
    String? description,
  }) async {
    _setLoading(true);
    
    try {
      await _apiService.post('/accounts', data: {
        'code': code,
        'name': name,
        'account_type': accountType,
        if (parentCode != null) 'parent_code': parentCode,
        if (description != null) 'description': description,
      });
      
      await loadAccounts();
      return true;
    } catch (e) {
      _error = ErrorUtils.sanitize(e);
      return false;
    } finally {
      _setLoading(false);
    }
  }

  Future<void> loadDashboardData() async {
    await Future.wait([
      loadJournalEntries(limit: 10),
      loadAccounts(),
    ]);
    
    _recentEntries = _journalEntries.take(5).toList();
    notifyListeners();
  }

  Future<Map<String, dynamic>?> getTrialBalance({
    required DateTime asOfDate,
    bool includeZeroBalance = false,
  }) async {
    _setLoading(true);
    
    try {
      final response = await _apiService.get('/reports/trial-balance', queryParameters: {
        'as_of_date': asOfDate.toIso8601String().split('T')[0],
        'include_zero_balances': includeZeroBalance,
      });
      return response;
    } catch (e) {
      _error = ErrorUtils.sanitize(e);
      return null;
    } finally {
      _setLoading(false);
    }
  }

  Future<Map<String, dynamic>?> getIncomeStatement({
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    _setLoading(true);
    
    try {
      final response = await _apiService.post('/reports/income-statement', data: {
        'period_start': startDate.toIso8601String().split('T')[0],
        'period_end': endDate.toIso8601String().split('T')[0],
      });
      return response;
    } catch (e) {
      _error = ErrorUtils.sanitize(e);
      return null;
    } finally {
      _setLoading(false);
    }
  }

  void setSelectedEntry(JournalEntry? entry) {
    _selectedEntry = entry;
    notifyListeners();
  }

  void clearError() {
    _error = null;
    notifyListeners();
  }

  void _setLoading(bool loading) {
    _isLoading = loading;
    notifyListeners();
  }
}
