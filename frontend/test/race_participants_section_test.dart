// Who the performance race shows, and to whom (ADR-113; the owner, 7 Dec 2026: «اريد لشخص ان يدخل في سباق الاداء
// ولكن لا يظهر الا لمن يختاره المسؤول ان يظهر له»). In the race's settings, «المشاركون»: each active employee
// visible, hidden or out of the race; hidden asks who sees them and says it; each choice saved as it is made.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/widgets/race_participants_section.dart';

class _Api extends ApiService {
  final List<Map<String, dynamic>> saved = [];

  @override
  Future<Map<String, dynamic>> getRaceParticipants() async => {
        'participants': [
          {'employee_id': 1, 'name': 'أحمد', 'mode': 'visible', 'viewers': <int>[]},
          {'employee_id': 2, 'name': 'سعد', 'mode': 'hidden', 'viewers': [11]},
        ],
        'users': [
          {'id': 10, 'name': 'المالك', 'username': 'saleh'},
          {'id': 11, 'name': 'المدير', 'username': 'mgr'},
        ],
      };

  @override
  Future<Map<String, dynamic>> saveRaceParticipant(int employeeId,
      {required String mode, List<int> viewers = const []}) async {
    saved.add({'employee_id': employeeId, 'mode': mode, 'viewers': viewers});
    return {'employee_id': employeeId, 'mode': mode, 'viewers': viewers};
  }
}

void main() {
  Future<_Api> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = _Api();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: RaceParticipantsSection(api: api)))));
    await tester.pumpAndSettle();
    return api;
  }

  testWidgets('each employee with their place, and a hidden one says who sees them', (tester) async {
    await open(tester);
    expect(find.text('أحمد'), findsOneWidget);
    expect(find.text('سعد'), findsOneWidget);
    expect(find.text('يراه: المدير'), findsOneWidget);
  });

  testWidgets('hidden asks who sees them, and saves the choice', (tester) async {
    final api = await open(tester);
    await tester.tap(find.byKey(const Key('race-mode-1-hidden')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('race-viewer-10')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('race-viewers-save')));
    await tester.pumpAndSettle();
    expect(api.saved.single, {'employee_id': 1, 'mode': 'hidden', 'viewers': [10]});
    expect(find.text('يراه: المالك'), findsOneWidget);
  });

  testWidgets('out of the race is saved at once, with no list kept', (tester) async {
    final api = await open(tester);
    await tester.tap(find.byKey(const Key('race-mode-2-out')));
    await tester.pumpAndSettle();
    expect(api.saved.single, {'employee_id': 2, 'mode': 'out', 'viewers': <int>[]});
    expect(find.text('يراه: المدير'), findsNothing);
  });

  testWidgets('hidden cancelled: nothing saved, the place unchanged', (tester) async {
    final api = await open(tester);
    await tester.tap(find.byKey(const Key('race-mode-1-hidden')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('race-viewers-cancel')));
    await tester.pumpAndSettle();
    expect(api.saved, isEmpty);
  });
}
