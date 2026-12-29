// lib/services/import/import_preview_classifier.dart
// مصنّف «المعاينة الذكية» للاستيراد من إكسل.
//
// يُستخدم قبل الاستيراد فقط (لا يُرسل أي طلب للخادم ولا يعدّل الصفوف):
// - **صالح**: لا ملاحظات عليه.
// - **تحذير**: اسم مكرر في الملف بدون كود صريح (سيُولَّد كود تلقائي).
// - **مرفوض**: كمية سالبة أو سعر صفر/سالب أو قيمة رقمية غير صالحة.
//
// ترقيم الصفوف هنا هو ترقيم ورقة الإكسل الحقيقي (1-بعد) حتى يتطابق مع
// ما يعيده الخادم في `results[].row` ومع قائمة `exclude_rows`.

/// حالة صف واحد في المعاينة الذكية.
enum PreviewRowStatus { valid, warning, rejected }

/// نتيجة تصنيف صف واحد.
class PreviewRow {
  /// رقم الصف في ورقة الإكسل (1-بعد).
  final int rowNumber;

  /// فهرس الصف داخل قائمة صفوف البيانات (0-بعد).
  final int index;

  /// الصف الخام كما قرأه المحرك (`col0`, `col1`, ...).
  final Map<String, String> values;

  /// الحالة النهائية للصف.
  final PreviewRowStatus status;

  /// أسباب التحذير/الرفض (نصوص عربية جاهزة للعرض).
  final List<String> issues;

  const PreviewRow({
    required this.rowNumber,
    required this.index,
    required this.values,
    required this.status,
    this.issues = const [],
  });

  /// هل الصف قابل للاستيراد (صالح أو تحذيري)؟
  bool get importable => status != PreviewRowStatus.rejected;
}

/// نتيجة المعاينة الذكية كاملة (الصفوف + عدّادات جاهزة للعرض).
class ImportPreviewResult {
  final List<PreviewRow> rows;

  const ImportPreviewResult({required this.rows});

  int get total => rows.length;
  int get validCount =>
      rows.where((r) => r.status == PreviewRowStatus.valid).length;
  int get warningCount =>
      rows.where((r) => r.status == PreviewRowStatus.warning).length;
  int get rejectedCount =>
      rows.where((r) => r.status == PreviewRowStatus.rejected).length;
}

/// مصنّف المعاينة الذكية: دالة ساكنة واحدة بلا حالة.
class ImportPreviewClassifier {
  const ImportPreviewClassifier._();

  /// مفاتيح الحقول المحتملة لكل مفهوم، بالترتيب التي يُبحث به عنها.
  static const List<String> _nameKeys = ['name', 'product_name', 'customer_name'];
  static const List<String> _codeKeys = ['code', 'product_code', 'customer_id'];

  /// يصنّف صفوف الملف قبل الاستيراد.
  ///
  /// [rows] صفوف البيانات كما أعادها [ExcelAnalysis.rows]، و[headerIndex] فهرس
  /// صف الرأس (0-بعد) كما اكتشفه المحرك، و[mapping] خريطة الحقول إلى الأعمدة.
  static ImportPreviewResult classify({
    required List<Map<String, String>> rows,
    required int headerIndex,
    required Map<String, int> mapping,
  }) {
    final nameCol = _firstColumn(mapping, _nameKeys);
    final codeCol = _firstColumn(mapping, _codeKeys);
    final qtyCol = mapping['quantity'];
    final priceCol = mapping['unit_price'];

    // عدّ الأسماء المكرّرة داخل الملف (بعد التطبيع) لكشف التحذيرات.
    final nameCounts = <String, int>{};
    for (final row in rows) {
      final name = _normalizeName(_cell(row, nameCol));
      if (name.isEmpty) continue;
      nameCounts[name] = (nameCounts[name] ?? 0) + 1;
    }

    final out = <PreviewRow>[];
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final issues = <String>[];
      var status = PreviewRowStatus.valid;

      // ---- الكمية: السالبة مرفوضة، وغير الرقمية كذلك.
      if (qtyCol != null) {
        final raw = _cell(row, qtyCol);
        if (raw.isNotEmpty) {
          final qty = _parseNumber(raw);
          if (qty == null) {
            status = PreviewRowStatus.rejected;
            issues.add('الكمية ليست رقماً صالحاً');
          } else if (qty < 0) {
            status = PreviewRowStatus.rejected;
            issues.add('كمية سالبة');
          }
        }
      }

      // ---- السعر: الصفر أو السالب مرفوض (يفسد قيمة الفاتورة/المخزون).
      if (priceCol != null) {
        final raw = _cell(row, priceCol);
        if (raw.isNotEmpty) {
          final price = _parseNumber(raw);
          if (price == null) {
            status = PreviewRowStatus.rejected;
            issues.add('السعر ليس رقماً صالحاً');
          } else if (price == 0) {
            status = PreviewRowStatus.rejected;
            issues.add('سعر صفر');
          } else if (price < 0) {
            status = PreviewRowStatus.rejected;
            issues.add('سعر سالب');
          }
        }
      }

      // ---- التحذير: اسم مكرر في الملف دون كود صريح (سيُولَّد كود تلقائياً).
      if (status != PreviewRowStatus.rejected && nameCol != null) {
        final name = _normalizeName(_cell(row, nameCol));
        final code = codeCol == null ? '' : _cell(row, codeCol).trim();
        if (name.isNotEmpty && (nameCounts[name] ?? 0) > 1 && code.isEmpty) {
          status = PreviewRowStatus.warning;
          issues.add('اسم مكرر بدون كود صريح');
        }
      }

      out.add(PreviewRow(
        rowNumber: headerIndex + i + 2,
        index: i,
        values: row,
        status: status,
        issues: issues,
      ));
    }
    return ImportPreviewResult(rows: out);
  }

  /// أول عمود مُطابق من قائمة مفاتيح الحقول.
  static int? _firstColumn(Map<String, int> mapping, List<String> keys) {
    for (final key in keys) {
      final col = mapping[key];
      if (col != null) return col;
    }
    return null;
  }

  /// قيمة خلية عمود معيّن بعد التنظيف (ترجع '' عند الغياب).
  static String _cell(Map<String, String> row, int? col) {
    if (col == null) return '';
    return (row['col$col'] ?? '').trim();
  }

  /// تطبيع الاسم للمقارنة (حالة صغيرة + مسافات موحّدة).
  static String _normalizeName(String s) =>
      s.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  /// تحليل رقم مع قبول الفواصل والمسافات (يرجع `null` عند الفشل).
  static double? _parseNumber(String raw) {
    final cleaned = raw.replaceAll(',', '').replaceAll(' ', '').trim();
    if (cleaned.isEmpty) return null;
    return double.tryParse(cleaned);
  }
}
