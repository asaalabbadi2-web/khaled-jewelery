import 'dart:convert';
import '../api_service.dart';
import '../models/inventory_models.dart';

/// Inventory Engine API client.
///
/// All methods throw [InventoryApiException] on non-2xx responses.
/// Callers should catch and display the [message] field.
class InventoryService {
  InventoryService(this._api);
  final ApiService _api;

  // ── Stock ─────────────────────────────────────────────────────────────────

  /// The stock screen's one reader (INV-1, ADR-086).
  Future<StockLocations> getLocations() async {
    final resp = await _api.authedGet('/inventory/locations');
    _check(resp, 'تعذّر تحميل المخزون');
    return StockLocations.fromJson(
      jsonDecode(resp.body) as Map<String, dynamic>,
    );
  }

  // ── Count Sessions ────────────────────────────────────────────────────────

  Future<List<CountSession>> listSessions({
    int? branchId,
    String? status,
  }) async {
    final params = <String, String>{};
    if (branchId != null) params['branch_id'] = '$branchId';
    if (status != null) params['status'] = status;

    final resp = await _api.authedGet('/inventory/count', queryParams: params);
    _check(resp, 'تعذّر تحميل جلسات الجرد');
    final list = jsonDecode(resp.body) as List;
    return list
        .map((e) => CountSession.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// A count of one location ([safeBoxId], a stock safe) or, null, of every
  /// stock location (ADR-045).
  Future<CountSession> openSession({
    int? safeBoxId,
    bool blindCount = true,
    String sessionType = 'periodic',
    String? notes,
  }) async {
    final resp = await _api.authedPost(
      '/inventory/count',
      body: jsonEncode({
        if (safeBoxId != null) 'safe_box_id': safeBoxId,
        'blind_count': blindCount,
        'session_type': sessionType,
        if (notes != null && notes.isNotEmpty) 'notes': notes,
      }),
    );
    _check(resp, 'تعذّر فتح جلسة الجرد');
    return CountSession.fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
  }

  Future<CountSession> getSession(int sessionId) async {
    final resp = await _api.authedGet('/inventory/count/$sessionId');
    _check(resp, 'تعذّر تحميل جلسة الجرد');
    return CountSession.fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
  }

  /// [categoryId] null is the «بلا تصنيف» line; [safeBoxId] is the line's
  /// location (required when the session counts every location).
  Future<CountLine> recordEntry({
    required int sessionId,
    required int? categoryId,
    required double karat,
    required double countedWeight,
    int? safeBoxId,
    String? weightSource,
  }) async {
    final resp = await _api.authedPut(
      '/inventory/count/$sessionId/entry',
      body: jsonEncode({
        'category_id': categoryId,
        'karat': karat,
        'counted_weight': countedWeight,
        if (safeBoxId != null) 'safe_box_id': safeBoxId,
        // where the weight came from (ADR-106): 'scale' or 'typed'
        if (weightSource != null) 'weight_source': weightSource,
      }),
    );
    _check(resp, 'تعذّر حفظ القراءة');
    return CountLine.fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
  }

  /// A bucket's stands and what each weighed, what is off them, and its line (ADR-114 س4):
  /// `{stands: [{id, code, name, tare_grams, reading}], loose, line}`.
  Future<Map<String, dynamic>> countStands(int sessionId, {required int safeBoxId, required int categoryId}) async {
    final resp = await _api.authedGet('/inventory/count/$sessionId/stands',
        queryParams: {'safe_box_id': '$safeBoxId', 'category_id': '$categoryId'});
    _check(resp, 'تعذّر تحميل الستاندات');
    return jsonDecode(resp.body) as Map<String, dynamic>;
  }

  /// A stand weighed -- or what is off the stands, [standId] null -- its empty weight off; the line its
  /// readings' sum. The bucket's stands again, as [countStands].
  Future<Map<String, dynamic>> readCountStand(
    int sessionId, {
    required int safeBoxId,
    required int categoryId,
    required int? standId,
    required double grossGrams,
    required String weightSource,
  }) async {
    final resp = await _api.authedPost(
      '/inventory/count/$sessionId/stand-readings',
      body: jsonEncode({
        'safe_box_id': safeBoxId,
        'category_id': categoryId,
        'stand_id': standId,
        'gross_grams': grossGrams,
        'weight_source': weightSource,
      }),
    );
    _check(resp, 'تعذّر حفظ وزن الستاند');
    return jsonDecode(resp.body) as Map<String, dynamic>;
  }

  Future<({CountSession session, int uncountedLines})> closeSession(
    int sessionId, {
    bool force = false,
    bool zeroUncounted = false,
    String? standsMissingReason,
  }) async {
    final Map<String, dynamic> body = {};
    if (force) body['force'] = true;
    if (zeroUncounted) body['zero_uncounted'] = true;
    // a stand of a bucket read in part, left unread with its reason (ADR-114 س4)
    if (standsMissingReason != null && standsMissingReason.trim().isNotEmpty) {
      body['stands_missing_reason'] = standsMissingReason.trim();
    }
    final resp = await _api.authedPost(
      '/inventory/count/$sessionId/close',
      body: body.isNotEmpty ? jsonEncode(body) : null,
    );
    _check(resp, 'تعذّر إغلاق الجلسة');
    final j = jsonDecode(resp.body) as Map<String, dynamic>;
    final warning = j['warning'] as String?;
    final uncounted = warning != null
        ? int.tryParse(RegExp(r'\d+').stringMatch(warning) ?? '0') ?? 0
        : 0;
    // The route answers a summary without the lines: the screen reviews the
    // full session (it showed «لا توجد أصناف مسجّلة» before approval).
    return (session: await getSession(sessionId), uncountedLines: uncounted);
  }

  Future<CountSession> cancelSession(int sessionId) async {
    final resp = await _api.authedPost('/inventory/count/$sessionId/cancel');
    _check(resp, 'تعذّر إلغاء الجلسة');
    return CountSession.fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
  }

  /// Sends a closed session back to counting, with its reason (رفض العدّ);
  /// the full session returns, its lines included.
  Future<CountSession> returnSession(int sessionId, String reason) async {
    final resp = await _api.authedPost(
      '/inventory/count/$sessionId/return',
      body: jsonEncode({'reason': reason}),
    );
    _check(resp, 'تعذّر رفض العدّ');
    return CountSession.fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
  }

  /// Approves the session; its differences are a posted entry in the books
  /// ([entryNumber] null: nothing differed).
  /// [reasonCode]: a periodic count's, the counter's choice; none for a classification or an opening count,
  /// approved with a confirm alone -- the server says their reason (the owner, 16 Dec 2026: «تعذر اعتماد الجرد ب
  /// other يتطلب ملاحظه توضيحية»: «OTHER» was sent for them, and it asks a note).
  Future<({CountSession session, String? entryNumber})> approveSession(
    int sessionId, {
    String? reasonCode,
    String note = '',
  }) async {
    final body = <String, dynamic>{if (reasonCode != null) 'reason_code': reasonCode};
    if (note.isNotEmpty) body['note'] = note;
    final resp = await _api.authedPost(
      '/inventory/count/$sessionId/approve',
      body: jsonEncode(body),
    );
    _check(resp, 'تعذّر اعتماد الجلسة');
    final j = jsonDecode(resp.body) as Map<String, dynamic>;
    final entry = j['entry'] as Map<String, dynamic>?;
    return (
      // The full session, its lines included -- the approval's message counts them.
      session: await getSession(sessionId),
      entryNumber: entry?['entry_number'] as String?,
    );
  }

  Future<List<AdjustmentReason>> getAdjustmentReasons() async {
    final resp = await _api.authedGet('/inventory/adjustment-reasons');
    _check(resp, 'تعذّر تحميل أسباب التسوية');
    final list = jsonDecode(resp.body) as List;
    return list
        .map((e) => AdjustmentReason.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  // ── Internal ──────────────────────────────────────────────────────────────

  void _check(dynamic resp, String context) {
    if (resp.statusCode >= 200 && resp.statusCode < 300) return;
    String detail = '';
    try {
      final j = jsonDecode(resp.body as String) as Map<String, dynamic>;
      detail = j['error'] as String? ?? '';
    } catch (_) {}
    throw InventoryApiException(
      '$context${detail.isNotEmpty ? ': $detail' : ''}',
      statusCode: resp.statusCode as int,
    );
  }
}

class InventoryApiException implements Exception {
  final String message;
  final int statusCode;
  const InventoryApiException(this.message, {required this.statusCode});
  @override
  String toString() => 'InventoryApiException($statusCode): $message';
}
