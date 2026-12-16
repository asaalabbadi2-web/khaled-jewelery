// The scale's strip by the keyboard, and at a glance (the owner, 16 Dec 2026: «الا يفضل ان يكون هناك
// اختصارات كيبورد في بطاقة الميزان مثل زر لاخذ الوزن بدل تحريك الموشر والضغط؟»):
//   - F2 takes the weight -- a held one only, as «خذ الوزن»; F8 tares, F9 zeros;
//   - two strips shown (a dialog's over a screen's): the one on top answers, once;
//   - a silent scale: no figure, nothing to take, said in red;
//   - the strip's state at a glance: a tick once held, a ring while it settles;
//   - the coding station: a scale not connected is a red card, why and «اتصل».

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/scale/mt_sics.dart';
import 'package:frontend/services/scale/scale_link.dart';
import 'package:frontend/services/scale/scale_service.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:frontend/widgets/scale_strip.dart';

import 'support/fake_scale_link.dart';

Widget _app(Widget child) => MaterialApp(
      theme: LightTheme.theme,
      home: Scaffold(body: Directionality(textDirection: TextDirection.rtl, child: child)),
    );

Future<(FakeScaleLink, ScaleService)> _connected(WidgetTester tester) async {
  final link = FakeScaleLink();
  final scale = ScaleService(link: link, silence: const Duration(seconds: 3));
  await scale.connect(const ScalePortSettings(), choose: true);
  await tester.pump();
  return (link, scale);
}

/// The figure stood a second: held.
Future<void> _hold(WidgetTester tester, FakeScaleLink link, double grams) async {
  link.weighs(grams);
  await tester.pump(const Duration(milliseconds: 1100));
  link.weighs(grams);
  await tester.pump();
  await tester.pump(); // the line heard, then drawn
}

void main() {
  testWidgets('F2 takes a held weight -- not a moving one; F8 tares, F9 zeros', (tester) async {
    final (link, scale) = await _connected(tester);
    final taken = <double>[];
    await tester.pumpWidget(_app(ScaleStrip(scale: scale, settings: const {}, keyPrefix: 'x', onTake: taken.add)));
    link.weighs(3.1, stable: false);
    await tester.pump();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    expect(taken, isEmpty, reason: 'a moving figure is not taken');
    expect(find.byKey(const Key('x-scale-holding')), findsOneWidget);
    await _hold(tester, link, 4.12);
    expect(find.byKey(const Key('x-scale-held')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    expect(taken, [4.12]);
    await tester.sendKeyEvent(LogicalKeyboardKey.f8);
    await tester.pump(const Duration(seconds: 6));
    expect(link.written, contains(MtSics.tare));
    await tester.sendKeyEvent(LogicalKeyboardKey.f9);
    await tester.pump(const Duration(seconds: 6));
    expect(link.written, contains(MtSics.zero));
    scale.dispose();
  });

  testWidgets('a strip over another (a dialog\'s): the one on top answers, once', (tester) async {
    final (link, scale) = await _connected(tester);
    final under = <double>[], over = <double>[];
    await tester.pumpWidget(_app(Builder(
      builder: (context) => Column(children: [
        ScaleStrip(scale: scale, settings: const {}, keyPrefix: 'under', onTake: under.add),
        TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => Dialog(
              child: ScaleStrip(scale: scale, settings: const {}, keyPrefix: 'over', onTake: over.add),
            ),
          ),
          child: const Text('افتح'),
        ),
      ]),
    )));
    await tester.tap(find.text('افتح'));
    await tester.pumpAndSettle();
    await _hold(tester, link, 2.5);
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    expect(over, [2.5]);
    expect(under, isEmpty, reason: 'the screen under the dialog does not take it too');
    Navigator.of(tester.element(find.byKey(const Key('over-scale')))).pop();
    await tester.pumpAndSettle();
    await _hold(tester, link, 2.5);
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    expect(under, [2.5], reason: 'the dialog closed: the screen\'s strip answers again');
    scale.dispose();
  });

  testWidgets('a silent scale: no figure, nothing to take, said in red', (tester) async {
    final (link, scale) = await _connected(tester);
    final taken = <double>[];
    await tester.pumpWidget(_app(ScaleStrip(scale: scale, settings: const {}, keyPrefix: 'x', onTake: taken.add)));
    await _hold(tester, link, 4.12);
    await tester.pump(const Duration(seconds: 4));
    expect(scale.state, ScaleState.silent);
    expect(find.byKey(const Key('x-scale-live')), findsNothing, reason: 'the last figure is not shown on');
    expect(tester.widget<ButtonStyleButton>(find.byKey(const Key('x-scale-take'))).onPressed, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    expect(taken, isEmpty);
    expect(find.textContaining('لا يصل شيء من الميزان'), findsOneWidget);
    scale.dispose();
  });

  testWidgets('the station: a scale cut is a red card -- why, and «اتصل»; elsewhere one slim line', (tester) async {
    final (link, scale) = await _connected(tester);
    await tester.pumpWidget(_app(Column(children: [
      ScaleStrip(scale: scale, settings: const {}, keyPrefix: 'station', onTake: (_) {}, prominentOff: true),
      ScaleStrip(scale: scale, settings: const {}, keyPrefix: 'row', onTake: (_) {}),
    ])));
    await link.unplug();
    await tester.pump();
    expect(find.byKey(const Key('station-scale-off-words')), findsOneWidget);
    expect(find.textContaining('انقطع الميزان'), findsOneWidget, reason: 'the card says why');
    expect(find.byKey(const Key('station-scale-connect')), findsOneWidget);
    expect(find.byKey(const Key('row-scale-off')), findsOneWidget);
    expect(find.byKey(const Key('row-scale-off-words')), findsNothing, reason: 'a row keeps its slim line');
    scale.dispose();
  });

  // the figure as the scale's screen shows it (the owner, 16 Dec 2026: «استخدم فقط شكل الارقام وحجمها»): large
  // where the weight is the work, smaller in a row; its ink says it -- full once held, grey until then
  testWidgets('the figure: large in the station, smaller in a row; full ink once held, grey until', (tester) async {
    final (link, scale) = await _connected(tester);
    await tester.pumpWidget(_app(Column(children: [
      ScaleStrip(scale: scale, settings: const {}, keyPrefix: 'station', onTake: (_) {}, large: true),
      ScaleStrip(scale: scale, settings: const {}, keyPrefix: 'row', onTake: (_) {}),
    ])));
    final theme = Theme.of(tester.element(find.byType(Scaffold)));
    TextStyle style(String k) => tester.widget<Text>(find.byKey(Key('$k-scale-live'))).style!;
    link.weighs(3.87, stable: false);
    await tester.pump();
    await tester.pump();
    expect(style('station').color, theme.colorScheme.onSurfaceVariant, reason: 'moving: grey');
    await _hold(tester, link, 4.12);
    expect(style('station').color, theme.colorScheme.onSurface, reason: 'held: full ink');
    expect(style('station').fontSize, greaterThan(style('row').fontSize!), reason: 'the station\'s figure the larger');
    expect(style('row').fontSize, greaterThan(theme.textTheme.titleLarge!.fontSize!), reason: 'a row\'s larger than before');
    scale.dispose();
  });
}
