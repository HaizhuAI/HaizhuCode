import 'package:flutter/foundation.dart';

/// Default loopback port shared with Zkali's Allin aggregation gateway.
const int defaultAllinGatewayPort = 17332;

/// How HaizhuCode talks to an Allin aggregation gateway.
enum AllinGatewayMode {
  /// Managed inside In-app Ubuntu (`/root/.oc-builtin/allin`).
  inApp,

  /// User-hosted local or LAN gateway exposing the `/admin/*` Bearer contract.
  external,
}

/// Kind of authorization flow reported by `/admin/auth/start`.
enum AllinAuthFlowKind {
  devicePoll('device-poll'),
  loopback('loopback'),
  codePaste('code-paste'),
  webview('webview');

  const AllinAuthFlowKind(this.wire);

  final String wire;

  static AllinAuthFlowKind parse(String? value) => switch (value) {
    'device-poll' => AllinAuthFlowKind.devicePoll,
    'loopback' => AllinAuthFlowKind.loopback,
    'webview' => AllinAuthFlowKind.webview,
    _ => AllinAuthFlowKind.codePaste,
  };
}

/// Error returned when an Allin gateway request fails. Never holds secrets.
class AllinGatewayException implements Exception {
  const AllinGatewayException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => statusCode == null
      ? 'AllinGatewayException($message)'
      : 'AllinGatewayException($statusCode: $message)';
}

/// Cooldown and error counters for one pooled account.
@immutable
class AllinAccountHealth {
  const AllinAccountHealth({
    this.fail = 0,
    this.cooldownUntil = 0,
    this.lastError = '',
  });

  final int fail;
  final int cooldownUntil;
  final String lastError;

  bool isCoolingDown(int nowMs) => cooldownUntil > nowMs;

  factory AllinAccountHealth.fromJson(Map<String, Object?>? json) {
    if (json == null) return const AllinAccountHealth();
    return AllinAccountHealth(
      fail: _asInt(json['fail']),
      cooldownUntil: _asInt(json['cooldownUntil']),
      lastError: _asString(json['lastError']),
    );
  }
}

/// Redacted account snapshot returned by `/admin/state`.
@immutable
class AllinAccount {
  const AllinAccount({
    required this.id,
    required this.label,
    required this.type,
    required this.accessPreview,
    required this.enabled,
    this.hasRefresh = false,
    this.expiresAt = 0,
    this.email = '',
    this.proxy,
    this.createdAt,
    this.health = const AllinAccountHealth(),
  });

  final String id;
  final String label;
  final String type;
  final String accessPreview;
  final bool enabled;
  final bool hasRefresh;
  final int expiresAt;
  final String email;
  final String? proxy;
  final String? createdAt;
  final AllinAccountHealth health;

  factory AllinAccount.fromJson(Map<String, Object?> json) => AllinAccount(
    id: _asString(json['id']),
    label: _asString(json['label']).isEmpty
        ? _asString(json['id'])
        : _asString(json['label']),
    type: _asString(json['type']).isEmpty ? 'token' : _asString(json['type']),
    accessPreview: _asString(json['access']),
    enabled: json['enabled'] != false,
    hasRefresh: json['hasRefresh'] == true,
    expiresAt: _asInt(json['expiresAt']),
    email: _asString(json['email']),
    proxy: _asNullableString(json['proxy']),
    createdAt: json['createdAt']?.toString(),
    health: AllinAccountHealth.fromJson(_asMap(json['health'])),
  );
}

/// Redacted OAuth 2.0 client configuration for a provider.
///
/// The client secret is write-only on the wire; [hasClientSecret] indicates
/// whether one is already saved on the gateway.
@immutable
class AllinOAuthConfig {
  const AllinOAuthConfig({
    this.flow = 'oauth-pkce',
    this.clientId = '',
    this.clientSecret,
    this.hasClientSecret = false,
    this.authorizationUrl = '',
    this.deviceAuthorizationUrl = '',
    this.tokenUrl = '',
    this.userinfoUrl = '',
    this.scope = '',
    this.redirectPort = 0,
    this.redirectPath = '/oauth/callback',
    this.usePkce = true,
  });

