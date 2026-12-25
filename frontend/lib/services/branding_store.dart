// ============================================================================
// BrandingStore — تخزين هوية المنشأة في مسار محكوم مملوك للتطبيق
// ============================================================================
// المشكلة التي يحلّها: كان مسار الشعار يُحفظ مطلقاً كما اختاره المستخدم، فإن
// نُقل الملف أو استُعيدت الإعدادات على جهاز آخر اختفى الشعار صامتاً (لا خطأ).
//
// الحل: عند اختيار الشعار يُنسخ إلى
//   %LOCALAPPDATA%\YAseenERP\branding\logo_<hash8>.<ext>
// ويُحفظ **اسم الملف فقط** في `company_logo` (وليس مساراً مطلقاً).
//
// التوافق الخلفي: `resolvePath` يقبل المسار المطلق القديم ويرجعه كما هو إن
// وُجد، فلا تنكسر إعدادات منشآت سبق ضبط شعارها.
//
// ملاحظة: لا يكتب هذا الملف شيئاً تحت `data\` إطلاقاً.
// ============================================================================

import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path_provider/path_provider.dart';

class BrandingStore {
  BrandingStore._();

  /// اسم مجلد الشعار داخل بيانات التطبيق المحلية.
  static const String _folderName = 'YAseenERP/branding';

  /// بادئة أسماء الملفات المحكومة؛ تُستخدم للتمييز عن المسارات القديمة.
  static const String filePrefix = 'logo_';

  /// بصمة 8 أحرف سادسة عشرية لمحتوى الملف (FNV-1a 32-bit).
  ///
  /// تُستخدم لتمييز الشعارات بدل الاعتماد على تبعية `crypto` العابرة،
  /// ولا يلزم منها أمان تشفيري — الغرض منع التكرار وإبطال القديم فقط.
  static String _fingerprint(List<int> bytes) {
    var hash = 0x811C9DC5;
    for (final byte in bytes) {
      hash ^= byte & 0xFF;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    // ادمج الطول أيضاً حتى تختلف الملفات المتشابهة البداية.
    final mixed = (hash ^ bytes.length) & 0xFFFFFFFF;
    return mixed.toRadixString(16).padLeft(8, '0').substring(0, 8);
  }

  static Directory? _cachedDir;

  /// مجلد الشعار المحكوم، يُنشأ عند الحاجة.
  static Future<Directory?> _brandingDir() async {
    final cached = _cachedDir;
    if (cached != null) return cached;
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}$_folderName');
      if (!await dir.exists()) await dir.create(recursive: true);
      _cachedDir = dir;
      return dir;
    } catch (e) {
      debugPrint('BrandingStore: تعذّر تهيئة مجلد الشعار — $e');
      return null;
    }
  }

  /// هل القيمة المحفوظة معرّف ملف محكوم (لا مسار مطلق)؟
  static bool isManagedRef(String value) {
    final v = value.trim();
    if (v.isEmpty) return false;
    return !v.contains('\\') && !v.contains('/') && v.startsWith(filePrefix);
  }

  /// ينسخ الشعار المختار إلى المسار المحكوم ويعيد **اسم الملف** لحفظه.
  ///
  /// إن فشل النسخ (صلاحيات/قرص) يُعاد المسار الأصلي كما هو حتى لا يُفقد
  /// اختيار المستخدم — الطباعة ستستمر عبر مسار التوافق الخلفي.
  static Future<String> adopt(String sourcePath) async {
    final src = sourcePath.trim();
    if (src.isEmpty) return src;
    final source = File(src);
    try {
      if (!await source.exists()) return src;
      final dir = await _brandingDir();
      if (dir == null) return src;

      final bytes = await source.readAsBytes();
      if (bytes.isEmpty) return src;

      final dot = src.lastIndexOf('.');
      var ext = dot >= 0 ? src.substring(dot + 1).toLowerCase() : 'png';
      if (ext == 'jpeg') ext = 'jpg';
      if (!const <String>{'png', 'jpg', 'webp', 'gif', 'bmp'}.contains(ext)) {
        ext = 'png';
      }

      // بصمة المحتوى: تمنع تكرار الملفات المتطابقة وتُبطل القديم تلقائياً.
      final digest = _fingerprint(bytes);
      final fileName = '$filePrefix$digest.$ext';
      final target = File('${dir.path}${Platform.pathSeparator}$fileName');

      if (!await target.exists() || await target.length() != bytes.length) {
        await target.writeAsBytes(bytes, flush: true);
      }

      // نظّف الشعارات القديمة (بصمات سابقة) — يبقى ملف واحد فقط.
      try {
        await for (final entity in dir.list()) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.last;
          if (name == fileName) continue;
          if (!name.startsWith(filePrefix)) continue;
          await entity.delete();
        }
      } catch (_) {
        // التنظيف تحسيني — لا يُفشل الحفظ.
      }

      return fileName;
    } catch (e) {
      debugPrint('BrandingStore: تعذّر نسخ الشعار — $e');
      return src;
    }
  }

  /// يحوّل القيمة المحفوظة في `company_logo` إلى مسار ملف مطلق قابل للقراءة.
  ///
  /// القبول بالترتيب:
  ///  1. معرّف محكوم (`logo_ab12cd34.png`) → مسار داخل مجلد الشعار.
  ///  2. مسار مطلق قديم موجود → يُعاد كما هو (توافق خلفي).
  ///  3. غير ذلك → `null` (تُطبع الفاتورة بلا شعار).
  static Future<String?> resolvePath(String value) async {
    final raw = value.trim();
    if (raw.isEmpty) return null;

    if (isManagedRef(raw)) {
      final dir = await _brandingDir();
      if (dir == null) return null;
      final file = File('${dir.path}${Platform.pathSeparator}$raw');
      if (await file.exists()) return file.path;
      return null;
    }

    // توافق خلفي: مسار مطلق محفوظ قبل هذا التغيير.
    final legacy = File(raw);
    if (await legacy.exists()) return legacy.path;
    return null;
  }

  /// المسار المطلق الحالي للشعار (للعرض في الواجهة)، أو `null`.
  static Future<File?> currentFile(String value) async {
    final path = await resolvePath(value);
    if (path == null) return null;
    return File(path);
  }

  /// نسخة متزامنة من [resolvePath] لعرض الصورة في الواجهة أثناء `build`.
  ///
  /// تعمل بلا انتظار لأنها تستخدم المجلد المخزَّن مؤقتاً بعد أول تهيئة؛
  /// إن لم يكن المجلد مهيأً بعد تُجرَّب القيمة كمسار مطلق (توافق خلفي).
  static String? syncPath(String value) {
    final raw = value.trim();
    if (raw.isEmpty) return null;

    if (isManagedRef(raw)) {
      final dir = _cachedDir;
      if (dir == null) return null;
      final file = File('${dir.path}${Platform.pathSeparator}$raw');
      return file.existsSync() ? file.path : null;
    }

    final legacy = File(raw);
    return legacy.existsSync() ? legacy.path : null;
  }

  /// يهيّئ المجلد مسبقاً حتى تعمل [syncPath] في أول رسم للواجهة.
  static Future<void> warmUp() async {
    await _brandingDir();
  }
}
