// «تصحيح» on a supplier's purchase received (the owner, 11 Dec 2026: «ابدأ ببناء إصدار الواجهة»): the server
// corrects its line (ADR-087 R1.5 steps B and C); the list offered «تصحيح» only on sales and customers'
// purchases. A supplier's purchase posted whole before receiving (no stage) is not corrected here.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app_user_model.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/settings_provider.dart';
import 'package:frontend/screens/invoices_list_screen.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _purchase(int id, String? stage) => {
      'id': id, 'invoice_type': 'شراء', 'invoice_type_id': id, 'invoice_type_label': 'شراء', 'date': '2026-12-09T11:40:00',
      'total': 53632.85, 'total_weight': 127.4, 'is_posted': true, 'status': 'unpaid', 'receiving_stage': stage,
      'supplier_id': 11, 'supplier_name': 'مفيد الحبيشي', 'items': [], 'payments': [],
    };

void main() {
  Future<List<String>> actionsOf(WidgetTester tester, Map<String, dynamic> invoice) async {
    SharedPreferences.setMockInitialValues({
      'jwt_token': 'token',
      'auth_current_user': jsonEncode(AppUserModel.fromJson({
        'id': 3, 'username': 'manager', 'full_name': 'مدير تجريبي', 'role': 'manager', 'is_active': true,
        'is_admin': false, 'employee_id': 15, 'permissions': null, 'must_change_password': false,
        'effective_permissions': const ['invoices.view', 'invoices.view_others', 'invoices.correct'],
      }).toStorageMap()),
      'app_settings': jsonEncode({'main_karat': 21}),
    });
    tester.view.physicalSize = const Size(1440, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = SettingsProvider();
    await settings.loadSettings(fetchRemote: false);
    final auth = AuthProvider();
    await auth.init();
    final labels = <String>[];
    await http.runWithClient(
      () async {
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider.value(value: settings),
          ],
          child: MaterialApp(
            theme: LightTheme.theme,
            home: const Directionality(textDirection: TextDirection.rtl, child: InvoicesListScreen()),
          ),
        ));
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.tap(find.byTooltip('الإجراءات').first);
        await tester.pumpAndSettle();
        labels.addAll([
          for (final item in tester.widgetList<PopupMenuItem<Object?>>(find.byWidgetPredicate((w) => w is PopupMenuItem)))
            for (final t in tester.widgetList<Text>(find.descendant(of: find.byWidget(item), matching: find.byType(Text))))
              t.data ?? '',
        ]);
      },
      () => MockClient((request) async {
        final body = request.url.path.endsWith('/invoices')
            ? {'current_page': 1, 'pages': 1, 'per_page': 25, 'total': 1, 'meta': {}, 'invoices': [invoice]}
            : (request.url.path.contains('customers') || request.url.path.contains('suppliers') ? [] : {});
        return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json; charset=utf-8'});
      }),
    );
    return labels;
  }

  testWidgets('a supplier\'s purchase received is offered «تصحيح»', (tester) async {
    expect(await actionsOf(tester, _purchase(4195, 'invoiced')), contains('تصحيح'));
  });

  testWidgets('one posted whole before receiving is not', (tester) async {
    expect(await actionsOf(tester, _purchase(4100, null)), isNot(contains('تصحيح')));
  });
}
