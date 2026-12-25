// lib/services/logs_service.dart
//
// الوصول إلى مجلد سجلات التشغيل وفتحه للمستخدم.
//
// لماذا نحتاج هذا: عندما يتأخّر التجهيز، الرسالة وحدها لا تكفي — الدعم
// يحتاج `launcher.log` و`server_error.log`، والمستخدم لا يعرف أين هي.
// زرّ «فتح مجلد السجلات» يوصله إليها بنقرة.
//
// المسار يجب أن يطابق `runtime_dir()` في launcher.py حرفياً وإلا فتحنا
// مجلداً فارغاً. الترتيب هناك: YASEEN_RUNTIME_DIR ← مجلد البرنامج ←
// %PROGRAMDATA%\YAseenERP ← %LOCALAPPDATA%\YAseenERP.

import 'dart:io';

import 'package:flutter/foundation.dart';

/// نتيجة محاولة فتح مجلد السجلات.
class OpenLogsResult {
  const OpenLogsResult(this.opened, this.path, {this.message});

  /// نجح فتح المجلد في مستكشف الملفات.
  final bool opened;

  /// المسار الذي حاولنا فتحه (يُعرض للمستخدم عند الفشل كي ينسخه).
  final String path;

  /// سبب عربي مبسّط عند الفشل.
  final String? message;
}

class LogsService {
  LogsService._();

  /// أسماء ملفات السجلات التي يكتبها المشغّل/الخادم.
  static const List<String> _logFiles = <String>[
    'launcher.log',
    'server_error.log',
  ];

  /// مرشّحو مجلد السجلات بترتيب الأولوية (مطابق لـ launcher.py).
  static List<String> candidateDirs() {
    final List<String> dirs = <String>[];

    final String override = (Platform.environment['YASEEN_RUNTIME_DIR'] ?? '').trim();
    if (override.isNotEmpty) {
      dirs.add(override.replaceAll('/', '\\'));
    }

    // مجلد البرنامج (بجوار ملف التشغيل التنفيذي للواجهة).
    try {
      final File exe = File(Platform.resolvedExecutable);
      final Directory exeDir = exe.parent;
      dirs.add(exeDir.path);
      // الواجهة تسكن مجلداً فرعياً داخل حزمة الإصدار؛ السجلات في الأعلى.
      dirs.add(exeDir.parent.path);
    } catch (_) {}

    final String programData =
        (Platform.environment['PROGRAMDATA'] ?? r'C:\ProgramData').trim();
    dirs.add('$programData\\YAseenERP');

    final String localAppData = (Platform.environment['LOCALAPPDATA'] ??
            Platform.environment['USERPROFILE'] ??
            '')
        .trim();
    if (localAppData.isNotEmpty) {
      dirs.add('$localAppData\\YAseenERP');
    }

    return dirs;
  }

  /// أفضل مجلد سجلات موجود: يُفضّل ما يحتوي فعلاً ملفّ سجل.
  static String? existingDir() {
    final List<String> dirs = candidateDirs();
    // أولاً: مجلد يحتوي سجلاً فعلياً.
    for (final String dir in dirs) {
      for (final String name in _logFiles) {
        try {
          if (File('$dir\\$name').existsSync()) return dir;
        } catch (_) {}
      }
    }
    // ثانياً: أي مجلد موجود فعلاً (قد يكون فارغاً قبل أول تشغيل).
    for (final String dir in dirs) {
      try {
        if (Directory(dir).existsSync()) return dir;
      } catch (_) {}
    }
    return null;
  }

  /// يفتح مجلد السجلات في مستكشف ويندوز.
  ///
  /// لا يفتح رابطاً (`file://`) لأن السلوك يختلف بين البيئات؛ استدعاء
  /// `explorer.exe` مباشرةً هو المسار الموثوق على ويندوز.
  static Future<OpenLogsResult> openLogsFolder() async {
    final String? dir = existingDir();
    if (dir == null) {
      return const OpenLogsResult(
        false,
        '',
        message: 'لم يُعثر على مجلد السجلات بعد. شغّل البرنامج مرة أخرى ثم أعد المحاولة.',
      );
    }

    if (!Platform.isWindows) {
      return OpenLogsResult(false, dir, message: 'فتح المجلد متاح على ويندوز فقط.');
    }

    try {
      // explorer.exe يُرجع رمز خروج غير صفري أحياناً حتى عند النجاح،
      // لذلك لا نعتمد على رمز الخروج بل على إنشاء العملية.
      await Process.run(
        'explorer.exe',
        <String>[dir],
        runInShell: false,
      );
      return OpenLogsResult(true, dir);
    } catch (e) {
      debugPrint('LogsService.openLogsFolder failed: $e');
      return OpenLogsResult(
        false,
        dir,
        message: 'تعذّر فتح المجلد تلقائياً. المسار: $dir',
      );
    }
  }
}
