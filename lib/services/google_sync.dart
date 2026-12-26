import 'dart:convert';
import 'dart:typed_data';

import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/projects_controller.dart';
import 'projects_backup.dart';

/// نتيجة عملية مزامنة Drive (رفع أو استعادة).
class GoogleSyncResult {
  const GoogleSyncResult({required this.ok, required this.message});
  final bool ok;
  final String message;
}

/// تسجيل الدخول بحساب Google ومزامنة المشروعات عبر Google Drive AppData (مخفي وخاص بالتطبيق).
/// لا يرفع أي مفاتيح أو Tokens أو إعدادات سرية — يستخدم ProjectsBackup.exportAll / importAll فقط.
class GoogleSyncService {
  GoogleSyncService._();

  static const String _scopeDriveAppData = 'https://www.googleapis.com/auth/drive.appdata';
  static const String _backupFileName = 'ai_app_factory_backup.zip';
  static const String _prefLastSync = 'google_sync_last_at';

  static final GoogleSignIn _signIn = GoogleSignIn(
    scopes: const <String>['email', _scopeDriveAppData],
  );

  static GoogleSignInAccount? get currentUser => _signIn.currentUser;

  /// محاولة استعادة جلسة Google السابقة بدون إظهار نافذة دخول.
  static Future<GoogleSignInAccount?> restoreSession() async {
    try {
      return await _signIn.signInSilently();
    } catch (_) {
      return null;
    }
  }

