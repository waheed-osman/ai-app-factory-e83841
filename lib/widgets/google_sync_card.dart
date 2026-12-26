import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:provider/provider.dart';

import '../providers/projects_controller.dart';
import '../services/google_sync.dart';

/// بطاقة تسجيل الدخول بحساب Google ومزامنة المشروعات عبر Google Drive AppData.
class GoogleSyncCard extends StatefulWidget {
  const GoogleSyncCard({super.key});

  @override
  State<GoogleSyncCard> createState() => _GoogleSyncCardState();
}

class _GoogleSyncCardState extends State<GoogleSyncCard> {
  GoogleSignInAccount? _account;
  DateTime? _lastSync;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final acc = await GoogleSyncService.restoreSession();
    final last = await GoogleSyncService.lastSyncAt();
    if (!mounted) return;
    setState(() {
      _account = acc;
      _lastSync = last;
    });
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? Theme.of(context).colorScheme.error : null,
      ),
    );
  }

  String _fmt(DateTime dt) {
    final l = dt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${l.year}/${two(l.month)}/${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
  }

  Future<void> _signIn() async {
    setState(() => _busy = true);
    try {
      final acc = await GoogleSyncService.signIn();
      final last = await GoogleSyncService.lastSyncAt();
      if (!mounted) return;
      setState(() {
        _account = acc;
        _lastSync = last;
      });
      _toast('تم تسجيل الدخول: ${acc.email}');
    } catch (e) {
      _toast(e.toString().replaceFirst('Exception: ', ''), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    setState(() => _busy = true);
    try {
      await GoogleSyncService.signOut();
      if (!mounted) return;
      setState(() => _account = null);
      _toast('تم تسجيل الخروج من حساب Google.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _upload() async {
    final projects = context.read<ProjectsController>();
    setState(() => _busy = true);
    try {
      final res = await GoogleSyncService.uploadBackup(projects);
      final last = await GoogleSyncService.lastSyncAt();
      if (!mounted) return;
      setState(() => _lastSync = last);
      _toast(res.message, error: !res.ok);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _download() async {
    final projects = context.read<ProjectsController>();
    setState(() => _busy = true);
    try {
      final res = await GoogleSyncService.downloadBackup(projects);
      final last = await GoogleSyncService.lastSyncAt();
      if (!mounted) return;
      setState(() => _lastSync = last);
      _toast(res.message, error: !res.ok);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final acc = _account;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.cloud_done_outlined, color: acc != null ? cs.primary : cs.outline),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'مزامنة Google Drive بدون مفاتيح',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        acc == null
                            ? 'سجّل الدخول بحساب Google لحفظ واستعادة مشاريعك بين الأجهزة.'
                            : '${acc.email}${_lastSync == null ? '' : '\nآخر مزامنة: ${_fmt(_lastSync!)}'}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                if (acc != null)
                  IconButton(
                    tooltip: 'تسجيل الخروج',
                    onPressed: _busy ? null : _signOut,
                    icon: const Icon(Icons.logout, size: 20),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (acc == null)
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _signIn,
                icon: _busy
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.login),
                label: const Text('تسجيل الدخول بحساب Google'),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _busy ? null : _upload,
                    icon: _busy
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.cloud_upload_outlined),
                    label: const Text('رفع إلى Drive'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _download,
                    icon: const Icon(Icons.cloud_download_outlined),
                    label: const Text('استعادة من Drive'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
