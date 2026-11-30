import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/auth_provider.dart';

/// A document left unfinished -- «إكمال لاحقاً», or kept as it is written --
/// is its writer's (the owner, 30 Nov 2026). One iPad serves several
/// cashiers: a draft kept under one key for the screen was offered to
/// whoever opened the screen next, a restore put the first writer's
/// customer and lines under the second's name, the second's typing wrote
/// over it, and the second's «تجاهل» erased it.
///
/// So a draft is kept under the screen's key AND the signed-in user's id
/// (the id, not the username: a username can be renamed). Without a
/// signed-in user nothing is kept, and nothing is offered -- never a shared
/// slot again.
///
/// A draft kept before this (under the screen's key alone) has no known
/// writer: it is offered once to the first user who opens the screen, and
/// becomes theirs -- restored or declined, it is not offered to anyone else.
/// Nothing half-written is lost on the day this is deployed.
class LocalDraftStore {
  const LocalDraftStore(this.screenKey, this.ownerId);

  /// The signed-in user's draft of [screenKey]; no user, no draft.
  factory LocalDraftStore.of(BuildContext context, String screenKey) =>
      LocalDraftStore(screenKey, context.read<AuthProvider?>()?.currentUser?.id);

  /// What the screen calls its draft, e.g. `yasargold_journal_entry_complete_later`
  /// -- also the key a draft was kept under before it had a writer.
  final String screenKey;

  /// The user whose draft this is; null when no one is signed in.
  final int? ownerId;

  /// Where [ownerId]'s draft of [screenKey] is kept.
  static String keyFor(String screenKey, int ownerId) => '$screenKey@user:$ownerId';

  String? get _key => ownerId == null ? null : keyFor(screenKey, ownerId!);

  /// The owner's draft, or null. A draft with no writer (kept before
  /// 30 Nov 2026) is taken by the first owner who reads it.
  Future<String?> read() async {
    final key = _key;
    if (key == null) return null;
    final prefs = await SharedPreferences.getInstance();
    final own = prefs.getString(key);
    if (own != null && own.trim().isNotEmpty) return own;

    final unowned = prefs.getString(screenKey);
    if (unowned == null || unowned.trim().isEmpty) return null;
    await prefs.setString(key, unowned);
    await prefs.remove(screenKey);
    return unowned;
  }

  /// Kept as the owner's; nothing is kept when no one is signed in.
  Future<void> write(String raw) async {
    final key = _key;
    if (key == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, raw);
  }

  /// The owner's draft forgotten; another user's is left as it is.
  Future<void> remove() async {
    final key = _key;
    if (key == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }
}
