// lib/presentation/screens/settings/import_center_screen.dart
// مركز الاستيراد: مدخل موحّد لرفع ملفات Excel الخاصة بالبيانات الرئيسية
// (العملاء، الموردون، المنتجات، دليل الحسابات، المواقع، مراكز التكلفة،
// المشاريع، العملات) مع معالجة الخادم دفعة واحدة.
import 'package:flutter/material.dart';

import '../../../services/import/import_definitions.dart';
import '../../widgets/excel_import_screen.dart';

/// الكيانات المدعومة في المركز (الفواتير تُستورد عبر شاشاتها الخاصة محلياً).
const List<ImportEntityType> _centerEntities = [
  ImportEntityType.customers,
  ImportEntityType.suppliers,
  ImportEntityType.products,
  ImportEntityType.accounts,
  ImportEntityType.sites,
  ImportEntityType.centers,
  ImportEntityType.projects,
  ImportEntityType.currencies,
];

IconData _iconFor(ImportEntityType type) {
  switch (type) {
    case ImportEntityType.customers:
      return Icons.people;
    case ImportEntityType.suppliers:
      return Icons.business;
    case ImportEntityType.products:
      return Icons.inventory_2;
    case ImportEntityType.accounts:
      return Icons.account_tree;
    case ImportEntityType.sites:
      return Icons.location_on;
    case ImportEntityType.centers:
      return Icons.account_balance;
    case ImportEntityType.projects:
      return Icons.construction;
    case ImportEntityType.currencies:
      return Icons.currency_exchange;
    case ImportEntityType.invoices:
      return Icons.receipt;
  }
}

String _description(ImportEntityType type) {
  final fields = type.fields;
  final totals = <String>[];
  switch (type) {
    case ImportEntityType.customers:
      totals.add('توليد أكواد C تلقائي');
      totals.add('دعم الفروع');
    case ImportEntityType.suppliers:
      totals.add('توليد أكواد S تلقائي');
    case ImportEntityType.products:
      totals.add('تحديث الأسعار والمخزون');
    case ImportEntityType.accounts:
      totals.add('توليد أكواد رقمية حسب النوع');
    case ImportEntityType.sites:
      totals.add('أنواع مواقع متعددة');
    case ImportEntityType.centers:
      totals.add('ربط مراكز تكلفة');
    case ImportEntityType.projects:
      totals.add('حالات + تواريخ مشاريع');
    case ImportEntityType.currencies:
      totals.add('اشتقاق الكود من الاسم');
    case ImportEntityType.invoices:
      totals.add('عبر شاشة الفواتير');
  }
  return '${fields.length} حقلاً · ${totals.join(' · ')}';
}

class ImportCenterScreen extends StatelessWidget {
  const ImportCenterScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('مركز الاستيراد'),
        centerTitle: true,
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final crossAxisCount = constraints.maxWidth > 900
                ? 4
                : constraints.maxWidth > 600
                    ? 3
                    : 2;
            return GridView.builder(
              padding: const EdgeInsets.all(16),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                childAspectRatio: crossAxisCount >= 3 ? 1.5 : 1.35,
              ),
              itemCount: _centerEntities.length,
              itemBuilder: (context, index) {
                final type = _centerEntities[index];
                return Card(
                  clipBehavior: Clip.antiAlias,
                  elevation: 1,
                  child: InkWell(
                    onTap: () => showExcelImport(
                      context: context,
                      type: type,
                      serverImport: true,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: scheme.primaryContainer,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(_iconFor(type),
                                color: scheme.onPrimaryContainer, size: 22),
                          ),
                          const Spacer(),
                          Text(
                            type.title.replaceFirst('استيراد ', ''),
                            style: const TextStyle(
                                fontSize: 14, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _description(type),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}