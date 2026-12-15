import 'package:flutter/material.dart';

import '../services/reader_broadcast.dart';

/// «ابدأ القراءة» on the count by scan (ADR-111 ب5; the owner, 15 Dec 2026: «زر جرد في الجرد بالمسح للقراءة
/// دون ضغط الزر كما هو الحال في تطبيق القارئ»): the reader reads with its button not held -- a long reading
/// for the last pieces of a showcase, the hand free to move the reader -- until it is stopped here, the reader's
/// button is pressed, every piece is found, the screen is left, or [ReaderBroadcast.latchMost] has passed.
///
/// Shown only where the app opens the reader itself (the maker's library) and the count is the screen shown:
/// the browser and a reader typing into the field have their button alone.
class ScanReadButton extends StatelessWidget {
  const ScanReadButton({super.key, required this.reader});

  final ReaderBroadcast reader;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: reader,
        builder: (context, _) {
          final reading = reader.latched;
          if (!reading && !reader.canLatch) return const SizedBox.shrink();
          final theme = Theme.of(context);
          final minutes = ReaderBroadcast.latchMost.inSeconds ~/ 60;
          final most = minutes == 1 ? 'دقيقة' : '$minutes دقائق';
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (reading)
                FilledButton.icon(
                  key: const Key('scan-read-stop'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  onPressed: reader.stopReading,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('أوقف القراءة'),
                )
              else
                OutlinedButton.icon(
                  key: const Key('scan-read-start'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  onPressed: reader.startReading,
                  icon: const Icon(Icons.play_circle_outline),
                  label: const Text('ابدأ القراءة'),
                ),
              const SizedBox(height: 4),
              Text(
                reading
                    ? 'جارٍ القراءة — تتوقف وحدها بعد $most، أو حين تُوجد كل القطع، أو بضغط زرّ القارئ'
                    : 'يقرأ دون إمساك زرّ القارئ، ويتوقف وحده بعد $most',
                key: const Key('scan-read-hint'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ]),
          );
        },
      );
}
