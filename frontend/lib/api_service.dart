import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        ValueNotifier,
        debugPrint,
        defaultTargetPlatform,
        kDebugMode,
        kIsWeb;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'models/app_user_model.dart';
import 'models/attendance_model.dart';
import 'models/employee_model.dart';
import 'models/payroll_model.dart';
import 'models/safe_box_model.dart';
import 'services/server_address.dart';

const String _envApiBaseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: '',
);

String _resolveApiBaseUrl() {
  String trimTrailingSlash(String value) {
    var v = value.trim();
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    return v;
  }

  if (_envApiBaseUrl.isNotEmpty) {
    final configured = trimTrailingSlash(_envApiBaseUrl);
    if (kIsWeb) {
      // Support relative base URLs for web deployments (e.g. /api behind nginx).
      // Docker builds often pass API_BASE_URL=/api.
      final isAbsolute =
          configured.startsWith('http://') || configured.startsWith('https://');
      if (isAbsolute) return configured;

      final origin = Uri.base.origin;
      if (configured.startsWith('/')) {
        return trimTrailingSlash('$origin$configured');
      }
      // Relative path without leading slash.
      return trimTrailingSlash('$origin/$configured');
    }

    return configured;
  }

  if (kIsWeb) {
    // Web builds may be deployed behind a reverse proxy where the backend is
    // reachable via the same origin (e.g. https://example.com/api).
    // In dev/LAN setups, the frontend is often served from :<random_port>
    // while the backend runs on :8001.
    final base = Uri.base;
    final rawHost = base.host;

    // On Flutter web dev servers the URL can sometimes be opened as
    // http://0.0.0.0:<port>/ which is not a routable destination host.
    // Also, some environments resolve `localhost` to IPv6 ::1 while the
    // backend binds IPv4 only; using 127.0.0.1 avoids that class of issues.
    final host =
        (rawHost.isEmpty || rawHost == '0.0.0.0' || rawHost == 'localhost')
        ? '127.0.0.1'
        : rawHost;

    final scheme = base.scheme.isNotEmpty ? base.scheme : 'http';
    final port = base.hasPort ? base.port : 0;

    final isDefaultHttp = scheme == 'http' && (port == 0 || port == 80);
    final isDefaultHttps = scheme == 'https' && (port == 0 || port == 443);
    final isDefaultPort = isDefaultHttp || isDefaultHttps;

    // If we're on a default port (80/443), assume production-style same-origin.
    if (isDefaultPort) {
      return '$scheme://$host/api';
    }

    // Otherwise, prefer the historical dev convention (backend on :8001).
    return '$scheme://$host:8001/api';
  }

  // The reader app on production (م4أ): the address set on this device, the one that answers (ServerAddress).
  final onDevice = ServerAddress.instance.activeApiBase;
  if (onDevice != null) return onDevice;

  if (defaultTargetPlatform == TargetPlatform.android) {
    // عندما نعمل من داخل محاكي أندرويد نحتاج 10.0.2.2 للإشارة إلى جهاز التطوير
    return 'http://10.0.2.2:8001/api';
  }

  return 'http://127.0.0.1:8001/api';
}

/// One karat line of a melting or renewal (ADR-050).
/// A melting or renewal line; [categoryId] is the category it leaves the
/// showroom from (melting) or joins it in (renewal) -- ت3. [stonesByValue]:
/// a renewal's stones sold by their value, not counted as gold (ت6ب).
typedef MeltingRenewalLine = ({
  int karat,
  double goldWeight,
  double stonesWeight,
  int? categoryId,
  bool stonesByValue,
});

class ApiException implements Exception {
  final int statusCode;
  final String code;
  final String message;
  final Map<String, dynamic> details;

  const ApiException({
    required this.statusCode,
    required this.code,
    required this.message,
    this.details = const {},
  });

  /// A failure the client itself words (no reply to read the code from):
  /// shown as [message], never as «Exception: ...» (ADR-049).
  ApiException.text(
    Object? message, {
    this.statusCode = 0,
    this.code = 'client_error',
  }) : message = '${message ?? ''}',
       details = const {};

  @override
  String toString() => message;
}

/// A sign-in the server answered and refused, with its own reason (the owner,
/// 10 Oct 2026): [code] is the server's `error` ('invalid_credentials',
/// 'rate_limited', 'inactive_account', 'otp_required', 'otp_invalid'), [message]
/// its Arabic words. The screen says it as it is -- it no longer calls every
/// refusal a wrong password.
class LoginRefused implements Exception {
  final int status;
  final String code;
  final String message;

  const LoginRefused({required this.status, required this.code, required this.message});

  @override
  String toString() => message;
}

class ApiAuthException implements Exception {
  final String? code;
  final String message;

  ApiAuthException(this.message, {this.code});

  @override
  String toString() => message;
}

class ApiService {
  /// When set, the app should force a logout and return to login.
  /// Used to avoid infinite refresh loops when the server rejects refresh.
  static final ValueNotifier<ApiAuthException?> authInvalidation =
      ValueNotifier<ApiAuthException?>(null);

  final String _baseUrl;

  Future<String>? _refreshInFlight;

  ApiService({String? baseUrl}) : _baseUrl = baseUrl ?? _resolveApiBaseUrl();

  /// Exposes the resolved API base URL for use outside of [ApiService]
  /// (e.g. building temporary PDF upload URLs in utility functions).
  static String get resolvedBaseUrl => _resolveApiBaseUrl();

  int? _decodeJwtExpSeconds(String token) {
    try {
      final parts = token.split('.');
      if (parts.length < 2) return null;
      final normalized = base64Url.normalize(parts[1]);
      final payload = json.decode(utf8.decode(base64Url.decode(normalized)));
      if (payload is Map<String, dynamic>) {
        final exp = payload['exp'];
        if (exp is int) return exp;
        if (exp is num) return exp.toInt();
      }
    } catch (_) {
      // ignore
    }
    return null;
  }

  bool _isJwtExpiringSoon(
    String token, {
    Duration leeway = const Duration(seconds: 60),
  }) {
    final exp = _decodeJwtExpSeconds(token);
    if (exp == null) return false;
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return exp <= (nowSeconds + leeway.inSeconds);
  }

  Future<String> _refreshAccessTokenFromStorage() async {
    // Coalesce concurrent refreshes to a single in-flight Future.
    final existing = _refreshInFlight;
    if (existing != null) return existing;

    final Future<String> future = (() async {
      final prefs = await SharedPreferences.getInstance();

      // Support legacy / prefixed keys that may exist in production (e.g. "flutter.refresh_token").
      final refreshToken =
          prefs.getString('refresh_token') ??
          prefs.getString('flutter.refresh_token') ??
          prefs.getString('refreshToken');

      if (refreshToken == null || refreshToken.isEmpty) {
        // No refresh token available -> force re-login.
        await prefs.remove('jwt_token');
        await prefs.remove('flutter.jwt_token');
        await prefs.remove('auth_token');
        await prefs.remove('flutter.auth_token');
        await prefs.remove('refresh_token');
        await prefs.remove('flutter.refresh_token');
        await prefs.remove('auth_current_user');
        final err = ApiAuthException(
          'لا توجد جلسة صالحة. الرجاء تسجيل الدخول مرة أخرى',
          code: 'authentication_required',
        );
        ApiService.authInvalidation.value = err;
        throw err;
      }

      try {
        final refreshed = await refreshAccessToken(refreshToken);
        final newAccess = refreshed['token']?.toString();
        final newRefresh = refreshed['refresh_token']?.toString();

        if (newAccess == null || newAccess.isEmpty) {
          throw ApiAuthException('فشل تحديث الجلسة');
        }

        // Persist under both canonical and prefixed keys to migrate older installs.
        await prefs.setString('jwt_token', newAccess);
        await prefs.setString('flutter.jwt_token', newAccess);
        if (newRefresh != null && newRefresh.isNotEmpty) {
          await prefs.setString('refresh_token', newRefresh);
          await prefs.setString('flutter.refresh_token', newRefresh);
        }
        return newAccess;
      } on ApiAuthException catch (e) {
        // Break infinite refresh loops: if refresh is rejected, clear stored session.
        final code = (e.code ?? '').toLowerCase();
        final fatal =
            code == 'session_expired' ||
            code == 'invalid_refresh' ||
            code == 'refresh_expired' ||
            code == 'authentication_required';

        if (fatal) {
          await prefs.remove('jwt_token');
          await prefs.remove('flutter.jwt_token');
          await prefs.remove('auth_token');
          await prefs.remove('flutter.auth_token');
          await prefs.remove('refresh_token');
          await prefs.remove('flutter.refresh_token');
          await prefs.remove('auth_current_user');
          ApiService.authInvalidation.value = e;
        }
        rethrow;
      }
    })();

    _refreshInFlight = future;
    try {
      return await future;
    } finally {
      _refreshInFlight = null;
    }
  }

  Future<http.Response> _authedGet(
    Uri uri, {
    Map<String, String>? headers,
    ApiCancelToken? cancel,
  }) async {
    final get = cancel?._client.get ?? http.get;
    var token = await _requireAuthToken();
    var response = await get(
      uri,
      headers: {
        ..._jsonHeaders(token: token),
        ...?headers,
      },
    );
    if (response.statusCode == 401) {
      token = await _refreshAccessTokenFromStorage();
      response = await get(
        uri,
        headers: {
          ..._jsonHeaders(token: token),
          ...?headers,
        },
      );
    }
    return response;
  }

  Future<http.Response> _authedDelete(
    Uri uri, {
    Map<String, String>? headers,
  }) async {
    var token = await _requireAuthToken();
    var response = await http.delete(
      uri,
      headers: {
        ..._jsonHeaders(token: token),
        ...?headers,
      },
    );
    if (response.statusCode == 401) {
      token = await _refreshAccessTokenFromStorage();
      response = await http.delete(
        uri,
        headers: {
          ..._jsonHeaders(token: token),
          ...?headers,
        },
      );
    }
    return response;
  }

