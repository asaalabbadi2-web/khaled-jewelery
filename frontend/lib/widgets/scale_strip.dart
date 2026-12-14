import 'package:flutter/material.dart';

import '../screens/scale_screen.dart';
import '../services/scale/mt_sics.dart';
import '../services/scale/scale_link.dart';
import '../services/scale/scale_service.dart';
import '../theme/app_semantic_colors.dart';
import '../utils/currency_utils.dart' show formatGrams;

/// The scale's strip beside a weight field (ADR-106), one for every screen
/// that reads it: connected or why not, what the pan weighs now (stable or
/// moving), its refusal, «خذ الوزن» for a piece already on the pan, its tare
/// and zero, and «الميزان» to check it. Keys are [keyPrefix]-scale…
class ScaleStrip extends StatelessWidget {
  const ScaleStrip({
    super.key,
    required this.scale,
    required this.settings,
    required this.onTake,
    required this.keyPrefix,
    this.canTake = true,
  });

  final ScaleService scale;

  /// The system's settings: the port is opened with theirs.
  final Map<String, dynamic> settings;
  final ValueChanged<double> onTake;
  final String keyPrefix;

  /// False while the screen cannot take a weight (saving).
  final bool canTake;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: scale,
      builder: (context, _) {
        // where a scale is (the owner, 14 Dec 2026: «تختفي بطاقته وتظهر باتصاله» -- in every screen): a
        // device that never had one, or a browser that cannot reach one, shows nothing; the scale's device
        // not connected, one slim line with «اتصل» -- never silent; connected, the strip whole
        if (scale.state == ScaleState.unsupported || !scale.knownHere) return const SizedBox.shrink();
        if (!scale.connected) return _offLine(context);
        final theme = Theme.of(context);
        final tones = AppSemanticColors.of(context);
        final weight = scale.weight;
        final refusal = scale.refusal;
        final takeable = canTake && weight != null && weight.held && weight.grams >= ScaleCapture.empty;
        final said = <Widget>[
          Icon(
            scale.connected ? Icons.scale : Icons.link_off,
            size: 20,
            color: scale.connected ? tones.ready.fg : theme.colorScheme.outline,
          ),
          const SizedBox(width: 8),
          if (scale.connected && weight != null) ...[
            Text(
              formatGrams(weight.grams, decimals: 2),
              key: Key('$keyPrefix-scale-live'),
              textDirection: TextDirection.ltr,
              style: theme.textTheme.titleLarge?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            ),
            const SizedBox(width: 4),
            Text(
              // stable the scale says at once; held, a second the same (ScaleCapture.hold)
              'جم · ${weight.held ? 'مستقر' : weight.stable ? 'يثبت…' : 'يتحرك'}',
              maxLines: 1,
              style: theme.textTheme.bodySmall?.copyWith(color: weight.held ? tones.ready.fg : tones.warning.fg),
            ),
            const Spacer(),
          ] else
            Expanded(child: Text(scale.words ?? '', style: theme.textTheme.bodySmall)),
        ];
        final acts = <Widget>[
          if (scale.connected) ...[
            TextButton(
              key: Key('$keyPrefix-scale-take'),
              onPressed: takeable ? () => onTake(weight.grams) : null,
              child: const Text('خذ الوزن'),
            ),
            IconButton(
              key: Key('$keyPrefix-scale-tare'),
              tooltip: 'طرح الوعاء',
              icon: const Icon(Icons.remove_circle_outline),
              onPressed: scale.tare,
            ),
            IconButton(
              key: Key('$keyPrefix-scale-zero'),
              tooltip: 'تصفير',
              icon: const Icon(Icons.exposure_zero),
              onPressed: scale.zero,
            ),
          ] else if (scale.state != ScaleState.unsupported && scale.state != ScaleState.connecting)
            TextButton(
              key: Key('$keyPrefix-scale-connect'),
              onPressed: () => scale.connect(ScalePortSettings.fromSettings(settings), choose: true),
              child: const Text('اتصال بالميزان'),
            ),
          IconButton(
            key: Key('$keyPrefix-scale-check'),
            tooltip: 'الميزان: الاتصال والفحص',
            icon: const Icon(Icons.tune),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ScaleScreen(scale: scale, settings: settings),
              ),
            ),
          ),
        ];
        return Card(
          key: Key('$keyPrefix-scale'),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: LayoutBuilder(
              builder: (context, box) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // narrow (a phone, a scrap row): the weight and its words, then the buttons under --
                  // never its words broken letter by letter (the owner, 30 Nov 2026)
                  if (box.maxWidth < 520) ...[
                    Row(children: said),
                    Wrap(alignment: WrapAlignment.end, crossAxisAlignment: WrapCrossAlignment.center, children: acts),
                  ] else
                    Row(children: [...said, ...acts]),
                  if (refusal != null)
                    Text(refusal.words, style: theme.textTheme.bodySmall?.copyWith(color: tones.blocked.fg)),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// The scale's device, not connected: its words and «اتصل», one slim line.
  Widget _offLine(BuildContext context) {
    final theme = Theme.of(context);
    final connecting = scale.state == ScaleState.connecting;
    return Padding(
      key: Key('$keyPrefix-scale-off'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Icon(Icons.link_off, size: 18, color: theme.colorScheme.outline),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              scale.state == ScaleState.failed ? (scale.words ?? ScaleService.idleWords) : ScaleService.idleWords,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          TextButton(
            key: Key('$keyPrefix-scale-connect'),
            onPressed: connecting ? null : () => scale.connect(ScalePortSettings.fromSettings(settings), choose: true),
            child: Text(connecting ? 'يتصل…' : 'اتصل'),
          ),
        ],
      ),
    );
  }
}
