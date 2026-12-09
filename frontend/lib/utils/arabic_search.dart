import '../utils.dart' show normalizeNumber;

final _diacritics = RegExp('[ً-ٰٟـ]'); // tashkeel, superscript alef, tatweel

/// A string as a search compares it: Arabic letter forms unified (أ إ آ ٱ →
/// ا, ة → ه, ى → ي, ؤ → و, ئ → ي), diacritics and tatweel dropped, Arabic-Indic
/// digits made Latin, lower-cased. So «الأصول» finds «الاصول», «مؤسسة» finds
/// «موسسه», and «١١٠» finds account 110 (the owner, 10 Oct 2026).
String normalizeForSearch(String? input) {
  var s = normalizeNumber(input ?? '').toLowerCase().replaceAll(_diacritics, '');
  s = s
      .replaceAll(RegExp('[أإآٱ]'), 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .replaceAll('ؤ', 'و')
      .replaceAll('ئ', 'ي');
  return s.trim();
}

/// Whether [query] is found in any of [texts], each read as a search reads it -- the one comparison
/// every search box makes (the owner, 9 Dec 2026: «بالبحث نعاني من تطابق الحروف»): «بنجره» finds
/// «بنجرة»; an empty query finds everything. test/search_reads_letters_as_one_test.dart keeps every
/// search on it.
bool searchMatches(String query, Iterable<Object?> texts) {
  final q = normalizeForSearch(query);
  if (q.isEmpty) return true;
  for (final t in texts) {
    if (t != null && normalizeForSearch('$t').contains(q)) return true;
  }
  return false;
}
