import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:decimal/decimal.dart';
import '../../providers/accounting_provider.dart';
import '../../../services/ai_draft_bridge.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/app_toast.dart';

class CreateJournalEntryScreen extends StatefulWidget {
  const CreateJournalEntryScreen({super.key});

  @override
  State<CreateJournalEntryScreen> createState() => _CreateJournalEntryScreenState();
}

class _CreateJournalEntryScreenState extends State<CreateJournalEntryScreen> {
  final _formKey = GlobalKey<FormState>();
  final _descriptionController = TextEditingController();
  final _dateController = TextEditingController();
  final ApiService _api = ApiService();

  DateTime _selectedDate = DateTime.now();
  List<JournalLineData> _lines = [];
  bool _isSaving = false;
  bool _isLoadingTemplate = false;
  Map<String, dynamic>? _currentPeriod;
  bool _dateOutsidePeriod = false;

  Decimal get _totalDebit => _lines.fold(Decimal.zero, (sum, line) => sum + line.debit);
  Decimal get _totalCredit => _lines.fold(Decimal.zero, (sum, line) => sum + line.credit);
  bool get _isBalanced => (_totalDebit - _totalCredit).abs() < Decimal.parse('0.01');

  @override
  void initState() {
    super.initState();
    _dateController.text = DateFormat('yyyy-MM-dd').format(_selectedDate);
    _addLine();
    _addLine();
    // مسودة قادمة من «المساعد الذكي» — تُعبَّأ مرة واحدة فقط، ثم تُستهلك.
    _applyAiDraft();
    _loadAccounts();
    _loadFiscalPeriods();
  }

