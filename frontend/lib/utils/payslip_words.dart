/// A payslip's words that its dialog and its paper both say -- one place, so
/// the screen and the PDF never word them two ways. What the server froze on
/// the line, said; nothing reckoned here.
library;

import 'bidi.dart';
import 'currency_utils.dart';
import 'month_names.dart';

/// A bonus with the period it was earned in -- five «الهدف الشهري» on one
/// line could not be told apart (29 Nov 2026, review item 10).
String bonusWords(Map<String, dynamic> bonus, bool isAr) {
  final label = '${bonus['label'] ?? ''}';
  final start = DateTime.tryParse('${bonus['period_start'] ?? ''}');
  final end = DateTime.tryParse('${bonus['period_end'] ?? ''}');
  final word = isAr ? 'مكافأة' : 'bonus';
  if (start == null) return '$label ($word)';
  String month(DateTime d) =>
      '${monthName(d.month, isAr: isAr)} ${ltrIsolate('${d.year}')}';
  final period =
      end == null || (end.month == start.month && end.year == start.year)
      ? month(start)
      : '${month(start)} – ${month(end)}';
  return isAr ? '$label ($word، $period)' : '$label ($word, $period)';
}

/// How his pay left, as his line keeps it (the owner, 29 Nov 2026: «ذكر
/// طريقة الصرف في القسيمة»): each way and its account, the gold taken from
/// his gold advance, what stayed owed to him -- (words, amount) each; empty
/// before it is paid, or for a line paid before the ways were kept.
List<(String, double)> paidWays(
  Map<String, dynamic>? breakdown, {
  required bool isAr,
}) {
  if (breakdown == null) return const [];
  double figure(Object? v) => (v as num?)?.toDouble() ?? 0;
  final rows = <(String, double)>[];
  for (final raw in (breakdown['paid_by'] as List?) ?? const []) {
    final way = raw as Map<String, dynamic>;
    final account = '${way['account'] ?? ''}';
    final how = switch (way['way']) {
      'bank' => isAr ? 'تحويل' : 'Transfer',
      'cash' => isAr ? 'نقد' : 'Cash',
      _ => null,
    };
    rows.add((
      how == null ? account : '$how — $account',
      figure(way['amount']),
    ));
  }
  if (breakdown['gold_deduction'] case final Map<String, dynamic> gold) {
    final grams = ltrIsolate(formatGrams(figure(gold['grams'])));
    rows.add((
      isAr
          ? 'خُصم من سلفة الذهب $grams جم عيار ${gold['karat']}'
          : 'Taken from his gold advance: $grams g of ${gold['karat']}k',
      figure(gold['amount']),
    ));
  }
  final kept = figure(breakdown['kept_owed']);
  if (kept > 0) {
    rows.add((
      isAr
          ? 'بقي في ذمته، يُصرف لاحقًا من صفحته'
          : 'Kept owed to him, paid later from his page',
      kept,
    ));
  }
  return rows;
}
