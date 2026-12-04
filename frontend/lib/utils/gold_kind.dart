/// The categories an invoice offers: its own kind of gold (ADR-107 §5) -- the
/// worked for a sale, the scrap for a scrap sale and a scrap purchase. A
/// category the server does not say is scrap is worked; a stopped one is not
/// offered. The server refuses the other kind, and a stopped one, in any case.
List<Map<String, dynamic>> categoriesOfKind(List<Map<String, dynamic>> all, {required bool scrap}) =>
    [for (final c in all) if ((c['is_scrap'] == true) == scrap && c['is_active'] != false) c];

/// A sale's category row: the categories sold by weight -- one tracked by the
/// piece is sold by its pieces, its line refused by the server (ADR-087 R3.2;
/// the owner, 4 Dec 2026: «نعم، ابنه»).
List<Map<String, dynamic>> soldByWeight(List<Map<String, dynamic>> categories) =>
    [for (final c in categories) if (c['tracking'] != 'piece') c];

/// A scrap purchase line's name (the owner, 1 Dec 2026: «تصنيفات الكسر مع امكانية اضافة وصف»):
/// its scrap category, and what was bought beside it when said.
String scrapLineName(String category, String description) {
  final said = description.trim();
  return said.isEmpty ? category.trim() : '${category.trim()} — $said';
}