  // ── مسودة المساعد الذكي ──────────────────────────────────────────────
  /// تعبئة أطراف القيد من مسودة المساعد (إن وُجدت). لا تُرحَّل شيئاً:
  /// الترحيل يبقى يدوياً عبر «حفظ القيد». المسودة تُستهلك مرة واحدة.
  void _applyAiDraft() {
    final draft = AiDraftBridge.instance.take();
    if (draft == null) return;

    final description = draft.description.trim().isNotEmpty
        ? draft.description.trim()
        : draft.notes.trim();
    if (description.isNotEmpty) _descriptionController.text = description;

    if (draft.date.trim().isNotEmpty) {
      final parsed = DateTime.tryParse(draft.date.trim());
      if (parsed != null) {
        _selectedDate = parsed;
        _dateController.text = DateFormat('yyyy-MM-dd').format(parsed);
      }
    }

    if (draft.sides.isEmpty) return;

    for (final line in _lines) {
      line.dispose();
    }
    _lines = <JournalLineData>[];
    for (final side in draft.sides) {
      final line = JournalLineData();
      line.accountCode = side.accountCode.trim();
      line.debit = _toDecimal(side.debit);
      line.credit = _toDecimal(side.credit);
      line.debitController.text = line.debit == Decimal.zero
          ? ''
          : line.debit.toString();
      line.creditController.text = line.credit == Decimal.zero
          ? ''
          : line.credit.toString();
      final note = side.description.trim().isNotEmpty
          ? side.description.trim()
          : side.accountName.trim();
      line.description = note;
      line.descriptionController.text = note;
      _lines.add(line);
    }
    if (_lines.isEmpty) _lines.add(JournalLineData());

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      AppToast.info(
        context,
        'تم تحميل مسودة قيد من المساعد الذكي — راجع الأطراف والتوازن ثم احفظ',
        details: 'لن يُرحَّل القيد إلا بعد ضغط «حفظ القيد».',
      );
    });
  }

  static Decimal _toDecimal(double value) {
    if (value == 0) return Decimal.zero;
    return Decimal.parse(value.toString());
  }

  @override
  void dispose() {
    for (final line in _lines) {
      line.dispose();
    }
    _descriptionController.dispose();
    _dateController.dispose();
    super.dispose();
  }

  Future<void> _loadAccounts() async {
    await context.read<AccountingProvider>().loadAccounts();
  }

  /// اختصارات لوحة المفاتيح المكتبية
  void _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return;
    final isCtrl = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final key = event.logicalKey;

    if (isCtrl && key == LogicalKeyboardKey.keyS) {
      if (!_isSaving) _save(post: false);
      return;
    }
    if (key == LogicalKeyboardKey.f9) {
      if (!_isSaving && _isBalanced) _save(post: true);
      return;
    }
    if (key == LogicalKeyboardKey.f2 ||
        (isCtrl && key == LogicalKeyboardKey.enter)) {
      _addLine();
      return;
    }
    if (key == LogicalKeyboardKey.escape) {
      Navigator.maybePop(context);
    }
  }

  Future<void> _loadFiscalPeriods() async {
    try {
      final response = await _api.get('fiscal-periods');
      final data = response['data'] ?? response;
      final items = (data is Map ? data['items'] : data) ?? [];
      final periods = (items as List).cast<Map<String, dynamic>>();
      final today = DateTime.now();
      final openPeriods = periods.where((p) {
        final status = (p['status'] ?? '').toString().toLowerCase();
        if (status != 'open') return false;
        final start = DateTime.tryParse(p['start_date'] ?? '');
        final end = DateTime.tryParse(p['end_date'] ?? '');
        if (start == null || end == null) return false;
        return !today.isBefore(start) && !today.isAfter(end);
      }).toList();
      setState(() {
        _currentPeriod = openPeriods.isNotEmpty ? openPeriods.first : null;
        _dateOutsidePeriod = _isOutsideOpenPeriod(_selectedDate);
      });
    } catch (_) {}
  }

  bool _isOutsideOpenPeriod(DateTime date) {
    final period = _currentPeriod;
    if (period == null) return true;
    final start = DateTime.tryParse(period['start_date'] ?? '');
    final end = DateTime.tryParse(period['end_date'] ?? '');
    if (start == null || end == null) return true;
    return date.isBefore(start) || date.isAfter(end);
  }

  Widget _buildFiscalPeriodBanner() {
    final period = _currentPeriod;
    final isOpen = period != null;
    final String text;
    if (isOpen) {
      final start = DateTime.tryParse(period['start_date'] ?? '');
      final end = DateTime.tryParse(period['end_date'] ?? '');
      text = 'الفترة المالية الحالية: ${period['name']} '
          '(${start != null ? DateFormat('yyyy-MM-dd').format(start) : '-'} - '
          '${end != null ? DateFormat('yyyy-MM-dd').format(end) : '-'})';
    } else {
      text = 'لا توجد فترة مالية مفتوحة حالياً';
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isOpen ? AppColors.successContainer : AppColors.errorContainer,
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: isOpen ? AppColors.success : AppColors.danger),
      ),
      child: Row(
        children: [
          Icon(
            isOpen ? Icons.check_circle : Icons.error,
            color: isOpen ? AppColors.success : AppColors.danger,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: isOpen ? AppColors.success : AppColors.danger,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _addLine() {
    setState(() {
      _lines.add(JournalLineData());
    });
  }

  void _removeLine(int index) {
    if (_lines.length <= 2) {
      AppToast.warning(context, 'يجب أن يكون هناك سطرين على الأقل');
      return;
    }
    
    setState(() {
      _lines[index].dispose();
      _lines.removeAt(index);
    });
  }

  Future<void> _selectDate() async {
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2030),
    );
    
    if (picked != null) {
      setState(() {
        _selectedDate = picked;
        _dateController.text = DateFormat('yyyy-MM-dd').format(picked);
        _dateOutsidePeriod = _isOutsideOpenPeriod(picked);
      });
    }
  }

  // ===========================================================================
  // قوالب القيود — حفظ واستيراد
  // ===========================================================================

  /// حفظ القيد الحالي كقالب قابل لإعادة الاستخدام
  Future<void> _saveAsTemplate() async {
    if (!_isBalanced) {
      AppToast.error(context, '❌ لا يمكن حفظ قالب غير متوازن\nمدين: ${_totalDebit.toStringAsFixed(2)}\n' 'دائن: ${_totalCredit.toStringAsFixed(2)}');
      return;
    }

    // التحقق من اكتمال الحسابات قبل الحفظ
    final hasEmptyAccount = _lines.any((line) => line.accountCode.isEmpty);
    if (hasEmptyAccount) {
      AppToast.warning(context, '❌ الرجاء اختيار الحساب في جميع الأسطر قبل الحفظ كقالب');
      return;
    }

    final result = await showDialog<Map<String, String?>>(
      context: context,
      builder: (dialogContext) => _TemplateNameDialog(
        initialName: _descriptionController.text.trim(),
      ),
    );

    if (result == null || !mounted) return;

    final name = result['name'] ?? '';
    if (name.isEmpty) return;

    setState(() => _isSaving = true);
    try {
      final lines = _lines
          .map((line) => {
                'account_code': line.accountCode,
                'debit': line.debit.toString(),
                'credit': line.credit.toString(),
                if (line.description.isNotEmpty) 'description': line.description,
              })
          .toList();

      await _api.createJournalTemplate(
        name: name,
        description: result['description'],
        category: result['category'],
        requireBalance: true,
        lines: lines,
      );

      if (!mounted) return;
      AppToast.success(context, '✅ تم حفظ القالب: $name');
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, '❌ فشل حفظ القالب: ${ErrorUtils.sanitize(e)}');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  /// استيراد قالب قيد وتعئبة الأسطر به
  Future<void> _importTemplate() async {
    setState(() => _isLoadingTemplate = true);

    List<Map<String, dynamic>> templates = [];
    try {
      templates = await _api.getJournalTemplates();
    } catch (e) {
      if (mounted) {
        setState(() => _isLoadingTemplate = false);
        AppToast.error(context, '❌ فشل جلب القوالب: ${ErrorUtils.sanitize(e)}');
      }
      return;
    }

    if (!mounted) return;
    setState(() => _isLoadingTemplate = false);

    if (templates.isEmpty) {
      AppToast.warning(context, 'لا توجد قوالب محفوظة. أنشئ قالباً أولاً بزر «حفظ كقالب».');
      return;
    }

    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => _TemplatePickerDialog(templates: templates),
    );

    if (selected == null || !mounted) return;

    final templateLines = (selected['lines'] as List?) ?? [];
    if (templateLines.isEmpty) {
      AppToast.warning(context, '⚠️ القالب المحدد لا يحتوي على أسطر');
      return;
    }

    // استبدال الأسطر الحالية بأسطر القالب
    setState(() {
      for (final line in _lines) {
        line.dispose();
      }
      _lines = templateLines.map((raw) {
        final map = Map<String, dynamic>.from(raw as Map);
        final line = JournalLineData();
        line.accountCode = (map['account_code'] ?? '').toString();
        line.debit = parseMoney(map['debit']?.toString()) ?? Decimal.zero;
        line.credit = parseMoney(map['credit']?.toString()) ?? Decimal.zero;
        line.description = (map['description'] ?? '').toString();
        line.debitController.text =
            line.debit > Decimal.zero ? line.debit.toString() : '';
        line.creditController.text =
            line.credit > Decimal.zero ? line.credit.toString() : '';
        line.descriptionController.text = line.description;
        return line;
      }).toList();

      // تعبئة البيان من وصف القالب إن كان الحقل فارغاً
      if (_descriptionController.text.trim().isEmpty) {
        _descriptionController.text =
            (selected['description'] ?? selected['name'] ?? '').toString();
      }
    });

    AppToast.success(context, '✅ تم استيراد «${selected['name']}» — عدّل المبالغ ثم احفظ القيد');
  }

  Future<void> _save({bool post = false}) async {
    if (!_formKey.currentState!.validate()) return;

    if (!_isBalanced) {
      AppToast.error(context, '❌ القيد غير متوازن\nمدين: ${_totalDebit.toStringAsFixed(2)}\nدائن: ${_totalCredit.toStringAsFixed(2)}');
      return;
    }

    setState(() => _isSaving = true);

    try {
      final lines = _lines.map((line) => {
        'account_code': line.accountCode,
        'debit': line.debit.toString(),
        'credit': line.credit.toString(),
        if (line.description.isNotEmpty) 'description': line.description,
      }).toList();

      final success = await context.read<AccountingProvider>().createJournalEntry(
        date: _selectedDate,
        description: _descriptionController.text.trim(),
        lines: lines,
        post: post,
      );

      if (success && mounted) {
        Navigator.pop(context);
        AppToast.success(context, post ? '✅ تم إنشاء وترحيل القيد بنجاح' : '✅ تم حفظ القيد كمسودة');
      } else if (mounted) {
        AppToast.error(context, '❌ فشل في حفظ القيد: ${ErrorUtils.sanitize(context.read<AccountingProvider>().error)}');
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, '❌ ${ErrorUtils.sanitize(e)}');
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('قيد يومي جديد'),
        elevation: 0,
        actions: [
          Tooltip(
            message: 'استيراد من قالب محفوظ',
            child: TextButton.icon(
              onPressed: (_isSaving || _isLoadingTemplate) ? null : _importTemplate,
              icon: _isLoadingTemplate
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_outlined),
              label: const Text('استيراد من قالب'),
            ),
          ),
          const SizedBox(width: 8),
          Tooltip(
            message: 'حفظ الأسطر الحالية كقالب لإعادة استخدامها',
            child: TextButton.icon(
              onPressed: _isSaving ? null : _saveAsTemplate,
              icon: const Icon(Icons.bookmark_add_outlined),
              label: const Text('حفظ كقالب'),
            ),
          ),
          const SizedBox(width: 16),
        ],
      ),
      body: KeyboardListener(
        focusNode: FocusNode(),
        autofocus: true,
        onKeyEvent: _onKey,
        child: Form(
          key: _formKey,
          child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _buildFiscalPeriodBanner(),
                  TextFormField(
                    controller: _dateController,
                    readOnly: true,
                    onTap: _selectDate,
                    decoration: const InputDecoration(
                      labelText: 'التاريخ',
                      prefixIcon: Icon(Icons.calendar_today),
                      border: OutlineInputBorder(),
                    ),
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return 'الرجاء اختيار التاريخ';
                      }
                      return null;
                    },
                  ),
                  if (_dateOutsidePeriod)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Row(
                        children: [
                          Icon(Icons.warning_amber_rounded, color: AppColors.warning, size: 18),
                          SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '⚠️ التاريخ خارج الفترة المالية المفتوحة الحالية',
                              style: TextStyle(color: AppColors.warning, fontSize: 13),
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 16),
                  
                  TextFormField(
                    controller: _descriptionController,
                    decoration: const InputDecoration(
                      labelText: 'البيان',
                      hintText: 'أدخل وصف القيد',
                      prefixIcon: Icon(Icons.description),
                      border: OutlineInputBorder(),
                    ),
                    maxLines: 2,
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return 'الرجاء إدخال البيان';
                      }
                      if (value.trim().length < 3) {
                        return 'البيان يجب أن يكون 3 أحرف على الأقل';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 24),
                  
                  Row(
                    children: [
                      const Text(
                        'الأسطر المحاسبية',
                        style: AppTextStyles.headlineSmall,
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: _addLine,
                        icon: const Icon(Icons.add),
                        label: const Text('إضافة سطر'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  
                  ..._lines.asMap().entries.map((entry) {
                    final index = entry.key;
                    final line = entry.value;
                    return _buildLineItem(index, line);
                  }),
                  const SizedBox(height: 24),
                  
                  _buildSummaryCard(),
                ],
              ),
            ),
            
            Container(
              padding: const EdgeInsets.all(AppDimens.s3),
              decoration: const BoxDecoration(
                color: AppColors.cardBackground,
                boxShadow: AppDimens.cardShadow,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Tooltip(
                      message: 'حفظ كمسودة  (Ctrl+S)',
                      child: OutlinedButton(
                        onPressed: _isSaving ? null : () => _save(post: false),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                        ),
                        child: const Text('حفظ كمسودة'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Tooltip(
                      message: 'حفظ وترحيل  (F9)',
                      child: ElevatedButton(
                        onPressed: _isSaving ? null : () => _save(post: true),
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          backgroundColor: _isBalanced ? AppColors.success : Colors.grey,
                        ),
                        child: _isSaving
                            ? const SizedBox(
                                height: 20,
                                width: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Text('حفظ وترحيل'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }

  Widget _buildLineItem(int index, JournalLineData line) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.s3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 14,
                  child: Text('${index + 1}'),
                ),
                const SizedBox(width: 8),
                Text(
                  'سطر ${index + 1}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const Spacer(),
                IconButton(
                  onPressed: () => _removeLine(index),
                  icon: const Icon(Icons.delete, color: AppColors.danger),
                  iconSize: 20,
                ),
              ],
            ),
            const SizedBox(height: 12),
            
            Consumer<AccountingProvider>(
              builder: (context, provider, child) {
                return DropdownButtonFormField<String>(
                  initialValue: line.accountCode.isNotEmpty ? line.accountCode : null,
                  decoration: const InputDecoration(
                    labelText: 'الحساب',
                    border: OutlineInputBorder(),
                  ),
                  items: provider.accounts.map((account) {
                    return DropdownMenuItem(
                      value: account.code,
                      child: Text('${account.code} - ${account.name}'),
                    );
                  }).toList(),
                  onChanged: (value) {
                    setState(() {
                      _lines[index].accountCode = value ?? '';
                    });
                  },
                  validator: (value) {
                    if (value == null || value.isEmpty) {
                      return 'الرجاء اختيار الحساب';
                    }
                    return null;
                  },
                );
              },
            ),
            const SizedBox(height: 12),
            
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: line.debitController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'مدين',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.arrow_downward),
                    ),
                    onChanged: (value) {
                      setState(() {
                        _lines[index].debit = parseMoney(value) ?? Decimal.zero;
                        if (_lines[index].debit > Decimal.zero) {
                          _lines[index].credit = Decimal.zero;
                          line.creditController.clear();
                        }
                      });
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: line.creditController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'دائن',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.arrow_upward),
                    ),
                    onChanged: (value) {
                      setState(() {
                        _lines[index].credit = parseMoney(value) ?? Decimal.zero;
                        if (_lines[index].credit > Decimal.zero) {
                          _lines[index].debit = Decimal.zero;
                          line.debitController.clear();
                        }
                      });
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            
            TextFormField(
              controller: line.descriptionController,
              decoration: const InputDecoration(
                labelText: 'الوصف (اختياري)',
                border: OutlineInputBorder(),
              ),
              onChanged: (value) {
                _lines[index].description = value;
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSummaryCard() {
    return Container(
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: _isBalanced ? AppColors.successContainer : AppColors.errorContainer,
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(
          color: _isBalanced ? AppColors.success : AppColors.danger,
        ),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('إجمالي المدين:'),
              Text(
                _totalDebit.toStringAsFixed(2),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('إجمالي الدائن:'),
              Text(
                _totalCredit.toStringAsFixed(2),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const Divider(),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'الفرق:',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: _isBalanced ? AppColors.success : AppColors.danger,
                ),
              ),
              Text(
                (_totalDebit - _totalCredit).toStringAsFixed(2),
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: _isBalanced ? AppColors.success : AppColors.danger,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Icon(
            _isBalanced ? Icons.check_circle : Icons.error,
            color: _isBalanced ? AppColors.success : AppColors.danger,
            size: 32,
          ),
          Text(
            _isBalanced ? 'القيد متوازن' : 'القيد غير متوازن',
            style: TextStyle(
              color: _isBalanced ? AppColors.success : AppColors.danger,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

class JournalLineData {
  String accountCode = '';
  Decimal debit = Decimal.zero;
  Decimal credit = Decimal.zero;
  String description = '';

  final TextEditingController debitController = TextEditingController();
  final TextEditingController creditController = TextEditingController();
  final TextEditingController descriptionController = TextEditingController();

  void dispose() {
    debitController.dispose();
    creditController.dispose();
    descriptionController.dispose();
  }
}

// =============================================================================
// حوارات قوالب القيود
// =============================================================================

/// حوار إدخال اسم القالب ووصفه وتصنيفه
class _TemplateNameDialog extends StatefulWidget {
  const _TemplateNameDialog({this.initialName});

  final String? initialName;

  @override
  State<_TemplateNameDialog> createState() => _TemplateNameDialogState();
}

class _TemplateNameDialogState extends State<_TemplateNameDialog> {
  late final TextEditingController _nameController;
  final TextEditingController _descriptionController = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  static const List<String> _categories = <String>[
    'رواتب',
    'إهلاك',
    'تسويات',
    'مصروفات',
    'إيرادات',
    'أخرى',
  ];

  String? _selectedCategory;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialName ?? '');
    _selectedCategory = _categories.first;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('حفظ كقالب'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _nameController,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'اسم القالب',
                hintText: 'مثال: قيد الرواتب الشهرية',
                border: OutlineInputBorder(),
              ),
              validator: (value) {
                if (value == null || value.trim().isEmpty) {
                  return 'الرجاء إدخال اسم القالب';
                }
                if (value.trim().length < 2) {
                  return 'الاسم يجب أن يكون حرفين على الأقل';
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _selectedCategory,
              decoration: const InputDecoration(
                labelText: 'التصنيف',
                border: OutlineInputBorder(),
              ),
              items: _categories
                  .map((c) => DropdownMenuItem<String>(value: c, child: Text(c)))
                  .toList(),
              onChanged: (value) => setState(() => _selectedCategory = value),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _descriptionController,
              decoration: const InputDecoration(
                labelText: 'وصف مختصر (اختياري)',
                border: OutlineInputBorder(),
              ),
              maxLines: 2,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        ElevatedButton(
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;
            Navigator.pop(context, <String, String?>{
              'name': _nameController.text.trim(),
              'description': _descriptionController.text.trim(),
              'category': _selectedCategory,
            });
          },
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}

/// حوار اختيار قالب من القوالب المحفوظة
class _TemplatePickerDialog extends StatefulWidget {
  const _TemplatePickerDialog({required this.templates});

  final List<Map<String, dynamic>> templates;

  @override
  State<_TemplatePickerDialog> createState() => _TemplatePickerDialogState();
}

class _TemplatePickerDialogState extends State<_TemplatePickerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final filtered = widget.templates.where((tpl) {
      if (_query.isEmpty) return true;
      final name = (tpl['name'] ?? '').toString();
      final category = (tpl['category'] ?? '').toString();
      return name.contains(_query) || category.contains(_query);
    }).toList();

    return AlertDialog(
      title: const Text('استيراد من قالب'),
      content: SizedBox(
        width: 520,
        height: 420,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                hintText: 'بحث بالاسم أو التصنيف…',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (value) => setState(() => _query = value.trim()),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(child: Text('لا توجد قوالب مطابقة'))
                  : ListView.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final tpl = filtered[index];
                        final lines = (tpl['lines'] as List?)?.length ?? 0;
                        final name = (tpl['name'] ?? '').toString();
                        final category = (tpl['category'] ?? '').toString();
                        return ListTile(
                          leading: const Icon(Icons.bookmark_outline),
                          title: Text(name),
                          subtitle: Text(
                            category.isEmpty
                                ? '$lines سطر'
                                : '$category • $lines سطر',
                          ),
                          onTap: () => Navigator.pop(context, tpl),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
      ],
    );
  }
}
