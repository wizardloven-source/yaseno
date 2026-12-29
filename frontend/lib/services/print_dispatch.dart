import 'dart:typed_data';

import 'package:printing/printing.dart';

/// إرسال مستند PDF إلى الورق مع احترام «الطابعة الافتراضية» المحفوظة في
/// الإعدادات (`print_printer_name`).
///
/// لماذا: الإعداد كان يُحفظ ويُعرض في شاشة الإعدادات فقط، بينما كل مسارات
/// الطباعة تستدعي `Printing.layoutPdf` فيظهر حوار النظام في كل مرة ولا أثر
/// للطابعة المختارة. هذه الأداة تُغلّف القرار في مكان واحد.
///
/// السلوك:
///  - لا طابعة محدّدة ⇒ `layoutPdf` (حوار النظام) كما كان سابقاً تماماً.
///  - طابعة محدّدة وغير موجودة على الجهاز ⇒ رجوع صامت إلى حوار النظام،
///    لأن اختفاء طابعة يجب ألا يمنع المستخدم من الطباعة.
///  - طابعة محدّدة وموجودة ⇒ `directPrintPdf` بلا حوار.
///
/// تعيد `true` إن أُرسل المستند إلى طابعة بلا حوار، و`false` إن فُتح حوار
/// النظام (بما فيه حالة إلغاء المستخدم).
class PrintDispatch {
  PrintDispatch._();

  /// اسم الطابعة المطلوب من الإعدادات (فارغ = بلا تفضيل).
  static String preferredFrom(Map<String, dynamic>? settings) {
    if (settings == null) return '';
    final flat = '${settings['print_printer_name'] ?? ''}'.trim();
    if (flat.isNotEmpty) return flat;
    final adv = settings['advanced'];
    if (adv is Map) {
      return '${adv['print_printer_name'] ?? ''}'.trim();
    }
    return '';
  }

  /// إرسال [bytes] إلى الطابعة المفضّلة أو إلى حوار النظام.
  static Future<bool> send({
    required List<int> bytes,
    required String documentName,
    String preferredPrinter = '',
    bool direct = true,
  }) async {
    final payload = Uint8List.fromList(bytes);
    final wanted = preferredPrinter.trim();

    if (direct && wanted.isNotEmpty) {
      try {
        final printers = await Printing.listPrinters();
        for (final printer in printers) {
          if (printer.name.trim() == wanted && printer.isAvailable) {
            await Printing.directPrintPdf(
              printer: printer,
              name: documentName,
              onLayout: (_) async => payload,
            );
            return true;
          }
        }
        // الطابعة المحفوظة غير متاحة الآن (أُزيلت أو انقطع اتصالها):
        // لا نفشل الطباعة، بل نعرض حوار النظام.
      } catch (_) {
        // فشل قراءة قائمة الطابعات أو الإرسال المباشر ⇒ المسار التفاعلي.
      }
    }

    await Printing.layoutPdf(
      onLayout: (_) async => payload,
      name: documentName,
    );
    return false;
  }

  /// إرسال مباشر إلى طابعة مُختارة صراحةً من المستخدم (حوار اختيار الطابعة).
  ///
  /// يختلف عن [send] بأنه لا يبحث عن الطابعة في القائمة المحفوظة ولا يرجع
  /// إلى حوار النظام عند الفشل: الطابعة هنا نتيجة اختيارٍ في هذه اللحظة،
  /// والفشل يُرفع للمستدعي ليُبلَّغ عنه بدل فتح حوار مفاجئ.
  static Future<bool> sendTo({
    required List<int> bytes,
    required String documentName,
    required String printerName,
  }) async {
    final payload = Uint8List.fromList(bytes);
    final wanted = printerName.trim();
    final printers = await Printing.listPrinters();
    for (final printer in printers) {
      if (printer.name.trim() == wanted) {
        await Printing.directPrintPdf(
          printer: printer,
          name: documentName,
          onLayout: (_) async => payload,
        );
        return true;
      }
    }
    return false;
  }
}
