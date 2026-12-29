// ============================================================================
// AppTable — جدول بيانات موحّد لسطح المكتب (RTL)
// ============================================================================
// المزايا:
//   - تمرير أفقي + عمودي في آنٍ واحد.
//   - رأس مثبّت (Sticky Header) لا يتحرك عند التمرير العمودي.
//   - تخطيط صفوف متناوب (Zebra) + تمييز الصف عند مرور المؤشر.
//   - أعمدة مرنة (flex) وأعمدة ثابتة العرض (width)، ومحاذاة RTL مضبوطة.
//   - يعمل مع الوضعين النهاري والداكن عبر Theme.of.
//
// الاستخدام:
//   AppTable<Map<String, dynamic>>(
//     columns: const [
//       AppTableColumn(label: 'التاريخ', flex: 1, key: 'date'),
//       AppTableColumn(label: 'البيان', flex: 3, key: 'description'),
//       AppTableColumn(label: 'المبلغ', width: 140, numeric: true, key: 'amount'),
//     ],
//     rows: _rows,
//     cells: (row, col) => Text('${row[col.key]}'),
//     onRowTap: (row) => context.go('/invoices/${row['id']}'),
//   )
// ============================================================================

import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import '../../theme/app_text_styles.dart';

/// تعريف عمود واحد في [AppTable].
class AppTableColumn {
  /// عنوان العمود الظاهر في الرأس.
  final String label;

  /// مفتاح منطقي للعمود — يُمرَّر إلى `cells` لاستخراج القيمة.
  final String key;

  /// وزن العرض المرن (يُهمَل إن حُدِّد `width`).
  final int flex;

  /// عرض ثابت بالبكسل (يفيد الأعمدة الرقمية الصغيرة).
  final double? width;

  /// عمود رقمي/مالي: محاذاة لليسار (أي بداية السطر في RTL) + خط جدولي.
  final bool numeric;

  /// عرض تلميح عند المرور على العنوان.
  final String? tooltip;

  const AppTableColumn({
    required this.label,
    required this.key,
    this.flex = 1,
    this.width,
    this.numeric = false,
    this.tooltip,
  });
}

/// جدول بيانات موحّد بصف رأس مثبّت وتخطيط متناوب.
class AppTable<T> extends StatelessWidget {
  final List<AppTableColumn> columns;
  final List<T> rows;

  /// مُستخرِج الخلية: يُرجع أي Widget (Text، Chip، Row من الأيقونة والنص...).
  final Widget Function(T row, AppTableColumn column) cells;

  /// إجراء عند النقر على صف كامل.
  final void Function(T row)? onRowTap;

  /// إجراء عند النقر المزدوج (فتح تفصيلي).
  final void Function(T row)? onRowDoubleTap;

  /// قائمة إجراءات سريعة في آخر كل صف (تعديل/حذف/طباعة...).
  final Widget Function(T row)? trailingBuilder;

  /// نص رأس بديل عند عدم وجود صفوف — يُعرض بدل الجدول.
  final Widget? emptyPlaceholder;

  /// حشوة داخلية للجدول.
  final EdgeInsetsGeometry padding;

  /// ارتفاع ثابت لحدود الجدول (اختياري) — يفعّل تمريراً عمودياً داخلياً.
  final double? maxHeight;

  /// استيفاء المساحة المتاحة رأسياً (يجعل الجدول يتمدّد داخل Column).
  final bool expand;

