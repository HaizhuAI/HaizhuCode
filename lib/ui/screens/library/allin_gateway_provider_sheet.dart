part of '../library_screen.dart';

/// Provider detail sub-sheet inside Allin Gateway: base URL / models, API key
/// & batch key import, standards-based OAuth 2.0 (PKCE loopback or RFC 8628
/// device code), and pooled account health / token refresh controls.
class _AllinProviderDetailSheet extends StatefulWidget {
  const _AllinProviderDetailSheet({
    required this.client,
    required this.provider,
    required this.onMutated,
  });

  final AllinGatewayClient client;
  final AllinProvider provider;
  final VoidCallback onMutated;

  @override
  State<_AllinProviderDetailSheet> createState() =>
      _AllinProviderDetailSheetState();
}

class _AllinProviderDetailSheetState extends State<_AllinProviderDetailSheet> {
  late AllinProvider _provider = widget.provider;
  late bool _enabled = widget.provider.enabled;
  late String _oauthFlow =
      widget.provider.oauthConfig?.flow == 'oauth-device' ||
          widget.provider.authFlow == 'oauth-device'
      ? 'oauth-device'
      : 'oauth-pkce';

  late final TextEditingController _baseUrl = TextEditingController(
    text: widget.provider.baseUrl,
  );
  late final TextEditingController _models = TextEditingController(
    text: widget.provider.models.join(', '),
  );
  final TextEditingController _accountLabel = TextEditingController();
  final TextEditingController _token = TextEditingController();
  final TextEditingController _bulkKeys = TextEditingController();

  late final TextEditingController _clientId = TextEditingController(
    text: widget.provider.oauthConfig?.clientId ?? '',
  );
  final TextEditingController _clientSecret = TextEditingController();
  late final TextEditingController _authUrl = TextEditingController(
    text: widget.provider.oauthConfig?.authorizationUrl ?? '',
  );
  late final TextEditingController _deviceUrl = TextEditingController(
    text: widget.provider.oauthConfig?.deviceAuthorizationUrl ?? '',
  );
  late final TextEditingController _tokenUrl = TextEditingController(
    text: widget.provider.oauthConfig?.tokenUrl ?? '',
  );
  late final TextEditingController _userinfoUrl = TextEditingController(
    text: widget.provider.oauthConfig?.userinfoUrl ?? '',
  );
  late final TextEditingController _scope = TextEditingController(
    text: widget.provider.oauthConfig?.scope ?? '',
  );

  bool _busy = false;
  String? _notice;
  AppStatusTone _noticeTone = AppStatusTone.neutral;

  AppLocalizations get _l10n =>
      lookupAppLocalizations(Localizations.localeOf(context));

  @override
  void dispose() {
    _baseUrl.dispose();
    _models.dispose();
    _accountLabel.dispose();
    _token.dispose();
    _bulkKeys.dispose();
    _clientId.dispose();
    _clientSecret.dispose();
    _authUrl.dispose();
    _deviceUrl.dispose();
    _tokenUrl.dispose();
    _userinfoUrl.dispose();
    _scope.dispose();
    super.dispose();
  }

  AllinOAuthConfig _draftOAuth() => AllinOAuthConfig(
    flow: _oauthFlow,
    clientId: _clientId.text.trim(),
    clientSecret: _clientSecret.text.trim().isEmpty
        ? null
        : _clientSecret.text.trim(),
    hasClientSecret: _provider.oauthConfig?.hasClientSecret ?? false,
    authorizationUrl: _authUrl.text.trim(),
    deviceAuthorizationUrl: _deviceUrl.text.trim(),
    tokenUrl: _tokenUrl.text.trim(),
    userinfoUrl: _userinfoUrl.text.trim(),
    scope: _scope.text.trim(),
  );

