import 'package:flutter/material.dart';
import 'package:ya_seen_erp_flutter/services/api_service.dart';
import 'package:intl/intl.dart';
import '../../../utils/error_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';

class AuditScreen extends StatefulWidget {
  const AuditScreen({super.key});

  @override
  State<AuditScreen> createState() => _AuditScreenState();
}

class _AuditScreenState extends State<AuditScreen> {
  final ApiService _api = ApiService();
  final ScrollController _scrollController = ScrollController();

  List<Map<String, dynamic>> _logs = [];
  bool _isLoading = true;
  bool _isLoadingMore = false;
  String? _error;
  int _currentPage = 1;
  bool _hasMore = true;

  String? _filterEntityType;
  String? _filterAction;
  DateTime? _dateFrom;
  DateTime? _dateTo;

  /// خيارات التصفية الحقيقية.
  ///
  /// قائمة ثابتة مكتوبة يدوياً بقيم مثل 'invoice' لا تطابق ما تخزّنه قاعدة
  /// البيانات فعلاً ('Invoice'، 'POST_INVOICE')، فيُرجع الخادم صفر صفوف
  /// ويظن المستخدم أن السجل فارغ. لذلك تُبنى الخيارات من القيم الواردة.
  final Set<String> _entityTypeOptions = <String>{};
  final Set<String> _actionOptions = <String>{};

  static final RegExp _keySeparators = RegExp(r'[_\-\s.]');

  /// مفتاح موحَّد للمقارنة يحوّل Invoice و invoice و POST_INVOICE
  /// و accounting.entry.posted إلى صيغة واحدة.
  static String _normKey(String? raw) =>
      (raw ?? '').toLowerCase().replaceAll(_keySeparators, '');

  /// أسماء الكيانات كما تكتبها قاعدة البيانات ومنطق النطاق.
  static const Map<String, String> _entityLabels = {
    'invoice': 'فاتورة',
    'invoiceline': 'بند فاتورة',
    'payment': 'دفعة',
    'purchaseorder': 'أمر شراء',
    'purchaseline': 'بند أمر شراء',
    'journalentry': 'قيد يومية',
    'entrypostedevent': 'قيد يومية مُرحَّل',
    'entryreversedevent': 'قيد يومية معكوس',
    'expense': 'مصروف',
    'workflow': 'سير عمل',
    'user': 'مستخدم',
    'role': 'دور',
    'settings': 'إعدادات',
    'supplier': 'مورد',
    'customer': 'عميل',
    'product': 'منتج',
    'stockmovement': 'حركة مخزون',
    'project': 'مشروع',
    'branch': 'فرع',
    'account': 'حساب',
  };

  /// أسماء الإجراءات: تشمل عمليات النطاق المركّبة مثل accounting.entry.posted.
  static const Map<String, String> _actionLabels = {
    'create': 'إنشاء',
    'update': 'تحديث',
    'delete': 'حذف',
    'approve': 'موافقة',
    'reject': 'رفض',
    'post': 'ترحيل',
    'cancel': 'إلغاء',
    'login': 'تسجيل دخول',
    'logout': 'تسجيل خروج',
    'postinvoice': 'ترحيل فاتورة',
    'updateinvoiceline': 'تعديل بند فاتورة',
    'createinvoice': 'إنشاء فاتورة',
    'deleteinvoice': 'حذف فاتورة',
    'accountingentryposted': 'ترحيل قيد',
    'accountingentryreversed': 'عكس قيد',
    'receive': 'استلام',
    'return': 'مرتجع',
    'settle': 'تسوية',
  };

  /// تسميات عربية لمفاتيح تفاصيل التغيير، حتى لا تظهر مفاتيح إنجليزية
  /// مثل quantity أو line_total داخل واجهة عربية.
  static const Map<String, String> _fieldLabels = {
    'quantity': 'الكمية',
    'unitprice': 'السعر',
    'linetotal': 'إجمالي البند',
    'lineid': 'معرف البند',
    'lineorder': 'ترتيب البند',
    'invoicenumber': 'رقم الفاتورة',
    'invoiceid': 'معرف الفاتورة',
    'invoicedate': 'تاريخ الفاتورة',
    'invoicestatus': 'حالة الفاتورة',
    'productcode': 'كود المنتج',
    'productname': 'اسم المنتج',
    'customername': 'اسم العميل',
    'suppliername': 'اسم المورد',
    'totalamount': 'المبلغ الإجمالي',
    'netamount': 'الصافي',
    'discountamount': 'الخصم',
    'discountpercent': 'نسبة الخصم',
    'paidamount': 'المبلغ المدفوع',
    'currency': 'العملة',
    'status': 'الحالة',
    'notes': 'ملاحظات',
    'reference': 'المرجع',
    'journalentryid': 'معرف القيد',
    'settlementjournalentryid': 'معرف قيد التسوية',
    'accountcode': 'كود الحساب',
    'accountname': 'اسم الحساب',
    'debit': 'مدين',
    'credit': 'دائن',
    'amount': 'المبلغ',
    'entrydate': 'تاريخ القيد',
    'description': 'البيان',
    'branchname': 'الفرع',
    'userid': 'المستخدم',
    'username': 'اسم المستخدم',
    'old': 'السابق',
    'new': 'الجديد',
  };

