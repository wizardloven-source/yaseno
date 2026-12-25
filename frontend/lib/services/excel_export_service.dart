// خدمة تصدير التقارير المالية إلى ملفات Excel (.xlsx)
//
// تُنتج ملفات بصيغة Excel 2007+ مباشرة من الذاكرة دون الحاجة إلى Microsoft
// Office. جميع الأوراق تُضبط باتجاه من اليمين إلى اليسار (RTL) لتناسب
// التقارير المحاسبية العربية، مع ترويسة منسقة وأرقام عشرية بثلاث خانات.

import 'dart:io';

import 'package:excel/excel.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';

/// أنواع التقارير المدعومة في التصدير
enum ExcelReportType {
  trialBalance('ميزان المراجعة'),
  incomeStatement('قائمة الدخل'),
  balanceSheet('الميزانية العمومية'),
  generalLedger('دفتر الأستاذ العام'),
  customerStatement('كشف حساب عميل'),
  supplierStatement('كشف حساب مورد'),
  itemStockCard('كشف حركة الصنف');

  const ExcelReportType(this.title);

  /// العنوان العربي المعروض في ترويسة الملف
  final String title;
}

/// خدمة تصدير التقارير المالية والتشغيلية إلى Excel
class ExcelExportService {
  ExcelExportService._internal();

  static final ExcelExportService instance = ExcelExportService._internal();

  // ألوان الترويسة والحدود
  static final ExcelColor _headerBackground =
      ExcelColor.fromHexString('FF1F3864');
  static const ExcelColor _headerForeground = ExcelColor.white;
  static final ExcelColor _titleColor = ExcelColor.fromHexString('FF1F3864');
  static const ExcelColor _bodyForeground = ExcelColor.black;
  static final ExcelColor _summaryBackground =
      ExcelColor.fromHexString('FFDCE6F1');

  /// صيغة الأرقام المالية: فاصل آلاف وثلاث خانات عشرية
  static final NumFormat _moneyFormat =
      NumFormat.custom(formatCode: '#,##0.000');

  // ===========================================================================
  // الواجهة العامة
  // ===========================================================================

  /// تصدير تقرير جدولي إلى ملف Excel وتعيد المسار الكامل للملف
  ///
  /// [headers] أسماء الأعمدة بالترتيب، و[rows] بيانات الصفوف بنفس الترتيب.
  /// [moneyColumns] أرقام الأعمدة (بدءاً من 0) التي تُنسَّق كأرقام مالية.
  Future<String> exportReport({
    required ExcelReportType type,
    required List<String> headers,
    required List<List<dynamic>> rows,
    Set<int> moneyColumns = const <int>{},
    String? subtitle,
    String? fileNamePrefix,
    Map<String, String>? summary,
  }) async {
    final excel = Excel.createExcel();
    final sheetName = type.title;

    // إعادة تسمية الورقة الافتراضية إلى عنوان التقرير
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null && defaultSheet != sheetName) {
      excel.rename(defaultSheet, sheetName);
    }
    final sheet = excel[sheetName];

    // ضبط اتجاه الورقة من اليمين إلى اليسار
    sheet.isRTL = true;

    final lastColumn = headers.isEmpty ? 0 : headers.length - 1;
    _span(sheet, lastColumn);

    var row = 0;

    // الصف 1: عنوان التقرير
    _text(sheet, 0, row, type.title,
        bold: true, size: 16, color: _titleColor, border: false);
    _mergeRow(sheet, lastColumn, row);
    sheet.setRowHeight(row, 28);
    row++;

    // الصف 2: العنوان الفرعي (الفترة المالية أو اسم الجهة)
    if (subtitle != null && subtitle.trim().isNotEmpty) {
      _text(sheet, 0, row, subtitle, size: 11, border: false);
      _mergeRow(sheet, lastColumn, row);
      row++;
    }

