import 'package:flutter/material.dart';

import '../theme/app_semantic_colors.dart';
import '../theme/app_tokens.dart';
import '../utils/bidi.dart';

/// One figure of a summary: its label, its number (left to right inside
/// Arabic), and what the number is. The pieces' summary and the reports
/// centre's analysis strip draw their figures with it, so they look alike.
class SummaryFigure extends StatelessWidget {
  const SummaryFigure({
    super.key,
    required this.label,
    required this.value,
    required this.note,
    this.tone,
    this.onTap,
  });

  final String label;
  final String value;
  final String note;
  final SemanticTone? tone;

  /// A figure that opens its detail: the colour of a link and an arrow.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final fg = tone?.onContainer;
    final link = Theme.of(context).colorScheme.primary;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 200, maxWidth: 280),
      child: Card(
        color: tone?.container,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        style: text.bodySmall?.copyWith(color: fg),
                      ),
                    ),
                    if (onTap != null)
                      Icon(Icons.expand_more, size: 18, color: link),
                  ],
                ),
                Text(
                  ltrIsolate(value),
                  style: text.headlineSmall?.copyWith(
                    color: fg,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  note,
                  style: text.bodySmall?.copyWith(
                    color: onTap == null ? fg : link,
                    decoration: onTap == null ? null : TextDecoration.underline,
                    decorationStyle: TextDecorationStyle.dotted,
                    decorationColor: link,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