  @override
  void initState() {
    super.initState();
    _loadLogs(reset: true);
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 200 &&
        !_isLoadingMore &&
        _hasMore) {
      _loadLogs(reset: false);
    }
  }

  Future<void> _loadLogs({required bool reset}) async {
    if (reset) {
      setState(() {
        _isLoading = true;
        _error = null;
        _currentPage = 1;
        _hasMore = true;
        _logs = [];
      });
    } else {
      setState(() => _isLoadingMore = true);
    }

    try {
      final params = <String, dynamic>{
        'offset': (_currentPage - 1) * 50,
        'limit': 50,
      };
      if (_filterEntityType != null) params['entity_type'] = _filterEntityType;
      if (_filterAction != null) params['action'] = _filterAction;
      if (_dateFrom != null) {
        params['date_from'] =
            DateFormat('yyyy-MM-dd').format(_dateFrom!);
      }
      if (_dateTo != null) {
        params['date_to'] = DateFormat('yyyy-MM-dd').format(_dateTo!);
      }

      final response = await _api.get('audit', queryParameters: params);
      final data = response['data'] ?? response;
      final items = (data is Map ? data['items'] : data) ?? [];

      setState(() {
        final newItems = (items as List).cast<Map<String, dynamic>>();
        if (reset) {
          _logs = newItems;
        } else {
          _logs.addAll(newItems);
        }
        // اجمع قيم التصفية الحقيقية من الخادم بدل الاعتماد على قائمة ثابتة
        // لا تطابق ما تخزّنه قاعدة البيانات.
        for (final row in newItems) {
          final et = row['entity_type'] as String?;
          if (et != null && et.isNotEmpty) _entityTypeOptions.add(et);
          final ac = row['action'] as String?;
          if (ac != null && ac.isNotEmpty) _actionOptions.add(ac);
        }
        _hasMore = newItems.length >= 50;
        _currentPage++;
        _isLoading = false;
        _isLoadingMore = false;
      });
    } catch (e) {
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
        _isLoadingMore = false;
      });
    }
  }

  String _entityTypeLabel(String? type) {
    if (type == null || type.isEmpty) return 'غير محدد';
    final key = _normKey(type);
    final label = _entityLabels[key];
    if (label != null) return label;
    // قيمة غير معروفة: أظهر نصاً عربياً عامّاً بدل تمرير الإنجليزية للواجهة.
    return 'سجل نظام';
  }

  String _actionLabel(String? action) {
    if (action == null || action.isEmpty) return 'غير محدد';
    final key = _normKey(action);
    final label = _actionLabels[key];
    if (label != null) return label;
    return 'تغيير';
  }

  Color _actionColor(String? action) {
    final key = _normKey(action);
    if (key.startsWith('create')) return AppColors.success;
    if (key.startsWith('update') || key.startsWith('edit')) return AppColors.edit;
    if (key.startsWith('delete') || key.startsWith('reject')) return AppColors.danger;
    if (key.startsWith('approve') || key.startsWith('receive')) return AppColors.secondary;
    if (key.startsWith('post') || key.startsWith('accounting')) return AppColors.primary;
    if (key.startsWith('cancel')) return AppColors.buttonCancel;
    if (key.startsWith('login')) return AppColors.primary;
    if (key.startsWith('logout')) return AppColors.textSecondary;
    if (key.startsWith('return')) return AppColors.warning;
    return AppColors.textSecondary;
  }

  IconData _actionIcon(String? action) {
    final key = _normKey(action);
    if (key.startsWith('create')) return Icons.add_circle_outline;
    if (key.startsWith('update') || key.startsWith('edit')) return Icons.edit;
    if (key.startsWith('delete')) return Icons.delete_outline;
    if (key.startsWith('approve') || key.startsWith('receive')) return Icons.check_circle_outline;
    if (key.startsWith('reject')) return Icons.cancel_outlined;
    if (key.startsWith('post') || key.startsWith('accounting')) return Icons.send;
    if (key.startsWith('cancel')) return Icons.block;
    if (key.startsWith('return')) return Icons.undo;
    if (key.startsWith('login')) return Icons.login;
    if (key.startsWith('logout')) return Icons.logout;
    return Icons.info_outline;
  }

  String _formatTimestamp(String? ts) {
    if (ts == null || ts.isEmpty) return '';
    try {
      final dt = DateTime.parse(ts);
      return DateFormat('yyyy/MM/dd HH:mm:ss').format(dt);
    } catch (_) {
      return ts;
    }
  }

  // ── Detail Dialog ──────────────────────────────────────────────────
  void _showDetail(Map<String, dynamic> log) {
    final details = log['details'] ?? log['metadata'] ?? log['data'];
    final rows = <MapEntry<String, String>>[];
    if (details is Map) {
      details.forEach((k, v) {
        rows.add(MapEntry(_fieldLabel(k.toString()), _prettyValue(v)));
      });
    } else if (details != null) {
      rows.add(MapEntry('البيانات', _prettyValue(details)));
    }

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تفاصيل السجل'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _detailRow(
                  'الوقت', _formatTimestamp(log['created_at'] ?? log['timestamp'])),
              _detailRow('المستخدم',
                  log['user_name'] ?? log['user'] ?? log['user_id'] ?? ''),
              _detailRow('الإجراء',
                  _actionLabel(log['action'])),
              _detailRow('نوع الكيان',
                  _entityTypeLabel(log['entity_type'])),
              _detailRow('معرف الكيان',
                  '${log['entity_id'] ?? ''}'),
              if (rows.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Divider(),
                const SizedBox(height: 8),
                const Text('البيانات:', style: AppTextStyles.labelLarge),
                const SizedBox(height: 4),
                Container(
                  width: double.maxFinite,
                  padding: const EdgeInsets.all(AppDimens.s1),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceVariant,
                    borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final r in rows) _detailRow(r.key, r.value),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  /// اسم حقل عربي لمفاتيح تفاصيل التغيير، مع شبكة أمان لتفادي الإنجليزية.
  String _fieldLabel(String rawKey) {
    final direct = _fieldLabels[_normKey(rawKey)];
    if (direct != null) return direct;
    // مفاتيح متداخلة مثل "lines.0.quantity": جرّب آخر مقطع.
    final parts = rawKey.split(RegExp(r'[._]'));
    for (final part in parts.reversed) {
      final hit = _fieldLabels[_normKey(part)];
      if (hit != null) return hit;
    }
    return 'حقل';
  }

  /// قيمة قابلة للعرض: الكائنات المتداخلة تُقرأ كسطر واحد بلا أقواس JSON.
  String _prettyValue(dynamic v) {
    if (v == null) return '—';
    if (v is Map) return _prettyMap(v);
    if (v is List) {
      if (v.isEmpty) return '—';
      return v.map(_prettyValue).join('، ');
    }
    if (v is double) {
      return v == v.roundToDouble()
          ? v.toStringAsFixed(0)
          : v.toStringAsFixed(2);
    }
    final s = v.toString();
    return s.isEmpty ? '—' : s;
  }

  /// الخادم يرسل التغييرات على شكل {"qty": {"old": 1, "new": 2}}،
  /// وهذه الصيغة تُعرض "السابق ← الجديد" بدل أرقام بلا سياق.
  String _prettyMap(Map m) {
    final keys = m.keys.map((e) => _normKey(e.toString())).toSet();
    if (keys.contains('old') && keys.contains('new')) {
      final oldV = m.entries.firstWhere((e) => _normKey(e.key.toString()) == 'old').value;
      final newV = m.entries.firstWhere((e) => _normKey(e.key.toString()) == 'new').value;
      return '${_prettyValue(oldV)} ← ${_prettyValue(newV)}';
    }
    return m.entries.map((e) {
      return '${_fieldLabel(e.key.toString())}: ${_prettyValue(e.value)}';
    }).join('، ');
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 90,
            child: Text(
              '$label:',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ),
          Expanded(
            child: Text(value, style: const TextStyle(fontSize: 13)),
          ),
        ],
      ),
    );
  }

  // ── Pick Date ──────────────────────────────────────────────────────
  Future<void> _pickDate({required bool isFrom}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: isFrom
          ? (_dateFrom ?? DateTime.now().subtract(const Duration(days: 30)))
          : (_dateTo ?? DateTime.now()),
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      setState(() {
        if (isFrom) {
          _dateFrom = picked;
        } else {
          _dateTo = picked;
        }
      });
      _loadLogs(reset: true);
    }
  }

  // ── Build ──────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('سجل التدقيق'),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () => _loadLogs(reset: true),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_error != null)
            MaterialBanner(
              content: Text(ErrorUtils.sanitize(_error)),
              leading: const Icon(Icons.wifi_off, color: AppColors.warning),
              actions: [
                TextButton(onPressed: () => _loadLogs(reset: true), child: const Text('إعادة المحاولة')),
              ],
              backgroundColor: AppColors.warningContainer,
            ),
          _buildFilterBar(),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildFilterBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: AppDimens.s2),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: AppColors.outlineVariant)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _filterEntityType,
                  isDense: true,
                  decoration: const InputDecoration(
                    labelText: 'نوع الكيان',
                    border: OutlineInputBorder(),
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem(
                        value: null, child: Text('الكل')),
                    ...(_entityTypeOptions.toList()..sort()).map(
                      (e) => DropdownMenuItem(
                          value: e, child: Text(_entityTypeLabel(e))),
                    ),
                  ],
                  onChanged: (v) {
                    setState(() => _filterEntityType = v);
                    _loadLogs(reset: true);
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _filterAction,
                  isDense: true,
                  decoration: const InputDecoration(
                    labelText: 'الإجراء',
                    border: OutlineInputBorder(),
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem(
                        value: null, child: Text('الكل')),
                    ...(_actionOptions.toList()..sort()).map(
                      (e) => DropdownMenuItem(
                          value: e, child: Text(_actionLabel(e))),
                    ),
                  ],
                  onChanged: (v) {
                    setState(() => _filterAction = v);
                    _loadLogs(reset: true);
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _pickDate(isFrom: true),
                  icon: const Icon(Icons.calendar_today, size: 16),
                  label: Text(
                    _dateFrom != null
                        ? DateFormat('yyyy/MM/dd').format(_dateFrom!)
                        : 'من تاريخ',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _pickDate(isFrom: false),
                  icon: const Icon(Icons.calendar_today, size: 16),
                  label: Text(
                    _dateTo != null
                        ? DateFormat('yyyy/MM/dd').format(_dateTo!)
                        : 'إلى تاريخ',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
              if (_dateFrom != null || _dateTo != null) ...[
                const SizedBox(width: 4),
                IconButton(
                  icon: const Icon(Icons.clear, size: 18),
                  onPressed: () {
                    setState(() {
                      _dateFrom = null;
                      _dateTo = null;
                    });
                    _loadLogs(reset: true);
                  },
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const LoadingState();
    }
    if (_logs.isEmpty) {
      return const EmptyState(
        icon: Icons.history,
        title: 'لا توجد سجلات',
      );
    }
    return RefreshIndicator(
      onRefresh: () => _loadLogs(reset: true),
      child: ListView.builder(
        controller: _scrollController,
        padding: const EdgeInsets.symmetric(vertical: AppDimens.s1),
        itemCount: _logs.length + (_isLoadingMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == _logs.length) {
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          return _buildLogTile(_logs[index]);
        },
      ),
    );
  }

  Widget _buildLogTile(Map<String, dynamic> log) {
    final action = log['action'];
    final entityType = log['entity_type'];
    final entityId = log['entity_id'] ?? '';
    final userName = log['user_name'] ?? log['user'] ?? log['user_id'] ?? '';
    final timestamp = log['created_at'] ?? log['timestamp'] ?? '';

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
      ),
      child: ListTile(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: AppDimens.s3, vertical: AppDimens.s1),
        leading: CircleAvatar(
          backgroundColor: _actionColor(action).withValues(alpha: 0.1),
          child:
              Icon(_actionIcon(action), color: _actionColor(action), size: 20),
        ),
        title: Row(
          children: [
            _buildChip(_actionLabel(action), _actionColor(action)),
            const SizedBox(width: AppDimens.s2),
            _buildChip(_entityTypeLabel(entityType), AppColors.secondary),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: AppDimens.s1),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'معرف: $entityId',
                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 2),
              Text(
                'المستخدم: $userName',
                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 2),
              Text(
                _formatTimestamp(timestamp),
                style: const TextStyle(fontSize: 11, color: AppColors.textHint),
              ),
            ],
          ),
        ),
        onTap: () => _showDetail(log),
      ),
    );
  }

  Widget _buildChip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
      ),
      child: Text(
        label,
        style: TextStyle(
            color: color, fontSize: 11, fontWeight: FontWeight.bold),
      ),
    );
  }
}
