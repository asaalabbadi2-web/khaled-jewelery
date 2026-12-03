// The reader app, stage م1 (the owner, 3 Dec 2026: «نريد تطبيق خاص بالقارئ»): on the reader itself, its send
// mode Broadcast is heard -- each value a broadcast, not typed into a field. The Android side
// (MainActivity.kt) passes on every broadcast of the action the device's settings name; here, with that
// side mocked: its value is read by the one reading (ReaderCapture) as what is typed is -- tags and printed
// codes, several at once -- by the screen shown alone, a screen under another or under a dialog hearing
// nothing; the settings are kept on the device and say what came, the extras of a broadcast with no value
// among them; off Android there is nothing to set.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/screens/reader_check_screen.dart';
import 'package:frontend/services/reader_broadcast.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:frontend/widgets/reader_capture.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _channel = EventChannel('kj/reader/broadcast');
const _tag = '4B4A00010000000000999960';
const _other = '4B4A00010000000000999961';

class _Api extends ApiService {
  @override
  Future<Map<String, dynamic>> pieceByTag(String value) async =>
      {'piece': {'item_code': 'KJ-999960'}, 'location': {'name': 'المعرض'}};

  @override
  Future<Map<String, dynamic>> lookupPiece(String code) async =>
      {'piece': {'item_code': code}, 'location': {'name': 'المعرض'}};
}

/// The Android side: what the app asked to listen to, and a sink to send the reader's broadcasts by.
class _Reader {
  Map<Object?, Object?>? listening;
  MockStreamHandlerEventSink? sink;
  String? refuse;

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      _channel,
      MockStreamHandler.inline(
        onListen: (args, events) {
          if (refuse != null) {
            events.error(code: 'no_action', message: refuse);
            return;
          }
          listening = args as Map<Object?, Object?>?;
          sink = events;
        },
        onCancel: (_) {
          listening = null;
          sink = null;
        },
      ),
    );
  }

  void send(String? value, {List<String> keys = const ['scannerdata']}) =>
      sink!.success({'value': value, 'keys': keys});
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Reader reader;
  late ReaderBroadcast broadcast;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    reader = _Reader();
    broadcast = ReaderBroadcast(supported: true);
  });

  // The Android side, mocked inside the test itself: its sink then answers in the test's own time.
  Future<void> android(WidgetTester tester) async => reader.install();

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: LightTheme.theme,
      home: ReaderCheckScreen(api: _Api(), elapsed: () => 0, broadcast: broadcast),
    ));
    await tester.pumpAndSettle();
  }

  String said(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key(key))).data!;

  testWidgets('set on the reader: kept on the device, listened to with its action and extra', (tester) async {
    await android(tester);
    await open(tester);
    expect(find.byKey(const Key('reader-broadcast')), findsOneWidget);
    expect(said(tester, 'reader-broadcast-state'), 'متوقف: يُقرأ من الحقل');
    await tester.enterText(find.byKey(const Key('reader-broadcast-action')), 'com.seuic.uhf.data');
    await tester.enterText(find.byKey(const Key('reader-broadcast-extra')), 'epc');
    await tester.tap(find.byKey(const Key('reader-broadcast-on')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('reader-broadcast-save')));
    await tester.pumpAndSettle();
    expect(reader.listening, {'action': 'com.seuic.uhf.data', 'extra': 'epc'});
    final prefs = await SharedPreferences.getInstance();
    expect((prefs.getString('reader_broadcast_action'), prefs.getString('reader_broadcast_extra'),
        prefs.getBool('reader_broadcast_on')), ('com.seuic.uhf.data', 'epc', true));
    expect(said(tester, 'reader-broadcast-state'), 'يسمع… لم تصل رسالة بعد');

    final again = ReaderBroadcast(supported: true);
    await again.load();
    expect((again.action, again.extra, again.on), ('com.seuic.uhf.data', 'epc', true), reason: 'kept on the device');
  });

  testWidgets('each broadcast read as what is typed is: several at once, a printed code, nothing else',
      (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'scannerdata', on: true);
    await open(tester);
    reader.send('$_tag\n$_other');
    reader.send('KJ-000004');
    reader.send('not a value');
    await tester.pumpAndSettle();
    expect((said(tester, 'reader-reads'), said(tester, 'reader-unique')), ('3', '3'));
    expect(said(tester, 'reader-broadcast-state'), 'وصلت 3 رسالة · حقولها: scannerdata');
  });

  testWidgets('a broadcast with no value in the extra named says the extras it held', (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'wrong', on: true);
    await open(tester);
    reader.send(null, keys: ['barcode_string', 'length']);
    await tester.pumpAndSettle();
    expect(said(tester, 'reader-reads'), '0');
    expect(said(tester, 'reader-broadcast-state'), 'وصلت 1 رسالة · حقولها: barcode_string، length');
  });

  testWidgets('the platform refusing is said', (tester) async {
    await android(tester);
    reader.refuse = 'the reader\'s broadcast action is not set';   // its own words: never shown
    await broadcast.save(action: 'a', extra: 'b', on: true);
    await open(tester);
    expect(said(tester, 'reader-broadcast-state'), 'لا يسمع: اكتب اسم الإجراء كما في إعداد القارئ');
  });

  testWidgets('the screen shown hears it alone: not one under another, not one under a dialog', (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'scannerdata', on: true);
    final under = <String>[], over = <String>[];
    late BuildContext root;
    final below = ReaderCapture(onEvents: (e) => under.addAll(e.map((x) => x.value!)));
    final above = ReaderCapture(onEvents: (e) => over.addAll(e.map((x) => x.value!)));
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      root = context;
      below.hearBroadcast(context, broadcast: broadcast);
      return const Text('below');
    })));
    reader.send(_tag);
    await tester.pump();
    expect(under, [_tag]);

    Navigator.of(root).push(MaterialPageRoute<void>(builder: (context) {
      above.hearBroadcast(context, broadcast: broadcast);
      return const Text('above');
    }));
    await tester.pumpAndSettle();
    reader.send(_other);
    await tester.pump();
    expect(under, [_tag], reason: 'the screen under it hears nothing');
    expect(over, [_other], reason: 'the screen on top');

    showDialog<void>(context: tester.element(find.text('above')), builder: (_) => const Text('dialog'));
    await tester.pumpAndSettle();
    reader.send(_tag);
    await tester.pump();
    expect(under, [_tag], reason: 'under a dialog: no one');
    expect(over, [_other], reason: 'under a dialog: no one');

    Navigator.of(tester.element(find.text('dialog'))).pop();
    await tester.pumpAndSettle();
    Navigator.of(root).pop();
    await tester.pumpAndSettle();
    above.dispose();
    reader.send(_other);
    await tester.pump();
    expect(under, [_tag, _other], reason: 'shown again: it hears again');
    expect(broadcast.hearers, 1, reason: 'a reading let go is no longer a hearer');
    below.dispose();
    expect(broadcast.hearers, 0);
  });

  testWidgets('off Android: nothing to set, nothing listened to', (tester) async {
    await android(tester);
    broadcast = ReaderBroadcast(supported: false);
    await broadcast.save(action: 'a', extra: 'b', on: true);
    await open(tester);
    expect(find.byKey(const Key('reader-broadcast')), findsNothing);
    expect(reader.listening, isNull);
  });
}
