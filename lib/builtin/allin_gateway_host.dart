import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/allin_gateway.dart';
import '../domain/server_gateway.dart' show CustomProviderSpec;
import '../state/profiles.dart';
import 'allin_gateway_client.dart';
import 'builtin_linux.dart';
import 'builtin_server.dart' show looksLikeInAppServer;

/// Why starting or stopping the in-app Allin gateway stopped.
enum AllinSetupFailure {
  linuxNotReady,
  noNode,
  nodeTooOld,
  copy,
  prepare,
  start,
  remove,
}

class AllinSetupException implements Exception {
  const AllinSetupException(this.failure, [this.detail]);

  final AllinSetupFailure failure;
  final String? detail;

  @override
  String toString() => 'AllinSetupException($failure)';
}

/// Manages the bundled Allin aggregation gateway (`tool/allin/haizhu-allin-gw.mjs`)
/// inside In-app Ubuntu (following the same security boundary as
/// `InAppQuotaCollector`), as well as optional external gateway connection
/// details scoped per [ServerProfile].
///
/// Security invariants:
///  - The loopback admin Bearer key is created with `Random.secure()`, kept in
///    `FlutterSecureStorage` (`oc.allinToken.<profileId>`), and staged as a
///    `0600` file inside In-app Ubuntu. It never appears on a command line.
///  - Listens on `127.0.0.1:17332` only.
///  - All preference keys live under `oc.allin*.<profileId>` so deleting a
///    server profile removes them together with the secure-storage tokens.
class InAppAllinGateway {
  InAppAllinGateway({
    required this.prefs,
    BuiltinLinux? linux,
    FlutterSecureStorage? secure,
    Random? random,
    Future<String> Function()? loadScript,
    Future<Directory> Function()? rootfs,
    Future<bool> Function(String baseUrl, String token)? probe,
    bool? supported,
    this.probeAttempts = 20,
    this.probeDelay = const Duration(milliseconds: 500),
  }) : _linux = linux ?? BuiltinLinux(),
       _secure = secure ?? const FlutterSecureStorage(),
       _random = random ?? Random.secure(),
       _loadScript = loadScript ?? _bundledScript,
       _rootfsOverride = rootfs,
       _supported = supported,
       _probe = probe ?? _defaultProbe;

  final SharedPreferences prefs;
  final BuiltinLinux _linux;
  final FlutterSecureStorage _secure;
  final Random _random;
  final Future<String> Function() _loadScript;
  final Future<Directory> Function()? _rootfsOverride;
  final bool? _supported;
  final Future<bool> Function(String baseUrl, String token) _probe;
  final int probeAttempts;
  final Duration probeDelay;

  static const scriptAsset = 'tool/allin/haizhu-allin-gw.mjs';
  static const int port = defaultAllinGatewayPort;
  static const String localOrigin = 'http://127.0.0.1:$defaultAllinGatewayPort';
  static const String serviceName = 'allin';
  static const String dir = '/root/.oc-builtin/allin';
  static const String scriptPath = '$dir/haizhu-allin-gw.mjs';
  static const String tokenPath = '$dir/admin.token';
  static const String openCodeProviderId = 'allin';
  static const String openCodeProviderName = 'Allin Gateway';

  static String tokenKey(String profileId) =>
      '${ProfileStore.allinTokenKeyPrefix}$profileId';

  static String externalTokenKey(String profileId) =>
      '${ProfileStore.allinExtTokenKeyPrefix}$profileId';

  static String enabledKey(String profileId) => 'oc.allinEnabled.$profileId';
  static String externalUrlKey(String profileId) => 'oc.allinUrl.$profileId';

  static Future<String> _bundledScript() => rootBundle.loadString(scriptAsset);

  bool get supported => _supported ?? BuiltinLinux.supported;

  bool appliesToInApp(ServerProfile? profile) =>
      supported && looksLikeInAppServer(profile);

  bool isEnabled(String profileId) =>
      prefs.getBool(enabledKey(profileId)) ?? false;

