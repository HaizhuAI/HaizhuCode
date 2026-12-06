# HaizhuCode Allin Aggregation Gateway

Zero-dependency Node.js (20+) ESM local aggregation gateway adapted from the
Zkali Allin gateway contract (`/health`, `/v1/*`, `/admin/*`). It runs inside
HaizhuCode's In-app Ubuntu (`lib/builtin/allin_gateway_host.dart`) or
standalone via `node tool/allin/haizhu-allin-gw.mjs`.

## Inbound surface

- `GET /health` — liveness probe (unauthenticated, loopback only).
- `GET /v1/models` — catalog of `<provider>/<model>` entries plus routing group
  aliases (`?live=1` refreshes live provider model lists such as OpenRouter).
- `POST /v1/chat/completions` — OpenAI-compatible streaming and non-streaming
  chat completions, with transparent translation to Anthropic `/v1/messages`.
- `POST /v1/messages` — Anthropic-compatible inbound messages API translated to
  OpenAI-compatible or native Anthropic upstream providers.

## Admin surface (`Authorization: Bearer <authKey>`)

- `GET /admin/state` — redacted snapshot (keys, tokens, refresh tokens, client
  secrets and proxy credentials are masked).
- `POST /admin/enabled` — toggle gateway availability.
- `GET|POST /admin/providers`, `PATCH|DELETE /admin/providers/:id` — manage
  built-in providers or add/remove custom OpenAI/Anthropic-compatible endpoints.
- `POST /admin/accounts`, `PATCH|DELETE /admin/accounts/:id`,
  `POST /admin/accounts/:id/reset-cooldown` — multi-account pool with automatic
  round-robin failover and cooldown (`429 → 60s`, `401/403 → 120s`, `5xx → 30s`).
- `POST|DELETE /admin/keys` — bulk API key import/removal.
- `PUT /admin/groups`, `DELETE /admin/groups/:id` — ordered fallback route
  groups (`auto`, `smart-coding`, `reasoning`, or custom aliases).
- `GET|POST /admin/proxies`, `POST /admin/proxies/assign`,
  `POST /admin/proxies/:id/test`, `DELETE /admin/proxies/:id` — HTTP CONNECT
  and SOCKS5 proxy pool.
- `PATCH /admin/config` — request payload guard and privacy redaction rules.
- `POST /admin/auth/start|poll|code|cancel|refresh` — standards-based OAuth 2.0
  and token enrollment engine.

## Authorization & policy notes

Only documented, standards-based authorization flows are built in:

1. **OAuth 2.0 Authorization Code + PKCE (`oauth-pkce`, RFC 7636)** with an
   ephemeral `127.0.0.1` loopback callback listener, `state` CSRF validation,
   and manual code / callback-URL paste fallback.
2. **OAuth 2.0 Device Authorization Grant (`oauth-device`, RFC 8628)** with
   optional `S256` PKCE and `authorization_pending` / `slow_down` handling.
3. **Automatic `refresh_token` renewal** (proactive 60 s before expiry and on
   demand via `/admin/auth/refresh`, with single-flight locking per account).
4. **Manual API key / Bearer token** and bulk key pool import.

Client IDs and optional client secrets are supplied by the user in configuration
and stored locally with `0600` permissions. Reverse-engineered third-party APK
private auth protocols, embedded/obfuscated third-party OAuth secrets, anti-bot
proof-of-work solvers, and WebView cookie/localStorage token scraping are
intentionally excluded.

The Flutter client (`lib/builtin/allin_gateway_client.dart`) speaks the same
`/admin/*` Bearer contract, so it can also connect to an external user-hosted
Allin-compatible gateway over loopback or LAN.

## Environment variables

- `HZ_ALLIN_DIR` — state & config directory (default `~/.haizhucode/allin`).
- `HZ_ALLIN_HOST` — listen host (default `127.0.0.1`).
- `HZ_ALLIN_PORT` — listen port (default `17332`).
- `HZ_ALLIN_AUTH_TOKEN_FILE` — path to `0600` Bearer admin token file.

## Testing

```bash
node --test tool/allin/test_gateway.mjs
```
