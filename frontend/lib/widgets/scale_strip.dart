import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../screens/scale_screen.dart';
import '../services/scale/mt_sics.dart';
import '../services/scale/scale_link.dart';
import '../services/scale/scale_service.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_tokens.dart';
import '../utils/currency_utils.dart' show formatGrams;
import 'app_shortcuts.dart' show ShortcutHelp;

/// The scale's strip beside a weight field (ADR-106), one for every screen
/// that reads it: connected or why not, what the pan weighs now (stable or
/// moving), its refusal, «خذ الوزن» for a piece already on the pan, its tare
/// and zero, and «الميزان» to check it. Keys are [keyPrefix]-scale…
///
/// Read at a glance (the owner, 16 Dec 2026): the strip's own colour says its
/// state -- ready to take (green), settling (amber), silent, refused or cut
/// (red); a ring fills while the figure holds; «خذ الوزن» filled once it can be
/// taken. And by the keyboard, with no pointer: F2 takes the weight, F8 tares,
/// F9 zeros -- the strip on top answers them (a dialog's, not the screen's
/// under it), on any screen it is in.
class ScaleStrip extends StatefulWidget {
  const ScaleStrip({
    super.key,
    required this.scale,
    required this.settings,
    required this.onTake,
    required this.keyPrefix,
    this.canTake = true,
    this.prominentOff = false,
    this.large = false,
  });

  final ScaleService scale;

  /// The system's settings: the port is opened with theirs.
  final Map<String, dynamic> settings;
  final ValueChanged<double> onTake;
  final String keyPrefix;

  /// False while the screen cannot take a weight (saving).
  final bool canTake;

  /// The scale's device not connected said as a red card, not a slim line --
  /// where the weight is the work (the coding station); a line elsewhere,
  /// where the scale is a help (a sale's, a scrap's row).
  final bool prominentOff;

  /// The weight's figure large, as the scale's own screen shows it -- where the weight is the work (the
  /// coding station); smaller in a row.
  final bool large;

  /// How F1 says the strip's keys.
  static const help = <ShortcutHelp>[
    (keys: 'F2', what: 'خذ الوزن من الميزان'),
    (keys: 'F8', what: 'طرح الوعاء'),
    (keys: 'F9', what: 'تصفير الميزان'),
  ];

  @override
  State<ScaleStrip> createState() => _ScaleStripState();
}

class _ScaleStripState extends State<ScaleStrip> {
  /// The strips shown, oldest first: the keys go to the last one whose route is on top.
  static final _shown = <_ScaleStripState>[];

  ModalRoute<Object?>? _route;

  ScaleService get _scale => widget.scale;

  @override
  void initState() {
    super.initState();
    _shown.add(this);
    HardwareKeyboard.instance.addHandler(_key);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    _shown.remove(this);
    super.dispose();
  }

  bool get _onTop => _route?.isCurrent ?? true;

  /// The weight that can be taken now, or null: connected, standing a second, not empty, the screen not saving.
  double? get _takeable {
    final w = _scale.weight;
    return widget.canTake && _scale.connected && w != null && w.held && w.grams >= ScaleCapture.empty
        ? w.grams
        : null;
  }

