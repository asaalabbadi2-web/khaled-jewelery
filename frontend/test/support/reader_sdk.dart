// The reader app's reader, read by the maker's library (ADR-111), with its Android side mocked: the app made
// to read through it, and the reader's button and tags sent as the device sends them -- for a screen's test
// that its reads reach it (the owner, 7 Dec 2026: «القارئ لا يقرأ الشرايح في حسم المحاولة»).
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/reader_broadcast.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ReaderSdk {
  ReaderSdk() : broadcast = ReaderBroadcast(supported: true);

  final ReaderBroadcast broadcast;
  MockStreamHandlerEventSink? _sink;

  /// The library listened to, the reader opened; [ReaderBroadcast.instance] this reader until the test ends.
  Future<void> install(WidgetTester tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      const EventChannel('kj/reader/sdk'),
      MockStreamHandler.inline(onListen: (_, events) {
        _sink = events;
      }, onCancel: (_) {
        _sink = null;
      }),
    );
    messenger.setMockMethodCallHandler(const MethodChannel('kj/reader/sdk-control'), (_) async => true);
    final before = ReaderBroadcast.instance;
    ReaderBroadcast.instance = broadcast;
    addTearDown(() => ReaderBroadcast.instance = before);
    SharedPreferences.setMockInitialValues({});
    await broadcast.save(action: 'a', extra: 'b', on: false, sdk: true);
    _sink!.success({'state': 'open', 'maker': 'Seuic', 'power': 33, 'minPower': 5, 'maxPower': 33});
  }

  /// One press of the button over these tags, each with its signal; the nearest is the strongest.
  Future<void> press(WidgetTester tester, List<(String, int)> read) async {
    _sink!.success({'key': 'down', 'code': 249});
    _sink!.success({
      'tags': [for (final (v, rssi) in read) {'value': v, 'rssi': rssi}]
    });
    _sink!.success({'key': 'up', 'code': 249});
    await tester.pumpAndSettle();
  }
}
