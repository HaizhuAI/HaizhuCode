import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haizhucode/builtin/allin_gateway_client.dart';
import 'package:haizhucode/builtin/allin_gateway_host.dart';
import 'package:haizhucode/domain/allin_gateway.dart';
import 'package:haizhucode/l10n/app_localizations.dart';
import 'package:haizhucode/state/connection.dart';
import 'package:haizhucode/state/profiles.dart';
import 'package:haizhucode/ui/app_theme.dart';
import 'package:haizhucode/ui/screens/library_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _secureChannel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final secureStore = <String, String>{};
  HttpOverrides? savedHttpOverrides;

  setUp(() {
    savedHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    secureStore.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureChannel, (call) async {
          final args = (call.arguments as Map?) ?? const {};
          final key = args['key']?.toString();
          return switch (call.method) {
            'read' => key == null ? null : secureStore[key],
            'write' => () {
              if (key != null) {
                secureStore[key] = args['value']?.toString() ?? '';
              }
              return null;
            }(),
            'delete' => () {
              if (key != null) secureStore.remove(key);
              return null;
            }(),
            'readAll' => Map<String, String>.from(secureStore),
            'deleteAll' => () {
              secureStore.clear();
              return null;
            }(),
            _ => null,
          };
        });
  });

  tearDown(() {
    HttpOverrides.global = savedHttpOverrides;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureChannel, null);
  });

  group('AllinGatewayState domain model', () {
    test('parses Zkali-compatible state and computes syncable models', () {
      final state = AllinGatewayState.fromJson({
        'version': '1.2.0',
        'port': 17332,
        'enabled': true,
        'models': 6,
        'groups': {
          'auto': {
            'display': 'Auto Smart Route',
            'targets': ['openai', 'anthropic'],
          },
        },
        'providers': {
          'openai': {
            'name': 'OpenAI',
            'lane': 'openai',
            'enabled': true,
            'baseUrl': 'https://api.openai.com/v1',
            'models': ['gpt-5.1', 'gpt-4o'],
            'accounts': [
              {
                'id': 'acc_1',
                'label': 'main',
                'type': 'oauth',
                'access': 'eyJh…9999',
                'hasRefresh': true,
                'enabled': true,
                'health': {'fail': 0, 'cooldownUntil': 0, 'lastError': ''},
              },
            ],
            'keys': ['sk-1…abcd'],
          },
          'deepseek': {
            'name': 'DeepSeek',
            'lane': 'openai',
            'enabled': true,
            'baseUrl': 'https://api.deepseek.com/v1',
            'models': ['deepseek-chat'],
            'accounts': const <Object?>[],
            'keys': const <Object?>[],
          },
        },
        'proxies': [
          {'id': 'px_1', 'url': 'socks5://al***:***@127.0.0.1:1080'},
        ],
      });

      expect(state.version, '1.2.0');
      expect(state.port, 17332);
      expect(state.activeProviders, 1);
      expect(state.totalCredentials, 2);
      expect(state.proxies.single.id, 'px_1');
      expect(state.syncableModelIds(onlyConfiguredProviders: true), [
        'auto',
        'openai/gpt-5.1',
        'openai/gpt-4o',
      ]);
      expect(state.syncableModelIds(onlyConfiguredProviders: false), [
        'auto',
        'openai/gpt-5.1',
        'openai/gpt-4o',
        'deepseek/deepseek-chat',
      ]);
    });

    test(
      'builds valid OpenCode CustomProviderSpec with five-tier thinking',
      () {
        final spec = InAppAllinGateway.buildOpenCodeProviderSpec(
          origin: 'http://127.0.0.1:17332/',
          apiKey: 'secret-bearer',
          models: const ['auto', 'openai/gpt-5.1'],
          reasoning: true,
          defaultEffort: 'medium',
        );
        final json = spec.toConfigJson();
        expect(json['name'], 'Allin Gateway');
        final options = json['options']! as Map<String, Object?>;
        expect(options['baseURL'], 'http://127.0.0.1:17332/v1');
        expect(options['apiKey'], 'secret-bearer');
        final models = json['models']! as Map<String, Object?>;
        expect(models.keys, ['auto', 'openai/gpt-5.1']);
        final autoEntry = models['auto']! as Map<String, Object?>;
        expect(autoEntry['reasoning'], isTrue);
        expect((autoEntry['variants']! as Map<String, Object?>).keys, [
          'none',
          'low',
          'medium',
          'high',
          'xhigh',
        ]);
      },
    );
  });

  group('AllinGatewayClient & AllinGatewaySheet', () {
    test(
      'communicates with mock loopback admin API using Bearer auth',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        final requests = <String>[];
        server.listen((req) async {
          requests.add('${req.method} ${req.uri.path}');
          final text = await utf8.decoder.bind(req).join();
          if (req.uri.path == '/health') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({'ok': true}));
            await req.response.close();
            return;
          }
          if (req.headers.value('authorization') != 'Bearer test-key-xyz') {
            req.response.statusCode = 401;
            req.response.write(jsonEncode({'error': 'Unauthorized'}));
            await req.response.close();
            return;
          }
          req.response.headers.contentType = ContentType.json;
          if (req.method == 'GET' && req.uri.path == '/admin/state') {
            req.response.write(
              jsonEncode({
                'version': '1.2.0',
                'port': server.port,
                'enabled': true,
                'models': 2,
                'providers': {
                  'openai': {
                    'name': 'OpenAI',
                    'lane': 'openai',
                    'enabled': true,
                    'baseUrl': 'https://api.openai.com/v1',
                    'models': ['gpt-5.1'],
                    'accounts': const <Object?>[],
                    'keys': const <Object?>[],
                  },
                },
                'groups': {
                  'auto': {
                    'display': 'Auto Smart Route',
                    'targets': ['openai'],
                  },
                },
                'proxies': const <Object?>[],
              }),
            );
          } else if (req.method == 'POST' &&
              req.uri.path == '/admin/auth/start') {
            final body = jsonDecode(text) as Map<String, Object?>;
            expect(body['provider'], 'openai');
            req.response.write(
              jsonEncode({
                'flowId': 'flow_abc',
                'kind': 'device-poll',
                'authorizeUrl': 'https://example.com/device',
                'userCode': 'WXYZ-9876',
                'intervalMs': 2000,
                'instructions': 'Enter code WXYZ-9876.',
              }),
            );
          } else if (req.method == 'POST' &&
              req.uri.path == '/admin/auth/poll') {
            req.response.write(jsonEncode({'status': 'done'}));
          } else if (req.method == 'POST' && req.uri.path == '/admin/keys') {
            req.response.write(
              jsonEncode({'ok': true, 'added': 2, 'total': 2}),
            );
          } else {
            req.response.write(jsonEncode({'ok': true}));
          }
          await req.response.close();
        });

        final client = AllinGatewayClient(
          baseUrl: 'http://127.0.0.1:${server.port}/v1',
          authKey: 'test-key-xyz',
        );
        expect(await client.probeHealth(), isTrue);
        expect(client.openAiBaseUrl, 'http://127.0.0.1:${server.port}/v1');

        final state = await client.fetchState();
        expect(state.providers.single.id, 'openai');

        final keys = await client.importKeys(
          providerId: 'openai',
          text: 'sk-a\nsk-b',
        );
        expect(keys.added, 2);

        final flow = await client.startAuth(
          providerId: 'openai',
          providerName: 'OpenAI',
          flow: 'oauth-device',
        );
        expect(flow.kind, AllinAuthFlowKind.devicePoll);
        expect(flow.userCode, 'WXYZ-9876');

        final poll = await client.pollAuth(flow.flowId);
        expect(poll.status, 'done');
        expect(requests, contains('POST /admin/auth/start'));
      },
    );

    test('InAppAllinGateway cleans up profile prefs and secure keys', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final host = InAppAllinGateway(prefs: prefs, supported: false);
      await host.saveExternalConnection(
        'prof1',
        baseUrl: 'http://127.0.0.1:17332/',
        token: 'my-secret-token',
      );
      expect(host.savedExternalUrl('prof1'), 'http://127.0.0.1:17332');
      expect(
        await host.readToken('prof1', mode: AllinGatewayMode.external),
        'my-secret-token',
      );
      await host.removeForProfile('prof1');
      expect(host.savedExternalUrl('prof1'), isNull);
      expect(
        await host.readToken('prof1', mode: AllinGatewayMode.external),
        isNull,
      );
    });

    testWidgets(
      'AllinGatewaySheet renders providers, groups, and proxies tabs',
      (tester) async {
        final client = _FakeAllinGatewayClient(
          AllinGatewayState.fromJson({
            'version': '1.2.0',
            'port': 17332,
            'enabled': true,
            'models': 3,
            'providers': {
              'openai': {
                'name': 'OpenAI',
                'lane': 'openai',
                'enabled': true,
                'baseUrl': 'https://api.openai.com/v1',
                'models': ['gpt-5.1', 'gpt-4o'],
                'accounts': const <Object?>[],
                'keys': ['sk-1…2345'],
              },
            },
            'groups': {
              'auto': {
                'display': 'Auto Smart Route',
                'targets': ['openai'],
              },
            },
            'proxies': [
              {'id': 'px_1', 'url': 'http://127.0.0.1:7890'},
            ],
          }),
        );

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final controller = ConnectionController(ProfileStore(prefs: prefs));
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: AllinGatewaySheet(
                  controller: controller,
                  clientOverride: client,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('allin-provider-openai')),
          findsOneWidget,
        );
        expect(find.text('OpenAI'), findsOneWidget);

        await tester.tap(find.text('Groups'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('allin-group-auto')), findsOneWidget);

        await tester.tap(find.text('Proxies'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('allin-proxy-px_1')), findsOneWidget);
      },
    );
  });
}

class _FakeAllinGatewayClient extends AllinGatewayClient {
  _FakeAllinGatewayClient(this._state)
    : super(baseUrl: 'http://127.0.0.1:17332', authKey: 'fixture');

  final AllinGatewayState _state;

  @override
  Future<bool> probeHealth() async => true;

  @override
  Future<AllinGatewayState> fetchState() async => _state;
}
