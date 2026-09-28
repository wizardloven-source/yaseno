import 'package:flutter/material.dart';
import 'package:dio/dio.dart';

class ErrorUtils {
  /// رسالة موحّدة تُعرض عند رفض الخادم الطلب لغياب الصلاحية (403).
  ///
  /// تُقرأ قبل أي استخراج لـ detail من الخادم، عمداً: كانت 403 تمرّ إلى
  /// استخراج `detail` أولاً، فيظهر نص الخادم الحرفي للمستخدم. وكان نص
  /// الخادم يختلف حسب نمط الحارس المستخدم في المسار (بعضها يسرّب رمز
  /// الصلاحية الداخلي). الآن الرسالة واحدة مهما كان المسار.
  static const String permissionDeniedMessage =
      'ليس لديك صلاحية للقيام بهذا الإجراء. راجع مدير النظام لمنحك الصلاحية.';

  /// هل هذا الخطأ رفض صلاحية (403)؟
  ///
  /// يراعي أن بعض الشاشات تمرّر `e.toString()` (نص) بدل الاستثناء نفسه،
  /// وفي هذه الحالة لا توجد حالة HTTP، فيُكتشف 403 من النص.
  static bool isPermissionDenied(dynamic error) {
    if (error is DioException) {
      if (error.response?.statusCode == 403) return true;
      if (error.error is DioException) {
        return (error.error as DioException).response?.statusCode == 403;
      }
    }
    if (error is int) return error == 403;
    final text = error?.toString() ?? '';
    return text.contains('403') || text.contains('Forbidden');
  }

  /// Sanitizes raw exception messages into user-friendly Arabic messages
  static String sanitize(dynamic error) {
    // 403 أولاً: لا نريد أن يمرر إلى استخراج detail من الخادم.
    if (isPermissionDenied(error)) return permissionDeniedMessage;

    // If it's a DioException carrying a server response, prefer the server's
    // detail message (e.g. "كلمة المرور يجب ألا تقل عن 10 أحرف").
    final serverDetail = _serverDetailFromDio(error);
    if (serverDetail != null) return serverDetail;

    final message = error.toString();

    // DioExceptions often contain URLs and status codes
    if (message.contains('DioException') || message.contains('DioError')) {
      if (message.contains('Connection refused') || message.contains('connecting')) {
        return 'لا يمكن الاتصال بالخادم. تحقق من اتصال الإنترنت.';
      }
      if (message.contains('401') || message.contains('Unauthorized')) {
        return 'انتهت صلاحية الجلسة. يرجى تسجيل الدخول مجدداً.';
      }
      if (message.contains('403') || message.contains('Forbidden')) {
        return 'ليس لديك صلاحية للقيام بهذا الإجراء.';
      }
      if (message.contains('404') || message.contains('Not Found')) {
        return 'العنصر المطلوب غير موجود.';
      }
      if (message.contains('422') || message.contains('Validation')) {
        return 'البيانات المدخلة غير صحيحة. تحقق من الحقول المطلوبة.';
      }
      if (message.contains('500') || message.contains('Internal Server Error')) {
        return 'خطأ في الخادم. يرجى المحاولة لاحقاً.';
      }
      if (message.contains('timeout') || message.contains('Timeout')) {
        return 'انتهت مهلة الاتصال. يرجى المحاولة مجدداً.';
      }
      return 'حدث خطأ في الاتصال. يرجى المحاولة مجدداً.';
    }

    if (message.contains('SocketException') || message.contains('Connection refused')) {
      return 'لا يمكن الاتصال بالخادم. تحقق من اتصال الإنترنت.';
    }

    if (message.contains('FormatException') || message.contains('JSON')) {
      return 'خطأ في تنسيق البيانات من الخادم.';
    }

    // Generic fallback - never expose raw exception
    if (message.length > 100) {
      return 'حدث خطأ غير متوقع. يرجى المحاولة مجدداً.';
    }

    // Short messages might be safe to show (like validation errors from backend)
    // But strip common technical prefixes
    String cleaned = message
        .replaceAll(RegExp(r'Exception:?\s*'), '')
        .replaceAll(RegExp(r'Error:?\s*'), '')
        .replaceAll(RegExp(r'DioException\[.*?\]:?\s*'), '')
        .replaceAll(RegExp(r'type\s+\w+\s+is not'), '')
        .trim();

    if (cleaned.isEmpty) {
      return 'حدث خطأ. يرجى المحاولة مجدداً.';
    }

    return cleaned;
  }

  /// يستخرج رسالة الخطأ التفصيلية التي أرسلها الخادم (detail/message) من DioException.
  static String? _serverDetailFromDio(dynamic error) {
    if (error is! DioException) return null;
    final data = error.response?.data;
    if (data is Map) {
      final detail = data['detail'];
      if (detail is String && detail.trim().isNotEmpty) return detail.trim();
      if (detail is List && detail.isNotEmpty) {
        final first = detail.first;
        if (first is Map && (first['msg'] is String)) {
          return (first['msg'] as String).trim();
        }
      }
      final message = data['message'];
      if (message is String && message.trim().isNotEmpty) return message.trim();
    }
    return null;
  }

  /// Shows a sanitized error in a SnackBar
  ///
  /// Permission failures get amber styling rather than red: a 403 is not a
  /// crash, and after the Phase 1 hardening almost every action a user tries
  /// can legitimately return one. Red styling made it read as "the app is
  /// broken" rather than "ask your administrator for the permission".
  static void showErrorSnackBar(BuildContext context, dynamic error) {
    final denied = isPermissionDenied(error);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(sanitize(error)),
        backgroundColor: denied ? Colors.amber.shade800 : Colors.red.shade700,
        duration: Duration(seconds: denied ? 5 : 4),
      ),
    );
  }
}
