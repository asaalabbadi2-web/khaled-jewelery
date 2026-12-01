/// The categories an invoice offers: its own kind of gold (ADR-107 §5) -- the
/// worked for a sale, the scrap for a scrap sale and a scrap purchase. A
/// category the server does not say is scrap is worked; a stopped one is not
/// offered. The server refuses the other kind, and a stopped one, in any case.
List<Map<String, dynamic>> categoriesOfKind(List<Map<String, dynamic>> all, {required bool scrap}) =>
    [for (final c in all) if ((c['is_scrap'] == true) == scrap && c['is_active'] != false) c];

/// A scrap purchase line's name (the owner, 1 Dec 2026: «تصنيفات الكسر مع امكانية اضافة وصف»):
/// its scrap category, and what was bought beside it when said.
String scrapLineName(String category, String description) {
  final said = description.trim();
  return said.isEmpty ? category.trim() : '${category.trim()} — $said';
}
