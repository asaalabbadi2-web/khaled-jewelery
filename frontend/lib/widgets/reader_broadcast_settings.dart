import 'package:flutter/material.dart';

import '../services/reader_broadcast.dart';
import '../theme/app_semantic_colors.dart';
import '../utils/bidi.dart';

/// «وضع Broadcast» on «فحص القارئ» (the reader app, stage م1): on the reader itself, its broadcast is heard
/// instead of the field. The reader's own settings name the broadcast -- its action, and the extra that holds
/// the value: written here as they are there, kept on this device. What came is said under them -- how many
/// broadcasts, and the extras the last one held -- so a wrong extra is found from what the reader sent.
///
/// Or the maker's library (ADR-111 ب1): the app opens the reader itself, nothing set in the reader's own app;
/// one source at a time -- chosen, the broadcast's switch and names wait.
class ReaderBroadcastSettings extends StatefulWidget {
  const ReaderBroadcastSettings({super.key, required this.broadcast});
  final ReaderBroadcast broadcast;

  @override
  State<ReaderBroadcastSettings> createState() => _ReaderBroadcastSettingsState();
}

class _ReaderBroadcastSettingsState extends State<ReaderBroadcastSettings> {
  late final _action = TextEditingController(text: widget.broadcast.action);
  late final _extra = TextEditingController(text: widget.broadcast.extra);
  late bool _on = widget.broadcast.on;
  late bool _sdk = widget.broadcast.sdk;
  late int _power = widget.broadcast.power;
  late int _onePower = widget.broadcast.onePower;
  bool _saving = false;

  @override
  void dispose() {
    _action.dispose();
    _extra.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    await widget.broadcast.save(action: _action.text, extra: _extra.text, on: _on, sdk: _sdk, power: _power, onePower: _onePower);
    if (mounted) setState(() => _saving = false);
  }

  /// A power choice among what this reader can read at (ADR-111 ب4): a choice beyond its range is not offered, and
  /// one saved beyond it shows as the nearest it can.
  Widget _powerChoice(ThemeData theme, ReaderBroadcast b, String title, String key, int selected,
      void Function(int) choose) {
    final offered = b.availablePowers;
    final shown = offered.contains(selected)
        ? selected
        : offered.reduce((a, c) => (c - selected).abs() < (a - selected).abs() ? c : a);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(title, style: theme.textTheme.titleSmall),
      const SizedBox(height: 8),
      SegmentedButton<int>(
        segments: [
          for (final dbm in offered)
            ButtonSegment(
              value: dbm,
              label: Text('${_words[dbm] ?? ''} ${isolateLatin('$dbm dBm')}'.trim(), key: Key('$key-$dbm')),
            ),
        ],
        selected: {shown},
        onSelectionChanged: (v) => setState(() => choose(v.first)),
      ),
    ]);
  }

  static const _words = {10: 'أقرب', 15: 'قريب', 25: 'متوسط', 33: 'كامل'};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    return ListenableBuilder(
      listenable: widget.broadcast,
      builder: (context, _) {
        final b = widget.broadcast;
        final changed =
            _action.text.trim() != b.action || _extra.text.trim() != b.extra || _on != b.on || _sdk != b.sdk || _power != b.power || _onePower != b.onePower;
        return Card(
          key: const Key('reader-broadcast'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SwitchListTile(
                key: const Key('reader-sdk-on'),
                contentPadding: EdgeInsets.zero,
                title: const Text('القراءة بمكتبة القارئ'),
                subtitle: const Text('يفتح التطبيقُ القارئَ بنفسه ويقرأ بزرّه، بلا ضبط في تطبيق القارئ الأصلي. '
                    'أغلق تطبيق القارئ الأصلي قبل التشغيل.'),
                value: _sdk,
                onChanged: (v) => setState(() => _sdk = v),
              ),
              if (_sdk) ...[
                // the read power (ADR-111 ب2, ب3): a count's -- the whole showcase -- and one piece's -- near enough
                // not to read the next one
                _powerChoice(theme, b, 'قوة القراءة في الجرد', 'reader-sdk-power', _power, (v) => _power = v),
                const SizedBox(height: 8),
                _powerChoice(
                    theme, b, 'قوة القراءة لقطعة واحدة', 'reader-sdk-one-power', _onePower, (v) => _onePower = v),
                if (b.sdkFacts != null) ...[
                  const SizedBox(height: 8),
                  Text(isolateLatin(b.sdkFacts!), key: const Key('reader-sdk-facts'), style: theme.textTheme.bodySmall),
                ],
                const SizedBox(height: 8),
              ],
              const Divider(),
              SwitchListTile(
                key: const Key('reader-broadcast-on'),
                contentPadding: EdgeInsets.zero,
                title: const Text('القراءة بوضع Broadcast'),
                subtitle: const Text('يسمع التطبيقُ القارئَ مباشرة بدل أن يكتب في الحقل. '
                    'اختر في إعداد القارئ وضع الإرسال Broadcast، واكتب هنا اسمي الإجراء والحقل كما هما هناك.'),
                value: _on,
                onChanged: _sdk ? null : (v) => setState(() => _on = v),
              ),
              TextField(
                key: const Key('reader-broadcast-action'),
                controller: _action,
                enabled: !_sdk,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(labelText: 'اسم الإجراء (Action)'),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('reader-broadcast-extra'),
                controller: _extra,
                enabled: !_sdk,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(labelText: 'اسم الحقل (Extra)'),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: Text(
                    b.error != null
                        ? 'لا يسمع: ${b.error}'
                        : b.sdk
                            ? (b.sdkOpen
                                ? 'القارئ مفتوح · القوة ${isolateLatin('${b.sdkPower ?? '؟'} dBm')} · '
                                    'ضغطات الزر ${b.presses} · قراءات ${b.heard}'
                                    '${b.foreign > 0 ? ' · ليست من بطاقاتنا ${b.foreign}' : ''}'
                                : 'يفتح القارئ…')
                        : !b.on
                            ? 'متوقف: يُقرأ من الحقل'
                            : b.heard == 0
                                ? 'يسمع… لم تصل رسالة بعد'
                                : 'وصلت ${b.heard} رسالة · حقولها: '
                                    '${b.lastKeys.isEmpty ? 'لا شيء' : b.lastKeys.join('، ')}',
                    key: const Key('reader-broadcast-state'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: b.error != null ? tones.blocked.fg : null,
                    ),
                  ),
                ),
                FilledButton(
                  key: const Key('reader-broadcast-save'),
                  onPressed: _saving || !changed ? null : _save,
                  child: const Text('احفظ'),
                ),
              ]),
            ]),
          ),
        );
      },
    );
  }
}
