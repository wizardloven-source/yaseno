import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

class QuotationListScreen extends StatefulWidget {
  const QuotationListScreen({super.key});

  @override
  State<QuotationListScreen> createState() => _QuotationListScreenState();
}

class _QuotationListScreenState extends State<QuotationListScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;
  String? _error;
  String _statusFilter = '';

  @override
  void initState() {
    super.initState();
    _loadQuotations();
  }

  Future<void> _loadQuotations() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final items = await _api.getQuotations(queryParameters: {
        if (_statusFilter.isNotEmpty) 'status': _statusFilter,
      });
      if (mounted) {
        setState(() {
          _items = items;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = ErrorUtils.sanitize(e);
          _isLoading = false;
        });
      }
    }
  }

  Color _statusColor(String? status) {
    switch (status) {
      case 'draft':
        return AppColors.warning;
      case 'sent':
        return AppColors.secondary;
      case 'viewed':
        return AppColors.secondary;
      case 'accepted':
        return AppColors.success;
      case 'converted':
        return AppColors.success;
      case 'rejected':
      case 'expired':
        return AppColors.danger;
      default:
        return AppColors.secondary;
    }
  }

  String _statusLabel(String? status) {
    switch (status) {
      case 'draft':
        return 'مسودة';
      case 'sent':
        return 'مُرسل';
      case 'viewed':
        return 'تم الاطلاع';
      case 'accepted':
        return 'مقبول';
      case 'converted':
        return 'تم التحويل';
      case 'rejected':
        return 'مرفوض';
      case 'expired':
        return 'منتهي';
      default:
        return status ?? '';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('عروض الأسعار'),
        centerTitle: true,
        actions: [
          PopupMenuButton<String?>(
            icon: const Icon(Icons.filter_list),
            onSelected: (v) {
              setState(() => _statusFilter = v ?? '');
              _loadQuotations();
            },
            itemBuilder: (ctx) => [
              const PopupMenuItem(value: '', child: Text('الكل')),
              const PopupMenuItem(value: 'draft', child: Text('مسودة')),
              const PopupMenuItem(value: 'sent', child: Text('مُرسل')),
              const PopupMenuItem(value: 'accepted', child: Text('مقبول')),
              const PopupMenuItem(value: 'converted', child: Text('تم التحويل')),
              const PopupMenuItem(value: 'rejected', child: Text('مرفوض')),
            ],
          ),
          IconButton(tooltip: 'تحديث البيانات', icon: const Icon(Icons.refresh), onPressed: _loadQuotations),
        ],
      ),
      body: _buildBody(),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          await context.push('/sales/quotes/create');
          _loadQuotations();
        },
        backgroundColor: AppColors.success,
        foregroundColor: AppColors.textOnPrimary,
        icon: const Icon(Icons.add),
        label: const Text('عرض سعر جديد'),
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    return Column(
      children: [
        if (_error != null)
          MaterialBanner(
            content: Text(ErrorUtils.sanitize(_error)),
            leading: const Icon(Icons.wifi_off, color: AppColors.warning),
            actions: [
              TextButton(onPressed: _loadQuotations, child: const Text('إعادة المحاولة')),
            ],
            backgroundColor: AppColors.warningContainer,
          ),
        if (_items.isEmpty && _error == null)
          Expanded(
            child: EmptyState(
              icon: Icons.request_quote_outlined,
              title: 'لا توجد عروض أسعار',
              message: 'لم يتم إنشاء أي عروض أسعار بعد',
              actionLabel: 'عرض سعر جديد',
              onAction: () async {
                await context.push('/sales/quotes/create');
                _loadQuotations();
              },
            ),
          )
        else if (_items.isNotEmpty)
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadQuotations,
              child: ListView.builder(
                padding: const EdgeInsets.all(AppDimens.s3),
                itemCount: _items.length,
                itemBuilder: (context, index) {
                  final item = _items[index];
                  final status = item['status'] ?? 'draft';
                  return Card(
                    margin: const EdgeInsets.only(bottom: AppDimens.s2),
                    child: ListTile(
                      leading: CircleAvatar(
                        backgroundColor: _statusColor(status).withValues(alpha: 0.1),
                        child: Icon(Icons.request_quote,
                            color: _statusColor(status)),
                      ),
                      title: Text(
                        item['quotation_number'] ?? 'عرض سعر',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('العميل: ${item['customer_name'] ?? ''}'),
                          Text('التاريخ: ${item['issue_date'] ?? ''}'),
                        ],
                      ),
                      trailing: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: _statusColor(status).withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                            ),
                            child: Text(
                              _statusLabel(status),
                              style: TextStyle(color: _statusColor(status), fontSize: 11),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            formatMoneyCurrency(
                              parseMoney(item['grand_total']) ?? 0,
                              currency: (item['currency'] ?? '').toString(),
                            ),
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 12),
                          ),
                        ],
                      ),
                      onTap: () {
                        context.push('/sales/quotes/${item['id']}');
                      },
                    ),
                  );
                },
              ),
            ),
          )
        else
          const Expanded(child: SizedBox.shrink()),
      ],
    );
  }
}