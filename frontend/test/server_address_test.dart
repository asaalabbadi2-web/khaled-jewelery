// The reader app on production (م4أ; the owner, 5 Dec 2026: «موافق على توصياتك، ابدأ م4أ»): the server's
// address is set on the device, not written into the app -- each shop writes its own (the virgin edition,
// ADR-110). Two addresses: the daily one (our shop: https://pos.khaledjewels.com) and the one for when the
// internet is cut -- the internal address over HTTP (ADR-098). The law: HTTP, unencrypted, is for an internal
// address alone; any other is HTTPS. The app reads at the first that answers, said when it is the fallback.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/screens/server_address_screen.dart';
import 'package:frontend/services/server_address.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('the law: unencrypted for an internal address alone', () {
    test('HTTPS to any name or address', () {
      expect(ServerAddress.refusal('https://pos.khaledjewels.com'), isNull);
      expect(ServerAddress.refusal('https://192.168.8.139'), isNull);
    });

    test('HTTP to an internal address -- the fallback when the internet is cut', () {
      for (final ok in ['http://192.168.8.139', 'http://10.0.0.5:8001', 'http://172.16.4.2', 'http://172.31.0.9']) {
        expect(ServerAddress.refusal(ok), isNull, reason: ok);
      }
    });

    test('HTTP to a name or a public address is refused, in words', () {
      for (final bad in ['http://pos.khaledjewels.com', 'http://8.8.8.8', 'http://172.32.0.1', 'http://192.169.1.1']) {
        expect(ServerAddress.refusal(bad), 'بلا تشفير (http) يُسمح للعنوان الداخلي وحده؛ اكتب https://', reason: bad);
      }
    });

    test('not an address at all', () {
      expect(ServerAddress.refusal(''), 'اكتب عنوان الخادم');
      expect(ServerAddress.refusal('pos.khaledjewels.com'), 'يبدأ العنوان بـ https:// أو http://');
      expect(ServerAddress.refusal('ftp://x'), 'يبدأ العنوان بـ https:// أو http://');
    });
  });

  group('the address in use', () {
    ServerAddress make(Set<String> answering) =>
        ServerAddress(applies: true, reach: (base) async => answering.contains(base));

    test('the daily address when it answers; the fallback when it does not, said', () async {
      final a = make({'https://pos.khaledjewels.com', 'http://192.168.8.139'});
      await a.save(primary: 'https://pos.khaledjewels.com/', fallback: 'http://192.168.8.139');
      expect((a.activeApiBase, a.onFallback), ('https://pos.khaledjewels.com/api', false));

      final cut = make({'http://192.168.8.139'});
      await cut.load();
      expect((cut.activeApiBase, cut.onFallback), ('http://192.168.8.139/api', true), reason: 'the internet cut');
    });

    test('neither answering: the daily address kept, and said unreachable', () async {
      final a = make({});
      await a.save(primary: 'https://pos.khaledjewels.com', fallback: '');
      expect((a.activeApiBase, a.reachable), ('https://pos.khaledjewels.com/api', false));
    });

    test('a refused address is not saved', () async {
      final a = make({});
      expect(() => a.save(primary: 'http://pos.khaledjewels.com', fallback: ''), throwsArgumentError);
      expect(a.configured, isFalse);
    });

    test('kept on the device', () async {
      await make({}).save(primary: 'https://pos.khaledjewels.com', fallback: 'http://192.168.8.139');
      final again = make({});
      await again.load();
      expect((again.primary, again.fallback), ('https://pos.khaledjewels.com', 'http://192.168.8.139'));
    });

    test('not on the web, nor in a build that names its server: nothing to set', () {
      expect(ServerAddress(applies: false).configured, isTrue, reason: 'nothing asked where nothing applies');
    });
  });

  test('the app reads at the address the device set (Android)', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final previous = ServerAddress.instance;
    addTearDown(() => ServerAddress.instance = previous);
    ServerAddress.instance = ServerAddress(applies: true, reach: (_) async => true);
    await ServerAddress.instance.save(primary: 'https://pos.khaledjewels.com', fallback: '');
    expect(ApiService.resolvedBaseUrl, 'https://pos.khaledjewels.com/api');
  });

  testWidgets('the screen: the law said under the field, the addresses saved', (tester) async {
    final address = ServerAddress(applies: true, reach: (_) async => true);
    var saved = false;
    await tester.pumpWidget(MaterialApp(home: ServerAddressScreen(address: address, onSaved: () => saved = true)));
    await tester.enterText(find.byKey(const Key('server-primary')), 'http://pos.khaledjewels.com');
    await tester.tap(find.byKey(const Key('server-save')));
    await tester.pumpAndSettle();
    expect(find.text('بلا تشفير (http) يُسمح للعنوان الداخلي وحده؛ اكتب https://'), findsOneWidget);
    expect(saved, isFalse);

    await tester.enterText(find.byKey(const Key('server-primary')), 'https://pos.khaledjewels.com');
    await tester.enterText(find.byKey(const Key('server-fallback')), 'http://192.168.8.139');
    await tester.tap(find.byKey(const Key('server-save')));
    await tester.pumpAndSettle();
    expect(saved, isTrue);
    expect((address.primary, address.fallback), ('https://pos.khaledjewels.com', 'http://192.168.8.139'));
  });
}
