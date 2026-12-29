// lib/presentation/widgets/entry_context_bar.dart
// «شريط سياق القيد»: شريط أفقي مضغوط يظهر أعلى تفاصيل القيد أو الفاتورة.
//
// الغرض: يمنح المستخدم صورةً فورية قبل أي إجراء:
//  - **المدين - الدائن الحي**: يُحسب من القيم الحالية في الذاكرة،
//    فيتغيّر فوراً مع كل تعديل دون الحاجة لإعادة تحميل.
//  - **حالة الدفع**: مُرحّل/مسودة للقيد، أو حالة الفاتورة نفسها.
//  - **حالة العملة**: عملة السند مقابل العملة الأساسية للنظام.
//  - **أزرار ذكية مضغوطة**: انتقال مباشر إلى القيد المرتبط أو حركة المخزون
//    كلما توفّرت بيانات فعلية فقط (لا روابط وهمية).
//
// الشريط للقراءة والعرض فقط؛ لا يُرسل أي طلب للخادم ولا يُعدّل شيئاً.

import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../utils/money_utils.dart';

/// حالة الدفع المعروضة في الشريط.
enum EntryPaymentState { posted, draft, cancelled, paid, partial, unpaid }

/// عنصر «زر ذكي» مضغوط داخل الشريط.
class EntrySmartAction {
  /// نص الزر الظاهر للمستخدم.
  final String label;

  /// أيقونة الزر.
  final IconData icon;

  /// إجراء الانتقال عند الضغط.
  final VoidCallback onPressed;

  const EntrySmartAction({
    required this.label,
    required this.icon,
    required this.onPressed,
  });
}

/// شريط سياق مضغوط للقيد/الفاتورة.
class EntryContextBar extends StatelessWidget {
  /// العملة الظاهرة بجانب القيم.
  final String currency;

  /// إجمالي المدين الحالي (حيّ).
  final Decimal debit;

  /// إجمالي الدائن الحالي (حيّ).
  final Decimal credit;

  /// حالة الدفع.
  final EntryPaymentState paymentState;

  /// هل تختلف عملة السند عن العملة الأساسية؟ (يُحسب في المستدعي)
  final bool currencyDifferent;

  /// العملة الأساسية للنظام (تُعرض عند وجود اختلاف).
  final String baseCurrency;

  /// الأزرار الذكية (تُمرَّر فقط عند توفّر بيانات فعلية).
  final List<EntrySmartAction> actions;

  const EntryContextBar({
    super.key,
    required this.currency,
    required this.debit,
    required this.credit,
    required this.paymentState,
    this.currencyDifferent = false,
    this.baseCurrency = '',
    this.actions = const [],
  });

  /// الفرق «مدين - دائن» محسوباً بدقة عشرية.
  Decimal get difference => debit - credit;

  /// هل القيد متوازن (بهامش أقل من قرش)؟
  bool get balanced => difference.abs() < Decimal.parse('0.01');

  /// لون حالة الدفع.
  Color get _paymentColor {
    switch (paymentState) {
      case EntryPaymentState.posted:
      case EntryPaymentState.paid:
        return AppColors.success;
      case EntryPaymentState.draft:
      case EntryPaymentState.partial:
      case EntryPaymentState.unpaid:
        return AppColors.warning;
      case EntryPaymentState.cancelled:
        return AppColors.danger;
    }
  }

  /// تسمية حالة الدفع بالعربية.
  String get _paymentLabel {
    switch (paymentState) {
      case EntryPaymentState.posted:
        return 'مُرحّل';
      case EntryPaymentState.draft:
        return 'مسودة';
      case EntryPaymentState.cancelled:
        return 'ملغى';
      case EntryPaymentState.paid:
        return 'مدفوعة';
      case EntryPaymentState.partial:
        return 'مدفوعة جزئياً';
      case EntryPaymentState.unpaid:
        return 'غير مدفوعة';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: balanced
              ? AppColors.success.withValues(alpha: 0.35)
              : AppColors.danger.withValues(alpha: 0.45),
        ),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _pill(
            icon: balanced ? Icons.balance : Icons.error_outline,
            label: 'مدين - دائن',
            value: formatMoneyCurrency(difference, currency: currency),
            color: balanced ? AppColors.success : AppColors.danger,
            bold: true,
          ),
          _pill(
            icon: Icons.verified_outlined,
            label: 'حالة القيد',
            value: _paymentLabel,
            color: _paymentColor,
          ),
          _pill(
            icon: Icons.currency_exchange,
            label: 'العملة',
            value: currencyDifferent && baseCurrency.isNotEmpty
                ? '$currency (الأساسية $baseCurrency)'
                : currency,
            color: currencyDifferent ? AppColors.warning : AppColors.textSecondary,
          ),
          for (final action in actions)
            _smartButton(context, action),
        ],
      ),
    );
  }

  /// «حبة» معلومة واحدة: أيقونة + عنوان صغير + قيمة ملوّنة.
  Widget _pill({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
    bool bold = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.30)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Text(
            '$label: ',
            style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
          ),
          Text(
            value,
            textDirection: TextDirection.ltr,
            style: TextStyle(
              fontSize: 12,
              color: color,
              fontWeight: bold ? FontWeight.bold : FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// زر ذكي مضغوط للانتقال إلى سجل مرتبط.
  Widget _smartButton(BuildContext context, EntrySmartAction action) {
    return InkWell(
      onTap: action.onPressed,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.primaryContainer,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(action.icon, size: 15, color: AppColors.primary),
            const SizedBox(width: 6),
            Text(
              action.label,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
