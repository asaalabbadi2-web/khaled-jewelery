/// A piece number as typed (the owner, 21 Nov 2026): its digits -- Latin or
/// Arabic -- and its prefix «KJ-» optional. Its reading is the server's
/// (services/pieces.piece_code): the screens only tell a number from a name.
final pieceNumberTyped = RegExp(r'^(?:[kK][jJ]-?)?[0-9٠-٩۰-۹]+$');

/// Whether [input], its spaces dropped, is a piece's number.
bool isPieceNumber(String input) => pieceNumberTyped.hasMatch(input.replaceAll(RegExp(r'\s'), ''));
