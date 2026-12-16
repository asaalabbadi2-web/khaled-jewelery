// One scale for the whole app (ADR-106): the station and a scrap line read
// the same connection. It opens the port the user picked once on this
// computer, stops a repeated sending left from before, asks the model, then
// asks the weights on and on (SIR). A tare or a zero stops that sending, so it
// is asked again after. What it cannot do is said in words: a browser that
// cannot reach a port, a port held elsewhere, a scale that sends nothing, a
// cable pulled.

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/scale/mt_sics.dart';
import 'package:frontend/services/scale/scale_link.dart';
import 'package:frontend/services/scale/scale_service.dart';

import 'support/fake_scale_link.dart';

void main() {
  const settings = ScalePortSettings();

  testWidgets('no port in this browser: said, and nothing tried', (tester) async {
    final link = FakeScaleLink(supported: false);
    final scale = ScaleService(link: link);
    await scale.autoConnect(settings);
    expect(scale.state, ScaleState.unsupported);
    expect(scale.words, contains('localhost'));
    expect(link.opened, isEmpty);
  });

  testWidgets('connected: the old sending stopped, the model asked, then the weights on and on', (tester) async {
    final link = FakeScaleLink(granted: false);
    final scale = ScaleService(link: link);
    await scale.connect(settings, choose: true);
    await tester.pump();
    expect(link.opened.single.$2, isTrue, reason: 'picked by the user once');
    expect(link.written, [MtSics.stop, MtSics.model, MtSics.streamWeights]);
    expect(scale.state, ScaleState.connected);
    expect(scale.model, 'JE3002GE        3200.0 g');
    scale.dispose();
  });

  testWidgets('a port picked before opens by itself; none picked yet, nothing said', (tester) async {
    final none = ScaleService(link: FakeScaleLink(granted: false));
    await none.autoConnect(settings);
    expect(none.state, ScaleState.idle);
    expect(none.words, 'الميزان غير متصل');
    final link = FakeScaleLink();
    final scale = ScaleService(link: link);
    await scale.autoConnect(settings);
    await tester.pump();
    expect(link.opened.single.$2, isFalse);
    expect(scale.state, ScaleState.connected);
    scale.dispose();
  });

  testWidgets('weights and refusals reach every screen listening, the latest kept', (tester) async {
    final link = FakeScaleLink();
    final scale = ScaleService(link: link);
    final heard = <ScaleAnswer>[];
    scale.answers.listen(heard.add);   // ended by dispose, which closes the stream
    await scale.autoConnect(settings);
    link.weighs(12.30, stable: false);
    link.say('S S     12.34 g\r\nS +\r\n');
    await tester.pump();
    expect(heard.whereType<ScaleWeight>().map((w) => (w.grams, w.stable)), [(12.30, false), (12.34, true)]);
    expect(scale.weight?.grams, 12.34);
    expect(scale.refusal?.kind, ScaleRefusalKind.overload);
    link.weighs(0);
    await tester.pump();
    expect(scale.refusal, isNull, reason: 'a weight again: the refusal is past');
    scale.dispose();
  });

  // the owner, 11 Dec 2026: «الميزان يستقر ويتحرك بابسط حركه» -- how long the same stable figure has stood
  testWidgets('a stable figure\'s hold: counted while it stays, again from naught when it moves or changes',
      (tester) async {
    final link = FakeScaleLink();
    final scale = ScaleService(link: link);
    await scale.autoConnect(settings);
    Future<Duration> says(double g, {bool stable = true, Duration after = Duration.zero}) async {
      await tester.pump(after);
      link.weighs(g, stable: stable);
      await tester.pump();
      return scale.weight!.heldFor;
    }

    expect(await says(0.56), Duration.zero);
    expect(await says(0.56, after: const Duration(milliseconds: 600)), const Duration(milliseconds: 600));
    expect(scale.weight!.held, isFalse);
    expect(await says(0.56, after: const Duration(milliseconds: 400)), const Duration(seconds: 1));
    expect(scale.weight!.held, isTrue);
    expect(await says(0.57, after: const Duration(milliseconds: 200)), Duration.zero, reason: 'another figure');
    expect(await says(0.57, stable: false, after: const Duration(milliseconds: 900)), Duration.zero);
    expect(await says(0.57, after: const Duration(milliseconds: 100)), Duration.zero, reason: 'moved: again from naught');
    scale.dispose();
  });

  testWidgets('a tare and a zero stop the sending: the weights asked again after the answer', (tester) async {
    final link = FakeScaleLink()
      ..replies[MtSics.tare] = 'T S       1.20 g\r\n'
      ..replies[MtSics.zero] = 'Z A\r\n';
    final scale = ScaleService(link: link);
    await scale.autoConnect(settings);
    await tester.pump();
    link.written.clear();
    await scale.tare();
    await tester.pump();
    expect(link.written, [MtSics.tare, MtSics.streamWeights]);
    link.written.clear();
    await scale.zero();
    await tester.pump();
    expect(link.written, [MtSics.zero, MtSics.streamWeights]);
    scale.dispose();
  });

  testWidgets('a scale that sends nothing is said so; a line again, connected again', (tester) async {
    final link = FakeScaleLink();
    final scale = ScaleService(link: link, silence: const Duration(seconds: 3));
    await scale.autoConnect(settings);
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(scale.state, ScaleState.silent);
    expect(scale.words, contains('لا يصل شيء من الميزان'));
    link.weighs(0);
    await tester.pump();
    expect(scale.state, ScaleState.connected);
    scale.dispose();
  });

  testWidgets('the port held elsewhere, or the cable pulled: said in words', (tester) async {
    final link = FakeScaleLink()..failNext = ScaleOpenFailure.busy;
    final scale = ScaleService(link: link);
    await scale.connect(settings, choose: true);
    expect(scale.state, ScaleState.failed);
    expect(scale.words, contains('مفتوح في برنامج أو نافذة أخرى'));
    link.failNext = ScaleOpenFailure.cancelled;
    await scale.connect(settings, choose: true);
    expect(scale.state, ScaleState.idle, reason: 'the user closed the picker: nothing failed');
    await scale.connect(settings, choose: true);
    await tester.pump();
    await link.unplug();
    await tester.pump();
    expect(scale.state, ScaleState.idle);
    expect(scale.words, 'انقطع الميزان: أعد الاتصال');
    scale.dispose();
  });

  // the owner, 16 Dec 2026: «عند فقدان الاتصال بالميزان لا يعود الاتصال بسهوله ويعطي ملاحظة ان الميزان متصل
  // بشاشه اخرى رغم انه لا يوجد شاشه اخرى» -- the port was ours, left open when the reading was lost
  testWidgets('the reading lost, the port left open: closed at once, and connecting again connects', (tester) async {
    final link = FakeScaleLink();
    final scale = ScaleService(link: link);
    await scale.connect(settings, choose: true);
    await tester.pump();
    expect(scale.state, ScaleState.connected);
    await link.readFails();
    await tester.pump();
    expect(scale.state, ScaleState.idle);
    expect(link.isOpen, isFalse, reason: 'the port closed when its reading was lost -- never left held by us');
    await scale.connect(settings, choose: false);
    await tester.pump();
    expect(scale.state, ScaleState.connected, reason: 'not «مفتوح في نافذة أخرى»: no other window held it');
    scale.dispose();
  });

  testWidgets('the cable put back: connected again by itself, with the settings it had', (tester) async {
    final link = FakeScaleLink();
    final scale = ScaleService(link: link);
    const theirs = ScalePortSettings(baudRate: 4800);
    await scale.connect(theirs, choose: true);
    await tester.pump();
    await link.unplug();
    await tester.pump();
    expect(scale.state, ScaleState.idle);
    link.plugIn();
    await tester.pump();
    await tester.pump();
    expect(scale.state, ScaleState.connected);
    expect(link.opened.last.$1.baudRate, 4800);
    expect(link.opened.last.$2, isFalse, reason: 'the port picked before: no picker asked');
    scale.dispose();
  });

  testWidgets('a scale already connected is not opened again when a port is plugged', (tester) async {
    final link = FakeScaleLink();
    final scale = ScaleService(link: link);
    await scale.connect(settings, choose: true);
    await tester.pump();
    link.plugIn();
    await tester.pump();
    expect(link.opened, hasLength(1));
    expect(scale.state, ScaleState.connected);
    scale.dispose();
  });

  // a weight from a scale that went silent is no weight: «4.12 مستقر» shown on and taken for the next piece
  testWidgets('the scale silent: its last weight dropped -- nothing stands to be taken', (tester) async {
    final link = FakeScaleLink();
    final scale = ScaleService(link: link, silence: const Duration(seconds: 3));
    await scale.connect(settings, choose: true);
    await tester.pump();
    link.weighs(4.12);
    await tester.pump(const Duration(milliseconds: 1200));
    link.weighs(4.12);
    await tester.pump();
    expect(scale.weight?.held, isTrue, reason: 'stood a second: takeable');
    await tester.pump(const Duration(seconds: 4));
    expect(scale.state, ScaleState.silent);
    expect(scale.weight, isNull, reason: 'the last figure is not what the pan holds now');
    link.weighs(5.5);
    await tester.pump();
    expect(scale.weight?.grams, 5.5, reason: 'a line again: its weight read');
    scale.dispose();
  });
}