  bool _key(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.f2 && key != LogicalKeyboardKey.f8 && key != LogicalKeyboardKey.f9) return false;
    // one strip answers: the last shown whose route is on top
    _ScaleStripState? answering;
    for (final s in _shown.reversed) {
      if (s.mounted && s._onTop) {
        answering = s;
        break;
      }
    }
    if (!identical(answering, this) || !_scale.connected) return false;
    if (key == LogicalKeyboardKey.f2) {
      final grams = _takeable;
      if (grams != null) widget.onTake(grams);
    } else if (key == LogicalKeyboardKey.f8) {
      _scale.tare();
    } else {
      _scale.zero();
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _scale,
      builder: (context, _) {
        // where a scale is (the owner, 14 Dec 2026: «تختفي بطاقته وتظهر باتصاله» -- in every screen): a
        // device that never had one, or a browser that cannot reach one, shows nothing; the scale's device
        // not connected, one slim line with «اتصل» -- never silent; connected, the strip whole
        if (_scale.state == ScaleState.unsupported || !_scale.knownHere) return const SizedBox.shrink();
        if (!_scale.connected) return widget.prominentOff ? _offCard(context) : _offLine(context);
        return _strip(context);
      },
    );
  }

  Widget _strip(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final prefix = widget.keyPrefix;
    final weight = _scale.weight;
    final refusal = _scale.refusal;
    final silent = _scale.state == ScaleState.silent;
    final takeable = _takeable;
    // the strip's colour is its state
    final SemanticTone? tone = silent || refusal != null
        ? tones.blocked
        : weight == null
            ? null
            : weight.held
                ? tones.ready
                : tones.warning;
    final state = silent || weight == null
        ? null
        : weight.held
            ? 'مستقر'
            : weight.stable
                ? 'يثبت…'
                : 'يتحرك';
    final said = <Widget>[
      _HoldMark(weight: silent ? null : weight, tone: tone, keyPrefix: prefix),
      const SizedBox(width: AppSpace.sm),
      if (!silent && weight != null) ...[
        Text(
          formatGrams(weight.grams, decimals: 2),
          key: Key('$prefix-scale-live'),
          textDirection: TextDirection.ltr,
          // the figure as the scale's screen shows it (the owner, 16 Dec 2026): large, clean, black once it
          // holds, grey while it moves or settles
          style: theme.textTheme.displaySmall?.copyWith(
            fontSize: widget.large ? 52 : 30,
            height: 1.15,
            fontWeight: FontWeight.w600,
            color: weight.held ? theme.colorScheme.onSurface : theme.colorScheme.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: AppSpace.xs),
        Text(
          // stable the scale says at once; held, a second the same (ScaleCapture.hold)
          'جم · $state',
          key: Key('$prefix-scale-state'),
          maxLines: 1,
          style: theme.textTheme.bodyMedium?.copyWith(color: tone?.fg, fontWeight: FontWeight.w700),
        ),
        const Spacer(),
      ] else
        Expanded(
          child: Text(
            _scale.words ?? '',
            key: Key('$prefix-scale-words'),
            style: theme.textTheme.bodySmall?.copyWith(color: silent ? tones.blocked.fg : null),
          ),
        ),
    ];
    final acts = <Widget>[
      FilledButton.icon(
        key: Key('$prefix-scale-take'),
        onPressed: takeable == null ? null : () => widget.onTake(takeable),
        icon: const Icon(Icons.download, size: 18),
        label: const Text('خذ الوزن (F2)'),
      ),
      IconButton(
        key: Key('$prefix-scale-tare'),
        tooltip: 'طرح الوعاء (F8)',
        icon: const Icon(Icons.remove_circle_outline),
        onPressed: _scale.tare,
      ),
      IconButton(
        key: Key('$prefix-scale-zero'),
        tooltip: 'تصفير (F9)',
        icon: const Icon(Icons.exposure_zero),
        onPressed: _scale.zero,
      ),
      _checkButton(context),
    ];
    return Card(
      key: Key('$prefix-scale'),
      color: tone?.container.withValues(alpha: 0.35),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.card),
        side: BorderSide(color: tone?.fg ?? theme.colorScheme.outlineVariant, width: tone == null ? 1 : 2),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
        child: LayoutBuilder(
          builder: (context, box) => Column(
            mainAxisSize: MainAxisSize.min, // its own height -- never the dialog's or the page's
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
                Container(
                  key: Key('$prefix-scale-refusal'),
                  margin: const EdgeInsets.only(top: AppSpace.xs),
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: AppSpace.xs),
                  decoration: BoxDecoration(
                    color: tones.blocked.container,
                    borderRadius: BorderRadius.circular(AppRadius.chip),
                  ),
                  child: Row(children: [
                    Icon(Icons.error_outline, size: 18, color: tones.blocked.onContainer),
                    const SizedBox(width: AppSpace.xs),
                    Expanded(
                      child: Text(
                        refusal.words,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: tones.blocked.onContainer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ]),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _checkButton(BuildContext context) => IconButton(
        key: Key('${widget.keyPrefix}-scale-check'),
        tooltip: 'الميزان: الاتصال والفحص',
        icon: const Icon(Icons.tune),
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => ScaleScreen(scale: _scale, settings: widget.settings)),
        ),
      );

  void _connect() => _scale.connect(ScalePortSettings.fromSettings(widget.settings), choose: true);

  /// Why not connected, as the service says it (failed, cut, or simply not connected).
  String get _offWords => _scale.words ?? ScaleService.idleWords;

  /// The scale's device, not connected: its words and «اتصل», one slim line.
  Widget _offLine(BuildContext context) {
    final theme = Theme.of(context);
    final connecting = _scale.state == ScaleState.connecting;
    return Padding(
      key: Key('${widget.keyPrefix}-scale-off'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Icon(Icons.link_off, size: 18, color: theme.colorScheme.outline),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _scale.state == ScaleState.failed ? _offWords : ScaleService.idleWords,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          TextButton(
            key: Key('${widget.keyPrefix}-scale-connect'),
            onPressed: connecting ? null : _connect,
            child: Text(connecting ? 'يتصل…' : 'اتصل'),
          ),
        ],
      ),
    );
  }

  /// The scale's device, not connected, where the weight is the work: a red card -- why, and «اتصل».
  Widget _offCard(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final connecting = _scale.state == ScaleState.connecting;
    final tone = connecting ? tones.warning : tones.blocked;
    return Card(
      key: Key('${widget.keyPrefix}-scale-off'),
      color: tone.container,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.card),
        side: BorderSide(color: tone.fg, width: 2),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
        child: Row(children: [
          Icon(connecting ? Icons.sync : Icons.link_off, color: tone.onContainer),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Text(
              connecting ? 'يتصل بالميزان…' : _offWords,
              key: Key('${widget.keyPrefix}-scale-off-words'),
              style: theme.textTheme.bodyMedium?.copyWith(color: tone.onContainer, fontWeight: FontWeight.w700),
            ),
          ),
          FilledButton.icon(
            key: Key('${widget.keyPrefix}-scale-connect'),
            onPressed: connecting ? null : _connect,
            icon: const Icon(Icons.link, size: 18),
            label: const Text('اتصل'),
          ),
          _checkButton(context),
        ]),
      ),
    );
  }
}

/// The figure's hold, at a glance: a ring filling over the second a stable figure must stand
/// (ScaleCapture.hold), a tick once it has, nothing while it moves.
class _HoldMark extends StatelessWidget {
  const _HoldMark({required this.weight, required this.tone, required this.keyPrefix});

  final ScaleWeight? weight;
  final SemanticTone? tone;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final w = weight;
    final ink = tone?.fg ?? Theme.of(context).colorScheme.outline;
    if (w == null) return Icon(Icons.scale, size: 22, color: ink, key: Key('$keyPrefix-scale-mark'));
    if (w.held) return Icon(Icons.check_circle, size: 22, color: ink, key: Key('$keyPrefix-scale-held'));
    final part = w.stable ? (w.heldFor.inMilliseconds / ScaleCapture.hold.inMilliseconds).clamp(0.0, 1.0) : 0.0;
    return SizedBox.square(
      key: Key('$keyPrefix-scale-holding'),
      dimension: 20,
      child: CircularProgressIndicator(value: part, strokeWidth: 3, color: ink, backgroundColor: ink.withValues(alpha: 0.2)),
    );
  }
}
