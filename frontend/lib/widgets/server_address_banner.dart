import 'package:flutter/material.dart';

import '../services/server_address.dart';
import '../theme/app_theme.dart';

/// The reader app on production (م4أ): when the daily address did not answer, a strip above every screen says the
/// app is on the fallback -- the internal address, the internet cut (ADR-098) -- or that neither answers, with a
/// check again; the daily address answering, nothing is said. As ArchiveBanner does for a closed year.
class ServerAddressBanner extends StatelessWidget {
  const ServerAddressBanner({super.key, required this.child, this.address});
  final Widget child;
  final ServerAddress? address;

  @override
  Widget build(BuildContext context) {
    final a = address ?? ServerAddress.instance;
    return ListenableBuilder(
      listenable: a,
      builder: (context, _) {
        if (!a.applies || a.primary.isEmpty || (a.reachable && !a.onFallback)) return child;
        final tones = AppSemanticColors.of(context);
        final tone = a.reachable ? tones.warning : tones.blocked;
        return Column(
          children: [
            Material(
              color: tone.container,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.xs),
                  child: Row(
                    textDirection: TextDirection.rtl,
                    children: [
                      Icon(a.reachable ? Icons.wifi_off : Icons.cloud_off, color: tone.onContainer, size: 18),
                      const SizedBox(width: AppSpace.sm),
                      Expanded(
                        child: Text(
                          a.reachable ? 'يعمل على عنوان الطوارئ — الإنترنت منقطع' : 'لا يجيب الخادم',
                          key: const Key('server-banner'),
                          textDirection: TextDirection.rtl,
                          style: Theme.of(context).textTheme.titleSmall?.copyWith(color: tone.onContainer),
                        ),
                      ),
                      TextButton(
                        key: const Key('server-banner-check'),
                        style: TextButton.styleFrom(foregroundColor: tone.onContainer),
                        onPressed: a.check,
                        child: const Text('أعد الفحص'),
                      ),
                    ],
                  ),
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
