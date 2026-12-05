import 'package:flutter/material.dart';

import '../services/server_address.dart';
import '../theme/app_semantic_colors.dart';

/// «عنوان الخادم» (the reader app on production, م4أ): the daily address and the one for when the internet is
/// cut, written on this device; refused in words under the law (ServerAddress.refusal) before anything is kept.
/// Shown before signing in when nothing is set (main.dart's gate), and from «هذا الجهاز» afterwards.
class ServerAddressScreen extends StatefulWidget {
  const ServerAddressScreen({super.key, this.address, this.onSaved});

  final ServerAddress? address;

  /// After the addresses are kept and the one that answers is found -- the gate signs in anew.
  final VoidCallback? onSaved;

  @override
  State<ServerAddressScreen> createState() => _ServerAddressScreenState();
}

class _ServerAddressScreenState extends State<ServerAddressScreen> {
  late final ServerAddress _address = widget.address ?? ServerAddress.instance;
  late final _primary = TextEditingController(text: _address.primary);
  late final _fallback = TextEditingController(text: _address.fallback);
  String? _primaryError;
  String? _fallbackError;
  bool _saving = false;

  @override
  void dispose() {
    _primary.dispose();
    _fallback.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final primaryError = ServerAddress.refusal(_primary.text);
    final fallbackError = _fallback.text.trim().isEmpty ? null : ServerAddress.refusal(_fallback.text);
    setState(() {
      _primaryError = primaryError;
      _fallbackError = fallbackError;
    });
    if (primaryError != null || fallbackError != null) return;
    setState(() => _saving = true);
    await _address.save(primary: _primary.text, fallback: _fallback.text);
    if (!mounted) return;
    setState(() => _saving = false);
    widget.onSaved?.call();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(title: const Text('عنوان الخادم')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          Text(
            'اكتب عنوان خادم المحل كما يُفتح في المتصفح. '
            'وعنوان الطوارئ هو العنوان الداخلي، يُستعمل حين ينقطع الإنترنت.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          TextField(
            key: const Key('server-primary'),
            controller: _primary,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: 'العنوان اليومي',
              hintText: 'https://pos.example.com',
              errorText: _primaryError,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('server-fallback'),
            controller: _fallback,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: 'عنوان الطوارئ (اختياري)',
              hintText: 'http://192.168.1.10',
              errorText: _fallbackError,
            ),
          ),
          const SizedBox(height: 16),
          if (_address.primary.isNotEmpty)
            ListenableBuilder(
              listenable: _address,
              builder: (context, _) => Text(
                !_address.reachable
                    ? 'لا يجيب أيّ العنوانين الآن'
                    : _address.onFallback
                        ? 'يعمل على عنوان الطوارئ'
                        : 'يعمل على العنوان اليومي',
                key: const Key('server-state'),
                style: theme.textTheme.bodyMedium?.copyWith(color: _address.reachable ? null : tones.blocked.fg),
              ),
            ),
          const SizedBox(height: 16),
          FilledButton(
            key: const Key('server-save'),
            onPressed: _saving ? null : _save,
            child: Text(_saving ? 'يفحص…' : 'احفظ'),
          ),
        ]),
      ),
    );
  }
}