  /// تسجيل الدخول التفاعلي بحساب Google.
  static Future<GoogleSignInAccount> signIn() async {
    try {
      final account = await _signIn.signIn();
      if (account == null) {
        throw Exception('تم إلغاء تسجيل الدخول.');
      }
      return account;
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('ApiException: 10') || msg.contains('DEVELOPER_ERROR') || msg.contains('sign_in_failed')) {
        throw Exception(
          'إعداد Google Cloud غير مكتمل لهذا التطبيق بعد. '
          'سجّل اسم الحزمة (com.example.ai_app_factory) وبصمة SHA-1 في Google Cloud Console ثم أعد المحاولة.',
        );
      }
      rethrow;
    }
  }

  static Future<void> signOut() => _signIn.signOut();

  static Future<DateTime?> lastSyncAt() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefLastSync);
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  static Future<void> _saveLastSyncNow() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefLastSync, DateTime.now().toIso8601String());
  }

  static Future<Map<String, String>> _authHeaders() async {
    var account = _signIn.currentUser ?? await _signIn.signInSilently();
    account ??= await _signIn.signIn();
    if (account == null) {
      throw Exception('سجّل الدخول بحساب Google أولاً.');
    }
    Map<String, String> headers;
    try {
      headers = await account.authHeaders;
    } catch (e) {
      // في google_sign_in على أندرويد قد يظهر خطأ main thread deadlock مرة واحدة عقب الموافقة الأولى مباشرةً.
      if (e.toString().contains('main thread can lead to deadlock')) {
        await Future<void>.delayed(const Duration(milliseconds: 800));
        headers = await account.authHeaders;
      } else {
        rethrow;
      }
    }
    if (headers.isEmpty) {
      throw Exception('تعذّر الحصول على صلاحية الوصول إلى Google Drive.');
    }
    return headers;
  }

  static String _formatSize(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  static Future<String?> _findBackupFileId(Map<String, String> headers) async {
    final uri = Uri.https('www.googleapis.com', '/drive/v3/files', {
      'spaces': 'appDataFolder',
      'fields': 'files(id,name,modifiedTime,size)',
      'q': "name='$_backupFileName' and trashed=false",
      'orderBy': 'modifiedTime desc',
      'pageSize': '5',
    });
    final res = await http.get(uri, headers: headers).timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw Exception('فشل البحث في Drive (HTTP ${res.statusCode}).');
    }
    final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final files = (data['files'] as List<dynamic>? ?? const <dynamic>[]);
    if (files.isEmpty) return null;
    final first = files.first as Map<String, dynamic>;
    return first['id'] as String?;
  }

  /// رفع كل المشروعات (ZIP بدون أسرار) إلى مجلد AppData المخفي في Google Drive.
  static Future<GoogleSyncResult> uploadBackup(ProjectsController projects) async {
    try {
      final headers = await _authHeaders();
      final bytes = await ProjectsBackup.exportAll(projects);
      if (bytes.isEmpty) {
        return const GoogleSyncResult(ok: false, message: 'تعذّر تجهيز ملف النسخة الاحتياطية.');
      }
      final existingId = await _findBackupFileId(headers);
      final meta = existingId == null
          ? jsonEncode({'name': _backupFileName, 'parents': ['appDataFolder']})
          : jsonEncode({'name': _backupFileName});

      const boundary = 'bf_drive_sync_boundary_24640';
      final bodyBuilder = BytesBuilder(copy: false);
      bodyBuilder.add(utf8.encode('--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n$meta\r\n'));
      bodyBuilder.add(utf8.encode('--$boundary\r\nContent-Type: application/zip\r\n\r\n'));
      bodyBuilder.add(bytes);
      bodyBuilder.add(utf8.encode('\r\n--$boundary--\r\n'));

      final uri = existingId == null
          ? Uri.https('www.googleapis.com', '/upload/drive/v3/files', {'uploadType': 'multipart'})
          : Uri.https('www.googleapis.com', '/upload/drive/v3/files/$existingId', {'uploadType': 'multipart'});
      final reqHeaders = Map<String, String>.from(headers)
        ..['Content-Type'] = 'multipart/related; boundary=$boundary';

      final res = existingId == null
          ? await http.post(uri, headers: reqHeaders, body: bodyBuilder.toBytes()).timeout(const Duration(minutes: 2))
          : await http.patch(uri, headers: reqHeaders, body: bodyBuilder.toBytes()).timeout(const Duration(minutes: 2));

      if (res.statusCode < 200 || res.statusCode >= 300) {
        return GoogleSyncResult(ok: false, message: 'فشل الرفع إلى Drive (HTTP ${res.statusCode}).');
      }
      await _saveLastSyncNow();
      final sizeText = _formatSize(bytes.length);
      return GoogleSyncResult(ok: true, message: 'تم رفع نسخة سحابية بنجاح (${projects.items.length} مشروع • $sizeText).');
    } catch (e) {
      return GoogleSyncResult(ok: false, message: e.toString().replaceFirst('Exception: ', ''));
    }
  }

  /// استعادة المشروعات من Google Drive AppData (الأحدث يفوز، ولا تُمسح المشاريع الأحدث محلياً).
  static Future<GoogleSyncResult> downloadBackup(ProjectsController projects) async {
    try {
      final headers = await _authHeaders();
      final fileId = await _findBackupFileId(headers);
      if (fileId == null) {
        return const GoogleSyncResult(ok: false, message: 'لا توجد نسخة سحابية محفوظة على هذا الحساب بعد.');
      }
      final uri = Uri.https('www.googleapis.com', '/drive/v3/files/$fileId', {'alt': 'media'});
      final res = await http.get(uri, headers: headers).timeout(const Duration(minutes: 2));
      if (res.statusCode != 200) {
        return GoogleSyncResult(ok: false, message: 'فشل تنزيل النسخة من Drive (HTTP ${res.statusCode}).');
      }
      final result = await ProjectsBackup.importAll(projects, res.bodyBytes);
      if (result == null) {
        return const GoogleSyncResult(ok: false, message: 'الملف على Drive ليس نسخة احتياطية صالحة من المصنع.');
      }
      await _saveLastSyncNow();
      return GoogleSyncResult(
        ok: true,
        message: 'تمت المزامنة: إضافة ${result.added} • تحديث ${result.updated} • متخطّى ${result.skipped}.',
      );
    } catch (e) {
      return GoogleSyncResult(ok: false, message: e.toString().replaceFirst('Exception: ', ''));
    }
  }
}