  String? savedExternalUrl(String profileId) {
    final value = prefs.getString(externalUrlKey(profileId))?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  Future<String?> readToken(
    String profileId, {
    AllinGatewayMode mode = AllinGatewayMode.inApp,
  }) async {
    try {
      final key = mode == AllinGatewayMode.external
          ? externalTokenKey(profileId)
          : tokenKey(profileId);
      final value = await _secure.read(key: key);
      return value == null || value.isEmpty ? null : value;
    } on Object {
      return null;
    }
  }

  Future<void> saveExternalConnection(
    String profileId, {
    required String baseUrl,
    required String token,
  }) async {
    final cleanUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(cleanUrl);
    if (uri == null ||
        !uri.hasAuthority ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw const AllinGatewayException('Invalid gateway URL');
    }
    await prefs.setString(externalUrlKey(profileId), cleanUrl);
    final trimmedToken = token.trim();
    if (trimmedToken.isNotEmpty) {
      await _secure.write(
        key: externalTokenKey(profileId),
        value: trimmedToken,
      );
    }
  }

  Future<void> clearExternalConnection(String profileId) async {
    await prefs.remove(externalUrlKey(profileId));
    try {
      await _secure.delete(key: externalTokenKey(profileId));
    } on Object {
      // Best-effort cleanup.
    }
  }

  /// Creates a client for either the in-app gateway or a saved external URL.
  Future<AllinGatewayClient?> clientFor(
    String profileId, {
    required AllinGatewayMode mode,
  }) async {
    final token = await readToken(profileId, mode: mode);
    if (token == null || token.isEmpty) return null;
    final url = mode == AllinGatewayMode.external
        ? savedExternalUrl(profileId)
        : localOrigin;
    if (url == null || url.isEmpty) return null;
    return AllinGatewayClient(baseUrl: url, authKey: token);
  }

  /// Builds the `provider.allin` entry written to OpenCode via
  /// `ConnectionController.upsertCustomProvider`.
  static CustomProviderSpec buildOpenCodeProviderSpec({
    required String origin,
    required String apiKey,
    required List<String> models,
    int? contextLimit,
    int? inputLimit,
    int? outputLimit,
    bool reasoning = false,
    String? defaultEffort,
  }) {
    final normalized = origin.trim().replaceAll(RegExp(r'/+$'), '');
    final baseURL = normalized.endsWith('/v1') ? normalized : '$normalized/v1';
    return CustomProviderSpec(
      id: openCodeProviderId,
      name: openCodeProviderName,
      baseURL: baseURL,
      apiKey: apiKey.trim(),
      models: models.isEmpty ? const ['auto'] : models,
      contextLimit: contextLimit,
      inputLimit: inputLimit,
      outputLimit: outputLimit,
      reasoning: reasoning,
      defaultEffort: defaultEffort,
    );
  }

  static Future<bool> _defaultProbe(String baseUrl, String token) =>
      AllinGatewayClient(baseUrl: baseUrl, authKey: token).probeHealth();

  Future<Directory> _rootfs() async {
    final override = _rootfsOverride;
    if (override != null) return override();
    return Directory(
      '${(await getApplicationSupportDirectory()).path}/linux/ubuntu',
    );
  }

  String _newToken() {
    final bytes = List<int>.generate(36, (_) => _random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  static int? parseNodeMajor(String output) {
    final match = RegExp(r'ag node=(\d+)').firstMatch(output);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  String serviceScript() =>
      'set -eu\n'
      'umask 077\n'
      'cd $dir\n'
      'export HZ_ALLIN_DIR=$dir\n'
      'export HZ_ALLIN_HOST=127.0.0.1\n'
      'export HZ_ALLIN_PORT=$port\n'
      'export HZ_ALLIN_AUTH_TOKEN_FILE=$tokenPath\n'
      'exec node $scriptPath\n';

  Future<bool> _place(Directory root, String path, String content) async {
    final file = File('${root.path}$path');
    final bytes = utf8.encode(content);
    if (await file.exists()) {
      final current = sha256.convert(await file.readAsBytes());
      if (current == sha256.convert(bytes)) return false;
    }
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    return true;
  }

  Future<void> _stageToken(Directory root, String token) async {
    final file = File('${root.path}$tokenPath');
    await file.parent.create(recursive: true);
    await file.writeAsString('$token\n', flush: true);
  }

  Future<AllinSetupException?> _checkLinux() async {
    final status = await _linux.status();
    if (!status.installed || status.phase != BuiltinLinuxPhase.ready) {
      return const AllinSetupException(AllinSetupFailure.linuxNotReady);
    }
    return null;
  }

  /// Installs and starts the bundled Allin gateway inside In-app Ubuntu.
  Future<AllinGatewayClient> setUp(ServerProfile profile) async {
    final id = profile.id;
    final linuxProblem = await _checkLinux();
    if (linuxProblem != null) throw linuxProblem;

    final node = await _linux.run(
      'v=\$(node -p "process.versions.node" 2>/dev/null) || v=; '
      'echo "ag node=\${v%%.*}"',
      timeout: const Duration(seconds: 30),
    );
    final major = parseNodeMajor(node.output);
    if (major == null) {
      throw const AllinSetupException(AllinSetupFailure.noNode);
    }
    if (major < 20) {
      throw AllinSetupException(
        AllinSetupFailure.nodeTooOld,
        'Node $major is installed; the Allin gateway requires Node 20 or later.',
      );
    }

    final Directory root;
    final String token;
    try {
      root = await _rootfs();
      final source = await _loadScript();
      await _place(root, scriptPath, source);
      var stored = await _secure.read(key: tokenKey(id));
      if (stored == null || stored.length < 32) {
        stored = _newToken();
        await _secure.write(key: tokenKey(id), value: stored);
      }
      token = stored;
      await _stageToken(root, token);
    } on Object catch (error) {
      throw AllinSetupException(
        AllinSetupFailure.copy,
        'Copying gateway into In-app Ubuntu failed (${error.runtimeType}).',
      );
    }

    final modes = await _linux.run(
      'umask 077; chmod 700 $dir && chmod 600 $tokenPath $scriptPath '
      '&& echo "ag files=ok"',
      timeout: const Duration(seconds: 30),
    );
    if (!modes.output.contains('ag files=ok')) {
      throw const AllinSetupException(
        AllinSetupFailure.prepare,
        'Could not tighten gateway file permissions in In-app Ubuntu.',
      );
    }

    try {
      await _linux.startService(
        serviceName,
        serviceScript(),
        port: port,
        notice: null,
      );
    } on Object catch (error) {
      throw AllinSetupException(
        AllinSetupFailure.start,
        'Gateway process did not start (${error.runtimeType}).',
      );
    }

    var answered = false;
    for (var i = 0; i < probeAttempts && !answered; i++) {
      answered = await _probe(localOrigin, token);
      if (!answered) await Future<void>.delayed(probeDelay);
    }
    if (!answered) {
      var svcLog = '';
      try {
        svcLog = await _linux.serviceLog(serviceName);
      } on Object {
        // Best-effort diagnostics.
      }
      throw AllinSetupException(
        AllinSetupFailure.start,
        svcLog.trim().isEmpty
            ? 'Allin gateway did not answer /health in time.'
            : svcLog.trim(),
      );
    }
    await prefs.setBool(enabledKey(id), true);
    return AllinGatewayClient(baseUrl: localOrigin, authKey: token);
  }

  /// Restarts the in-app gateway quietly if it was previously enabled.
  Future<bool> ensureRunning(ServerProfile profile) async {
    if (!appliesToInApp(profile) || !isEnabled(profile.id)) return false;
    try {
      if (await _checkLinux() != null) return false;
      final token = await readToken(profile.id);
      if (token == null) return false;
      final root = await _rootfs();
      final changed = await _place(root, scriptPath, await _loadScript());
      final status = await _linux.status();
      if (!changed && status.services.contains(serviceName)) {
        if (await _probe(localOrigin, token)) return true;
      }
      await _stageToken(root, token);
      await _linux.run(
        'chmod 700 $dir && chmod 600 $tokenPath $scriptPath',
        timeout: const Duration(seconds: 30),
      );
      await _linux.startService(
        serviceName,
        serviceScript(),
        port: port,
        notice: null,
      );
      return true;
    } on Object {
      return false;
    }
  }

  Future<String> log() => _linux.serviceLog(serviceName);

  /// Stops the in-app gateway service while preserving stored provider pool
  /// unless [wipeData] is true.
  Future<void> stop(String profileId, {bool wipeData = false}) async {
    await _linux.stopService(serviceName);
    if (wipeData) {
      final result = await _linux.run(
        'rm -rf $dir && echo "ag removed"',
        timeout: const Duration(minutes: 1),
      );
      if (!result.output.contains('ag removed')) {
        throw const AllinSetupException(AllinSetupFailure.remove);
      }
      await _secure.delete(key: tokenKey(profileId));
    }
    await prefs.setBool(enabledKey(profileId), false);
  }

  /// Cleans up tokens & prefs when a server profile is deleted.
  Future<void> removeForProfile(String profileId) async {
    try {
      await _secure.delete(key: tokenKey(profileId));
      await _secure.delete(key: externalTokenKey(profileId));
    } on Object {
      // Best-effort cleanup.
    }
    await prefs.remove(enabledKey(profileId));
    await prefs.remove(externalUrlKey(profileId));
  }
}
