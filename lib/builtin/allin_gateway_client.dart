import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../domain/allin_gateway.dart';

/// Typed HTTP client speaking the Zkali / HaizhuCode Allin gateway contract
/// (`/health`, `/v1/models`, `/admin/*`).
///
/// The [authKey] is transmitted only in the `Authorization: Bearer` header and
/// is never written to logs or exception messages.
class AllinGatewayClient {
  AllinGatewayClient({
    required String baseUrl,
    required String authKey,
    this.timeout = const Duration(seconds: 25),
    HttpClient Function()? httpClientFactory,
  }) : baseUrl = _normalizeOrigin(baseUrl),
       _authKey = authKey.trim(),
       _clientFactory = httpClientFactory ?? _defaultClientFactory;

  final String baseUrl;
  final String _authKey;
  final Duration timeout;
  final HttpClient Function() _clientFactory;

  static HttpClient _defaultClientFactory() =>
      HttpClient()..connectionTimeout = const Duration(seconds: 6);

  static String _normalizeOrigin(String raw) {
    final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.endsWith('/v1')) {
      return trimmed.substring(0, trimmed.length - 3);
    }
    return trimmed;
  }

  /// OpenAI-compatible base URL (`<origin>/v1`) for OpenCode provider seeding.
  String get openAiBaseUrl => '$baseUrl/v1';

  /// Liveness probe (`GET /health`). Returns false on any network/timeout error.
  Future<bool> probeHealth() async {
    final client = _clientFactory();
    try {
      final request = await client
          .getUrl(Uri.parse('$baseUrl/health'))
          .timeout(const Duration(seconds: 4));
      final response = await request.close().timeout(
        const Duration(seconds: 4),
      );
      await response.drain<void>();
      return response.statusCode >= 200 && response.statusCode < 300;
    } on Object {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<AllinGatewayState> fetchState() async {
    final json = await _requestJson('GET', '/admin/state');
    return AllinGatewayState.fromJson(json);
  }

  Future<void> setEnabled(bool enabled) async {
    await _requestJson('POST', '/admin/enabled', body: {'enabled': enabled});
  }

  Future<AllinProvider> createProvider({
    required String id,
    required String name,
    required String baseUrl,
    required List<String> models,
    String lane = 'openai',
    String authScheme = 'bearer',
    String authFlow = 'manual-token',
    Map<String, String> headers = const {},
    AllinOAuthConfig? oauthConfig,
  }) async {
    final json = await _requestJson(
      'POST',
      '/admin/providers',
      body: {
        'id': id.trim().toLowerCase(),
        'name': name.trim(),
        'lane': lane,
        'baseUrl': baseUrl.trim(),
        'authScheme': authScheme,
        'authFlow': authFlow,
        'models': models,
        if (headers.isNotEmpty) 'headers': headers,
        if (oauthConfig != null) 'oauthConfig': oauthConfig.toJson(),
      },
    );
    final raw = (json['provider'] as Map?)?.cast<String, Object?>() ?? const {};
    return AllinProvider.fromJson(id.trim().toLowerCase(), raw);
  }

  Future<AllinProvider> updateProvider(
    String providerId, {
    bool? enabled,
    String? name,
    String? baseUrl,
    List<String>? models,
    String? notes,
    AllinOAuthConfig? oauthConfig,
  }) async {
    final body = <String, Object?>{
      'enabled': ?enabled,
      'name': ?name,
      'baseUrl': ?baseUrl,
      'models': ?models,
      'notes': ?notes,
      if (oauthConfig != null) 'oauthConfig': oauthConfig.toJson(),
    };
    final json = await _requestJson(
      'PATCH',
      '/admin/providers/${Uri.encodeComponent(providerId)}',
      body: body,
    );
    final raw = (json['provider'] as Map?)?.cast<String, Object?>() ?? const {};
    return AllinProvider.fromJson(providerId, raw);
  }

  Future<void> deleteProvider(String providerId) async {
    await _requestJson(
      'DELETE',
      '/admin/providers/${Uri.encodeComponent(providerId)}',
    );
  }

  Future<AllinAccount> addAccount({
    required String providerId,
    required String access,
    String? label,
    String type = 'token',
    String? proxy,
  }) async {
    final json = await _requestJson(
      'POST',
      '/admin/accounts',
      body: {
        'provider': providerId,
        'access': access.trim(),
        'type': type,
        if (label != null && label.trim().isNotEmpty) 'label': label.trim(),
        if (proxy != null && proxy.trim().isNotEmpty) 'proxy': proxy.trim(),
      },
    );
    final raw = (json['account'] as Map?)?.cast<String, Object?>() ?? const {};
    return AllinAccount.fromJson(raw);
  }

  Future<void> setAccountEnabled(String accountId, bool enabled) async {
    await _requestJson(
      'PATCH',
      '/admin/accounts/${Uri.encodeComponent(accountId)}',
      body: {'enabled': enabled},
    );
  }

  Future<void> deleteAccount(String accountId) async {
    await _requestJson(
      'DELETE',
      '/admin/accounts/${Uri.encodeComponent(accountId)}',
    );
  }

  Future<void> resetAccountCooldown(String accountId) async {
    await _requestJson(
      'POST',
      '/admin/accounts/${Uri.encodeComponent(accountId)}/reset-cooldown',
    );
  }

  Future<({int added, int total})> importKeys({
    required String providerId,
    required String text,
  }) async {
    final json = await _requestJson(
      'POST',
      '/admin/keys',
      body: {'provider': providerId, 'text': text},
    );
    return (
      added: (json['added'] as num?)?.round() ?? 0,
      total: (json['total'] as num?)?.round() ?? 0,
    );
  }

  Future<void> removeKey({
    required String providerId,
    int? index,
    bool clearAll = false,
  }) async {
    await _requestJson(
      'DELETE',
      '/admin/keys',
      body: {
        'provider': providerId,
        'index': ?index,
        if (clearAll) 'clearAll': true,
      },
    );
  }

  Future<void> saveGroups(List<AllinGroup> groups) async {
    await _requestJson(
      'PUT',
      '/admin/groups',
      body: {
        'groups': {for (final g in groups) g.id: g.toJson()},
      },
    );
  }

  Future<void> deleteGroup(String groupId) async {
    await _requestJson(
      'DELETE',
      '/admin/groups/${Uri.encodeComponent(groupId)}',
    );
  }

  Future<({int added, int skipped, int total})> importProxies(
    String text,
  ) async {
    final json = await _requestJson(
      'POST',
      '/admin/proxies',
      body: {'text': text},
    );
    return (
      added: (json['added'] as num?)?.round() ?? 0,
      skipped: (json['skipped'] as num?)?.round() ?? 0,
      total: (json['total'] as num?)?.round() ?? 0,
    );
  }

  Future<int> assignProxies() async {
    final json = await _requestJson('POST', '/admin/proxies/assign');
    return (json['assigned'] as num?)?.round() ?? 0;
  }

  Future<AllinProxyTestResult> testProxy(String proxyId) async {
    final json = await _requestJson(
      'POST',
      '/admin/proxies/${Uri.encodeComponent(proxyId)}/test',
      body: const <String, Object?>{},
    );
    return AllinProxyTestResult.fromJson(json);
  }

  Future<void> deleteProxy(String proxyId) async {
    await _requestJson(
      'DELETE',
      '/admin/proxies/${Uri.encodeComponent(proxyId)}',
    );
  }

  Future<AllinAuthFlow> startAuth({
    required String providerId,
    String providerName = '',
    String? flow,
    AllinOAuthConfig? oauthConfig,
    String? label,
  }) async {
    final json = await _requestJson(
      'POST',
      '/admin/auth/start',
      body: {
        'provider': providerId,
        if (flow != null && flow.isNotEmpty) 'flow': flow,
        if (oauthConfig != null) 'oauthConfig': oauthConfig.toJson(),
        if (label != null && label.trim().isNotEmpty) 'label': label.trim(),
      },
    );
    return AllinAuthFlow.fromStartJson(
      json,
      providerId: providerId,
      providerName: providerName,
    );
  }

  Future<({String status, String error, int? intervalMs})> pollAuth(
    String flowId,
  ) async {
    final json = await _requestJson(
      'POST',
      '/admin/auth/poll',
      body: {'flowId': flowId},
    );
    return (
      status: json['status']?.toString() ?? 'pending',
      error: json['error']?.toString() ?? '',
      intervalMs: (json['intervalMs'] as num?)?.round(),
    );
  }

  Future<({String status, String error})> submitAuthCode({
    required String flowId,
    required String code,
  }) async {
    final json = await _requestJson(
      'POST',
      '/admin/auth/code',
      body: {'flowId': flowId, 'code': code.trim()},
    );
    return (
      status: json['status']?.toString() ?? 'failed',
      error: json['error']?.toString() ?? '',
    );
  }

  Future<void> cancelAuth(String flowId) async {
    await _requestJson('POST', '/admin/auth/cancel', body: {'flowId': flowId});
  }

  Future<AllinAccount> refreshAccount(String accountId) async {
    final json = await _requestJson(
      'POST',
      '/admin/auth/refresh',
      body: {'accountId': accountId},
    );
    final raw = (json['account'] as Map?)?.cast<String, Object?>() ?? const {};
    return AllinAccount.fromJson(raw);
  }

  Future<Map<String, Object?>> _requestJson(
    String method,
    String path, {
    Object? body,
  }) async {
    if (!path.startsWith('/admin/') &&
        !path.startsWith('/v1/') &&
        path != '/health') {
      throw const AllinGatewayException('Unsupported gateway path');
    }
    final uri = Uri.tryParse('$baseUrl$path');
    if (uri == null ||
        !uri.hasAuthority ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw const AllinGatewayException('Invalid gateway URL');
    }
    final client = _clientFactory();
    try {
      final request = await client.openUrl(method, uri).timeout(timeout);
      request.headers.set('Accept', 'application/json');
      if (_authKey.isNotEmpty) {
        request.headers.set('Authorization', 'Bearer $_authKey');
      }
      if (body != null) {
        final encoded = utf8.encode(jsonEncode(body));
        request.headers.contentType = ContentType.json;
        request.contentLength = encoded.length;
        request.add(encoded);
      }
      final response = await request.close().timeout(timeout);
      final text = await utf8.decoder.bind(response).join().timeout(timeout);
      Map<String, Object?>? parsed;
      if (text.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(text);
          if (decoded is Map) parsed = decoded.cast<String, Object?>();
        } on FormatException {
          parsed = null;
        }
      }
      if (response.statusCode >= 400) {
        final errField = parsed?['error'];
        final message = switch (errField) {
          String s when s.trim().isNotEmpty => s.trim(),
          Map m when m['message'] != null => m['message'].toString(),
          _ => 'HTTP ${response.statusCode}',
        };
        throw AllinGatewayException(message, statusCode: response.statusCode);
      }
      return parsed ?? const <String, Object?>{};
    } on AllinGatewayException {
      rethrow;
    } on TimeoutException {
      throw const AllinGatewayException('Gateway request timed out');
    } on SocketException catch (e) {
      throw AllinGatewayException('Gateway unreachable (${e.message})');
    } on Object catch (e) {
      throw AllinGatewayException('Gateway error (${e.runtimeType})');
    } finally {
      client.close(force: true);
    }
  }
}
