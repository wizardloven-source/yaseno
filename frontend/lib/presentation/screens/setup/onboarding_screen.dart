// lib/presentation/screens/setup/onboarding_screen.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:ya_seen_erp_flutter/services/api_client.dart';
import 'package:ya_seen_erp_flutter/services/onboarding_service.dart';
import 'package:ya_seen_erp_flutter/services/setup_strings.dart';
import 'package:ya_seen_erp_flutter/theme/app_colors.dart';
import 'package:ya_seen_erp_flutter/theme/app_text_styles.dart';

/// قالب دليل الحسابات المبسط (18 حساباً): (code, اسم عربي, اسم إنجليزي, نوع, parent)
const List<List<String>> _chartTemplate = [
  ['1000', 'الأصول', 'Assets', 'asset', ''],
  ['1100', 'الصندوق', 'Cash on hand', 'asset', '1000'],
  ['1200', 'البنوك', 'Banks', 'asset', '1000'],
  ['1300', 'الذمم المدينة', 'Accounts receivable', 'asset', '1000'],
  ['1400', 'المخزون', 'Inventory', 'asset', '1000'],
  ['1500', 'الأصول الثابتة', 'Fixed assets', 'asset', '1000'],
  ['2000', 'الخصوم', 'Liabilities', 'liability', ''],
  ['2100', 'الذمم الدائنة', 'Accounts payable', 'liability', '2000'],
  ['2200', 'الضرائب المستحقة', 'Taxes payable', 'liability', '2000'],
  ['2300', 'القروض', 'Loans', 'liability', '2000'],
  ['3000', 'حقوق الملكية', 'Equity', 'equity', ''],
  ['3100', 'رأس المال', 'Capital', 'equity', '3000'],
  ['3200', 'الأرباح المحتجزة', 'Retained earnings', 'equity', '3000'],
  ['4000', 'الإيرادات', 'Revenue', 'revenue', ''],
  ['4100', 'إيرادات المبيعات', 'Sales revenue', 'revenue', '4000'],
  ['5000', 'تكلفة البضاعة المباعة', 'Cost of goods sold', 'expense', ''],
  ['5100', 'المصاريف التشغيلية', 'Operating expenses', 'expense', ''],
  ['5200', 'مصاريف إدارية وعمومية', 'General & administrative', 'expense', ''],
];

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  static const int _kSteps = 7;

  int _step = 0;
  bool _loading = true;
  bool _busy = false;
  late bool _isAr;
  late SetupL10n _l10n;

  // معلومات الشركة
  final _nameCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _cityCtrl = TextEditingController();
  final _countryCtrl = TextEditingController(text: 'LB');
  final _phoneCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _regCtrl = TextEditingController();
  String _logoBase64 = '';
  String? _nameError;

  // الإعدادات المالية
  int _fiscalMonth = 1;
  bool _multiCurrency = false;

  // دليل الحسابات
  bool _createChart = true;
  bool _chartCreated = false;

  // المستخدمون والأدوار
  bool _createRole = true;
  final _userNameCtrl = TextEditingController();
  final _userFullCtrl = TextEditingController();
  final _userPassCtrl = TextEditingController();
  String? _userError;

  // الخيارات المتقدمة
  final _invPrefixCtrl = TextEditingController(text: 'INV');
  final _invLengthCtrl = TextEditingController(text: '5');
  bool _autoNumber = true;
  bool _enableNotifications = true;
  bool _createMainSite = false;

  // المزامنة السحابية (Google Drive)
  bool _syncLoading = true;
  bool _syncBusy = false;
  Map<String, dynamic> _syncStatus = <String, dynamic>{};
  Map<String, dynamic>? _authPending;
  Timer? _syncTimer;
  String? _credsPath;

  @override
  void initState() {
    super.initState();
    _isAr = true;
    _l10n = const SetupL10n(true);
    _init();
  }

  Future<void> _init() async {
    final lang = await OnboardingService.instance.fetchLanguage();
    final remote = await OnboardingService.instance.fetchOnboarding();
    final local = await OnboardingService.instance.loadData();
    if (!mounted) return;

    final savedCompany = (remote['company'] is Map)
        ? Map<String, dynamic>.from(remote['company'] as Map)
        : Map<String, dynamic>.from(local['company'] is Map ? local['company'] as Map : {});
    final savedFinancial = (remote['financial'] is Map)
        ? Map<String, dynamic>.from(remote['financial'] as Map)
        : Map<String, dynamic>.from(local['financial'] is Map ? local['financial'] as Map : {});
    final prefill = (remote['prefill'] is Map)
        ? Map<String, dynamic>.from(remote['prefill'] as Map)
        : <String, dynamic>{};

    setState(() {
      _isAr = lang.toLowerCase().startsWith('en') || lang == 'fr' ? false : true;
      _l10n = SetupL10n(_isAr);
      _nameCtrl.text = _str(savedCompany['name']);
      _addressCtrl.text = _str(savedCompany['address']);
      _cityCtrl.text = _str(savedCompany['city']);
      _countryCtrl.text = _str(savedCompany['country'], fallback: 'LB');
      _phoneCtrl.text = _str(savedCompany['phone']);
      _emailCtrl.text = _str(savedCompany['email']);
      _regCtrl.text = _str(savedCompany['commercial_registration']);
      _logoBase64 = _str(savedCompany['logo']);

      _fiscalMonth = _int(savedFinancial['fiscal_start_month'], fallback: 1);
      _multiCurrency = savedFinancial['multi_currency_enabled'] == true;

      _invPrefixCtrl.text = _str(prefill['invoice_prefix'], fallback: 'INV');
      _invLengthCtrl.text =
          '${_int(prefill['invoice_number_length'], fallback: 5)}';
      _autoNumber = prefill['auto_generate_number'] != false;
      _enableNotifications = prefill['enable_system_notifications'] != false;

      final s = OnboardingService.instance.state;
      if (s == OnboardingState.fresh || s == OnboardingState.skipped) {
        _step = 0;
      } else {
        _step = OnboardingService.instance.savedStep.clamp(0, _kSteps - 1);
      }
      _loading = false;
    });
  }

  static String _str(dynamic v, {String fallback = ''}) =>
      v is String && v.isNotEmpty ? v : fallback;

  static int _int(dynamic v, {int fallback = 1}) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) {
      final n = int.tryParse(v.trim());
      if (n != null) return n;
    }
    return fallback;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _addressCtrl.dispose();
    _cityCtrl.dispose();
    _countryCtrl.dispose();
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    _regCtrl.dispose();
    _userNameCtrl.dispose();
    _userFullCtrl.dispose();
    _userPassCtrl.dispose();
    _invPrefixCtrl.dispose();
    _invLengthCtrl.dispose();
    _syncTimer?.cancel();
    super.dispose();
  }

  // =========================================================================
  // أفعال
  // =========================================================================

  Future<void> _saveCompany() async {
    final company = <String, dynamic>{
      'name': _nameCtrl.text.trim(),
      'logo': _logoBase64,
      'address': _addressCtrl.text.trim(),
      'city': _cityCtrl.text.trim(),
      'country': _countryCtrl.text.trim().isEmpty ? 'LB' : _countryCtrl.text.trim(),
      'phone': _phoneCtrl.text.trim(),
      'email': _emailCtrl.text.trim(),
      'commercial_registration': _regCtrl.text.trim(),
    };
    await OnboardingService.instance.saveData({'company': company});
    await OnboardingService.instance.saveOnboarding(company: company);
  }

  Future<void> _saveFinancial() async {
    var financial = <String, dynamic>{
      'fiscal_start_month': _fiscalMonth,
      'multi_currency_enabled': _multiCurrency,
    };
    await OnboardingService.instance.saveData({'financial': financial});
    await OnboardingService.instance.saveOnboarding(financial: financial);
  }

  Future<void> _pickLogo() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
      );
      if (result == null || result.files.isEmpty || result.files.single.bytes == null) {
        return;
      }
      final bytes = result.files.single.bytes!;
      setState(() => _logoBase64 = base64Encode(bytes));
    } catch (_) {
      _snack(_l10n.t('errorOccurred') + 'logo');
    }
  }

  Future<void> _createChartAccounts() async {
    setState(() => _busy = true);
    var createdCount = 0;
    final api = ApiClient();
    for (final row in _chartTemplate) {
      try {
        await api.createAccount(
          code: row[0],
          name: _isAr ? row[1] : row[2],
          accountType: row[3],
          parentCode: row[4].isEmpty ? null : row[4],
          currency: 'USD',
          isActive: true,
        );
        createdCount++;
      } catch (_) {
        // حساب موجود مسبقاً أو خطأ -> المتابعة
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _chartCreated = true;
    });
    _snack('${_l10n.t('chartCreated')} ($createdCount)');
  }

  Future<void> _createManagerRole() async {
    final res = await OnboardingService.instance.createRole(
      name: 'مدير النظام',
      displayName: 'مدير النظام',
      description: 'دور كامل الصلاحيات',
      isAdmin: true,
    );
    if (!mounted) return;
    final ok = res['success'] == true || res['message']?.toString().contains('موجود') == true;
    _snack(ok ? _l10n.t('roleCreated') : '${_l10n.t('errorOccurred')} ${res['message']}');
  }

  Future<void> _addUser() async {
    final u = _userNameCtrl.text.trim();
    final p = _userPassCtrl.text;
    setState(() => _userError = null);
    if (u.isEmpty || p.isEmpty) {
      setState(() => _userError = _l10n.t('userEmptyError'));
      return;
    }
    if (p.length < 10) {
      setState(() => _userError = _l10n.t('userWeakError'));
      return;
    }
    setState(() => _busy = true);
    final res = await OnboardingService.instance.createUser(
      username: u,
      password: p,
      fullName: _userFullCtrl.text.trim(),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (res['success'] == true) {
      _userNameCtrl.clear();
      _userFullCtrl.clear();
      _userPassCtrl.clear();
      _snack(_l10n.t('userAdded'));
    } else {
      _snack('${_l10n.t('errorOccurred')} ${res['message'] ?? ''}');
    }
  }

  Future<void> _finish() async {
    setState(() => _busy = true);
    // تطبيق الخيارات المتقدمة
    await OnboardingService.instance.updateSettings(
      invoicing: {
        'invoice_prefix': _invPrefixCtrl.text.trim().isEmpty ? 'INV' : _invPrefixCtrl.text.trim(),
        'invoice_number_length': _int(_invLengthCtrl.text.trim(), fallback: 5),
        'auto_generate_number': _autoNumber,
      },
      notifications: {
        'enable_system_notifications': _enableNotifications,
      },
    );
    if (_createMainSite) {
      final site = await OnboardingService.instance.createSite(
        code: 'MAIN',
        name: _nameCtrl.text.trim().isEmpty ? 'الفرع الرئيسي' : _nameCtrl.text.trim(),
        isDefault: true,
      );
      if (site['success'] == true) {
        _snack(_l10n.t('mainSiteCreated'));
      }
    }
    // حفظ متبقّي البيانات
    if (_nameCtrl.text.trim().isNotEmpty) await _saveCompany();
    // رفع نسخة احتياطية تلقائياً إذا فُعّلت المزامنة واكتمل التفويض
    final syncEnabled = _syncStatus['sync_enabled'] == true;
    final syncReady = _syncStatus['auth_status'] == 'ready';
    if (syncEnabled && syncReady) {
      _snack(_l10n.t('syncSavedLater'));
      OnboardingService.instance.googleSyncNow();
    }
    await OnboardingService.instance.markDone();
    if (!mounted) return;
    setState(() => _busy = false);
    context.go('/setup/tour');
  }

  Future<void> _onNext() async {
    switch (_step) {
      case 0:
        if (_nameCtrl.text.trim().isEmpty) {
          setState(() => _nameError = _l10n.t('nameRequiredError'));
          return;
        }
        setState(() => _nameError = null);
        setState(() => _busy = true);
        await _saveCompany();
        if (!mounted) return;
        setState(() => _busy = false);
        _setStep(1);
        break;
      case 1:
        setState(() => _busy = true);
        await _saveFinancial();
        if (!mounted) return;
        setState(() => _busy = false);
        _setStep(2);
        break;
      case 2:
        if (_createChart && !_chartCreated) {
          final ok = await _confirm(
            title: _l10n.t('chartConfirmTitle'),
            body: _l10n.t('chartConfirmBody'),
            confirmLabel: _l10n.t('next'),
          );
          if (ok == true) await _createChartAccounts();
        }
        if (!mounted) return;
        _setStep(3);
        break;
      case 3:
        if (_createRole) await _createManagerRole();
        if (!mounted) return;
        _setStep(4);
        break;
      case 4:
        _setStep(5);
        break;
      case 5:
        _setStep(6);
        break;
      default:
        break;
    }
  }

  void _setStep(int step) {
    setState(() => _step = step);
    if (step == _kSteps - 1) _syncRefresh(soft: true);
    OnboardingService.instance.saveStep(step);
  }

  Future<void> _onSkip() async {
    final ok = await _confirm(
      title: _l10n.t('skip'),
      body: _l10n.t('skipHint'),
      confirmLabel: _l10n.t('skip'),
    );
    if (ok != true || !mounted) return;
    await OnboardingService.instance.saveStep(_step);
    await OnboardingService.instance.skip();
    if (!mounted) return;
    context.go('/');
  }

  Future<bool?> _confirm({
    required String title,
    required String body,
    required String confirmLabel,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_l10n.t('back')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
    );
  }

  // =========================================================================
  // الواجهة
  // =========================================================================

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    final stepMeta = _stepMeta();
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(stepMeta),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
                child: _buildStep(),
              ),
            ),
            _buildBottomBar(),
          ],
        ),
      ),
    );
  }

  ({IconData icon, String title, Color color}) _stepMeta() {
    switch (_step) {
      case 1:
        return (icon: Icons.account_balance_wallet_outlined, title: _l10n.t('stepFinancial'), color: AppColors.primary);
      case 2:
        return (icon: Icons.menu_book_outlined, title: _l10n.t('stepChart'), color: AppColors.primary);
      case 3:
        return (icon: Icons.people_outline, title: _l10n.t('stepUsers'), color: AppColors.primary);
      case 4:
        return (icon: Icons.upload_file_outlined, title: _l10n.t('stepImport'), color: AppColors.primary);
      case 5:
        return (icon: Icons.tune, title: _l10n.t('stepAdvanced'), color: AppColors.primary);
      case 6:
        return (icon: Icons.cloud_upload_outlined, title: _l10n.t('stepSync'), color: AppColors.primary);
      default:
        return (icon: Icons.business_outlined, title: _l10n.t('stepCompany'), color: AppColors.primary);
    }
  }

  Widget _buildHeader(({IconData icon, String title, Color color}) meta) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [AppColors.primaryDark, AppColors.primary],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.account_balance, color: Colors.white, size: 28),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'YAseen ERP',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'Cairo',
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _busy ? null : _onSkip,
                icon: const Icon(Icons.fast_forward, color: Colors.white70, size: 18),
                label: Text(
                  _l10n.t('skip'),
                  style: const TextStyle(color: Colors.white70),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(meta.icon, color: Colors.white, size: 26),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      meta.title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        fontFamily: 'Cairo',
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${_l10n.t('stepOf')} ${_step + 1} $_kSteps',
                      style: const TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (_step + 1) / _kSteps,
              minHeight: 6,
              backgroundColor: Colors.white24,
              valueColor: const AlwaysStoppedAnimation<Color>(AppColors.successLight),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      decoration: const BoxDecoration(
        color: AppColors.surfaceContainer,
        border: Border(top: BorderSide(color: AppColors.cardBorder)),
      ),
      child: Row(
        children: [
          TextButton(
            onPressed: _busy ? null : _onSkip,
            child: Text(_l10n.t('skip')),
          ),
          const SizedBox(width: 8),
          if (_step > 0)
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _setStep(_step - 1),
              icon: const Icon(Icons.arrow_back),
              label: Text(_l10n.t('back')),
            ),
          const Spacer(),
          if (_step < _kSteps - 1)
            FilledButton.icon(
              onPressed: _busy ? null : _onNext,
              icon: const Icon(Icons.arrow_forward),
              label: Text(_l10n.t('next')),
            )
          else
            FilledButton.icon(
              onPressed: _busy ? null : _finish,
              icon: const Icon(Icons.check),
              label: Text(_l10n.t('finish')),
            ),
        ],
      ),
    );
  }

  Widget _buildStep() {
    switch (_step) {
      case 0:
        return _companyStep();
      case 1:
        return _financialStep();
      case 2:
        return _chartStep();
      case 3:
        return _usersStep();
      case 4:
        return _importStep();
      case 6:
        return _syncStep();
      default:
        return _advancedStep();
    }
  }

  // ---------- شاشة الشركة ----------
  Widget _companyStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_l10n.t('companyTitle'), style: AppTextStyles.headlineMedium),
        const SizedBox(height: 4),
        Text(_l10n.t('companySubtitle'), style: AppTextStyles.bodyMedium),
        const SizedBox(height: 20),
        _labeledField(
          label: _l10n.t('companyName'),
          controller: _nameCtrl,
          hint: _l10n.t('companyNameHint'),
          errorText: _nameError,
        ),
        const SizedBox(height: 12),
        _logoRow(),
        const SizedBox(height: 12),
        _labeledField(label: _l10n.t('companyAddress'), controller: _addressCtrl),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _labeledField(label: _l10n.t('companyCity'), controller: _cityCtrl)),
            const SizedBox(width: 12),
            Expanded(child: _labeledField(label: _l10n.t('companyCountry'), controller: _countryCtrl)),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _labeledField(label: _l10n.t('companyPhone'), controller: _phoneCtrl)),
            const SizedBox(width: 12),
            Expanded(child: _labeledField(label: _l10n.t('companyEmail'), controller: _emailCtrl)),
          ],
        ),
        const SizedBox(height: 12),
        _labeledField(label: _l10n.t('companyReg'), controller: _regCtrl),
      ],
    );
  }

  Widget _logoRow() {
    return Row(
      children: [
        InkWell(
          onTap: _busy ? null : _pickLogo,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: AppColors.primaryContainer,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.inputBorder),
            ),
            child: _logoBase64.isNotEmpty
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(11),
                    child: Image.memory(
                      base64Decode(_logoBase64),
                      width: 70,
                      height: 70,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined),
                    ),
                  )
                : const Icon(Icons.add_photo_alternate_outlined, color: AppColors.primary),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_l10n.t('companyLogo'), style: AppTextStyles.bodyMedium),
              const SizedBox(height: 2),
              Text(
                _logoBase64.isNotEmpty ? _l10n.t('logoPicked') : '',
                style: AppTextStyles.bodySmall.copyWith(color: AppColors.success),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ---------- الشاشة المالية ----------
  Widget _financialStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_l10n.t('financialTitle'), style: AppTextStyles.headlineMedium),
        const SizedBox(height: 4),
        Text(_l10n.t('financialSubtitle'), style: AppTextStyles.bodyMedium),
        const SizedBox(height: 20),
        DropdownButtonFormField<int>(
          initialValue: _fiscalMonth,
          decoration: InputDecoration(
            labelText: _l10n.t('fiscalStartMonth'),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
          items: [
            for (var m = 1; m <= 12; m++)
              DropdownMenuItem(value: m, child: Text(_l10n.monthName(m))),
          ],
          onChanged: (v) => setState(() => _fiscalMonth = v ?? _fiscalMonth),
        ),
        const SizedBox(height: 20),
        Card(
          color: _multiCurrency ? AppColors.primaryContainer : AppColors.surfaceContainer,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: AppColors.cardBorder),
          ),
          child: SwitchListTile(
            value: _multiCurrency,
            onChanged: (v) => setState(() => _multiCurrency = v),
            title: Text(_l10n.t('multiCurrency')),
            subtitle: Text(_l10n.t('multiCurrencyDesc')),
            activeTrackColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  // ---------- دليل الحسابات ----------
  Widget _chartStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_l10n.t('chartTitle'), style: AppTextStyles.headlineMedium),
        const SizedBox(height: 4),
        Text(_l10n.t('chartSubtitle'), style: AppTextStyles.bodyMedium),
        const SizedBox(height: 16),
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: AppColors.cardBorder),
          ),
          child: CheckboxListTile(
            value: _createChart,
            onChanged: _chartCreated
                ? null
                : (v) => setState(() => _createChart = v ?? false),
            title: Text(_l10n.t('chartCreateLabel')),
            subtitle: Text(_l10n.t('chartCreateDesc')),
            activeColor: AppColors.primary,
          ),
        ),
        const SizedBox(height: 16),
        _buildChartPreview(),
        const SizedBox(height: 12),
        if (_chartCreated)
          Text(_l10n.t('chartCreated'), style: AppTextStyles.bodyMedium.copyWith(color: AppColors.success)),
      ],
    );
  }

  Widget _buildChartPreview() {
    final rows = _chartTemplate.map((row) {
      final indent = row[4].isEmpty ? 0.0 : 16.0;
      return Row(
        children: [
          if (_isAr) ...[
            Expanded(
              flex: 3,
              child: Text(row[0], style: const TextStyle(fontFamily: 'monospace')),
            ),
            Expanded(
              flex: 6,
              child: Padding(
                padding: EdgeInsets.only(right: indent),
                child: Text(row[1], style: AppTextStyles.bodyMedium),
              ),
            ),
          ] else ...[
            Expanded(
              flex: 6,
              child: Padding(
                padding: EdgeInsets.only(left: indent),
                child: Text(row[2], style: AppTextStyles.bodyMedium),
              ),
            ),
            Expanded(
              flex: 3,
              child: Text(row[0], textAlign: TextAlign.end, style: const TextStyle(fontFamily: 'monospace')),
            ),
          ],
        ],
      );
    }).toList();

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_l10n.t('chartCreateDesc'), style: AppTextStyles.titleSmall),
          const SizedBox(height: 8),
          ...rows,
        ],
      ),
    );
  }

  // ---------- المستخدمون والأدوار ----------
  Widget _usersStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_l10n.t('usersTitle'), style: AppTextStyles.headlineMedium),
        const SizedBox(height: 4),
        Text(_l10n.t('usersSubtitle'), style: AppTextStyles.bodyMedium),
        const SizedBox(height: 12),
        Card(
          color: AppColors.infoContainer,
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                const Icon(Icons.admin_panel_settings, color: AppColors.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _l10n.t('usersAdminNote'),
                    style: AppTextStyles.bodyMedium,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: AppColors.cardBorder),
          ),
          child: Row(
            children: [
              Expanded(
                child: CheckboxListTile(
                  value: _createRole,
                  onChanged: (v) => setState(() => _createRole = v ?? false),
                  title: Text(_l10n.t('createManagerRole')),
                  subtitle: Text(_l10n.t('createManagerRoleDesc')),
                  activeColor: AppColors.primary,
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 12, right: 12),
                child: IconButton(
                  tooltip: _l10n.t('createManagerRole'),
                  onPressed: _busy ? null : _createManagerRole,
                  icon: const Icon(Icons.bolt, color: AppColors.primary),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Text(_l10n.t('addUserTitle'), style: AppTextStyles.titleMedium),
        const SizedBox(height: 12),
        _labeledField(label: _l10n.t('username'), controller: _userNameCtrl),
        const SizedBox(height: 12),
        _labeledField(label: _l10n.t('fullName'), controller: _userFullCtrl),
        const SizedBox(height: 12),
        _labeledField(
          label: _l10n.t('password'),
          controller: _userPassCtrl,
          obscure: true,
          errorText: _userError,
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _busy ? null : _addUser,
            icon: const Icon(Icons.person_add),
            label: Text(_l10n.t('addUserBtn')),
          ),
        ),
        const SizedBox(height: 8),
        Text(_l10n.t('addUserHint'), style: AppTextStyles.bodySmall),
      ],
    );
  }

  // ---------- الاستيراد ----------
  Widget _importStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_l10n.t('importTitle'), style: AppTextStyles.headlineMedium),
        const SizedBox(height: 4),
        Text(_l10n.t('importSubtitle'), style: AppTextStyles.bodyMedium),
        const SizedBox(height: 24),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: AppColors.primaryContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            children: [
              const Icon(Icons.upload_file, size: 56, color: AppColors.primary),
              const SizedBox(height: 12),
              Text(
                _l10n.t('importSubtitle'),
                textAlign: TextAlign.center,
                style: AppTextStyles.bodyMedium,
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _busy
                ? null
                : () => context.push('/import-center'),
            icon: const Icon(Icons.open_in_new),
            label: Text(_l10n.t('importOpen')),
          ),
        ),
        const SizedBox(height: 8),
        Center(child: Text(_l10n.t('importLaterHint'), style: AppTextStyles.bodySmall)),
      ],
    );
  }

  // ---------- الخيارات المتقدمة ----------
  Widget _advancedStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_l10n.t('advancedTitle'), style: AppTextStyles.headlineMedium),
        const SizedBox(height: 4),
        Text(_l10n.t('advancedSubtitle'), style: AppTextStyles.bodyMedium),
        const SizedBox(height: 16),
        _card(
          expand: true,
          title: _l10n.t('advInvoicing'),
          subtitle: _l10n.t('advInvoicingDesc'),
          icon: Icons.tag,
          child: Column(
            children: [
              _labeledField(label: _l10n.t('advInvoicePrefix'), controller: _invPrefixCtrl),
              const SizedBox(height: 12),
              _labeledField(label: _l10n.t('advInvoiceLength'), controller: _invLengthCtrl),
              const SizedBox(height: 8),
              SwitchListTile(
                value: _autoNumber,
                onChanged: (v) => setState(() => _autoNumber = v),
                title: Text(_l10n.t('advAutoNumber')),
                activeTrackColor: AppColors.primary,
                contentPadding: EdgeInsets.zero,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _card(
          expand: false,
          title: _l10n.t('advOpeningBalances'),
          subtitle: _l10n.t('advOpeningBalancesDesc'),
          icon: Icons.balance,
          trailing: TextButton(
            onPressed: () => context.push('/opening-balances'),
            child: Text(_l10n.t('advOpeningOpen')),
          ),
        ),
        const SizedBox(height: 12),
        _card(
          expand: false,
          title: _l10n.t('advMainSite'),
          subtitle: _l10n.t('advMainSiteDesc'),
          icon: Icons.store_outlined,
          trailing: Switch(
            value: _createMainSite,
            onChanged: (v) => setState(() => _createMainSite = v),
            activeTrackColor: AppColors.primary,
          ),
        ),
        const SizedBox(height: 12),
        _card(
          expand: false,
          title: _l10n.t('advNotifications'),
          subtitle: _l10n.t('advNotificationsDesc'),
          icon: Icons.notifications_outlined,
          trailing: Switch(
            value: _enableNotifications,
            onChanged: (v) => setState(() => _enableNotifications = v),
            activeTrackColor: AppColors.primary,
          ),
        ),
        const SizedBox(height: 12),
        _card(
          expand: false,
          title: _l10n.t('advPermissions'),
          subtitle: _l10n.t('advPermissionsDesc'),
          icon: Icons.manage_accounts_outlined,
        ),
      ],
    );
  }

  // =========================================================================
  // المزامنة السحابية
  // =========================================================================

  String? _credentialsRaw;

  Future<void> _syncRefresh({bool soft = false}) async {
    if (soft && _syncLoading) return;
    if (!soft) setState(() => _syncLoading = true);
    final res = await OnboardingService.instance.googleSyncStatus();
    if (!mounted) return;
    final data = (res['data'] is Map)
        ? Map<String, dynamic>.from(res['data'] as Map)
        : <String, dynamic>{};
    setState(() {
      _syncStatus = data;
      _syncLoading = false;
    });
    _syncWatchPending();
  }

  void _syncWatchPending() {
    final st = _syncStatus['auth_status'];
    if (st == 'pending') {
      _syncTimer ??= Timer.periodic(
        const Duration(seconds: 5),
        (_) => _syncRefresh(soft: true),
      );
    } else {
      _syncTimer?.cancel();
      _syncTimer = null;
    }
  }

  Future<void> _pickCredentials() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (picked == null || picked.files.isEmpty) return;
    final path = picked.files.single.path;
    if (path == null) {
      _snack(_l10n.t('syncInvalidCreds'));
      return;
    }
    try {
      final content = await File(path).readAsString();
      if (!mounted) return;
      setState(() {
        _credentialsRaw = content;
        _credsPath = path.split(Platform.pathSeparator).last;
      });
      _snack('${_l10n.t('syncFileSelected')}${_credsPath}');
    } catch (_) {
      _snack(_l10n.t('syncInvalidCreds'));
    }
  }

  Future<void> _saveCredentials() async {
    final raw = _credentialsRaw;
    if (raw == null || raw.isEmpty) {
      _snack(_l10n.t('syncInvalidCreds'));
      return;
    }
    setState(() => _syncBusy = true);
    final res = await OnboardingService.instance.uploadGoogleCredentials(raw);
    if (!mounted) return;
    setState(() => _syncBusy = false);
    if (res['success'] == true) {
      _snack(_l10n.t('syncCredsSaved'));
      _syncRefresh();
    } else {
      _snack(_l10n.t('syncInvalidCreds'));
    }
  }

  Future<void> _startGoogleAuth() async {
    if (_syncBusy) return;
    setState(() => _syncBusy = true);
    final res = await OnboardingService.instance.startGoogleAuth();
    if (!mounted) return;
    setState(() => _syncBusy = false);
    if (res['success'] == true && res['data'] is Map) {
      setState(() {
        _authPending = Map<String, dynamic>.from(res['data'] as Map);
        _syncStatus = {..._syncStatus, 'auth_status': 'pending'};
      });
      _syncWatchPending();
    } else {
      _snack('${_l10n.t('errorOccurred')}${res['message'] ?? ''}');
    }
  }

  Future<void> _resetGoogleAuth() async {
    final ok = await _confirm(
      title: _l10n.t('syncReset'),
      body: _l10n.t('syncResetDone'),
      confirmLabel: _l10n.t('syncReset'),
    );
    if (ok != true || !mounted) return;
    setState(() => _syncBusy = true);
    await OnboardingService.instance.resetGoogleAuth();
    if (!mounted) return;
    setState(() {
      _syncBusy = false;
      _authPending = null;
    });
    _syncRefresh();
  }

  Future<void> _onToggleSync(bool value) async {
    setState(() => _syncStatus = {..._syncStatus, 'sync_enabled': value});
    final res = await OnboardingService.instance.setGoogleSyncEnabled(value);
    if (!mounted) return;
    if (res['success'] != true) {
      setState(() => _syncStatus = {..._syncStatus, 'sync_enabled': !value});
      _snack(_l10n.t('errorOccurred'));
    }
  }

  Future<void> _syncNowNow() async {
    if (_syncBusy) return;
    setState(() => _syncBusy = true);
    _snack(_l10n.t('syncUploading'));
    final res = await OnboardingService.instance.googleSyncNow();
    if (!mounted) return;
    setState(() => _syncBusy = false);
    if (res['success'] == true) {
      _snack(_l10n.t('syncDone'));
    } else {
      _snack('${_l10n.t('errorOccurred')}${res['message'] ?? ''}');
    }
    _syncRefresh();
  }

  Widget _syncStep() {
    if (_syncLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_l10n.t('syncTitle'), style: AppTextStyles.headlineMedium),
        const SizedBox(height: 4),
        Text(_l10n.t('syncSubtitle'), style: AppTextStyles.bodyMedium),
        const SizedBox(height: 16),
        _syncCredsCard(),
        const SizedBox(height: 12),
        _syncAuthCard(),
        const SizedBox(height: 12),
        _syncControlCard(),
        const SizedBox(height: 12),
        _syncNowCard(),
        const SizedBox(height: 12),
        _syncLastCard(),
      ],
    );
  }

  Widget _syncCredsCard() {
    final hasCreds = _syncStatus['has_credentials'] == true;
    return _card(
      expand: true,
      title: _l10n.t('syncNeedCreds'),
      subtitle: _l10n.t('syncSubtitle'),
      icon: Icons.key_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hasCreds)
            Row(
              children: [
                const Icon(Icons.check_circle_outline, color: AppColors.success, size: 20),
                const SizedBox(width: 8),
                Expanded(child: Text(_credsPath ?? 'credentials.json')),
              ],
            )
          else
            const SizedBox.shrink(),
          const SizedBox(height: 10),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _syncBusy ? null : _pickCredentials,
                icon: const Icon(Icons.upload_file),
                label: Text(_l10n.t('syncPickCreds')),
              ),
              const SizedBox(width: 8),
              if (_credentialsRaw != null)
                FilledButton(
                  onPressed: _syncBusy ? null : _saveCredentials,
                  child: Text(_l10n.t('syncSaveCreds')),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _syncAuthCard() {
    final authStatus = _syncStatus['auth_status'] ?? 'none';
    final waiting = authStatus == 'pending' || _authPending != null;

    Widget? content;
    if (authStatus == 'ready' && !waiting) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.cloud_done_outlined, color: AppColors.success, size: 22),
              const SizedBox(width: 8),
              Text('${_l10n.t('syncReady')} • ${_l10n.t('syncConnectedAs')}${_syncStatus['account_email'] ?? ''}',
                  style: AppTextStyles.bodyMedium),
            ],
          ),
          const SizedBox(height: 10),
          TextButton.icon(
            onPressed: _syncBusy ? null : _resetGoogleAuth,
            icon: const Icon(Icons.link_off),
            label: Text(_l10n.t('syncReset')),
          ),
        ],
      );
    } else if (waiting) {
      final url = _authPending?['verification_url'] ?? '';
      final code = _authPending?['user_code'] ?? '';
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(_l10n.t('syncWaiting'))),
            ],
          ),
          const SizedBox(height: 12),
          Text(_l10n.t('syncAuthUrl'), style: AppTextStyles.bodySmall),
          SelectableText('http://$url', style: const TextStyle(fontFamily: 'monospace')),
          const SizedBox(height: 8),
          Text(_l10n.t('syncAuthCode'), style: AppTextStyles.bodySmall),
          Row(
            children: [
              SelectableText(code, style: const TextStyle(fontFamily: 'monospace', fontSize: 22)),
              const SizedBox(width: 12),
              IconButton(
                tooltip: _l10n.t('syncCopyCode'),
                icon: const Icon(Icons.copy, size: 20),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: code));
                  _snack(_l10n.t('syncCopied'));
                },
              ),
            ],
          ),
        ],
      );
    } else {
      final errMsg = _syncStatus['auth_message'] ?? '';
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FilledButton.icon(
            onPressed: _syncBusy ? null : _startGoogleAuth,
            icon: const Icon(Icons.cloud_upload_outlined),
            label: Text(_l10n.t('syncAuthBtn')),
          ),
          if (errMsg.toString().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(errMsg.toString(), style: AppTextStyles.bodySmall),
          ],
        ],
      );
    }

    return _card(
      expand: true,
      title: _l10n.t('syncAuthDialogTitle'),
      subtitle: waiting ? _l10n.t('syncPending') : _l10n.t('syncNotAuth'),
      icon: Icons.verified_user_outlined,
      child: content,
    );
  }

  Widget _syncControlCard() {
    final syncOn = _syncStatus['sync_enabled'] == true;
    return _card(
      expand: false,
      title: _l10n.t('syncEnable'),
      subtitle: _l10n.t('syncEnableDesc'),
      icon: Icons.sync_outlined,
      trailing: Switch(
        value: syncOn,
        onChanged: _onToggleSync,
        activeTrackColor: AppColors.primary,
      ),
      child: const SizedBox.shrink(),
    );
  }

  Widget _syncNowCard() {
    final ready = _syncStatus['auth_status'] == 'ready';
    return _card(
      expand: false,
      title: _l10n.t('syncNow'),
      subtitle: ready ? '' : _l10n.t('syncNotConfigured'),
      icon: Icons.cloud_upload_outlined,
      trailing: FilledButton.icon(
        onPressed: (ready && !_syncBusy) ? _syncNowNow : null,
        icon: const Icon(Icons.refresh),
        label: Text(_l10n.t('syncNow')),
      ),
    );
  }

  Widget _syncLastCard() {
    final lastAt = _syncStatus['last_sync_at'] ?? '';
    final lastMsg = _syncStatus['last_sync_message'] ?? '';
    if (lastAt.toString().isEmpty && lastMsg.toString().isEmpty) {
      return const SizedBox.shrink();
    }
    return _card(
      expand: true,
      title: _l10n.t('syncLastSync'),
      subtitle: lastAt.toString(),
      icon: Icons.history,
      child: Text(lastMsg.toString(), style: AppTextStyles.bodySmall),
    );
  }

  Widget _card({
    required String title,
    required String subtitle,
    required IconData icon,
    Widget? trailing,
    Widget? child,
    bool expand = false,
  }) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.cardBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Row(
              children: [
                Icon(icon, color: AppColors.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: AppTextStyles.titleSmall),
                      const SizedBox(height: 2),
                      Text(subtitle, style: AppTextStyles.bodySmall),
                    ],
                  ),
                ),
                if (trailing != null) trailing,
              ],
            ),
            if (expand && child != null) ...[
              const SizedBox(height: 12),
              child,
            ],
          ],
        ),
      ),
    );
  }

  Widget _labeledField({
    required String label,
    required TextEditingController controller,
    String? hint,
    String? errorText,
    bool obscure = false,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        errorText: errorText,
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}