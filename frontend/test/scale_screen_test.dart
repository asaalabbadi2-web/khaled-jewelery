// «الميزان» (ADR-106): where the scale is connected and checked before it is
// trusted -- its port picked once on this computer, what it is, what it
// weighs now (stable or moving), its tare and zero, and the lines it sends as
// they come, against the port's settings the system holds. A browser that
// cannot reach a port says where it can.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/scale_screen.dart';
import 'package:frontend/services/scale/mt_sics.dart';
import 'package:frontend/services/scale/scale_link.dart';
import 'package:frontend/services/scale/scale_service.dart';
import 'package:frontend/theme/app_theme.dart';

import 'support/fake_scale_link.dart';

Future<void> _open(WidgetTester tester, ScaleService scale, {Map<String, dynamic>? settings}) async {
  tester.view.physicalSize = const Size(1000, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: LightTheme.theme,
    home: ScaleScreen(scale: scale, settings: settings ?? const {'scale_baud_rate': 9600, 'scale_frame': '8N1'}),
  ));
  await tester.pump();
}

String _text(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key(key))).data!;

void main() {
  testWidgets('not connected: said, the port picked from here, then what the scale is', (tester) async {
    final link = FakeScaleLink(granted: false);
    final scale = ScaleService(link: link);
    await _open(tester, scale);
    expect(_text(tester, 'scale-state'), 'الميزان غير متصل');
    expect(find.textContaining('9600 · 8N1'), findsOneWidget, reason: 'the settings it opens with');
    await tester.tap(find.byKey(const Key('scale-choose')));
    await tester.pump();
    await tester.pump();
    expect(link.opened.single.$2, isTrue);
    expect(_text(tester, 'scale-state'), 'JE3002GE        3200.0 g');
    scale.dispose();
  });

  testWidgets('what it weighs now, stable or moving, in grams', (tester) async {
    final link = FakeScaleLink();
    final scale = ScaleService(link: link);
    await scale.autoConnect(const ScalePortSettings());
    await _open(tester, scale);
    link.weighs(12.30, stable: false);
    await tester.pump();
    await tester.pump(); // the line arrives in a microtask: drawn on the next frame
    expect(_text(tester, 'scale-live'), '12.30');
    expect(_text(tester, 'scale-stable'), 'يتحرك');
    link.weighs(12.34);
    await tester.pump();
    await tester.pump(); // the line arrives in a microtask: drawn on the next frame
    expect((_text(tester, 'scale-live'), _text(tester, 'scale-stable')), ('12.34', 'مستقر'));
    link.say('S +\r\n');
    await tester.pump();
    await tester.pump(); // the line arrives in a microtask: drawn on the next frame
    expect(_text(tester, 'scale-refusal'), 'حمل زائد على الميزان');
    expect(find.byKey(const Key('scale-recent')), findsOneWidget);
    expect(find.textContaining('S +'), findsWidgets, reason: 'the lines as they came');
    scale.dispose();
  });

  testWidgets('its tare and its zero from the screen', (tester) async {
    final link = FakeScaleLink()
      ..replies[MtSics.tare] = 'T S       1.20 g\r\n'
      ..replies[MtSics.zero] = 'Z A\r\n';
    final scale = ScaleService(link: link);
    await scale.autoConnect(const ScalePortSettings());
    await _open(tester, scale);
    link.written.clear();
    await tester.tap(find.byKey(const Key('scale-tare')));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const Key('scale-zero')));
    await tester.pump();
    await tester.pump();
    expect(link.written, [MtSics.tare, MtSics.streamWeights, MtSics.zero, MtSics.streamWeights]);
    scale.dispose();
  });

  testWidgets('a browser that cannot reach a port says where it can, and offers nothing to press', (tester) async {
    final scale = ScaleService(link: FakeScaleLink(supported: false));
    await _open(tester, scale);
    expect(_text(tester, 'scale-state'), contains('localhost'));
    expect(find.byKey(const Key('scale-choose')), findsNothing);
    scale.dispose();
  });
}

