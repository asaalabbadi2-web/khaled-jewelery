import 'package:flutter/material.dart';

import '../services/scale/scale_link.dart';
import '../services/scale/scale_service.dart';
import '../theme/app_semantic_colors.dart';
import '../utils/currency_utils.dart' show formatGrams;

/// «الميزان» (ADR-106): where the scale is connected and checked before it is
/// trusted -- its port picked once on this computer, what it is, what it weighs
/// now, its tare and zero, and the lines it sends as they come, against the
/// port's settings the system holds (changed in the settings' «الأصناف والقطع»).
class ScaleScreen extends StatelessWidget {
  const ScaleScreen({super.key, required this.scale, required this.settings});

  final ScaleService scale;

  /// The system's settings: the scale's port is read from them.
  final Map<String, dynamic> settings;

  static ScalePortSettings portOf(Map<String, dynamic> settings) => ScalePortSettings.fromSettings(settings);

  @override
  Widget build(BuildContext context) {
    final port = portOf(settings);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(title: const Text('الميزان')),
        body: ListenableBuilder(
          listenable: scale,
          builder: (context, _) => Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _state(context, port),
                  const SizedBox(height: 12),
                  if (scale.connected) ...[_live(context), const SizedBox(height: 12), _recent(context)],
                  const SizedBox(height: 12),
                  _help(context, port),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _state(BuildContext context, ScalePortSettings port) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final ok = scale.connected;
    final busy = scale.state == ScaleState.connecting;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(ok ? Icons.scale : Icons.link_off, color: ok ? tones.ready.fg : theme.colorScheme.outline),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    scale.words ?? '',
                    key: const Key('scale-state'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text('إعداد الاتصال: $port', style: theme.textTheme.bodySmall),
            if (scale.state != ScaleState.unsupported) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const Key('scale-choose'),
                    icon: const Icon(Icons.usb),
                    label: Text(ok ? 'اختيار منفذ آخر' : 'اختيار منفذ الميزان'),
                    onPressed: busy ? null : () => scale.connect(port, choose: true),
                  ),
                  if (!ok)
                    OutlinedButton.icon(
                      key: const Key('scale-reconnect'),
                      icon: const Icon(Icons.refresh),
                      label: const Text('إعادة الاتصال'),
                      onPressed: busy ? null : () => scale.connect(port, choose: false),
                    ),
                  if (ok)
                    TextButton.icon(
                      key: const Key('scale-disconnect'),
                      icon: const Icon(Icons.link_off),
                      label: const Text('قطع الاتصال'),
                      onPressed: scale.disconnect,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _live(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final weight = scale.weight;
    final refusal = scale.refusal;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  weight == null ? '—' : formatGrams(weight.grams, decimals: 2),
                  key: const Key('scale-live'),
                  textDirection: TextDirection.ltr,
                  style: theme.textTheme.displaySmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                ),
                const SizedBox(width: 8),
                Text('جم', style: theme.textTheme.titleMedium),
                const Spacer(),
                if (weight != null)
                  Text(
                    weight.stable ? 'مستقر' : 'يتحرك',
                    key: const Key('scale-stable'),
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: weight.stable ? tones.ready.fg : tones.warning.fg,
                    ),
                  ),
              ],
            ),
            if (refusal != null) ...[
              const SizedBox(height: 8),
              Text(
                refusal.words,
                key: const Key('scale-refusal'),
                style: theme.textTheme.bodyMedium?.copyWith(color: tones.blocked.fg),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  key: const Key('scale-tare'),
                  icon: const Icon(Icons.remove_circle_outline),
                  label: const Text('طرح الوعاء'),
                  onPressed: scale.tare,
                ),
                OutlinedButton.icon(
                  key: const Key('scale-zero'),
                  icon: const Icon(Icons.exposure_zero),
                  label: const Text('تصفير'),
                  onPressed: scale.zero,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _recent(BuildContext context) {
    final theme = Theme.of(context);
    final lines = scale.recent.reversed.take(12).toList();
    return Card(
      key: const Key('scale-recent'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('آخر ما أرسله الميزان', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            if (lines.isEmpty)
              Text('لم يصل شيء بعد', style: theme.textTheme.bodySmall)
            else
              for (final line in lines)
                Text(
                  line,
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.left,
                  style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                ),
          ],
        ),
      ),
    );
  }

  Widget _help(BuildContext context, ScalePortSettings port) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('قبل أول اتصال', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            for (final step in [
              'صِل الميزان بحاسبه بمحوّل USB إلى RS-232.',
              'افتح النظام على ذلك الحاسب في Chrome بعنوان localhost؛ من حاسب آخر لا يصل المتصفح إلى المنفذ.',
              'في قائمة الميزان: الاتصال RS232 بـ ${port.baudRate} وإطار ${port.frame}، والتحكم بالتدفق '
                  '${port.flowControl == 'none' ? '«None» (لا Xon/Xoff)' : '«Hardware»'}، والوحدة g.',
              'إعداد الاتصال يُغيَّر من الإعدادات ← الأصناف والقطع، ليطابق قائمة الميزان.',
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text('• $step', style: theme.textTheme.bodySmall),
              ),
          ],
        ),
      ),
    );
  }
}