  Future<void> _reloadProvider() async {
    final state = await widget.client.fetchState();
    final updated = state.providers
        .where((p) => p.id == _provider.id)
        .firstOrNull;
    if (mounted && updated != null) {
      setState(() {
        _provider = updated;
        _enabled = updated.enabled;
      });
    }
    widget.onMutated();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await action();
    } on AllinGatewayException catch (e) {
      if (mounted) {
        setState(() {
          _notice = e.message;
          _noticeTone = AppStatusTone.failure;
        });
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _notice = _l10n.allinFailureGeneric(e.runtimeType.toString());
          _noticeTone = AppStatusTone.failure;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveSettings() => _run(() async {
    final modelList = _models.text
        .split(RegExp(r'[\s,]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final updated = await widget.client.updateProvider(
      _provider.id,
      enabled: _enabled,
      baseUrl: _baseUrl.text.trim(),
      models: modelList.isEmpty ? null : modelList,
    );
    if (!mounted) return;
    setState(() {
      _provider = updated;
      _notice = _l10n.allinProviderSaved;
      _noticeTone = AppStatusTone.ok;
    });
    widget.onMutated();
  });

  Future<void> _addAccount() => _run(() async {
    final secret = _token.text.trim();
    if (secret.isEmpty) return;
    await widget.client.addAccount(
      providerId: _provider.id,
      access: secret,
      label: _accountLabel.text.trim(),
    );
    _token.clear();
    _accountLabel.clear();
    await _reloadProvider();
    if (mounted) {
      setState(() {
        _notice = _l10n.allinProviderSaved;
        _noticeTone = AppStatusTone.ok;
      });
    }
  });

  Future<void> _importKeys() => _run(() async {
    final raw = _bulkKeys.text.trim();
    if (raw.isEmpty) return;
    final normalized = raw.replaceAll(RegExp(r'[\s,]+'), '\n');
    final res = await widget.client.importKeys(
      providerId: _provider.id,
      text: normalized,
    );
    _bulkKeys.clear();
    await _reloadProvider();
    if (mounted) {
      setState(() {
        _notice = _l10n.allinKeysImported(res.added, res.total);
        _noticeTone = AppStatusTone.ok;
      });
    }
  });

  Future<void> _saveOAuth() => _run(() async {
    final updated = await widget.client.updateProvider(
      _provider.id,
      oauthConfig: _draftOAuth(),
    );
    _clientSecret.clear();
    if (!mounted) return;
    setState(() {
      _provider = updated;
      _notice = _l10n.allinProviderSaved;
      _noticeTone = AppStatusTone.ok;
    });
    widget.onMutated();
  });

  Future<void> _startOAuth() => _run(() async {
    final draft = _draftOAuth();
    await widget.client.updateProvider(_provider.id, oauthConfig: draft);
    _clientSecret.clear();
    final flow = await widget.client.startAuth(
      providerId: _provider.id,
      providerName: _provider.name,
      flow: _oauthFlow,
      oauthConfig: draft,
    );
    if (mounted) Navigator.of(context).pop(flow);
  });

  Future<void> _deleteProvider() async {
    final l10n = _l10n;
    final ok = await showKitConfirm(
      context,
      icon: AppIconography.delete,
      title: l10n.allinProviderDeleteTitle,
      body: _provider.name,
      confirmLabel: l10n.allinProviderDeleteConfirm,
      kind: KitConfirmKind.destructive,
      action: () => widget.client.deleteProvider(_provider.id),
    );
    if (ok && mounted) {
      widget.onMutated();
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = _l10n;
    final tokens = KitTokens.of(context);
    final gap = SizedBox(height: tokens.space2);
    final sectionGap = SizedBox(height: tokens.space4);
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_notice != null) ...[
          KitNotice(
            tone: _noticeTone,
            icon: _noticeTone == AppStatusTone.failure
                ? AppIconography.warning
                : AppIconography.checkCircle,
            message: _notice!,
          ),
          gap,
        ],
        KitRowGroup(
          margin: EdgeInsets.zero,
          children: [
            KitSwitchRow(
              title: l10n.allinProviderEnabledTitle,
              value: _enabled,
              switchKey: const ValueKey('allin-prov-enabled'),
              onChanged: _busy
                  ? null
                  : (v) {
                      setState(() => _enabled = v);
                      unawaited(_saveSettings());
                    },
            ),
          ],
        ),
        gap,
        KitField(
          fieldKey: const ValueKey('allin-prov-baseurl'),
          label: l10n.customProviderBaseUrlField,
          controller: _baseUrl,
          kind: KitFieldKind.url,
          enabled: !_busy,
        ),
        gap,
        KitField(
          fieldKey: const ValueKey('allin-prov-models'),
          label: l10n.allinProviderModelsField,
          controller: _models,
          kind: KitFieldKind.mono,
          enabled: !_busy,
        ),
        gap,
        KitButton.secondary(
          key: const ValueKey('allin-prov-save'),
          label: l10n.allinSaveSettingsAction,
          working: _busy,
          onPressed: _busy ? null : () => unawaited(_saveSettings()),
        ),
        sectionGap,
        KitText(l10n.allinAddTokenSection, role: KitTextRole.title),
        gap,
        KitField(
          fieldKey: const ValueKey('allin-acc-label'),
          label: l10n.allinAccountLabelField,
          controller: _accountLabel,
          enabled: !_busy,
        ),
        gap,
        KitField.secret(
          fieldKey: const ValueKey('allin-acc-token'),
          label: l10n.allinTokenField,
          controller: _token,
          enabled: !_busy,
        ),
        gap,
        KitButton.primary(
          key: const ValueKey('allin-acc-add'),
          label: l10n.allinAddAccountAction,
          icon: AppIconography.add,
          working: _busy,
          onPressed: _busy ? null : () => unawaited(_addAccount()),
        ),
        gap,
        KitField.secret(
          fieldKey: const ValueKey('allin-bulk-keys'),
          label: l10n.allinBulkKeysField,
          controller: _bulkKeys,
          enabled: !_busy,
        ),
        gap,
        KitButton.secondary(
          key: const ValueKey('allin-bulk-import'),
          label: l10n.allinImportKeysAction,
          working: _busy,
          onPressed: _busy ? null : () => unawaited(_importKeys()),
        ),
        sectionGap,
        KitText(l10n.allinOAuthSection, role: KitTextRole.title),
        gap,
        KitNotice(
          icon: AppIconography.shield,
          message: l10n.allinOAuthNotice,
          liveRegion: false,
        ),
        gap,
        KitSegmented<String>(
          segments: [
            KitSegment(value: 'oauth-pkce', label: l10n.allinOAuthPkce),
            KitSegment(value: 'oauth-device', label: l10n.allinOAuthDevice),
          ],
          selected: _oauthFlow,
          semanticsLabel: l10n.allinOAuthFlowLabel,
          onChanged: _busy ? null : (v) => setState(() => _oauthFlow = v),
        ),
        gap,
        KitField(
          fieldKey: const ValueKey('allin-oauth-client-id'),
          label: l10n.allinOAuthClientId,
          controller: _clientId,
          kind: KitFieldKind.mono,
          enabled: !_busy,
        ),
        gap,
        KitField.secret(
          fieldKey: const ValueKey('allin-oauth-client-secret'),
          label: l10n.allinOAuthClientSecret,
          controller: _clientSecret,
          helper: (_provider.oauthConfig?.hasClientSecret ?? false)
              ? l10n.allinOAuthSecretSaved
              : null,
          enabled: !_busy,
        ),
        gap,
        if (_oauthFlow == 'oauth-pkce')
          KitField(
            fieldKey: const ValueKey('allin-oauth-auth-url'),
            label: l10n.allinOAuthAuthUrl,
            controller: _authUrl,
            kind: KitFieldKind.url,
            hint: 'https://auth.example.com/oauth/authorize',
            enabled: !_busy,
          )
        else
          KitField(
            fieldKey: const ValueKey('allin-oauth-device-url'),
            label: l10n.allinOAuthDeviceUrl,
            controller: _deviceUrl,
            kind: KitFieldKind.url,
            hint: 'https://auth.example.com/oauth/device/code',
            enabled: !_busy,
          ),
        gap,
        KitField(
          fieldKey: const ValueKey('allin-oauth-token-url'),
          label: l10n.allinOAuthTokenUrl,
          controller: _tokenUrl,
          kind: KitFieldKind.url,
          hint: 'https://auth.example.com/oauth/token',
          enabled: !_busy,
        ),
        gap,
        KitField(
          fieldKey: const ValueKey('allin-oauth-userinfo-url'),
          label: l10n.allinOAuthUserinfoUrl,
          controller: _userinfoUrl,
          kind: KitFieldKind.url,
          enabled: !_busy,
        ),
        gap,
        KitField(
          fieldKey: const ValueKey('allin-oauth-scope'),
          label: l10n.allinOAuthScope,
          controller: _scope,
          kind: KitFieldKind.mono,
          hint: 'openid email profile',
          enabled: !_busy,
        ),
        gap,
        Row(
          children: [
            Expanded(
              child: KitButton.secondary(
                key: const ValueKey('allin-oauth-save'),
                label: l10n.allinOAuthSave,
                onPressed: _busy ? null : () => unawaited(_saveOAuth()),
              ),
            ),
            SizedBox(width: tokens.space2),
            Expanded(
              child: KitButton.primary(
                key: const ValueKey('allin-oauth-start'),
                label: l10n.allinOAuthStart,
                icon: AppIconography.login,
                working: _busy,
                onPressed: _busy ? null : () => unawaited(_startOAuth()),
              ),
            ),
          ],
        ),
        sectionGap,
        KitText(l10n.allinAccountsSection, role: KitTextRole.title),
        gap,
        if (_provider.accounts.isEmpty && _provider.keys.isEmpty)
          KitText(
            l10n.allinNoCredentials,
            role: KitTextRole.secondary,
            tone: KitTextTone.secondary,
          )
        else
          KitRowGroup(
            margin: EdgeInsets.zero,
            children: [
              for (final acc in _provider.accounts)
                KitRow(
                  key: ValueKey('allin-account-${acc.id}'),
                  leading: KitRow.icon(
                    context,
                    acc.enabled
                        ? AppIconography.checkCircle
                        : AppIconography.locked,
                  ),
                  title: acc.label,
                  supporting: TextSpan(
                    text: [
                      acc.type,
                      if (acc.accessPreview.isNotEmpty) acc.accessPreview,
                      if (acc.proxy != null) acc.proxy!,
                    ].join(' · '),
                  ),
                  supportingMaxLines: 2,
                  trailing: acc.health.isCoolingDown(nowMs)
                      ? KitChip(label: l10n.allinCooldownChip)
                      : null,
                  menuLabel: acc.label,
                  menu: [
                    if (acc.hasRefresh)
                      KitMenuItem(
                        label: l10n.allinRefreshToken,
                        icon: AppIconography.retry,
                        onSelected: () => unawaited(
                          _run(() async {
                            await widget.client.refreshAccount(acc.id);
                            await _reloadProvider();
                          }),
                        ),
                      ),
                    if (acc.health.isCoolingDown(nowMs))
                      KitMenuItem(
                        label: l10n.allinResetCooldown,
                        icon: AppIconography.play,
                        onSelected: () => unawaited(
                          _run(() async {
                            await widget.client.resetAccountCooldown(acc.id);
                            await _reloadProvider();
                          }),
                        ),
                      ),
                    KitMenuItem(
                      label: l10n.allinRemoveAction,
                      icon: AppIconography.delete,
                      destructive: true,
                      onSelected: () => unawaited(
                        _run(() async {
                          await widget.client.deleteAccount(acc.id);
                          await _reloadProvider();
                        }),
                      ),
                    ),
                  ],
                ),
              for (var i = 0; i < _provider.keys.length; i++)
                KitRow(
                  key: ValueKey('allin-key-$i'),
                  leading: KitRow.icon(context, AppIconography.locked),
                  title: _provider.keys[i],
                  menuLabel: _provider.keys[i],
                  menu: [
                    KitMenuItem(
                      label: l10n.allinRemoveAction,
                      icon: AppIconography.delete,
                      destructive: true,
                      onSelected: () => unawaited(
                        _run(() async {
                          await widget.client.removeKey(
                            providerId: _provider.id,
                            index: i,
                          );
                          await _reloadProvider();
                        }),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        if (_provider.custom) ...[
          sectionGap,
          KitButton.secondary(
            key: const ValueKey('allin-prov-delete'),
            label: l10n.allinProviderDeleteAction,
            icon: AppIconography.delete,
            destructive: true,
            onPressed: _busy ? null : () => unawaited(_deleteProvider()),
          ),
        ],
      ],
    );
  }
}

/// Compact form for adding a custom OpenAI/Anthropic-compatible upstream into
/// the Allin aggregation gateway pool.
class _AllinAddProviderSheet extends StatefulWidget {
  const _AllinAddProviderSheet({required this.client});

  final AllinGatewayClient client;

  @override
  State<_AllinAddProviderSheet> createState() => _AllinAddProviderSheetState();
}

class _AllinAddProviderSheetState extends State<_AllinAddProviderSheet> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _id = TextEditingController();
  final TextEditingController _baseUrl = TextEditingController();
  final TextEditingController _models = TextEditingController();
  String _lane = 'openai';
  bool _saving = false;
  String? _error;

  AppLocalizations get _l10n =>
      lookupAppLocalizations(Localizations.localeOf(context));

  @override
  void dispose() {
    _name.dispose();
    _id.dispose();
    _baseUrl.dispose();
    _models.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final models = _models.text
          .split(RegExp(r'[\s,]+'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      await widget.client.createProvider(
        id: _id.text.trim(),
        name: _name.text.trim().isEmpty ? _id.text.trim() : _name.text.trim(),
        baseUrl: _baseUrl.text.trim(),
        lane: _lane,
        authScheme: _lane == 'anthropic' ? 'x-api-key' : 'bearer',
        models: models.isEmpty ? const ['default'] : models,
      );
      if (mounted) Navigator.of(context).pop(true);
    } on AllinGatewayException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on Object catch (e) {
      if (mounted) {
        setState(() => _error = _l10n.allinFailureGeneric(e.toString()));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = _l10n;
    final tokens = KitTokens.of(context);
    final gap = SizedBox(height: tokens.space2);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_error != null) ...[
          KitNotice(
            tone: AppStatusTone.failure,
            icon: AppIconography.warning,
            message: _error!,
          ),
          gap,
        ],
        KitField(
          label: l10n.customProviderNameField,
          controller: _name,
          hint: 'Local vLLM',
          enabled: !_saving,
        ),
        gap,
        KitField(
          label: l10n.customProviderIdField,
          controller: _id,
          kind: KitFieldKind.mono,
          hint: 'local-vllm',
          enabled: !_saving,
        ),
        gap,
        KitField(
          label: l10n.customProviderBaseUrlField,
          controller: _baseUrl,
          kind: KitFieldKind.url,
          hint: 'http://127.0.0.1:8000/v1',
          enabled: !_saving,
        ),
        gap,
        KitField(
          label: l10n.allinProviderModelsField,
          controller: _models,
          kind: KitFieldKind.mono,
          hint: 'qwen-32b, llama-70b',
          enabled: !_saving,
        ),
        gap,
        KitSegmented<String>(
          segments: [
            KitSegment(
              value: 'openai',
              label: l10n.customProviderProtocolOpenAI,
            ),
            KitSegment(
              value: 'anthropic',
              label: l10n.customProviderProtocolAnthropic,
            ),
          ],
          selected: _lane,
          semanticsLabel: l10n.customProviderProtocolLabel,
          onChanged: _saving ? null : (v) => setState(() => _lane = v),
        ),
        SizedBox(height: tokens.space3),
        KitButton.primary(
          label: l10n.customProviderSave,
          working: _saving,
          onPressed: _saving ? null : () => unawaited(_submit()),
        ),
      ],
    );
  }
}
