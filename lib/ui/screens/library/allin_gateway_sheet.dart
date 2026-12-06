part of '../library_screen.dart';

enum _AllinTab { providers, groups, proxies }

/// Full Allin aggregation gateway management sheet opened from Providers.
///
/// Speaks the Zkali-compatible `/admin/*` Bearer contract either to the
/// bundled gateway hosted inside In-app Ubuntu (`InAppAllinGateway`) or to a
/// user-hosted external gateway over loopback / LAN.
class AllinGatewaySheet extends StatefulWidget {
  const AllinGatewaySheet({
    super.key,
    required this.controller,
    this.hostOverride,
    this.clientOverride,
    this.onSynced,
  });

  final ConnectionController controller;

  @visibleForTesting
  final InAppAllinGateway? hostOverride;

  @visibleForTesting
  final AllinGatewayClient? clientOverride;

  final VoidCallback? onSynced;

  @override
  State<AllinGatewaySheet> createState() => _AllinGatewaySheetState();
}

class _AllinGatewaySheetState extends State<AllinGatewaySheet> {
  late final InAppAllinGateway _host =
      widget.hostOverride ??
      InAppAllinGateway(prefs: widget.controller.store.prefs);
  late final int _location = widget.controller.locationRevision;

  final TextEditingController _extUrl = TextEditingController();
  final TextEditingController _extToken = TextEditingController();
  final TextEditingController _search = TextEditingController();
  final TextEditingController _authCode = TextEditingController();
  final TextEditingController _groupId = TextEditingController();
  final TextEditingController _groupDisplay = TextEditingController();
  final TextEditingController _groupTargets = TextEditingController();
  final TextEditingController _proxyInput = TextEditingController();

  AllinGatewayMode _mode = AllinGatewayMode.inApp;
  _AllinTab _tab = _AllinTab.providers;
  AllinGatewayClient? _client;
  AllinGatewayState? _state;
  AllinAuthFlow? _activeFlow;
  Timer? _pollTimer;

  bool _loading = true;
  bool _busy = false;
  bool _syncing = false;
  bool _syncConfiguredOnly = true;
  bool _syncThinking = true;
  String _query = '';
  String? _notice;
  AppStatusTone _noticeTone = AppStatusTone.neutral;
  final Map<String, AllinProxyTestResult> _proxyTests = {};

  AppLocalizations get _l10n =>
      lookupAppLocalizations(Localizations.localeOf(context));

  String get _profileId => widget.controller.profile?.id ?? 'default';

  bool get _inAppAvailable => _host.appliesToInApp(widget.controller.profile);

  @override
  void initState() {
    super.initState();
    final savedExt = _host.savedExternalUrl(_profileId);
    _extUrl.text = savedExt ?? InAppAllinGateway.localOrigin;
    if (widget.clientOverride != null) {
      _client = widget.clientOverride;
      _mode = AllinGatewayMode.external;
    } else if (!_inAppAvailable ||
        (savedExt != null && !_host.isEnabled(_profileId))) {
      _mode = AllinGatewayMode.external;
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _extUrl.dispose();
    _extToken.dispose();
    _search.dispose();
    _authCode.dispose();
    _groupId.dispose();
    _groupDisplay.dispose();
    _groupTargets.dispose();
    _proxyInput.dispose();
    super.dispose();
  }

  void _say(String message, {AppStatusTone tone = AppStatusTone.neutral}) {
    if (!mounted) return;
    setState(() {
      _notice = message;
      _noticeTone = tone;
    });
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final client =
          widget.clientOverride ??
          await _host.clientFor(_profileId, mode: _mode);
      if (client == null) {
        if (mounted) {
          setState(() {
            _client = null;
            _state = null;
            _loading = false;
          });
        }
        return;
      }
      final state = await client.fetchState();
      if (!mounted) return;
      setState(() {
        _client = client;
        _state = state;
        _loading = false;
      });
    } on AllinGatewayException catch (e) {
      if (!mounted) return;
      setState(() {
        _state = null;
        _loading = false;
        _notice = e.message;
        _noticeTone = AppStatusTone.failure;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _state = null;
        _loading = false;
        _notice = _l10n.allinFailureGeneric(e.runtimeType.toString());
        _noticeTone = AppStatusTone.failure;
      });
    }
  }