  Future<http.Response> _authedPost(
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
  }) async {
    var token = await _requireAuthToken();
    var response = await http.post(
      uri,
      headers: {
        ..._jsonHeaders(token: token),
        ...?headers,
      },
      body: body,
    );
    if (response.statusCode == 401) {
      token = await _refreshAccessTokenFromStorage();
      response = await http.post(
        uri,
        headers: {
          ..._jsonHeaders(token: token),
          ...?headers,
        },
        body: body,
      );
    }
    return response;
  }

  Future<http.Response> _authedPut(
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
  }) async {
    var token = await _requireAuthToken();
    var response = await http.put(
      uri,
      headers: {
        ..._jsonHeaders(token: token),
        ...?headers,
      },
      body: body,
    );
    if (response.statusCode == 401) {
      token = await _refreshAccessTokenFromStorage();
      response = await http.put(
        uri,
        headers: {
          ..._jsonHeaders(token: token),
          ...?headers,
        },
        body: body,
      );
    }
    return response;
  }

  Future<http.Response> _authedPatch(
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
  }) async {
    var token = await _requireAuthToken();
    var response = await http.patch(
      uri,
      headers: {
        ..._jsonHeaders(token: token),
        ...?headers,
      },
      body: body,
    );
    if (response.statusCode == 401) {
      token = await _refreshAccessTokenFromStorage();
      response = await http.patch(
        uri,
        headers: {
          ..._jsonHeaders(token: token),
          ...?headers,
        },
        body: body,
      );
    }
    return response;
  }

  Future<http.Response> _authedMultipartPost(
    Uri uri, {
    required Map<String, String> fields,
    required List<int> fileBytes,
    required String fileField,
    required String filename,
  }) async {
    Future<http.Response> sendWithToken(String token) async {
      final request = http.MultipartRequest('POST', uri);
      request.headers['Authorization'] = 'Bearer $token';
      request.fields.addAll(fields);
      request.files.add(
        http.MultipartFile.fromBytes(fileField, fileBytes, filename: filename),
      );
      final streamed = await request.send();
      return http.Response.fromStream(streamed);
    }

    var token = await _requireAuthToken();
    var response = await sendWithToken(token);
    if (response.statusCode == 401) {
      token = await _refreshAccessTokenFromStorage();
      response = await sendWithToken(token);
    }
    return response;
  }

  String _errorMessageFromResponse(http.Response response, {String? fallback}) {
    // A reply that says nothing a user can read (ADR-049).
    String noWords() => fallback == null
        ? _statusSentence(response.statusCode)
        : '$fallback (${response.statusCode})';
    try {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        final detailShort = decoded['detail_short']?.toString();
        final detail = decoded['detail']?.toString();
        final msg = decoded['message']?.toString();
        if (msg != null && msg.isNotEmpty) {
          final hasDetail = (detailShort != null && detailShort.isNotEmpty) ||
              (detail != null && detail.isNotEmpty);
          if (hasDetail) {
            return '$msg\n${detailShort ?? detail}';
          }
          return msg;
        }
        final err = decoded['error']?.toString();
        // A bare code («permission_denied») is for the caller, not the screen.
        final isCode = err != null && RegExp(r'^[a-z0-9_.]+$').hasMatch(err);
        if (err != null && err.isNotEmpty && !isCode) {
          final hasDetail =
              (detailShort != null && detailShort.isNotEmpty) ||
              (detail != null && detail.isNotEmpty);
          if (hasDetail) {
            return '$err\n${detailShort ?? detail}';
          }
          return err;
        }
        if (detailShort != null && detailShort.isNotEmpty) return detailShort;
        if (detail != null && detail.isNotEmpty) return detail;
        return noWords();
      }
    } catch (_) {
      // ignore
    }
    String text;
    try {
      text = utf8.decode(response.bodyBytes).trim();
    } catch (_) {
      text = response.body.trim();
    }
    // A short plain sentence is the server's; a page (nginx on a 502), an
    // empty reply or a dump is not for the screen (ADR-049).
    if (text.isEmpty ||
        text.startsWith('<') ||
        text.startsWith('{') ||
        text.startsWith('[') ||
        text.length > 300) {
      return noWords();
    }
    return text;
  }

  /// What a refusal means when the server did not say it in words.
  static String _statusSentence(int status) {
    final sentence = switch (status) {
      400 => 'الطلب غير صالح.',
      401 => 'انتهت الجلسة. سجّل الدخول من جديد.',
      403 => 'لا تملك صلاحية هذه العملية.',
      404 => 'غير موجود؛ ربما حُذف أو تغيّر.',
      409 => 'تعارض مع بيانات تغيّرت. حدّث الشاشة ثم أعد المحاولة.',
      413 => 'الملف أكبر من المسموح.',
      422 => 'بيانات غير مقبولة. راجع الحقول.',
      429 => 'طلبات كثيرة. انتظر قليلًا ثم أعد المحاولة.',
      >= 500 =>
        'تعذّر على الخادم إتمام العملية. أعد المحاولة، وإن تكرر فأبلغ الدعم.',
      _ => 'تعذّر إتمام العملية.',
    };
    return '$sentence ($status)';
  }

  /// The one shape of a refused request (ADR-049): the server's code as it
  /// sent it, and its words -- or, when it sent none, [fallback] (what the
  /// call was doing) with the status.
  ApiException _apiError(http.Response response, {String? fallback}) {
    Map<String, dynamic>? parsed;
    try {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) parsed = decoded;
    } catch (_) {
      parsed = null;
    }
    final code = parsed?['error']?.toString();
    return ApiException(
      statusCode: response.statusCode,
      code: (code == null || code.isEmpty) ? 'http_error' : code,
      message: _errorMessageFromResponse(response, fallback: fallback),
      details: parsed ?? const {},
    );
  }

  // ── Public HTTP helpers (for feature-specific service classes) ────────────
  // These delegate to the private authed methods while building the full URL
  // from the same _baseUrl, so callers only need to pass a path like '/inventory/balance'.

  Future<http.Response> authedGet(
    String path, {
    Map<String, String>? queryParams,
  }) {
    final uri = Uri.parse('$_baseUrl$path')
        .replace(queryParameters: queryParams?.isNotEmpty == true ? queryParams : null);
    return _authedGet(uri);
  }

  Future<http.Response> authedPost(String path, {Object? body}) =>
      _authedPost(Uri.parse('$_baseUrl$path'), body: body);

  Future<http.Response> authedPut(String path, {Object? body}) =>
      _authedPut(Uri.parse('$_baseUrl$path'), body: body);

  Future<http.Response> authedDelete(String path) =>
      _authedDelete(Uri.parse('$_baseUrl$path'));

  // Customer Methods
  Future<List<dynamic>> getCustomers() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/customers'));
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Customers' balances on a day in the reports' contract (REPORTS ت5-1):
  /// riyals and grams from the ledger, never the weight memo.
  Future<Map<String, dynamic>> getCustomerBalances({
    required String asOf,
  }) async {
    final uri = Uri.parse(
      '$_baseUrl/reports/customer-balances',
    ).replace(queryParameters: {'as_of': asOf});
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> addCustomer(
    Map<String, dynamic> customerData,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/customers'),
      body: json.encode(customerData),
    );
    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<void> deleteCustomer(int id) async {
    final response = await _authedDelete(Uri.parse('$_baseUrl/customers/$id'));
    if (response.statusCode != 200) {
      // Changed from 204 to 200
      throw _apiError(response);
    }
  }

  Future<void> updateCustomer(int id, Map<String, dynamic> customerData) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/customers/$id'),
      body: json.encode(customerData),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  // Supplier Methods
  Future<List<dynamic>> getSuppliers() async {
    final uri = Uri.parse('$_baseUrl/suppliers');
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> addSupplier(
    Map<String, dynamic> supplierData,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/suppliers'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(supplierData),
    );
    if (response.statusCode == 201) {
      return json.decode(response.body);
    } else {
      throw _apiError(response);
    }
  }

  Future<void> updateSupplier(int id, Map<String, dynamic> supplierData) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/suppliers/$id'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(supplierData),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> deleteSupplier(int id) async {
    final response = await _authedDelete(Uri.parse('$_baseUrl/suppliers/$id'));
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
    try {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // ignore
    }
    return const {'result': 'success'};
  }

  // ── Supplier Settlement Adjustments (تسويات فروقات الموردين) ─────────────
  //
  // كل قرار محاسبي يتخذه الخادم: الاتجاه والمبالغ والحسابات والحدود. الواجهة
  // ترسل السبب والملاحظة فقط، وتعرض ما يعود. رموز الأخطاء تُمرَّر كما هي في
  // ApiException.code ليقرر مستدعيها كيف يعرضها.

  /// يرفع ApiException حاملًا رمز الخطأ من الخادم كما هو.
  Never _throwSettlementError(http.Response response) =>
      throw _apiError(response);

  Map<String, dynamic> _decodeSettlementResponse(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _throwSettlementError(response);
    }
    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (decoded is Map<String, dynamic>) return decoded;
    return const {};
  }

  Future<List<dynamic>> getSupplierSettlementAdjustments(
    int supplierId, {
    String? status,
  }) async {
    final uri = Uri.parse(
      '$_baseUrl/suppliers/$supplierId/settlement-adjustments',
    ).replace(
      queryParameters: (status == null || status.isEmpty)
          ? null
          : {'status': status},
    );
    final body = _decodeSettlementResponse(await _authedGet(uri));
    final rows = body['adjustments'];
    return rows is List ? rows : const [];
  }

  /// ينشئ مسودة. السبب والملاحظة فقط — كل ما عداهما يقرره الخادم.
  Future<Map<String, dynamic>> createSupplierSettlementAdjustment(
    int supplierId, {
    required String reasonCode,
    String? note,
  }) async {
    final payload = <String, dynamic>{'reason_code': reasonCode};
    if (note != null && note.trim().isNotEmpty) {
      payload['note'] = note.trim();
    }
    final response = await _authedPost(
      Uri.parse('$_baseUrl/suppliers/$supplierId/settlement-adjustments'),
      body: json.encode(payload),
    );
    return _decodeSettlementResponse(response);
  }

  Future<Map<String, dynamic>> getSupplierSettlementAdjustment(int id) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/supplier-settlement-adjustments/$id'),
    );
    return _decodeSettlementResponse(response);
  }

  /// ما الذي سيقرره الترحيل الآن — دون أن يكتب شيئًا.
  ///
  /// الخادم هو من يحسب المكافئ بالعيار الرئيسي وحدود السياسة والمستهلك من
  /// الفترة وحالة الأهلية. الواجهة تعرضها كما وصلت ولا تشتق أيًّا منها.
  Future<Map<String, dynamic>> getSupplierSettlementPreview(int id) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/supplier-settlement-adjustments/$id/preview'),
    );
    return _decodeSettlementResponse(response);
  }

  /// يعيد قراءة الرصيد الحي داخل اللقطة. للمسودة فقط.
  Future<Map<String, dynamic>> recalculateSupplierSettlementAdjustment(
    int id,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/supplier-settlement-adjustments/$id/recalculate'),
      body: json.encode(const {}),
    );
    return _decodeSettlementResponse(response);
  }

  /// صلاحية الاعتماد الإداري للسبب OTHER تُشتق في الخادم من هوية المستخدم.
  Future<Map<String, dynamic>> approveSupplierSettlementAdjustment(
    int id,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/supplier-settlement-adjustments/$id/approve'),
      body: json.encode(const {}),
    );
    return _decodeSettlementResponse(response);
  }

  Future<Map<String, dynamic>> postSupplierSettlementAdjustment(int id) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/supplier-settlement-adjustments/$id/post'),
      body: json.encode(const {}),
    );
    return _decodeSettlementResponse(response);
  }

  /// يعكس تسوية مرحّلة بوثيقة جديدة. القيد الأصلي لا يُعدَّل.
  Future<Map<String, dynamic>> reverseSupplierSettlementAdjustment(
    int id, {
    required String reason,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/supplier-settlement-adjustments/$id/reverse'),
      body: json.encode({'reason': reason}),
    );
    return _decodeSettlementResponse(response);
  }

  Future<Map<String, dynamic>> cancelSupplierSettlementAdjustment(
    int id, {
    required String reason,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/supplier-settlement-adjustments/$id/cancel'),
      body: json.encode({'reason': reason}),
    );
    return _decodeSettlementResponse(response);
  }

  /// حدود التسوية السارية، وحدّ كل سبب على حدة.
  ///
  /// الخادم يُرجع **القيمة النافذة** لكل سبب — سواء جاءت من صفّه الخاص أو
  /// بالوراثة من الحدّ العام — مع `is_explicit` للتمييز بينهما. الواجهة تعرض
  /// ما وصل ولا تشتق أي حدّ ولا ترجّح بين صفّين.
  Future<Map<String, dynamic>> getSupplierSettlementPolicy() async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/supplier-settlement-policy'),
    );
    return _decodeSettlementResponse(response);
  }

  /// يضع حدودًا جديدة: يُغلق الصفّ الساري ويُدرج صفًّا جديدًا — لا تعديل مكانه.
  ///
  /// تسوية مرحّلة جمّدت رقم السياسة التي حُكم عليها بها، فتعديل الصفّ نفسه
  /// يُعيد كتابة أساس قرار محاسبي اتُّخذ فعلًا. الأرقام كلها من المستخدم:
  /// الواجهة لا تقترح قيمة ولا تكملها.
  Future<Map<String, dynamic>> createSupplierSettlementPolicy({
    required double toleranceCash,
    required double toleranceWeight,
    required double periodCapCash,
    required double periodCapWeight,
    required double reviewThresholdCash,
    List<Map<String, dynamic>> reasonLimits = const [],
    String? notes,
  }) async {
    final payload = <String, dynamic>{
      'tolerance_cash': toleranceCash,
      'tolerance_weight': toleranceWeight,
      'period_cap_cash': periodCapCash,
      'period_cap_weight': periodCapWeight,
      'review_threshold_cash': reviewThresholdCash,
      'reason_limits': reasonLimits,
    };
    if (notes != null && notes.trim().isNotEmpty) {
      payload['notes'] = notes.trim();
    }
    final response = await _authedPost(
      Uri.parse('$_baseUrl/supplier-settlement-policy'),
      body: json.encode(payload),
    );
    return _decodeSettlementResponse(response);
  }

  // Office Methods (مكاتب تسكير الذهب)
  Future<List<dynamic>> getOffices({bool? activeOnly}) async {
    final uri = Uri.parse('$_baseUrl/offices').replace(
      queryParameters: activeOnly == null ? null : {'active': '$activeOnly'},
    );
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> getOffice(int id) async {
    final uri = Uri.parse('$_baseUrl/offices/$id');
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> addOffice(
    Map<String, dynamic> officeData,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/offices'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(officeData),
    );
    if (response.statusCode == 201) {
      return json.decode(response.body);
    } else {
      throw _apiError(response);
    }
  }

  Future<void> updateOffice(int id, Map<String, dynamic> officeData) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/offices/$id'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(officeData),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  Future<void> deleteOffice(int id) async {
    final response = await _authedDelete(Uri.parse('$_baseUrl/offices/$id'));
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  Future<void> activateOffice(int id) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/offices/$id/activate'),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  // Branch Methods (فروع المعرض/المحل)
  Future<List<Map<String, dynamic>>> getBranches({
    bool activeOnly = false,
  }) async {
    final queryParams = <String, String>{};
    if (activeOnly) queryParams['active'] = 'true';

    final uri = Uri.parse(
      '$_baseUrl/branches',
    ).replace(queryParameters: queryParams.isEmpty ? null : queryParams);
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is List) {
        return decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
      return [];
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> createBranch({
    required String name,
    String? branchCode,
    bool active = true,
  }) async {
    final payload = <String, dynamic>{
      'name': name,
      'active': active,
      if (branchCode != null && branchCode.trim().isNotEmpty)
        'branch_code': branchCode.trim(),
    };

    final response = await _authedPost(
      Uri.parse('$_baseUrl/branches'),
      body: json.encode(payload),
    );

    if (response.statusCode == 201) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      return decoded is Map<String, dynamic>
          ? decoded
          : Map<String, dynamic>.from(decoded as Map);
    }

    throw _apiError(response);
  }

  Future<Map<String, dynamic>> updateBranch(
    int id, {
    String? name,
    String? branchCode,
    bool? active,
  }) async {
    final payload = <String, dynamic>{};
    if (name != null) payload['name'] = name;
    if (branchCode != null) payload['branch_code'] = branchCode;
    if (active != null) payload['active'] = active;

    final response = await _authedPut(
      Uri.parse('$_baseUrl/branches/$id'),
      body: json.encode(payload),
    );

    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      return decoded is Map<String, dynamic>
          ? decoded
          : Map<String, dynamic>.from(decoded as Map);
    }

    throw _apiError(response);
  }

  Future<void> deactivateBranch(int id) async {
    final response = await _authedDelete(Uri.parse('$_baseUrl/branches/$id'));
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> activateBranch(int id) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/branches/$id/activate'),
    );
    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      return decoded is Map<String, dynamic>
          ? decoded
          : Map<String, dynamic>.from(decoded as Map);
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> getOfficeBalance(int id) async {
    final response = await http.get(
          Uri.parse('$_baseUrl/offices/$id/balance'),
          headers: _jsonHeaders(token: await _requireAuthToken()),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> getOfficesStatistics() async {
    final response = await http.get(
          Uri.parse('$_baseUrl/offices/statistics'),
          headers: _jsonHeaders(token: await _requireAuthToken()),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // Office Reservations (حجوزات الذهب للمكاتب)
  Future<Map<String, dynamic>> getOfficeReservations({
    int? officeId,
    String? status,
    String? paymentStatus,
    String? dateFrom,
    String? dateTo,
    int? limit,
    int? page,
    int? perPage,
    String? orderBy,
    String? orderDirection,
  }) async {
    final queryParams = <String, String>{};
    if (officeId != null) queryParams['office_id'] = officeId.toString();
    if (status != null && status.isNotEmpty) queryParams['status'] = status;
    if (paymentStatus != null && paymentStatus.isNotEmpty) {
      queryParams['payment_status'] = paymentStatus;
    }
    if (limit != null) queryParams['limit'] = limit.toString();
    if (dateFrom != null && dateFrom.isNotEmpty) {
      queryParams['date_from'] = dateFrom;
    }
    if (dateTo != null && dateTo.isNotEmpty) {
      queryParams['date_to'] = dateTo;
    }
    if (page != null) queryParams['page'] = page.toString();
    if (perPage != null) queryParams['per_page'] = perPage.toString();
    if (orderBy != null && orderBy.isNotEmpty) {
      queryParams['order_by'] = orderBy;
    }
    if (orderDirection != null && orderDirection.isNotEmpty) {
      queryParams['order_direction'] = orderDirection;
    }

    final uri = Uri.parse(
      '$_baseUrl/office-reservations',
    ).replace(queryParameters: queryParams.isEmpty ? null : queryParams);

    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> getOfficeReservation(int id) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/office-reservations/$id'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> createOfficeReservation(
    Map<String, dynamic> reservationData,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/office-reservations'),
      body: json.encode(reservationData),
    );
    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> settleOfficeReservation(
    int reservationId, {
    double? executionPricePerGram,
    DateTime? settlementDate,
    String? createdBy,
  }) async {
    final payload = <String, dynamic>{
      if (executionPricePerGram != null)
        'execution_price_per_gram': executionPricePerGram,
      if (settlementDate != null)
        'settlement_date': settlementDate.toIso8601String(),
      if (createdBy != null) 'created_by': createdBy,
    };

    final response = await _authedPost(
      Uri.parse('$_baseUrl/office-reservations/$reservationId/settle'),
      body: json.encode(payload),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  /// «إلغاء التنفيذ» (ADR-052): the execution undone -- its gold out of the
  /// deposit, its purchase voided, the reservation open again.
  Future<Map<String, dynamic>> unsettleOfficeReservation(
    int reservationId, {
    String? reason,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/office-reservations/$reservationId/unsettle'),
      body: json.encode({if (reason != null) 'reason': reason}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response, fallback: 'تعذّر إلغاء التنفيذ');
  }

  Future<Map<String, dynamic>> cancelOfficeReservation(
    int reservationId, {
    String? cancelledBy,
    String? reason,
  }) async {
    final payload = <String, dynamic>{
      if (cancelledBy != null) 'cancelled_by': cancelledBy,
      if (reason != null) 'reason': reason,
    };

    final response = await _authedPost(
      Uri.parse('$_baseUrl/office-reservations/$reservationId/cancel'),
      body: json.encode(payload),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  // Item Methods
  Future<List<dynamic>> getItems({
    bool? inStockOnly,
    int? categoryId,
    int? excludeCategoryId,
  }) async {
    Uri uri = Uri.parse('$_baseUrl/items');

    final queryParameters = <String, String>{};
    if (inStockOnly != null) {
      queryParameters['in_stock_only'] = inStockOnly ? 'true' : 'false';
    }
    if (categoryId != null) {
      queryParameters['category_id'] = categoryId.toString();
    }
    if (excludeCategoryId != null) {
      queryParameters['exclude_category_id'] = excludeCategoryId.toString();
    }
    if (queryParameters.isNotEmpty) {
      uri = uri.replace(queryParameters: queryParameters);
    }

    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// 🆕 البحث عن صنف بالباركود
  Future<Map<String, dynamic>> searchItemByBarcode(
    String barcode, {
    int? categoryId,
    int? excludeCategoryId,
  }) async {
    var uri = Uri.parse('$_baseUrl/items/search/barcode/$barcode');
    final queryParameters = <String, String>{};
    if (categoryId != null) {
      queryParameters['category_id'] = categoryId.toString();
    }
    if (excludeCategoryId != null) {
      queryParameters['exclude_category_id'] = excludeCategoryId.toString();
    }
    if (queryParameters.isNotEmpty) {
      uri = uri.replace(queryParameters: queryParameters);
    }

    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else if (response.statusCode == 404) {
      throw ApiException.text('الصنف غير موجود');
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> addItem(Map<String, dynamic> itemData) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/items'),
      body: json.encode(itemData),
    );
    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// 🚀 إضافة سريعة لعدة أصناف
  Future<Map<String, dynamic>> quickAddItems(Map<String, dynamic> data) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/items/quick-add'),
      body: json.encode(data),
    );
    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> updateItem(
    int id,
    Map<String, dynamic> itemData,
  ) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/items/$id'),
      body: json.encode(itemData),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<void> deleteItem(int id) async {
    final response = await _authedDelete(Uri.parse('$_baseUrl/items/$id'));
    if (response.statusCode != 200) {
      // Changed from 204 to 200
      throw _apiError(response);
    }
  }

  // ============================================
  // 📁 Category Methods - تصنيفات الأصناف
  // ============================================

  /// جلب جميع التصنيفات
  /// The categories offered; [includeInactive] adds the stopped ones (the
  /// management dialog) -- a stopped category is offered to no one (ADR-045 B).
  /// The pieces' list (the owner, 16 Nov 2026; ADR-087): searched, filtered,
  /// sorted and paged by the server -- each piece with its place, its state
  /// and its receipt, and the shop's summary. [state]: in_stock (unless
  /// asked) | sold | returned_to_supplier | split | uncoded | bought_as_scrap | out | all; [sort]: number |
  /// weight | name.
  /// The pieces list's query, as the server reads it -- the list and its export ask the same (ADR-115 م3).
  static Map<String, String> piecesQuery({
    String? q,
    int? categoryId,
    int? karat,
    int? safeBoxId,
    String? modelId,
    String? sizeId,
    String state = 'in_stock',
    bool untagged = false,
    String? count,
    String? seenBefore,
    PiecesMoreFilters more = const PiecesMoreFilters(),
    String sort = 'number',
    bool ascending = false,
    int page = 1,
    int perPage = 25,
  }) {
    final query = <String, String>{
      // the count record's filters (ADR-115 م1): never counted, never seen, last missing or unread; not seen since
      if (count != null) 'count': count,
      if (seenBefore != null) 'seen_before': seenBefore,
      ...more.query,
      if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
      if (categoryId != null) 'category_id': '$categoryId',
      if (karat != null) 'karat': '$karat',
      if (safeBoxId != null) 'safe_box_id': '$safeBoxId',
      if (modelId != null) 'model_id': modelId,
      if (sizeId != null) 'size_id': sizeId,
      'state': state,
      if (untagged) 'untagged': '1',
      'sort': sort,
      'dir': ascending ? 'asc' : 'desc',
      'page': '$page',
      'per_page': '$perPage',
    };
    return query;
  }

  Future<Map<String, dynamic>> getPieces({
    String? q,
    int? categoryId,
    int? karat,
    int? safeBoxId,
    String? modelId,
    String? sizeId,
    String state = 'in_stock',
    bool untagged = false,
    String? count,
    String? seenBefore,
    PiecesMoreFilters more = const PiecesMoreFilters(),
    String sort = 'number',
    bool ascending = false,
    int page = 1,
    int perPage = 25,
    ApiCancelToken? cancel,
  }) async {
    final query = piecesQuery(
      q: q, categoryId: categoryId, karat: karat, safeBoxId: safeBoxId, modelId: modelId, sizeId: sizeId,
      state: state, untagged: untagged, count: count, seenBefore: seenBefore, more: more,
      sort: sort, ascending: ascending, page: page, perPage: perPage,
    );
    final uri = Uri.parse('$_baseUrl/pieces').replace(queryParameters: query);
    final response = await _authedGet(uri, cancel: cancel);
    if (response.statusCode == 200) {
      return Map<String, dynamic>.from(json.decode(utf8.decode(response.bodyBytes)) as Map);
    }
    throw _apiError(response);
  }

  /// The pieces the filters choose, every one, as a report's contract (ADR-115 م3: «تصدير القائمة المفلترة») --
  /// the list's own query, no page; the app writes the workbook as it writes a report's.
  Future<Map<String, dynamic>> exportPieces(Map<String, String> query) async {
    final response = await _authedGet(Uri.parse('$_baseUrl/pieces/export').replace(queryParameters: query));
    if (response.statusCode == 200) {
      return Map<String, dynamic>.from(json.decode(utf8.decode(response.bodyBytes)) as Map);
    }
    throw _apiError(response);
  }

  /// «سجل الحركة» (ADR-115 م2): a piece's events, the earliest first -- {piece, events: [{at, date, kind, words,
  /// place?, document?, by?, verdict?, times?}]}.
  Future<Map<String, dynamic>> getPieceHistory(int pieceId) async {
    final response = await _authedGet(Uri.parse('$_baseUrl/pieces/$pieceId/history'));
    if (response.statusCode == 200) {
      return Map<String, dynamic>.from(json.decode(utf8.decode(response.bodyBytes)) as Map);
    }
    throw _apiError(response);
  }

  /// «متابعة الجرد» (ADR-115 م1ب): the pieces in stock by place and category, each its count record --
  /// {groups: [{place, category, pieces, grams, never_seen, never_counted, missing, unread, last_count}], summary}.
  Future<Map<String, dynamic>> getCountOverview() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/pieces/count-overview'));
    if (response.statusCode == 200) {
      return Map<String, dynamic>.from(json.decode(utf8.decode(response.bodyBytes)) as Map);
    }
    throw _apiError(response);
  }

  /// A piece's words (ADR-093 §5): name, description, model_id, size_id --
  /// recorded; its book facts stay. `{piece, changed}`.
  Future<Map<String, dynamic>> updatePiece(int id, Map<String, dynamic> body) => _sizeSystemWrite(
    () => _authedPatch(Uri.parse('$_baseUrl/pieces/$id'), body: json.encode(body)),
    'لم يُحفظ التعديل',
  );

  Future<List<dynamic>> getCategories({bool includeInactive = false}) async {
    final response = await _authedGet(Uri.parse(
        '$_baseUrl/categories${includeInactive ? '?include_inactive=1' : ''}'));
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// جلب تصنيف واحد
  Future<Map<String, dynamic>> getCategory(int id) async {
    final response = await _authedGet(Uri.parse('$_baseUrl/categories/$id'));
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // ── المرفقات: صور شراء الكسر (ADR-094) ───────────────────────────────────

  /// A photo sent as it is taken: kept by the server, pending under its
  /// sender until its invoice is saved with it. `{id, kind, bytes, ...}`.
  Future<Map<String, dynamic>> uploadAttachment(
    List<int> bytes, {
    String role = 'scrap_gold_photo',
    String filename = 'photo.jpg',
  }) async {
    final response = await _authedMultipartPost(
      Uri.parse('$_baseUrl/attachments'),
      fields: {'role': role},
      fileBytes: bytes,
      fileField: 'file',
      filename: filename,
    );
    if (response.statusCode != 201) {
      throw _apiError(response, fallback: 'تعذّر رفع الصورة');
    }
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  /// A photo's bytes, read through the server with the user's token -- never
  /// a bare link: /api is open on port 80.
  Future<Uint8List> attachmentBytes(int id) async {
    final response = await _authedGet(Uri.parse('$_baseUrl/attachments/$id'));
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'تعذّر تحميل الصورة');
    }
    return response.bodyBytes;
  }

  // ── تطبيق القارئ: نسخه على خادم المحل (ADR-112 م4ب) ─────────────────────

  /// The current release of the reader app -- what every reader should carry -- or null when none is uploaded.
  Future<Map<String, dynamic>?> appRelease() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/app/android'));
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'تعذّر قراءة نسخة تطبيق القارئ');
    }
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  /// The current release's file, through the server with the user's token.
  Future<Uint8List> appReleaseFile() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/app/android/file'));
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'تعذّر تنزيل تطبيق القارئ');
    }
    return response.bodyBytes;
  }

  /// A new release uploaded (system.app_release): kept as the current one.
  Future<Map<String, dynamic>> uploadAppRelease(List<int> bytes, {required String filename}) async {
    final response = await _authedMultipartPost(
      Uri.parse('$_baseUrl/app/android'),
      fields: const {},
      fileBytes: bytes,
      fileField: 'file',
      filename: filename,
    );
    if (response.statusCode != 201) {
      throw _apiError(response, fallback: 'تعذّر رفع تطبيق القارئ');
    }
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  /// The photos an invoice was saved with.
  Future<List<Map<String, dynamic>>> invoiceAttachments(int invoiceId) async {
    final response = await _authedGet(Uri.parse('$_baseUrl/invoices/$invoiceId/attachments'));
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'تعذّر تحميل صور الفاتورة');
    }
    return (json.decode(utf8.decode(response.bodyBytes)) as List).cast<Map<String, dynamic>>();
  }

  /// إضافة تصنيف جديد
  Future<Map<String, dynamic>> addCategory(
    Map<String, dynamic> categoryData,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/categories'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(categoryData),
    );
    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['error'] ?? 'Failed to add category');
    }
  }

  /// تعديل تصنيف
  Future<Map<String, dynamic>> updateCategory(
    int id,
    Map<String, dynamic> categoryData,
  ) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/categories/$id'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(categoryData),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      // its code and its words: a piece's law refuses by both (ADR-087 R3.4)
      throw _apiError(response, fallback: 'تعذّر تعديل التصنيف');
    }
  }

  // ── أنظمة المقاسات (ADR-093 M0) ──────────────────────────────────────────

  /// Every size system: its sizes in their order (each with the pieces it
  /// holds) and the categories that follow it.
  Future<List<Map<String, dynamic>>> getSizeSystems() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/size-systems'));
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'تعذّر تحميل أنظمة المقاسات');
    }
    return (json.decode(utf8.decode(response.bodyBytes)) as List)
        .cast<Map<String, dynamic>>();
  }

  /// One write of the size systems or the models: its reply, or its refusal.
  Future<Map<String, dynamic>> _sizeSystemWrite(
    Future<http.Response> Function() send,
    String fallback,
  ) async {
    final response = await send();
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw _apiError(response, fallback: fallback);
    }
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> createSizeSystem({
    required String name,
    String? measurementLabel,
    List<String> sizes = const [],
  }) => _sizeSystemWrite(
    () => _authedPost(
      Uri.parse('$_baseUrl/size-systems'),
      body: json.encode({
        'name': name,
        'measurement_label': measurementLabel,
        'sizes': sizes,
      }),
    ),
    'تعذّر إنشاء النظام',
  );

  Future<Map<String, dynamic>> updateSizeSystem(
    int id, {
    required String name,
    String? measurementLabel,
  }) => _sizeSystemWrite(
    () => _authedPatch(
      Uri.parse('$_baseUrl/size-systems/$id'),
      body: json.encode({'name': name, 'measurement_label': measurementLabel}),
    ),
    'تعذّر تعديل النظام',
  );

  Future<Map<String, dynamic>> deleteSizeSystem(int id) => _sizeSystemWrite(
    () => _authedDelete(Uri.parse('$_baseUrl/size-systems/$id')),
    'تعذّر حذف النظام',
  );

  Future<Map<String, dynamic>> addSize(
    int systemId, {
    required String label,
    String? measurement,
  }) => _sizeSystemWrite(
    () => _authedPost(
      Uri.parse('$_baseUrl/size-systems/$systemId/sizes'),
      body: json.encode({'label': label, 'measurement': measurement}),
    ),
    'تعذّر إضافة المقاس',
  );

  Future<Map<String, dynamic>> updateSize(
    int sizeId, {
    required String label,
    String? measurement,
  }) => _sizeSystemWrite(
    () => _authedPatch(
      Uri.parse('$_baseUrl/size-system-sizes/$sizeId'),
      body: json.encode({'label': label, 'measurement': measurement}),
    ),
    'تعذّر تعديل المقاس',
  );

  Future<Map<String, dynamic>> deleteSize(int sizeId) => _sizeSystemWrite(
    () => _authedDelete(Uri.parse('$_baseUrl/size-system-sizes/$sizeId')),
    'تعذّر حذف المقاس',
  );

  Future<Map<String, dynamic>> reorderSizes(int systemId, List<int> ids) =>
      _sizeSystemWrite(
        () => _authedPut(
          Uri.parse('$_baseUrl/size-systems/$systemId/order'),
          body: json.encode({'ids': ids}),
        ),
        'تعذّر ترتيب المقاسات',
      );

  // ── الموديلات (ADR-093 M1) ────────────────────────────────────────────────

  /// The models: each with its sizes, its thumbnail and its pieces' count.
  Future<List<Map<String, dynamic>>> getPieceModels({
    int? categoryId,
    String? q,
    bool includeInactive = false,
  }) async {
    final query = <String, String>{
      if (categoryId != null) 'category_id': '$categoryId',
      if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
      if (includeInactive) 'include_inactive': '1',
    };
    final response = await _authedGet(
      Uri.parse('$_baseUrl/piece-models').replace(queryParameters: query),
    );
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'تعذّر تحميل الموديلات');
    }
    return (json.decode(utf8.decode(response.bodyBytes)) as List)
        .cast<Map<String, dynamic>>();
  }

  /// A category's models and their stock size by size, and «بلا موديل» --
  /// adding up to the category's pieces in stock (ADR-093 §4).
  Future<Map<String, dynamic>> getModelsBoard(int categoryId) =>
      _getMap('/piece-models/board?category_id=$categoryId', fallback: 'تعذّر تحميل لوحة الموديلات');

  /// A model's pieces in stock size by size, lightest first -- or a
  /// category's pieces with no model ([modelId] null).
  Future<Map<String, dynamic>> getStockGrid({int? modelId, int? categoryId}) => _getMap(
    modelId != null
        ? '/piece-models/stock-grid?model_id=$modelId'
        : '/piece-models/stock-grid?category_id=$categoryId&model_id=none',
    fallback: 'تعذّر تحميل المقاسات',
  );

  /// One model with its photo.
  Future<Map<String, dynamic>> getPieceModel(int id) async {
    final response = await _authedGet(Uri.parse('$_baseUrl/piece-models/$id'));
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'تعذّر تحميل الموديل');
    }
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> createPieceModel(Map<String, dynamic> body) =>
      _sizeSystemWrite(
        () => _authedPost(
          Uri.parse('$_baseUrl/piece-models'),
          body: json.encode(body),
        ),
        'تعذّر حفظ الموديل',
      );

  Future<Map<String, dynamic>> updatePieceModel(
    int id,
    Map<String, dynamic> body,
  ) => _sizeSystemWrite(
    () => _authedPatch(
      Uri.parse('$_baseUrl/piece-models/$id'),
      body: json.encode(body),
    ),
    'تعذّر حفظ الموديل',
  );

  Future<Map<String, dynamic>> deletePieceModel(int id) => _sizeSystemWrite(
    () => _authedDelete(Uri.parse('$_baseUrl/piece-models/$id')),
    'تعذّر حذف الموديل',
  );

  /// حذف تصنيف
  Future<void> deleteCategory(int id) async {
    final response = await _authedDelete(Uri.parse('$_baseUrl/categories/$id'));
    if (response.statusCode != 200) {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['error'] ?? 'Failed to delete category');
    }
  }

  // Invoice Methods
  Future<Map<String, dynamic>> getInvoices({
    int page = 1,
    int perPage = 50,
    String sortBy = 'date',
    String sortOrder = 'desc',
    String search = '',
    String searchType = 'all',
    String status = 'all',
    String? invoiceType,
    List<String>? invoiceTypes,
    String? invoiceGroup,
    String? party,
    String? creator,
    int? employeeId,
    String? karat,
    String? goldType,
    DateTime? dateFrom,
    DateTime? dateTo,
  }) async {
    final Map<String, String> queryParameters = {
      'page': page.toString(),
      'per_page': perPage.toString(),
      'sort_by': sortBy,
      'sort_order': sortOrder,
      'search': search,
      'search_type': searchType,
      'status': status,
    };

    if (invoiceType != null && invoiceType != 'الكل') {
      queryParameters['invoice_type'] = invoiceType;
    }
    if (invoiceTypes != null && invoiceTypes.isNotEmpty) {
      queryParameters['invoice_types'] = invoiceTypes.join(',');
    }
    if (invoiceGroup != null && invoiceGroup != 'all') {
      queryParameters['invoice_group'] = invoiceGroup;
    }
    if (party != null && party.trim().isNotEmpty) {
      queryParameters['party'] = party.trim();
    }
    if (creator != null && creator.trim().isNotEmpty) {
      queryParameters['creator'] = creator.trim();
    }
    if (employeeId != null) {
      queryParameters['employee_id'] = employeeId.toString();
    }
    if (karat != null && karat.trim().isNotEmpty) {
      queryParameters['karat'] = karat.trim();
    }
    if (goldType != null && goldType != 'all') {
      queryParameters['gold_type'] = goldType;
    }
    if (dateFrom != null) {
      queryParameters['date_from'] = dateFrom.toIso8601String();
    }
    if (dateTo != null) {
      // Ensure the full end day is included: date pickers return midnight (00:00:00),
      // which would exclude every invoice created later that day.
      final endOfDay = DateTime(dateTo.year, dateTo.month, dateTo.day, 23, 59, 59, 999);
      queryParameters['date_to'] = endOfDay.toIso8601String();
    }

    final uri = Uri.parse(
      '$_baseUrl/invoices',
    ).replace(queryParameters: queryParameters);
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// A receipt's lines coded into pieces: each line's pieces in the stock and
  /// its rest -- what its supplier's return takes back by piece (the owner,
  /// 18 Nov 2026): by line id, its rest in grams and its pieces.
  Future<Map<String, dynamic>> getInvoiceCodedLines(int invoiceId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/pieces/invoices/$invoiceId/coded-lines'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  /// Get invoice details by ID (includes items and payments)
  Future<Map<String, dynamic>> getInvoiceById(int invoiceId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/invoices/$invoiceId'),
    );

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// A barter sale: the sale and its «شراء من عميل» invoice in one transaction,
  /// or neither (BARTER-001). Returns {'sale': ..., 'purchase': ...}.
  Future<Map<String, dynamic>> addBarterSale(
    Map<String, dynamic> sale,
    Map<String, dynamic> purchase,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/invoices/barter-sale'),
      body: json.encode({'sale': sale, 'purchase': purchase}),
    );
    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (response.statusCode == 201 && decoded is Map<String, dynamic>) {
      return decoded;
    }
    final body = decoded is Map ? decoded : const {};
    final inner = body['inner_error'] is Map
        ? (body['inner_error'] as Map)['message'] ??
              (body['inner_error'] as Map)['error']
        : null;
    throw ApiException.text(
      [
        body['message'] ?? 'تعذّر حفظ المقايضة',
        if (inner != null) inner,
      ].join(' — '),
    );
  }

  /// A sale, or a scrap purchase from a customer, reversed in full: the server
  /// builds the return from the original (RETURN-FULL-1) -- only the reason and
  /// how it is refunded are sent.
  Future<Map<String, dynamic>> reverseInvoice({
    required int invoiceId,
    required String reason,
    required List<Map<String, dynamic>> payments,
    Map<String, Map<String, dynamic>> tags = const {},
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/invoices/$invoiceId/reverse'),
      // a sale's pieces, each its label as the return found it (ADR-097): {original line id: …}
      body: json.encode({'reason': reason, 'payments': payments, if (tags.isNotEmpty) 'tags': tags}),
    );
    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> addInvoice(Map<String, dynamic> invoice) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/invoices'),
      body: json.encode(invoice),
    );

    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    }

    Map<String, dynamic>? parsed;
    try {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        parsed = decoded;
      }
    } catch (_) {
      parsed = null;
    }

    final errorCode = parsed?['error']?.toString().trim();
    if (errorCode == 'tax_policy_mismatch') {
      final lineIndex = parsed?['line_index'];
      final karat = parsed?['karat'];

      String expectedPart = '';
      if (parsed?.containsKey('expected_gold_tax') == true) {
        expectedPart =
            'المتوقع (ذهب): ${parsed?['expected_gold_tax']} | المرسل: ${parsed?['received_gold_tax']}';
      } else if (parsed?.containsKey('expected_wage_tax') == true) {
        expectedPart =
            'المتوقع (أجور): ${parsed?['expected_wage_tax']} | المرسل: ${parsed?['received_wage_tax']}';
      }

      final parts = <String>[
        'تعذر حفظ الفاتورة بسبب عدم توافق الضريبة مع سياسة النظام الحالية.',
        if (lineIndex != null || karat != null)
          'السطر: ${lineIndex ?? '-'} | العيار: ${karat ?? '-'}',
        if (expectedPart.isNotEmpty) expectedPart,
        'حدّث إعدادات الضريبة/الإعفاءات ثم أعد المحاولة.',
      ];

      throw ApiException(
        statusCode: response.statusCode,
        code: errorCode!,
        message: parts.join('\n'),
        details: parsed ?? const {},
      );
    }

    if (errorCode == 'supplier_account_missing' ||
        errorCode == 'customer_account_missing') {
      final msg = (parsed?['message']?.toString().trim().isNotEmpty == true)
          ? parsed!['message'].toString().trim()
          : _errorMessageFromResponse(response);
      final details = parsed?['details']?.toString().trim();

      throw ApiException(
        statusCode: response.statusCode,
        code: errorCode!,
        message: (details == null || details.isEmpty)
            ? msg
            : '$msg\n\nتفاصيل: $details',
        details: parsed ?? const {},
      );
    }

    throw ApiException(
      statusCode: response.statusCode,
      code: (errorCode == null || errorCode.isEmpty) ? 'http_error' : errorCode,
      message: _errorMessageFromResponse(response),
      details: parsed ?? const {},
    );
  }

  Future<void> deleteInvoice(int invoiceId) async {
    final response = await _authedDelete(
      Uri.parse('$_baseUrl/invoices/$invoiceId'),
    );

    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  /// Edit an unposted (draft / pending-approval) invoice.
  /// The backend deletes the old invoice and re-creates it via add_invoice,
  /// preserving the same invoice_type_id (display number).
  Future<Map<String, dynamic>> updateUnpostedInvoice(
    int invoiceId,
    Map<String, dynamic> invoiceData,
  ) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/invoices/$invoiceId'),
      body: json.encode(invoiceData),
    );

    if (response.statusCode == 200 || response.statusCode == 201) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      throw _apiError(response);
    }

    Map<String, dynamic>? parsed;
    try {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) parsed = decoded;
    } catch (_) {}

    final errorCode = parsed?['error']?.toString().trim();
    throw ApiException(
      statusCode: response.statusCode,
      code: (errorCode == null || errorCode.isEmpty) ? 'http_error' : errorCode,
      message: _errorMessageFromResponse(response),
      details: parsed ?? const {},
    );
  }

  /// تغيير موظف الفاتورة — للفواتير غير المرحّلة فقط
  Future<void> reassignInvoiceEmployee(int invoiceId, int newEmployeeId) async {
    final response = await _authedPatch(
      Uri.parse('$_baseUrl/invoices/$invoiceId/reassign-employee'),
      body: json.encode({'employee_id': newEmployeeId}),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  /// Add a payment to an existing invoice (used for settling remaining amounts)
  Future<Map<String, dynamic>> addInvoicePayment({
    required int invoiceId,
    required int paymentMethodId,
    required double amount,
    String? notes,
    int? installments,
  }) async {
    final payload = <String, dynamic>{
      'payment_method_id': paymentMethodId,
      'amount': amount,
      if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      if (installments != null) 'installments': installments,
    };

    final response = await _authedPost(
      Uri.parse('$_baseUrl/invoices/$invoiceId/payments'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(payload),
    );

    if (response.statusCode == 200 || response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    }

    throw ApiException(
      statusCode: response.statusCode,
      code: 'invoice_payment_failed',
      message: _errorMessageFromResponse(response),
      details: const {},
    );
  }

  // Gold Price Methods
  Future<Map<String, dynamic>> getGoldPrice() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/gold_price'));
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Public gold price endpoint (no auth). Useful for the login screen.
  Future<Map<String, dynamic>> getGoldPricePublic() async {
    final response = await http.get(
      Uri.parse('$_baseUrl/public/gold_price'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
    );

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }

    throw _apiError(response);
  }

  Future<Map<String, dynamic>> updateGoldPrice({double? priceUsdPerOz}) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/gold_price/update'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: priceUsdPerOz != null
          ? json.encode({'price': priceUsdPerOz})
          : null,
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// A price before it is saved: an ounce or the office's 24k gram, and what it
  /// is in the other and in every karat -- the server's (OFFICE-PRICE-1).
  Future<Map<String, dynamic>> quoteGoldPrice({
    double? priceUsdPerOz,
    double? priceSarPerGram24k,
  }) async {
    final query = priceUsdPerOz != null
        ? {'price_usd_per_oz': '$priceUsdPerOz'}
        : {'price_sar_per_gram_24k': '${priceSarPerGram24k ?? 0}'};
    final response = await _authedGet(
      Uri.parse('$_baseUrl/gold_price/quote').replace(queryParameters: query),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  /// آخر 24 ساعة من أسعار الذهب — للـ sparkline
  /// The day's gold price in Riyadh (DASH-11): its points with the main karat's
  /// price a gram, and the day's high and low -- the server's.
  Future<Map<String, dynamic>> getGoldPriceToday() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/gold_price/24h?day=today'));
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    }
    throw _apiError(response);
  }

  /// The last 24 hours (the home bar's chart): each point the ounce and the main
  /// karat's price a gram, each line's high and low -- the server's. Empty on failure.
  Future<Map<String, dynamic>> getGoldPrice24h() async {
    try {
      final response = await _authedGet(Uri.parse('$_baseUrl/gold_price/24h'));
      if (response.statusCode == 200) {
        return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      }
      return const {};
    } catch (e) {
      debugPrint('⚠️ Error getting gold price 24h: $e');
      return const {};
    }
  }

  // ============================================
  // 💾 Backup / Restore
  // ============================================

  Future<List<int>> downloadSystemBackupZip() async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/system/backup/download'),
      headers: const {'Accept': 'application/zip'},
    );

    if (response.statusCode == 200) {
      return response.bodyBytes;
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> restoreSystemBackupZip({
    required List<int> zipBytes,
    required String filename,
  }) async {
    final response = await _authedMultipartPost(
      Uri.parse('$_baseUrl/system/backup/restore'),
      fields: const {'confirm': 'RESTORE'},
      fileBytes: zipBytes,
      fileField: 'file',
      filename: filename,
    );

    if (response.statusCode >= 200 && response.statusCode < 300) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      return {'status': 'success'};
    }
    throw _apiError(response);
  }

  // ============================================
  // 📥 Import: Sales Invoices (Excel)
  // ============================================

  Future<Map<String, dynamic>> importSalesInvoicesFromExcel({
    required List<int> fileBytes,
    required String filename,
    required bool apply,
    bool asCategories = false,
    String? sheetName,
  }) => importDocumentsFromExcel(
    fileBytes: fileBytes,
    filename: filename,
    apply: apply,
    endpointPath: '/devtools/import/sales-invoices',
    sheetName: sheetName,
    extraFields: {'as_categories': asCategories ? '1' : '0'},
  );

  /// Generic Excel import for any document type.
  /// [endpointPath] is the path relative to the API base, e.g.
  /// `'/devtools/import/sales-invoices'`.
  Future<Map<String, dynamic>> importDocumentsFromExcel({
    required List<int> fileBytes,
    required String filename,
    required bool apply,
    required String endpointPath,
    String? sheetName,
    Map<String, String>? extraFields,
  }) async {
    final fields = <String, String>{'apply': apply ? '1' : '0'};
    if (sheetName != null && sheetName.trim().isNotEmpty) {
      fields['sheet'] = sheetName.trim();
    }

    if (extraFields != null && extraFields.isNotEmpty) {
      fields.addAll(extraFields);
    }

    final response = await _authedMultipartPost(
      Uri.parse('$_baseUrl$endpointPath'),
      fields: fields,
      fileBytes: fileBytes,
      fileField: 'file',
      filename: filename,
    );

    if (response.statusCode >= 200 && response.statusCode < 300) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      return {'success': true};
    }

    throw _apiError(response);
  }

  // ============================================
  // ☁️ Server-side Google Drive (Service Account)
  // ============================================

  Future<Map<String, dynamic>> getDriveBackupStatus() async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/system/backup/drive/status'),
    );
    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> uploadSystemBackupToDriveServerSide() async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/system/backup/drive/upload'),
      headers: const {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({}),
    );
    if (response.statusCode >= 200 && response.statusCode < 300) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      return {'status': 'success'};
    }
    throw _apiError(response);
  }

  Future<List<Map<String, dynamic>>> listDriveBackupsServerSide({
    int pageSize = 20,
  }) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/system/backup/drive/list?page_size=$pageSize'),
    );
    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map && decoded['files'] is List) {
        return List<Map<String, dynamic>>.from(decoded['files'] as List);
      }
      return <Map<String, dynamic>>[];
    }
    throw _apiError(response);
  }

  Future<List<int>> downloadDriveBackupServerSide(String fileId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/system/backup/drive/download/$fileId'),
      headers: const {'Accept': 'application/octet-stream'},
    );
    if (response.statusCode == 200) {
      return response.bodyBytes;
    }
    throw _apiError(response);
  }

  // Gold Costing (Moving Average)
  Future<Map<String, dynamic>> getGoldCostingSnapshot() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/gold-costing'));
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// The scrap purchase screen's default price per gram of 24k -- the
  /// suggestion alone, not the cost snapshot (ADR-036). Null when none.
  Future<double?> getSuggestedPurchasePrice() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/gold-costing/suggested-purchase-price'));
    if (response.statusCode != 200) return null;
    final body = json.decode(utf8.decode(response.bodyBytes));
    final value = body is Map ? body['price_per_gram_24k'] : null;
    return value is num ? value.toDouble() : null;
  }

  Future<Map<String, dynamic>> calculateGoldCostingCogs(
    double weightGrams,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/gold-costing/cogs'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({'weight_grams': weightGrams}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> recomputeGoldCosting({int? limit}) async {
    Uri uri = Uri.parse('$_baseUrl/gold-costing/recompute');
    if (limit != null) {
      uri = uri.replace(queryParameters: {'limit': limit.toString()});
    }

    final response = await _authedPost(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // Statement Methods
  Future<Map<String, dynamic>> getAccountStatement(int accountId, {bool includeCancelled = false}) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/accounts/$accountId/statement').replace(
        queryParameters: includeCancelled ? {'include_cancelled': '1'} : null,
      ),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> getAccountStatementMerged(int accountId, {bool includeCancelled = false}) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/accounts/$accountId/statement_merged').replace(
        queryParameters: includeCancelled ? {'include_cancelled': '1'} : null,
      ),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> getCustomerStatement(int customerId, {bool includeCancelled = false}) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/customers/$customerId/statement').replace(
        queryParameters: includeCancelled ? {'include_cancelled': '1'} : null,
      ),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// What saving this supplier purchase would do to what we owe the supplier,
  /// before it is saved (ADR-060 ف٣): the save's own request, read by the
  /// server as the save reads it. `now` / `invoice` / `paid` / `after`, each
  /// with `cash` and `gold_main` -- debit minus credit, negative is owed.
  Future<Map<String, dynamic>> previewSupplierPurchase(
    Map<String, dynamic> invoice,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/invoices/purchase-preview'),
      body: json.encode(invoice),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> getSupplierStatement(int supplierId, {bool includeCancelled = false}) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/suppliers/$supplierId/statement').replace(
        queryParameters: includeCancelled ? {'include_cancelled': '1'} : null,
      ),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Invoices of this supplier that still have room to evidence a gold
  /// settlement. Used to let the employee PICK an invoice when declaring what a
  /// gold payment is for — attribution is a choice, and a choice needs visible
  /// candidates.
  Future<List<Map<String, dynamic>>> getSupplierOpenGoldObligations(
    int supplierId,
  ) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/suppliers/$supplierId/open-gold-obligations'),
    );
    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      final list = (decoded is Map<String, dynamic>)
          ? (decoded['invoices'] as List<dynamic>? ?? const [])
          : const [];
      return list
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList(growable: false);
    }
    throw _apiError(response);
  }

  /// What a voucher's gold currently settles, and how much is unattributed.
  Future<Map<String, dynamic>> getVoucherGoldAttribution(int voucherId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/vouchers/$voucherId/gold-attribution'),
    );
    if (response.statusCode == 200) {
      return Map<String, dynamic>.from(
        json.decode(utf8.decode(response.bodyBytes)) as Map,
      );
    }
    throw _apiError(response);
  }

  /// Correct a classification after approval: attribute this voucher's gold to
  /// a stated invoice. The caller states the invoice; nothing is inferred.
  Future<Map<String, dynamic>> attributeVoucherGold(
    int voucherId, {
    required int invoiceId,
    required double karat,
    required double weight,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/vouchers/$voucherId/gold-attribution'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({
        'invoice_id': invoiceId,
        'karat': karat,
        'weight': weight,
      }),
    );
    if (response.statusCode == 201) {
      return Map<String, dynamic>.from(
        json.decode(utf8.decode(response.bodyBytes)) as Map,
      );
    }
    throw _apiError(response);
  }

  Future<void> removeVoucherGoldAttribution(
    int voucherId,
    int attributionId,
  ) async {
    final response = await _authedDelete(
      Uri.parse('$_baseUrl/vouchers/$voucherId/gold-attribution/$attributionId'),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  /// Invoices of this supplier that still owe cash -- the candidates for a
  /// supplier cash payment, at creation or after (2 Oct 2026).
  Future<List<Map<String, dynamic>>> getSupplierOpenCashObligations(
    int supplierId,
  ) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/suppliers/$supplierId/open-cash-obligations'),
    );
    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      final list = (decoded is Map<String, dynamic>)
          ? (decoded['invoices'] as List<dynamic>? ?? const [])
          : const [];
      return list
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList(growable: false);
    }
    throw _apiError(response);
  }

  /// What a voucher's cash currently pays, and how much is unattributed.
  Future<Map<String, dynamic>> getVoucherCashAttribution(int voucherId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/vouchers/$voucherId/cash-attribution'),
    );
    if (response.statusCode == 200) {
      return Map<String, dynamic>.from(
        json.decode(utf8.decode(response.bodyBytes)) as Map,
      );
    }
    throw _apiError(response);
  }

  /// Attribute this voucher's cash to a stated invoice -- the gold tool's mirror.
  Future<Map<String, dynamic>> attributeVoucherCash(
    int voucherId, {
    required int invoiceId,
    required double amount,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/vouchers/$voucherId/cash-attribution'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({'invoice_id': invoiceId, 'amount': amount}),
    );
    if (response.statusCode == 201) {
      return Map<String, dynamic>.from(
        json.decode(utf8.decode(response.bodyBytes)) as Map,
      );
    }
    throw _apiError(response);
  }

  Future<void> removeVoucherCashAttribution(int voucherId, int paymentId) async {
    final response = await _authedDelete(
      Uri.parse('$_baseUrl/vouchers/$voucherId/cash-attribution/$paymentId'),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  // Account Methods
  Future<List<dynamic>> getAccounts({bool skipBalances = false}) async {
    try {
      final uri = Uri.parse('$_baseUrl/accounts').replace(
        queryParameters: skipBalances ? {'skip_balances': '1'} : null,
      );
      final response = await _authedGet(uri).timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          throw ApiException.text('Connection timeout - تأكد من تشغيل Backend');
        },
      );

      if (response.statusCode == 200) {
        return json.decode(utf8.decode(response.bodyBytes));
      } else {
        throw _apiError(response);
      }
    } catch (e) {
      throw ApiException.text('خطأ في الاتصال بالـ API: $e');
    }
  }

  Future<Map<String, dynamic>> getAccountById(int accountId) async {
    final response =
        await _authedGet(Uri.parse('$_baseUrl/accounts/$accountId')).timeout(
          const Duration(seconds: 10),
          onTimeout: () {
            throw ApiException.text(
              'Connection timeout - تأكد من تشغيل Backend',
            );
          },
        );

    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      throw _apiError(response);
    }

    throw _apiError(response);
  }

  Future<Map<String, dynamic>> getAccountsBalances() async {
    try {
      final response =
          await _authedGet(Uri.parse('$_baseUrl/accounts/balances')).timeout(
            const Duration(seconds: 10),
            onTimeout: () {
              throw ApiException.text(
                'Connection timeout - تأكد من تشغيل Backend',
              );
            },
          );

      if (response.statusCode == 200) {
        return json.decode(utf8.decode(response.bodyBytes));
      } else {
        throw _apiError(response);
      }
    } catch (e) {
      throw ApiException.text('خطأ في جلب الأرصدة: $e');
    }
  }

  /// Export chart of accounts as JSON (raw payload)
  Future<String> exportAccounts() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/accounts/export'));
    if (response.statusCode == 200) {
      return utf8.decode(response.bodyBytes);
    } else {
      throw _apiError(response);
    }
  }

  /// Import chart of accounts from raw JSON string payload
  Future<Map<String, dynamic>> importAccountsFromJsonString(
    String jsonPayload,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/accounts/import'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: jsonPayload,
    );

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }

    try {
      return json.decode(utf8.decode(response.bodyBytes));
    } catch (_) {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> addAccount(
    Map<String, dynamic> accountData,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/accounts'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(accountData),
    );
    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    }

    throw _apiError(response);
  }

  /// Move a group account's own balance to an account under it, entry by
  /// entry at their dates (the owner, 18 Nov 2026). The server refuses, saying
  /// why, what cannot be moved at once.
  Future<Map<String, dynamic>> moveGroupOwnBalance(int groupId, int toAccountId) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/accounts/$groupId/move-own-balance'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({'to_account_id': toAccountId}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> getNextAccountNumber(String parentNumber) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/accounts/next-number/$parentNumber'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> validateAccountNumber({
    required String accountNumber,
    required String parentAccountNumber,
    int? excludeAccountId,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/accounts/validate-number'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({
        'account_number': accountNumber,
        'parent_account_number': parentAccountNumber,
        if (excludeAccountId != null) 'exclude_account_id': excludeAccountId,
      }),
    );

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }

    // The backend returns useful error payloads even on 400
    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
    throw _apiError(response);
  }

  Future<void> updateAccount(int id, Map<String, dynamic> accountData) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/accounts/$id'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(accountData),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  /// Deactivate or activate an account (ADR-043): a deactivated account keeps
  /// its entries and takes no new one. A refusal (409) carries the server's reason.
  Future<Map<String, dynamic>> setAccountActive(int id, bool active) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/accounts/$id/${active ? 'activate' : 'deactivate'}'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> deleteAccount(int id, {bool? deleteParallel}) async {
    Uri uri = Uri.parse('$_baseUrl/accounts/$id');
    if (deleteParallel != null) {
      uri = uri.replace(queryParameters: {'delete_parallel': deleteParallel.toString()});
    }
    final response = await _authedDelete(uri);
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  // Journal Entry Methods
  Future<List<dynamic>> getJournalEntries() async {
    final uri = Uri.parse(
      '$_baseUrl/journal_entries',
    ).replace(queryParameters: {'format': 'list'});
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> getJournalEntriesPage({
    int page = 1,
    int perPage = 20,
    String sortBy = 'date',
    String sortOrder = 'desc',
    String search = '',
    String searchType = 'all',
    String status = 'all',
    String entryType = 'all',
    int? accountId,
    String? creator,
    DateTime? dateFrom,
    DateTime? dateTo,
    double? minCash,
    double? maxCash,
    bool includeCancelled = false,
  }) async {
    final Map<String, String> queryParameters = {
      if (includeCancelled) 'include_cancelled': '1',
      'page': page.toString(),
      'per_page': perPage.toString(),
      'sort_by': sortBy,
      'sort_order': sortOrder,
      'search': search,
      'search_type': searchType,
      'status': status,
      'entry_type': entryType,
    };

    if (accountId != null) {
      queryParameters['account_id'] = accountId.toString();
    }
    if (creator != null && creator.trim().isNotEmpty) {
      queryParameters['creator'] = creator.trim();
    }
    if (dateFrom != null) {
      queryParameters['date_from'] = dateFrom.toIso8601String();
    }
    if (dateTo != null) {
      final endOfDay = DateTime(dateTo.year, dateTo.month, dateTo.day, 23, 59, 59, 999);
      queryParameters['date_to'] = endOfDay.toIso8601String();
    }
    if (minCash != null) {
      queryParameters['min_cash'] = minCash.toString();
    }
    if (maxCash != null) {
      queryParameters['max_cash'] = maxCash.toString();
    }

    final uri = Uri.parse(
      '$_baseUrl/journal_entries',
    ).replace(queryParameters: queryParameters);
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final body = utf8.decode(response.bodyBytes);
      String detail = 'Failed to load journal entries';
      try {
        final decoded = json.decode(body);
        if (decoded is Map) {
          detail = (decoded['message'] ?? decoded['error'] ?? detail).toString();
        }
      } catch (_) {}
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> getJournalEntryById(int id) async {
    final response = await _authedGet(Uri.parse('$_baseUrl/journal_entries/$id'));
    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      return Map<String, dynamic>.from(decoded as Map);
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> addJournalEntry(
    Map<String, dynamic> entryData,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/journal_entries'),
      body: json.encode(entryData),
    );
    if (response.statusCode == 201) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      throw _apiError(response);
    }
    throw _apiError(response);
  }

  Future<void> updateJournalEntry(
    int id,
    Map<String, dynamic> entryData,
  ) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/journal_entries/$id'),
      body: json.encode(entryData),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  // ===== نظام الحذف الآمن (Soft Delete) =====

  Future<Map<String, dynamic>> softDeleteJournalEntry(
    int id,
    String deletedBy,
    String reason,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/journal_entries/$id/soft_delete'),
      body: json.encode({'deleted_by': deletedBy, 'reason': reason}),
    );

    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      throw _apiError(response);
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> restoreJournalEntry(
    int id,
    String restoredBy,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/journal_entries/$id/restore'),
      body: json.encode({'restored_by': restoredBy}),
    );

    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      throw _apiError(response);
    }
    throw _apiError(response);
  }

  Future<List<dynamic>> getDeletedJournalEntries() async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/journal_entries/deleted'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<void> deleteJournalEntry(int id) async {
    // الحذف النهائي (Hard Delete) - للاستخدام الإداري فقط
    final response = await _authedDelete(
      Uri.parse('$_baseUrl/journal_entries/$id'),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  // General Ledger
  // General Ledger - Updated with filters
  Future<Map<String, dynamic>> getGeneralLedgerAll({
    int? accountId,
    String? startDate,
    String? endDate,
    bool showBalances = true,
    bool karatDetail = false,
    int page = 1,
    int perPage = 2000,
  }) async {
    final queryParams = <String, String>{};

    if (accountId != null) queryParams['account_id'] = accountId.toString();
    if (startDate != null) queryParams['start_date'] = startDate;
    if (endDate != null) queryParams['end_date'] = endDate;
    queryParams['show_balances'] = showBalances.toString();
    queryParams['karat_detail'] = karatDetail.toString();
    queryParams['page'] = page.toString();
    queryParams['per_page'] = perPage.toString();

    final uri = Uri.parse(
      '$_baseUrl/general_ledger_all',
    ).replace(queryParameters: queryParams);
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // Trial Balance
  Future<Map<String, dynamic>> getTrialBalance({
    String? startDate,
    String? endDate,
    bool karatDetail = false,
    int? under,
  }) async {
    // Build query parameters
    final queryParams = <String, String>{};
    if (startDate != null) queryParams['start_date'] = startDate;
    if (endDate != null) queryParams['end_date'] = endDate;
    if (karatDetail) queryParams['karat_detail'] = 'true';
    // REPORTS ت2-1: a balance sheet's group -- its accounts and their twins
    if (under != null) queryParams['under'] = '$under';

    final uri = Uri.parse(
      '$_baseUrl/trial_balance',
    ).replace(queryParameters: queryParams);
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// The cash flow of a period, by the direct method (REPORTS ت2-3).
  Future<Map<String, dynamic>> getCashFlow({
    required String startDate,
    required String endDate,
  }) async {
    final uri = Uri.parse('$_baseUrl/reports/cash-flow').replace(
      queryParameters: {'start_date': startDate, 'end_date': endDate},
    );
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  /// The balance sheet on a day in the reports' contract (REPORTS ت2-1).
  Future<Map<String, dynamic>> getBalanceSheet({required String asOf}) async {
    final uri = Uri.parse(
      '$_baseUrl/reports/balance-sheet',
    ).replace(queryParameters: {'as_of': asOf});
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  /// The suppliers' aging on a day in the reports' contract (REPORTS ت3-2ب):
  /// [dimension] `cash` or `gold`.
  Future<Map<String, dynamic>> getSupplierAging({
    required String asOf,
    required String dimension,
  }) async {
    final uri = Uri.parse(
      '$_baseUrl/reports/supplier-aging',
    ).replace(queryParameters: {'as_of': asOf, 'dimension': dimension});
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  /// Sales analysis in the reports' contract (REPORTS ت1-2): by employee,
  /// customer, day or month; compared with the period before.
  Future<Map<String, dynamic>> getSalesAnalysis({
    String? startDate,
    String? endDate,
    String by = 'employee',
    bool compare = false,
    int? categoryId,
  }) async {
    final uri = Uri.parse('$_baseUrl/reports/sales-analysis').replace(
      queryParameters: {
        'start_date': ?startDate,
        'end_date': ?endDate,
        'by': by,
        if (compare) 'compare': 'true',
        if (categoryId != null) 'category_id': '$categoryId',
      },
    );
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  /// The pieces that sit (ADR-093): in the stock on [asOf], past [minDays].
  Future<Map<String, dynamic>> getSlowPieces({
    required String asOf,
    int minDays = 90,
    String by = 'piece',
    int? categoryId,
  }) async {
    final uri = Uri.parse('$_baseUrl/reports/slow-pieces').replace(queryParameters: {
      'as_of': asOf,
      'min_days': '$minDays',
      'by': by,
      if (categoryId != null) 'category_id': '$categoryId',
    });
    final response = await _authedGet(uri);
    if (response.statusCode == 200) return json.decode(utf8.decode(response.bodyBytes));
    throw _apiError(response);
  }

  /// What to ask the supplier for (ADR-093): the pace of the [days] before [asOf].
  Future<Map<String, dynamic>> getModelReorder({required String asOf, int days = 30, int? categoryId}) async {
    final uri = Uri.parse('$_baseUrl/reports/model-reorder').replace(queryParameters: {
      'as_of': asOf,
      'days': '$days',
      if (categoryId != null) 'category_id': '$categoryId',
    });
    final response = await _authedGet(uri);
    if (response.statusCode == 200) return json.decode(utf8.decode(response.bodyBytes));
    throw _apiError(response);
  }

  /// «تحليل القطع والمخزون» (the owner, 18 Dec 2026): the showroom's categories
  /// today -- pieces, grams, sales, how long each lasts at the [pace], what sits.
  Future<Map<String, dynamic>> getPiecesSummary({int pace = 90, int year = 365, int slowDays = 90}) async {
    final uri = Uri.parse('$_baseUrl/reports/pieces-summary')
        .replace(queryParameters: {'pace': '$pace', 'year': '$year', 'slow_days': '$slowDays'});
    final response = await _authedGet(uri);
    if (response.statusCode == 200) return json.decode(utf8.decode(response.bodyBytes));
    throw _apiError(response);
  }

  /// The showroom's gold with no piece, by place and karat, in its parts.
  Future<Map<String, dynamic>> getUncodedGold() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/reports/uncoded-gold'));
    if (response.statusCode == 200) return json.decode(utf8.decode(response.bodyBytes));
    throw _apiError(response);
  }

  /// The models' movement in a period (ADR-093): each model and size -- what
  /// was, came in, went out by which document, and what is left.
  Future<Map<String, dynamic>> getModelMovement({
    required String startDate,
    required String endDate,
    String by = 'model_size',
    int? categoryId,
  }) async {
    final uri = Uri.parse('$_baseUrl/reports/model-movement').replace(
      queryParameters: {
        'start_date': startDate,
        'end_date': endDate,
        'by': by,
        if (categoryId != null) 'category_id': '$categoryId',
      },
    );
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  /// Purchases analysis in the reports' contract (REPORTS ت4-4أ): in the
  /// books' riyals and in grams, by kind, party, employee, day, month or karat.
  Future<Map<String, dynamic>> getPurchasesAnalysis({
    String? startDate,
    String? endDate,
    String by = 'kind',
    bool compare = false,
    bool againstSales = false,
  }) async {
    final uri = Uri.parse('$_baseUrl/reports/purchases-analysis').replace(
      queryParameters: {
        'start_date': ?startDate,
        'end_date': ?endDate,
        'by': by,
        if (compare) 'compare': 'true',
        if (againstSales) 'against_sales': 'true',
      },
    );
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> getAnalyticsSummary({
    required String groupBy,
    DateTime? startDate,
    DateTime? endDate,
    bool postedOnly = true,
  }) async {
    final queryParams = <String, String>{
      'group_by': groupBy,
      'posted_only': postedOnly ? 'true' : 'false',
    };

    if (startDate != null) {
      queryParams['start_date'] = startDate.toIso8601String().split('T').first;
    }

    if (endDate != null) {
      queryParams['end_date'] = endDate.toIso8601String().split('T').first;
    }

    final uri = Uri.parse(
      '$_baseUrl/analytics/summary',
    ).replace(queryParameters: queryParams);

    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes))
          as Map<String, dynamic>;
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> getAdminDashboard() async {
    final uri = Uri.parse('$_baseUrl/dashboard/admin');
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes))
          as Map<String, dynamic>;
    } else {
      throw _apiError(response);
    }
  }

  /// Where the business stands, beside the dashboard (DASH-10): its own
  /// request, so the dashboard draws without waiting for it.
  Future<Map<String, dynamic>> getAdminDashboardStanding() async {
    final uri = Uri.parse('$_baseUrl/dashboard/admin/standing');
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes))
          as Map<String, dynamic>;
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> getSystemAlerts({
    String? severity,
    bool? reviewed,
  }) async {
    final queryParams = <String, String>{};
    if (severity != null && severity.trim().isNotEmpty) {
      queryParams['severity'] = severity.trim().toLowerCase();
    }
    if (reviewed != null) {
      queryParams['reviewed'] = reviewed ? 'true' : 'false';
    }

    final uri = Uri.parse(
      '$_baseUrl/system-alerts',
    ).replace(queryParameters: queryParams.isEmpty ? null : queryParams);

    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes))
          as Map<String, dynamic>;
    } else {
      throw _apiError(response);
    }
  }

  /// What the nightly checks and the schedulers found (ADR-030). Read-only.
  /// Each kind's meaning comes with it (`kinds`), and each finding a readable
  /// subject (`subject_label`) -- the screen invents neither.
  Future<Map<String, dynamic>> getReconciliationFindings({String status = 'open'}) async {
    final uri = Uri.parse('$_baseUrl/reconciliation/findings')
        .replace(queryParameters: {'status': status});
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    }
    throw _apiError(response);
  }

  /// VAT returns (ADR-043 rule 5): the filed ones, a period's preview, filing it.
  /// A refusal (a period not over, overlapping one filed) carries the server's reason.
  Future<List<Map<String, dynamic>>> getVatReturns() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/vat-returns'));
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
    return (json.decode(utf8.decode(response.bodyBytes)) as List)
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// [filedOutputVat]/[filedInputVat]: the return's own figures, as the accountant filed it
  /// (ADR-089) -- required by the server while sales carry no VAT; null leaves the books'.
  Future<Map<String, dynamic>> previewVatReturn(String start, String end,
          {num? filedOutputVat, num? filedInputVat}) =>
      _vatReturn('$_baseUrl/vat-returns/preview', start, end, filedOutputVat, filedInputVat);

  Future<Map<String, dynamic>> fileVatReturn(String start, String end,
          {num? filedOutputVat, num? filedInputVat}) =>
      _vatReturn('$_baseUrl/vat-returns', start, end, filedOutputVat, filedInputVat);

  Future<Map<String, dynamic>> _vatReturn(
      String url, String start, String end, num? filedOutputVat, num? filedInputVat) async {
    final response = await _authedPost(
      Uri.parse(url),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({
        'start': start,
        'end': end,
        if (filedOutputVat != null) 'filed_output_vat': filedOutputVat,
        if (filedInputVat != null) 'filed_input_vat': filedInputVat,
      }),
    );
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw _apiError(response);
    }
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  // ── Period expenses and the period lock (ADR-090) ─────────────────────────
  // The figures are the server's: accrued, paid and the balance are derived
  // there; a refusal carries its reason (ApiException.message, .details).

  Future<Map<String, dynamic>> _json(http.Response response, {Set<int> ok = const {200}}) async {
    if (!ok.contains(response.statusCode)) throw _apiError(response);
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  Future<List<Map<String, dynamic>>> getPeriodExpenses({String? asOf}) async {
    final uri = Uri.parse('$_baseUrl/period-expenses')
        .replace(queryParameters: {if (asOf != null) 'as_of': asOf});
    final response = await _authedGet(uri);
    if (response.statusCode != 200) throw _apiError(response);
    return (json.decode(utf8.decode(response.bodyBytes)) as List)
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// One expense with its schedule and its revisions.
  Future<Map<String, dynamic>> getPeriodExpense(int id) async =>
      _json(await _authedGet(Uri.parse('$_baseUrl/period-expenses/$id')));

  Future<Map<String, dynamic>> createPeriodExpense({
    required String description,
    required int expenseAccountId,
    required num amount,
    required String periodStart,
    required String periodEnd,
  }) async =>
      _json(
        await _authedPost(
          Uri.parse('$_baseUrl/period-expenses'),
          headers: {'Content-Type': 'application/json; charset=UTF-8'},
          body: json.encode({
            'description': description,
            'expense_account_id': expenseAccountId,
            'amount': amount,
            'period_start': periodStart,
            'period_end': periodEnd,
          }),
        ),
        ok: const {201},
      );

  /// A new amount or period (law 7): the posted months stay, the next month takes the difference.
  Future<Map<String, dynamic>> editPeriodExpense(int id,
          {required String reason, num? amount, String? periodStart, String? periodEnd}) async =>
      _json(await _authedPut(
        Uri.parse('$_baseUrl/period-expenses/$id'),
        headers: {'Content-Type': 'application/json; charset=UTF-8'},
        body: json.encode({
          'reason': reason,
          if (amount != null) 'amount': amount,
          if (periodStart != null) 'period_start': periodStart,
          if (periodEnd != null) 'period_end': periodEnd,
        }),
      ));

  Future<Map<String, dynamic>> cancelPeriodExpense(int id, {required String reason}) async => _json(
        await _authedPost(
          Uri.parse('$_baseUrl/period-expenses/$id/cancel'),
          headers: {'Content-Type': 'application/json; charset=UTF-8'},
          body: json.encode({'reason': reason}),
        ),
      );

  /// The month-end action (law 6): a preview without [apply], then applied.
  Future<Map<String, dynamic>> accruePeriodExpenses(String through, {bool apply = false}) async => _json(
        await _authedPost(
          Uri.parse('$_baseUrl/period-expenses/accrue'),
          headers: {'Content-Type': 'application/json; charset=UTF-8'},
          body: json.encode({'through': through, 'apply': apply}),
        ),
        ok: const {200, 201},
      );

  /// The lock now and every move of it.
  Future<Map<String, dynamic>> getPeriodLock() async =>
      _json(await _authedGet(Uri.parse('$_baseUrl/period-lock')));

  /// What waits in the months a lock through [through] would close.
  Future<Map<String, dynamic>> getPeriodLockPending(String through) async => _json(
      await _authedGet(Uri.parse('$_baseUrl/period-lock/pending').replace(queryParameters: {'through': through})));

  /// Move the lock: [closedThrough] a month's last day, or null to open all. A
  /// refusal for what waits (409 pending_in_period) carries the list in its details.
  Future<Map<String, dynamic>> movePeriodLock(
          {required String? closedThrough, required String reason, bool acceptPending = false}) async =>
      _json(
        await _authedPost(
          Uri.parse('$_baseUrl/period-lock'),
          headers: {'Content-Type': 'application/json; charset=UTF-8'},
          body: json.encode({'closed_through': closedThrough, 'reason': reason, 'accept_pending': acceptPending}),
        ),
        ok: const {201},
      );

  Future<Map<String, dynamic>> reviewSystemAlert(int alertId) async {
    final uri = Uri.parse('$_baseUrl/system-alerts/$alertId/review');
    final response = await _authedPut(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes))
          as Map<String, dynamic>;
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> getIncomeStatementReport({
    DateTime? startDate,
    DateTime? endDate,
    String groupBy = 'month',
    bool includeUnposted = false,
  }) async {
    final queryParams = <String, String>{'group_by': groupBy};

    if (startDate != null) {
      queryParams['start_date'] = startDate.toIso8601String().split('T').first;
    }

    if (endDate != null) {
      queryParams['end_date'] = endDate.toIso8601String().split('T').first;
    }

    if (includeUnposted) {
      queryParams['include_unposted'] = 'true';
    }

    final uri = Uri.parse(
      '$_baseUrl/reports/income_statement',
    ).replace(queryParameters: queryParams);

    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      return {'summary': {}, 'series': []};
    } else {
      throw _apiError(response);
    }
  }

  /// «مركز التسكير» (ADR-048): ريالات المبيعات المنتظرة أن تعود ذهبًا، وقيمتها
  /// بسعر شراء المحل، ولكل بيع مفتوح نصيبه، وآخر التسكير، وأين الريالات.
  Future<Map<String, dynamic>> getWeightPosition({DateTime? asOf}) async {
    final uri = Uri.parse('$_baseUrl/reports/weight-position').replace(
      queryParameters: asOf == null ? null : {'as_of': asOf.toIso8601String().split('T').first},
    );
    final response = await _authedGet(uri);
    if (response.statusCode != 200) _throwSettlementError(response);
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  /// «التسكير الآن» للوحة المدير (ADR-048): المنتظر وما يشتريه، وأثر السعر،
  /// وانتظار أقدم بيع مع تنبيه المالك، ومحقَّق الشهر. null لمن لا يقرأ التقارير
  /// المالية.
  Future<Map<String, dynamic>?> getWeightPositionSummary() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/reports/weight-position/summary'));
    if (response.statusCode == 403) return null;
    if (response.statusCode != 200) _throwSettlementError(response);
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  /// بيع واحد في التسكير: ريالاته، وما رُدّ منها وما أُغلق (وبماذا) وما ينتظر
  /// (ADR-048 المرحلة 3أ). null لما ليس بيعًا مرحَّلًا قائمًا، أو لمن لا يقرأ
  /// التقارير المالية.
  Future<Map<String, dynamic>?> getSaleWeightClosing(int invoiceId) async {
    final response = await _authedGet(Uri.parse('$_baseUrl/reports/weight-position/sale/$invoiceId'));
    if (response.statusCode == 404 || response.statusCode == 403) return null;
    if (response.statusCode != 200) _throwSettlementError(response);
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  /// الربح الوزني لفترة بطبقاته الخمس، ولكل شهر منها (ADR-048).
  Future<Map<String, dynamic>> getWeightPerformance({
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    final uri = Uri.parse('$_baseUrl/reports/weight-performance').replace(queryParameters: {
      'start_date': startDate.toIso8601String().split('T').first,
      'end_date': endDate.toIso8601String().split('T').first,
    });
    final response = await _authedGet(uri);
    if (response.statusCode != 200) _throwSettlementError(response);
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  /// *cancel*: ended when a newer period's request starts (the dashboard).
  Future<Map<String, dynamic>> getGramProfitReport({
    required DateTime startDate,
    required DateTime endDate,
    ApiCancelToken? cancel,
  }) async {
    final uri = Uri.parse('$_baseUrl/reports/gram_profit').replace(
      queryParameters: {
        'start_date': startDate.toIso8601String().split('T').first,
        'end_date': endDate.toIso8601String().split('T').first,
      },
    );
    final response = await _authedGet(uri, cancel: cancel);
    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      return {};
    } else {
      throw _apiError(response);
    }
  }

  // ---------------------------------------------------------------------------
  // Category Weight Tracking (جرد الأوزان حسب التصنيف)
  // ---------------------------------------------------------------------------
  /// Endpoint: GET /category-weight/balances?safe_box_id=&category_id=
  Future<List<Map<String, dynamic>>> getCategoryWeightBalances({
    int? safeBoxId,
    int? categoryId,
    int? karat,
    bool groupByKarat = false,
    String? goldType,
  }) async {
    final queryParams = <String, String>{};
    if (safeBoxId != null) queryParams['safe_box_id'] = safeBoxId.toString();
    if (categoryId != null) queryParams['category_id'] = categoryId.toString();
    if (karat != null) queryParams['karat'] = karat.toString();
    if (groupByKarat) queryParams['group_by_karat'] = 'true';
    if (goldType != null && goldType.trim().isNotEmpty) {
      queryParams['gold_type'] = goldType.trim();
    }

    final uri = Uri.parse(
      '$_baseUrl/category-weight/balances',
    ).replace(queryParameters: queryParams.isEmpty ? null : queryParams);

    final response = await _authedGet(uri);
    if (response.statusCode != 200) {
      throw _apiError(response);
    }

    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (decoded is List) {
      return decoded.whereType<Map<String, dynamic>>().toList(growable: false);
    }

    return const [];
  }

  /// Endpoint: GET /category-weight/movements?safe_box_id=&category_id=&invoice_id=&limit=
  Future<List<Map<String, dynamic>>> getCategoryWeightMovements({
    int? safeBoxId,
    int? categoryId,
    int? invoiceId,
    int? karat,
    String? goldType,
    DateTime? startDate,
    DateTime? endDate,
    int limit = 200,
  }) async {
    final queryParams = <String, String>{'limit': limit.toString()};
    if (safeBoxId != null) queryParams['safe_box_id'] = safeBoxId.toString();
    if (categoryId != null) queryParams['category_id'] = categoryId.toString();
    if (invoiceId != null) queryParams['invoice_id'] = invoiceId.toString();
    if (karat != null) queryParams['karat'] = karat.toString();
    if (goldType != null && goldType.trim().isNotEmpty) {
      queryParams['gold_type'] = goldType.trim();
    }
    if (startDate != null) {
      queryParams['start_date'] = startDate.toIso8601String().split('T').first;
    }
    if (endDate != null) {
      queryParams['end_date'] = endDate.toIso8601String().split('T').first;
    }

    final uri = Uri.parse(
      '$_baseUrl/category-weight/movements',
    ).replace(queryParameters: queryParams);

    final response = await _authedGet(uri);
    if (response.statusCode != 200) {
      throw _apiError(response);
    }

    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (decoded is List) {
      return decoded.whereType<Map<String, dynamic>>().toList(growable: false);
    }

    return const [];
  }

  /// The gold price's history in the reports' contract (REPORTS ت5-4): by
  /// day, week or month, in Riyadh's days.
  Future<Map<String, dynamic>> getGoldPriceHistoryReport({
    required String startDate,
    required String endDate,
    String by = 'day',
  }) async {
    final uri = Uri.parse('$_baseUrl/reports/gold_price_history').replace(
      queryParameters: {'start_date': startDate, 'end_date': endDate, 'by': by},
    );
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  /// The shop's gold by its place on a day in the reports' contract
  /// (REPORTS ت5-2): the balance sheet's assets in grams, place by place.
  Future<Map<String, dynamic>> getGoldByPlace({required String asOf}) async {
    final uri = Uri.parse(
      '$_baseUrl/reports/gold-by-place',
    ).replace(queryParameters: {'as_of': asOf});
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> getEmployeeScrapLedgerReport({
    DateTime? startDate,
    DateTime? endDate,
    int? branchId,
    bool includeUnposted = true,
    bool includeUnassigned = true,
  }) async {
    final queryParams = <String, String>{};

    if (startDate != null) {
      queryParams['start_date'] = startDate.toIso8601String().split('T').first;
    }

    if (endDate != null) {
      queryParams['end_date'] = endDate.toIso8601String().split('T').first;
    }

    if (branchId != null) {
      queryParams['branch_id'] = branchId.toString();
    }

    if (includeUnposted) {
      queryParams['include_unposted'] = 'true';
    }

    if (!includeUnassigned) {
      queryParams['include_unassigned'] = 'false';
    }

    final uri = Uri.parse(
      '$_baseUrl/reports/employee_scrap_ledger',
    ).replace(queryParameters: queryParams.isEmpty ? null : queryParams);

    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // Hybrid System - Customer & Supplier Code Methods

  /// Get next available customer code (C-000001, C-000002, ...)
  Future<Map<String, dynamic>> getNextCustomerCode() async {
    final response = await http.get(
          Uri.parse('$_baseUrl/customers/next-code'),
          headers: _jsonHeaders(token: await _requireAuthToken()),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Get next available supplier code (S-000001, S-000002, ...)
  Future<Map<String, dynamic>> getNextSupplierCode() async {
    final response = await http.get(
          Uri.parse('$_baseUrl/suppliers/next-code'),
          headers: _jsonHeaders(token: await _requireAuthToken()),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // Settings Methods
  Future<Map<String, dynamic>> getSettings() async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/settings').replace(
        queryParameters: {'_ts': '${DateTime.now().millisecondsSinceEpoch}'},
      ),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// معالجة أجور المصنعية، وحساب مخزونها ورصيده (ADR-039): ما يتركه تغييرها.
  Future<Map<String, dynamic>> getWageTreatment() async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/settings/wage-treatment'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// نقل حركات الكسر التاريخية من صندوق الكسر لخزائن الموظفين الصحيحة
  Future<Map<String, dynamic>> migrateScrapGoldToEmployeeSafes() async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/admin/migrate-scrap-gold-to-employee-safes'),
      headers: _jsonHeaders(token: token),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    }
    throw _apiError(response);
  }

  /// مزامنة القيود اليتيمة — ترحيل قيود مرتبطة بفواتير مرحّلة لكنها غير مرحّلة
  Future<Map<String, dynamic>> syncOrphanJournalEntries() async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/admin/sync-orphan-entries'),
      headers: _jsonHeaders(token: token),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    }
    throw _apiError(response);
  }

  /// {key: the id of its last change} -- what a save names as seen (ADR-102).
  Future<Map<String, int>> getSettingsVersions() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/settings/versions'));
    if (response.statusCode != 200) throw _apiError(response);
    final raw = (json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>)['versions'] as Map? ?? {};
    return {for (final e in raw.entries) '${e.key}': (e.value as num).toInt()};
  }

  /// Save what changed at the versions seen (ADR-102): a key moved since is a
  /// 409 settings_conflict (details: conflicts), a financial key without its
  /// permission a 403, without its reason a 400 -- each an [ApiException].
  Future<Map<String, dynamic>> patchSettings({
    required Map<String, dynamic> changes,
    required Map<String, int> versions,
    String? reason,
  }) async {
    final response = await _authedPatch(
      Uri.parse('$_baseUrl/settings'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({
        'changes': changes,
        'versions': versions,
        if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
      }),
    );
    if (response.statusCode != 200) throw _apiError(response);
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> updateSettings(Map<String, dynamic> settingsData) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/settings'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(settingsData),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  /// إعدادات التسكير الوزني (auto-close)
  Future<Map<String, dynamic>> getWeightClosingSettings() async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/weight-closing/settings'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> updateWeightClosingSettings(
    Map<String, dynamic> payload,
  ) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/weight-closing/settings'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(payload),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // System Methods

  /// إعادة تهيئة النظام مع دعم خيارات متعددة
  Future<Map<String, dynamic>> resetSystem({
    String? resetType,
    String? confirmToken,
  }) async {
    final body = <String, dynamic>{};
    if (resetType != null) {
      body['reset_type'] = resetType;
    }
    if (confirmToken != null && confirmToken.trim().isNotEmpty) {
      body['confirm'] = confirmToken.trim();
    }

    final response = await _authedPost(
      Uri.parse('$_baseUrl/system/reset'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(body),
    );

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// الحصول على معلومات النظام قبل إعادة التهيئة
  Future<Map<String, dynamic>> getSystemResetInfo() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/system/reset/info'));

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// تصفير أو إعادة بناء متوسط التكلفة المتحرك
  Future<Map<String, dynamic>> resetGoldCosting({
    required String mode,
    int? limit,
  }) async {
    final Map<String, dynamic> payload = {'mode': mode};
    if (limit != null) {
      payload['limit'] = limit;
    }

    final response = await _authedPost(
      Uri.parse('$_baseUrl/gold-costing/reset'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(payload),
    );

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // Return Invoice Methods (New)

  /// Get returnable invoices with optional filters
  /// The invoices a return may be of, found on the server a page at a time
  /// (the return audit, M3): posted, each with what remains of it.
  Future<Map<String, dynamic>> getReturnableInvoices({
    String? invoiceType,
    int? customerId,
    int? supplierId,
    String? search,
    int page = 1,
    int perPage = 20,
  }) async {
    final Map<String, String> queryParams = {
      'page': '$page',
      'per_page': '$perPage',
    };
    if (invoiceType != null) queryParams['invoice_type'] = invoiceType;
    if (customerId != null) queryParams['customer_id'] = customerId.toString();
    if (supplierId != null) queryParams['supplier_id'] = supplierId.toString();
    if (search != null && search.trim().isNotEmpty) queryParams['search'] = search.trim();

    final uri = Uri.parse(
      '$_baseUrl/invoices/returnable',
    ).replace(queryParameters: queryParams.isNotEmpty ? queryParams : null);

    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Check if an invoice can be returned
  Future<Map<String, dynamic>> checkCanReturn(int invoiceId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/invoices/$invoiceId/can-return'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Get all returns for a specific invoice
  /// What a return of the invoice may still give back, line by line and in
  /// cash (GET /invoices/{id}/return-lines; the owner, 11 Nov 2026).
  Future<Map<String, dynamic>> getReturnLines(int invoiceId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/invoices/$invoiceId/return-lines'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> getInvoiceReturns(int invoiceId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/invoices/$invoiceId/returns'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // ============================================================================
  // Vouchers Methods (سندات القبض والصرف)
  // ============================================================================

  /// Get all vouchers with optional filters and pagination
  Future<Map<String, dynamic>> getVouchers({
    int page = 1,
    int perPage = 20,
    String? type, // receipt, payment, adjustment
    String? status, // active, cancelled
    String? dateFrom,
    String? dateTo,
    String? search,
    String? searchType,
    String? creator,
    String? party,
    String? sortBy,
    String? sortOrder,
    String? referenceType, // invoice, voucher, journal_entry, manual
    int? referenceId,
    bool includeCancelled = false,
  }) async {
    final Map<String, String> queryParameters = {
      if (includeCancelled) 'include_cancelled': '1',
      'page': page.toString(),
      'per_page': perPage.toString(),
    };

    if (type != null && type != 'all') {
      queryParameters['type'] = type;
    }
    if (status != null && status != 'all') {
      queryParameters['status'] = status;
    }
    if (dateFrom != null) {
      queryParameters['date_from'] = dateFrom;
    }
    if (dateTo != null) {
      queryParameters['date_to'] = dateTo;
    }
    if (search != null && search.isNotEmpty) {
      queryParameters['search'] = search;
    }
    if (searchType != null && searchType.isNotEmpty && searchType != 'all') {
      queryParameters['search_type'] = searchType;
    }
    if (creator != null && creator.isNotEmpty) {
      queryParameters['creator'] = creator;
    }
    if (party != null && party.isNotEmpty) {
      queryParameters['party'] = party;
    }
    if (sortBy != null && sortBy.isNotEmpty) {
      queryParameters['sort_by'] = sortBy;
    }
    if (sortOrder != null && sortOrder.isNotEmpty) {
      queryParameters['sort_order'] = sortOrder;
    }

    if (referenceType != null && referenceType.isNotEmpty) {
      queryParameters['reference_type'] = referenceType;
    }
    if (referenceId != null) {
      queryParameters['reference_id'] = referenceId.toString();
    }

    final uri = Uri.parse(
      '$_baseUrl/vouchers',
    ).replace(queryParameters: queryParameters);
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  Future<List<Map<String, dynamic>>> getVouchersForInvoice(
    int invoiceId, {
    int page = 1,
    int perPage = 50,
  }) async {
    final result = await getVouchers(
      page: page,
      perPage: perPage,
      referenceType: 'invoice',
      referenceId: invoiceId,
    );
    final raw = result['vouchers'];
    if (raw is List) {
      return raw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return <Map<String, dynamic>>[];
  }

  /// Get single voucher by ID
  Future<Map<String, dynamic>> getVoucher(int voucherId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/vouchers/$voucherId'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Create new voucher
  Future<Map<String, dynamic>> createVoucher(
    Map<String, dynamic> voucherData,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/vouchers'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(voucherData),
    );
    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// How a supplier payment would spread over the chosen invoices, oldest
  /// first (VOUCHER-ATTR-1): the server's plan, shown before saving.
  /// [gold] is [{'karat', 'weight'}]. Writes nothing.
  Future<Map<String, dynamic>> getSupplierPaymentPlan({
    required int supplierId,
    required List<int> invoiceIds,
    required double cash,
    required List<Map<String, dynamic>> gold,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/suppliers/$supplierId/payment-plan'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({'invoice_ids': invoiceIds, 'cash': cash, 'gold': gold}),
    );
    if (response.statusCode == 200) {
      return Map<String, dynamic>.from(
        json.decode(utf8.decode(response.bodyBytes)) as Map,
      );
    }
    throw _apiError(response);
  }

  /// The saved vouchers that look like [voucherData] -- the same party, type
  /// and amount or weight within 30 days (VOUCHER-UX-1). Writes nothing.
  Future<List<Map<String, dynamic>>> similarVouchers(
    Map<String, dynamic> voucherData,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/vouchers/similar'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(voucherData),
    );
    if (response.statusCode == 200) {
      final body = json.decode(utf8.decode(response.bodyBytes)) as Map;
      return [
        for (final row in (body['similar'] as List? ?? const []))
          if (row is Map) Map<String, dynamic>.from(row),
      ];
    }
    throw _apiError(response);
  }

  /// Approve a pending voucher (creates journal entry on backend)
  Future<Map<String, dynamic>> approveVoucher(
    int voucherId, {
    String? approvedBy,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/vouchers/$voucherId/approve'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({'approved_by': approvedBy ?? 'user'}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // ---------------------------------------------------------------------------
  // Shift Closing (Gold)
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> getShiftClosingGoldSummary({
    String? from,
    String? to,
  }) async {
    final queryParams = <String, String>{};
    if (from != null && from.trim().isNotEmpty) queryParams['from'] = from;
    if (to != null && to.trim().isNotEmpty) queryParams['to'] = to;

    final uri = Uri.parse(
      '$_baseUrl/shift-closing/summary-gold',
    ).replace(queryParameters: queryParams.isEmpty ? null : queryParams);

    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  /// Update existing voucher
  Future<Map<String, dynamic>> updateVoucher(
    int voucherId,
    Map<String, dynamic> voucherData,
  ) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/vouchers/$voucherId'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(voucherData),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Delete voucher
  Future<void> deleteVoucher(int voucherId) async {
    final response = await _authedDelete(
      Uri.parse('$_baseUrl/vouchers/$voucherId'),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  /// Cancel voucher
  Future<Map<String, dynamic>> cancelVoucher(
    int voucherId,
    String reason,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/vouchers/$voucherId/cancel'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({'reason': reason}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Get vouchers statistics
  Future<Map<String, dynamic>> getVouchersStats() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/vouchers/stats'));
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // ========================================
  // 💳 Payment Methods APIs
  // ========================================

  /// جلب جميع وسائل الدفع
  Future<List<dynamic>> getPaymentMethods() async {
    final response = await http.get(
          Uri.parse('$_baseUrl/payment-methods'),
          headers: _jsonHeaders(token: await _requireAuthToken()),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// جلب وسائل الدفع النشطة فقط
  /// The active methods, in their order; with [invoiceType], only those set
  /// for it (PAY-TYPES-1 -- the server holds an invoice to the same setting).
  Future<List<dynamic>> getActivePaymentMethods({String? invoiceType}) async {
    final response = await http.get(
      Uri.parse('$_baseUrl/payment-methods/active').replace(
        queryParameters: invoiceType == null
            ? null
            : {'invoice_type': invoiceType},
      ),
      headers: _jsonHeaders(token: await _requireAuthToken()),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// تصحيح وسيلة الدفع لدفعة فاتورة (قبل التسوية فقط).
  /// correctionAmount اختياري: إن كان أقل من مبلغ الدفعة الكامل، يُقسَّم
  /// الصف الأصلي بين الوسيلتين بدل تصحيحه بالكامل (انظر is_partial في الرد).
  Future<Map<String, dynamic>> correctInvoicePaymentMethod({
    required int invoiceId,
    required int paymentId,
    required int newPaymentMethodId,
    required String reason,
    double? correctionAmount,
    int? installments,
  }) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/invoices/$invoiceId/payments/$paymentId/correct-method'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: json.encode({
        'new_payment_method_id': newPaymentMethodId,
        'reason': reason,
        if (correctionAmount != null) 'correction_amount': correctionAmount,
        if (installments != null) 'installments': installments,
      }),
    );
    final data = json.decode(utf8.decode(response.bodyBytes));
    if (response.statusCode == 200) return data as Map<String, dynamic>;
    throw ApiException.text(
      (data is Map ? data['message'] ?? data['error'] : null) ??
          'Failed to correct payment method',
    );
  }

  /// تقسيم دفعة فاتورة واحدة بين 2+ وسائل دفع دفعة واحدة (atomic) — بديل عن
  /// استدعاء correctInvoicePaymentMethod عدة مرات. كل عنصر في splits:
  /// `{'payment_method_id': int, 'amount': double}`.
  Future<Map<String, dynamic>> splitInvoicePaymentMethod({
    required int invoiceId,
    required int paymentId,
    required String reason,
    required List<Map<String, dynamic>> splits,
  }) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/invoices/$invoiceId/payments/$paymentId/correct-method'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: json.encode({
        'reason': reason,
        'splits': splits,
      }),
    );
    final data = json.decode(utf8.decode(response.bodyBytes));
    if (response.statusCode == 200) return data as Map<String, dynamic>;
    throw ApiException.text(
      (data is Map ? data['message'] ?? data['error'] : null) ??
          'Failed to split payment method',
    );
  }

  /// جلب الحسابات البنكية المتاحة
  Future<List<dynamic>> getBankAccounts() async {
    final response = await http.get(
      Uri.parse('$_baseUrl/payment-methods/bank-accounts'),
      headers: _jsonHeaders(token: await _requireAuthToken()),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// جلب أنواع الفواتير المتاحة لوسائل الدفع
  Future<Map<String, dynamic>> getPaymentInvoiceTypeOptions() async {
    final response = await http.get(
      Uri.parse('$_baseUrl/payment-methods/invoice-types'),
      headers: _jsonHeaders(token: await _requireAuthToken()),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// إضافة وسيلة دفع جديدة
  Future<Map<String, dynamic>> createPaymentMethod({
    required String paymentType,
    required String name,
    int? parentAccountId, // 🆕 أصبح اختياري للتوافق
    int? defaultSafeBoxId, // 🆕 الخزينة الافتراضية
    double commissionRate = 0.0,
    double commissionFixedAmount = 0.0,
    int settlementDays = 0, // 🆕
    bool autoSettlementEnabled = false,
    String settlementScheduleType = 'days',
    int? settlementWeekday,
    int? settlementBankSafeBoxId,
    int? feeExpenseAccountId,
    double minSettlementAmount = 0.0,
    String settlementMode = 'bulk',
    int depositDelayDays = 0,
    String depositScheduleType = 'days',
    int? depositWeekday,
    List<int> bankWeekendDays = const [],
    bool skipPublicHolidays = false,
    bool isActive = true,
    List<String>? applicableInvoiceTypes,
    double? depositFixedFee,
    bool? commissionPerOrder,
    List<Map<String, dynamic>>? plans,
    bool? depositConfirmationRequired,
    double? depositDifferenceAllowed,
    String? commissionRounding,
    double? commissionRefundableRate,
    // ADR-101: the first month the company issues monthly tax invoices
    // ('YYYY-MM-01'); '' -- it issues none; null -- left as it is.
    String? taxInvoiceFrom,
  }) async {
    final payload = <String, dynamic>{
      // ADR-100: the fee a deposit, order by order, the plans, and the
      // deposit's confirmation.
      if (taxInvoiceFrom != null) 'tax_invoice_from': taxInvoiceFrom,
      if (depositFixedFee != null) 'deposit_fixed_fee': depositFixedFee,
      if (commissionPerOrder != null) 'commission_per_order': commissionPerOrder,
      if (plans != null) 'plans': plans,
      if (depositConfirmationRequired != null) 'deposit_confirmation_required': depositConfirmationRequired,
      if (depositDifferenceAllowed != null) 'deposit_difference_allowed': depositDifferenceAllowed,
      if (commissionRounding != null) 'commission_rounding': commissionRounding,
      if (commissionRefundableRate != null) 'commission_refundable_rate': commissionRefundableRate,
      'bank_weekend_days': bankWeekendDays,
      'skip_public_holidays': skipPublicHolidays,
      'payment_type': paymentType,
      'name': name,
      'commission_rate': commissionRate,
      'commission_fixed_amount': commissionFixedAmount,
      'settlement_days': settlementDays,
      'auto_settlement_enabled': autoSettlementEnabled,
      'settlement_schedule_type': settlementScheduleType,
      'settlement_weekday': settlementWeekday,
      'settlement_bank_safe_box_id': settlementBankSafeBoxId,
      'min_settlement_amount': minSettlementAmount,
      'settlement_mode': settlementMode,
      'deposit_delay_days': depositDelayDays,
      'deposit_schedule_type': depositScheduleType,
      'deposit_weekday': depositWeekday,
      'is_active': isActive,
    };
    if (defaultSafeBoxId != null) {
      payload['default_safe_box_id'] = defaultSafeBoxId;
    } else if (parentAccountId != null) {
      // للتوافق مع الكود القديم
      payload['parent_account_id'] = parentAccountId;
    }

    if (applicableInvoiceTypes != null && applicableInvoiceTypes.isNotEmpty) {
      payload['applicable_invoice_types'] = applicableInvoiceTypes;
    }

    // إرسال حساب مصروف العمولة (اختياري)
    payload['fee_expense_account_id'] = feeExpenseAccountId;

    final response = await http.post(
      Uri.parse('$_baseUrl/payment-methods'),
      headers: _jsonHeaders(token: await _requireAuthToken()),
      body: json.encode(payload),
    );
    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// تعديل وسيلة دفع
  Future<Map<String, dynamic>> updatePaymentMethod(
    int id, {
    required String paymentType,
    required String name,
    required double commissionRate,
    double? commissionFixedAmount,
    int settlementDays = 0,
    bool? autoSettlementEnabled,
    String? settlementScheduleType,
    int? settlementWeekday,
    int? settlementBankSafeBoxId,
    int? feeExpenseAccountId,
    double minSettlementAmount = 0.0,
    String settlementMode = 'bulk',
    int depositDelayDays = 0,
    String depositScheduleType = 'days',
    int? depositWeekday,
    List<int>? bankWeekendDays,
    bool? skipPublicHolidays,
    required bool isActive,
    int? defaultSafeBoxId,
    List<String>? applicableInvoiceTypes,
    double? depositFixedFee,
    bool? commissionPerOrder,
    List<Map<String, dynamic>>? plans,
    bool? depositConfirmationRequired,
    double? depositDifferenceAllowed,
    String? commissionRounding,
    double? commissionRefundableRate,
    // ADR-101: the first month the company issues monthly tax invoices
    // ('YYYY-MM-01'); '' -- it issues none; null -- left as it is.
    String? taxInvoiceFrom,
  }) async {
    final payload = <String, dynamic>{
      // ADR-100: the fee a deposit, order by order, the plans, and the
      // deposit's confirmation.
      if (taxInvoiceFrom != null) 'tax_invoice_from': taxInvoiceFrom,
      if (depositFixedFee != null) 'deposit_fixed_fee': depositFixedFee,
      if (commissionPerOrder != null) 'commission_per_order': commissionPerOrder,
      if (plans != null) 'plans': plans,
      if (depositConfirmationRequired != null) 'deposit_confirmation_required': depositConfirmationRequired,
      if (depositDifferenceAllowed != null) 'deposit_difference_allowed': depositDifferenceAllowed,
      if (commissionRounding != null) 'commission_rounding': commissionRounding,
      if (commissionRefundableRate != null) 'commission_refundable_rate': commissionRefundableRate,
      'payment_type': paymentType,
      'name': name,
      'commission_rate': commissionRate,
      'settlement_days': settlementDays,
      'is_active': isActive,
      // Always include to allow clearing (null) explicitly.
      'default_safe_box_id': defaultSafeBoxId,
    };

    if (commissionFixedAmount != null) {
      payload['commission_fixed_amount'] = commissionFixedAmount;
    }

    if (autoSettlementEnabled != null) {
      payload['auto_settlement_enabled'] = autoSettlementEnabled;
    }
    if (settlementScheduleType != null) {
      payload['settlement_schedule_type'] = settlementScheduleType;
    }
    if (settlementWeekday != null || settlementScheduleType == 'weekday') {
      // Send weekday when provided, and allow clearing by sending null explicitly.
      payload['settlement_weekday'] = settlementWeekday;
    }
    if (settlementBankSafeBoxId != null || (autoSettlementEnabled == true)) {
      payload['settlement_bank_safe_box_id'] = settlementBankSafeBoxId;
    }

    // إرسال حساب مصروف العمولة (يُسمح بإرسال null لمسح الربط)
    payload['fee_expense_account_id'] = feeExpenseAccountId;
    payload['min_settlement_amount'] = minSettlementAmount;
    payload['settlement_mode'] = settlementMode;
    payload['deposit_delay_days'] = depositDelayDays;
    payload['deposit_schedule_type'] = depositScheduleType;
    payload['deposit_weekday'] = depositWeekday;
    if (bankWeekendDays != null) payload['bank_weekend_days'] = bankWeekendDays;
    if (skipPublicHolidays != null) {
      payload['skip_public_holidays'] = skipPublicHolidays;
    }

    if (applicableInvoiceTypes != null && applicableInvoiceTypes.isNotEmpty) {
      payload['applicable_invoice_types'] = applicableInvoiceTypes;
    }

    final response = await http.put(
      Uri.parse('$_baseUrl/payment-methods/$id'),
      headers: _jsonHeaders(token: await _requireAuthToken()),
      body: json.encode(payload),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// What a schedule does to the next sale days -- the server's computation
  /// (ADR-037): the screen previews it and computes no date itself.
  /// Returns {'summary', 'rows': [{sale_day, close_day, deposit_day, ...}]},
  /// or throws with the server's Arabic message.
  Future<Map<String, dynamic>> previewPaymentMethodSchedule(
    Map<String, dynamic> schedule,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/payment-methods/schedule-preview'),
      body: json.encode(schedule),
    );
    final body = json.decode(utf8.decode(response.bodyBytes));
    if (response.statusCode == 200 && body is Map<String, dynamic>) return body;
    throw ApiException.text(
      (body is Map ? body['message'] : null) ?? 'تعذّرت معاينة الجدول',
    );
  }

  /// The public holiday calendar a method may skip (ADR-037).
  Future<List<Map<String, dynamic>>> getPublicHolidays() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/public-holidays'));
    if (response.statusCode != 200) {
      throw ApiException.text('تعذّر تحميل الإجازات');
    }
    final body = json.decode(utf8.decode(response.bodyBytes));
    return ((body['holidays'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<Map<String, dynamic>> addPublicHoliday({
    required String date,
    required String name,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/public-holidays'),
      body: json.encode({'date': date, 'name': name}),
    );
    final body = json.decode(utf8.decode(response.bodyBytes));
    if (response.statusCode == 201) return body['holiday'] as Map<String, dynamic>;
    throw ApiException.text(
      (body is Map ? body['message'] : null) ?? 'تعذّرت إضافة الإجازة',
    );
  }

  Future<void> deletePublicHoliday(int id) async {
    final response = await _authedDelete(
      Uri.parse('$_baseUrl/public-holidays/$id'),
    );
    if (response.statusCode != 200) {
      throw ApiException.text('تعذّر حذف الإجازة');
    }
  }

  /// حذف وسيلة دفع
  Future<Map<String, dynamic>> deletePaymentMethod(int id) async {
    final response = await _authedDelete(
      Uri.parse('$_baseUrl/payment-methods/$id'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
    );
    if (response.statusCode == 200 || response.statusCode == 204) {
      if (response.bodyBytes.isEmpty) return <String, dynamic>{};
      final decoded = utf8.decode(response.bodyBytes);
      if (decoded.trim().isEmpty) return <String, dynamic>{};
      final parsed = json.decode(decoded);
      if (parsed is Map<String, dynamic>) return parsed;
      return <String, dynamic>{};
    }

    throw _apiError(response);
  }

  /// حفظ ترتيب طرق الدفع
  Future<void> updatePaymentMethodsOrder(
    List<Map<String, dynamic>> methods,
  ) async {
    // تحديث display_order لكل طريقة دفع
    final updates = methods.asMap().entries.map((entry) {
      return {
        'id': entry.value['id'],
        'display_order': entry.key + 1, // الترتيب يبدأ من 1
      };
    }).toList();

    final response = await http.put(
      Uri.parse('$_baseUrl/payment-methods/update-order'),
      headers: _jsonHeaders(token: await _requireAuthToken()),
      body: json.encode({'methods': updates}),
    );

    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  /// جلب أنواع وسائل الدفع (ديناميكي من القاعدة)
  Future<List<dynamic>> getPaymentTypes() async {
    final response = await http.get(
      Uri.parse('$_baseUrl/payment-types'),
      headers: _jsonHeaders(token: await _requireAuthToken()),
    );

    if (response.statusCode == 200) {
      return json.decode(response.body) as List<dynamic>;
    } else {
      throw _apiError(response);
    }
  }

  // ==================== Accounting Mapping Methods ====================

  /// «الربط المحاسبي» كما يقرؤه الخادم (MAPPING-UI-1): كل دور يطلبه الكود،
  /// باسمه وغرضه ونوعه، ولكل عملية حسابها وهل هو صريح أم موروث من الافتراضي.
  Future<Map<String, dynamic>> getAccountingRoles() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/accounting-roles'));
    if (response.statusCode != 200) _throwSettlementError(response);
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  /// يربط دور [accountType] للعملية [operationType] بالحساب [accountId].
  /// رفض الخادم (دور مجهول، حساب من غير نوعه، حساب موقوف) يصل ApiException
  /// برمزه ونصّه.
  Future<Map<String, dynamic>> createAccountingMapping({
    required String operationType,
    required String accountType,
    required int accountId,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/accounting-mappings'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({
        'operation_type': operationType,
        'account_type': accountType,
        'account_id': accountId,
      }),
    );
    if (response.statusCode != 200 && response.statusCode != 201) {
      _throwSettlementError(response);
    }
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  /// يحذف ربطًا؛ يرفضه الخادم إن ترك دورًا مطلوبًا بلا حساب (REQUIRED_ROLE).
  Future<void> deleteAccountingMapping(int mappingId) async {
    final response = await _authedDelete(
      Uri.parse('$_baseUrl/accounting-mappings/$mappingId'),
    );
    if (response.statusCode != 200) _throwSettlementError(response);
  }


  // ==================== App Config ====================

  /// جلب إعدادات بسيطة يحتاجها العميل (مثل الحسابات التجميعية للسندات)
  Future<Map<String, dynamic>> getAppConfig() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/app-config'));

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes))
          as Map<String, dynamic>;
    }
    throw _apiError(response);
  }

  // ---------------------------------------------------------------------------
  // Employees API
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> getEmployees({
    int page = 1,
    int perPage = 20,
    String? search,
    String? department,
    // null → active only (default), true → active, false → inactive, special: pass isActive=null with showAll=true for all
    bool? isActive = true,
    bool showAll = false,
  }) async {
    final queryParameters = <String, String>{
      'page': page.toString(),
      'per_page': perPage.toString(),
    };

    if (search != null && search.isNotEmpty) {
      queryParameters['search'] = search;
    }
    if (department != null && department.isNotEmpty) {
      queryParameters['department'] = department;
    }
    if (showAll) {
      queryParameters['is_active'] = 'all';
    } else if (isActive != null) {
      queryParameters['is_active'] = isActive ? 'true' : 'false';
    }

    final uri = Uri.parse(
      '$_baseUrl/employees',
    ).replace(queryParameters: queryParameters);

    final token = await _requireAuthToken();
    final response = await http.get(uri, headers: _jsonHeaders(token: token));

    if (response.statusCode == 200) {
      final raw =
          json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      final employeesJson = raw['employees'] as List<dynamic>? ?? [];
      final employees = employeesJson
          .map((e) => EmployeeModel.fromJson(e as Map<String, dynamic>))
          .toList();

      return {
        'employees': employees,
        'total': raw['total'] ?? employees.length,
        'pages': raw['pages'] ?? 1,
        'current_page': raw['current_page'] ?? page,
        'per_page': raw['per_page'] ?? perPage,
      };
    } else {
      throw _apiError(response);
    }
  }

  Future<EmployeeModel> getEmployee(int employeeId) async {
    final token = await _requireAuthToken();
    final response = await http.get(
      Uri.parse('$_baseUrl/employees/$employeeId'),
      headers: _jsonHeaders(token: token),
    );

    if (response.statusCode == 200) {
      return EmployeeModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      throw _apiError(response);
    }
  }

  Future<EmployeeModel> createEmployee(Map<String, dynamic> payload) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/employees'),
      headers: _jsonHeaders(token: token),
      body: json.encode(_normalizePayload(payload)),
    );

    if (response.statusCode == 201) {
      return EmployeeModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      throw _apiError(response);
    }
  }

  Future<EmployeeModel> updateEmployee(
    int employeeId,
    Map<String, dynamic> payload,
  ) async {
    final token = await _requireAuthToken();
    final response = await http.put(
      Uri.parse('$_baseUrl/employees/$employeeId'),
      headers: _jsonHeaders(token: token),
      body: json.encode(_normalizePayload(payload)),
    );

    if (response.statusCode == 200) {
      return EmployeeModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      throw _apiError(response);
    }
  }

  /// Upload or clear the current user's profile photo.
  /// Uses /auth/me/photo — works for all users (with or without employee).
  Future<void> updateCurrentUserPhoto(String? photoBase64) async {
    final token = await _requireAuthToken();
    final response = await http.patch(
      Uri.parse('$_baseUrl/auth/me/photo'),
      headers: _jsonHeaders(token: token),
      body: json.encode({'photo': photoBase64}),
    );
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'فشل تحديث الصورة');
    }
  }

  /// Upload or clear an employee profile photo (for admin use).
  Future<void> updateEmployeePhoto(int employeeId, String? photoBase64) async {
    final token = await _requireAuthToken();
    final response = await http.patch(
      Uri.parse('$_baseUrl/employees/$employeeId/photo'),
      headers: _jsonHeaders(token: token),
      body: json.encode({'photo': photoBase64}),
    );
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'فشل تحديث صورة الموظف');
    }
  }

  /// HR-UX ط5: a cash or a gold safe of his own, asked for by its kind --
  /// made only while he has none linked (services/employee_safes).
  Future<EmployeeModel> makeOwnSafe(int employeeId, String kind) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/employees/$employeeId/own-safe'),
      headers: _jsonHeaders(token: token),
      body: json.encode({'kind': kind}),
    );
    if (response.statusCode == 201) {
      return EmployeeModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    }
    throw _apiError(response);
  }

  Future<void> deleteEmployee(int employeeId) async {
    final token = await _requireAuthToken();
    final response = await http.delete(
      Uri.parse('$_baseUrl/employees/$employeeId'),
      headers: _jsonHeaders(token: token),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  /// is_active; when stopped (EMP-1): users_closed -- his users stopped with
  /// him -- and warning, his custody still open, or null.
  Future<Map<String, dynamic>> toggleEmployeeActive(int employeeId) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/employees/$employeeId/toggle-active'),
      headers: _jsonHeaders(token: token),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes))
          as Map<String, dynamic>;
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> createUserFromEmployee({
    required int employeeId,
    required String username,
    required String password,
    required String email,
    required String phone,
    String role = 'staff',
  }) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/app-users/from-employee'),
      headers: _jsonHeaders(token: token),
      body: json.encode({
        'employee_id': employeeId,
        'username': username,
        'password': password,
        'email': email,
        'phone': phone,
        'role': role,
      }),
    );

    if (response.statusCode == 201) {
      final data =
          json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      return data['app_user'] as Map<String, dynamic>;
    } else {
      final error =
          json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      throw ApiException.text(
        error['message'] ?? 'Failed to create user from employee',
      );
    }
  }

  Future<List<PayrollModel>> getEmployeePayroll(int employeeId) async {
    final token = await _requireAuthToken();
    final response = await http.get(
      Uri.parse('$_baseUrl/employees/$employeeId/payroll'),
      headers: _jsonHeaders(token: token),
    );
    if (response.statusCode == 200) {
      final raw = json.decode(utf8.decode(response.bodyBytes)) as List<dynamic>;
      return raw
          .map((e) => PayrollModel.fromJson(e as Map<String, dynamic>))
          .toList();
    } else {
      throw _apiError(response);
    }
  }

  Future<List<AttendanceModel>> getEmployeeAttendance(
    int employeeId, {
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final queryParameters = <String, String>{};
    if (startDate != null) {
      queryParameters['start_date'] = startDate
          .toIso8601String()
          .split('T')
          .first;
    }
    if (endDate != null) {
      queryParameters['end_date'] = endDate.toIso8601String().split('T').first;
    }

    final uri = Uri.parse(
      '$_baseUrl/employees/$employeeId/attendance',
    ).replace(queryParameters: queryParameters);
    final token = await _requireAuthToken();
    final response = await http.get(uri, headers: _jsonHeaders(token: token));

    if (response.statusCode == 200) {
      final raw = json.decode(utf8.decode(response.bodyBytes)) as List<dynamic>;
      return raw
          .map((e) => AttendanceModel.fromJson(e as Map<String, dynamic>))
          .toList();
    } else {
      throw _apiError(response);
    }
  }

  // ---------------------------------------------------------------------------
  // Users & Authentication API
  // ---------------------------------------------------------------------------

  Future<List<AppUserModel>> getUsers({
    bool? isActive,
    String? role,
    String? search,
  }) async {
    final queryParameters = <String, String>{};
    if (isActive != null) {
      queryParameters['is_active'] = isActive ? 'true' : 'false';
    }
    if (role != null && role.isNotEmpty) {
      queryParameters['role'] = role;
    }
    if (search != null && search.isNotEmpty) {
      queryParameters['search'] = search;
    }

    final uri = Uri.parse(
      '$_baseUrl/app-users',
    ).replace(queryParameters: queryParameters);

    final token = await _requireAuthToken();
    final response = await http.get(uri, headers: _jsonHeaders(token: token));

    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));

      // بعض النسخ تعيد قائمة مباشرة، ونسخ أخرى تعيد خريطة تحتوي على app_users/users/data
      List<dynamic> rawList;
      if (decoded is List) {
        rawList = decoded;
      } else if (decoded is Map) {
        rawList =
            (decoded['app_users'] ??
                    decoded['users'] ??
                    decoded['data'] ??
                    decoded['results'] ??
                    decoded['items'] ??
                    decoded['rows'] ??
                    decoded.values.firstWhere(
                      (v) => v is List,
                      orElse: () => <dynamic>[],
                    ))
                as List<dynamic>;
      } else {
        throw ApiException.text('Unexpected users response format');
      }

      return rawList
          .map((e) => AppUserModel.fromJson(e as Map<String, dynamic>))
          .toList();
    } else {
      throw _apiError(response);
    }
  }

  Future<AppUserModel?> getUserByEmployeeId(int employeeId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/app-users/by-employee/$employeeId'),
    );
    if (response.statusCode == 200) {
      final decoded =
          json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      final raw = decoded['app_user'];
      if (raw == null) return null;
      if (raw is Map<String, dynamic>) {
        return AppUserModel.fromJson(raw);
      }
      return AppUserModel.fromJson(Map<String, dynamic>.from(raw as Map));
    }
    throw ApiException.text(
      _readApiErrorMessage(response, 'فشل في جلب حساب الموظف'),
    );
  }

  Future<AppUserModel> createUser(Map<String, dynamic> payload) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/app-users'),
      body: json.encode(_normalizePayload(payload)),
    );

    if (response.statusCode == 201) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        final raw =
            (decoded['app_user'] ?? decoded['user'] ?? decoded) as Object?;
        if (raw is Map<String, dynamic>) {
          return AppUserModel.fromJson(raw);
        }
      }
      throw ApiException.text('Unexpected create user response format');
    }

    throw ApiException.text(
      _readApiErrorMessage(response, 'فشل في إنشاء المستخدم'),
    );
  }

  Future<AppUserModel> updateUser(
    int userId,
    Map<String, dynamic> payload,
  ) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/app-users/$userId'),
      body: json.encode(_normalizePayload(payload)),
    );

    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        final raw =
            (decoded['app_user'] ?? decoded['user'] ?? decoded) as Object?;
        if (raw is Map<String, dynamic>) {
          return AppUserModel.fromJson(raw);
        }
      }
      throw ApiException.text('Unexpected update user response format');
    }

    throw ApiException.text(
      _readApiErrorMessage(response, 'فشل في تحديث المستخدم'),
    );
  }

  Future<Map<String, dynamic>> deleteUser(int userId) async {
    final response = await _authedDelete(
      Uri.parse('$_baseUrl/app-users/$userId'),
    );
    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      return <String, dynamic>{'success': true};
    }
    throw ApiException.text(
      _readApiErrorMessage(response, 'فشل في حذف المستخدم'),
    );
  }

  Future<bool> toggleUserActive(int userId) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/app-users/$userId/toggle-active'),
    );
    if (response.statusCode == 200) {
      final decoded =
          json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;

      // supported shapes:
      // { success: true, is_active: bool, ... }
      // { is_active: bool }
      final isActive =
          (decoded['is_active'] as bool?) ??
          ((decoded['app_user'] is Map)
              ? (decoded['app_user'] as Map)['is_active'] as bool?
              : null);

      return isActive ?? false;
    }

    throw ApiException.text(
      _readApiErrorMessage(response, 'فشل في تغيير حالة المستخدم'),
    );
  }

  Future<void> resetUserPassword(int userId, String newPassword) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/app-users/$userId/reset-password'),
      body: json.encode({'new_password': newPassword}),
    );

    if (response.statusCode != 200) {
      throw ApiException.text(
        _readApiErrorMessage(response, 'فشل في إعادة تعيين كلمة المرور'),
      );
    }
  }

  Future<AppUserModel> login(String username, String password) async {
    final response = await http.post(
      Uri.parse('$_baseUrl/auth/login'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({'username': username, 'password': password}),
    );

    if (response.statusCode == 200) {
      final raw =
          json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      if (raw['user'] is Map<String, dynamic>) {
        return AppUserModel.fromJson(raw['user'] as Map<String, dynamic>);
      }
      throw ApiException.text('Unexpected login response');
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> checkSetup() async {
    final response = await http.get(
      Uri.parse('$_baseUrl/auth/check-setup'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
    );

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes))
          as Map<String, dynamic>;
    } else {
      throw _apiError(response);
    }
  }

  Future<Map<String, dynamic>> setupInitialSystem({
    String username = 'admin',
    required String password,
    String? fullName,
    String? companyName,
  }) async {
    final payload = <String, dynamic>{
      'username': username,
      'password': password,
      if (fullName != null) 'full_name': fullName,
      if (companyName != null) 'company_name': companyName,
    };

    final response = await http.post(
      Uri.parse('$_baseUrl/auth/setup-initial'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(payload),
    );

    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (response.statusCode == 200) {
      return decoded as Map<String, dynamic>;
    }

    if (decoded is Map && decoded['message'] is String) {
      throw ApiException.text(decoded['message']);
    }

    throw ApiException.text('فشل تهيئة النظام');
  }

  // ---------------------------------------------------------------------------
  // Setup Wizard APIs
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> testDatabaseConnection({
    String? token,
    required String host,
    int port = 5432,
    required String dbName,
    required String username,
    required String password,
  }) async {
    final payload = {
      'host': host,
      'port': port,
      'db_name': dbName,
      'username': username,
      'password': password,
    };

    final response = await http.post(
      Uri.parse('$_baseUrl/setup/test-db'),
      headers: _jsonHeaders(token: token),
      body: json.encode(payload),
    );

    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (decoded is Map<String, dynamic>) {
      if (response.statusCode == 200) return decoded;
      final msg = decoded['message']?.toString();
      throw ApiException.text(
        msg?.isNotEmpty == true ? msg : 'فشل اختبار الاتصال',
      );
    }
    throw ApiException.text('فشل اختبار الاتصال');
  }

  Future<Map<String, dynamic>> saveStoreSettings({
    String? token,
    required String companyName,
    String? currencySymbol,
    String? companyTaxNumber,
    String? companyLogoBase64,
  }) async {
    final payload = <String, dynamic>{
      'company_name': companyName,
      if (currencySymbol != null) 'currency_symbol': currencySymbol,
      if (companyTaxNumber != null) 'company_tax_number': companyTaxNumber,
      if (companyLogoBase64 != null) 'company_logo_base64': companyLogoBase64,
    };

    final response = await http.post(
      Uri.parse('$_baseUrl/setup/store-settings'),
      headers: _jsonHeaders(token: token),
      body: json.encode(payload),
    );

    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (decoded is Map<String, dynamic>) {
      if (response.statusCode == 200) return decoded;
      final msg = decoded['message']?.toString();
      throw ApiException.text(
        msg?.isNotEmpty == true ? msg : 'فشل حفظ إعدادات المتجر',
      );
    }
    throw ApiException.text('فشل حفظ إعدادات المتجر');
  }

  Future<Map<String, dynamic>> writeEnvProduction({
    required String token,
    required String host,
    int port = 5432,
    required String dbName,
    required String username,
    required String password,
    bool restartContainers = false,
  }) async {
    final payload = {
      'db': {
        'host': host,
        'port': port,
        'db_name': dbName,
        'username': username,
        'password': password,
      },
      'restart_containers': restartContainers,
    };

    final response = await http.post(
      Uri.parse('$_baseUrl/setup/write-env-production'),
      headers: _jsonHeaders(token: token),
      body: json.encode(payload),
    );

    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (decoded is Map<String, dynamic>) {
      if (response.statusCode == 200) return decoded;
      final msg = decoded['message']?.toString();
      throw ApiException.text(
        msg?.isNotEmpty == true ? msg : 'فشل إنشاء ملف الإعدادات',
      );
    }
    throw ApiException.text('فشل إنشاء ملف الإعدادات');
  }

  // ---------------------------------------------------------------------------
  // Home Leaderboard (Gamification)
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> getHomeLeaderboard({
    String period = 'today',
    String metric = 'weight',
  }) async {
    final uri = Uri.parse('$_baseUrl/home/leaderboard').replace(
      queryParameters: {
        'period': period,
        'metric': metric,
        '_ts': '${DateTime.now().millisecondsSinceEpoch}',
      },
    );

    final response = await _authedGet(uri);
    final decoded = json.decode(utf8.decode(response.bodyBytes));

    if (response.statusCode == 200) {
      if (decoded is Map<String, dynamic>) return decoded;
      throw ApiException.text('Unexpected leaderboard response');
    }

    try {
      if (decoded is Map<String, dynamic>) {
        final msg = decoded['message']?.toString();
        final err = decoded['error']?.toString();
        throw ApiException.text(
          msg?.isNotEmpty == true ? msg : (err ?? 'فشل تحميل لوحة الصدارة'),
        );
      }
    } catch (_) {
      // fallthrough
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> getSalesRaceConfig() async {
    final uri = Uri.parse('$_baseUrl/sales-race/config');
    final response = await _authedGet(uri);
    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (response.statusCode == 200 && decoded is Map<String, dynamic>) {
      return decoded;
    }
    throw ApiException.text('فشل تحميل إعدادات سباق المبيعات');
  }

  Future<Map<String, dynamic>> updateSalesRaceConfig(
    Map<String, dynamic> data,
  ) async {
    final uri = Uri.parse('$_baseUrl/sales-race/config');
    final response = await _authedPut(uri, body: json.encode(data));
    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (response.statusCode == 200 && decoded is Map<String, dynamic>) {
      return decoded;
    }
    final msg = decoded is Map
        ? (decoded['message'] ?? decoded['error'])
        : null;
    throw ApiException.text(msg?.toString() ?? 'فشل حفظ إعدادات سباق المبيعات');
  }

  /// Who the race shows, and to whom (ADR-113): every active employee's place -- visible, hidden, out -- and, for
  /// a hidden one, the users chosen; with the users who can be chosen. `{participants: [...], users: [...]}`.
  Future<Map<String, dynamic>> getRaceParticipants() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/sales-race/participants'));
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'تعذّر تحميل المشاركين في السباق');
    }
    return Map<String, dynamic>.from(json.decode(utf8.decode(response.bodyBytes)) as Map);
  }

  /// One employee's place in the race, and for a hidden one the users chosen to see them.
  Future<Map<String, dynamic>> saveRaceParticipant(int employeeId,
      {required String mode, List<int> viewers = const []}) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/sales-race/participants/$employeeId'),
      body: json.encode({'mode': mode, 'viewers': viewers}),
    );
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'تعذّر حفظ مكان الموظف في السباق');
    }
    return Map<String, dynamic>.from(json.decode(utf8.decode(response.bodyBytes)) as Map);
  }

  /// What a change of the race's points settings does to the open period,
  /// before it is saved (bonus study م3د): each employee's points this month
  /// now and with it, and what each open points rule pays now and with it.
  Future<Map<String, dynamic>> previewSalesRaceConfig(
    Map<String, dynamic> points,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/sales-race/config/preview'),
      body: json.encode(points),
    );
    if (response.statusCode == 200) {
      return Map<String, dynamic>.from(
        json.decode(utf8.decode(response.bodyBytes)) as Map,
      );
    }
    throw _apiError(response, fallback: 'تعذّرت معاينة إعدادات النقاط');
  }

  // ---------------------------------------------------------------------------
  // Payroll API
  // ---------------------------------------------------------------------------

  /// The payroll in the reports' contract (REPORTS ت6-2ب): by month,
  /// employee or line, against the salary expense in the books.
  Future<Map<String, dynamic>> getPayrollReport({
    required String startDate,
    required String endDate,
    String by = 'month',
  }) async {
    final uri = Uri.parse('$_baseUrl/reports/payroll').replace(
      queryParameters: {'start_date': startDate, 'end_date': endDate, 'by': by},
    );
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  Future<PayrollModel> createPayroll(Map<String, dynamic> payload) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/payroll'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(_normalizePayload(payload)),
    );

    if (response.statusCode == 201) {
      return PayrollModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      throw _apiError(response);
    }
  }

  Future<PayrollModel> updatePayroll(
    int payrollId,
    Map<String, dynamic> payload,
  ) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/payroll/$payrollId'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(_normalizePayload(payload)),
    );

    if (response.statusCode == 200) {
      return PayrollModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      throw _apiError(response);
    }
  }

  Future<void> deletePayroll(int payrollId) async {
    final response = await _authedDelete(
      Uri.parse('$_baseUrl/payroll/$payrollId'),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  /// الحصول على حسابات الدفع المتاحة (نقدية، بنك، شيك)
  Future<List<Map<String, dynamic>>> getPaymentAccounts() async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/payroll/payment-accounts'),
    );
    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(utf8.decode(response.bodyBytes));
      return data.cast<Map<String, dynamic>>();
    } else {
      try {
        final decoded = json.decode(utf8.decode(response.bodyBytes));
        if (decoded is Map<String, dynamic>) {
          final msg = decoded['message']?.toString();
          final err = decoded['error']?.toString();
          throw ApiException.text(
            msg?.isNotEmpty == true ? msg : (err ?? 'فشل تحميل حسابات الدفع'),
          );
        }
      } catch (_) {
        // fallthrough
      }
      throw _apiError(response);
    }
  }

  Future<PayrollModel> markPayrollPaid(
    int payrollId, {
    DateTime? paidDate,
    int? voucherId,
    int? paymentAccountId, // ✅ حساب الدفع (نقدية/بنك/شيك)
    double? advanceDeductionAmount, // ✅ خصم من سلفة الموظف ضمن نفس السند
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/payroll/$payrollId/mark-paid'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(
        {
          'paid_date': paidDate?.toIso8601String().split('T').first,
          'voucher_id': voucherId,
          'payment_account_id': paymentAccountId, // ✅ إرسال حساب الدفع
          'advance_deduction_amount': advanceDeductionAmount,
        }..removeWhere((key, value) => value == null),
      ),
    );

    if (response.statusCode == 200) {
      return PayrollModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      // استخراج رسالة عربية واضحة من الـ JSON إن وُجدت
      String msg = response.body;
      try {
        final decoded = json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
        msg = (decoded['message'] as String?) ??
            (decoded['error'] as String?) ??
            response.body;
      } catch (_) {}
      throw ApiException.text(msg);
    }
  }

  Future<Map<String, dynamic>> postPayrollAccrual(
    int payrollId, {
    String? createdBy,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/payroll/$payrollId/post-accrual'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(
        {'created_by': createdBy}..removeWhere((key, value) => value == null),
      ),
    );

    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (response.statusCode == 200) {
      if (decoded is Map<String, dynamic>) return decoded;
      throw ApiException.text('Unexpected response from post-accrual');
    }

    try {
      if (decoded is Map<String, dynamic>) {
        final msg = decoded['message']?.toString();
        final err = decoded['error']?.toString();
        throw ApiException.text(
          msg?.isNotEmpty == true ? msg : (err ?? 'فشل ترحيل الاستحقاق'),
        );
      }
    } catch (_) {
      // fallthrough
    }
    throw _apiError(response);
  }

  Future<PayrollModel> clonePayroll(
    int payrollId, {
    required int month,
    required int year,
    String? createdBy,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/payroll/$payrollId/clone'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({
        'month': month,
        'year': year,
        if (createdBy != null) 'created_by': createdBy,
      }),
    );

    if (response.statusCode == 201) {
      return PayrollModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      String msg = response.body;
      try {
        final decoded = json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
        msg = (decoded['message'] as String?) ?? (decoded['error'] as String?) ?? response.body;
      } catch (_) {}
      throw ApiException.text(msg);
    }
  }

  Future<Map<String, dynamic>> bulkApprovePayroll({
    List<int>? ids,
    int? year,
    int? month,
    String? createdBy,
  }) async {
    final body = <String, dynamic>{};
    if (ids != null) body['ids'] = ids;
    if (year != null) body['year'] = year;
    if (month != null) body['month'] = month;
    if (createdBy != null) body['created_by'] = createdBy;

    final response = await _authedPost(
      Uri.parse('$_baseUrl/payroll/bulk-approve'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(body),
    );
    final decoded = json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    if (response.statusCode == 200) return decoded;
    throw ApiException.text(
      (decoded['message'] ?? decoded['error']) ?? response.body,
    );
  }

  Future<Map<String, dynamic>> bulkCancelPayroll({
    List<int>? ids,
    int? year,
    int? month,
  }) async {
    final body = <String, dynamic>{};
    if (ids != null) body['ids'] = ids;
    if (year != null) body['year'] = year;
    if (month != null) body['month'] = month;

    final response = await _authedPost(
      Uri.parse('$_baseUrl/payroll/bulk-cancel'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(body),
    );
    final decoded = json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    if (response.statusCode == 200) return decoded;
    throw ApiException.text(
      (decoded['message'] ?? decoded['error']) ?? response.body,
    );
  }

  // ---------------------------------------------------------------------------
  // Attendance API
  // ---------------------------------------------------------------------------

  Future<List<AttendanceModel>> getAttendance({
    int? employeeId,
    DateTime? startDate,
    DateTime? endDate,
    String? status,
  }) async {
    final queryParameters = <String, String>{};
    if (employeeId != null) {
      queryParameters['employee_id'] = employeeId.toString();
    }
    if (startDate != null) {
      queryParameters['start_date'] = startDate
          .toIso8601String()
          .split('T')
          .first;
    }
    if (endDate != null) {
      queryParameters['end_date'] = endDate.toIso8601String().split('T').first;
    }
    if (status != null && status.isNotEmpty) {
      queryParameters['status'] = status;
    }

    final uri = Uri.parse(
      '$_baseUrl/attendance',
    ).replace(queryParameters: queryParameters);
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      final raw = json.decode(utf8.decode(response.bodyBytes)) as List<dynamic>;
      return raw
          .map((e) => AttendanceModel.fromJson(e as Map<String, dynamic>))
          .toList();
    } else {
      throw _apiError(response);
    }
  }

  Future<AttendanceModel> createAttendance(Map<String, dynamic> payload) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/attendance'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(_normalizePayload(payload)),
    );

    if (response.statusCode == 201) {
      return AttendanceModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      throw _apiError(response);
    }
  }

  Future<AttendanceModel> updateAttendance(
    int attendanceId,
    Map<String, dynamic> payload,
  ) async {
    final token = await _requireAuthToken();
    final response = await http.put(
      Uri.parse('$_baseUrl/attendance/$attendanceId'),
      headers: _jsonHeaders(token: token),
      body: json.encode(_normalizePayload(payload)),
    );

    if (response.statusCode == 200) {
      return AttendanceModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      throw _apiError(response);
    }
  }

  Future<void> deleteAttendance(int attendanceId) async {
    final token = await _requireAuthToken();
    final response = await http.delete(
      Uri.parse('$_baseUrl/attendance/$attendanceId'),
      headers: _jsonHeaders(token: token),
    );
    if (response.statusCode != 200) {
      throw _apiError(response);
    }
  }

  // ---------------------------------------------------------------------------
  // SafeBox API (إدارة الخزائن)
  // ---------------------------------------------------------------------------
  /// الحصول على جميع الخزائن أو حسب النوع
  Future<List<SafeBoxModel>> getSafeBoxes({
    String? safeType,
    bool? isActive,
    int? karat,
    bool includeAccount = false,
    bool includeBalance = false,
  }) async {
    final queryParams = <String, String>{};
    if (safeType != null) queryParams['safe_type'] = safeType;
    if (isActive != null) queryParams['is_active'] = isActive.toString();
    if (karat != null) queryParams['karat'] = karat.toString();
    if (includeAccount) queryParams['include_account'] = 'true';
    if (includeBalance) queryParams['include_balance'] = 'true';
    final uri = Uri.parse(
      '$_baseUrl/safe-boxes',
    ).replace(queryParameters: queryParams);
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(utf8.decode(response.bodyBytes));
      return data
          .map((json) => SafeBoxModel.fromJson(json as Map<String, dynamic>))
          .toList();
    } else {
      throw _apiError(response);
    }
  }

  /// الحصول على أرصدة الخزائن من الـ Ledger (SafeBoxTransaction)
  /// Endpoint: GET /safe-boxes/balances?type=gold
  Future<List<SafeBoxModel>> getSafeBoxBalances({
    String? type,
    bool? isActive,
    DateTime? from,
    DateTime? to,
  }) async {
    final queryParams = <String, String>{};
    if (type != null && type.trim().isNotEmpty) queryParams['type'] = type;
    if (isActive != null) queryParams['is_active'] = isActive.toString();
    if (from != null) queryParams['from'] = from.toIso8601String();
    if (to != null) queryParams['to'] = to.toIso8601String();

    final uri = Uri.parse(
      '$_baseUrl/safe-boxes/balances',
    ).replace(queryParameters: queryParams.isEmpty ? null : queryParams);

    final response = await _authedGet(uri);
    if (response.statusCode != 200) {
      throw _apiError(response);
    }

    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (decoded is Map<String, dynamic>) {
      final rows = decoded['rows'];
      if (rows is List) {
        return rows
            .whereType<Map<String, dynamic>>()
            .map((j) => SafeBoxModel.fromJson(j))
            .toList();
      }
    }
    if (decoded is List) {
      return decoded
          .whereType<Map<String, dynamic>>()
          .map((j) => SafeBoxModel.fromJson(j))
          .toList();
    }

    return <SafeBoxModel>[];
  }

  /// The safes with their totals per type -- «إدارة الخزائن» (SAFES-UI-1).
  /// Endpoint: GET /safe-boxes/balances
  Future<SafeBoxesOverview> getSafeBoxesOverview() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/safe-boxes/balances'));
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'تعذّر تحميل الخزائن');
    }
    return SafeBoxesOverview.fromJson(
      json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
    );
  }

  /// رصيد الفصوص لكل خزينة ذهب (معلوماتي فقط — لا يؤثر على الأرصدة الذهبية).
  /// Endpoint: GET /safe-boxes/stones-balance
  Future<Map<int, Map<String, double>>> getStonesBalance({int? safeBoxId}) async {
    final params = safeBoxId != null ? {'safe_box_id': safeBoxId.toString()} : null;
    final uri = Uri.parse('$_baseUrl/safe-boxes/stones-balance')
        .replace(queryParameters: params);
    final response = await _authedGet(uri);
    if (response.statusCode != 200) return {};
    final decoded = json.decode(utf8.decode(response.bodyBytes));
    final safes = decoded['safes'] as List? ?? [];
    final result = <int, Map<String, double>>{};
    for (final s in safes.whereType<Map<String, dynamic>>()) {
      final id = s['safe_box_id'];
      if (id == null) continue;
      final byKarat = (s['by_karat'] as Map<String, dynamic>?) ?? {};
      result[(id as num).toInt()] = {
        'total': (s['stones_balance'] as num? ?? 0).toDouble(),
        '18': (byKarat['18'] as num? ?? 0).toDouble(),
        '21': (byKarat['21'] as num? ?? 0).toDouble(),
        '22': (byKarat['22'] as num? ?? 0).toDouble(),
        '24': (byKarat['24'] as num? ?? 0).toDouble(),
      };
    }
    return result;
  }

  /// مطابقة أرصدة الخزن (Ledger) مع دفتر الأستاذ (GL) لحسابات الخزن.
  /// Endpoint: GET /safe-boxes/reconciliation
  Future<Map<String, dynamic>> getSafeBoxesReconciliation({
    String? safeType,
    bool? isActive,
    int? safeBoxId,
    bool includeKeyed = false,
    double threshold = 0.01,
    List<String> ignoreRefTypes = const ['shift_closing_settlement'],
  }) async {
    final queryParams = <String, String>{
      'threshold': threshold.toString(),
    };
    if (safeType != null && safeType.trim().isNotEmpty) {
      queryParams['safe_type'] = safeType.trim().toLowerCase();
    }
    if (isActive != null) {
      queryParams['is_active'] = isActive ? 'true' : 'false';
    }
    if (safeBoxId != null) {
      queryParams['safe_box_id'] = safeBoxId.toString();
    }
    if (includeKeyed) {
      queryParams['include_keyed'] = 'true';
    }
    if (ignoreRefTypes.isNotEmpty) {
      queryParams['ignore_ref_types'] = ignoreRefTypes.join(',');
    }

    final uri = Uri.parse(
      '$_baseUrl/safe-boxes/reconciliation',
    ).replace(queryParameters: queryParams);

    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes))
          as Map<String, dynamic>;
    }

    throw _apiError(response);
  }

  /// إنشاء سند تحويل بين الخزائن (ذهب أو نقدي) وتحديث الـ Ledger فوراً.
  /// Endpoint: POST /safe-boxes/transfer-voucher
  ///
  /// ملاحظة: هذه الدالة لا تؤثر على أي شاشة/تدفق ما لم يتم استدعاؤها.
  /// تصحيح عيار داخل نفس الخزينة الذهبية (تصحيح خطأ تسجيل).
  /// Endpoint: POST /safe-boxes/{id}/correct-karat

  /// تسجيل عملية تكسير أو تجديد.
  /// Endpoint: POST /melting-renewal
  /// One melting or renewal: all its [lines] in one voucher, its damage wage
  /// posted once (ADR-050).
  Future<Map<String, dynamic>> createMeltingRenewal({
    required String operationType, // 'melting' | 'renewal'
    required int fromSafeBoxId,
    required int toSafeBoxId,
    required List<MeltingRenewalLine> lines,
    double? damageWageAmount,
    String? notes,
  }) => _postJson(
    '/melting-renewal',
    _meltingRenewalPayload(
      operationType: operationType,
      fromSafeBoxId: fromSafeBoxId,
      toSafeBoxId: toSafeBoxId,
      lines: lines,
      damageWageAmount: damageWageAmount,
      notes: notes,
    ),
    fallback: 'تعذّر تسجيل العملية',
  );

  /// The operation's entry before it is saved (ت2): the server builds it with
  /// the same code and keeps nothing -- `{preview, lines}`, each line its
  /// account (number and name), side, amount type, amount and karat. It
  /// refuses as the operation refuses.
  Future<Map<String, dynamic>> previewMeltingRenewal({
    required String operationType,
    required int fromSafeBoxId,
    required int toSafeBoxId,
    required List<MeltingRenewalLine> lines,
    double? damageWageAmount,
    String? notes,
  }) => _postJson(
    '/melting-renewal/preview',
    _meltingRenewalPayload(
      operationType: operationType,
      fromSafeBoxId: fromSafeBoxId,
      toSafeBoxId: toSafeBoxId,
      lines: lines,
      damageWageAmount: damageWageAmount,
      notes: notes,
    ),
    fallback: 'تعذّر عرض القيد',
  );

  // The damaged wage's account is its role's, set in «الربط المحاسبي» (ت2);
  // the stones' accounts went with the stones' gold lines (ت1).
  Map<String, dynamic> _meltingRenewalPayload({
    required String operationType,
    required int fromSafeBoxId,
    required int toSafeBoxId,
    required List<MeltingRenewalLine> lines,
    double? damageWageAmount,
    String? notes,
  }) => <String, dynamic>{
    'operation_type': operationType,
    'from_safe_box_id': fromSafeBoxId,
    'to_safe_box_id': toSafeBoxId,
    'lines': [
      for (final l in lines)
        {
          'karat': l.karat,
          'gold_weight': l.goldWeight,
          if (l.stonesWeight > 0) 'stones_weight': l.stonesWeight,
          if (l.stonesWeight > 0 && l.stonesByValue) 'stones_kind': 'priced',
          if (l.categoryId != null) 'category_id': l.categoryId,
        },
    ],
    if (damageWageAmount != null && damageWageAmount > 0)
      'damage_wage_amount': damageWageAmount,
    if (notes != null && notes.isNotEmpty) 'notes': notes,
  };

  Future<Map<String, dynamic>> _postJson(
    String path,
    Map<String, dynamic> payload, {
    required String fallback,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl$path'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(payload),
    );
    final bodyStr = utf8.decode(response.bodyBytes);
    if (response.statusCode == 201 || response.statusCode == 200) {
      final decoded = json.decode(bodyStr);
      if (decoded is Map<String, dynamic>) return decoded;
      return <String, dynamic>{'raw': decoded};
    }
    throw _apiError(response, fallback: fallback);
  }

  // ── الاستلام قبل الفاتورة (ADR-087 R2) ──────────────────────────────

  /// A receipt: its supplier, his paper's number, the save attempt's key, its
  /// lines by category (weight received, his weight), a difference's
  /// approval. Its gold posted. `{invoice: {...}}`; the same key, the same one.
  Future<Map<String, dynamic>> receivePurchase(Map<String, dynamic> body) =>
      _postJson('/purchase-receipts', body, fallback: 'تعذّر حفظ الاستلام');

  /// «استلامات بلا فاتورة»: received, their invoice not completed.
  Future<List<Map<String, dynamic>>> pendingReceipts() async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/purchase-receipts?pending=1'),
    );
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'تعذّر تحميل الاستلامات');
    }
    final body =
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    return (body['receipts'] as List? ?? []).cast<Map<String, dynamic>>();
  }

  /// The purchase screen's own request completing a receipt: its cash posted
  /// on the same document.
  Future<Map<String, dynamic>> completeReceipt(
    int receiptId,
    Map<String, dynamic> payload,
  ) => _postJson(
    '/purchase-receipts/$receiptId/complete',
    payload,
    fallback: 'تعذّر استكمال الفاتورة',
  );

  // ── محطة ترميز القطع (ADR-087 R3.4) ─────────────────────────────────

  Future<Map<String, dynamic>> _getMap(String path, {required String fallback}) async {
    final response = await _authedGet(Uri.parse('$_baseUrl$path'));
    if (response.statusCode != 200) throw _apiError(response, fallback: fallback);
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  /// The station's list: receipt lines of categories tracked by the piece
  /// with weight left to code -- their pieces counted, the rest.
  Future<List<Map<String, dynamic>>> piecesPending() async {
    final body = await _getMap('/pieces/pending', fallback: 'تعذّر تحميل أسطر الترميز');
    return (body['lines'] as List? ?? []).cast<Map<String, dynamic>>();
  }

  /// A line and its newest pieces, each with its wage or none while unknown;
  /// `more`, the older ones left; `marks`, every piece's model, size and weight.
  /// `{line: {...}, pieces: [...], more, marks: [...]}`.
  Future<Map<String, dynamic>> pieceLine(int lineId) =>
      _getMap('/pieces/lines/$lineId', fallback: 'تعذّر تحميل السطر');

  /// A model added at the station by whoever codes: its name, and its photo if one was sent; its category
  /// the line's or the batch's. `{model, added}` -- added false: the category's model of that name.
  Future<Map<String, dynamic>> addStationModel({
    int? lineId,
    int? codingId,
    required String name,
    int? photoId,
    int? thumbnailId,
  }) =>
      _postJson('/pieces/models', {
        if (lineId != null) 'line_id': lineId,
        if (codingId != null) 'coding_id': codingId,
        'name': name,
        if (photoId != null) 'photo_id': photoId,
        if (thumbnailId != null) 'thumbnail_id': thumbnailId,
      }, fallback: 'تعذّر إضافة الموديل');

  /// A line's or a batch's older pieces, in full, before the piece [before]. `{pieces, more}`.
  Future<Map<String, dynamic>> pieceOlder({int? lineId, int? codingId, required int before}) => _getMap(
        lineId != null ? '/pieces/lines/$lineId/pieces?before=$before' : '/pieces/codings/$codingId/pieces?before=$before',
        fallback: 'تعذّر تحميل القطع الأقدم',
      );

  /// A piece's label (ADR-097): its job saved, then run -- printed, its tag
  /// written, read back and adopted. `request_key`, `kind` (first, reprint),
  /// `reason`, `run` (false: «تسجيل فقط»). `{job}`.
  Future<Map<String, dynamic>> printPieceLabel(int pieceId, Map<String, dynamic> body) =>
      _postJson('/pieces/$pieceId/print-jobs', body, fallback: 'تعذّرت طباعة البطاقة');

  /// A job run again: pending, or failed -- a new attempt. `{job}`.
  Future<Map<String, dynamic>> runPrintJob(int jobId) =>
      _postJson('/print-jobs/$jobId/run', const {}, fallback: 'تعذّرت طباعة البطاقة');

  /// An unknown end settled: `read_value` the reader read, or `no_label`. `{job}`.
  Future<Map<String, dynamic>> resolvePrintAttempt(int attemptId, Map<String, dynamic> body) =>
      _postJson('/print-attempts/$attemptId/resolve', body, fallback: 'تعذّر حسم المحاولة');

  /// The labels waiting: `{jobs, counts: {pending, failed, needs_attention}}`.
  Future<Map<String, dynamic>> printJobsOpen() =>
      _getMap('/print-jobs', fallback: 'تعذّر تحميل قائمة الطباعة');

  /// The label printers. `{printers}`.
  Future<Map<String, dynamic>> labelPrinters() =>
      _getMap('/label-printers', fallback: 'تعذّر تحميل الطابعات');

  /// A printer's state: `{printer, status: {ready, stops, message}}`.
  Future<Map<String, dynamic>> labelPrinterStatus(int printerId) =>
      _getMap('/label-printers/$printerId/status', fallback: 'تعذّر سؤال الطابعة');

  /// What a piece's label faces say -- the printed label's own source. `{faces}`.
  Future<Map<String, dynamic>> labelPreview(int pieceId) =>
      _getMap('/pieces/$pieceId/label-preview', fallback: 'تعذّرت معاينة البطاقة');

  /// A printer added (the manager's): `name`, `host`, `port`. `{printer}`.
  Future<Map<String, dynamic>> addLabelPrinter(Map<String, dynamic> body) =>
      _postJson('/label-printers', body, fallback: 'تعذّرت إضافة الطابعة');

  /// A printer kept (the manager's): `name`, `host`, `port`, `is_active`. `{printer}`.
  Future<Map<String, dynamic>> updateLabelPrinter(int printerId, Map<String, dynamic> body) => _sizeSystemWrite(
        () => _authedPatch(Uri.parse('$_baseUrl/label-printers/$printerId'), body: json.encode(body)),
        'تعذّر حفظ الطابعة',
      );

  /// The font installed, a calibration, a test label -- framed when [frame], its faces and the chip's
  /// bump drawn to be checked on the tag: `{printer, message}`.
  Future<Map<String, dynamic>> labelPrinterAction(int printerId, String action, {bool frame = false}) =>
      _postJson('/label-printers/$printerId/$action', frame ? const {'frame': true} : const {},
          fallback: 'تعذّر الوصول إلى الطابعة');

  // ── «جرد بالمسح» (ADR-085 ت2) ─────────────────────────────────────────

  /// The stock locations a scan counts: `{locations}`.
  Future<Map<String, dynamic>> pieceScanLocations() =>
      _getMap('/piece-scans/locations', fallback: 'تعذّر تحميل مواقع الجرد');

  /// The scans still open, to go back to: `{scans}`.
  Future<Map<String, dynamic>> openPieceScans() => _getMap('/piece-scans/open', fallback: 'تعذّر تحميل الجلسات');

  /// A scan opened -- safe_box_id, kind, section_id or category_id: `{scan}`.
  Future<Map<String, dynamic>> startPieceScan(Map<String, dynamic> body) =>
      _postJson('/piece-scans', body, fallback: 'تعذّر بدء الجرد');

  /// A batch of what the reader sent, once by its key: `{scan}` as it stands.
  /// [since]: the last read the screen holds -- the answer's reads are then every alert and the reads
  /// after it, its figures of every read (the owner, 27 Nov 2026: more than 500 pieces a location).
  Future<Map<String, dynamic>> pieceScanReads(int scanId, String batchKey, List<Map<String, dynamic>> events,
          {int? since}) =>
      _postJson('/piece-scans/$scanId/reads',
          {'batch_key': batchKey, 'events': events, if (since != null) 'since': since},
          fallback: 'تعذّر إرسال القراءات');

  /// Its verdicts frozen -- early with its reason when not complete: `{scan}`.
  Future<Map<String, dynamic>> finishPieceScan(int scanId, {bool early = false, String? reason}) => _postJson(
      '/piece-scans/$scanId/finish', {if (early) 'early': true, if (reason != null) 'reason': reason},
      fallback: 'تعذّر إنهاء الجرد');

  /// An unknown print attempt settled by the tag this scan's reader read --
  /// the attempt the server's reading of the value: `{scan}`.
  Future<Map<String, dynamic>> settlePieceScanRead(int scanId, int readId) =>
      _postJson('/piece-scans/$scanId/reads/$readId/settle', const {}, fallback: 'تعذّر اعتماد البطاقة');

  /// Left, nothing judged: `{scan}`.
  Future<Map<String, dynamic>> abandonPieceScan(int scanId) =>
      _postJson('/piece-scans/$scanId/abandon', const {}, fallback: 'تعذّر ترك الجرد');

  /// The scans, the newest first, with their counts: `{scans}` (inventory.view).
  /// [includeAbandoned]: the scans left too -- hidden unless asked (13 Dec 2026).
  Future<Map<String, dynamic>> pieceScans({int? safeBoxId, String? period, bool includeAbandoned = false}) {
    final query = [
      if (safeBoxId != null) 'safe_box_id=$safeBoxId',
      if (period != null) 'period=$period',
      if (includeAbandoned) 'include_abandoned=1',
    ];
    return _getMap('/piece-scans${query.isEmpty ? '' : '?${query.join('&')}'}', fallback: 'تعذّر تحميل سجلّ الجرد');
  }

  /// A scan and its lists: `{scan}`.
  Future<Map<String, dynamic>> pieceScan(int scanId) => _getMap('/piece-scans/$scanId', fallback: 'تعذّر تحميل الجرد');

  // ── the sections (ADR-093 amendment) ─────────────────────────────────────

  /// The sections in their order, each with its categories: `{sections}`.
  Future<Map<String, dynamic>> itemSections() => _getMap('/item-sections', fallback: 'تعذّر تحميل الأقسام');

  /// Each category that may have a section, its section and the name
  /// suggested: `{categories}`.
  Future<Map<String, dynamic>> itemSectionSuggestions() =>
      _getMap('/item-sections/suggestions', fallback: 'تعذّر تحميل اقتراح الأقسام');

  /// [{category_id, section_name}] saved at once; each named section made
  /// once, an empty name takes its section away: `{sections}`.
  Future<Map<String, dynamic>> assignItemSections(List<Map<String, dynamic>> assignments) =>
      _postJson('/item-sections/assign', {'assignments': assignments}, fallback: 'تعذّر حفظ الأقسام');

  /// A section renamed, ordered, stopped or restarted: `{section}`.
  Future<Map<String, dynamic>> updateItemSection(int id, Map<String, dynamic> body) =>
      _sizeSystemWrite(() => _authedPatch(Uri.parse('$_baseUrl/item-sections/$id'), body: json.encode(body)),
          'تعذّر تعديل القسم');

  /// A section no category is in, deleted.
  Future<Map<String, dynamic>> deleteItemSection(int id) =>
      _sizeSystemWrite(() => _authedDelete(Uri.parse('$_baseUrl/item-sections/$id')), 'تعذّر حذف القسم');

  /// A tag's value a reader read (ADR-097 §2): `{piece, location}` for an
  /// active tag; else an ApiException whose words say it -- stopped, an
  /// attempt's never adopted, destroyed and still here, or unknown.
  Future<Map<String, dynamic>> pieceByTag(String value) => _getMap(
        '/pieces/by-tag/${Uri.encodeComponent(value)}',
        fallback: 'رقاقة غير معروفة',
      );

  // ── ستاندات التصنيف الوزني (ADR-114): بطاقة ووزن فارغ، وذهبه ذهب تصنيفه ──

  /// The stands, at work and, with [withStopped], stopped: `[{id, code, name,
  /// category, safe_box, tare_grams, tare_source, is_active, category_grams}]`.
  Future<List<Map<String, dynamic>>> getStands({int? categoryId, bool withStopped = false}) async {
    final query = [if (categoryId != null) 'category_id=$categoryId', if (withStopped) 'all=1'].join('&');
    final body = await _getMap('/stands${query.isEmpty ? '' : '?$query'}', fallback: 'تعذّر تحميل الستاندات');
    return (body['stands'] as List? ?? []).cast<Map<String, dynamic>>();
  }

  /// A stand set up: `{stand}`.
  Future<Map<String, dynamic>> createStand({
    required int categoryId,
    required int safeBoxId,
    required String name,
    required double tareGrams,
    required String tareSource,
  }) => _postJson('/stands', {
    'category_id': categoryId,
    'safe_box_id': safeBoxId,
    'name': name,
    'tare_grams': tareGrams,
    'tare_source': tareSource,
  }, fallback: 'تعذّر حفظ الستاند');

  /// Its name, or stopped / back at work: `{stand}`.
  Future<Map<String, dynamic>> updateStand(int id, Map<String, dynamic> body) => _sizeSystemWrite(
    () => _authedPatch(Uri.parse('$_baseUrl/stands/$id'), body: json.encode(body)),
    'لم يُحفظ الستاند',
  );

  /// Its empty weight changed, with its reason: `{stand}`.
  Future<Map<String, dynamic>> setStandTare(int id, {required double grams, required String source, required String reason}) =>
      _postJson('/stands/$id/tare', {'tare_grams': grams, 'tare_source': source, 'reason': reason},
          fallback: 'تعذّر حفظ وزن الستاند');

  /// Its label on the shop's printer -- no chip: `{printer, message}`.
  Future<Map<String, dynamic>> printStandLabel(int id) =>
      _postJson('/stands/$id/print', const {}, fallback: 'تعذّر طباعة بطاقة الستاند');

  /// A stand by its code as read or typed: `{stand}`.
  Future<Map<String, dynamic>> lookupStand(String code) => _getMap(
        '/stands/lookup?code=${Uri.encodeQueryComponent(code)}',
        fallback: 'لا ستاند بهذا الرمز',
      );

  /// A piece by its number and where it is (R3.6): `{piece, location}`.
  Future<Map<String, dynamic>> lookupPiece(String code) => _getMap(
        '/pieces/lookup?code=${Uri.encodeQueryComponent(code)}',
        fallback: 'لا قطعة بهذا الرقم',
      );

  /// A batch of existing stock and its pieces (R3.5), as a line's. `{line, pieces, more, marks}`.
  Future<Map<String, dynamic>> pieceCoding(int codingId) =>
      _getMap('/pieces/codings/$codingId', fallback: 'تعذّر تحميل دفعة الترميز');

  /// What a location holds of a category not yet coded nor promised:
  /// `{free, reserved, room, karat}`.
  /// A category's wage cost a gram now -- its pool's average (ADR-096 ت2):
  /// `{per_gram, riyals, grams, active}`. What a sale line shows, locked; the
  /// sale's posting computes its own.
  Future<Map<String, dynamic>> wagePoolCost({required int karat, int? categoryId}) => _getMap(
        '/wage-pools/cost?karat=$karat${categoryId != null ? '&category_id=$categoryId' : ''}',
        fallback: 'تعذّر قراءة تكلفة الأجرة',
      );

  Future<Map<String, dynamic>> stockCodingRoom(int safeBoxId, int categoryId) => _getMap(
        '/stock-codings/free?safe_box_id=$safeBoxId&category_id=$categoryId',
        fallback: 'تعذّر قراءة رصيد التصنيف',
      );

  /// «ترميز من المخزون الموجود»: safe_box_id, category_id, weight,
  /// wage_per_gram (by hand), note. `{line, pieces}`.
  Future<Map<String, dynamic>> openStockCoding(Map<String, dynamic> body) =>
      _postJson('/stock-codings', body, fallback: 'تعذّر فتح دفعة الترميز');

  /// A held piece of a stock batch, its coding undone by the manager with its reason (28 Nov 2026);
  /// [toUnclassified]: an open batch's piece's gold to the place's «بلا تصنيف», the category the mistake
  /// (17 Dec 2026).
  Future<Map<String, dynamic>> uncodePiece(int pieceId, String reason, {bool toUnclassified = false}) =>
      _postJson('/pieces/$pieceId/uncode', {'reason': reason, if (toUnclassified) 'to_unclassified': true},
          fallback: 'تعذّر إلغاء الترميز');

  /// Several pieces of one line or batch undone for one reason -- all or none (13 Dec 2026). `{pieces, line}`.
  Future<Map<String, dynamic>> uncodePieces(List<int> pieceIds, String reason, {bool toUnclassified = false}) =>
      _postJson('/pieces/uncode',
          {'piece_ids': pieceIds, 'reason': reason, if (toUnclassified) 'to_unclassified': true},
          fallback: 'تعذّر إلغاء الترميز');

  /// A batch undone: each of its pieces still held, its coding undone; the batch ended: `{undone, line}`.
  Future<Map<String, dynamic>> uncodeStockCoding(int codingId, String reason) =>
      _postJson('/stock-codings/$codingId/uncode', {'reason': reason}, fallback: 'تعذّر إلغاء الدفعة');

  /// A batch ended at the station: it takes no piece after (the owner, 27 Nov 2026): `{line}`.
  Future<Map<String, dynamic>> endStockCoding(int codingId) =>
      _postJson('/stock-codings/$codingId/end', const {}, fallback: 'تعذّر إنهاء الدفعة');

  /// A receipt line coded whole, split into one line per weight of its pieces before its invoice is
  /// completed (8 Dec 2026): `{lines: [{id, weight, quantity, line}]}`.
  Future<Map<String, dynamic>> splitReceiptLine(int lineId) =>
      _postJson('/receipt-lines/$lineId/split-by-weight', const {}, fallback: 'تعذّر تقسيم السطر');

  /// A piece under a line (line_id) or a batch (coding_id): weight,
  /// stones_weight, request_key -- the same key, the same piece.
  /// `{piece: {...}, line: {...}}`.
  Future<Map<String, dynamic>> registerPiece(Map<String, dynamic> body) =>
      _postJson('/pieces', body, fallback: 'تعذّر تسجيل القطعة');

  /// A split read before it is made (ADR-099): `{split: {grams, total,
  /// difference, tolerance, wage, parts: [{category_id, category_name,
  /// tracking, weight, stones_weight, wage}]}}` or `{refused: {code,
  /// message}}` -- nothing written.
  Future<Map<String, dynamic>> checkPieceSplit(int pieceId, List<Map<String, dynamic>> parts) =>
      _postJson('/pieces/$pieceId/split/check', {'parts': parts}, fallback: 'تعذّر حساب التفكيك');

  /// «إقفال الباقي»: a receipt line's or a batch's rest closed onto the
  /// shortage, within the tolerance -- `{closed, line}`.
  Future<Map<String, dynamic>> closeCodingRest({int? lineId, int? codingId, required String reason}) => _postJson(
      '/pieces/rest-close',
      {if (lineId != null) 'line_id': lineId, if (codingId != null) 'coding_id': codingId, 'reason': reason},
      fallback: 'تعذّر إقفال الباقي');

  /// «سجلّ التفكيك»: every split, the newest first -- who, when, why, into what.
  Future<List<Map<String, dynamic>>> pieceSplits() async {
    final body = await _getMap('/pieces/splits', fallback: 'تعذّر تحميل سجلّ التفكيك');
    return (body['splits'] as List? ?? []).cast<Map<String, dynamic>>();
  }

  /// The split made: `{split: {id, item_code, entry_number, difference,
  /// parts: [{category_id, category_name, weight, wage, piece_id, item_code}]}}`.
  Future<Map<String, dynamic>> splitPiece(int pieceId,
          {required List<Map<String, dynamic>> parts, required String reason, required String requestKey}) =>
      _postJson('/pieces/$pieceId/split', {'parts': parts, 'reason': reason, 'request_key': requestKey},
          fallback: 'تعذّر تفكيك القطعة');

  /// A line's or a batch's wage per gram against a model's expected one
  /// (ADR-093 §1): `{state, invoice_per_gram, expected_per_gram}` -- a
  /// warning, never a refusal.
  /// A piece weighed, read before it is registered (the owner, 20 Nov 2026):
  /// `{weighed: {standing_weight, stones_weight, stones_kind, grams,
  /// net_weight, rest, rest_after}, refused: null}` or `{weighed: null,
  /// refused: {code, message}}` -- nothing written.
  Future<Map<String, dynamic>> weighPiece({
    int? lineId,
    int? codingId,
    required double weight,
    double stonesWeight = 0,
  }) => _getMap(
    '/pieces/weigh?${codingId != null ? 'coding_id=$codingId' : 'line_id=$lineId'}'
    '&weight=$weight&stones_weight=$stonesWeight',
    fallback: 'تعذّر قراءة وزن القطعة',
  );

  Future<Map<String, dynamic>> pieceWageCheck({
    int? lineId,
    int? codingId,
    required int modelId,
  }) => _getMap(
    '/pieces/wage-check?${codingId != null ? 'coding_id=$codingId' : 'line_id=$lineId'}&model_id=$modelId',
    fallback: 'تعذّر قراءة الأجرة',
  );

  // ── «تصحيح فاتورة» (ADR-056) ──────────────────────────────────────────

  /// The invoice's corrections and the safe a correction starts from -- the
  /// one its purchase put its gold in. `{corrections, suggested_safe_box_id}`.
  Future<Map<String, dynamic>> invoiceCorrections(int invoiceId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/invoices/$invoiceId/corrections'),
    );
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'تعذّر تحميل تصحيحات الفاتورة');
    }
    return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  /// The correction's entry before it is saved: the server builds it with the
  /// same code and keeps nothing -- `{preview, lines, before, after,
  /// cash_delta}`; it refuses as the correction refuses.
  Future<Map<String, dynamic>> previewInvoiceCorrection(
    int invoiceId,
    Map<String, dynamic> body,
  ) => _postJson(
    '/invoices/$invoiceId/corrections/preview',
    body,
    fallback: 'تعذّر عرض قيد التصحيح',
  );

  /// A posted line corrected in place, its difference one entry (ADR-056).
  /// [body]: `{line_id, lines: [{karat, weight, price, category_id?}],
  /// safe_box_id, reason}`.
  Future<Map<String, dynamic>> correctInvoice(
    int invoiceId,
    Map<String, dynamic> body,
  ) => _postJson(
    '/invoices/$invoiceId/corrections',
    body,
    fallback: 'تعذّر تسجيل التصحيح',
  );

  Future<Map<String, dynamic>> correctSafeBoxKarat({
    required int safeBoxId,
    required int fromKarat,
    required int toKarat,
    required double weight,
    // a casting and assay's weight out; null -- the weight in
    double? weightOut,
    String? notes,
  }) async {
    final payload = <String, dynamic>{
      'from_karat': fromKarat,
      'to_karat': toKarat,
      'weight': weight,
      if (weightOut != null) 'weight_out': weightOut,
      if (notes != null && notes.isNotEmpty) 'notes': notes,
    };

    final response = await _authedPost(
      Uri.parse('$_baseUrl/safe-boxes/$safeBoxId/correct-karat'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(payload),
    );

    final bodyStr = utf8.decode(response.bodyBytes);
    if (response.statusCode == 201 || response.statusCode == 200) {
      final decoded = json.decode(bodyStr);
      if (decoded is Map<String, dynamic>) return decoded;
      return <String, dynamic>{'raw': decoded};
    }
    throw ApiException.text(bodyStr);
  }

  Future<Map<String, dynamic>> createSafeBoxTransferVoucher({
    required int fromSafeBoxId,
    required int toSafeBoxId,
    Map<String, double>? weights,
    Map<String, double>? stonesWeights,
    List<String>? pieces,
    double? amountCash,
    String? notes,
    DateTime? date,
    String? approvedBy,
  }) async {
    final hasWeights = weights != null && weights.isNotEmpty;
    final hasCash = amountCash != null && amountCash > 0;

    if (hasWeights && hasCash) {
      throw ArgumentError('Provide either weights or amountCash, not both');
    }
    if (!hasWeights && !hasCash) {
      throw ArgumentError('Provide weights (gold) or amountCash (cash)');
    }

    final hasStones = stonesWeights != null &&
        stonesWeights.values.any((v) => v > 0);

    final payload = <String, dynamic>{
      'from_safe_box_id': fromSafeBoxId,
      'to_safe_box_id': toSafeBoxId,
      if (hasWeights) 'weights': weights,
      if (hasWeights && hasStones) 'stones': stonesWeights,
      // the pieces it names move with it, each under its number (ADR-087 R3.6)
      if (hasWeights && pieces != null && pieces.isNotEmpty) 'pieces': pieces,
      if (hasCash) 'amount_cash': amountCash,
      if (notes != null) 'notes': notes,
      if (date != null) 'date': date.toIso8601String(),
      if (approvedBy != null) 'approved_by': approvedBy,
    };

    final response = await _authedPost(
      Uri.parse('$_baseUrl/safe-boxes/transfer-voucher'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(payload),
    );

    final bodyStr = utf8.decode(response.bodyBytes);
    if (response.statusCode == 201 || response.statusCode == 200) {
      final decoded = json.decode(bodyStr);
      if (decoded is Map<String, dynamic>) return decoded;
      return <String, dynamic>{'raw': decoded};
    }

    throw _apiError(response, fallback: 'تعذّر إنشاء سند التحويل');
  }

  /// إنشاء تسوية مستحقات تحصيل (Clearing → Bank) مع إثبات العمولة عند التسوية.
  /// Endpoint: POST /clearing/settlements
  Future<Map<String, dynamic>> createClearingSettlement({
    required int clearingSafeBoxId,
    required int bankSafeBoxId,
    required double grossAmount,
    double feeAmount = 0.0,
    int? feeAccountId,
    DateTime? settlementDate,
    String? referenceNumber,
    String? notes,
    String? description,
    String? createdBy,
    List<int>? invoicePaymentIds,
    double? feeVatAmount,
  }) => _postClearingSettlement(
    '/clearing/settlements',
    _clearingSettlementPayload(
      feeVatAmount: feeVatAmount,
      clearingSafeBoxId: clearingSafeBoxId,
      bankSafeBoxId: bankSafeBoxId,
      grossAmount: grossAmount,
      feeAmount: feeAmount,
      feeAccountId: feeAccountId,
      settlementDate: settlementDate,
      referenceNumber: referenceNumber,
      notes: notes,
      description: description,
      createdBy: createdBy,
      invoicePaymentIds: invoicePaymentIds,
    ),
  );

  /// The voucher a settlement would post, not posted (ADR-050): the same body
  /// as [createClearingSettlement], through the server's own settlement.
  /// Endpoint: POST /clearing/settlements/preview
  Future<Map<String, dynamic>> previewClearingSettlement({
    required int clearingSafeBoxId,
    required int bankSafeBoxId,
    required double grossAmount,
    double feeAmount = 0.0,
    int? feeAccountId,
    DateTime? settlementDate,
    String? referenceNumber,
    String? notes,
    String? description,
    List<int>? invoicePaymentIds,
    double? feeVatAmount,
  }) => _postClearingSettlement(
    '/clearing/settlements/preview',
    _clearingSettlementPayload(
      feeVatAmount: feeVatAmount,
      clearingSafeBoxId: clearingSafeBoxId,
      bankSafeBoxId: bankSafeBoxId,
      grossAmount: grossAmount,
      feeAmount: feeAmount,
      feeAccountId: feeAccountId,
      settlementDate: settlementDate,
      referenceNumber: referenceNumber,
      notes: notes,
      description: description,
      invoicePaymentIds: invoicePaymentIds,
    ),
  );

  Map<String, dynamic> _clearingSettlementPayload({
    required int clearingSafeBoxId,
    required int bankSafeBoxId,
    required double grossAmount,
    required double feeAmount,
    int? feeAccountId,
    DateTime? settlementDate,
    String? referenceNumber,
    String? notes,
    String? description,
    String? createdBy,
    List<int>? invoicePaymentIds,
    double? feeVatAmount,
  }) => <String, dynamic>{
    'clearing_safe_box_id': clearingSafeBoxId,
    // The orders' VAT as the server's charge computed it (ADR-100).
    if (feeVatAmount != null) 'fee_vat_amount': feeVatAmount,
    'bank_safe_box_id': bankSafeBoxId,
    'gross_amount': grossAmount,
    'fee_amount': feeAmount,
    if (feeAccountId != null) 'fee_account_id': feeAccountId,
    if (settlementDate != null)
      'settlement_date': settlementDate.toIso8601String(),
    if (referenceNumber != null) 'reference_number': referenceNumber,
    if (notes != null) 'notes': notes,
    if (description != null) 'description': description,
    if (createdBy != null) 'created_by': createdBy,
    if (invoicePaymentIds != null) 'invoice_payment_ids': invoicePaymentIds,
  };

  /// The commission and VAT a settlement of a clearing box's payments carries,
  /// computed by the server as the automatic settlement computes it -- each
  /// payment by its plan, the fee a deposit once (ADR-100).
  /// Endpoint: POST /clearing/settlements/charge
  Future<Map<String, dynamic>> clearingSettlementCharge({
    required int clearingSafeBoxId,
    List<int>? invoicePaymentIds,
  }) => _postClearingSettlement('/clearing/settlements/charge', {
    'clearing_safe_box_id': clearingSafeBoxId,
    if (invoicePaymentIds != null && invoicePaymentIds.isNotEmpty) 'invoice_payment_ids': invoicePaymentIds,
  });

  Future<Map<String, dynamic>> _postClearingSettlement(
    String path,
    Map<String, dynamic> payload,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl$path'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(payload),
    );

    final bodyStr = utf8.decode(response.bodyBytes);
    if (response.statusCode == 201 || response.statusCode == 200) {
      final decoded = json.decode(bodyStr);
      if (decoded is Map<String, dynamic>) return decoded;
      return <String, dynamic>{'raw': decoded};
    }

    throw ApiException.text(bodyStr);
  }

  /// المعاملات المعلّقة للتسوية الفردية
  /// Endpoint: GET /clearing/settlements/pending-transactions
  Future<Map<String, dynamic>> getPendingSettlementTransactions({
    required int clearingSafeBoxId,
  }) async {
    final uri = Uri.parse('$_baseUrl/clearing/settlements/pending-transactions')
        .replace(
          queryParameters: {
            'clearing_safe_box_id': clearingSafeBoxId.toString(),
          },
        );

    final response = await _authedGet(uri);
    final bodyStr = utf8.decode(response.bodyBytes);
    if (response.statusCode == 200) {
      final decoded = json.decode(bodyStr);
      if (decoded is Map<String, dynamic>) return decoded;
      return <String, dynamic>{'raw': decoded};
    }

    throw ApiException.text(bodyStr);
  }

  /// A method's settlement vouchers no confirmed deposit carries yet (ADR-100).
  Future<Map<String, dynamic>> getUnconfirmedSettlements(int paymentMethodId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/clearing/deposits/unconfirmed')
          .replace(queryParameters: {'payment_method_id': '$paymentMethodId'}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    }
    throw _apiError(response);
  }

  /// What confirming a deposit would post: the expected net, the difference,
  /// its commission and VAT -- the server's computation (ADR-100).
  Future<Map<String, dynamic>> previewClearingDeposit({
    required int paymentMethodId,
    required List<int> voucherIds,
    required double amountReceived,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/clearing/deposits/preview'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({
        'payment_method_id': paymentMethodId,
        'voucher_ids': voucherIds,
        'amount_received': amountReceived,
      }),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    }
    throw _apiError(response);
  }

  /// A method's months from the first it issues monthly tax invoices for its
  /// commissions (ADR-101): each its orders, what they compute to, and its
  /// invoice or that it waits; and the VAT waiting for its invoices.
  Future<Map<String, dynamic>> getCommissionTaxInvoices(int paymentMethodId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/clearing/tax-invoices')
          .replace(queryParameters: {'payment_method_id': '$paymentMethodId'}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    }
    throw _apiError(response);
  }

  /// A commission tax invoice checked against what its month's orders compute
  /// to, and what entering it would move -- the server's (ADR-101).
  Future<Map<String, dynamic>> previewCommissionTaxInvoice(Map<String, dynamic> invoice) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/clearing/tax-invoices/preview'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(invoice),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    }
    throw _apiError(response);
  }

  /// Enter a commission tax invoice: its VAT claimed on its date (ADR-101).
  Future<Map<String, dynamic>> enterCommissionTaxInvoice(Map<String, dynamic> invoice) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/clearing/tax-invoices'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(invoice),
    );
    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    }
    throw _apiError(response);
  }

  /// Undo a commission tax invoice that posted nothing (one that did is
  /// undone by cancelling its voucher).
  Future<void> undoCommissionTaxInvoice(int invoiceId) async {
    final response = await _authedDelete(Uri.parse('$_baseUrl/clearing/tax-invoices/$invoiceId'));
    if (response.statusCode == 200) return;
    throw _apiError(response);
  }

  /// Confirm a deposit by what reached the bank (ADR-100).
  Future<Map<String, dynamic>> confirmClearingDeposit({
    required int paymentMethodId,
    required List<int> voucherIds,
    required double amountReceived,
    required String depositDate,
    String? bankReference,
    String? note,
  }) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/clearing/deposits'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({
        'payment_method_id': paymentMethodId,
        'voucher_ids': voucherIds,
        'amount_received': amountReceived,
        'deposit_date': depositDate,
        if (bankReference != null && bankReference.trim().isNotEmpty) 'bank_reference': bankReference.trim(),
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      }),
    );
    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> runAutoClearingSettlementsNow() async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/clearing/settlements/auto-run'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(<String, dynamic>{}),
    );

    final bodyStr = utf8.decode(response.bodyBytes);
    if (response.statusCode == 200) {
      final decoded = json.decode(bodyStr);
      if (decoded is Map<String, dynamic>) return decoded;
      return <String, dynamic>{'raw': decoded};
    }

    throw ApiException.text(bodyStr);
  }

  /// الحصول على خزينة محددة
  Future<SafeBoxModel> getSafeBox(int id, {bool includeBalance = true}) async {
    final queryParams = <String, String>{};
    if (includeBalance) queryParams['include_balance'] = 'true';
    queryParams['include_account'] = 'true';

    final uri = Uri.parse(
      '$_baseUrl/safe-boxes/$id',
    ).replace(queryParameters: queryParams);
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return SafeBoxModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      throw _apiError(response);
    }
  }

  /// إنشاء خزينة جديدة
  Future<SafeBoxModel> createSafeBox(SafeBoxModel safeBox) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/safe-boxes'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(safeBox.toJson()),
    );

    if (response.statusCode == 201) {
      return SafeBoxModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      throw _apiError(response);
    }
  }

  /// تحديث خزينة
  Future<SafeBoxModel> updateSafeBox(int id, SafeBoxModel safeBox) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/safe-boxes/$id'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(safeBox.toJson()),
    );

    if (response.statusCode == 200) {
      return SafeBoxModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      throw _apiError(response);
    }
  }

  /// حذف خزينة
  Future<void> deleteSafeBox(int id) async {
    final response = await _authedDelete(Uri.parse('$_baseUrl/safe-boxes/$id'));
    if (response.statusCode != 200) {
      final bodyStr = utf8.decode(response.bodyBytes);
      try {
        final decoded = json.decode(bodyStr);
        if (decoded is Map<String, dynamic>) {
          final msg =
              (decoded['message'] as String?) ??
              (decoded['error'] as String?) ??
              'Failed to delete safe box';
          // Keep full JSON in exception string so callers can parse details if needed.
          throw ApiException.text('$msg | $bodyStr');
        }
      } catch (_) {
        // ignore JSON parsing failures
      }

      throw _apiError(response);
    }
  }

  /// الحصول على الخزينة الافتراضية حسب النوع
  Future<SafeBoxModel> getDefaultSafeBox(String safeType) async {
    final response = await _authedGet(
      Uri.parse(
        '$_baseUrl/safe-boxes/default/$safeType?include_balance=true&include_account=true',
      ),
    );

    if (response.statusCode == 200) {
      return SafeBoxModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      throw _apiError(response);
    }
  }

  /// الحصول على خزينة الذهب حسب العيار
  Future<SafeBoxModel> getGoldSafeBox(int karat) async {
    final response = await _authedGet(
      Uri.parse(
        '$_baseUrl/safe-boxes/gold/$karat?include_balance=true&include_account=true',
      ),
    );

    if (response.statusCode == 200) {
      return SafeBoxModel.fromJson(
        json.decode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } else {
      throw _apiError(response);
    }
  }

  /// Ledger-based balance for a safe box (cash only)
  Future<Map<String, dynamic>> getSafeBoxLedgerBalance(
    int safeBoxId, {
    String? from,
    String? to,
  }) async {
    final queryParams = <String, String>{};
    if (from != null && from.trim().isNotEmpty) queryParams['from'] = from;
    if (to != null && to.trim().isNotEmpty) queryParams['to'] = to;
    final uri = Uri.parse(
      '$_baseUrl/safe-boxes/$safeBoxId/balance',
    ).replace(queryParameters: queryParams.isEmpty ? null : queryParams);
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  /// The gold safes' statements against the books on a day, in the reports'
  /// contract (REPORTS ت5-3): the nightly check's one computation.
  Future<Map<String, dynamic>> getSafeGoldReconciliation({
    required String asOf,
  }) async {
    final uri = Uri.parse(
      '$_baseUrl/reports/safe-gold-reconciliation',
    ).replace(queryParameters: {'as_of': asOf});
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  /// الحصول على خزائن الدفع النشطة (نقدي + بنكي + مستحقات تحصيل)
  Future<List<SafeBoxModel>> getPaymentSafeBoxes() async {
    final safeBoxes = await getSafeBoxes(
      isActive: true,
      includeAccount: true,
      includeBalance: true,
    );

    // فلترة خزائن الدفع فقط (لا تشمل الذهب)
    return safeBoxes
        .where(
          (sb) =>
              sb.safeType == 'cash' ||
              sb.safeType == 'bank' ||
              sb.safeType == 'clearing',
        )
        .toList();
  }

  Map<String, dynamic> _normalizePayload(Map<String, dynamic> payload) {
    final normalized = <String, dynamic>{};
    payload.forEach((key, value) {
      if (value is DateTime) {
        normalized[key] = value.toIso8601String();
      } else if (value is bool) {
        normalized[key] = value;
      } else {
        normalized[key] = value;
      }
    });
    normalized.removeWhere((key, value) => value == null);
    return normalized;
  }

  // Generic HTTP Methods
  Future<dynamic> get(String endpoint) async {
    final uri = Uri.parse('$_baseUrl$endpoint');
    // Try unauthenticated first (for public endpoints). If server rejects with 401,
    // retry with authentication so protected endpoints work transparently.
    var response = await http.get(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }

    if (response.statusCode == 401) {
      final authed = await _authedGet(uri);
      if (authed.statusCode == 200) {
        return json.decode(utf8.decode(authed.bodyBytes));
      }
      throw _apiError(authed);
    }

    throw _apiError(response);
  }

  Future<dynamic> post(String endpoint, Map<String, dynamic> data) async {
    final uri = Uri.parse('$_baseUrl$endpoint');
    // Try unauthenticated first, then retry authenticated if server responds 401.
    var response = await http.post(
      uri,
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(data),
    );
    if (response.statusCode == 200 || response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    }

    if (response.statusCode == 401) {
      final authed = await _authedPost(
        uri,
        headers: {'Content-Type': 'application/json; charset=UTF-8'},
        body: json.encode(data),
      );
      if (authed.statusCode == 200 || authed.statusCode == 201) {
        return json.decode(utf8.decode(authed.bodyBytes));
      }
      throw _apiError(authed);
    }

    throw _apiError(response);
  }

  Future<dynamic> put(String endpoint, Map<String, dynamic> data) async {
    final uri = Uri.parse('$_baseUrl$endpoint');
    var response = await http.put(
      uri,
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode(data),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }

    if (response.statusCode == 401) {
      final authed = await _authedPut(
        uri,
        headers: {'Content-Type': 'application/json; charset=UTF-8'},
        body: json.encode(data),
      );
      if (authed.statusCode == 200) {
        return json.decode(utf8.decode(authed.bodyBytes));
      }
      throw _apiError(authed);
    }

    throw _apiError(response);
  }

  Future<void> delete(String endpoint) async {
    final uri = Uri.parse('$_baseUrl$endpoint');
    var response = await http.delete(uri);
    if (response.statusCode == 200 || response.statusCode == 204) return;

    if (response.statusCode == 401) {
      final authed = await _authedDelete(uri);
      if (authed.statusCode == 200 || authed.statusCode == 204) return;
      throw _apiError(authed);
    }

    throw _apiError(response);
  }

  // =========================================
  // Posting Management Methods
  // =========================================

  /// Get posting statistics. Needs a session like every /api route (backend/api_auth_guard.py).
  Future<Map<String, dynamic>> getPostingStats() async {
    final response = await http.get(
      Uri.parse('$_baseUrl/posting/stats'),
      headers: _jsonHeaders(token: await _requireAuthToken()),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Get unposted invoices
  Future<Map<String, dynamic>> getUnpostedInvoices() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/invoices/unposted'));

    if (response.statusCode == 401) {
      throw ApiException.text(
        'انتهت صلاحية الجلسة. الرجاء تسجيل الدخول مرة أخرى',
      );
    } else if (response.statusCode == 403) {
      throw ApiException.text('ليس لديك صلاحية الوصول لهذه الميزة');
    } else if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final errorData = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(
        errorData['message'] ?? 'فشل تحميل الفواتير غير المرحلة',
      );
    }
  }

  /// Get posted invoices
  Future<Map<String, dynamic>> getPostedInvoices() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/invoices/posted'));

    if (response.statusCode == 401) {
      throw ApiException.text(
        'انتهت صلاحية الجلسة. الرجاء تسجيل الدخول مرة أخرى',
      );
    } else if (response.statusCode == 403) {
      throw ApiException.text('ليس لديك صلاحية الوصول لهذه الميزة');
    } else if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final errorData = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(
        errorData['message'] ?? 'فشل تحميل الفواتير المرحلة',
      );
    }
  }

  /// Get unposted journal entries
  Future<Map<String, dynamic>> getUnpostedJournalEntries() async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/journal-entries/unposted'),
    );

    if (response.statusCode == 401) {
      throw ApiException.text(
        'انتهت صلاحية الجلسة. الرجاء تسجيل الدخول مرة أخرى',
      );
    } else if (response.statusCode == 403) {
      throw ApiException.text('ليس لديك صلاحية الوصول لهذه الميزة');
    } else if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final errorData = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(
        errorData['message'] ?? 'فشل تحميل القيود غير المرحلة',
      );
    }
  }

  /// Get posted journal entries
  Future<Map<String, dynamic>> getPostedJournalEntries() async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/journal-entries/posted'),
    );

    if (response.statusCode == 401) {
      throw ApiException.text(
        'انتهت صلاحية الجلسة. الرجاء تسجيل الدخول مرة أخرى',
      );
    } else if (response.statusCode == 403) {
      throw ApiException.text('ليس لديك صلاحية الوصول لهذه الميزة');
    } else if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final errorData = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(
        errorData['message'] ?? 'فشل تحميل القيود المرحلة',
      );
    }
  }

  /// Fetch unposted invoices for the pending-approval Dialog
  Future<Map<String, dynamic>> getPendingPostInvoices({int limit = 10}) async {
    final uri = Uri.parse('$_baseUrl/invoices/pending-post')
        .replace(queryParameters: {'limit': '$limit'});
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes))
          as Map<String, dynamic>;
    }
    return {'invoices': [], 'total': 0, 'showing': 0};
  }

  /// Post a single invoice
  Future<Map<String, dynamic>> postInvoice(
    int invoiceId,
    String postedBy,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/invoices/post/$invoiceId'),
      body: json.encode({'posted_by': postedBy}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Post multiple invoices
  Future<Map<String, dynamic>> postInvoicesBatch(
    List<int> invoiceIds,
    String postedBy,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/invoices/post-batch'),
      body: json.encode({'invoice_ids': invoiceIds, 'posted_by': postedBy}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Unpost an invoice
  Future<Map<String, dynamic>> unpostInvoice(int invoiceId) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/invoices/unpost/$invoiceId'),
      body: json.encode({}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Unpost multiple invoices (batch)
  Future<Map<String, dynamic>> unpostInvoicesBatch(List<int> invoiceIds) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/invoices/unpost-batch'),
      body: json.encode({'invoice_ids': invoiceIds}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Approve and fully post a large-discount invoice (manager/admin)
  Future<Map<String, dynamic>> approveLargeDiscountInvoice(
    int invoiceId,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/invoices/approve-large-discount/$invoiceId'),
    );

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }

    if (response.statusCode == 401) {
      throw ApiException.text(
        'انتهت صلاحية الجلسة. الرجاء تسجيل الدخول مرة أخرى',
      );
    }
    if (response.statusCode == 403) {
      throw ApiException.text('ليس لديك صلاحية اعتماد وترحيل هذه الفاتورة');
    }

    throw _apiError(response, fallback: 'فشل اعتماد وترحيل الفاتورة');
  }

  /// Approve and fully post an invoice that requires manager approval.
  /// This is a generic endpoint (works for below_cost / large_discount ...).
  Future<Map<String, dynamic>> approveInvoice(int invoiceId) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/invoices/approve/$invoiceId'),
    );

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }

    if (response.statusCode == 401) {
      throw ApiException.text(
        'انتهت صلاحية الجلسة. الرجاء تسجيل الدخول مرة أخرى',
      );
    }
    if (response.statusCode == 403) {
      throw ApiException.text('ليس لديك صلاحية اعتماد وترحيل هذه الفاتورة');
    }

    throw _apiError(response, fallback: 'فشل اعتماد وترحيل الفاتورة');
  }

  Future<Map<String, dynamic>> rejectInvoice(int invoiceId, {String? reason}) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/invoices/$invoiceId/reject'),
      body: json.encode({'reason': reason ?? ''}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response, fallback: 'فشل رفض الفاتورة');
  }

  Future<Map<String, dynamic>> getPendingActions() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/pending-actions'));
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    return {
      'pending_reservations': [],
      'pending_invoices': [],
      'total_pending_reservations': 0,
      'total_pending_invoices': 0,
    };
  }

  /// Post a single journal entry
  Future<Map<String, dynamic>> postJournalEntry(
    int entryId,
    String postedBy,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/journal-entries/post/$entryId'),
      body: json.encode({'posted_by': postedBy}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Post multiple journal entries
  Future<Map<String, dynamic>> postJournalEntriesBatch(
    List<int> entryIds,
    String postedBy,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/journal-entries/post-batch'),
      body: json.encode({'entry_ids': entryIds, 'posted_by': postedBy}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Unpost a journal entry
  Future<Map<String, dynamic>> unpostJournalEntry(int entryId) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/journal-entries/unpost/$entryId'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Unpost multiple journal entries (batch)
  Future<Map<String, dynamic>> unpostJournalEntriesBatch(
    List<int> entryIds,
  ) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/journal-entries/unpost-batch'),
      body: json.encode({'entry_ids': entryIds}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Delete an unposted journal entry (soft delete on backend)
  Future<Map<String, dynamic>> deleteUnpostedJournalEntry(
    int entryId, {
    String? reason,
  }) async {
    final base = Uri.parse('$_baseUrl/journal-entries/$entryId');
    final uri = (reason == null || reason.trim().isEmpty)
        ? base
        : base.replace(queryParameters: {'reason': reason.trim()});

    final response = await _authedDelete(uri);

    if (response.statusCode == 401) {
      throw ApiException.text(
        'انتهت صلاحية الجلسة. الرجاء تسجيل الدخول مرة أخرى',
      );
    }
    if (response.statusCode == 403) {
      throw ApiException.text('ليس لديك صلاحية حذف القيود');
    }

    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      return {'success': true};
    }

    throw _apiError(response, fallback: 'فشل حذف القيد');
  }

  // ==========================================
  // 📋 Audit Log APIs
  // ==========================================

  /// Get audit logs with optional filters
  Future<Map<String, dynamic>> getAuditLogs({
    int limit = 100,
    String? userName,
    String? action,
    String? entityType,
    int? entityId,
    bool? success,
    String? fromDate,
    String? toDate,
  }) async {
    final queryParams = <String, String>{'limit': limit.toString()};

    if (userName != null) queryParams['user_name'] = userName;
    if (action != null) queryParams['action'] = action;
    if (entityType != null) queryParams['entity_type'] = entityType;
    if (entityId != null) queryParams['entity_id'] = entityId.toString();
    if (success != null) queryParams['success'] = success.toString();
    if (fromDate != null) queryParams['from_date'] = fromDate;
    if (toDate != null) queryParams['to_date'] = toDate;

    final token = await _requireAuthToken();
    final uri = Uri.parse(
      '$_baseUrl/audit-logs',
    ).replace(queryParameters: queryParams);
    final response = await http.get(uri, headers: _jsonHeaders(token: token));

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Get audit log detail
  Future<Map<String, dynamic>> getAuditLogDetail(int logId) async {
    final token = await _requireAuthToken();

    final response = await http.get(
      Uri.parse('$_baseUrl/audit-logs/$logId'),
      headers: _jsonHeaders(token: token),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Get audit logs by entity
  Future<Map<String, dynamic>> getAuditLogsByEntity(
    String entityType,
    int entityId,
  ) async {
    final token = await _requireAuthToken();

    final response = await http.get(
      Uri.parse('$_baseUrl/audit-logs/entity/$entityType/$entityId'),
      headers: _jsonHeaders(token: token),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Get audit logs by user
  Future<Map<String, dynamic>> getAuditLogsByUser(
    String userName, {
    int limit = 100,
  }) async {
    final uri = Uri.parse(
      '$_baseUrl/audit-logs/user/$userName',
    ).replace(queryParameters: {'limit': limit.toString()});
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Get failed audit logs
  Future<Map<String, dynamic>> getFailedAuditLogs({int limit = 50}) async {
    final uri = Uri.parse(
      '$_baseUrl/audit-logs/failed',
    ).replace(queryParameters: {'limit': limit.toString()});
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Get audit log statistics
  Future<Map<String, dynamic>> getAuditStats() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/audit-logs/stats'));
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // ==========================================
  // 🧾 Shift Closing APIs
  // ==========================================

  Future<Map<String, dynamic>> getShiftClosingSummary({
    String? from,
    String? to,
  }) async {
    final queryParams = <String, String>{};
    if (from != null) queryParams['from'] = from;
    if (to != null) queryParams['to'] = to;

    final uri = Uri.parse(
      '$_baseUrl/shift-closing/summary',
    ).replace(queryParameters: queryParams.isEmpty ? null : queryParams);
    final response = await _authedGet(uri);

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  Future<Map<String, dynamic>> submitShiftClosingReport({
    required List<Map<String, dynamic>> entries,
    String? from,
    String? to,
    String? notes,
    bool? settleCash,
    double? openingCashAmount,
    Map<String, double>? goldActuals,
  }) async {
    final payload = <String, dynamic>{'entries': entries};
    if (from != null) payload['from'] = from;
    if (to != null) payload['to'] = to;
    if (notes != null && notes.trim().isNotEmpty) {
      payload['notes'] = notes.trim();
    }

    if (settleCash == true) payload['settle_cash'] = true;
    if (openingCashAmount != null && openingCashAmount > 0) {
      payload['opening_cash_amount'] = openingCashAmount;
    }

    if (goldActuals != null && goldActuals.isNotEmpty) {
      payload['gold_actuals'] = {
        for (final e in goldActuals.entries) e.key: e.value,
      };
    }

    final response = await _authedPost(
      Uri.parse('$_baseUrl/shift-closing/close'),
      body: json.encode(payload),
    );

    if (response.statusCode == 201 || response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  // ==========================================
  // 🔐 Authentication & Authorization Methods
  // ==========================================

  /// Login user with JWT authentication and get token
  Future<Map<String, dynamic>> loginWithToken(
    String username,
    String password, {
    String? otp,
  }) async {
    final response = await http
        .post(
          Uri.parse('$_baseUrl/auth/login'),
          headers: {'Content-Type': 'application/json; charset=UTF-8'},
          body: json.encode({
            'username': username,
            'password': password,
            if (otp != null && otp.trim().isNotEmpty) 'otp': otp.trim(),
          }),
        )
        .timeout(const Duration(seconds: 20));

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    Map<String, dynamic> body = const {};
    try {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) body = decoded;
    } catch (_) {
      // a gateway page, not the server's JSON: said as an unavailable server
    }
    final isServerAnswer = body['message'] != null || body['error'] != null;
    throw LoginRefused(
      status: response.statusCode,
      code: (body['error'] ?? (isServerAnswer ? 'refused' : 'unavailable')).toString(),
      message: (body['message'] ??
              (response.statusCode >= 500
                  ? 'الخادم غير متاح الآن — حاول بعد قليل'
                  : 'فشل تسجيل الدخول'))
          .toString(),
    );
  }

  /// Username recovery (public). Returns a generic success message.
  /// In development, backend may return `debug_username` when enabled.
  Future<Map<String, dynamic>> forgotUsername({
    required String identifier,
  }) async {
    final response = await http.post(
      Uri.parse('$_baseUrl/auth/forgot-username'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({'identifier': identifier}),
    );

    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      return {'message': decoded.toString()};
    }

    throw ApiException.text(
      _readApiErrorMessage(response, 'فشل استعادة اسم المستخدم'),
    );
  }

  /// Password reset request (public). Returns a generic success message.
  /// In development, backend may return `debug_otp` when enabled.
  Future<Map<String, dynamic>> forgotPassword({
    required String identifier,
  }) async {
    final response = await http.post(
      Uri.parse('$_baseUrl/auth/forgot-password'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({'identifier': identifier}),
    );

    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      return {'message': decoded.toString()};
    }

    throw ApiException.text(
      _readApiErrorMessage(response, 'فشل إرسال رمز إعادة التعيين'),
    );
  }

  /// Confirm password reset with OTP/token (public).
  Future<Map<String, dynamic>> confirmPasswordReset({
    required String otpOrToken,
    required String newPassword,
  }) async {
    final response = await http.post(
      Uri.parse('$_baseUrl/auth/password-reset/confirm'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({'otp': otpOrToken, 'new_password': newPassword}),
    );

    if (response.statusCode == 200) {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      return {'message': decoded.toString()};
    }

    throw ApiException.text(
      _readApiErrorMessage(response, 'فشل تأكيد إعادة التعيين'),
    );
  }

  /// Refresh access token using refresh token (rotating).
  Future<Map<String, dynamic>> refreshAccessToken(String refreshToken) async {
    final response = await http.post(
      Uri.parse('$_baseUrl/auth/refresh'),
      headers: {'Content-Type': 'application/json; charset=UTF-8'},
      body: json.encode({'refresh_token': refreshToken}),
    );

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }

    final error = json.decode(utf8.decode(response.bodyBytes));
    throw ApiException.text(error['message'] ?? 'فشل تحديث الجلسة');
  }

  /// Logout server-side (blacklist access token + revoke refresh token).
  Future<void> logoutServerSide({String? refreshToken}) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/auth/logout'),
      body: json.encode({
        if (refreshToken != null && refreshToken.isNotEmpty)
          'refresh_token': refreshToken,
      }),
    );

    if (response.statusCode != 200) {
      // Keep logout best-effort from the client perspective.
      if (kDebugMode) {
        debugPrint('logoutServerSide failed: ${response.body}');
      }
    }
  }

  /// Get current user info
  Future<Map<String, dynamic>> getCurrentUser(String token) async {
    final response = await http.get(
      Uri.parse('$_baseUrl/auth/me'),
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
    );

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Change password
  Future<Map<String, dynamic>> changePassword(
    String token,
    String oldPassword,
    String newPassword,
  ) async {
    final response = await http.post(
      Uri.parse('$_baseUrl/auth/change-password'),
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
      body: json.encode({
        'old_password': oldPassword,
        'new_password': newPassword,
      }),
    );

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['message'] ?? 'فشل تغيير كلمة المرور');
    }
  }

  /// Get all roles
  Future<Map<String, dynamic>> getRoles(
    String token, {
    bool includeUsers = false,
  }) async {
    final uri = Uri.parse(
      '$_baseUrl/roles',
    ).replace(queryParameters: {'include_users': includeUsers.toString()});

    var response = await http.get(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
    );

    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.get(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
      );
    }

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Get role by ID
  Future<Map<String, dynamic>> getRole(String token, int roleId) async {
    final uri = Uri.parse('$_baseUrl/roles/$roleId');
    var response = await http.get(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
    );
    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.get(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
      );
    }

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Create new role
  Future<Map<String, dynamic>> createRole(
    String token,
    String name,
    String nameAr,
    String? description,
    List<int> permissionIds,
  ) async {
    final uri = Uri.parse('$_baseUrl/roles');
    final body = json.encode({
      'name': name,
      'name_ar': nameAr,
      'description': description,
      'permission_ids': permissionIds,
    });

    var response = await http.post(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
      body: body,
    );

    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.post(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
        body: body,
      );
    }

    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['message'] ?? 'فشل إنشاء الدور');
    }
  }

  /// Update role
  Future<Map<String, dynamic>> updateRole(
    String token,
    int roleId,
    Map<String, dynamic> roleData,
  ) async {
    final uri = Uri.parse('$_baseUrl/roles/$roleId');
    final body = json.encode(roleData);

    var response = await http.put(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
      body: body,
    );

    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.put(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
        body: body,
      );
    }

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['message'] ?? 'فشل تحديث الدور');
    }
  }

  /// Delete role
  Future<Map<String, dynamic>> deleteRole(String token, int roleId) async {
    final uri = Uri.parse('$_baseUrl/roles/$roleId');
    var response = await http.delete(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
    );
    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.delete(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
      );
    }

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['message'] ?? 'فشل حذف الدور');
    }
  }

  /// Get all permissions
  Future<Map<String, dynamic>> getPermissions(
    String token, {
    String? category,
  }) async {
    final uri = category != null
        ? Uri.parse(
            '$_baseUrl/permissions',
          ).replace(queryParameters: {'category': category})
        : Uri.parse('$_baseUrl/permissions');

    var response = await http.get(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
    );
    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.get(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
      );
    }

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  /// Manage user roles (add or remove)
  Future<Map<String, dynamic>> manageUserRoles(
    String token,
    int userId,
    String action, // 'add' or 'remove'
    List<int> roleIds,
  ) async {
    final uri = Uri.parse('$_baseUrl/users/$userId/roles');
    final body = json.encode({'action': action, 'role_ids': roleIds});

    var response = await http.post(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
      body: body,
    );
    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.post(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
        body: body,
      );
    }

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['message'] ?? 'فشل إدارة أدوار المستخدم');
    }
  }

  /// Get user permissions (legacy token-based endpoint)
  ///
  /// Note: The newer permissions system uses JWT auto-refresh + in-flight
  /// token handling. Prefer the newer `getUserPermissions(int userId)` method
  /// near the bottom of this file.
  Future<Map<String, dynamic>> getUserPermissionsWithToken(
    String token,
    int userId,
  ) async {
    final uri = Uri.parse('$_baseUrl/users/$userId/permissions');
    var response = await http.get(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
    );
    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.get(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
      );
    }

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw _apiError(response);
    }
  }

  // ==========================================
  // 👤 إدارة المستخدمين (JWT)
  // ==========================================

  /// List users with JWT authentication
  Future<Map<String, dynamic>> listUsersWithAuth(
    String token, {
    String? search,
    bool? isActive,
    String? role,
    int page = 1,
    int perPage = 50,
  }) async {
    final queryParams = <String, String>{
      'page': page.toString(),
      'per_page': perPage.toString(),
    };

    if (search != null && search.isNotEmpty) {
      queryParams['search'] = search;
    }
    if (isActive != null) {
      queryParams['is_active'] = isActive.toString();
    }
    if (role != null && role.isNotEmpty) {
      queryParams['role'] = role;
    }

    final uri = Uri.parse(
      '$_baseUrl/users',
    ).replace(queryParameters: queryParams);

    var response = await http.get(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
    );
    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.get(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
      );
    }

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['message'] ?? 'فشل تحميل المستخدمين');
    }
  }

  /// Get single user by ID with JWT
  Future<Map<String, dynamic>> getUserById(String token, int userId) async {
    final uri = Uri.parse('$_baseUrl/users/$userId');
    var response = await http.get(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
    );
    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.get(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
      );
    }

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['message'] ?? 'فشل تحميل المستخدم');
    }
  }

  /// Create new user with JWT
  Future<Map<String, dynamic>> createUserWithAuth(
    String token, {
    required String username,
    required String password,
    required String fullName,
    bool isAdmin = false,
    bool isActive = true,
    List<int>? roleIds,
  }) async {
    final uri = Uri.parse('$_baseUrl/users');
    final body = json.encode({
      'username': username,
      'password': password,
      'full_name': fullName,
      'is_admin': isAdmin,
      'is_active': isActive,
      if (roleIds != null) 'role_ids': roleIds,
    });

    var response = await http.post(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
      body: body,
    );
    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.post(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
        body: body,
      );
    }

    if (response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['message'] ?? 'فشل إنشاء المستخدم');
    }
  }

  /// Update user with JWT
  Future<Map<String, dynamic>> updateUserWithAuth(
    String token,
    int userId, {
    String? fullName,
    bool? isAdmin,
    bool? isActive,
    String? password,
  }) async {
    final body = <String, dynamic>{};
    if (fullName != null) body['full_name'] = fullName;
    if (isAdmin != null) body['is_admin'] = isAdmin;
    if (isActive != null) body['is_active'] = isActive;
    if (password != null && password.isNotEmpty) body['password'] = password;

    final uri = Uri.parse('$_baseUrl/users/$userId');
    final encodedBody = json.encode(body);
    var response = await http.put(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
      body: encodedBody,
    );
    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.put(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
        body: encodedBody,
      );
    }

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['message'] ?? 'فشل تحديث المستخدم');
    }
  }

  /// Delete user with JWT
  Future<Map<String, dynamic>> deleteUserWithAuth(
    String token,
    int userId,
  ) async {
    final uri = Uri.parse('$_baseUrl/users/$userId');
    var response = await http.delete(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
    );
    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.delete(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
      );
    }

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['message'] ?? 'فشل حذف المستخدم');
    }
  }

  /// Toggle user active status with JWT
  Future<Map<String, dynamic>> toggleUserActiveWithAuth(
    String token,
    int userId,
  ) async {
    final uri = Uri.parse('$_baseUrl/users/$userId/toggle-active');
    var response = await http.post(
      uri,
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer $token',
      },
    );
    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessTokenFromStorage();
      response = await http.post(
        uri,
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'Authorization': 'Bearer $refreshed',
        },
      );
    }

    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['message'] ?? 'فشل تغيير حالة المستخدم');
    }
  }

  // ==========================================
  // 🔐 Helpers: Token Handling
  // ==========================================

  Future<String> _requireAuthToken() async {
    final prefs = await SharedPreferences.getInstance();
    // Try canonical keys first, then fall back to older/prefixed keys.
    final jwtToken =
        prefs.getString('jwt_token') ??
        prefs.getString('flutter.jwt_token') ??
        prefs.getString('auth_token') ??
        prefs.getString('flutter.auth_token');

    if (jwtToken != null && jwtToken.isNotEmpty) {
      // If we found a prefixed/legacy token, migrate it to the canonical key(s).
      await prefs.setString('jwt_token', jwtToken);
      await prefs.setString('flutter.jwt_token', jwtToken);

      // Proactively refresh if token is expired/near-expiry to avoid 401s.
      if (_isJwtExpiringSoon(jwtToken)) {
        try {
          return await _refreshAccessTokenFromStorage();
        } catch (_) {
          // Fall back to existing token; request wrapper may retry or caller may handle 401.
          return jwtToken;
        }
      }
      return jwtToken;
    }

    throw ApiException.text(
      'يجب تسجيل الدخول أولاً. الرجاء تسجيل الخروج والدخول مرة أخرى',
    );
  }

  Future<String?> getStoredRefreshToken() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('refresh_token');
    if (token != null && token.isNotEmpty) {
      return token;
    }
    return null;
  }

  Future<String?> getStoredToken() async {
    final prefs = await SharedPreferences.getInstance();
    final token =
        prefs.getString('jwt_token') ??
        prefs.getString('flutter.jwt_token') ??
        prefs.getString('auth_token') ??
        prefs.getString('flutter.auth_token');
    if (token != null && token.isNotEmpty) {
      return token;
    }
    return null;
  }

  /// Headers carrying the signed-in session, for callers outside this class
  /// (e.g. uploading the direct-print PDF). Every /api route needs a session
  /// unless the server lists it as public in backend/api_auth_guard.py.
  Future<Map<String, String>> sessionHeaders({
    String contentType = 'application/json; charset=UTF-8',
  }) async {
    final token = await _requireAuthToken();
    return {'Content-Type': contentType, 'Authorization': 'Bearer $token'};
  }

  Map<String, String> _jsonHeaders({String? token}) {
    return {
      'Content-Type': 'application/json; charset=UTF-8',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  // ==========================================
  // 🎁 Bonus System APIs
  // ==========================================

  Future<List<dynamic>> getBonusRules({bool? isActive}) async {
    final token = await _requireAuthToken();
    final queryParams = isActive != null ? '?is_active=$isActive' : '';
    final response = await http.get(
      Uri.parse('$_baseUrl/bonus-rules$queryParams'),
      headers: _jsonHeaders(token: token),
    );
    if (response.statusCode == 200) {
      final parsed = json.decode(utf8.decode(response.bodyBytes));
      // API يعيد {'success': true, 'rules': [...], 'count': n}
      if (parsed is Map<String, dynamic> && parsed['rules'] is List) {
        return parsed['rules'] as List<dynamic>;
      }
      if (parsed is List) return parsed; // توافق مع استجابة قديمة
      throw ApiException.text('تنسيق غير متوقع لقواعد المكافآت');
    } else {
      throw ApiException.text('فشل في تحميل قواعد المكافآت');
    }
  }

  /// What a tiered rule would have paid, period by period, beside what was
  /// paid -- before it is saved (bonus study م2). Nothing is written.
  Future<Map<String, dynamic>> previewBonusRule(
    Map<String, dynamic> rule, {
    int periods = 6,
  }) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/bonus-rules/preview'),
      headers: _jsonHeaders(token: token),
      body: json.encode({'rule': rule, 'periods': periods}),
    );
    final body = json.decode(utf8.decode(response.bodyBytes));
    if (response.statusCode == 200 && body is Map<String, dynamic>) return body;
    throw ApiException.text(
      body is Map<String, dynamic>
          ? (body['message'] ?? body['error'] ?? 'تعذّرت المعاينة').toString()
          : 'تعذّرت المعاينة',
    );
  }

  Future<Map<String, dynamic>> createBonusRule(
    Map<String, dynamic> data,
  ) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/bonus-rules'),
      headers: _jsonHeaders(token: token),
      body: json.encode(data),
    );
    if (response.statusCode == 201) {
      final parsed = json.decode(utf8.decode(response.bodyBytes));
      // API يعيد {'success': true, 'rule': {...}}
      if (parsed is Map<String, dynamic> && parsed['rule'] is Map) {
        return parsed['rule'] as Map<String, dynamic>;
      }
      return parsed as Map<String, dynamic>;
    } else {
      throw _apiError(response, fallback: 'فشل في إنشاء قاعدة المكافأة');
    }
  }

  Future<void> updateBonusRule(int id, Map<String, dynamic> data) async {
    final token = await _requireAuthToken();
    final response = await http.put(
      Uri.parse('$_baseUrl/bonus-rules/$id'),
      headers: _jsonHeaders(token: token),
      body: json.encode(data),
    );
    if (response.statusCode != 200) {
      throw _apiError(response, fallback: 'فشل في تحديث قاعدة المكافأة');
    }
  }

  Future<void> deleteBonusRule(int id) async {
    final token = await _requireAuthToken();
    final response = await http.delete(
      Uri.parse('$_baseUrl/bonus-rules/$id'),
      headers: _jsonHeaders(token: token),
    );
    if (response.statusCode != 200) {
      // rule_in_use: the rule has bonuses or is a goal -- stop it instead.
      throw _apiError(response, fallback: 'فشل في حذف قاعدة المكافأة');
    }
  }

  Future<List<dynamic>> getInvoiceTypes() async {
    // ✅ Prefer backend list (includes 'شراء من عميل'/'شراء')
    // Fallback to a safe static list for older servers.
    try {
      final token = await _requireAuthToken();
      final response = await http.get(
        Uri.parse('$_baseUrl/invoice-types'),
        headers: _jsonHeaders(token: token),
      );

      if (response.statusCode == 200) {
        final parsed = json.decode(utf8.decode(response.bodyBytes));
        if (parsed is Map<String, dynamic> && parsed['invoice_types'] is List) {
          return parsed['invoice_types'] as List<dynamic>;
        }
        if (parsed is List) return parsed;
      }
    } catch (_) {
      // ignore and fallback
    }

    return [
      'بيع',
      'شراء من عميل',
      'مرتجع بيع',
      'مرتجع شراء',
      'شراء',
      'مرتجع شراء (مورد)',
    ];
  }

  /// What was granted, by the bonus's period from [from] to [to]
  /// (YYYY-MM-DD): by employee, rule, month and department, pending apart
  /// (bonus study م3و). The server computes it all.
  Future<Map<String, dynamic>> getBonusAnalytics({
    required String from,
    required String to,
  }) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/bonuses/analytics').replace(
        queryParameters: {'from': from, 'to': to},
      ),
    );
    if (response.statusCode == 200) {
      return Map<String, dynamic>.from(
        json.decode(utf8.decode(response.bodyBytes)) as Map,
      );
    }
    throw _apiError(response, fallback: 'تعذّر تحميل تحليلات المكافآت');
  }

  Future<List<dynamic>> getBonuses({
    int? employeeId,
    String? status,
    String? dateFrom,
    String? dateTo,
  }) async {
    final token = await _requireAuthToken();
    final queryParams = <String>[];
    if (employeeId != null) queryParams.add('employee_id=$employeeId');
    if (status != null) queryParams.add('status=$status');
    if (dateFrom != null) queryParams.add('date_from=$dateFrom');
    if (dateTo != null) queryParams.add('date_to=$dateTo');

    final query = queryParams.isNotEmpty ? '?${queryParams.join('&')}' : '';
    final response = await http.get(
      Uri.parse('$_baseUrl/bonuses$query'),
      headers: _jsonHeaders(token: token),
    );
    if (response.statusCode == 200) {
      final parsed = json.decode(utf8.decode(response.bodyBytes));
      if (parsed is Map<String, dynamic> && parsed['bonuses'] is List) {
        return parsed['bonuses'] as List<dynamic>;
      }
      if (parsed is List) return parsed;
      throw ApiException.text('تنسيق غير متوقع للمكافآت');
    } else {
      throw ApiException.text('فشل في تحميل المكافآت');
    }
  }

  Future<Map<String, dynamic>> createBonus(Map<String, dynamic> data) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/bonuses'),
      headers: _jsonHeaders(token: token),
      body: json.encode(data),
    );
    if (response.statusCode == 200 || response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(
        error['error'] ?? error['message'] ?? 'فشل في إنشاء المكافأة',
      );
    }
  }

  Future<Map<String, dynamic>> calculateBonuses({
    String? dateFrom,
    String? dateTo,
    int? employeeId,
  }) async {
    final token = await _requireAuthToken();
    final data = <String, dynamic>{};
    // ✅ استخدم مفاتيح backend الحالية (period_start/period_end) مع الحفاظ على التوافق
    if (dateFrom != null) {
      data['period_start'] = dateFrom;
      data['date_from'] = dateFrom; // توافق عكسي إذا كان الخادم قديماً
    }
    if (dateTo != null) {
      data['period_end'] = dateTo;
      data['date_to'] = dateTo;
    }
    if (employeeId != null) data['employee_id'] = employeeId;

    final response = await http.post(
      Uri.parse('$_baseUrl/bonuses/calculate'),
      headers: _jsonHeaders(token: token),
      body: json.encode(data),
    );
    if (response.statusCode == 200 || response.statusCode == 201) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['error'] ?? 'فشل في حساب المكافآت');
    }
  }

  /// The server's answer: its `voucher` holds the approval's entry number.
  Future<Map<String, dynamic>> approveBonus(int id) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/bonuses/$id/approve'),
      headers: _jsonHeaders(token: token),
    );
    if (response.statusCode == 200) {
      return Map<String, dynamic>.from(
        json.decode(utf8.decode(response.bodyBytes)) as Map,
      );
    }
    final bodyText = utf8.decode(response.bodyBytes);
    String? cleanMessage;
    try {
      final decoded = json.decode(bodyText);
      if (decoded is Map) {
        final msg = decoded['message'] ?? decoded['error'];
        if (msg != null) cleanMessage = msg.toString();
      }
    } catch (_) {
      // ignore JSON parsing errors
    }
    throw ApiException.text(
      cleanMessage ??
          (bodyText.isNotEmpty ? bodyText : 'فشل في الموافقة على المكافأة'),
    );
  }

  Future<void> rejectBonus(int id, {String? reason}) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/bonuses/$id/reject'),
      headers: _jsonHeaders(token: token),
      body: json.encode({if (reason != null) 'reason': reason}),
    );
    if (response.statusCode != 200) {
      final bodyText = utf8.decode(response.bodyBytes);
      String? cleanMessage;
      try {
        final decoded = json.decode(bodyText);
        if (decoded is Map) {
          final msg = decoded['message'] ?? decoded['error'];
          if (msg != null) cleanMessage = msg.toString();
        }
      } catch (_) {
        // ignore JSON parsing errors
      }
      throw ApiException.text(
        cleanMessage ??
            (bodyText.isNotEmpty ? bodyText : 'فشل في رفض المكافأة'),
      );
    }
  }

  Future<void> payBonus(
    int id, {
    required int safeBoxId,
    String paymentMethod = 'cash',
  }) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/bonuses/$id/pay'),
      headers: _jsonHeaders(token: token),
      body: json.encode({
        'safe_box_id': safeBoxId,
        'payment_method': paymentMethod,
      }),
    );
    if (response.statusCode != 200) {
      final bodyText = utf8.decode(response.bodyBytes);
      String? cleanMessage;
      try {
        final decoded = json.decode(bodyText);
        if (decoded is Map) {
          final msg = decoded['message'] ?? decoded['error'];
          if (msg != null) cleanMessage = msg.toString();
        }
      } catch (_) {
        // ignore JSON parsing errors
      }
      throw ApiException.text(
        cleanMessage ??
            (bodyText.isNotEmpty ? bodyText : 'فشل في صرف المكافأة'),
      );
    }
  }

  Future<void> updateBonus(int id, Map<String, dynamic> data) async {
    final token = await _requireAuthToken();
    final response = await http.put(
      Uri.parse('$_baseUrl/bonuses/$id'),
      headers: _jsonHeaders(token: token),
      body: json.encode(data),
    );
    if (response.statusCode != 200) {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(
        error['message'] ?? error['error'] ?? 'فشل في تحديث المكافأة',
      );
    }
  }

  Future<Map<String, dynamic>> bulkApproveBonuses(List<int> ids) async {
    final token = await _requireAuthToken();
    final response = await http.post(
      Uri.parse('$_baseUrl/bonuses/bulk-approve'),
      headers: _jsonHeaders(token: token),
      // يدعم مفاتيح backend الحالية (ids) مع الحفاظ على توافق الاسم السابق (bonus_ids)
      body: json.encode({'ids': ids, 'bonus_ids': ids}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final bodyText = utf8.decode(response.bodyBytes);
      try {
        final decoded = json.decode(bodyText);
        if (decoded is Map) {
          final message = decoded['message'] ?? decoded['error'];
          if (message != null) throw ApiException.text(message.toString());
        }
      } catch (_) {
        // ignore JSON parsing errors and fall back to raw text
      }
      throw ApiException.text(
        bodyText.isNotEmpty ? bodyText : 'فشل في الموافقة الجماعية',
      );
    }
  }

  Future<Map<String, dynamic>> bulkRejectBonuses(
    List<int> ids, {
    String? reason,
  }) async {
    // يدعم مفاتيح backend الحالية (ids) مع الحفاظ على توافق الاسم السابق (bonus_ids)
    final data = <String, dynamic>{'ids': ids, 'bonus_ids': ids};
    if (reason != null) data['reason'] = reason;

    final response = await _authedPost(
      Uri.parse('$_baseUrl/bonuses/bulk-reject'),
      body: json.encode(data),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final bodyText = utf8.decode(response.bodyBytes);
      try {
        final decoded = json.decode(bodyText);
        if (decoded is Map) {
          final message = decoded['message'] ?? decoded['error'];
          if (message != null) throw ApiException.text(message.toString());
        }
      } catch (_) {
        // ignore JSON parsing errors and fall back to raw text
      }
      throw ApiException.text(
        bodyText.isNotEmpty ? bodyText : 'فشل في الرفض الجماعي',
      );
    }
  }

  /// What each employee is owed in the books, beside their approved unpaid
  /// bonuses (BONUS-BOOKS-1).
  Future<Map<String, dynamic>> getBonusesOwed() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/bonuses/owed'));
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw ApiException.text('فشل في تحميل المستحق من الدفاتر');
  }

  /// The bonuses owed on a day in the reports' contract (REPORTS ت6-3): the
  /// approved documents beside what the books owe each employee.
  Future<Map<String, dynamic>> getBonusesPayablesReport({
    required String asOf,
  }) async {
    final uri = Uri.parse(
      '$_baseUrl/bonuses/payables-report',
    ).replace(queryParameters: {'as_of': asOf});
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response);
  }

  // ==========================================
  // 🔐 Security & Authentication APIs
  // ==========================================

  Future<Map<String, dynamic>> setup2FA() async {
    final response = await _authedPost(Uri.parse('$_baseUrl/auth/2fa/setup'));
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(
        error['error'] ?? 'فشل في إعداد المصادقة الثنائية',
      );
    }
  }

  Future<Map<String, dynamic>> verify2FA(String code) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/auth/2fa/verify'),
      body: json.encode({'code': code}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['error'] ?? 'رمز التحقق غير صحيح');
    }
  }

  Future<void> disable2FA() async {
    final response = await _authedPost(Uri.parse('$_baseUrl/auth/2fa/disable'));
    if (response.statusCode != 200) {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(
        error['error'] ?? 'فشل في تعطيل المصادقة الثنائية',
      );
    }
  }

  Future<Map<String, dynamic>> getPasswordPolicy() async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/auth/password-policy'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw ApiException.text('فشل في تحميل سياسة كلمات المرور');
    }
  }

  Future<void> updatePasswordPolicy(Map<String, dynamic> data) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/auth/password-policy'),
      body: json.encode(data),
    );
    if (response.statusCode != 200) {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(
        error['error'] ?? 'فشل في تحديث سياسة كلمات المرور',
      );
    }
  }

  Future<List<dynamic>> getSessions({bool includeAll = false}) async {
    final query = includeAll ? '?include_all=true' : '';
    final response = await _authedGet(
      Uri.parse('$_baseUrl/auth/sessions$query'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw ApiException.text('فشل في تحميل الجلسات');
    }
  }

  Future<void> terminateSession(String sessionId) async {
    final response = await _authedDelete(
      Uri.parse('$_baseUrl/auth/sessions/$sessionId'),
    );
    if (response.statusCode != 200) {
      throw ApiException.text('فشل في إنهاء الجلسة');
    }
  }

  Future<void> terminateAllSessions() async {
    final response = await _authedDelete(
      Uri.parse('$_baseUrl/auth/sessions/all'),
    );
    if (response.statusCode != 200) {
      throw ApiException.text('فشل في إنهاء جميع الجلسات');
    }
  }

  // ==========================================
  // 📊 Advanced Reports APIs
  // ==========================================

  Future<Map<String, dynamic>> getJson(
    String endpoint, {
    Map<String, String>? queryParameters,
  }) async {
    var uri = Uri.parse('$_baseUrl/$endpoint');
    if (queryParameters != null && queryParameters.isNotEmpty) {
      uri = uri.replace(queryParameters: queryParameters);
    }
    final response = await _authedGet(uri);
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw ApiException.text('فشل في تحميل البيانات من $endpoint');
    }
  }

  // ==========================================
  // 🔐 Permissions APIs
  // ==========================================

  String _readApiErrorMessage(http.Response response, String fallback) {
    try {
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        final message = decoded['message'] ?? decoded['error'];
        if (message is String && message.trim().isNotEmpty) {
          return message;
        }
      }
    } catch (_) {
      // ignore
    }
    return fallback;
  }

  /// احصل على قائمة الأدوار المتاحة
  Future<List<dynamic>> getPermissionRoles() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/permissions/roles'));
    if (response.statusCode == 200) {
      final data = json.decode(utf8.decode(response.bodyBytes));
      return data['roles'] as List<dynamic>;
    } else {
      throw ApiException.text(
        _readApiErrorMessage(response, 'فشل في تحميل الأدوار'),
      );
    }
  }

  /// احصل على جميع الصلاحيات مصنفة
  Future<List<dynamic>> getAllPermissions() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/permissions/all'));
    if (response.statusCode == 200) {
      final data = json.decode(utf8.decode(response.bodyBytes));
      return data['categories'] as List<dynamic>;
    } else {
      throw ApiException.text(
        _readApiErrorMessage(response, 'فشل في تحميل الصلاحيات'),
      );
    }
  }

  /// احصل على الصلاحيات الافتراضية لدور معين
  Future<Map<String, dynamic>> getRoleDefaultPermissions(
    String roleCode,
  ) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/permissions/role/$roleCode'),
    );
    if (response.statusCode == 200) {
      final data = json.decode(utf8.decode(response.bodyBytes));
      return data['role'] as Map<String, dynamic>;
    } else {
      throw ApiException.text(
        _readApiErrorMessage(response, 'فشل في تحميل صلاحيات الدور'),
      );
    }
  }

  /// احصل على صلاحيات مستخدم معين
  Future<Map<String, dynamic>> getUserPermissions(int userId) async {
    final response = await _authedGet(
      Uri.parse('$_baseUrl/users/$userId/permissions'),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      throw ApiException.text(
        _readApiErrorMessage(response, 'فشل في تحميل صلاحيات المستخدم'),
      );
    }
  }

  /// تحديث صلاحيات مستخدم
  Future<Map<String, dynamic>> updateUserPermissions(
    int userId,
    Map<String, dynamic> data,
  ) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/users/$userId/permissions'),
      body: json.encode(data),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['error'] ?? 'فشل في تحديث الصلاحيات');
    }
  }

  /// تحديث دور مستخدم
  Future<Map<String, dynamic>> updateUserRole(
    int userId,
    String role, {
    bool resetPermissions = false,
  }) async {
    final response = await _authedPut(
      Uri.parse('$_baseUrl/users/$userId/role'),
      body: json.encode({'role': role, 'reset_permissions': resetPermissions}),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    } else {
      final error = json.decode(utf8.decode(response.bodyBytes));
      throw ApiException.text(error['error'] ?? 'فشل في تحديث الدور');
    }
  }

  // ────────────────────────────────────────────────────────────
  // Goal Achievements — إنجازات الأهداف
  // ────────────────────────────────────────────────────────────

  /// يرجع قائمة الإنجازات التي لم يشاهدها المستخدم بعد
  Future<List<Map<String, dynamic>>> getUnseenAchievements() async {
    try {
      final response =
          await _authedGet(Uri.parse('$_baseUrl/achievements/unseen'));
      if (response.statusCode == 200) {
        final data = json.decode(utf8.decode(response.bodyBytes));
        final list = data['achievements'] as List? ?? [];
        return list.cast<Map<String, dynamic>>();
      }
      return [];
    } catch (e) {
      debugPrint('❌ Error loading achievements: $e');
      return [];
    }
  }

  /// يضع علامة "تمت المشاهدة" على الإنجاز
  Future<void> markAchievementSeen(int id) async {
    try {
      await _authedPost(
        Uri.parse('$_baseUrl/achievements/$id/mark-seen'),
        body: '{}',
      );
    } catch (e) {
      debugPrint('❌ Error marking achievement seen: $e');
    }
  }

  /// «هدفي» (bonus study م3): the signed-in employee's goals so far, as they
  /// will be paid -- value, target, what is paid so far, the next tier.
  Future<List<Map<String, dynamic>>> getMyGoalProgress() async {
    final response = await _authedGet(Uri.parse('$_baseUrl/achievements/progress'));
    final body = json.decode(utf8.decode(response.bodyBytes));
    if (response.statusCode == 200 && body is Map) {
      return ((body['goals'] as List?) ?? const []).cast<Map<String, dynamic>>();
    }
    throw ApiException.text(
      body is Map ? (body['message'] ?? body['error'] ?? 'تعذّر تحميل الهدف').toString() : 'تعذّر تحميل الهدف',
    );
  }

  /// يفحص أداء الموظف المرتبط بالمستخدم الحالي ويُنشئ
  /// GoalAchievement تلقائياً إن تحقق الهدف الشخصي.
  /// يُستدعى عند كل عودة للشاشة الرئيسية.
  Future<List<Map<String, dynamic>>> checkGoalProgress() async {
    try {
      final response = await _authedPost(
        Uri.parse('$_baseUrl/achievements/check-progress'),
        body: '{}',
      );
      if (response.statusCode == 200) {
        final data = json.decode(utf8.decode(response.bodyBytes));
        final list = data['achievements'] as List? ?? [];
        return list.cast<Map<String, dynamic>>();
      }
      return [];
    } catch (e) {
      debugPrint('❌ Error checking goal progress: $e');
      return [];
    }
  }

  /// تحديث أهداف الأداء الشخصية للموظف
  Future<Map<String, dynamic>> updateEmployeeGoals(
    int employeeId,
    Map<String, dynamic> goals,
  ) async {
    final token = await _requireAuthToken();
    // إرسال الـ payload كاملاً بما فيه null لإمكانية مسح القيم
    final body = <String, dynamic>{};
    goals.forEach((key, value) {
      if (value is DateTime) {
        body[key] = value.toIso8601String();
      } else {
        body[key] = value;
      }
    });
    final response = await http.put(
      Uri.parse('$_baseUrl/employees/$employeeId/goals'),
      headers: _jsonHeaders(token: token),
      body: json.encode(body),
    );
    if (response.statusCode == 200) {
      return json.decode(utf8.decode(response.bodyBytes));
    }
    throw _apiError(response, fallback: 'فشل تحديث أهداف الموظف');
  }

  /// 🎯 POST /employees/{id}/goal-check
  /// يتحقق من الأهداف الشخصية للموظف ويعيد الإنجازات غير المشاهدة.
  Future<List<Map<String, dynamic>>> checkEmployeeGoals(int employeeId) async {
    final response = await _authedPost(
      Uri.parse('$_baseUrl/employees/$employeeId/goal-check'),
    );
    if (response.statusCode == 200) {
      final data = json.decode(utf8.decode(response.bodyBytes));
      final list = data['achievements'] as List? ?? [];
      return list.cast<Map<String, dynamic>>();
    }
    return [];
  }

  /// وضع علامة "مشاهَد" على إنجاز هدف شخصي
  Future<void> markGoalAchievementSeen(int achievementId) async {
    try {
      await _authedPost(
        Uri.parse('$_baseUrl/goal-achievements/$achievementId/mark-seen'),
        body: '{}',
      );
    } catch (e) {
      debugPrint('❌ markGoalAchievementSeen error: $e');
    }
  }
}



