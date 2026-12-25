// ============================================================================
// كشف حركة الصنف التفصيلي (Item Stock Card)
//
// يعرض رصيد أول المدة ثم كل حركة مخزنية بالترتيب الزمني (فاتورة بيع، استلام
// شراء، مرتجع، تحويل، جرد ...) مع الكمية الواردة والصادرة وتكلفة الوحدة
// والرصيد المتحرك، في نطاق تاريخي ومستودع محددين.
//
// يدعم تصدير الجدول إلى Excel وطباعته كملف PDF عربي (RTL).
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../services/api_service.dart';
import '../../../services/excel_export_service.dart';
import '../../../services/print_dispatch.dart';
import '../../../theme/app_colors.dart';
import '../../../utils/error_logger.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/app_toast.dart';

class ItemStockCardScreen extends StatefulWidget {
  const ItemStockCardScreen({super.key, this.initialProductId});

  /// معرّف صنف يُفتح به الكشف مباشرة (وصول سريع من قائمة المنتجات)
  final String? initialProductId;

  @override
  State<ItemStockCardScreen> createState() => _ItemStockCardScreenState();
}

class _ItemStockCardScreenState extends State<ItemStockCardScreen> {
  final ApiService _api = ApiService();
  final DateFormat _dateFormat = DateFormat('yyyy-MM-dd');

  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _sites = [];

  String? _selectedProductId;
  String? _selectedSiteId;
  late DateTime _startDate;
  late DateTime _endDate;

  bool _isLoadingProducts = true;
  bool _isLoadingCard = false;
  bool _isExporting = false;
  String? _error;

