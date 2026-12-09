// One keyboard across the app, every screen's (the owner, 10 Dec 2026: «اختصارات الكيبورد لا اجدها مع باقي
// الشاشات كما شاشات الفواتير والسندات الا يجب ان تكون شاملة ؟»). UI-6 (ADR-049) gave the keys to the eight
// documents and the eight lists; the others -- the coding station, the pieces, the models, the items -- had
// none. A screen with a search field, or a «حفظ» button, has the app's keys (lib/widgets/app_shortcuts.dart):
// AppListShortcuts (Ctrl+F, F5, F1) or AppDocumentShortcuts (Ctrl+S, Esc, F1). Those not given them yet are
// listed below by name; the list only shrinks -- a screen given its keys leaves it, and a new screen is never
// put on it.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Screens still without the app's keys -- to be given them, then taken off.
const _notYet = <String>{
  'accounting_mapping_screen_enhanced.dart',
  'accounts_screen.dart',
  'add_office_screen.dart',
  'add_return_invoice_screen.dart',
  'attendance_screen.dart',
  'backup_restore_screen.dart',
  'barcode_print_screen.dart',
  'bonus_rules_screen.dart',
  'bonuses_screen.dart',
  'branches_management_screen.dart',
  'calculate_bonuses_screen.dart',
  'change_password_screen.dart',
  'contribution_schemes_screen.dart',
  'customize_quick_actions_screen.dart',
  'employee_file_view.dart',
  'gold_reservation_screen.dart',
  'hr_hub_screen.dart',
  'initial_setup_screen.dart',
  'item_sections_screen.dart',
  'label_printers_screen.dart',
  'offices_screen.dart',
  'opening_screen.dart',
  'password_policy_screen.dart',
  'payroll_policy_screen.dart',
  'payroll_runs_screen.dart',
  'period_expenses_screen.dart',
  'permissions_management_screen.dart',
  'posting_management_screen.dart',
  'quick_add_items_screen.dart',
  'receiving_screen.dart',
  'reports/category_weight_audit_report_screen.dart',
  'reports/reports_main_screen.dart',
  'roles_management_screen.dart',
  'sales_race_management_screen.dart',
  'server_address_screen.dart',
  'settings_center_screen.dart',
  'size_systems_screen.dart',
  'users_management_screen.dart',
  'users_screen.dart',
  'weight_closing_settings_screen.dart',
};

final _search = RegExp(r'Icons\.search\b');
final _save = RegExp(r'''['"]حفظ''');
final _keys = RegExp(r'App(List|Document)Shortcuts\(');

void main() {
  final screens = {
    for (final f in Directory('lib/screens').listSync(recursive: true).whereType<File>())
      if (f.path.endsWith('.dart')) f.path.substring('lib/screens/'.length): f.readAsStringSync(),
  };

  test('a screen with a search or a save has the app\'s keys', () {
    final missing = [
      for (final MapEntry(key: name, value: text) in screens.entries)
        if ((_search.hasMatch(text) || _save.hasMatch(text)) && !_keys.hasMatch(text) && !_notYet.contains(name))
          name,
    ]..sort();
    expect(missing, isEmpty,
        reason: 'give it AppListShortcuts or AppDocumentShortcuts (lib/widgets/app_shortcuts.dart):\n${missing.join('\n')}');
  });

  test('the not-yet list only shrinks: a screen given its keys, or gone, leaves it', () {
    final stale = [
      for (final name in _notYet)
        if (!screens.containsKey(name) || _keys.hasMatch(screens[name]!)) name,
    ]..sort();
    expect(stale, isEmpty, reason: 'take these off the list:\n${stale.join('\n')}');
  });
}