/// A request that can be ended before its answer (the owner, 15 Nov 2026:
/// «تغيير الفترة ... ينهي طلب الفترة السابقة فورا ويبدا بمهمته»): cancel()
/// closes its own connection, so the request in flight ends at once -- its
/// future fails, and the caller has already moved on. One token, one request.
class ApiCancelToken {
  final http.Client _client = http.Client();
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _client.close();
  }
}

/// The pieces list's other filters (ADR-115 م3): weight from and to, section, the weight's source, origin, supplier,
/// the days received and the days left -- each as the server names it.
class PiecesMoreFilters {
  const PiecesMoreFilters({
    this.sectionId,
    this.weightMin,
    this.weightMax,
    this.weightSource,
    this.origin,
    this.supplierId,
    this.receivedFrom,
    this.receivedTo,
    this.leftFrom,
    this.leftTo,
  });

  final int? sectionId;
  final String? weightMin;
  final String? weightMax;
  final String? weightSource;
  final String? origin;
  final int? supplierId;
  final DateTime? receivedFrom;
  final DateTime? receivedTo;
  final DateTime? leftFrom;
  final DateTime? leftTo;

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Map<String, String> get query => {
        if (sectionId != null) 'section_id': '$sectionId',
        if ((weightMin ?? '').trim().isNotEmpty) 'weight_min': weightMin!.trim(),
        if ((weightMax ?? '').trim().isNotEmpty) 'weight_max': weightMax!.trim(),
        if (weightSource != null) 'weight_source': weightSource!,
        if (origin != null) 'origin': origin!,
        if (supplierId != null) 'supplier_id': '$supplierId',
        if (receivedFrom != null) 'received_from': _day(receivedFrom!),
        if (receivedTo != null) 'received_to': _day(receivedTo!),
        if (leftFrom != null) 'left_from': _day(leftFrom!),
        if (leftTo != null) 'left_to': _day(leftTo!),
      };

