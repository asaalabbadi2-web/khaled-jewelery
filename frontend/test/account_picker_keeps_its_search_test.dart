// The account picker keeps what was searched while a phone's keyboard closes
// (the owner, 13 Dec 2026: «اختيار حساب في السند في الشاشات الصغيرة لا يكون
// دقيق عند البحث والضغط حيث يظهر الحساب الذي يكون في الموقع ذاته قبل البحث
// والفلترة»). A touch on a result closes the keyboard; the screen's insets
// change and the sheet is built again. Its search box was made in that
// builder -- a new, empty one each time -- so the list came back whole, and a
// row known by its place took the touch's end: the account at that place
// before the search was the one taken.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/widgets/account_picker_sheet.dart';

void main() {
  final accounts = [
    for (var i = 1; i <= 12; i++)
      {'id': i, 'account_number': '54${i.toString().padLeft(2, '0')}', 'name': i == 9 ? 'كهرباء' : 'مصروف $i'},
  ];

  Future<Map<String, dynamic>?> pickOnAPhone(WidgetTester tester, {required bool keyboardCloses}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Map<String, dynamic>? picked;
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  picked = await showAccountPickerBottomSheet(context: context, accounts: accounts);
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);   // the keyboard up
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'كهرباء');
    await tester.pumpAndSettle();
    expect(find.text('النتائج: 1'), findsOneWidget);

    final touch = await tester.startGesture(tester.getCenter(find.textContaining('كهرباء').last));
    if (keyboardCloses) {
      tester.view.viewInsets = FakeViewPadding.zero;              // the touch closes the keyboard
      await tester.pump();
    }
    await touch.up();
    await tester.pumpAndSettle();
    return picked;
  }

  testWidgets('a result touched is the one taken, the keyboard staying', (tester) async {
    expect((await pickOnAPhone(tester, keyboardCloses: false))?['id'], 9);
  });

  testWidgets('a result touched is the one taken, though the touch closes the keyboard', (tester) async {
    expect((await pickOnAPhone(tester, keyboardCloses: true))?['id'], 9,
        reason: 'not the account in its place before the search');
  });
}
