import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_semantic_colors.dart';
import '../utils/bidi.dart';
import '../utils/currency_utils.dart' show formatAmount;
import '../utils/display_date.dart';
import '../web_file_io.dart' as web_io;
import '../widgets/app_state_views.dart';

/// «تطبيق القارئ» (ADR-112 م4ب): the reader app's current release on the shop's server -- what every reader should
/// carry -- its upload for who holds «تحديث تطبيق القارئ» (system.app_release), and, in the browser, its download
/// for installing a reader the first time. A reader already carrying the app is offered the update by itself.
class AppReleaseScreen extends StatefulWidget {
  const AppReleaseScreen({super.key, this.api, required this.mayUpload});

  final ApiService? api;
  final bool mayUpload;

  @override
  State<AppReleaseScreen> createState() => _AppReleaseScreenState();
}

class _AppReleaseScreenState extends State<AppReleaseScreen> {
  late final ApiService _api = widget.api ?? ApiService();
  Map<String, dynamic>? _release;
  bool _loading = true;
  bool _working = false;
  String? _said;
  bool _saidIsError = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final release = await _api.appRelease();
      if (mounted) setState(() => _release = release);
    } on ApiException catch (e) {
      if (mounted) _say(e.message, error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  static String _short(String sha) => sha.length > 16 ? '${sha.substring(0, 16)}…' : sha;

  void _say(String words, {bool error = false}) => setState(() {
        _said = words;
        _saidIsError = error;
      });

  Future<void> _upload() async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['apk'], withData: true);
    final file = picked?.files.single;
    final bytes = file?.bytes;
    if (file == null || bytes == null) return;
    setState(() => _working = true);
    try {
      final release = await _api.uploadAppRelease(bytes, filename: file.name);
      if (!mounted) return;
      setState(() => _release = release);
      _say('رُفعت النسخة؛ تعرض القوارئ «تحديث متاح» عند فتح التطبيق');
    } on ApiException catch (e) {
      if (mounted) _say(e.message, error: true);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _download() async {
    final release = _release;
    if (release == null) return;
    setState(() => _working = true);
    try {
      final bytes = await _api.appReleaseFile();
      final label = '${release['label'] ?? ''}'.replaceAll('+', '-');
      web_io.downloadBytes('khaledjewels-reader-${label.isEmpty ? 'latest' : label}.apk', bytes,
          'application/vnd.android.package-archive');
    } on ApiException catch (e) {
      if (mounted) _say(e.message, error: true);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final release = _release;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(title: const Text('تطبيق القارئ')),
        body: _loading
            ? const AppLoadingView(summaryBlocks: 0, rows: 3)
            : ListView(padding: const EdgeInsets.all(16), children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: release == null
                        ? const Text('لم تُرفع نسخة من تطبيق القارئ بعد')
                        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('النسخة الحالية', style: theme.textTheme.titleSmall),
                            const SizedBox(height: 4),
                            Text('${release['label'] == '' ? '—' : release['label']}',
                                key: const Key('app-release-label'),
                                textDirection: TextDirection.ltr,
                                style: theme.textTheme.headlineSmall),
                            const SizedBox(height: 8),
                            Text(
                              'الحجم ${isolateLatin('${formatAmount((release['bytes'] as num) / 1e6, decimals: 1)} MB')}'
                              ' · رفعها ${release['uploaded_by']}'
                              ' · ${displayDate(DateTime.tryParse('${release['uploaded_at']}'))}',
                              style: theme.textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 4),
                            Text(isolateLatin('SHA-256 ${_short('${release['sha256']}')}'),
                                style: theme.textTheme.bodySmall),
                          ]),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'القارئ الذي يحمل التطبيق يعرض «تحديث متاح» وحده عند فتحه. '
                  'ولتثبيته أول مرة: افتح النظام في متصفح القارئ، ثم هذه الشاشة، ونزّل التطبيق وثبّته.',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
                if (kIsWeb && release != null)
                  OutlinedButton.icon(
                    key: const Key('app-release-download'),
                    onPressed: _working ? null : _download,
                    icon: const Icon(Icons.download),
                    label: const Text('نزّل التطبيق للتثبيت'),
                  ),
                if (widget.mayUpload) ...[
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    key: const Key('app-release-upload'),
                    onPressed: _working ? null : _upload,
                    icon: const Icon(Icons.upload),
                    label: const Text('ارفع نسخة جديدة'),
                  ),
                ],
                if (_said != null) ...[
                  const SizedBox(height: 12),
                  Text(_said!, style: theme.textTheme.bodyMedium?.copyWith(color: _saidIsError ? tones.blocked.fg : null)),
                ],
              ]),
      ),
    );
  }
}