  /// How many of the filters behind «فلاتر أخرى» are set -- origin, supplier, the two periods.
  int get behind => [origin, supplierId, receivedFrom ?? receivedTo, leftFrom ?? leftTo].where((v) => v != null).length;

  PiecesMoreFilters copyWith({
    Object? sectionId = _keep,
    Object? weightMin = _keep,
    Object? weightMax = _keep,
    Object? weightSource = _keep,
    Object? origin = _keep,
    Object? supplierId = _keep,
    Object? receivedFrom = _keep,
    Object? receivedTo = _keep,
    Object? leftFrom = _keep,
    Object? leftTo = _keep,
  }) =>
      PiecesMoreFilters(
        sectionId: identical(sectionId, _keep) ? this.sectionId : sectionId as int?,
        weightMin: identical(weightMin, _keep) ? this.weightMin : weightMin as String?,
        weightMax: identical(weightMax, _keep) ? this.weightMax : weightMax as String?,
        weightSource: identical(weightSource, _keep) ? this.weightSource : weightSource as String?,
        origin: identical(origin, _keep) ? this.origin : origin as String?,
        supplierId: identical(supplierId, _keep) ? this.supplierId : supplierId as int?,
        receivedFrom: identical(receivedFrom, _keep) ? this.receivedFrom : receivedFrom as DateTime?,
        receivedTo: identical(receivedTo, _keep) ? this.receivedTo : receivedTo as DateTime?,
        leftFrom: identical(leftFrom, _keep) ? this.leftFrom : leftFrom as DateTime?,
        leftTo: identical(leftTo, _keep) ? this.leftTo : leftTo as DateTime?,
      );

  static const _keep = Object();
}