  final String flow;
  final String clientId;
  final String? clientSecret;
  final bool hasClientSecret;
  final String authorizationUrl;
  final String deviceAuthorizationUrl;
  final String tokenUrl;
  final String userinfoUrl;
  final String scope;
  final int redirectPort;
  final String redirectPath;
  final bool usePkce;

  bool get isReadyForPkce =>
      clientId.trim().isNotEmpty &&
      authorizationUrl.trim().isNotEmpty &&
      tokenUrl.trim().isNotEmpty;

  bool get isReadyForDevice =>
      clientId.trim().isNotEmpty &&
      deviceAuthorizationUrl.trim().isNotEmpty &&
      tokenUrl.trim().isNotEmpty;

  Map<String, Object?> toJson() => {
    'flow': flow,
    'clientId': clientId.trim(),
    if (clientSecret != null && clientSecret!.trim().isNotEmpty)
      'clientSecret': clientSecret!.trim(),
    'authorizationUrl': authorizationUrl.trim(),
    'deviceAuthorizationUrl': deviceAuthorizationUrl.trim(),
    'tokenUrl': tokenUrl.trim(),
    'userinfoUrl': userinfoUrl.trim(),
    'scope': scope.trim(),
    'redirectPort': redirectPort,
    'redirectPath': redirectPath.trim().isEmpty
        ? '/oauth/callback'
        : redirectPath.trim(),
    'usePkce': usePkce,
  };

  factory AllinOAuthConfig.fromJson(Map<String, Object?> json) =>
      AllinOAuthConfig(
        flow: _asString(json['flow']).isEmpty
            ? 'oauth-pkce'
            : _asString(json['flow']),
        clientId: _asString(json['clientId']),
        hasClientSecret: json['hasClientSecret'] == true,
        authorizationUrl: _asString(json['authorizationUrl']),
        deviceAuthorizationUrl: _asString(json['deviceAuthorizationUrl']),
        tokenUrl: _asString(json['tokenUrl']),
        userinfoUrl: _asString(json['userinfoUrl']),
        scope: _asString(json['scope']),
        redirectPort: _asInt(json['redirectPort']),
        redirectPath: _asString(json['redirectPath']).isEmpty
            ? '/oauth/callback'
            : _asString(json['redirectPath']),
        usePkce: json['usePkce'] != false,
      );
}

/// Redacted provider configuration and credential pool.
@immutable
class AllinProvider {
  const AllinProvider({
    required this.id,
    required this.name,
    required this.lane,
    required this.enabled,
    required this.baseUrl,
    this.custom = false,
    this.authScheme = 'bearer',
    this.authFlow = 'manual-token',
    this.loginUrl = '',
    this.models = const [],
    this.modelsLive = false,
    this.keyProvider = true,
    this.placeholder = false,
    this.oauthConfig,
    this.accounts = const [],
    this.keys = const [],
    this.notes = '',
  });

  final String id;
  final String name;
  final String lane;
  final bool enabled;
  final bool custom;
  final String baseUrl;
  final String authScheme;
  final String authFlow;
  final String loginUrl;
  final List<String> models;
  final bool modelsLive;
  final bool keyProvider;
  final bool placeholder;
  final AllinOAuthConfig? oauthConfig;
  final List<AllinAccount> accounts;
  final List<String> keys;
  final String notes;

  int get credentialCount => accounts.length + keys.length;

  int get activeCredentialCount =>
      accounts.where((a) => a.enabled).length + keys.length;

  factory AllinProvider.fromJson(String id, Map<String, Object?> json) {
    final rawAccounts = json['accounts'];
    final rawKeys = json['keys'];
    final rawModels = json['models'];
    final rawOAuth = _asMap(json['oauthConfig']);
    return AllinProvider(
      id: id,
      name: _asString(json['name']).isEmpty ? id : _asString(json['name']),
      lane: _asString(json['lane']).isEmpty
          ? 'openai'
          : _asString(json['lane']),
      enabled: json['enabled'] != false,
      custom: json['custom'] == true,
      baseUrl: _asString(json['baseUrl']),
      authScheme: _asString(json['authScheme']).isEmpty
          ? 'bearer'
          : _asString(json['authScheme']),
      authFlow: _asString(json['authFlow']).isEmpty
          ? 'manual-token'
          : _asString(json['authFlow']),
      loginUrl: _asString(json['loginUrl']),
      models: rawModels is List
          ? rawModels
                .map((m) => m.toString().trim())
                .where((m) => m.isNotEmpty)
                .toList(growable: false)
          : const [],
      modelsLive: json['modelsLive'] == true,
      keyProvider: json['keyProvider'] != false,
      placeholder: json['placeholder'] == true,
      oauthConfig: rawOAuth == null
          ? null
          : AllinOAuthConfig.fromJson(rawOAuth),
      accounts: rawAccounts is List
          ? rawAccounts
                .whereType<Map>()
                .map((m) => AllinAccount.fromJson(m.cast<String, Object?>()))
                .toList(growable: false)
          : const [],
      keys: rawKeys is List
          ? rawKeys.map((k) => k.toString()).toList(growable: false)
          : const [],
      notes: _asString(json['notes']),
    );
  }
}