  Future<void> _runBusy(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await action();
    } on AllinSetupException catch (e) {
      final l10n = _l10n;
      final msg = switch (e.failure) {
        AllinSetupFailure.linuxNotReady => l10n.allinFailureLinux,
        AllinSetupFailure.noNode ||
        AllinSetupFailure.nodeTooOld => e.detail ?? l10n.allinFailureNoNode,
        _ => l10n.allinFailureGeneric(e.detail ?? e.failure.name),
      };
      _say(msg, tone: AppStatusTone.failure);
    } on AllinGatewayException catch (e) {
      _say(e.message, tone: AppStatusTone.failure);
    } on Object catch (e) {
      _say(
        _l10n.allinFailureGeneric(e.runtimeType.toString()),
        tone: AppStatusTone.failure,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleInApp(bool enable) => _runBusy(() async {
    final profile = widget.controller.profile;
    if (profile == null) return;
    if (enable) {
      final client = await _host.setUp(profile);
      final state = await client.fetchState();
      if (mounted) {
        setState(() {
          _client = client;
          _state = state;
        });
      }
    } else {
      await _host.stop(profile.id);
      if (mounted) {
        setState(() {
          _state = null;
          _stopPolling();
          _activeFlow = null;
        });
      }
    }
  });

  Future<void> _connectExternal() => _runBusy(() async {
    final url = _extUrl.text.trim();
    final typed = _extToken.text.trim();
    final existing = await _host.readToken(
      _profileId,
      mode: AllinGatewayMode.external,
    );
    final token = typed.isNotEmpty ? typed : (existing ?? '');
    await _host.saveExternalConnection(_profileId, baseUrl: url, token: token);
    _extToken.clear();
    final client = AllinGatewayClient(baseUrl: url, authKey: token);
    final state = await client.fetchState();
    if (!mounted) return;
    setState(() {
      _client = client;
      _state = state;
    });
  });

  Future<void> _syncToOpenCode() async {
    final client = _client;
    final state = _state;
    if (_syncing || client == null || state == null) return;
    setState(() {
      _syncing = true;
      _notice = null;
    });
    try {
      final token =
          await _host.readToken(_profileId, mode: _mode) ?? 'allin-local';
      final models = state.syncableModelIds(
        onlyConfiguredProviders: _syncConfiguredOnly,
      );
      final spec = InAppAllinGateway.buildOpenCodeProviderSpec(
        origin: client.baseUrl,
        apiKey: token,
        models: models,
        reasoning: _syncThinking,
        defaultEffort: _syncThinking ? 'medium' : null,
      );
      await widget.controller.importCustomProvider(
        spec,
        locationRevision: _location,
      );
      widget.onSynced?.call();
      _say(_l10n.allinSyncDone(models.length), tone: AppStatusTone.ok);
    } on Object catch (e) {
      _say(_l10n.allinSyncFailed(e.toString()), tone: AppStatusTone.failure);
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _beginFlow(AllinAuthFlow flow) {
    _stopPolling();
    _authCode.clear();
    setState(() => _activeFlow = flow);
    if (flow.authorizeUrl.isNotEmpty) {
      unawaited(openExternalLink(context, flow.authorizeUrl));
    }
    if (flow.shouldPoll) {
      final interval = Duration(
        milliseconds: flow.intervalMs.clamp(1500, 15000),
      );
      _pollTimer = Timer.periodic(
        interval,
        (_) => unawaited(_pollActiveFlow()),
      );
    }
  }

  Future<void> _pollActiveFlow() async {
    final client = _client;
    final flow = _activeFlow;
    if (client == null || flow == null || !flow.shouldPoll) {
      _stopPolling();
      return;
    }
    try {
      final res = await client.pollAuth(flow.flowId);
      if (!mounted) return;
      if (res.status == 'done') {
        _stopPolling();
        setState(() => _activeFlow = null);
        _say(_l10n.allinAuthDone, tone: AppStatusTone.ok);
        await _load();
      } else if (res.status == 'failed' || res.status == 'expired') {
        _stopPolling();
        setState(() {
          _activeFlow = flow.copyWith(
            status: res.status,
            error: res.error.isEmpty ? res.status : res.error,
          );
        });
      } else if (res.intervalMs != null && res.intervalMs != flow.intervalMs) {
        _stopPolling();
        final updated = flow.copyWith(
          status: res.status,
          intervalMs: res.intervalMs,
        );
        setState(() => _activeFlow = updated);
        _pollTimer = Timer.periodic(
          Duration(milliseconds: updated.intervalMs.clamp(1500, 20000)),
          (_) => unawaited(_pollActiveFlow()),
        );
      } else if (res.status != flow.status) {
        setState(() => _activeFlow = flow.copyWith(status: res.status));
      }
    } on AllinGatewayException catch (e) {
      if (e.statusCode == 404) {
        _stopPolling();
        if (mounted) {
          setState(() => _activeFlow = null);
          await _load();
        }
      }
    } on Object {
      // Transient polling glitch; keep trying until TTL expires.
    }
  }

  Future<void> _submitFlowCode() => _runBusy(() async {
    final client = _client;
    final flow = _activeFlow;
    final code = _authCode.text.trim();
    if (client == null || flow == null || code.isEmpty) return;
    final res = await client.submitAuthCode(flowId: flow.flowId, code: code);
    if (!mounted) return;
    if (res.status == 'done') {
      _stopPolling();
      _authCode.clear();
      setState(() => _activeFlow = null);
      _say(_l10n.allinAuthDone, tone: AppStatusTone.ok);
      await _load();
    } else {
      setState(() {
        _activeFlow = flow.copyWith(
          status: 'failed',
          error: res.error.isEmpty ? res.status : res.error,
        );
      });
    }
  });

  Future<void> _cancelFlow() async {
    final flow = _activeFlow;
    _stopPolling();
    _authCode.clear();
    setState(() => _activeFlow = null);
    if (flow != null && _client != null) {
      try {
        await _client!.cancelAuth(flow.flowId);
      } on Object {
        // Best-effort cancellation.
      }
    }
  }

  Future<void> _openProviderDetail(AllinProvider provider) async {
    final client = _client;
    if (client == null) return;
    final started = await showKitSheet<AllinAuthFlow>(
      context,
      title: provider.name,
      icon: AppIconography.layers,
      height: KitSheetHeight.full,
      sheetKey: ValueKey('allin-provider-sheet-${provider.id}'),
      body: (_) => _AllinProviderDetailSheet(
        client: client,
        provider: provider,
        onMutated: () => unawaited(_load()),
      ),
    );
    if (!mounted) return;
    await _load();
    if (started != null && mounted) _beginFlow(started);
  }

  Future<void> _openAddProvider() async {
    final client = _client;
    if (client == null) return;
    final created = await showKitSheet<bool>(
      context,
      title: _l10n.allinAddProviderTitle,
      icon: AppIconography.add,
      height: KitSheetHeight.content,
      sheetKey: const ValueKey('allin-add-provider-sheet'),
      body: (_) => _AllinAddProviderSheet(client: client),
    );
    if (created == true && mounted) {
      _say(_l10n.allinProviderSaved, tone: AppStatusTone.ok);
      await _load();
    }
  }

  Future<void> _saveGroup() => _runBusy(() async {
    final client = _client;
    final state = _state;
    if (client == null || state == null) return;
    final id = _groupId.text.trim().toLowerCase();
    if (id.isEmpty) return;
    final display = _groupDisplay.text.trim().isEmpty
        ? id
        : _groupDisplay.text.trim();
    final targets = _groupTargets.text
        .split(RegExp(r'[\s,]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final updated = [
      for (final g in state.groups)
        if (g.id != id) g,
      AllinGroup(id: id, display: display, targets: targets),
    ];
    await client.saveGroups(updated);
    _groupId.clear();
    _groupDisplay.clear();
    _groupTargets.clear();
    _say(_l10n.allinGroupSaved, tone: AppStatusTone.ok);
    await _load();
  });

  Future<void> _deleteGroup(String groupId) => _runBusy(() async {
    await _client?.deleteGroup(groupId);
    await _load();
  });

  Future<void> _importProxies() => _runBusy(() async {
    final client = _client;
    final raw = _proxyInput.text.trim();
    if (client == null || raw.isEmpty) return;
    final normalized = raw.replaceAll(RegExp(r'[\s,]+'), '\n');
    final res = await client.importProxies(normalized);
    _proxyInput.clear();
    _say(
      _l10n.allinProxyImported(res.added, res.skipped),
      tone: AppStatusTone.ok,
    );
    await _load();
  });

  Future<void> _assignProxies() => _runBusy(() async {
    final client = _client;
    if (client == null) return;
    final count = await client.assignProxies();
    _say(_l10n.allinProxyAssigned(count), tone: AppStatusTone.ok);
    await _load();
  });

  Future<void> _testProxy(String id) => _runBusy(() async {
    final client = _client;
    if (client == null) return;
    final res = await client.testProxy(id);
    if (mounted) setState(() => _proxyTests[id] = res);
  });

  Future<void> _deleteProxy(String id) => _runBusy(() async {
    await _client?.deleteProxy(id);
    _proxyTests.remove(id);
    await _load();
  });

  @override
  Widget build(BuildContext context) {
    final l10n = _l10n;
    final tokens = KitTokens.of(context);
    final gap = SizedBox(height: tokens.space3);
    final state = _state;
    final running = state != null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KitText(
          l10n.allinGatewayIntro,
          role: KitTextRole.secondary,
          tone: KitTextTone.secondary,
        ),
        gap,
        if (widget.clientOverride == null) ...[
          KitSegmented<AllinGatewayMode>(
            segments: [
              KitSegment(
                value: AllinGatewayMode.inApp,
                label: l10n.allinModeInApp,
              ),
              KitSegment(
                value: AllinGatewayMode.external,
                label: l10n.allinModeExternal,
              ),
            ],
            selected: _mode,
            semanticsLabel: l10n.allinModeLabel,
            onChanged: _busy
                ? null
                : (value) {
                    setState(() {
                      _mode = value;
                      _notice = null;
                      _state = null;
                    });
                    unawaited(_load());
                  },
          ),
          gap,
        ],
        KitReveal(
          child: _notice == null
              ? null
              : Padding(
                  padding: EdgeInsetsDirectional.only(bottom: tokens.space3),
                  child: KitNotice(
                    key: const ValueKey('allin-notice'),
                    tone: _noticeTone,
                    icon: _noticeTone == AppStatusTone.failure
                        ? AppIconography.warning
                        : _noticeTone == AppStatusTone.ok
                        ? AppIconography.checkCircle
                        : AppIconography.info,
                    message: _notice!,
                    onDismiss: () => setState(() => _notice = null),
                    dismissLabel: l10n.workspaceDismissNotice,
                  ),
                ),
        ),
        _buildHostControls(context, l10n, tokens, state, running),
        gap,
        KitReveal(
          child: _activeFlow == null
              ? null
              : Padding(
                  padding: EdgeInsetsDirectional.only(bottom: tokens.space3),
                  child: _buildAuthFlowCard(
                    context,
                    l10n,
                    tokens,
                    _activeFlow!,
                  ),
                ),
        ),
        if (_loading && state == null)
          const KitSkeletonRows(key: ValueKey('allin-loading'), count: 3)
        else if (state != null) ...[
          _buildSyncControls(context, l10n, tokens, state),
          gap,
          const KitDivider.glint(),
          gap,
          KitSegmented<_AllinTab>(
            segments: [
              KitSegment(
                value: _AllinTab.providers,
                label: l10n.allinTabProviders,
              ),
              KitSegment(value: _AllinTab.groups, label: l10n.allinTabGroups),
              KitSegment(value: _AllinTab.proxies, label: l10n.allinTabProxies),
            ],
            selected: _tab,
            semanticsLabel: l10n.allinTabLabel,
            onChanged: (value) => setState(() => _tab = value),
          ),
          gap,
          KitSwap(
            pace: KitPace.quick,
            alignment: AlignmentDirectional.topStart,
            child: KeyedSubtree(
              key: ValueKey(_tab),
              child: switch (_tab) {
                _AllinTab.providers => _buildProvidersTab(
                  context,
                  l10n,
                  tokens,
                  state,
                ),
                _AllinTab.groups => _buildGroupsTab(
                  context,
                  l10n,
                  tokens,
                  state,
                ),
                _AllinTab.proxies => _buildProxiesTab(
                  context,
                  l10n,
                  tokens,
                  state,
                ),
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildHostControls(
    BuildContext context,
    AppLocalizations l10n,
    KitTokens tokens,
    AllinGatewayState? state,
    bool running,
  ) {
    final gap = SizedBox(height: tokens.space2);
    if (_mode == AllinGatewayMode.inApp && widget.clientOverride == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!_inAppAvailable) ...[
            KitNotice(
              key: const ValueKey('allin-inapp-unavailable'),
              icon: AppIconography.info,
              message: l10n.allinInAppUnavailable,
              liveRegion: false,
            ),
            gap,
          ],
          KitRowGroup(
            margin: EdgeInsets.zero,
            children: [
              KitSwitchRow(
                title: l10n.allinEnableTitle,
                supporting: l10n.allinEnableHint,
                value: running,
                switchKey: const ValueKey('allin-enable-switch'),
                onChanged: _busy || !_inAppAvailable
                    ? null
                    : (val) => unawaited(_toggleInApp(val)),
              ),
              _statusRow(context, l10n, state, running),
            ],
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.clientOverride == null) ...[
          KitField(
            fieldKey: const ValueKey('allin-ext-url'),
            label: l10n.allinExternalUrlField,
            controller: _extUrl,
            kind: KitFieldKind.url,
            hint: InAppAllinGateway.localOrigin,
            enabled: !_busy,
          ),
          gap,
          KitField.secret(
            fieldKey: const ValueKey('allin-ext-token'),
            label: l10n.allinExternalTokenField,
            controller: _extToken,
            helper: l10n.allinExternalTokenHint,
            enabled: !_busy,
          ),
          gap,
          KitButton.secondary(
            key: const ValueKey('allin-ext-connect'),
            label: l10n.allinConnectAction,
            icon: AppIconography.link,
            working: _busy,
            onPressed: _busy ? null : () => unawaited(_connectExternal()),
          ),
          gap,
        ],
        KitRowGroup(
          margin: EdgeInsets.zero,
          children: [_statusRow(context, l10n, state, running)],
        ),
      ],
    );
  }

  Widget _statusRow(
    BuildContext context,
    AppLocalizations l10n,
    AllinGatewayState? state,
    bool running,
  ) => KitRow(
    key: const ValueKey('allin-status-row'),
    leading: KitRow.icon(
      context,
      running ? AppIconography.cloudCheck : AppIconography.cloudOff,
    ),
    title: state != null
        ? l10n.allinStatusRunning(state.port, state.version)
        : l10n.allinStatusStopped,
    supporting: state == null
        ? null
        : TextSpan(
            text:
                '${state.activeProviders}/${state.providers.length} ${l10n.allinMetricProviders} · '
                '${state.totalCredentials} ${l10n.allinMetricAccounts} · '
                '${state.modelCount} ${l10n.allinMetricModels}',
          ),
    trailing: KitChip.action(
      key: const ValueKey('allin-refresh'),
      label: l10n.allinRefreshAction,
      icon: AppIconography.retry,
      onPressed: () => unawaited(_load()),
    ),
  );

  Widget _buildSyncControls(
    BuildContext context,
    AppLocalizations l10n,
    KitTokens tokens,
    AllinGatewayState state,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      KitChipWrap(
        children: [
          KitChip.count(
            label: l10n.allinMetricProviders,
            count: state.providers.length,
            tone: state.activeProviders > 0
                ? KitChipTone.active
                : KitChipTone.neutral,
          ),
          KitChip.count(
            label: l10n.allinMetricAccounts,
            count: state.totalCredentials,
            tone: state.totalCredentials > 0
                ? KitChipTone.active
                : KitChipTone.neutral,
          ),
          KitChip.count(label: l10n.allinMetricModels, count: state.modelCount),
        ],
      ),
      if (widget.controller.capabilities.customProviders) ...[
        SizedBox(height: tokens.space2),
        KitRowGroup(
          margin: EdgeInsets.zero,
          children: [
            KitSwitchRow(
              title: l10n.allinSyncConfiguredOnly,
              supporting: l10n.allinSyncConfiguredOnlyHint,
              value: _syncConfiguredOnly,
              switchKey: const ValueKey('allin-sync-active-only'),
              onChanged: _syncing
                  ? null
                  : (v) => setState(() => _syncConfiguredOnly = v),
            ),
            KitSwitchRow(
              title: l10n.allinSyncThinking,
              value: _syncThinking,
              switchKey: const ValueKey('allin-sync-thinking'),
              onChanged: _syncing
                  ? null
                  : (v) => setState(() => _syncThinking = v),
            ),
          ],
        ),
        SizedBox(height: tokens.space2),
        KitButton.primary(
          key: const ValueKey('allin-sync-opencode'),
          label: l10n.allinSyncButton,
          icon: AppIconography.sparkle,
          working: _syncing,
          onPressed: _syncing ? null : () => unawaited(_syncToOpenCode()),
        ),
      ],
    ],
  );

  Widget _buildAuthFlowCard(
    BuildContext context,
    AppLocalizations l10n,
    KitTokens tokens,
    AllinAuthFlow flow,
  ) {
    final gap = SizedBox(height: tokens.space2);
    return KitSurface(
      key: const ValueKey('allin-auth-flow-card'),
      outlined: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          KitText(
            l10n.allinAuthCardTitle(flow.providerName),
            role: KitTextRole.title,
          ),
          if (flow.instructions.isNotEmpty) ...[
            gap,
            KitText(
              flow.instructions,
              role: KitTextRole.secondary,
              tone: KitTextTone.secondary,
            ),
          ],
          if (flow.userCode.isNotEmpty) ...[
            gap,
            KitOneTimeCode(
              code: flow.userCode,
              label: l10n.allinAuthCodeLabel,
              copyKey: const ValueKey('allin-auth-usercode-copy'),
            ),
          ],
          if (flow.authorizeUrl.isNotEmpty) ...[
            gap,
            KitButton.secondary(
              key: const ValueKey('allin-auth-open-browser'),
              label: l10n.allinAuthOpenBrowser,
              icon: AppIconography.globe,
              onPressed: () =>
                  unawaited(openExternalLink(context, flow.authorizeUrl)),
            ),
          ],
          if (flow.shouldPoll) ...[
            gap,
            KitText(
              l10n.allinAuthPolling,
              role: KitTextRole.caption,
              tone: KitTextTone.secondary,
            ),
          ],
          if (flow.error.isNotEmpty) ...[
            gap,
            KitNotice(
              key: const ValueKey('allin-auth-error'),
              tone: AppStatusTone.failure,
              icon: AppIconography.warning,
              message: flow.error,
            ),
          ],
          if (flow.acceptsCode) ...[
            gap,
            KitField(
              fieldKey: const ValueKey('allin-auth-code-input'),
              label: l10n.allinAuthPasteField,
              controller: _authCode,
              kind: KitFieldKind.mono,
              enabled: !_busy,
            ),
            gap,
            KitButton.primary(
              key: const ValueKey('allin-auth-code-submit'),
              label: l10n.allinAuthSubmitCode,
              working: _busy,
              onPressed: _busy ? null : () => unawaited(_submitFlowCode()),
            ),
          ],
          gap,
          KitButton.tertiary(
            key: const ValueKey('allin-auth-cancel'),
            label: l10n.allinAuthCancel,
            onPressed: () => unawaited(_cancelFlow()),
          ),
        ],
      ),
    );
  }

  Widget _buildProvidersTab(
    BuildContext context,
    AppLocalizations l10n,
    KitTokens tokens,
    AllinGatewayState state,
  ) {
    final q = _query.trim().toLowerCase();
    final filtered = state.providers.where((p) {
      if (q.isEmpty) return true;
      return p.id.toLowerCase().contains(q) ||
          p.name.toLowerCase().contains(q) ||
          p.lane.toLowerCase().contains(q) ||
          p.models.any((m) => m.toLowerCase().contains(q));
    }).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KitSearchField(
          label: l10n.allinSearchProviders,
          controller: _search,
          fieldKey: const ValueKey('allin-provider-search'),
          clearKey: const ValueKey('allin-provider-search-clear'),
          resultCount: q.isEmpty ? null : filtered.length,
          onChanged: (value) => setState(() => _query = value),
        ),
        SizedBox(height: tokens.space2),
        KitRowGroup(
          margin: EdgeInsets.zero,
          children: [
            for (final provider in filtered)
              KitRow(
                key: ValueKey('allin-provider-${provider.id}'),
                leading: KitRow.icon(
                  context,
                  provider.activeCredentialCount > 0 && provider.enabled
                      ? AppIconography.checkCircle
                      : AppIconography.layers,
                ),
                title: provider.name,
                supporting: TextSpan(
                  text: provider.enabled
                      ? l10n.allinProviderSummary(
                          provider.lane,
                          provider.credentialCount,
                          provider.models.length,
                        )
                      : '${l10n.allinProviderDisabled} · ${provider.lane}',
                ),
                trailing: const KitChevron(),
                onTap: () => unawaited(_openProviderDetail(provider)),
              ),
            KitRow(
              key: const ValueKey('allin-add-provider'),
              leading: KitRow.icon(context, AppIconography.add),
              title: l10n.allinAddProviderTitle,
              supporting: TextSpan(text: l10n.allinAddProviderHint),
              trailing: const KitChevron(),
              onTap: () => unawaited(_openAddProvider()),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildGroupsTab(
    BuildContext context,
    AppLocalizations l10n,
    KitTokens tokens,
    AllinGatewayState state,
  ) {
    final gap = SizedBox(height: tokens.space2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KitText(
          l10n.allinGroupsIntro,
          role: KitTextRole.secondary,
          tone: KitTextTone.secondary,
        ),
        gap,
        if (state.groups.isNotEmpty) ...[
          KitRowGroup(
            margin: EdgeInsets.zero,
            children: [
              for (final group in state.groups)
                KitRow(
                  key: ValueKey('allin-group-${group.id}'),
                  leading: KitRow.icon(context, AppIconography.network),
                  title: '${group.display} (${group.id})',
                  supporting: TextSpan(text: group.targets.join(' → ')),
                  supportingMaxLines: 2,
                  onTap: () {
                    _groupId.text = group.id;
                    _groupDisplay.text = group.display;
                    _groupTargets.text = group.targets.join(', ');
                  },
                  menuLabel: group.id,
                  menu: [
                    KitMenuItem(
                      label: l10n.allinRemoveAction,
                      icon: AppIconography.delete,
                      destructive: true,
                      onSelected: () => unawaited(_deleteGroup(group.id)),
                    ),
                  ],
                ),
            ],
          ),
          SizedBox(height: tokens.space3),
        ],
        KitField(
          fieldKey: const ValueKey('allin-group-id'),
          label: l10n.allinGroupIdField,
          controller: _groupId,
          kind: KitFieldKind.mono,
          hint: 'auto',
          enabled: !_busy,
        ),
        gap,
        KitField(
          fieldKey: const ValueKey('allin-group-display'),
          label: l10n.allinGroupDisplayField,
          controller: _groupDisplay,
          hint: 'Auto Smart Route',
          enabled: !_busy,
        ),
        gap,
        KitField(
          fieldKey: const ValueKey('allin-group-targets'),
          label: l10n.allinGroupTargetsField,
          controller: _groupTargets,
          kind: KitFieldKind.mono,
          hint: 'openai, anthropic, deepseek',
          enabled: !_busy,
        ),
        gap,
        KitButton.secondary(
          key: const ValueKey('allin-group-save'),
          label: l10n.allinGroupSaveAction,
          working: _busy,
          onPressed: _busy ? null : () => unawaited(_saveGroup()),
        ),
      ],
    );
  }

  Widget _buildProxiesTab(
    BuildContext context,
    AppLocalizations l10n,
    KitTokens tokens,
    AllinGatewayState state,
  ) {
    final gap = SizedBox(height: tokens.space2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KitText(
          l10n.allinProxiesIntro,
          role: KitTextRole.secondary,
          tone: KitTextTone.secondary,
        ),
        gap,
        KitField(
          fieldKey: const ValueKey('allin-proxy-input'),
          label: l10n.allinProxyInputField,
          controller: _proxyInput,
          kind: KitFieldKind.mono,
          hint: 'socks5://127.0.0.1:1080',
          enabled: !_busy,
        ),
        gap,
        Row(
          children: [
            Expanded(
              child: KitButton.secondary(
                key: const ValueKey('allin-proxy-import'),
                label: l10n.allinProxyImportAction,
                working: _busy,
                onPressed: _busy ? null : () => unawaited(_importProxies()),
              ),
            ),
            SizedBox(width: tokens.space2),
            Expanded(
              child: KitButton.tertiary(
                key: const ValueKey('allin-proxy-assign'),
                label: l10n.allinProxyAssignAction,
                onPressed: _busy || state.proxies.isEmpty
                    ? null
                    : () => unawaited(_assignProxies()),
              ),
            ),
          ],
        ),
        SizedBox(height: tokens.space3),
        if (state.proxies.isEmpty)
          KitText(
            l10n.allinProxiesEmpty,
            role: KitTextRole.secondary,
            tone: KitTextTone.secondary,
          )
        else
          KitRowGroup(
            margin: EdgeInsets.zero,
            children: [
              for (final px in state.proxies)
                KitRow(
                  key: ValueKey('allin-proxy-${px.id}'),
                  leading: KitRow.icon(context, AppIconography.shield),
                  title: px.url,
                  supporting: _proxyTests[px.id] == null
                      ? null
                      : TextSpan(
                          text: _proxyTests[px.id]!.ok
                              ? 'OK · ${_proxyTests[px.id]!.latencyMs} ms'
                              : _proxyTests[px.id]!.error,
                        ),
                  trailing: KitChip.action(
                    label: l10n.allinProxyTestAction,
                    icon: AppIconography.networkCheck,
                    onPressed: () => unawaited(_testProxy(px.id)),
                  ),
                  menuLabel: px.url,
                  menu: [
                    KitMenuItem(
                      label: l10n.allinRemoveAction,
                      icon: AppIconography.delete,
                      destructive: true,
                      onSelected: () => unawaited(_deleteProxy(px.id)),
                    ),
                  ],
                ),
            ],
          ),
      ],
    );
  }
}
