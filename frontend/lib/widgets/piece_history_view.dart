import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_tokens.dart';
import '../utils/bidi.dart';
import '../utils/display_date.dart';
import 'app_state_views.dart';

/// «سجل الحركة» (ADR-115 م2; the owner, 15 Dec 2026: «سجل حركة القطعة»): everything the piece went through, the
/// earliest first, each event as the server said it -- its birth, its moves with their documents, its label, its
/// edits, its counts. The screen adds no event and judges none: an icon a kind, a tone a count's verdict.
class PieceHistoryView extends StatefulWidget {
  const PieceHistoryView({super.key, required this.api, required this.pieceId, required this.code});

  final ApiService api;
  final int pieceId;
  final String code;

  @override
  State<PieceHistoryView> createState() => _PieceHistoryViewState();
}

/// Each kind the server says (services/piece_history), its icon.
const pieceHistoryIcons = <String, IconData>{
  'born': Icons.add_circle_outline,
  'moved': Icons.swap_horiz,
  'in': Icons.login,
  'out': Icons.logout,
  'sold': Icons.sell_outlined,
  'sale_returned': Icons.undo,
  'back': Icons.undo,
  'returned_to_supplier': Icons.local_shipping_outlined,
  'split': Icons.call_split,
  'label_printed': Icons.print_outlined,
  'tag_adopted': Icons.nfc,
  'tag_stopped': Icons.block,
  'edited': Icons.edit_outlined,
  'uncoded': Icons.remove_circle_outline,
  'bought_as_scrap': Icons.recycling,
  'counted': Icons.fact_check_outlined,
  'seen': Icons.visibility_outlined,
};

class _PieceHistoryViewState extends State<PieceHistoryView> {
  List<Map<String, dynamic>>? _events;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final body = await widget.api.getPieceHistory(widget.pieceId);
      if (mounted) setState(() => _events = ((body['events'] as List?) ?? const []).cast<Map<String, dynamic>>());
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  SemanticTone? _tone(BuildContext context, Map<String, dynamic> e) {
    final tones = AppSemanticColors.of(context);
    if (e['kind'] != 'counted') return null;
    return switch (e['verdict']) {
      'found' => tones.ready,
      'missing' => tones.blocked,
      'unread' || 'untagged' => tones.warning,
      _ => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_error != null) return AppErrorView(title: 'تعذّر تحميل سجل الحركة', error: _error, onRetry: _load);
    final events = _events;
    if (events == null) return const AppLoadingView(summaryBlocks: 0, rows: 5);
    return ListView.builder(
      key: const Key('piece-history'),
      shrinkWrap: true,
      itemCount: events.length,
      itemBuilder: (context, i) {
        final e = events[i];
        final tone = _tone(context, e);
        final by = '${e['by'] ?? ''}'.trim();
        final number = '${(e['document'] as Map?)?['number'] ?? ''}'.trim();
        return ListTile(
          key: Key('piece-history-$i'),
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
          leading: Icon(pieceHistoryIcons[e['kind']] ?? Icons.circle_outlined,
              color: tone?.fg ?? theme.colorScheme.onSurfaceVariant),
          title: Text(isolateLatin('${e['words'] ?? ''}'),
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: tone?.fg)),
          subtitle: Text(
            isolateLatin([
              displayDateTime(e['at']),
              if (by.isNotEmpty) by,
              if (number.isNotEmpty && !('${e['words']}'.contains(number))) number,
            ].join(' · ')),
            style: theme.textTheme.bodySmall,
          ),
        );
      },
    );
  }
}

/// «سجل الحركة» opened over the screen: a sheet on a phone, a dialog on a computer.
Future<void> showPieceHistory(BuildContext context,
    {required ApiService api, required int pieceId, required String code, required bool wide}) {
  final theme = Theme.of(context);
  Widget body(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.lg, AppSpace.sm),
            child: Text(isolateLatin('سجل حركة $code'),
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
          ),
          Flexible(child: PieceHistoryView(api: api, pieceId: pieceId, code: code)),
        ],
      );
  if (wide) {
    return showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560, maxHeight: 640), child: body(context)),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
      child: body(context),
    ),
  );
}
