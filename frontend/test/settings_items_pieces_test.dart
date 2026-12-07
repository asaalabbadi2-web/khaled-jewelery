// «الأصناف والقطع» in the center (settings spec v2, phase 7, batch 6): the
// coding of the stock on hand is one switch the server keeps as its day
// (coding_on is coding_from, routes/system.py _VERSION_COLUMN) -- on while a
// day is set, said since when, saved from the bar at the day's version; the
// section's screens are linked; nothing overflows, nothing vanishes in the dark.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/settings/section_editor.dart';
import 'package:frontend/settings/settings_registry.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:frontend/utils/display_date.dart';

import 'support/dark_text.dart';

class _Api extends ApiService {
  _Api({String? codingFrom, String? receivingFrom})
      : settings = {
          'coding_from': codingFrom,
          'receiving_from': receivingFrom,
          'receiving_pause_days': 8,
          'scale_baud_rate': 9600,
          'scale_frame': '8N1',
          'scale_flow_control': 'none',
        };

  final saved = <(Map<String, dynamic>, Map<String, int>, String?)>[];
  Object? fail;
  final Map<String, dynamic> settings;

  @override
  Future<Map<String, dynamic>> getSettings() async => Map.of(settings);

  @override
  Future<Map<String, int>> getSettingsVersions() async =>
      {'coding_from': 11, 'receiving_from': 21, 'receiving_pause_days': 31};

  @override
  Future<Map<String, dynamic>> patchSettings({
    required Map<String, dynamic> changes,
    required Map<String, int> versions,
    String? reason,
  }) async {
    saved.add((changes, versions, reason));
    final f = fail;
    if (f != null) {
      fail = null;
      throw f;
    }
    if (changes.containsKey('coding_on')) settings['coding_from'] = changes['coding_on'] == true ? '2026-11-26' : null;
    if (changes.containsKey('receiving_on')) {
      settings['receiving_from'] = changes['receiving_on'] == true ? '2026-12-07' : null;
      return {'settings': Map.of(settings), 'versions': {'receiving_from': 22}, 'written': ['receiving_on']};
    }
    if (changes.containsKey('receiving_pause_days')) {
      settings['receiving_pause_days'] = changes['receiving_pause_days'];
      return {'settings': Map.of(settings), 'versions': {'receiving_pause_days': 32}, 'written': ['receiving_pause_days']};
    }
    for (final k in changes.keys.where((k) => k.startsWith('scale_'))) {
      settings[k] = changes[k];
    }
    return {'settings': Map.of(settings), 'versions': {'coding_from': 12}, 'written': ['coding_on']};
  }
}

const _sizes = {'wide': Size(1400, 1000), 'tablet': Size(820, 1180), 'phone': Size(390, 860)};

