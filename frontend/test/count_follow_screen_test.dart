// «متابعة الجرد» (ADR-115 م1ب; the owner, 15 Dec 2026: «اعتمد»): the pieces in stock by place and category,
// each its count record as the server says it, the neediest first as the server orders them; filtered by place,
// karat and section; its figures open the one pieces list filtered to those pieces, and «ابدأ جرده» the count by
// scan on that place and category -- for whoever counts.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/models/app_user_model.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/settings_provider.dart';
import 'package:frontend/screens/count_follow_screen.dart';
import 'package:frontend/screens/piece_scan_screen.dart';
import 'package:frontend/screens/pieces_screen.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:frontend/utils/bidi.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _group(int place, String placeName, int category, String name, String karat,
        {int pieces = 10, int neverSeen = 0, int missing = 0, Map<String, dynamic>? last, int? section}) =>
    {
      'place': {'id': place, 'name': placeName},
      'category': {
        'id': category, 'name': name, 'karat': karat,
        'section': section == null ? null : {'id': section, 'name': 'أساور'},
      },
      'pieces': pieces, 'grams': pieces * 2.5, 'never_seen': neverSeen, 'never_counted': last == null ? pieces : 0,
      'missing': missing, 'unread': 0, 'last_count': last,
    };

class _Api extends ApiService {
  @override
  Future<Map<String, dynamic>> getCountOverview() async => {
        'groups': [
          _group(7, 'الذهب المعروض', 31, 'سوار ذهب 18', '18', pieces: 185, neverSeen: 1, missing: 1,
              last: {'date': '2026-12-13', 'kind_words': 'تحقّق', 'complete': true, 'scan_id': 51}),
          _group(7, 'الذهب المعروض', 32, 'سوار ذهب (دائري) 18', '18', pieces: 326, neverSeen: 125, section: 4),
          _group(9, 'الخزنة', 40, 'خاتم ذهب 21', '21', pieces: 333,
              last: {'date': '2026-12-15', 'kind_words': 'تحقّق', 'complete': false, 'scan_id': 65}),
        ],
        'summary': {'pieces': 844, 'never_seen': 126, 'missing': 1, 'unread': 0, 'groups_never_counted': 1},
      };

  @override
  Future<Map<String, dynamic>> getPieces({
    String? q,
    int? categoryId,
    int? karat,
    int? safeBoxId,
    String? modelId,
    String? sizeId,
    String state = 'in_stock',
    bool untagged = false,
    String? count,
    String? seenBefore,
    PiecesMoreFilters more = const PiecesMoreFilters(),
    String sort = 'number',
    bool ascending = false,
    int page = 1,
    int perPage = 25,
    ApiCancelToken? cancel,
  }) async {
    asked.add((categoryId, safeBoxId, count));
    return {'pieces': [], 'total': 0, 'page': 1, 'per_page': 25, 'summary': {}, 'matched': {}};
  }

  final asked = <(int?, int?, String?)>[];
}

Future<void> _mount(WidgetTester tester, _Api api,
    {Size size = const Size(1280, 900), List<String> permissions = const ['items.view', 'inventory.count']}) async {
  SharedPreferences.setMockInitialValues({
    'jwt_token': 'token',
    'auth_current_user': jsonEncode(AppUserModel.fromJson({
      'id': 3, 'username': 'manager', 'full_name': 'المدير', 'role': 'manager', 'is_active': true,
      'is_admin': false, 'employee_id': 15, 'effective_permissions': permissions,
      'permissions': null, 'must_change_password': false,
    }).toStorageMap()),
    'app_settings': jsonEncode({'main_karat': 21}),
  });
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final settings = SettingsProvider();
  await settings.loadSettings(fetchRemote: false);
  final auth = AuthProvider();
  await auth.init();
  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthProvider>.value(value: auth),
      ChangeNotifierProvider.value(value: settings),
    ],
    child: MaterialApp(theme: LightTheme.theme, home: CountFollowScreen(api: api)),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('ar');
    await initializeDateFormatting('en');
    final cairo = FontLoader('Cairo'); // the app's own letters: the table measured as the shop sees it
    for (final w in ['Regular', 'SemiBold', 'Bold']) {
      cairo.addFont(rootBundle.load('assets/fonts/Cairo-$w.ttf'));
    }
    await cairo.load();
  });

  testWidgets('the summary and each group as the server said them, in its order', (tester) async {
    await _mount(tester, _Api());
    expect(tester.widget<Text>(find.byKey(const Key('follow-summary-missing-value'))).data, '1');
    expect(tester.widget<Text>(find.byKey(const Key('follow-summary-never-seen-value'))).data, '126');
    final rows = tester.widget<DataTable>(find.byKey(const Key('follow-table'))).rows;
    expect([for (final r in rows) (r.key as ValueKey).value],
        ['follow-row-7-31', 'follow-row-7-32', 'follow-row-9-40'], reason: 'the neediest first, as the server says');
    expect(find.text('لم يُجرد'), findsOneWidget, reason: 'a group no count expected');
    expect(find.text(isolateLatin('2026-12-15 · تحقّق (أُنهي مبكرًا)')), findsOneWidget,
        reason: 'a count finished early is said so');
  });

  testWidgets('filtered by place, karat and section', (tester) async {
    await _mount(tester, _Api());
    DataTable table() => tester.widget<DataTable>(find.byKey(const Key('follow-table')));
    await tester.tap(find.byKey(const Key('follow-karat')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('21').last);
    await tester.pumpAndSettle();
    expect(table().rows.length, 1);
    await tester.tap(find.byKey(const Key('follow-karat')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('الكل').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('follow-section')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('أساور').last);
    await tester.pumpAndSettle();
    expect([for (final r in table().rows) (r.key as ValueKey).value], ['follow-row-7-32']);
  });

  testWidgets('a figure opens the one pieces list on those pieces', (tester) async {
    final api = _Api();
    await _mount(tester, api);
    await tester.tap(find.byKey(const Key('follow-never-seen-7-32')));
    await tester.pumpAndSettle();
    final pieces = tester.widget<PiecesScreen>(find.byType(PiecesScreen));
    expect((pieces.initialCategoryId, pieces.initialSafeBoxId, pieces.initialCount), (32, 7, 'never_seen'));
    expect(api.asked.first, (32, 7, 'never_seen'), reason: 'asked of the server, filtered from the first load');
    expect(find.byKey(const Key('follow-missing-9-40')), findsNothing, reason: 'nothing to open where none');
  });

  testWidgets('«ابدأ جرده»: the count by scan on that place and category, for whoever counts', (tester) async {
    await _mount(tester, _Api());
    await tester.tap(find.byKey(const Key('follow-start-7-32')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final scan = tester.widget<PieceScanScreen>(find.byType(PieceScanScreen));
    expect((scan.initialLocationId, scan.initialCategoryId), (7, 32));
  });

  testWidgets('no «ابدأ جرده» without the count\'s permission', (tester) async {
    await _mount(tester, _Api(), permissions: const ['items.view']);
    expect(find.byKey(const Key('follow-start-7-32')), findsNothing);
  });

  testWidgets('a phone: cards, nothing past its edge', (tester) async {
    await _mount(tester, _Api(), size: const Size(360, 1600));
    expect(find.byKey(const Key('follow-table')), findsNothing);
    expect(find.byKey(const ValueKey('follow-card-7-32')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
