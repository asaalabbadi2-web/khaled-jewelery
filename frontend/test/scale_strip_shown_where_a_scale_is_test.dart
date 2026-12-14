// The scale's strip where a scale is (the owner, 14 Dec 2026: «في حالة عدم اتصال الميزان تختفي بطاقته
// وتظهر باتصاله» -- then «اعتمدها في كل الشاشات»). One rule, in the strip every screen uses:
//   - a device that never had a scale (a phone, the other computers): no strip -- nothing to say;
//   - the scale's device, connected: the strip whole -- the weight, its words, «خذ الوزن»;
//   - the scale's device, not connected: one slim line «الميزان غير متصل · اتصل» -- a cable out, a port
//     closed, never silent, and the way back one press away.
// A device is the scale's once a scale was connected on it: kept on the device.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/scale/scale_link.dart';
import 'package:frontend/services/scale/scale_service.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:frontend/widgets/scale_strip.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_scale_link.dart';

Future<void> _strip(WidgetTester tester, ScaleService scale) async {
  await tester.pumpWidget(MaterialApp(
    theme: LightTheme.theme,
    home: Scaffold(
      body: Directionality(
        textDirection: TextDirection.rtl,
        child: ScaleStrip(scale: scale, settings: const {}, keyPrefix: 'x', onTake: (_) {}),
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  testWidgets('a device that never had a scale: no strip', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final scale = ScaleService(link: FakeScaleLink(granted: false));
    await tester.runAsync(() => scale.ready);
    await _strip(tester, scale);
    expect(find.byKey(const Key('x-scale')), findsNothing);
    expect(find.byKey(const Key('x-scale-off')), findsNothing);
    scale.dispose();
  });

  testWidgets('a browser that cannot reach a scale: no strip', (tester) async {
    SharedPreferences.setMockInitialValues({ScaleService.knownKey: true});
    final scale = ScaleService(link: FakeScaleLink(supported: false));
    await tester.runAsync(() => scale.ready);
    await _strip(tester, scale);
    expect(find.byKey(const Key('x-scale')), findsNothing);
    expect(find.byKey(const Key('x-scale-off')), findsNothing);
    scale.dispose();
  });

  testWidgets('the scale\'s device, connected: the strip whole; once connected, the device is the scale\'s',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final link = FakeScaleLink();
    final scale = ScaleService(link: link);
    await tester.runAsync(() => scale.ready);
    await tester.runAsync(() => scale.connect(const ScalePortSettings(), choose: true));
    await _strip(tester, scale);
    // the scale's words in the zone it was connected in
    await tester.runAsync(() async {
      link.weighs(3.25);
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump();
    expect(find.byKey(const Key('x-scale')), findsOneWidget);
    expect(find.byKey(const Key('x-scale-live')), findsOneWidget);
    final prefs = await tester.runAsync(SharedPreferences.getInstance);
    expect(prefs!.getBool(ScaleService.knownKey), isTrue, reason: 'kept on the device');
    scale.dispose();
  });

  testWidgets('the scale\'s device, not connected: one slim line, «اتصل» in it', (tester) async {
    SharedPreferences.setMockInitialValues({ScaleService.knownKey: true});
    final link = FakeScaleLink(granted: false);
    final scale = ScaleService(link: link);
    await tester.runAsync(() => scale.ready);
    await _strip(tester, scale);
    expect(find.byKey(const Key('x-scale')), findsNothing, reason: 'not the strip whole');
    final line = find.byKey(const Key('x-scale-off'));
    expect(line, findsOneWidget);
    expect(find.descendant(of: line, matching: find.text('الميزان غير متصل')), findsOneWidget);
    await tester.tap(find.byKey(const Key('x-scale-connect')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
    expect(link.opened.last.$2, isTrue, reason: 'the port chosen after the press');
    expect(find.byKey(const Key('x-scale')), findsOneWidget, reason: 'connected: the strip whole');
    scale.dispose();
  });
}