  const AppTable({
    super.key,
    required this.columns,
    required this.rows,
    required this.cells,
    this.onRowTap,
    this.onRowDoubleTap,
    this.trailingBuilder,
    this.emptyPlaceholder,
    this.padding = EdgeInsets.zero,
    this.maxHeight,
    this.expand = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = AppColors.isDark(context);
    final surface = AppColors.surfaceFor(context);
    final border = AppColors.borderFor(context);
    final headerBg = isDark ? AppColors.darkSurfaceElevated : const Color(0xFFF8FAFC);
    final zebra = isDark ? AppColors.darkTableRowAlt : const Color(0xFFFAFBFC);
    final hover = isDark ? AppColors.darkTableHover : const Color(0xFFEFF6FF);

    if (rows.isEmpty) {
      return SizedBox(
        height: maxHeight ?? 220,
        child: emptyPlaceholder ??
            Center(
              child: Text(
                'لا توجد بيانات للعرض',
                style: AppTextStyles.bodyMediumFor(context),
              ),
            ),
      );
    }

    // مجموع أوزان الأعمدة — يوزّع العرض المتاح بما يحفظ نسب flex.
    final totalFlex = columns
        .where((c) => c.width == null)
        .fold<int>(0, (sum, c) => sum + c.flex);

    final headerRow = Container(
      height: AppDimens.tableHeaderHeight,
      decoration: BoxDecoration(
        color: headerBg,
        border: Border(bottom: BorderSide(color: border, width: 1)),
      ),
      child: Row(
        children: [
          for (final col in columns)
            _cellBox(
              col: col,
              totalFlex: totalFlex,
              child: Tooltip(
                message: col.tooltip ?? col.label,
                waitDuration: const Duration(milliseconds: 500),
                child: Text(
                  col.label,
                  // `end`/`start` بدل `left`/`right` الفيزيائيين: تُحسب من اتجاه
                  // الشجرة (RTL عربية) فيبقى الرقم في الطرف المقابل للعنوان
                  // تلقائياً إن تغيّر الاتجاه دون تعديل الجدول.
                  textAlign: col.numeric ? TextAlign.end : TextAlign.start,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: AppTextStyles.tableHeaderFor(context),
                ),
              ),
            ),
          if (trailingBuilder != null) const SizedBox(width: 88),
        ],
      ),
    );

    final body = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < rows.length; i++)
          _AppTableRow<T>(
            row: rows[i],
            index: i,
            columns: columns,
            totalFlex: totalFlex,
            cells: cells,
            onTap: onRowTap,
            onDoubleTap: onRowDoubleTap,
            trailingBuilder: trailingBuilder,
            baseColor: i.isEven ? surface : zebra,
            hoverColor: hover,
            border: border,
            isDark: isDark,
          ),
      ],
    );

    final table = Container(
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          headerRow,
          if (expand)
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.vertical,
                child: body,
              ),
            )
          else if (maxHeight != null)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight!),
              child: SingleChildScrollView(
                scrollDirection: Axis.vertical,
                child: body,
              ),
            )
          else
            body,
        ],
      ),
    );

    final withHScroll = Scrollbar(
      thumbVisibility: true,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: MediaQuery.sizeOf(context).width - AppDimens.s7 * 2,
          ),
          child: table,
        ),
      ),
    );

    return Padding(padding: padding, child: withHScroll);
  }

  /// صندوق خلية برأس الجدول — يحترم العرض الثابت أو الوزن المرن.
  Widget _cellBox({
    required AppTableColumn col,
    required int totalFlex,
    required Widget child,
  }) {
    final inner = Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppDimens.s3),
      child: Align(
        // `AlignmentDirectional` لا `Alignment`: المحاذاة تُشتقّ من اتجاه
        // الشجرة، فتبقى الأعمدة الرقمية على الطرف المقابل للنص في RTL وLTR.
        alignment: col.numeric
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.centerStart,
        child: child,
      ),
    );
    if (col.width != null) {
      return SizedBox(width: col.width, child: inner);
    }
    return Expanded(flex: col.flex, child: inner);
  }
}

/// صف واحد داخل [AppTable] — Widget منفصل ليدير حالة التمرير (hover).
class _AppTableRow<T> extends StatefulWidget {
  final T row;
  final int index;
  final List<AppTableColumn> columns;
  final int totalFlex;
  final Widget Function(T row, AppTableColumn column) cells;
  final void Function(T row)? onTap;
  final void Function(T row)? onDoubleTap;
  final Widget Function(T row)? trailingBuilder;
  final Color baseColor;
  final Color hoverColor;
  final Color border;
  final bool isDark;

