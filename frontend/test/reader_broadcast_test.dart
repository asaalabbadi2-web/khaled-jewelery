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
import 'package:frontend/utils/bidi.dart';
import 'package:frontend/widgets/reader_capture.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _channel = EventChannel('kj/reader/broadcast');
const _sdkChannel = EventChannel('kj/reader/sdk');
const _control = MethodChannel('kj/reader/sdk-control');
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

/// The Android side of the maker's library (ADR-111 ب1): whether the app listens to it, and a sink to send
/// what the reader reads and its button by.
class _Sdk {
  bool listening = false;
  Map<Object?, Object?>? args;
  MockStreamHandlerEventSink? sink;
  String? refuse;

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      _sdkChannel,
      MockStreamHandler.inline(
        onListen: (args, events) {
          if (refuse != null) {
            events.error(code: refuse!, message: 'its own words: never shown');
            return;
          }
          listening = true;
          this.args = args0(args);
          sink = events;
        },
        onCancel: (_) {
          listening = false;
          sink = null;
        },
      ),
    );
  }

  static Map<Object?, Object?>? args0(Object? a) => a as Map<Object?, Object?>?;

  /// What the app asked the reader to do: a reading started at a power, per press.
  final List<Object?> starts = [];

  /// The screen's own readings (ب5): each start's power, and each stop.
  final List<Object?> latches = [];
  int stops = 0;

  void installControl() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_control, (call) async {
      if (call.method == 'start') starts.add((call.arguments as Map)['power']);
      if (call.method == 'latch') latches.add((call.arguments as Map)['power']);
      if (call.method == 'stop') stops++;
      return true;
    });
  }

  /// The driver saying the screen's reading ended by itself -- the reader's button pressed, the app left.
  void unlatched() => sink!.success({'latched': false});

  /// The driver's report on opening (ADR-111 ب4): its maker and power range are facts, as the reader says them.
  void opened({int power = 33, int minPower = 5, int maxPower = 33}) => sink!.success({
        'state': 'open',
        'maker': 'Seuic',
        'power': power,
        'minPower': minPower,
        'maxPower': maxPower,
        'region': 'ETSI',
        'firmware': 'R2000',
      });
  void button(String edge, [int code = 249]) => sink!.success({'key': edge, 'code': code});
  void tags(List<String> values) => sink!.success({
        'tags': [for (final v in values) {'value': v, 'rssi': -50}]
      });

  /// Tags with their signal: the nearer the tag, the stronger (less negative) its RSSI.
  void signals(List<(String, int)> read) => sink!.success({
        'tags': [for (final (v, rssi) in read) {'value': v, 'rssi': rssi}]
      });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Reader reader;
  late _Sdk sdk;
  late ReaderBroadcast broadcast;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    reader = _Reader();
    sdk = _Sdk();
    broadcast = ReaderBroadcast(supported: true);
  });

  // The Android side, mocked inside the test itself: its sink then answers in the test's own time.
  Future<void> android(WidgetTester tester) async {
    reader.install();
    sdk.install();
    sdk.installControl();
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1600); // the card holds two power choices (ADR-111 ب3)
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

  // ── the maker's library (ADR-111 ب1): the reader opened by the app, its button and its tags ──────────

  testWidgets("the maker's library: chosen on the reader, kept on it, and the broadcast not heard with it",
      (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'scannerdata', on: true);
    await open(tester);
    expect(reader.listening, isNotNull);
    await tester.tap(find.byKey(const Key('reader-sdk-on')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('reader-broadcast-save')));
    await tester.pumpAndSettle();
    expect(sdk.listening, isTrue);
    expect(reader.listening, isNull, reason: 'one source at a time');
    expect(said(tester, 'reader-broadcast-state'), 'يفتح القارئ…');
    sdk.opened();
    await tester.pumpAndSettle();
    expect(said(tester, 'reader-broadcast-state'), 'القارئ مفتوح · القوة ${isolateLatin('33 dBm')} · ضغطات الزر 0 · قراءات 0');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('reader_sdk_on'), isTrue);

    final again = ReaderBroadcast(supported: true);
    await again.load();
    expect(again.sdk, isTrue, reason: 'kept on the device');
  });

  testWidgets("its tags read as the broadcast's are -- through the one reading -- and its button counted",
      (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'scannerdata', on: false, sdk: true);
    await open(tester);
    sdk.opened();
    sdk.button('down');
    sdk.tags([_tag, _other]);
    sdk.tags([_tag]);
    sdk.button('up');
    await tester.pumpAndSettle();
    expect((said(tester, 'reader-reads'), said(tester, 'reader-unique')), ('3', '2'));
    expect(said(tester, 'reader-broadcast-state'), 'القارئ مفتوح · القوة ${isolateLatin('33 dBm')} · ضغطات الزر 1 · قراءات 3');
  });

  testWidgets("its tags go to the screen shown alone, as the broadcast's do", (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'scannerdata', on: false, sdk: true);
    final under = <String>[], over = <String>[];
    late BuildContext root;
    final below = ReaderCapture(onEvents: (e) => under.addAll(e.map((x) => x.value!)));
    final above = ReaderCapture(onEvents: (e) => over.addAll(e.map((x) => x.value!)));
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      root = context;
      below.hearBroadcast(context, broadcast: broadcast);
      return const Text('below');
    })));
    Navigator.of(root).push(MaterialPageRoute<void>(builder: (context) {
      above.hearBroadcast(context, broadcast: broadcast);
      return const Text('above');
    }));
    await tester.pumpAndSettle();
    sdk.tags([_tag]);
    await tester.pump();
    expect(under, isEmpty, reason: 'the screen under it hears nothing');
    expect(over, [_tag]);
    above.dispose();
    below.dispose();
  });

  testWidgets('a device without the library, or a reader not opened, is said in words', (tester) async {
    await android(tester);
    sdk.refuse = 'sdk_missing';
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true);
    await open(tester);
    expect(said(tester, 'reader-broadcast-state'), 'لا يسمع: هذا الجهاز لا يحمل مكتبة قارئ يعرفها التطبيق');

    sdk.refuse = 'open_failed';
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true);
    await tester.pump();
    expect(said(tester, 'reader-broadcast-state'), 'لا يسمع: لم يُفتح القارئ — أغلق تطبيق القارئ الأصلي وأعد المحاولة');
  });

  testWidgets('the library opens the reader at the power this device set, and says what it reads with',
      (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true);
    await open(tester);
    expect(sdk.args, {'power': 33}, reason: 'full power unless the device says otherwise');
    await tester.tap(find.byKey(const Key('reader-sdk-power-15')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('reader-broadcast-save')));
    await tester.pumpAndSettle();
    expect(sdk.args, {'power': 15}, reason: 'opened again at the power chosen');
    sdk.opened(power: 15);
    await tester.pumpAndSettle();
    expect(said(tester, 'reader-broadcast-state'),
        'القارئ مفتوح · القوة ${isolateLatin('15 dBm')} · ضغطات الزر 0 · قراءات 0',
        reason: 'the power the reader reports, not the one asked');
    expect(said(tester, 'reader-sdk-facts'), isolateLatin('Seuic · ETSI · R2000'), reason: 'the maker, as reported');
    final again = ReaderBroadcast(supported: true);
    await again.load();
    expect(again.power, 15, reason: 'kept on the device');
  });

  testWidgets("reads that are not our tags -- another maker's chips near the reader -- are counted apart",
      (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true);
    await open(tester);
    sdk.opened();
    sdk.button('down');
    sdk.tags([_tag, 'E28011700000020A1B2C3D4E', 'E28011700000020A1B2C3D4F']);
    await tester.pumpAndSettle();
    expect(said(tester, 'reader-reads'), '1', reason: 'the screen reads ours alone');
    expect(said(tester, 'reader-broadcast-state'),
        'القارئ مفتوح · القوة ${isolateLatin('33 dBm')} · ضغطات الزر 1 · قراءات 3 · ليست من بطاقاتنا 2');
  });

  // ── b3: the button reads for the screen shown, at the power of its use ──────────────────────────────

  testWidgets('the button reads for the screen shown alone, at the power of its use -- none shown, none read',
      (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true, power: 33, onePower: 15);
    late BuildContext root;
    final piece = ReaderCapture(onEvents: (_) {});
    final count = ReaderCapture(onEvents: (_) {});
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      root = context;
      return const Text('no reader here');
    })));
    sdk.opened();
    sdk.button('down');
    sdk.button('up');
    await tester.pumpAndSettle();
    expect(sdk.starts, isEmpty, reason: 'no reader screen shown: the reader does not read');

    Navigator.of(root).push(MaterialPageRoute<void>(builder: (context) {
      piece.hearBroadcast(context, broadcast: broadcast);
      return const Text('one piece');
    }));
    await tester.pumpAndSettle();
    sdk.button('down');
    await tester.pumpAndSettle();
    expect(sdk.starts, [15], reason: 'one piece: near, not the next showcase');

    Navigator.of(tester.element(find.text('one piece'))).push(MaterialPageRoute<void>(builder: (context) {
      count.hearBroadcast(context, broadcast: broadcast, use: ReaderUse.count);
      return const Text('a count');
    }));
    await tester.pumpAndSettle();
    sdk.button('down');
    await tester.pumpAndSettle();
    expect(sdk.starts, [15, 33], reason: 'a count: full');
    count.dispose();
    piece.dispose();
  });

  // ب5 (the owner, 15 Dec 2026: «زر جرد في الجرد بالمسح للقراءة دون ضغط الزر كما هو الحال في تطبيق القارئ»)
  testWidgets("a count starts a reading itself, the button not held, at a count's power -- its tags taken, "
      'then stopped', (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true, power: 25, onePower: 10);
    final heard = <String>[];
    final count = ReaderCapture(onEvents: (e) => heard.addAll(e.map((x) => x.value!)));
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      count.hearBroadcast(context, broadcast: broadcast, use: ReaderUse.count);
      return const Text('a count');
    })));
    expect(broadcast.canLatch, isFalse, reason: 'the reader not opened yet: nothing to start');
    sdk.opened();
    await tester.pumpAndSettle();
    expect(broadcast.canLatch, isTrue);
    expect(await broadcast.startReading(), isTrue);
    expect(sdk.latches, [25], reason: "a count's power");
    expect(broadcast.latched, isTrue, reason: 'the button not held');
    sdk.tags([_tag, _other]);
    await tester.pumpAndSettle();
    expect(heard, [_tag, _other], reason: 'every tag, as a held press of a count takes them');
    await broadcast.stopReading();
    expect((sdk.stops, broadcast.latched), (1, false));
    count.dispose();
  });

  testWidgets('one piece, or a reader not opened by the app, starts no reading of its own', (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true);
    final piece = ReaderCapture(onEvents: (_) {});
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      piece.hearBroadcast(context, broadcast: broadcast);
      return const Text('one piece');
    })));
    sdk.opened();
    await tester.pumpAndSettle();
    expect((broadcast.canLatch, await broadcast.startReading()), (false, false),
        reason: 'one piece takes the nearest tag of a press: a reading left on has no nearest');
    expect(sdk.latches, isEmpty);
    piece.dispose();

    final typed = ReaderBroadcast(supported: true);
    await typed.save(action: 'a', extra: 'b', on: true);
    final count = ReaderCapture(onEvents: (_) {});
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      count.hearBroadcast(context, broadcast: typed, use: ReaderUse.count);
      return const Text('a count');
    })));
    expect((typed.canLatch, await typed.startReading()), (false, false),
        reason: "the broadcast or the field: the reader's own app reads, its button alone");
    count.dispose();
  });

  testWidgets("it ends by itself: after its most, at the reader's button, another screen shown, the count left",
      (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true);
    late BuildContext root;
    final heard = <String>[];
    final pieceHeard = <String>[];
    final count = ReaderCapture(onEvents: (e) => heard.addAll(e.map((x) => x.value!)));
    final piece = ReaderCapture(onEvents: (e) => pieceHeard.addAll(e.map((x) => x.value!)));
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      root = context;
      count.hearBroadcast(context, broadcast: broadcast, use: ReaderUse.count);
      return const Text('a count');
    })));
    sdk.opened();
    await tester.pumpAndSettle();

    await broadcast.startReading();
    await tester.pump(ReaderBroadcast.latchMost - const Duration(seconds: 1));
    expect(broadcast.latched, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect((broadcast.latched, sdk.stops), (false, 1), reason: 'a reading left on spends the battery: it ends');

    await broadcast.startReading();
    sdk.unlatched();                              // the reader's button pressed: the driver ended it
    sdk.button('down');
    await tester.pumpAndSettle();
    expect(broadcast.latched, isFalse);
    expect(sdk.starts, [33], reason: 'the button then reads as it always does');
    sdk.button('up');
    await tester.pump(ReaderBroadcast.latchMost);
    expect(sdk.stops, 1, reason: 'its end-by-time gone with it: nothing stopped twice');

    await broadcast.startReading();
    Navigator.of(root).push(MaterialPageRoute<void>(builder: (context) {
      piece.hearBroadcast(context, broadcast: broadcast);
      return const Text('one piece');
    }));
    await tester.pumpAndSettle();
    sdk.tags([_tag]);
    await tester.pumpAndSettle();
    expect((broadcast.latched, sdk.stops), (false, 2), reason: "another screen shown: the count's reading ends");
    expect(pieceHeard, isEmpty, reason: "the count's tags are no piece");
    Navigator.of(tester.element(find.text('one piece'))).pop();
    await tester.pumpAndSettle();
    piece.dispose();

    await broadcast.startReading();
    count.dispose();                              // the count left
    expect((broadcast.latched, sdk.stops), (false, 3));
  });

  // ب6 (the owner, 15 Dec 2026: «القراءة عن طريق FOCUS هل لا زال هناك تأثير لها شكلًا ومضمونًا؟»)
  testWidgets("read through the library, «فحص القارئ» shows nothing of the field's: no field, no F12, no "
      'separator -- the broadcast, all of it', (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true);
    await open(tester);
    sdk.opened();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-field')), findsNothing, reason: 'nothing is typed: no field to press in');
    expect(find.byKey(const Key('reader-button')), findsNothing);
    expect(find.byKey(const Key('reader-separator')), findsNothing);
    expect(said(tester, 'reader-how'), startsWith('وجّه القارئ إلى البطاقات واضغط زرّه'));
    expect(find.byKey(const Key('reader-unique')), findsOneWidget, reason: 'what the reader read is still counted');

    await broadcast.save(action: 'a', extra: 'b', on: true);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-field')), findsOneWidget, reason: "the broadcast's reader may type too");
    expect(find.byKey(const Key('reader-button')), findsOneWidget);
    expect(said(tester, 'reader-how'), startsWith('اضغط في الحقل'));
  });

  testWidgets("the two powers -- a count's and one piece's -- chosen on the reader and kept", (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true);
    await open(tester);
    expect((broadcast.power, broadcast.onePower), (33, 10), reason: 'full for a count, nearest for one piece');
    await tester.tap(find.byKey(const Key('reader-sdk-power-25')));
    await tester.tap(find.byKey(const Key('reader-sdk-one-power-25')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('reader-broadcast-save')));
    await tester.pumpAndSettle();
    final again = ReaderBroadcast(supported: true);
    await again.load();
    expect((again.power, again.onePower), (25, 25), reason: 'kept on the device');
  });

  testWidgets('one piece takes the nearest tag of a press -- the strongest signal -- and a count takes all',
      (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true);
    late BuildContext root;
    final pieceHeard = <String>[], countHeard = <String>[];
    final piece = ReaderCapture(onEvents: (e) => pieceHeard.addAll(e.map((x) => x.value!)));
    final count = ReaderCapture(onEvents: (e) => countHeard.addAll(e.map((x) => x.value!)));
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      root = context;
      piece.hearBroadcast(context, broadcast: broadcast);
      return const Text('one piece');
    })));
    sdk.opened();

    // the owner's showcase (5 Dec 2026): one tag 5 cm from the reader, the others 50 cm away
    sdk.button('down');
    sdk.signals([(_tag, -58), (_other, -24), ('E28011700000020A1B2C3D4E', -10)]);
    sdk.signals([(_tag, -55)]);
    await tester.pumpAndSettle();
    expect(pieceHeard, isEmpty, reason: 'nothing taken while the button is held');
    sdk.button('up');
    await tester.pumpAndSettle();
    expect(pieceHeard, [_other], reason: 'the nearest of ours; a chip not ours never wins');
    sdk.signals([(_tag, -20)]);
    await tester.pumpAndSettle();
    expect(pieceHeard, [_other], reason: 'a tag arriving after the press is not a second piece');

    Navigator.of(root).push(MaterialPageRoute<void>(builder: (context) {
      count.hearBroadcast(context, broadcast: broadcast, use: ReaderUse.count);
      return const Text('a count');
    }));
    await tester.pumpAndSettle();
    sdk.button('down');
    sdk.signals([(_tag, -58), (_other, -24)]);
    await tester.pumpAndSettle();
    expect(countHeard, [_tag, _other], reason: 'a count takes every tag, as it comes');
    sdk.button('up');
    count.dispose();
    piece.dispose();
  });

  testWidgets("another maker's reader: only the powers it can read at are offered, and a power above its range "
      'reads at its most', (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true, power: 33, onePower: 10);
    await open(tester);
    sdk.opened(power: 30, minPower: 12, maxPower: 30);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-sdk-power-33')), findsNothing, reason: 'beyond its range: not offered');
    expect(find.byKey(const Key('reader-sdk-power-10')), findsNothing, reason: 'below its range: not offered');
    expect(find.byKey(const Key('reader-sdk-power-25')), findsOneWidget);
    expect((broadcast.powerFor(ReaderUse.count), broadcast.powerFor(ReaderUse.one)), (30, 12),
        reason: 'the power asked, held within what the reader can do');
  });

  // The shop, 5 Dec 2026: asked the instant the module opened, the region came back FCC, ETSI, then CHINA1 --
  // the module still restoring its saved settings. The driver says it once the module has settled.
  testWidgets("the region and module said when the reader has settled, after it opened", (tester) async {
    await android(tester);
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true);
    await open(tester);
    sdk.sink!.success({'state': 'open', 'maker': 'Seuic', 'power': 33, 'minPower': 5, 'maxPower': 33});
    await tester.pumpAndSettle();
    expect(said(tester, 'reader-sdk-facts'), isolateLatin('Seuic'), reason: 'the maker at once');
    sdk.sink!.success({'facts': {'region': 'ETSI', 'firmware': '5.26.04.218'}});
    await tester.pumpAndSettle();
    expect(said(tester, 'reader-sdk-facts'), isolateLatin('Seuic · ETSI · 5.26.04.218'));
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