/// Ordered fallback routing group (`auto`, `smart-coding`, `reasoning`, ...).
@immutable
class AllinGroup {
  const AllinGroup({
    required this.id,
    required this.display,
    required this.targets,
  });

  final String id;
  final String display;
  final List<String> targets;

  Map<String, Object?> toJson() => {'display': display, 'targets': targets};

  factory AllinGroup.fromJson(String id, Map<String, Object?> json) {
    final rawTargets = json['targets'];
    return AllinGroup(
      id: id,
      display: _asString(json['display']).isEmpty
          ? id
          : _asString(json['display']),
      targets: rawTargets is List
          ? rawTargets
                .map((t) => t.toString().trim())
                .where((t) => t.isNotEmpty)
                .toList(growable: false)
          : const [],
    );
  }
}

/// Redacted proxy entry in the gateway proxy pool.
@immutable
class AllinProxy {
  const AllinProxy({required this.id, required this.url});

  final String id;
  final String url;

  factory AllinProxy.fromJson(Map<String, Object?> json) =>
      AllinProxy(id: _asString(json['id']), url: _asString(json['url']));
}

/// Result of testing one proxy entry (`POST /admin/proxies/:id/test`).
@immutable
class AllinProxyTestResult {
  const AllinProxyTestResult({
    required this.ok,
    required this.latencyMs,
    this.error = '',
  });

  final bool ok;
  final int latencyMs;
  final String error;

  factory AllinProxyTestResult.fromJson(Map<String, Object?> json) =>
      AllinProxyTestResult(
        ok: json['ok'] == true,
        latencyMs: _asInt(json['latencyMs']),
        error: _asString(json['error']),
      );
}

/// Full redacted gateway snapshot returned by `GET /admin/state`.
@immutable
class AllinGatewayState {
  const AllinGatewayState({
    required this.version,
    required this.port,
    required this.enabled,
    required this.providers,
    required this.groups,
    required this.proxies,
    required this.modelCount,
  });

  final String version;
  final int port;
  final bool enabled;
  final List<AllinProvider> providers;
  final List<AllinGroup> groups;
  final List<AllinProxy> proxies;
  final int modelCount;

  int get totalCredentials =>
      providers.fold(0, (sum, p) => sum + p.credentialCount);

  int get activeProviders =>
      providers.where((p) => p.enabled && p.activeCredentialCount > 0).length;

  /// Model IDs suitable for seeding OpenCode's `provider.allin` entry.
  ///
  /// When [onlyConfiguredProviders] is true, only routing groups and models
  /// belonging to enabled providers with at least one account/key are included
  /// (falling back to routing groups when the pool is still empty).
  List<String> syncableModelIds({bool onlyConfiguredProviders = true}) {
    final ids = <String>[];
    final seen = <String>{};
    void addId(String value) {
      final clean = value.trim();
      if (clean.isEmpty || !seen.add(clean)) return;
      if (RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:/-]{0,127}$').hasMatch(clean)) {
        ids.add(clean);
      }
    }

