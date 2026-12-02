// What a pointer left down does to a screen, and what its cancel gives back (ADR-108; the owner, 2 Dec
// 2026: «فقدان الاستجابة للمس ... تتحرك الشاشة مع الإصبع ... لا تعود الشاشة تلقائيًا»). Safari dropped a
// touch's pointerup: Flutter kept that pointer down. Its scroll never ended the drag -- the screen held
// where it was pulled -- and, the drag accepted, every later touch on the screen was the scroll's at
// once, a field's tap among them. The guard's cancel (PointerEndGuard) is the end the browser did not
// send: the scroll settles back, the field takes a tap, and the focus is what it was.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(428, 781);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.iOS), // the owner's iPhone: a bouncing scroll
      home: Scaffold(
        body: SingleChildScrollView(
          child: Column(children: [
            const TextField(key: Key('first')),
            for (var i = 0; i < 4; i++) SizedBox(height: 80, child: Text('row $i')),
            const TextField(key: Key('amount')),
            for (var i = 0; i < 12; i++) SizedBox(height: 80, child: Text('below $i')),
          ]),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  double offset(WidgetTester tester) => tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
  bool focused(WidgetTester tester, String key) =>
      tester.widget<EditableText>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(EditableText)))
          .focusNode
          .hasFocus;

  testWidgets('a pointer left down: the screen held pulled, a field\'s tap taken by the scroll; its cancel '
      'gives both back, the focus as it was', (tester) async {
    await open(tester);
    await tester.tap(find.byKey(const Key('first')));
    await tester.pumpAndSettle();
    expect(focused(tester, 'first'), isTrue);

    // the touch Safari did not end: pulled down past the top, its finger lifted, no pointerup
    final leftDown = await tester.startGesture(tester.getCenter(find.text('row 1')));
    await leftDown.moveBy(const Offset(0, 40));
    await leftDown.moveBy(const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(offset(tester), lessThan(-20), reason: 'pulled past the top');
    await tester.pump(const Duration(seconds: 2));
    expect(offset(tester), lessThan(-20), reason: 'the fault: it never settles back, its drag never ended');

    // the fault's other face: a tap on a field is the scroll's, the field never hears it
    await tester.tap(find.byKey(const Key('amount')));
    await tester.pumpAndSettle();
    expect(focused(tester, 'amount'), isFalse, reason: 'the drag, accepted, took this touch at once');
    expect(focused(tester, 'first'), isTrue);

    // the guard's cancel -- the end the browser did not send
    await leftDown.cancel();
    await tester.pumpAndSettle();
    expect(offset(tester), 0, reason: 'settled back where it belongs');
    expect(focused(tester, 'first'), isTrue, reason: 'a cancel moves no focus');

    await tester.tap(find.byKey(const Key('amount')));
    await tester.pumpAndSettle();
    expect(focused(tester, 'amount'), isTrue, reason: 'the field hears its tap again');
  });
}