    // الصف 3: تاريخ التصدير
    final exportedAt = DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now());
    _text(sheet, 0, row, 'تاريخ التصدير: $exportedAt',
        size: 10, border: false);
    _mergeRow(sheet, lastColumn, row);
    row += 2; // سطر فاصل قبل الجدول

    // صف رؤوس الأعمدة
    final headerRow = row;
    for (var col = 0; col < headers.length; col++) {
      _text(sheet, col, headerRow, headers[col],
          bold: true,
          size: 11,
          color: _headerForeground,
          background: _headerBackground);
    }
    sheet.setRowHeight(headerRow, 26);
    row++;

    // صفوف البيانات
    for (final dataRow in rows) {
      for (var col = 0; col < headers.length; col++) {
        final value = col < dataRow.length ? dataRow[col] : null;
        if (moneyColumns.contains(col)) {
          _number(sheet, col, row, _toDouble(value));
        } else {
          _text(sheet, col, row, value?.toString() ?? '', size: 10);
        }
      }
      row++;
    }

    // ملخص أسفل الجدول (اختياري)
    if (summary != null && summary.isNotEmpty) {
      row++; // سطر فاصل
      summary.forEach((label, value) {
        _text(sheet, 0, row, label,
            bold: true,
            size: 11,
            background: _summaryBackground,
            border: false);
        if (lastColumn > 0) {
          sheet.merge(
            CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row),
            CellIndex.indexByColumnRow(
                columnIndex: lastColumn - 1, rowIndex: row),
          );
        }
        _number(sheet, lastColumn, row, _toDouble(value),
            bold: true, size: 11, background: _summaryBackground);
        row++;
      });
    }

    // ضبط عرض الأعمدة تلقائياً حسب أطول محتوى
    for (var col = 0; col < headers.length; col++) {
      var longest = headers[col].length;
      for (final dataRow in rows) {
        if (col < dataRow.length) {
          final len = (dataRow[col]?.toString() ?? '').length;
          if (len > longest) longest = len;
        }
      }
      sheet.setColumnWidth(col, (longest + 6).clamp(12, 50).toDouble());
    }

    // حفظ الملف على القرص
    final bytes = excel.save();
    if (bytes == null) {
      throw Exception('تعذّر توليد ملف Excel');
    }

    final dir = await getApplicationDocumentsDirectory();
    final folder = Directory('${dir.path}/reports');
    if (!await folder.exists()) {
      await folder.create(recursive: true);
    }

    final stamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    final prefix = (fileNamePrefix ?? type.name)
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(' ', '_');
    final file = File('${folder.path}/${prefix}_$stamp.xlsx');
    await file.writeAsBytes(bytes, flush: true);

    return file.path;
  }

  /// تصدير كشف حساب (عميل أو مورد) مع رصيد افتتاحي وختامي
  Future<String> exportStatement({
    required ExcelReportType type,
    required String entityName,
    required List<String> headers,
    required List<List<dynamic>> rows,
    Set<int> moneyColumns = const <int>{},
    String? period,
    double? openingBalance,
    double? closingBalance,
  }) async {
    final summary = <String, String>{};
    if (openingBalance != null) {
      summary['الرصيد الافتتاحي'] = openingBalance.toString();
    }
    if (closingBalance != null) {
      summary['الرصيد الختامي'] = closingBalance.toString();
    }

    return exportReport(
      type: type,
      headers: headers,
      rows: rows,
      moneyColumns: moneyColumns,
      subtitle: (period == null || period.isEmpty)
          ? entityName
          : '$entityName — $period',
      fileNamePrefix: '${type.name}_$entityName',
      summary: summary.isEmpty ? null : summary,
    );
  }

  // ===========================================================================
  // أدوات داخلية
  // ===========================================================================

  /// دمج صف كامل من العمود 0 حتى [lastColumn]
  void _mergeRow(Sheet sheet, int lastColumn, int row) {
    if (lastColumn <= 0) return;
    sheet.merge(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row),
      CellIndex.indexByColumnRow(columnIndex: lastColumn, rowIndex: row),
    );
  }

  /// تهيئة سعة الورقة لعرض الأعمدة المطلوب
  void _span(Sheet sheet, int lastColumn) {
    if (lastColumn > 0) {
      sheet.cell(CellIndex.indexByColumnRow(
          columnIndex: lastColumn, rowIndex: 0));
    }
  }

  /// كتابة خلية نصية مع تنسيق
  void _text(
    Sheet sheet,
    int col,
    int row,
    String value, {
    bool bold = false,
    int size = 11,
    ExcelColor? color,
    ExcelColor? background,
    bool border = true,
  }) {
    final cell =
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row));
    cell.value = TextCellValue(value);
    cell.cellStyle = CellStyle(
      bold: bold,
      fontSize: size,
      fontColorHex: color ?? _bodyForeground,
      backgroundColorHex: background ?? ExcelColor.none,
      horizontalAlign: HorizontalAlign.Right,
      verticalAlign: VerticalAlign.Center,
      leftBorder: border ? Border(borderStyle: BorderStyle.Thin) : null,
      rightBorder: border ? Border(borderStyle: BorderStyle.Thin) : null,
      topBorder: border ? Border(borderStyle: BorderStyle.Thin) : null,
      bottomBorder: border ? Border(borderStyle: BorderStyle.Thin) : null,
    );
  }

  /// كتابة خلية رقمية بصيغة مالية
  void _number(
    Sheet sheet,
    int col,
    int row,
    double value, {
    bool bold = false,
    int size = 11,
    ExcelColor? background,
  }) {
    final cell =
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row));
    cell.value = DoubleCellValue(value);
    cell.cellStyle = CellStyle(
      bold: bold,
      fontSize: size,
      backgroundColorHex: background ?? ExcelColor.none,
      horizontalAlign: HorizontalAlign.Left,
      verticalAlign: VerticalAlign.Center,
      numberFormat: _moneyFormat,
      leftBorder: Border(borderStyle: BorderStyle.Thin),
      rightBorder: Border(borderStyle: BorderStyle.Thin),
      topBorder: Border(borderStyle: BorderStyle.Thin),
      bottomBorder: Border(borderStyle: BorderStyle.Thin),
    );
  }

  /// تحويل قيمة إلى رقم مزدوج بأمان
  double _toDouble(dynamic value) {
    if (value == null) return 0;
    if (value is num) return value.toDouble();
    if (value is String) {
      final cleaned =
          value.replaceAll(',', '').replaceAll(RegExp(r'[^\d.\-]'), '');
      return double.tryParse(cleaned) ?? 0;
    }
    return 0;
  }
}
