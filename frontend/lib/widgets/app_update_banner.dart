import 'package:flutter/material.dart';

import '../services/app_update.dart';
import '../theme/app_theme.dart';
import '../utils/bidi.dart';

/// «تحديث متاح» (ADR-112 م4ب): when the release on the shop's server is not what this reader carries, a strip above
/// every screen offers it -- «حدّث» downloads it, checks it, and opens Android's installer -- and says why the last
/// try did not go through. Nothing is said otherwise.
class AppUpdateBanner extends StatelessWidget {
  const AppUpdateBanner({super.key, required this.child, this.update});
  final Widget child;
  final AppUpdate? update;

  @override
  Widget build(BuildContext context) {
    final u = update ?? AppUpdate.instance;
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) {
        final release = u.available;
        if (!u.applies || release == null) return child;
        final tone = AppSemanticColors.of(context).info;
        final label = '${release['label'] ?? ''}';
        return Column(
          children: [
            Material(
              color: tone.container,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.xs),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Row(
                      textDirection: TextDirection.rtl,
                      children: [
                        Icon(Icons.system_update, color: tone.onContainer, size: 18),
                        const SizedBox(width: AppSpace.sm),
                        Expanded(
                          child: Text(
                            'تحديث متاح لتطبيق القارئ${label.isEmpty ? '' : ' ${isolateLatin(label)}'}',
                            key: const Key('app-update-banner'),
                            textDirection: TextDirection.rtl,
                            style: Theme.of(context).textTheme.titleSmall?.copyWith(color: tone.onContainer),
                          ),
                        ),
                        TextButton(
                          key: const Key('app-update-install'),
                          style: TextButton.styleFrom(foregroundColor: tone.onContainer),
                          onPressed: u.busy ? null : u.install,
                          child: Text(u.busy ? 'يُنزَّل…' : 'حدّث'),
                        ),
                      ],
                    ),
                    if (u.error != null)
                      Text(u.error!,
                          textDirection: TextDirection.rtl,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: tone.onContainer)),
                  ]),
                ),
              ),
            ),
            Expanded(child: child),
          ],
        );
      },
    );
  }
}
