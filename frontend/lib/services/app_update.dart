import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../api_service.dart';

/// The reader app updated from the shop's server (ADR-112 م4ب): the current release there -- the last uploaded -- is
/// what every reader should carry. The fingerprint (sha256) of what the app carries is compared with the release's
/// ([check]: after signing in, and on returning to the app); when they differ, «تحديث متاح» ([available]). The
/// update ([install]) downloads the file, checks the downloaded file's fingerprint before anything, and hands it to
/// Android's installer -- which, the first time, asks to allow installing from this app. The fingerprints are
/// computed on the device (`kj/app/update`, MainActivity.kt); what is compared, and said, is here.
///
/// A release older than what the app carries is never offered (the reader 2 trial, 15 Dec 2026: a reader carrying
/// 1.0.0+6 was offered the server's 1.0.0+5 -- Android refuses to go back, and the reader would be told to update
/// to the past): when both say their version ([olderThan]), the fingerprint is compared only for one not older.
///
/// Android alone; elsewhere nothing is asked. The server not answering, or no release uploaded: nothing is said.
class AppUpdate extends ChangeNotifier {
  AppUpdate({
    bool? applies,
    MethodChannel channel = const MethodChannel('kj/app/update'),
    ApiService Function()? api,
    Future<String> Function()? tempDir,
  })  : _applies = applies,
        _channel = channel,
        _api = api ?? ApiService.new,
        _tempDir = tempDir ?? (() async => (await getTemporaryDirectory()).path);

  static AppUpdate instance = AppUpdate();

  final bool? _applies;
  final MethodChannel _channel;
  final ApiService Function() _api;
  final Future<String> Function() _tempDir;

  bool get applies => _applies ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  /// The release on the server when it is not what this app carries; null otherwise.
  Map<String, dynamic>? available;

  /// Downloading or handing to the installer; and why the last update did not go through, in the user's words.
  bool busy = false;
  String? error;

  String? _carried;
  String? _carriedVersion;
  bool _askedThisSignIn = false;

  /// The first check, once the app's first sign-in is shown (the gate builds often); later ones on returning to the
  /// app.
  void checkAfterSignIn() {
    if (_askedThisSignIn) return;
    _askedThisSignIn = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => check());
  }

  Future<void> check() async {
    if (!applies || busy) return;
    try {
      _carried ??= await _channel.invokeMethod<String>('installedSha256');
      _carriedVersion ??= await _channel.invokeMethod<String>('installedVersion').catchError((Object _) => null);
      final release = await _api().appRelease();
      available = (release != null &&
              release['sha256'] != _carried &&
              !olderThan('${release['label'] ?? ''}', _carriedVersion ?? ''))
          ? release
          : null;
    } catch (_) {
      // no answer: nothing is offered -- the next check asks again
    }
    notifyListeners();
  }

  Future<void> install() async {
    final release = available;
    if (!applies || release == null || busy) return;
    busy = true;
    error = null;
    notifyListeners();
    try {
      final bytes = await _api().appReleaseFile();
      final file = File('${await _tempDir()}/khaledjewels-reader-${release['sha256']}.apk');
      await file.writeAsBytes(bytes, flush: true);
      final sha = await _channel.invokeMethod<String>('fileSha256', {'path': file.path});
      if (sha != release['sha256']) {
        await file.delete();
        error = 'الملف الذي وصل لا يطابق النسخة على الخادم؛ لم يُثبَّت. أعد المحاولة';
        return;
      }
      final answer = await _channel.invokeMethod<String>('install', {'path': file.path});
      if (answer == 'needs_permission') {
        error = 'اسمح للتطبيق بتثبيت التحديثات في الشاشة التي فُتحت، ثم اضغط «حدّث» مرة أخرى';
      }
    } on ApiException catch (e) {
      error = e.message;
    } catch (_) {
      error = 'تعذّر تنزيل التحديث؛ أعد المحاولة';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  /// Whether version [a] is older than [b] -- «1.0.0+5» against «1.0.0+6», name then build; false when either is not
  /// said in that shape (a release uploaded under another name: its fingerprint decides alone).
  static bool olderThan(String a, String b) {
    List<int>? parts(String v) {
      final m = RegExp(r'^(\d+)\.(\d+)\.(\d+)\+(\d+)$').firstMatch(v.trim());
      return m == null ? null : [for (var i = 1; i <= 4; i++) int.parse(m.group(i)!)];
    }

    final x = parts(a), y = parts(b);
    if (x == null || y == null) return false;
    for (var i = 0; i < 4; i++) {
      if (x[i] != y[i]) return x[i] < y[i];
    }
    return false;
  }
}