  Map<String, dynamic>? _card;
  List<Map<String, dynamic>> _lines = [];

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _startDate = DateTime(now.year, 1, 1);
    _endDate = now;
    _selectedProductId = widget.initialProductId;
    _loadLookups();
  }

  // ===========================================================================
  // تحميل القوائم المرجعية
  // ===========================================================================

  Future<void> _loadLookups() async {
    setState(() => _isLoadingProducts = true);
    try {
      final results = await Future.wait([
        _api.get('products', queryParameters: {'limit': 500}),
        _api.getSites(),
      ]);

      final productsResponse = results[0] as Map<String, dynamic>;
      final rawProducts = productsResponse['items'] ??
          productsResponse['data']?['items'] ??
          productsResponse['data'] ??
          [];
      final products = (rawProducts as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      final sites = results[1] as List<Map<String, dynamic>>;

      if (!mounted) return;
      setState(() {
        _products = products;
        _sites = sites;
        _isLoadingProducts = false;
        if (_selectedProductId == null || _selectedProductId!.isEmpty) {
          final first = products.isNotEmpty
              ? (products.first['id']?.toString() ?? '')
              : '';
          _selectedProductId = first.isEmpty ? null : first;
        }
      });

      if (_selectedProductId != null) {
        await _loadCard();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoadingProducts = false;
      });
    }
  }

  // ===========================================================================
  // تحميل كشف الحركة
  // ===========================================================================

  Future<void> _loadCard() async {
    final productId = _selectedProductId;
    if (productId == null || productId.isEmpty) {
      setState(() {
        _card = null;
        _lines = [];
      });
      return;
    }

    setState(() {
      _isLoadingCard = true;
      _error = null;
    });

    try {
      final data = await _api.getItemStockCard(
        productId,
        fromDate: _dateFormat.format(_startDate),
        toDate: _dateFormat.format(_endDate),
        siteId: _selectedSiteId,
      );
      if (!mounted) return;
      setState(() {
        _card = data;
        _lines = (data['lines'] as List? ?? [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _isLoadingCard = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoadingCard = false;
        _card = null;
        _lines = [];
      });
    }
  }

  // ===========================================================================
  // منتقي التاريخ
  // ===========================================================================

  Future<void> _pickDate({required bool isStart}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: isStart ? _startDate : _endDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _startDate = picked;
      } else {
        _endDate = picked;
      }
    });
    await _loadCard();
  }

  // ===========================================================================
  // تصدير Excel
  // ===========================================================================

  Future<void> _exportExcel() async {
    if (_lines.isEmpty) {
      _snack('لا توجد حركات للتصدير في هذه الفترة', AppColors.warning);
      return;
    }

    setState(() => _isExporting = true);
    try {
      final rows = <List<dynamic>>[
        [
          'رصيد أول المدة',
          '',
          '',
          (_d(_card?['opening_quantity'])).toDouble(),
          '',
          (_d(_card?['opening_value'])).toDouble(),
          '',
        ],
      ];

      for (final line in _lines) {
        rows.add([
          '${line['date'] ?? ''}'.split('T').first,
          '${line['type_label'] ?? ''}',
          '${line['document_number'] ?? ''}',
          (_d(line['qty_in'])).toDouble(),
          (_d(line['qty_out'])).toDouble(),
          (_d(line['unit_cost'])).toDouble(),
          (_d(line['balance'])).toDouble(),
        ]);
      }

      rows.add([
        'الإجمالي',
        '',
        '',
        (_d(_card?['total_in'])).toDouble(),
        (_d(_card?['total_out'])).toDouble(),
        '',
        (_d(_card?['closing_balance'])).toDouble(),
      ]);

      final path = await ExcelExportService.instance.exportReport(
        type: ExcelReportType.itemStockCard,
        headers: const [
          'التاريخ',
          'نوع الحركة',
          'رقم المستند',
          'وارد',
          'صادر',
          'تكلفة الوحدة',
          'الرصيد',
        ],
        rows: rows,
        moneyColumns: const {3, 4, 5, 6},
        subtitle: _subtitle(),
        fileNamePrefix: 'item_stock_card',
      );

      if (!mounted) return;
      _snack('✅ تم تصدير كشف حركة الصنف\n$path', AppColors.success,
          seconds: 4);
    } catch (e, s) {
      await ErrorLogger.log('item_stock_card_excel', e, s);
      if (!mounted) return;
      _snack('❌ فشل التصدير: ${ErrorUtils.sanitize(e)}', AppColors.danger);
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  // ===========================================================================
  // طباعة PDF
  // ===========================================================================

  Future<void> _printPdf() async {
    if (_lines.isEmpty) {
      _snack('لا توجد حركات للطباعة في هذه الفترة', AppColors.warning);
      return;
    }

    try {
      final doc = pw.Document();
      // الأصول المتاحة هي Cairo؛ NotoNaskhArabic غير مضمَّن في الحزمة.
      final fontData = await rootBundle
          .load('assets/fonts/Cairo-Regular.ttf')
          .catchError((_) => rootBundle.load('assets/fonts/Cairo-Bold.ttf'));
      final ttf = pw.Font.ttf(fontData.buffer.asByteData());
      final boldData = await rootBundle
          .load('assets/fonts/Cairo-Bold.ttf')
          .catchError((_) => fontData);
      final ttfBold = pw.Font.ttf(boldData.buffer.asByteData());

      final cellStyle = pw.TextStyle(font: ttf, fontSize: 8);
      final headerStyle = pw.TextStyle(
        font: ttfBold,
        fontWeight: pw.FontWeight.bold,
        fontSize: 8,
      );
      final titleStyle = pw.TextStyle(
        font: ttfBold,
        fontWeight: pw.FontWeight.bold,
        fontSize: 15,
      );

      doc.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          textDirection: pw.TextDirection.rtl,
          margin: const pw.EdgeInsets.all(22),
          build: (ctx) => [
            pw.Center(
              child: pw.Text('كشف حركة الصنف التفصيلي', style: titleStyle),
            ),
            pw.SizedBox(height: 6),
            pw.Center(child: pw.Text(_subtitle(), style: cellStyle)),
            pw.SizedBox(height: 4),
            pw.Center(
              child: pw.Text(
                'رصيد أول المدة: ${formatMoney(_card?['opening_quantity'], decimals: 3)}'
                '  |  الوارد: ${formatMoney(_card?['total_in'], decimals: 3)}'
                '  |  الصادر: ${formatMoney(_card?['total_out'], decimals: 3)}'
                '  |  الرصيد: ${formatMoney(_card?['closing_balance'], decimals: 3)}',
                style: cellStyle,
              ),
            ),
            pw.SizedBox(height: 10),
            pw.TableHelper.fromTextArray(
              border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColors.grey200),
              headerStyle: headerStyle,
              cellStyle: cellStyle,
              headerHeight: 22,
              cellHeight: 20,
              cellAlignments: {
                0: pw.Alignment.center,
                1: pw.Alignment.centerRight,
                2: pw.Alignment.centerRight,
                3: pw.Alignment.center,
                4: pw.Alignment.center,
                5: pw.Alignment.center,
                6: pw.Alignment.center,
              },
              headers: const [
                'التاريخ',
                'نوع الحركة',
                'المستند',
                'وارد',
                'صادر',
                'تكلفة الوحدة',
                'الرصيد',
              ],
              data: [
                for (final line in _lines)
                  <String>[
                    '${line['date'] ?? ''}'.split('T').first,
                    '${line['type_label'] ?? ''}',
                    '${line['document_number'] ?? ''}',
                    _num(line['qty_in']),
                    _num(line['qty_out']),
                    _num(line['unit_cost']),
                    _num(line['balance']),
                  ],
              ],
            ),
            pw.SizedBox(height: 10),
            pw.Text(
              'متوسط التكلفة: ${formatMoney(_card?['average_cost'], decimals: 3)}'
              '   |   عدد الحركات: ${_lines.length}',
              style: headerStyle,
            ),
          ],
        ),
      );

      final bytes = await doc.save();
      Map<String, dynamic> settings = const {};
      try {
        settings = await _api.getSettings();
      } catch (_) {
        // تجاهل: نطبع بحوار النظام إن تعذّر قراءة الإعدادات.
      }
      await PrintDispatch.send(
        bytes: bytes,
        documentName:
            'item-stock-card-${_selectedProductId ?? ''}-${_dateFormat.format(_startDate)}',
        preferredPrinter: PrintDispatch.preferredFrom(settings),
      );
    } catch (e, s) {
      await ErrorLogger.log('item_stock_card_pdf', e, s);
      if (!mounted) return;
      _snack('تعذرت طباعة الكشف: ${ErrorUtils.sanitize(e)}', AppColors.danger);
    }
  }

  // ===========================================================================
  // Polish
  // ===========================================================================

  void _snack(String message, Color color, {int seconds = 3}) {
    AppToast.info(context, message);
  }

  /// تحويل آمن إلى Decimal
  dynamic _d(dynamic value) => parseMoneyOrZero(value);

  /// تنسيق رقمي بثلاث خانات عشرية
  String _num(dynamic value) =>
      formatMoney(value, decimals: 3, grouping: false);

  String _subtitle() {
    final name = '${_card?['product_name'] ?? ''}'.trim();
    final code = '${_card?['product_code'] ?? ''}'.trim();
    final label = name.isEmpty ? '' : '$name${code.isEmpty ? '' : ' ($code)'}';
    final period =
        'من ${_dateFormat.format(_startDate)} إلى ${_dateFormat.format(_endDate)}';
    return label.isEmpty ? period : '$label — $period';
  }

  // ===========================================================================
  // البناء
  // ===========================================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('كشف حركة الصنف'),
        centerTitle: true,
        actions: [
          Tooltip(
            message: 'تصدير إلى Excel',
            child: IconButton(
              icon: _isExporting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.file_download_outlined),
              onPressed: _isExporting ? null : _exportExcel,
            ),
          ),
          Tooltip(
            message: 'طباعة PDF',
            child: IconButton(
              icon: const Icon(Icons.picture_as_pdf_outlined),
              onPressed: _printPdf,
            ),
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadCard,
          ),
        ],
      ),
      body: Column(
        children: [
          _buildFilters(),
          const Divider(height: 1),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  // ── شريط المرشحات ──────────────────────────────────────────────────────────
  Widget _buildFilters() {
    return Container(
      color: AppColors.surfaceVariant,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 320,
            child: DropdownButtonFormField<String>(
              initialValue: _selectedProductId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'الصنف',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: _products.map((p) {
                final code = '${p['code'] ?? ''}';
                final name = '${p['name'] ?? ''}';
                return DropdownMenuItem<String>(
                  value: p['id']?.toString(),
                  child: Text(
                    code.isEmpty ? name : '$code — $name',
                    overflow: TextOverflow.ellipsis,
                  ),
                );
              }).toList(),
              onChanged: _isLoadingProducts
                  ? null
                  : (value) async {
                      setState(() => _selectedProductId = value);
                      await _loadCard();
                    },
            ),
          ),
          SizedBox(
            width: 210,
            child: DropdownButtonFormField<String?>(
              initialValue: _selectedSiteId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'المستودع',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('كل المستودعات'),
                ),
                ..._sites.map((s) => DropdownMenuItem<String?>(
                      value: s['id']?.toString(),
                      child: Text(
                        '${s['name'] ?? s['code'] ?? ''}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    )),
              ],
              onChanged: (value) async {
                setState(() => _selectedSiteId = value);
                await _loadCard();
              },
            ),
          ),
          _dateChip('من تاريخ', _startDate, () => _pickDate(isStart: true)),
          _dateChip('إلى تاريخ', _endDate, () => _pickDate(isStart: false)),
        ],
      ),
    );
  }

  Widget _dateChip(String label, DateTime value, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          border: const OutlineInputBorder(),
          suffixIcon: const Icon(Icons.calendar_today, size: 16),
        ),
        child: Text(_dateFormat.format(value)),
      ),
    );
  }

  // ── جسم الشاشة ────────────────────────────────────────────────────────────
  Widget _buildBody() {
    if (_isLoadingProducts) return const LoadingState();

    if (_selectedProductId == null || _selectedProductId!.isEmpty) {
      return const EmptyState(
        icon: Icons.inventory_2_outlined,
        title: 'لا يوجد صنف محدد',
        message: 'اختر صنفاً لعرض كشف حركته التفصيلي',
      );
    }

    if (_isLoadingCard) return const LoadingState();

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _error!,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.danger),
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadCard,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _buildSummary(),
          const SizedBox(height: 16),
          _buildTable(),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  // ── بطاقات الملخص ─────────────────────────────────────────────────────────
  Widget _buildSummary() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 760;
        final cards = [
          _summaryCard(
            'إجمالي الوارد',
            formatMoney(_card?['total_in'], decimals: 3),
            Icons.arrow_downward,
            AppColors.success,
          ),
          _summaryCard(
            'إجمالي الصادر',
            formatMoney(_card?['total_out'], decimals: 3),
            Icons.arrow_upward,
            AppColors.danger,
          ),
          _summaryCard(
            'الرصيد الحالي',
            formatMoney(_card?['closing_balance'], decimals: 3),
            Icons.account_balance_wallet_outlined,
            AppColors.primary,
          ),
          _summaryCard(
            'متوسط التكلفة',
            formatMoney(_card?['average_cost'], decimals: 3),
            Icons.price_check_outlined,
            AppColors.warning,
          ),
        ];

        if (compact) {
          return Column(
            children: [
              for (var i = 0; i < cards.length; i += 2)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: cards[i]),
                      const SizedBox(width: 12),
                      Expanded(
                        child: i + 1 < cards.length
                            ? cards[i + 1]
                            : const SizedBox(),
                      ),
                    ],
                  ),
                ),
            ],
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < cards.length; i++) ...[
              Expanded(child: cards[i]),
              if (i != cards.length - 1) const SizedBox(width: 12),
            ],
          ],
        );
      },
    );
  }

  Widget _summaryCard(
    String label,
    String value,
    IconData icon,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  // ── الجدول التفصيلي ───────────────────────────────────────────────────────
  Widget _buildTable() {
    if (_lines.isEmpty) {
      return const EmptyState(
        icon: Icons.receipt_long_outlined,
        title: 'لا توجد حركات',
        message: 'لم تُسجَّل حركات مخزنية لهذا الصنف في الفترة المحددة',
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          _tableHeader(),
          ..._lines.asMap().entries.map(
                (entry) => _tableRow(entry.key, entry.value),
              ),
          _tableFooter(),
        ],
      ),
    );
  }

  Widget _tableHeader() {
    return Container(
      color: AppColors.primary,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: const Row(
        children: [
          Expanded(flex: 2, child: Text('التاريخ', style: _h)),
          Expanded(flex: 3, child: Text('نوع الحركة', style: _h)),
          Expanded(flex: 2, child: Text('المستند', style: _h)),
          Expanded(flex: 2, child: Text('وارد', style: _h, textAlign: TextAlign.center)),
          Expanded(flex: 2, child: Text('صادر', style: _h, textAlign: TextAlign.center)),
          Expanded(flex: 2, child: Text('تكلفة الوحدة', style: _h, textAlign: TextAlign.center)),
          Expanded(flex: 2, child: Text('الرصيد', style: _h, textAlign: TextAlign.center)),
        ],
      ),
    );
  }

  Widget _tableRow(int index, Map<String, dynamic> line) {
    final isEven = index.isEven;
    final qtyIn = parseMoneyOrZero(line['qty_in']);
    final qtyOut = parseMoneyOrZero(line['qty_out']);

    return Container(
      color: isEven ? Colors.transparent : AppColors.surfaceVariant,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(
              '${line['date'] ?? ''}'.split('T').first,
              style: const TextStyle(fontSize: 12),
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              '${line['type_label'] ?? ''}',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              '${line['document_number'] ?? '-'}',
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              qtyIn > _zero ? _num(line['qty_in']) : '-',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.success,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              qtyOut > _zero ? _num(line['qty_out']) : '-',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.danger,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              _num(line['unit_cost']),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              _num(line['balance']),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tableFooter() {
    return Container(
      color: AppColors.surfaceVariant,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      child: Row(
        children: [
          const Expanded(
            flex: 7,
            child: Text(
              'الإجمالي',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              _num(_card?['total_in']),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 12,
                color: AppColors.success,
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              _num(_card?['total_out']),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 12,
                color: AppColors.danger,
              ),
            ),
          ),
          const Expanded(flex: 2, child: SizedBox()),
          Expanded(
            flex: 2,
            child: Text(
              _num(_card?['closing_balance']),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 12,
                color: AppColors.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

const TextStyle _h = TextStyle(
  fontWeight: FontWeight.bold,
  fontSize: 12,
  color: Colors.white,
);

final _zero = parseMoneyOrZero(0);