  const _AppTableRow({
    required this.row,
    required this.index,
    required this.columns,
    required this.totalFlex,
    required this.cells,
    required this.onTap,
    required this.onDoubleTap,
    required this.trailingBuilder,
    required this.baseColor,
    required this.hoverColor,
    required this.border,
    required this.isDark,
  });

  @override
  State<_AppTableRow<T>> createState() => _AppTableRowState<T>();
}

class _AppTableRowState<T> extends State<_AppTableRow<T>> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final clickable = widget.onTap != null || widget.onDoubleTap != null;

    Widget content = Row(
      children: [
        for (final col in widget.columns)
          _box(
            col: col,
            child: DefaultTextStyle.merge(
              style: AppTextStyles.moneyCellFor(context),
              child: widget.cells(widget.row, col),
            ),
          ),
        if (widget.trailingBuilder != null)
          SizedBox(
            width: 88,
            child: Align(
              // اتجاهيّ لا فيزيائي: أزرار الصفّ (تعديل/حذف) تلتصق بآخر السطر
              // في العربية وبآخره في الإنجليزية — لا بـ«يسار» الشاشة.
              alignment: AlignmentDirectional.centerEnd,
              child: widget.trailingBuilder!(widget.row),
            ),
          ),
      ],
    );

    if (clickable) {
      content = MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap == null ? null : () => widget.onTap!(widget.row),
          onDoubleTap: widget.onDoubleTap == null
              ? null
              : () => widget.onDoubleTap!(widget.row),
          child: content,
        ),
      );
    }

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 90),
        constraints: const BoxConstraints(minHeight: AppDimens.rowHeight),
        decoration: BoxDecoration(
          color: _hovered ? widget.hoverColor : widget.baseColor,
          border: Border(
            bottom: BorderSide(color: widget.border, width: 0.6),
          ),
        ),
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: content,
      ),
    );
  }

  Widget _box({required AppTableColumn col, required Widget child}) {
    final inner = Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppDimens.s3),
      child: Align(
        // `AlignmentDirectional` لا `Alignment`: المحاذاة تُشتقّ من اتجاه
        // الشجرة، فتبقى الأعمدة الرقمية على الطرف المقابل للنص في RTL وLTR.
        alignment: col.numeric
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.centerStart,
        child: child,
      ),
    );
    if (col.width != null) return SizedBox(width: col.width, child: inner);
    return Expanded(flex: col.flex, child: inner);
  }
}

/// شريط أدوات موحّد أعلى الجداول: بحث فوري + مرشّحات سريعة + تصدير/طباعة.
class AppTableToolbar extends StatelessWidget {
  final TextEditingController? searchController;
  final ValueChanged<String>? onSearchChanged;
  final String searchHint;

  /// مرشّحات سريعة (اليوم / هذا الشهر / مرحّل / مسودة...) — تُعرض كـ ChoiceChip.
  final List<AppQuickFilter> quickFilters;
  final String? selectedFilter;
  final ValueChanged<String?>? onFilterSelected;

  /// إجراء التصدير إلى Excel.
  final VoidCallback? onExport;
  final bool exporting;

  /// إجراء الطباعة / PDF.
  final VoidCallback? onPrint;

  /// أزرار إضافية على الطرف الآخر من الشريط.
  final List<Widget> actions;

