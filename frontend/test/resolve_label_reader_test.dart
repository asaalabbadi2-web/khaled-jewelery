// «حسم المحاولة» on the reader app (ADR-097 law 10, ADR-111; the owner, 7 Dec 2026: «القارئ لا يقرأ الشرايح في
// حسم المحاولة»): the dialog was a field the reader typed into, and on the reader app the reader types nothing --
// its reads reach the screen shown, and the dialog heard none, so the button read nothing. It hears the reader
// now: the nearest tag of a press fills the field, adopted as the server matches it; a chip that is not ours --
// never written -- is said, not silent; on a computer it is the field it was.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/widgets/piece_label_actions.dart';

import 'support/reader_sdk.dart';

const _ours = '4B4A00010000000000000121';
const _blank = 'E28011700000020A1B2C3D4E';

void main() {
  Future<List<Map<String, dynamic>?>> open(WidgetTester tester, ReaderSdk? reader) async {
    final answers = <Map<String, dynamic>?>[];
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => ElevatedButton(
          onPressed: () async => answers.add(await showDialog<Map<String, dynamic>>(
            context: context,
            builder: (_) => const ResolveLabelDialog(code: 'KJ-000121'),   // the app's reader: ReaderBroadcast.instance
          )),
          child: const Text('حسم'),
        ),
      ),
    ));
    await tester.tap(find.text('حسم'));
    await tester.pumpAndSettle();
    return answers;
  }

  String field(WidgetTester tester) =>
      tester.widget<TextField>(find.byKey(const Key('resolve-read'))).controller!.text;

  testWidgets('the reader app: the nearest tag of a press fills the field, and is adopted', (tester) async {
    final reader = ReaderSdk();
    await reader.install(tester);
    final answers = await open(tester, reader);
    expect(find.textContaining('اضغط زرّه'), findsOneWidget, reason: 'said how, on the reader');
    expect(find.textContaining('تطبيق الملاحظات'), findsNothing);
    await reader.press(tester, [(_ours, -30), ('4B4A00010000000000000999', -70)]);
    expect(field(tester), _ours, reason: 'the nearest of ours');
    await tester.tap(find.byKey(const Key('resolve-adopt')));
    await tester.pumpAndSettle();
    expect(answers.single, {'read_value': _ours});
  });

  testWidgets('a chip not ours -- never written -- is said, and the field left as it was', (tester) async {
    final reader = ReaderSdk();
    await reader.install(tester);
    await open(tester, reader);
    expect(find.byKey(const Key('resolve-blank')), findsNothing);
    await reader.press(tester, [(_blank, -20)]);
    expect(find.byKey(const Key('resolve-blank')), findsOneWidget);
    expect(field(tester), isEmpty);
    await reader.press(tester, [(_ours, -30)]);
    expect(field(tester), _ours);
    expect(find.byKey(const Key('resolve-blank')), findsNothing, reason: 'ours read since: nothing to say');
  });

  testWidgets('closed, it hears the reader no more', (tester) async {
    final reader = ReaderSdk();
    await reader.install(tester);
    await open(tester, reader);
    expect(reader.broadcast.hearers, 1);
    await tester.tap(find.byKey(const Key('resolve-no-label')));
    await tester.pumpAndSettle();
    expect(reader.broadcast.hearers, 0);
  });

  testWidgets('on a computer: the field the reader types into, as before', (tester) async {
    final answers = await open(tester, null);
    expect(find.textContaining('تطبيق الملاحظات'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('resolve-read')), _ours);
    await tester.pump();
    await tester.tap(find.byKey(const Key('resolve-adopt')));
    await tester.pumpAndSettle();
    expect(answers.single, {'read_value': _ours});
  });
}
