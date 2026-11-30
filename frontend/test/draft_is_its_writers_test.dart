import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/settings_provider.dart';
import 'package:frontend/screens/journal_entry_form.dart';
import 'package:frontend/utils/local_draft_store.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_journal_api.dart';
import 'support/signed_in.dart';

/// A document left unfinished is its writer's (the owner, 30 Nov 2026): one
/// iPad serves several cashiers, and a draft kept under one key for the
/// screen was offered to whoever opened it next, written over by their
/// typing, and erased by their «تجاهل».
void main() {
  const screen = 'yasargold_journal_entry_complete_later';
  const a = 7, b = 8;

  group('the store', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('one user\'s draft is not another\'s', () async {
      await const LocalDraftStore(screen, a).write('A');
      expect(await const LocalDraftStore(screen, b).read(), isNull);
      expect(await const LocalDraftStore(screen, a).read(), 'A');
    });

    test('a second user\'s draft does not write over the first\'s', () async {
      await const LocalDraftStore(screen, a).write('A');
      await const LocalDraftStore(screen, b).write('B');
      expect(await const LocalDraftStore(screen, a).read(), 'A');
      expect(await const LocalDraftStore(screen, b).read(), 'B');
    });

    test('a user forgetting their draft leaves another\'s', () async {
      await const LocalDraftStore(screen, a).write('A');
      await const LocalDraftStore(screen, b).write('B');
      await const LocalDraftStore(screen, b).remove();
      expect(await const LocalDraftStore(screen, a).read(), 'A');
      expect(await const LocalDraftStore(screen, b).read(), isNull);
    });

    test('no one signed in: nothing kept, nothing offered', () async {
      SharedPreferences.setMockInitialValues({screen: 'unowned'});
      await const LocalDraftStore(screen, null).write('X');
      expect(await const LocalDraftStore(screen, null).read(), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), {screen}, reason: 'the unowned draft waits for a user');
    });

    test('a draft kept before it had a writer is the first reader\'s, once', () async {
      SharedPreferences.setMockInitialValues({screen: 'old'});
      expect(await const LocalDraftStore(screen, a).read(), 'old');
      expect(await const LocalDraftStore(screen, b).read(), isNull, reason: 'taken by A');
      expect(await const LocalDraftStore(screen, a).read(), 'old', reason: 'still A\'s');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(screen), isNull);
    });
  });

  group('the journal entry screen', () {
    Future<void> openAs(WidgetTester tester, int user, Map<String, Object> drafts) async {
      SharedPreferences.setMockInitialValues({...drafts, ...signedInAs(user)});
      final auth = await signedInAuth();
      expect(auth.currentUser?.id, user);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => SettingsProvider()),
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => AddEditJournalEntryScreen(apiService: FakeJournalApi()),
                      ),
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();
    }

    /// What is on the device after [user] writes [text] and leaves it for later.
    Future<Map<String, Object>> leaveForLater(WidgetTester tester, int user, String text) async {
      await openAs(tester, user, {});
      await tester.enterText(find.byType(TextFormField).first, text);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('إكمال لاحقاً').last);
      await tester.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      return {for (final k in prefs.getKeys()) if (k.contains('journal')) k: prefs.get(k)!};
    }

    testWidgets('a draft left by one user is not offered to another', (tester) async {
      final device = await leaveForLater(tester, a, 'قيد أ');
      expect(device.values.join(), contains('قيد أ'));

      await openAs(tester, b, device);
      expect(find.text('استعادة'), findsNothing, reason: 'B never sees A\'s draft');
      expect(find.text('قيد أ'), findsNothing);
    });

    testWidgets('its writer gets it back', (tester) async {
      final device = await leaveForLater(tester, a, 'قيد أ');

      await openAs(tester, a, device);
      await tester.tap(find.text('استعادة'));
      await tester.pumpAndSettle();
      expect(find.text('قيد أ'), findsOneWidget);
    });

    testWidgets('another user leaving a draft does not write over it', (tester) async {
      final first = await leaveForLater(tester, a, 'قيد أ');
      await openAs(tester, b, first);
      await tester.enterText(find.byType(TextFormField).first, 'قيد ب');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('إكمال لاحقاً').last);
      await tester.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      final device = {for (final k in prefs.getKeys()) k: prefs.get(k)!};

      await openAs(tester, a, device);
      await tester.tap(find.text('استعادة'));
      await tester.pumpAndSettle();
      expect(find.text('قيد أ'), findsOneWidget, reason: 'A\'s draft is still A\'s');
    });
  });

  // The rule's machine: a screen's draft key reaches the device only through
  // the store. A key written to SharedPreferences directly is a shared slot.
  test('every screen\'s draft goes through the user\'s own store', () {
    final leaks = <String>[];
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart') || file.path.endsWith('local_draft_store.dart')) continue;
      final text = file.readAsStringSync();
      final uses = RegExp(r'_localDraftKey\(\)').allMatches(text).length;
      final defined = RegExp(r'String _localDraftKey\(\)').allMatches(text).length;
      final stored = RegExp(r'LocalDraftStore\.of\(context, _localDraftKey\(\)\)').allMatches(text).length;
      if (uses != defined + stored || stored > 1) leaks.add('${file.path}: $uses uses of _localDraftKey()');
      if (RegExp(r'(complete_later|voucher_draft)').hasMatch(text) && defined == 0) {
        leaks.add('${file.path}: a draft key outside _localDraftKey()');
      }
    }
    expect(leaks, isEmpty);
  });
}