  const AppTableToolbar({
    super.key,
    this.searchController,
    this.onSearchChanged,
    this.searchHint = 'بحث فوري...',
    this.quickFilters = const [],
    this.selectedFilter,
    this.onFilterSelected,
    this.onExport,
    this.onPrint,
    this.exporting = false,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    final isDark = AppColors.isDark(context);
    final hasFilters = quickFilters.isNotEmpty;

    return Wrap(
      spacing: AppDimens.s2,
      runSpacing: AppDimens.s2,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        SizedBox(
          width: 300,
          height: AppDimens.inputHeight,
          child: TextField(
            controller: searchController,
            onChanged: onSearchChanged,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: searchHint,
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: (searchController?.text.isNotEmpty ?? false)
                  ? IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      tooltip: 'مسح البحث',
                      onPressed: () {
                        searchController?.clear();
                        onSearchChanged?.call('');
                      },
                    )
                  : null,
              isDense: true,
            ),
          ),
        ),
        if (hasFilters)
          Wrap(
            spacing: AppDimens.s1,
            runSpacing: AppDimens.s1,
            children: [
              for (final f in quickFilters)
                ChoiceChip(
                  label: Text(f.label),
                  selected: selectedFilter == f.value,
                  onSelected: (sel) =>
                      onFilterSelected?.call(sel ? f.value : null),
                  labelStyle: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: selectedFilter == f.value
                        ? (isDark ? Colors.white : AppColors.primary)
                        : AppColors.textMutedFor(context),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
            ],
          ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ...actions,
            if (actions.isNotEmpty) const SizedBox(width: AppDimens.s2),
            if (onExport != null)
              OutlinedButton.icon(
                onPressed: exporting ? null : onExport,
                icon: exporting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.file_download_outlined, size: 18),
                label: Text(exporting ? 'جارٍ التصدير...' : 'Excel'),
              ),
            if (onPrint != null) ...[
              const SizedBox(width: AppDimens.s2),
              OutlinedButton.icon(
                onPressed: onPrint,
                icon: const Icon(Icons.print_outlined, size: 18),
                label: const Text('طباعة'),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

/// غلاف موحّد لجداول [DataTable] القديمة.
///
/// الشاشات القديمة تبني صفوفها يدوياً بـ DataRow/DataCell، وإعادة كتابتها كلها
/// إلى [AppTable] مخاطرة كبيرة بلا فائدة وظيفية. هذا الغلاف يمنحها المظهر
/// الموحّد نفسه (إطار مستدير، رأس ملوّن، تخطيط متناوب، تمييز عند المرور،
/// تمرير أفقي ورأسي بأشرطة ظاهرة) دون لمس منطق الخلايا.
class AppTableSurface extends StatelessWidget {
  final Widget child;

  /// ارتفاع أقصى اختياري — يفعّل تمريراً عمودياً داخلياً.
  final double? maxHeight;

  const AppTableSurface({
    super.key,
    required this.child,
    this.maxHeight,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = AppColors.isDark(context);
    final surface = AppColors.surfaceFor(context);
    final border = AppColors.borderFor(context);
    final headerBg = isDark ? AppColors.darkSurfaceElevated : const Color(0xFFF8FAFC);
    final hover = isDark ? AppColors.darkTableHover : const Color(0xFFEFF6FF);
    final headingStyle = AppTextStyles.tableHeaderFor(context).copyWith(
      color: AppColors.textMutedFor(context),
    );

    // نُمرّر تنسيق الرأس والصفوف عبر DataTableTheme بدل تعديل كل DataRow.
    final themed = DataTableTheme(
      data: DataTableThemeData(
        headingRowColor: WidgetStatePropertyAll(headerBg),
        headingTextStyle: headingStyle,
        dataTextStyle: AppTextStyles.bodyMediumFor(context),
        horizontalMargin: AppDimens.s4,
        columnSpacing: AppDimens.s5,
        dividerThickness: 0,
        dataRowColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.pressed)) {
            return hover;
          }
          return null;
        }),
        dataRowMinHeight: 44,
        dataRowMaxHeight: 56,
      ),
      child: child,
    );

    final body = maxHeight == null ? themed : SizedBox(height: maxHeight, child: themed);

    return Container(
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Scrollbar(
        thumbVisibility: true,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Scrollbar(
            thumbVisibility: maxHeight != null,
            child: maxHeight == null
                ? body
                : SingleChildScrollView(child: body),
          ),
        ),
      ),
    );
  }
}

/// مرشّح سريع في شريط أدوات الجداول.
class AppQuickFilter {
  final String label;
  final String value;

  const AppQuickFilter(this.label, this.value);
}
