// The reader app updated from the shop's server (ADR-112 م4ب; the owner, 5 Dec 2026: «اودع وابدأ م4ب»). The
// current release on the server -- the last uploaded -- is what every reader should carry: the app compares its
// fingerprint (sha256) with the fingerprint of what it carries, offers «تحديث متاح» when they differ, downloads
// it, checks the downloaded file's fingerprint before anything, and hands it to Android's installer -- after the
// one-time «السماح بتثبيت التطبيقات من هذا المصدر». On the screen «تطبيق القارئ»: the current release, its upload
// for who holds system.app_release, its download for installing a reader the first time.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/screens/app_release_screen.dart';
import 'package:frontend/services/app_update.dart';

const _channel = MethodChannel('kj/app/update');
const _installed = 'aaaa';
const _release = {'sha256': 'bbbb', 'bytes': 4, 'label': '1.0.1+3', 'uploaded_by': 'admin',
  'uploaded_at': '2026-12-05T10:00:00'};

class _Api extends ApiService {
  _Api({this.release = _release});
  final Map<String, dynamic>? release;
  final List<int> file = const [1, 2, 3, 4];
  int downloads = 0;
  List<int>? uploaded;

  @override
  Future<Map<String, dynamic>?> appRelease() async => release;

  @override
  Future<Uint8List> appReleaseFile() async {
    downloads++;
    return Uint8List.fromList(file);
  }

  @override
  Future<Map<String, dynamic>> uploadAppRelease(List<int> bytes, {required String filename}) async {
    uploaded = bytes;
    return {..._release, 'label': '9.9.9+9'};
  }
}

/// The Android side: what the app carries, the fingerprint of a downloaded file, and the installer.
class _Device {
  String fileSha = 'bbbb';
  String? version;
  String installAnswer = 'started';
  final List<String> installed = [];

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'installedSha256':
          return _installed;
        case 'installedVersion':
          return version;
        case 'fileSha256':
          return fileSha;
        case 'install':
          installed.add((call.arguments as Map)['path'] as String);
          return installAnswer;
      }
      return null;
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Device device;
  late Directory temp;

  setUp(() {
    device = _Device()..install();
    temp = Directory.systemTemp.createTempSync('app_update_test');
  });
  tearDown(() => temp.deleteSync(recursive: true));

  AppUpdate make(_Api api) => AppUpdate(applies: true, api: () => api, tempDir: () async => temp.path);

  test('the same fingerprint as the one carried: nothing offered', () async {
    final u = make(_Api(release: {..._release, 'sha256': _installed}));
    await u.check();
    expect(u.available, isNull);
  });

  test('another fingerprint on the server: «تحديث متاح», with its label', () async {
    final u = make(_Api());
    await u.check();
    expect(u.available?['label'], '1.0.1+3');
  });

  // the reader 2 trial, 15 Dec 2026: carrying 1.0.0+6, it was offered the server's 1.0.0+5
  test('a release older than the one carried is never offered; a newer one is', () async {
    device.version = '1.0.1+4';
    final older = make(_Api());                                   // the server's 1.0.1+3
    await older.check();
    expect(older.available, isNull, reason: 'Android refuses to go back: no update to the past');
    device.version = '1.0.1+2';
    final newer = make(_Api());
    await newer.check();
    expect(newer.available?['label'], '1.0.1+3');
    expect((AppUpdate.olderThan('1.0.0+9', '1.0.1+1'), AppUpdate.olderThan('x', '1.0.0+1')), (true, false),
        reason: 'the name before the build; a label in another shape left to the fingerprint');
  });

  test('none uploaded, or the server not answering: nothing offered, nothing said', () async {
    final u = make(_Api(release: null));
    await u.check();
    expect((u.available, u.error), (null, null));
  });

  test('the update: downloaded, its fingerprint checked, handed to the installer', () async {
    final api = _Api();
    final u = make(api);
    await u.check();
    await u.install();
    expect(api.downloads, 1);
    expect(device.installed.single, endsWith('.apk'));
    expect(File(device.installed.single).readAsBytesSync(), [1, 2, 3, 4]);
    expect(u.error, isNull);
  });

  test('a downloaded file whose fingerprint is not the release\'s is never installed', () async {
    device.fileSha = 'cccc';
    final u = make(_Api());
    await u.check();
    await u.install();
    expect(device.installed, isEmpty);
    expect(u.error, 'الملف الذي وصل لا يطابق النسخة على الخادم؛ لم يُثبَّت. أعد المحاولة');
  });

  test('the installer not yet allowed from this app: said, once allowed pressed again', () async {
    device.installAnswer = 'needs_permission';
    final u = make(_Api());
    await u.check();
    await u.install();
    expect(u.error, 'اسمح للتطبيق بتثبيت التحديثات في الشاشة التي فُتحت، ثم اضغط «حدّث» مرة أخرى');
  });

  test('not on Android: nothing asked', () async {
    final api = _Api();
    final u = AppUpdate(applies: false, api: () => api);
    await u.check();
    expect(u.available, isNull);
  });

  group('the screen «تطبيق القارئ»', () {
    Future<void> open(WidgetTester tester, _Api api, {required bool mayUpload}) async {
      await tester.pumpWidget(MaterialApp(home: AppReleaseScreen(api: api, mayUpload: mayUpload)));
      await tester.pumpAndSettle();
    }

    testWidgets('the current release said; uploading for who may alone', (tester) async {
      await open(tester, _Api(), mayUpload: false);
      expect(find.text('1.0.1+3'), findsOneWidget);
      expect(find.byKey(const Key('app-release-upload')), findsNothing);
      await open(tester, _Api(), mayUpload: true);
      expect(find.byKey(const Key('app-release-upload')), findsOneWidget);
    });

    testWidgets('none uploaded yet: said', (tester) async {
      await open(tester, _Api(release: null), mayUpload: true);
      expect(find.text('لم تُرفع نسخة من تطبيق القارئ بعد'), findsOneWidget);
    });
  });
}
