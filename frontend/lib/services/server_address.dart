import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// The server's address, set on the device (the reader app on production, م4أ; the owner, 5 Dec 2026): not
/// written into the app, so each shop writes its own (the virgin edition, ADR-110).
///
/// - **two addresses:** the daily one (our shop: `https://pos.khaledjewels.com`) and the one for when the
///   internet is cut -- the internal address over HTTP (ADR-098);
/// - **the law** ([refusal]): HTTP, unencrypted, for an internal address alone (10.x, 172.16–31.x, 192.168.x);
///   any other address is HTTPS;
/// - **the one in use:** the first that answers ([check]) -- on opening and on returning to the app -- the
///   fallback said ([onFallback]); neither answering, the daily one kept and said unreachable.
///
/// It applies on Android alone, and only when the build names no server (`API_BASE_URL`, the trial builds and
/// the web's own); elsewhere nothing is asked.
class ServerAddress extends ChangeNotifier {
  ServerAddress({bool? applies, Future<bool> Function(String base)? reach})
      : _applies = applies,
        _reach = reach ?? _answers;

  static ServerAddress instance = ServerAddress();

  static const _primaryKey = 'server_address_primary';
  static const _fallbackKey = 'server_address_fallback';

  static const _buildServer = String.fromEnvironment('API_BASE_URL', defaultValue: '');

  final bool? _applies;
  final Future<bool> Function(String base) _reach;

  bool get applies =>
      _applies ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.android && _buildServer.isEmpty);

  String primary = '';
  String fallback = '';

  /// The fallback in use (the daily address did not answer), and whether the one in use answered at all.
  bool onFallback = false;
  bool reachable = true;

  /// Nothing to ask where nothing applies; otherwise the daily address is set.
  bool get configured => !applies || primary.isNotEmpty;

  /// The API's base the app reads at, or null when nothing is set here (the build's own then).
  String? get activeApiBase {
    if (!applies || primary.isEmpty) return null;
    return '${onFallback ? fallback : primary}/api';
  }

  /// Why an address cannot be used, in the user's words; null when it can (the law).
  static String? refusal(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return 'اكتب عنوان الخادم';
    final uri = Uri.tryParse(text);
    if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http') || uri.host.isEmpty) {
      return 'يبدأ العنوان بـ https:// أو http://';
    }
    if (uri.scheme == 'http' && !_internal(uri.host)) {
      return 'بلا تشفير (http) يُسمح للعنوان الداخلي وحده؛ اكتب https://';
    }
    return null;
  }

  /// An internal IPv4 address: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16.
  static bool _internal(String host) {
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final n = [for (final p in parts) int.tryParse(p)];
    if (n.any((x) => x == null || x < 0 || x > 255)) return false;
    final a = n[0]!, b = n[1]!;
    return a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168);
  }

  static String _clean(String raw) {
    var v = raw.trim();
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    if (v.endsWith('/api')) v = v.substring(0, v.length - 4);
    return v;
  }

  Future<void> load() async {
    if (!applies) return;
    final prefs = await SharedPreferences.getInstance();
    primary = prefs.getString(_primaryKey) ?? '';
    fallback = prefs.getString(_fallbackKey) ?? '';
    await check();
  }

  /// Saves the two addresses -- each under the law, the fallback optional -- then finds the one that answers.
  Future<void> save({required String primary, required String fallback}) async {
    final p = _clean(primary), f = _clean(fallback);
    final refused = refusal(p) ?? (f.isEmpty ? null : refusal(f));
    if (refused != null) throw ArgumentError(refused);
    this.primary = p;
    this.fallback = f;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_primaryKey, p);
    await prefs.setString(_fallbackKey, f);
    await check();
  }

  /// The daily address if it answers, else the fallback if it does; neither, the daily one, unreachable.
  Future<void> check() async {
    if (!applies || primary.isEmpty) return;
    if (await _reach(primary)) {
      onFallback = false;
      reachable = true;
    } else if (fallback.isNotEmpty && await _reach(fallback)) {
      onFallback = true;
      reachable = true;
    } else {
      onFallback = false;
      reachable = false;
    }
    notifyListeners();
  }

  /// The server answers its public setup question (no session needed), within a few seconds.
  static Future<bool> _answers(String base) async {
    try {
      final r = await http.get(Uri.parse('$base/api/auth/check-setup')).timeout(const Duration(seconds: 4));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }
}
