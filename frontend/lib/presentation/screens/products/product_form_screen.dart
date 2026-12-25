import 'package:flutter/material.dart';
import 'package:decimal/decimal.dart';
import '../../../data/models/product_model.dart';
import '../../../data/repositories/product_repository.dart';
import '../../../services/api_service.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../widgets/app_widgets.dart';
import '../../../utils/currency_helper.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/app_dialog.dart';

class ProductFormScreen extends StatefulWidget {
  final Product? product;
  final String? productId;

  const ProductFormScreen({super.key, this.product, this.productId});

  @override
  State<ProductFormScreen> createState() => _ProductFormScreenState();
}

class _ProductFormScreenState extends State<ProductFormScreen>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  bool _isLoading = false;
  bool _isEditing = false;

  // Controllers
  final _codeController = TextEditingController();
  final _nameController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _categoryController = TextEditingController();
  final _unitPriceController = TextEditingController();
  final _taxRateController = TextEditingController();
  final _stockQuantityController = TextEditingController();
  final _barcodeController = TextEditingController();
  final _baseUnitController = TextEditingController(text: 'قطعة');
  final _purchasePriceController = TextEditingController();
  final _wholesalePriceController = TextEditingController();
  final _minStockController = TextEditingController();
  final _maxStockController = TextEditingController();

  String _selectedCurrency = 'USD';
  String _selectedUnit = 'قطعة';
  bool _isActive = true;
  List<String> _currencies = [];
  final List<String> _units = [
    'قطعة',
    'علبة',
    'كرتونة',
    'كغ',
    'طن',
    'لتر',
    'متر',
    'حبة',
    'طرد',
  ];
  final List<String> _categories = [
    'إلكترونيات',
    'ملابس',
    'أثاث',
    'مواد غذائية',
    'مواد بناء',
    'أدوات مكتبية',
    'خدمات',
    'أخرى',
  ];

  void _generateBarcode() {
    final now = DateTime.now().millisecondsSinceEpoch.toString();
    final randomSuffix = (1000 + (DateTime.now().microsecond % 9000)).toString();
    final generated = '${now.substring(now.length - 8)}$randomSuffix';
    setState(() {
      _barcodeController.text = generated;
    });
  }

  // ── تبويبات المنتج (البيانات / الوحدات / أرصدة المستودعات) ────────────────
  TabController? _tabController;

  /// معرّف المنتج المستخدم في استدعاءات الوحدات وأرصدة المستودعات
  String? get _productKey {
    final fromWidget = widget.product?.id;
    if (fromWidget != null && fromWidget.isNotEmpty) return fromWidget;
    final fromId = widget.productId;
    if (fromId != null && fromId.isNotEmpty) return fromId;
    final loaded = _loadedProductId;
    if (loaded != null && loaded.isNotEmpty) return loaded;
    return null;
  }

  /// معرّف المنتج كما عاد من الخادم عند تحميل سجل قائم
  String? _loadedProductId;
  String _productBaseUnit = 'قطعة';

  // حالة تبويب الوحدات والباركود
  List<Map<String, dynamic>> _productUnits = [];
  bool _isLoadingUnits = false;
  String? _unitsError;

  // الحالة تبويب أرصدة المستودعات
  Map<String, dynamic>? _warehouseStock;
  bool _isLoadingWarehouses = false;
  String? _warehousesError;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadCurrencies();
    _isEditing = widget.product != null || (widget.productId != null && widget.productId!.isNotEmpty);
    if (widget.product != null) {
      _fillForm();
    } else if (_isEditing) {
      _loadRecord();
    }
  }

  @override
  void dispose() {
    _tabController?.dispose();
    _codeController.dispose();
    _nameController.dispose();
    _descriptionController.dispose();
    _categoryController.dispose();
    _unitPriceController.dispose();
    _taxRateController.dispose();
    _stockQuantityController.dispose();
    _barcodeController.dispose();
    _baseUnitController.dispose();
    _purchasePriceController.dispose();
    _wholesalePriceController.dispose();
    _minStockController.dispose();
    _maxStockController.dispose();
    super.dispose();
  }

  Future<void> _loadCurrencies() async {
    await CurrencyHelper.load();
    if (mounted) {
      setState(() {
        _currencies = CurrencyHelper.currencyCodes;
        if (!_currencies.contains(_selectedCurrency)) {
          _selectedCurrency = CurrencyHelper.baseCurrency;
        }
      });
    }
  }

  Future<void> _loadRecord() async {
    setState(() => _isLoading = true);
    try {
      final product = await ProductRepository.getProduct(widget.productId!);
      if (product != null) {
        _loadedProductId = product.id;
        _productBaseUnit = product.baseUnit;
        _fillFromProduct(product);
      } else {
        if (mounted) {
          AppToast.error(context, 'المنتج غير موجود');
          Navigator.pop(context);
        }
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, ErrorUtils.sanitize(e));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _fillFromProduct(Product product) {
    _codeController.text = product.code;
    _nameController.text = product.name;
    _descriptionController.text = product.description ?? '';
    _categoryController.text = product.category ?? '';
    _unitPriceController.text = formatMoney(product.unitPrice);
    _taxRateController.text = formatMoney(product.taxRate);
    _stockQuantityController.text = product.stockQuantity.toString();
    _barcodeController.text = product.barcode ?? '';
    _selectedUnit = _units.contains(product.baseUnit) ? product.baseUnit : 'قطعة';
    _baseUnitController.text = _selectedUnit;
    _purchasePriceController.text = formatMoney(product.purchasePrice);
    _wholesalePriceController.text = formatMoney(product.wholesalePrice);
    _minStockController.text = formatMoney(product.minStock);
    _maxStockController.text = formatMoney(product.maxStock);
    _selectedCurrency = product.currency;
    _isActive = product.isActive;
  }

  void _fillForm() {
    final product = widget.product!;
    _codeController.text = product.code;
    _nameController.text = product.name;
    _descriptionController.text = product.description ?? '';
    _categoryController.text = product.category ?? '';
    _unitPriceController.text = formatMoney(product.unitPrice);
    _taxRateController.text = formatMoney(product.taxRate);
    _stockQuantityController.text = product.stockQuantity.toString();
    _barcodeController.text = product.barcode ?? '';
    _selectedUnit = _units.contains(product.baseUnit) ? product.baseUnit : 'قطعة';
    _baseUnitController.text = _selectedUnit;
    _purchasePriceController.text = formatMoney(product.purchasePrice);
    _wholesalePriceController.text = formatMoney(product.wholesalePrice);
    _minStockController.text = formatMoney(product.minStock);
    _maxStockController.text = formatMoney(product.maxStock);
    _selectedCurrency = product.currency;
    _isActive = product.isActive;
  }

  // ===========================================================================
  // تبويب: الوحدات والباركود
  // ===========================================================================

  Future<void> _loadUnits() async {
    final key = _productKey;
    if (key == null) {
      setState(() {
        _productUnits = [];
        _isLoadingUnits = false;
      });
      return;
    }
    setState(() {
      _isLoadingUnits = true;
      _unitsError = null;
    });
    try {
      final units = await ApiService().getProductUnits(key);
      if (!mounted) return;
      setState(() {
        _productUnits = units;
        _isLoadingUnits = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _unitsError = ErrorUtils.sanitize(e);
        _isLoadingUnits = false;
      });
    }
  }

  Future<void> _addUnit() async {
    final key = _productKey;
    if (key == null) return;
    final created = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => _ProductUnitDialog(
        baseUnit:
            _selectedUnit.isEmpty ? _productBaseUnit : _selectedUnit,
      ),
    );
    if (created == null) return;
    try {
      await ApiService().createProductUnit(key, created);
      if (!mounted) return;
      AppToast.success(context, 'تمت إضافة الوحدة بنجاح');
      await _loadUnits();
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    }
  }

  Future<void> _deleteUnit(Map<String, dynamic> unit) async {
    final id = unit['id'];
    if (id is! int) return;
    final confirmed = await AppDialog.confirm(
      context,
      title: 'تأكيد الحذف',
      message: 'هل تريد حذف الوحدة "${unit['name'] ?? ''}"؟',
      confirmLabel: 'حذف',
      danger: true,
    );
    if (confirmed != true) return;
    try {
      await ApiService().deleteProductUnit(id);
      if (!mounted) return;
      AppToast.success(context, 'تم حذف الوحدة بنجاح');
      await _loadUnits();
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    }
  }

  // ===========================================================================
  // تبويب: أرصدة المستودعات
  // ===========================================================================

  Future<void> _loadWarehouseStock() async {
    final key = _productKey;
    if (key == null) {
      setState(() {
        _warehouseStock = null;
        _isLoadingWarehouses = false;
      });
      return;
    }
    setState(() {
      _isLoadingWarehouses = true;
      _warehousesError = null;
    });
    try {
      final data = await ApiService().getProductWarehouseStock(key);
      if (!mounted) return;
      setState(() {
        _warehouseStock = data;
        _isLoadingWarehouses = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _warehousesError = ErrorUtils.sanitize(e);
        _isLoadingWarehouses = false;
      });
    }
  }

  Future<void> _saveProduct() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);

    try {
      final product = Product(
        id: widget.product?.id ?? '',
        code: _codeController.text.trim(),
        name: _nameController.text.trim(),
        description: _descriptionController.text.trim().isNotEmpty ? _descriptionController.text.trim() : null,
        category: _categoryController.text.trim().isNotEmpty ? _categoryController.text.trim() : null,
        unitPrice: parseMoney(_unitPriceController.text) ?? Decimal.zero,
        currency: _selectedCurrency,
        taxRate: parseMoney(_taxRateController.text) ?? Decimal.zero,
        stockQuantity: int.tryParse(_stockQuantityController.text) ?? 0,
        isActive: _isActive,
        createdAt: widget.product?.createdAt ?? DateTime.now(),
        updatedAt: DateTime.now(),
        version: widget.product?.version ?? 1,
        barcode: _barcodeController.text.trim().isNotEmpty ? _barcodeController.text.trim() : null,
        baseUnit: _selectedUnit,
        purchasePrice: parseMoney(_purchasePriceController.text) ?? Decimal.zero,
        wholesalePrice: parseMoney(_wholesalePriceController.text) ?? Decimal.zero,
        minStock: parseMoney(_minStockController.text) ?? Decimal.zero,
        maxStock: parseMoney(_maxStockController.text) ?? Decimal.zero,
      );

      Product? result;
      if (_isEditing) {
        result = await ProductRepository.updateProduct(product);
      } else {
        result = await ProductRepository.createProduct(product);
      }

      if (result != null) {
        if (mounted) {
          AppToast.success(context, _isEditing ? 'تم تحديث المنتج بنجاح' : 'تم إنشاء المنتج بنجاح');
          Navigator.pop(context, true);
        }
      } else {
        throw Exception('فشل في حفظ البيانات');
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, ErrorUtils.sanitize(e));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        body: LoadingState(skeleton: false),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? 'تعديل منتج' : 'إضافة منتج جديد'),
        centerTitle: true,
        actions: [
          if (_isEditing)
            IconButton(
              icon: const Icon(Icons.delete),
              onPressed: () => _deleteProduct(),
            ),
        ],
      ),
      body: Column(
        children: [
          Material(
            color: AppColors.surfaceVariant,
            child: TabBar(
              controller: _tabController,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelColor: AppColors.primary,
              unselectedLabelColor: AppColors.textMuted,
              indicatorColor: AppColors.primary,
              onTap: (index) {
                if (index == 1 && _productUnits.isEmpty) _loadUnits();
                if (index == 2 && _warehouseStock == null) {
                  _loadWarehouseStock();
                }
              },
              tabs: const [
                Tab(icon: Icon(Icons.edit_note), text: 'بيانات المنتج'),
                Tab(
                  icon: Icon(Icons.qr_code_2),
                  text: 'الوحدات والباركود',
                ),
                Tab(
                  icon: Icon(Icons.warehouse_outlined),
                  text: 'أرصدة المستودعات',
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildDetailsTab(),
                _buildUnitsTab(),
                _buildWarehouseTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // التبويب الأول: بيانات المنتج
  // ===========================================================================

  Widget _buildDetailsTab() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
              // كود المنتج
              TextFormField(
                controller: _codeController,
                decoration: const InputDecoration(
                  labelText: 'كود المنتج *',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.code),
                  helperText: 'مثال: P001',
                ),
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'يرجى إدخال كود المنتج';
                  }
                  if (value.length < 2) {
                    return 'الكود يجب أن يكون على الأقل حرفين';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),

              // اسم المنتج
              TextFormField(
                controller: _nameController,
                decoration: const InputDecoration(
                  labelText: 'اسم المنتج *',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.production_quantity_limits),
                ),
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'يرجى إدخال اسم المنتج';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),

              // الباركود مع زر التوليد التلقائي
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _barcodeController,
                      decoration: const InputDecoration(
                        labelText: 'الباركود',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.qr_code_scanner),
                        helperText: 'أدخل الباركود أو اضغط على توليد',
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Tooltip(
                    message: 'توليد باركود تلقائي',
                    child: ElevatedButton.icon(
                      onPressed: _generateBarcode,
                      icon: const Icon(Icons.auto_awesome),
                      label: const Text('توليد'),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // الوصف
              TextFormField(
                controller: _descriptionController,
                decoration: const InputDecoration(
                  labelText: 'الوصف',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.description),
                ),
                maxLines: 3,
              ),
              const SizedBox(height: 16),

              // وحدة القياس والتصنيف
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _units.contains(_selectedUnit) ? _selectedUnit : _units.first,
                      decoration: const InputDecoration(
                        labelText: 'وحدة القياس الأساسية *',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.straighten),
                      ),
                      items: _units.map((unit) {
                        return DropdownMenuItem(
                          value: unit,
                          child: Text(unit),
                        );
                      }).toList(),
                      onChanged: (value) {
                        if (value != null) {
                          setState(() {
                            _selectedUnit = value;
                            _baseUnitController.text = value;
                          });
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _categoryController.text.isNotEmpty ? _categoryController.text : null,
                      decoration: const InputDecoration(
                        labelText: 'التصنيف',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.category),
                      ),
                      items: _categories.map((category) {
                        return DropdownMenuItem(
                          value: category,
                          child: Text(category),
                        );
                      }).toList(),
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => _categoryController.text = value);
                        }
                      },
                      onSaved: (value) => _categoryController.text = value ?? '',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // أسعار البيع والتكلفة
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _unitPriceController,
                      decoration: const InputDecoration(
                        labelText: 'سعر البيع (التجزئة) *',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.attach_money),
                      ),
                      keyboardType: TextInputType.number,
                      validator: (value) {
                        if (value == null || value.isEmpty) {
                          return 'يرجى إدخال السعر';
                        }
                        final price = parseMoney(value);
                        if (price == null || price < Decimal.zero) {
                          return 'يرجى إدخال سعر صحيح';
                        }
                        return null;
                      },
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: TextFormField(
                      controller: _wholesalePriceController,
                      decoration: const InputDecoration(
                        labelText: 'سعر الجملة',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.price_change),
                      ),
                      keyboardType: TextInputType.number,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _purchasePriceController,
                      decoration: const InputDecoration(
                        labelText: 'سعر الشراء (التكلفة)',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.shopping_bag_outlined),
                      ),
                      keyboardType: TextInputType.number,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _selectedCurrency,
                      decoration: const InputDecoration(
                        labelText: 'العملة',
                        border: OutlineInputBorder(),
                      ),
                      items: _currencies.map((currency) {
                        return DropdownMenuItem(
                          value: currency,
                          child: Text(currency),
                        );
                      }).toList(),
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => _selectedCurrency = value);
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // نسبة الضريبة
              TextFormField(
                controller: _taxRateController,
                decoration: const InputDecoration(
                  labelText: 'نسبة الضريبة (%)',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.percent),
                  suffixText: '%',
                ),
                keyboardType: TextInputType.number,
                validator: (value) {
                  if (value != null && value.isNotEmpty) {
                    final tax = parseMoney(value);
                    if (tax != null && (tax < Decimal.zero || tax > Decimal.fromInt(100))) {
                      return 'نسبة الضريبة يجب أن تكون بين 0 و 100';
                    }
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),

              // كمية المخزون وتنبيه النواقص
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _stockQuantityController,
                      decoration: const InputDecoration(
                        labelText: 'الرصيد الحالي بالمخزون',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.inventory),
                      ),
                      keyboardType: TextInputType.number,
                      validator: (value) {
                        if (value != null && value.isNotEmpty) {
                          final stock = int.tryParse(value);
                          if (stock != null && stock < 0) {
                            return 'كمية المخزون لا يمكن أن تكون سالبة';
                          }
                        }
                        return null;
                      },
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: TextFormField(
                      controller: _minStockController,
                      decoration: const InputDecoration(
                        labelText: 'الحد الأدنى (تنبيه النواقص)',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.warning_amber),
                        helperText: 'يُنبّه عند وصول المخزون لهذا الحد',
                      ),
                      keyboardType: TextInputType.number,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // الحالة (نشط/غير نشط)
              SwitchListTile(
                title: const Text('المنتج نشط'),
                value: _isActive,
                onChanged: (value) {
                  setState(() => _isActive = value);
                },
                secondary: Icon(
                  _isActive ? Icons.check_circle : Icons.cancel,
                  color: _isActive ? AppColors.success : AppColors.danger,
                ),
                tileColor: _isActive ? AppColors.successContainer : AppColors.surfaceVariant,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              const SizedBox(height: 24),

              // أزرار الحفظ
              Row(
                children: [
                  Expanded(
                    child: AppButton(
                      onPressed: _saveProduct,
                      loading: _isLoading,
                      expanded: true,
                      icon: _isEditing ? Icons.update : Icons.add,
                      label: _isEditing ? 'تحديث المنتج' : 'إضافة المنتج',
                      variant: AppButtonVariant.success,
                    ),
                  ),
                  if (_isEditing) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(context),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          foregroundColor: AppColors.buttonCancel,
                          side: const BorderSide(color: AppColors.buttonCancel),
                        ),
                        child: const Text('إلغاء'),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
    );
  }

  // ===========================================================================
  // التبويب الثاني: الوحدات والباركود
  // ===========================================================================

  Widget _buildUnitsTab() {
    if (_productKey == null) {
      return const EmptyState(
        icon: Icons.qr_code_2,
        title: 'احفظ المنتج أولاً',
        message: 'تُضاف وحدات القياس والباركودات الفرعية بعد حفظ بيانات المنتج',
      );
    }

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          color: AppColors.surfaceVariant,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'الوحدة الأساسية: $_productBaseUnit — '
                  'معامل التحويل = عدد الوحدات الأساسية داخل الوحدة',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              AppButton(
                label: 'إضافة وحدة',
                icon: Icons.add_circle_outline,
                variant: AppButtonVariant.success,
                onPressed: _addUnit,
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(child: _buildUnitsBody()),
      ],
    );
  }

  Widget _buildUnitsBody() {
    if (_isLoadingUnits) return const LoadingState();
    if (_unitsError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _unitsError!,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.danger),
          ),
        ),
      );
    }
    if (_productUnits.isEmpty) {
      return const EmptyState(
        icon: Icons.qr_code_2,
        title: 'لا توجد وحدات إضافية',
        message: 'أضف علبة أو كرتونة مع معامل التحويل والباركود والسعر',
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          color: AppColors.primary,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: const Row(
            children: [
              Expanded(flex: 3, child: Text('الوحدة', style: _unitHeaderStyle)),
              Expanded(
                flex: 3,
                child: Text('الباركود', style: _unitHeaderStyle),
              ),
              Expanded(
                flex: 2,
                child: Text('معامل التحويل',
                    style: _unitHeaderStyle, textAlign: TextAlign.center),
              ),
              Expanded(
                flex: 2,
                child: Text('سعر البيع',
                    style: _unitHeaderStyle, textAlign: TextAlign.center),
              ),
              Expanded(
                flex: 2,
                child: Text('سعر الجملة',
                    style: _unitHeaderStyle, textAlign: TextAlign.center),
              ),
              SizedBox(width: 44),
            ],
          ),
        ),
        ..._productUnits.map(_buildUnitRow),
      ],
    );
  }

  Widget _buildUnitRow(Map<String, dynamic> unit) {
    final isDefault = unit['is_default_sale'] == true;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: const BoxDecoration(
        border: Border(
          bottom: BorderSide(color: AppColors.outlineVariant, width: 0.6),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    '${unit['unit_name'] ?? ''}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (isDefault) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                      color: AppColors.successContainer,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text(
                      'افتراضية',
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        color: AppColors.success,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              '${unit['barcode'] ?? '-'}',
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              formatMoney(unit['conversion_factor'], decimals: 3),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              formatMoney(unit['sale_price'], decimals: 3),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              formatMoney(unit['wholesale_price'], decimals: 3),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12),
            ),
          ),
          SizedBox(
            width: 44,
            child: IconButton(
              icon: const Icon(Icons.delete_outline, size: 18),
              color: AppColors.danger,
              tooltip: 'حذف الوحدة',
              onPressed: () => _deleteUnit(unit),
            ),
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // التبويب الثالث: أرصدة المستودعات
  // ===========================================================================

  Widget _buildWarehouseTab() {
    if (_productKey == null) {
      return const EmptyState(
        icon: Icons.warehouse_outlined,
        title: 'احفظ المنتج أولاً',
        message: 'تُعرض أرصدة المستودعات بعد حفظ بيانات المنتج',
      );
    }
    if (_isLoadingWarehouses) return const LoadingState();
    if (_warehousesError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _warehousesError!,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.danger),
          ),
        ),
      );
    }

    final stock = _warehouseStock;
    final warehouses = (stock?['warehouses'] as List? ?? [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          color: AppColors.surfaceVariant,
          child: Row(
            children: [
              Expanded(
                child: _warehouseKpi(
                  'إجمالي الكمية',
                  formatMoney(stock?['total_quantity'], decimals: 3),
                  AppColors.primary,
                ),
              ),
              Expanded(
                child: _warehouseKpi(
                  'متوسط التكلفة',
                  formatMoney(stock?['average_cost'], decimals: 3),
                  AppColors.warning,
                ),
              ),
              Expanded(
                child: _warehouseKpi(
                  'قيمة المخزون',
                  formatMoney(stock?['total_value'], decimals: 3),
                  AppColors.success,
                ),
              ),
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: 'تحديث',
                onPressed: _loadWarehouseStock,
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: warehouses.isEmpty
              ? const EmptyState(
                  icon: Icons.warehouse_outlined,
                  title: 'لا توجد أرصدة',
                  message: 'لم تُسجَّل حركات مخزنية لهذا الصنف بعد',
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Container(
                      color: AppColors.primary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: const Row(
                        children: [
                          Expanded(
                            flex: 4,
                            child: Text('المستودع', style: _unitHeaderStyle),
                          ),
                          Expanded(
                            flex: 2,
                            child: Text('وارد',
                                style: _unitHeaderStyle,
                                textAlign: TextAlign.center),
                          ),
                          Expanded(
                            flex: 2,
                            child: Text('صادر',
                                style: _unitHeaderStyle,
                                textAlign: TextAlign.center),
                          ),
                          Expanded(
                            flex: 2,
                            child: Text('الرصيد',
                                style: _unitHeaderStyle,
                                textAlign: TextAlign.center),
                          ),
                          Expanded(
                            flex: 2,
                            child: Text('التكلفة',
                                style: _unitHeaderStyle,
                                textAlign: TextAlign.center),
                          ),
                          Expanded(
                            flex: 3,
                            child: Text('القيمة',
                                style: _unitHeaderStyle,
                                textAlign: TextAlign.center),
                          ),
                        ],
                      ),
                    ),
                    ...warehouses.map((w) {
                      final qty = parseMoneyOrZero(w['quantity']);
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: const BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: AppColors.outlineVariant,
                              width: 0.6,
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 4,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${w['warehouse_name'] ?? ''}',
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  Text(
                                    '${w['warehouse_code'] ?? ''}',
                                    style: const TextStyle(
                                      fontSize: 10,
                                      color: AppColors.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                formatMoney(w['qty_in'], decimals: 3),
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.success,
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                formatMoney(w['qty_out'], decimals: 3),
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.danger,
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                formatMoney(w['quantity'], decimals: 3),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: qty < Decimal.zero
                                      ? AppColors.danger
                                      : AppColors.textPrimary,
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                formatMoney(w['average_cost'], decimals: 3),
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Text(
                                formatMoney(w['total_value'], decimals: 3),
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _warehouseKpi(String label, String value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
      ],
    );
  }

  Future<void> _deleteProduct() async {
    final confirm = await AppDialog.confirm(
      context,
      title: 'تأكيد الحذف',
      message: 'هل أنت متأكد من حذف المنتج "${widget.product?.name}"؟',
      confirmLabel: 'حذف',
      danger: true,
    );

    if (confirm == true) {
      if (mounted) setState(() => _isLoading = true);
      try {
        final success = await ProductRepository.deleteProduct(widget.product!.id);
        if (mounted) setState(() => _isLoading = false);

        if (success) {
          if (mounted) {
            AppToast.success(context, 'تم حذف المنتج بنجاح');
            Navigator.pop(context, true);
          }
        } else {
          if (mounted) {
            AppToast.error(context, 'فشل في حذف المنتج');
          }
        }
      } catch (e) {
        if (mounted) {
          setState(() => _isLoading = false);
          AppToast.error(context, ErrorUtils.sanitize(e));
        }
      }
    }
  }
}

// =============================================================================
// نمط رؤوس جداول الوحدات وأرصدة المستودعات
// =============================================================================
const TextStyle _unitHeaderStyle = TextStyle(
  fontSize: 12,
  fontWeight: FontWeight.bold,
  color: Colors.white,
);

// =============================================================================
// نافذة إضافة وحدة قياس جديدة (علبة / كرتونة ...)
// =============================================================================
class _ProductUnitDialog extends StatefulWidget {
  /// الوحدة الأساسية للصنف، تُعرض للمستخدم كمرجع لمعامل التحويل
  final String baseUnit;

  const _ProductUnitDialog({required this.baseUnit});

  @override
  State<_ProductUnitDialog> createState() => _ProductUnitDialogState();
}

class _ProductUnitDialogState extends State<_ProductUnitDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _factorController = TextEditingController(text: '1');
  final _barcodeController = TextEditingController();
  final _salePriceController = TextEditingController();
  final _wholesalePriceController = TextEditingController();
  bool _isDefaultSale = false;

  /// الخيارات الجاهزة لتسريع الإدخال
  static const List<String> _suggestions = [
    'علبة',
    'كرتونة',
    'طرد',
    'دزينة',
    'كيس',
    'رزمة',
  ];

  @override
  void dispose() {
    _nameController.dispose();
    _factorController.dispose();
    _barcodeController.dispose();
    _salePriceController.dispose();
    _wholesalePriceController.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final factor = parseMoneyOrZero(_factorController.text);
    Navigator.pop(context, <String, dynamic>{
      'unit_name': _nameController.text.trim().isEmpty
          ? 'وحدة'
          : _nameController.text.trim(),
      'conversion_factor': factor.toString(),
      'barcode': _barcodeController.text.trim().isEmpty
          ? null
          : _barcodeController.text.trim(),
      'sale_price': parseMoneyOrZero(_salePriceController.text).toString(),
      'wholesale_price':
          parseMoneyOrZero(_wholesalePriceController.text).toString(),
      'is_default_sale': _isDefaultSale,
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('إضافة وحدة قياس'),
      content: SizedBox(
        width: 460,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: 'اسم الوحدة *',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.straighten),
                    helperText: 'مثال: علبة، كرتونة، دزينة',
                  ),
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) {
                      return 'يرجى إدخال اسم الوحدة';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  children: _suggestions
                      .map(
                        (s) => ActionChip(
                          label: Text(s, style: const TextStyle(fontSize: 11)),
                          visualDensity: VisualDensity.compact,
                          onPressed: () {
                            setState(() => _nameController.text = s);
                          },
                        ),
                      )
                      .toList(),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _factorController,
                  decoration: InputDecoration(
                    labelText: 'معامل التحويل *',
                    border: const OutlineInputBorder(),
                    prefixIcon: const Icon(Icons.calculate_outlined),
                    helperText:
                        'كم ${widget.baseUnit} داخل هذه الوحدة؟',
                  ),
                  keyboardType: TextInputType.number,
                  validator: (v) {
                    final factor = parseMoney(v ?? '');
                    if (factor == null || factor <= Decimal.zero) {
                      return 'يجب أن يكون المعامل أكبر من صفر';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _barcodeController,
                  decoration: const InputDecoration(
                    labelText: 'باركود الوحدة',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.qr_code_scanner),
                    helperText: 'باركود خاص بهذه الوحدة (اختياري)',
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _salePriceController,
                        decoration: const InputDecoration(
                          labelText: 'سعر البيع',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.attach_money),
                        ),
                        keyboardType: TextInputType.number,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        controller: _wholesalePriceController,
                        decoration: const InputDecoration(
                          labelText: 'سعر الجملة',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.price_change),
                        ),
                        keyboardType: TextInputType.number,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                CheckboxListTile(
                  value: _isDefaultSale,
                  onChanged: (v) =>
                      setState(() => _isDefaultSale = v ?? false),
                  title: const Text(
                    'الوحدة الافتراضية للبيع',
                    style: TextStyle(fontSize: 13),
                  ),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        ElevatedButton.icon(
          onPressed: _submit,
          icon: const Icon(Icons.save_outlined),
          label: const Text('إضافة'),
        ),
      ],
    );
  }
}