void main() {
  setUpAll(() async {
    final cairo = FontLoader('Cairo');
    for (final w in ['Regular', 'SemiBold', 'Bold']) {
      cairo.addFont(rootBundle.load('assets/fonts/Cairo-$w.ttf'));
    }
    await cairo.load();
  });

  Future<_Api> open(WidgetTester tester, _Api api,
      {Size size = const Size(1000, 1400), bool dark = false, bool financialAllowed = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: dark ? DarkTheme.theme : LightTheme.theme,
      builder: (context, child) => Directionality(textDirection: TextDirection.rtl, child: child!),
      home: Scaffold(
        body: SectionEditor(section: SettingsSection.itemsPieces, api: api, financialAllowed: financialAllowed,
            opener: (_, _) async {}),
      ),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  bool on(WidgetTester tester) => tester.widget<Switch>(find.byKey(const Key('settings-field-coding_on'))).value;

  String explained(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('settings-explain-coding_on'))).data!;

  for (final MapEntry(key: name, value: size) in _sizes.entries) {
    for (final dark in [false, true]) {
      testWidgets('$name, ${dark ? 'dark' : 'light'}: the section fits and reads', (tester) async {
        await open(tester, _Api(codingFrom: '2026-11-19'), size: size, dark: dark);
        await tester.tap(find.byKey(const Key('settings-field-coding_on')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('settings-save-bar')), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (dark) {
          expectNoTextVanishesOnDark(tester);
          expectNoLightSurfaceOnDark(tester);
        }
      });
    }
  }

  testWidgets('a day set is on, said since when', (tester) async {
    await open(tester, _Api(codingFrom: '2026-11-19'));
    expect(on(tester), isTrue);
    expect(explained(tester), startsWith('مفتوح منذ ${displayDate('2026-11-19')}:'));
  });

  testWidgets('no day is off; turned on, saved at the day\'s version, said since today', (tester) async {
    final api = await open(tester, _Api());
    expect(on(tester), isFalse);
    expect(explained(tester), startsWith('عند التفعيل يُفتح'));
    await tester.tap(find.byKey(const Key('settings-field-coding_on')));
    await tester.pumpAndSettle();
    expect(explained(tester), startsWith('عند التفعيل يُفتح'), reason: 'not open until saved');
    await tester.tap(find.byKey(const Key('settings-save')));
    await tester.pumpAndSettle();
    final (changes, versions, reason) = api.saved.single;
    expect(changes, {'coding_on': true});
    expect(versions, {'coding_on': 11}, reason: "coding_on's version is coding_from's");
    expect(reason, isNull, reason: 'level 2');
    expect(explained(tester), startsWith('مفتوح منذ ${displayDate('2026-11-26')}:'));
    expect(find.byKey(const Key('settings-save-bar')), findsNothing);
  });

  testWidgets('another user opening it since is a conflict read as on', (tester) async {
    final api = await open(tester, _Api());
    api.fail = const ApiException(statusCode: 409, code: 'settings_conflict', message: 'تعارض', details: {
      'conflicts': [
        {'key': 'coding_on', 'current': '2026-11-25', 'yours': true, 'current_version': 14, 'changed_by': 'saleh'},
      ],
    });
    await tester.tap(find.byKey(const Key('settings-field-coding_on')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-take-theirs-coding_on')));
    await tester.pumpAndSettle();
    expect(on(tester), isTrue, reason: 'a day is on');
    expect(find.byKey(const Key('settings-save-bar')), findsNothing, reason: 'theirs is what was wanted');
  });

  // Receiving turned on in 2026 (the owner, 7 Dec 2026: «تشغيله الآن في 2026»): a supplier's gold enters
  // the books at its receipt -- level 3, changed alone through «تغيير…» with its reason
  // (receiving_on is receiving_from, its day: routes/system.py _VERSION_COLUMN).
  String receivingSaid(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('settings-explain-receiving_on'))).data!;

  testWidgets('receiving: off; turned on through «تغيير…» with its reason, at its day\'s version', (tester) async {
    final api = await open(tester, _Api(), financialAllowed: true);
    expect(receivingSaid(tester), startsWith('عند التفعيل'));
    await tester.ensureVisible(find.byKey(const Key('settings-change-receiving_on')));
    await tester.tap(find.byKey(const Key('settings-change-receiving_on')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('financial-reason')), 'تشغيل الاستلام قبل الافتتاح');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('financial-confirm')));
    await tester.pumpAndSettle();
    final (changes, versions, reason) = api.saved.single;
    expect(changes, {'receiving_on': true});
    expect(versions, {'receiving_on': 21}, reason: "receiving_on's version is receiving_from's");
    expect(reason, 'تشغيل الاستلام قبل الافتتاح');
    expect(receivingSaid(tester), startsWith('مفعَّل منذ ${displayDate('2026-12-07')}:'));
  });

  testWidgets('receiving: a day set is on; without the financial permission it is not changed', (tester) async {
    await open(tester, _Api(receivingFrom: '2026-12-07'));
    expect(receivingSaid(tester), startsWith('مفعَّل منذ ${displayDate('2026-12-07')}:'));
    expect(tester.widget<OutlinedButton>(find.byKey(const Key('settings-change-receiving_on'))).onPressed, isNull);
  });

  // The year's last days without a receipt (the owner, 7 Dec 2026: «24 ديسمبر» -- 8): level 3, said by
  // its first day, changed through «تغيير…» with its reason, a whole number of days.
  String pauseSaid(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('settings-explain-receiving_pause_days'))).data!;

  testWidgets('the pause before the close: from 24 Dec; changed with its reason, in whole days', (tester) async {
    final api = await open(tester, _Api(receivingFrom: '2026-12-07'), financialAllowed: true);
    expect(pauseSaid(tester), startsWith('من 24 ديسمبر حتى الإقفال'));
    await tester.ensureVisible(find.byKey(const Key('settings-change-receiving_pause_days')));
    await tester.tap(find.byKey(const Key('settings-change-receiving_pause_days')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('financial-field-receiving_pause_days')), '5');
    await tester.enterText(find.byKey(const Key('financial-reason')), 'الموردون يرسلون فواتيرهم أسرع');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('financial-confirm')));
    await tester.pumpAndSettle();
    final (changes, versions, reason) = api.saved.single;
    expect(changes, {'receiving_pause_days': 5});
    expect(changes['receiving_pause_days'], isA<int>(), reason: 'the server takes a whole number alone');
    expect(versions, {'receiving_pause_days': 31});
    expect(reason, 'الموردون يرسلون فواتيرهم أسرع');
    expect(pauseSaid(tester), startsWith('من 27 ديسمبر حتى الإقفال'));
  });

  testWidgets('the pause: without the financial permission it is not changed', (tester) async {
    await open(tester, _Api(receivingFrom: '2026-12-07'));
    expect(tester.widget<OutlinedButton>(find.byKey(const Key('settings-change-receiving_pause_days'))).onPressed,
        isNull);
  });

  testWidgets("the section's screens are linked", (tester) async {
    await open(tester, _Api());
    for (final id in ['categories', 'item_sections', 'size_systems', 'label_printers', 'scale']) {
      expect(find.byKey(Key('settings-entry-$id')), findsOneWidget, reason: id);
    }
  });

  // The scale's port (ADR-106; the owner, 30 Nov 2026): the values its menu says, chosen from what
  // the scale and the browser speak -- level 1, no reason asked; its check is a screen of its own.
  testWidgets("the scale's port: its menu's values, saved as chosen", (tester) async {
    final api = await open(tester, _Api());
    bool chosen(String key) => tester.widget<ChoiceChip>(find.byKey(Key('settings-field-$key'))).selected;
    expect(chosen('scale_baud_rate-9600'), isTrue);
    expect(chosen('scale_frame-8N1'), isTrue);
    expect(chosen('scale_flow_control-none'), isTrue);
    await tester.ensureVisible(find.byKey(const Key('settings-field-scale_baud_rate-19200')));
    await tester.tap(find.byKey(const Key('settings-field-scale_baud_rate-19200')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-save')));
    await tester.pumpAndSettle();
    final (changes, _, reason) = api.saved.single;
    expect(changes, {'scale_baud_rate': 19200});
    expect(reason, isNull, reason: 'level 1');
    expect(find.byKey(const Key('settings-field-scale_flow_control-xonxoff')), findsNothing,
        reason: 'no software handshake: the browser does not speak it');
  });
}