    for (final group in groups) {
      addId(group.id);
    }
    for (final provider in providers) {
      if (!provider.enabled) continue;
      if (onlyConfiguredProviders && provider.activeCredentialCount == 0) {
        continue;
      }
      for (final model in provider.models) {
        addId('${provider.id}/$model');
      }
    }
    if (ids.isEmpty) addId('auto');
    return ids;
  }

  factory AllinGatewayState.fromJson(Map<String, Object?> json) {
    final provMap = _asMap(json['providers']) ?? const {};
    final groupMap = _asMap(json['groups']) ?? const {};
    final rawProxies = json['proxies'];
    final providers = <AllinProvider>[
      for (final entry in provMap.entries)
        if (entry.value is Map)
          AllinProvider.fromJson(
            entry.key,
            (entry.value! as Map).cast<String, Object?>(),
          ),
    ];
    final groups = <AllinGroup>[
      for (final entry in groupMap.entries)
        if (entry.value is Map)
          AllinGroup.fromJson(
            entry.key,
            (entry.value! as Map).cast<String, Object?>(),
          ),
    ];
    final proxies = rawProxies is List
        ? rawProxies
              .whereType<Map>()
              .map((m) => AllinProxy.fromJson(m.cast<String, Object?>()))
              .toList(growable: false)
        : const <AllinProxy>[];
    return AllinGatewayState(
      version: _asString(json['version']),
      port: _asInt(json['port']) > 0
          ? _asInt(json['port'])
          : defaultAllinGatewayPort,
      enabled: json['enabled'] != false,
      providers: providers,
      groups: groups,
      proxies: proxies,
      modelCount: _asInt(json['models']),
    );
  }
}

/// Live authorization flow returned by `/admin/auth/start` and updated by poll.
@immutable
class AllinAuthFlow {
  const AllinAuthFlow({
    required this.flowId,
    required this.providerId,
    required this.kind,
    this.providerName = '',
    this.authorizeUrl = '',
    this.redirectUri = '',
    this.userCode = '',
    this.instructions = '',
    this.intervalMs = 2500,
    this.status = 'pending',
    this.error = '',
    this.manualHint = false,
  });

  final String flowId;
  final String providerId;
  final String providerName;
  final AllinAuthFlowKind kind;
  final String authorizeUrl;
  final String redirectUri;
  final String userCode;
  final String instructions;
  final int intervalMs;
  final String status;
  final String error;
  final bool manualHint;

  bool get shouldPoll =>
      (kind == AllinAuthFlowKind.devicePoll ||
          kind == AllinAuthFlowKind.loopback) &&
      status != 'done' &&
      status != 'failed' &&
      status != 'expired';

  bool get acceptsCode =>
      (kind == AllinAuthFlowKind.loopback ||
          kind == AllinAuthFlowKind.codePaste) &&
      status != 'done';

  AllinAuthFlow copyWith({
    String? status,
    String? error,
    int? intervalMs,
    String? providerName,
  }) => AllinAuthFlow(
    flowId: flowId,
    providerId: providerId,
    providerName: providerName ?? this.providerName,
    kind: kind,
    authorizeUrl: authorizeUrl,
    redirectUri: redirectUri,
    userCode: userCode,
    instructions: instructions,
    intervalMs: intervalMs ?? this.intervalMs,
    status: status ?? this.status,
    error: error ?? this.error,
    manualHint: manualHint,
  );

  factory AllinAuthFlow.fromStartJson(
    Map<String, Object?> json, {
    required String providerId,
    String providerName = '',
  }) => AllinAuthFlow(
    flowId: _asString(json['flowId']),
    providerId: providerId,
    providerName: providerName.isEmpty ? providerId : providerName,
    kind: AllinAuthFlowKind.parse(_asString(json['kind'])),
    authorizeUrl: _asString(json['authorizeUrl']).isNotEmpty
        ? _asString(json['authorizeUrl'])
        : _asString(json['url']),
    redirectUri: _asString(json['redirectUri']),
    userCode: _asString(json['userCode']),
    instructions: _asString(json['instructions']),
    intervalMs: _asInt(json['intervalMs']) >= 1000
        ? _asInt(json['intervalMs'])
        : 2500,
    manualHint: json['manualHint'] == true,
  );
}

String _asString(Object? v) => v == null ? '' : v.toString();

String? _asNullableString(Object? v) {
  if (v == null) return null;
  final s = v.toString().trim();
  return s.isEmpty ? null : s;
}

int _asInt(Object? v) => switch (v) {
  int i => i,
  num n => n.round(),
  String s => int.tryParse(s) ?? 0,
  _ => 0,
};

Map<String, Object?>? _asMap(Object? v) =>
    v is Map ? v.cast<String, Object?>() : null;
