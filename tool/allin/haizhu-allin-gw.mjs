#!/usr/bin/env node
// ===========================================================================
// HaizhuCode "Allin" Aggregation Gateway (adapted from Zkali Allin contract)
//
// Zero-dependency Node.js (20+) ESM local gateway exposing:
//   - OpenAI-compatible inbound:    GET /v1/models, POST /v1/chat/completions
//   - Anthropic-compatible inbound: POST /v1/messages (translated <-> OpenAI)
//   - Health probe:                 GET /health
//   - Admin API (Bearer authKey):   /admin/state, /admin/enabled,
//                                   /admin/providers, /admin/accounts,
//                                   /admin/keys, /admin/groups, /admin/proxies,
//                                   /admin/config, /admin/auth/*
//
// Security & policy invariants:
//   - Binds to 127.0.0.1 only by default (loopback-only unless overridden).
//   - Admin authKey is generated with crypto.randomBytes (or read from a 0600
//     token file via HZ_ALLIN_AUTH_TOKEN_FILE) and verified via timingSafeEqual.
//   - All admin responses mask API keys, tokens, refresh tokens, client secrets,
//     and proxy credentials.
//   - Uses ONLY documented official provider APIs, user-supplied API keys, and
//     standards-based OAuth 2.0 (RFC 7636 Authorization Code + PKCE loopback,
//     RFC 8628 Device Authorization Grant, and RFC 6749 refresh_token renewal).
//   - Reverse-engineered third-party APK private auth protocols, hardcoded or
//     obfuscated third-party OAuth client secrets, anti-bot PoW solvers, and
//     WebView cookie/localStorage scraping are intentionally omitted.
// ===========================================================================

import http from "node:http";
import https from "node:https";
import net from "node:net";
import tls from "node:tls";
import crypto from "node:crypto";
import {
  readFileSync,
  writeFileSync,
  existsSync,
  mkdirSync,
  renameSync,
  chmodSync,
} from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const VERSION = "1.2.0";
const DEFAULT_PORT = 17332;
const DEFAULT_HOST = "127.0.0.1";
const MAX_BODY_BYTES = 33_554_432; // 32 MiB for multi-turn agent & multimodal payloads
const REQUEST_TIMEOUT_MS = 300_000;
const CONNECT_TIMEOUT_MS = 30_000;
const STREAM_STALL_MS = 60_000;
const FLOW_TTL_MS = 15 * 60_000;
const REFRESH_MARGIN_MS = 60_000;

const CONFIG_DIR = process.env.HZ_ALLIN_DIR || join(homedir(), ".haizhucode", "allin");
const CONFIG_PATH = process.env.HZ_ALLIN_CONFIG || join(CONFIG_DIR, "allin.json");
const STATE_PATH = process.env.HZ_ALLIN_STATE || join(CONFIG_DIR, "allin.state.json");
const TOKEN_FILE = process.env.HZ_ALLIN_AUTH_TOKEN_FILE || "";
const ENV_PORT = process.env.HZ_ALLIN_PORT !== undefined ? Number(process.env.HZ_ALLIN_PORT) : null;
const ENV_HOST = process.env.HZ_ALLIN_HOST || DEFAULT_HOST;

// ---------------------------------------------------------------------------
// Official & Open Provider Catalog (zero hardcoded third-party secrets)
// lane: "openai" | "anthropic"
// authFlow: "oauth-pkce" | "oauth-device" | "manual-token"
// ---------------------------------------------------------------------------

export const BUILTIN_PROVIDERS = {
  openai: {
    name: "OpenAI",
    lane: "openai",
    baseUrl: "https://api.openai.com/v1",
    authScheme: "bearer",
    keyProvider: true,
    authFlow: "oauth-pkce",
    loginUrl: "https://platform.openai.com/api-keys",
    models: [
      "gpt-5.2",
      "gpt-5.1",
      "gpt-5.1-codex",
      "gpt-5.1-codex-mini",
      "gpt-4.1",
      "gpt-4o",
      "o4-mini",
      "o3",
    ],
  },
  anthropic: {
    name: "Anthropic",
    lane: "anthropic",
    baseUrl: "https://api.anthropic.com",
    authScheme: "x-api-key",
    keyProvider: true,
    authFlow: "oauth-pkce",
    loginUrl: "https://console.anthropic.com/settings/keys",
    anthropicVersion: "2023-06-01",
    models: [
      "claude-opus-4-6",
      "claude-sonnet-4-6",
      "claude-haiku-4-5",
      "claude-opus-4-5",
      "claude-sonnet-4-5",
    ],
  },
  gemini: {
    name: "Google Gemini",
    lane: "openai",
    baseUrl: "https://generativelanguage.googleapis.com/v1beta/openai",
    authScheme: "bearer",
    keyProvider: true,
    authFlow: "oauth-pkce",
    loginUrl: "https://aistudio.google.com/apikey",
    oauthPreset: {
      authorizationUrl: "https://accounts.google.com/o/oauth2/v2/auth",
      tokenUrl: "https://oauth2.googleapis.com/token",
      userinfoUrl: "https://www.googleapis.com/oauth2/v2/userinfo",
      scope: "openid email profile",
      extraParams: { access_type: "offline", prompt: "consent" },
    },
    models: [
      "gemini-3.1-pro",
      "gemini-3-flash",
      "gemini-2.5-pro",
      "gemini-2.5-flash",
    ],
  },
  deepseek: {
    name: "DeepSeek",
    lane: "openai",
    baseUrl: "https://api.deepseek.com/v1",
    authScheme: "bearer",
    keyProvider: true,
    authFlow: "manual-token",
    loginUrl: "https://platform.deepseek.com/api_keys",
    models: ["deepseek-chat", "deepseek-reasoner"],
  },
  bigmodel: {
    name: "BigModel (GLM)",
    lane: "openai",
    baseUrl: "https://open.bigmodel.cn/api/coding/paas/v4",
    authScheme: "bearer",
    keyProvider: true,
    authFlow: "manual-token",
    loginUrl: "https://open.bigmodel.cn/usercenter/apikeys",
    models: [
      "glm-5.3",
      "glm-5.3-flash",
      "glm-5.2",
      "glm-5.1",
      "glm-5",
      "glm-4.7",
      "glm-4.6",
      "glm-4.5",
    ],
  },
  zai: {
    name: "Z.ai (GLM Global)",
    lane: "openai",
    baseUrl: "https://api.z.ai/api/paas/v4",
    authScheme: "bearer",
    keyProvider: true,
    authFlow: "manual-token",
    loginUrl: "https://z.ai/manage-apikey/apikey-list",
    models: ["glm-5.3", "glm-5.2", "glm-5.1", "glm-5", "glm-4.7"],
  },
  openrouter: {
    name: "OpenRouter",
    lane: "openai",
    baseUrl: "https://openrouter.ai/api/v1",
    authScheme: "bearer",
    keyProvider: true,
    authFlow: "oauth-pkce",
    loginUrl: "https://openrouter.ai/keys",
    modelsLive: true,
    models: ["openrouter/auto"],
  },
  siliconflow: {
    name: "SiliconFlow",
    lane: "openai",
    baseUrl: "https://api.siliconflow.cn/v1",
    authScheme: "bearer",
    keyProvider: true,
    authFlow: "manual-token",
    loginUrl: "https://cloud.siliconflow.cn/account/ak",
    models: [
      "deepseek-ai/DeepSeek-V3.2",
      "zai-org/GLM-5.3",
      "moonshotai/Kimi-K3",
      "MiniMaxAI/MiniMax-M3",
      "Qwen/Qwen3-235B-A22B",
    ],
  },
  tencent: {
    name: "Tencent Hunyuan",
    lane: "openai",
    baseUrl: "https://api.hunyuan.cloud.tencent.com/v1",
    authScheme: "bearer",
    keyProvider: true,
    authFlow: "manual-token",
    loginUrl: "https://console.cloud.tencent.com/hunyuan",
    models: ["hunyuan-turbo", "hunyuan-pro", "hunyuan-lite"],
  },
  minimax: {
    name: "MiniMax",
    lane: "openai",
    baseUrl: "https://api.minimaxi.com/v1",
    authScheme: "bearer",
    keyProvider: true,
    authFlow: "oauth-device",
    loginUrl: "https://platform.minimaxi.com",
    models: ["MiniMax-M3", "MiniMax-M2.1"],
  },
  moonshot: {
    name: "Moonshot (Kimi)",
    lane: "openai",
    baseUrl: "https://api.moonshot.cn/v1",
    authScheme: "bearer",
    keyProvider: true,
    authFlow: "manual-token",
    loginUrl: "https://platform.moonshot.cn/console/api-keys",
    models: ["kimi-k3", "kimi-k2-0905-preview", "moonshot-v1-128k"],
  },
  "github-models": {
    name: "GitHub Models",
    lane: "openai",
    baseUrl: "https://models.inference.ai.azure.com",
    authScheme: "bearer",
    keyProvider: true,
    authFlow: "oauth-device",
    loginUrl: "https://github.com/settings/tokens",
    oauthPreset: {
      deviceAuthorizationUrl: "https://github.com/login/device/code",
      tokenUrl: "https://github.com/login/oauth/access_token",
      userinfoUrl: "https://api.github.com/user",
      scope: "read:user",
    },
    models: ["gpt-4.1", "gpt-4o", "o4-mini", "DeepSeek-R1"],
  },
};

const DEFAULT_GROUPS = {
  auto: {
    display: "Auto Smart Route",
    targets: ["openai", "anthropic", "deepseek", "bigmodel", "gemini", "openrouter"],
  },
  "smart-coding": {
    display: "Smart Coding",
    targets: ["anthropic", "openai", "bigmodel", "deepseek"],
  },
  reasoning: {
    display: "Deep Reasoning",
    targets: ["deepseek", "openai", "anthropic", "gemini"],
  },
};

const PROVIDER_ID_RE = /^[a-z0-9][a-z0-9_-]{0,62}$/;
const GROUP_ID_RE = /^[a-z0-9][a-z0-9_.-]{0,62}$/;

// ---------------------------------------------------------------------------
// Utility & privacy redaction
// ---------------------------------------------------------------------------

const now = () => Date.now();
const uid = (prefix) => `${prefix}_${crypto.randomBytes(6).toString("hex")}`;

function safeJson(text) {
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function timingSafeBearerMatch(headerValue, expectedKey) {
  if (typeof headerValue !== "string" || !expectedKey) return false;
  const m = headerValue.match(/^\s*Bearer\s+(.+?)\s*$/i);
  const supplied = m ? m[1] : "";
  if (!supplied) return false;
  const a = Buffer.from(supplied, "utf8");
  const b = Buffer.from(expectedKey, "utf8");
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

export function redactSecret(s) {
  const str = String(s || "");
  if (!str) return "";
  if (str.length <= 8) return "****";
  return `${str.slice(0, 4)}…${str.slice(-4)}`;
}

export function redactProxyUrl(raw) {
  const s = String(raw || "").trim();
  if (!s) return "";
  try {
    const u = new URL(s);
    if (u.password) u.password = "***";
    if (u.username) u.username = `${u.username.slice(0, 2)}***`;
    return u.toString().replace(/\/$/, "");
  } catch {
    return "***";
  }
}

export function maskTextPrivacy(text, privacy) {
  let out = String(text || "");
  if (!privacy?.enabled) return out;
  if (privacy.maskApiKeys) {
    out = out.replace(/\b(sk-[A-Za-z0-9_-]{8,}|gh[pousr]_[A-Za-z0-9]{10,}|AIza[0-9A-Za-z_-]{20,})\b/g, (m) =>
      redactSecret(m),
    );
  }
  if (privacy.maskEmails) {
    out = out.replace(/\b([A-Za-z0-9._%+-]{1,2})[A-Za-z0-9._%+-]*@([A-Za-z0-9.-]+\.[A-Za-z]{2,})\b/g, "$1***@$2");
  }
  if (privacy.maskPhones) {
    out = out.replace(/\b(1[3-9]\d)\d{4}(\d{4})\b/g, "$1****$2");
  }
  if (privacy.maskPasswords) {
    out = out.replace(/(password|passwd|secret|client_secret)\s*[:=]\s*["']?[^\s"',;]+/gi, "$1=***");
  }
  return out;
}

function escapeHtml(s) {
  return String(s || "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

function isValidHttpUrl(s) {
  try {
    const u = new URL(String(s || "").trim());
    return u.protocol === "http:" || u.protocol === "https:";
  } catch {
    return false;
  }
}

function isValidProxyUrl(s) {
  try {
    const u = new URL(String(s || "").trim());
    return (
      (u.protocol === "http:" ||
        u.protocol === "https:" ||
        u.protocol === "socks5:" ||
        u.protocol === "socks5h:") &&
      Boolean(u.hostname)
    );
  } catch {
    return false;
  }
}

function sanitizeHeaders(raw) {
  const out = {};
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return out;
  for (const [k, v] of Object.entries(raw)) {
    const name = String(k || "").trim();
    const val = String(v ?? "").trim();
    if (!name || /[\r\n:]/.test(name) || /[\r\n]/.test(val)) continue;
    out[name] = val;
  }
  return out;
}

function maskOAuthConfig(oc) {
  if (!oc || typeof oc !== "object") return null;
  return {
    flow: oc.flow || "",
    clientId: oc.clientId || "",
    hasClientSecret: Boolean(oc.clientSecret),
    authorizationUrl: oc.authorizationUrl || "",
    deviceAuthorizationUrl: oc.deviceAuthorizationUrl || "",
    tokenUrl: oc.tokenUrl || "",
    userinfoUrl: oc.userinfoUrl || "",
    scope: oc.scope || "",
    redirectPort: Number.isInteger(oc.redirectPort) ? oc.redirectPort : 0,
    redirectPath: oc.redirectPath || "/oauth/callback",
    usePkce: oc.usePkce !== false,
    extraParams: oc.extraParams && typeof oc.extraParams === "object" ? oc.extraParams : {},
  };
}

// ---------------------------------------------------------------------------
// Proxy tunnel support (HTTP CONNECT & SOCKS5 with optional RFC 1929 auth)
// ---------------------------------------------------------------------------

function readExact(socket, count, timeoutMs) {
  return new Promise((resolve, reject) => {
    let buf = Buffer.alloc(0);
    const timer = setTimeout(() => {
      cleanup();
      reject(new Error("proxy handshake timeout"));
    }, timeoutMs);
    function onData(chunk) {
      buf = Buffer.concat([buf, chunk]);
      if (buf.length >= count) {
        cleanup();
        resolve(buf.subarray(0, count));
      }
    }
    function onError(err) {
      cleanup();
      reject(err);
    }
    function onClose() {
      cleanup();
      reject(new Error("proxy closed during handshake"));
    }
    function cleanup() {
      clearTimeout(timer);
      socket.off("data", onData);
      socket.off("error", onError);
      socket.off("close", onClose);
    }
    socket.on("data", onData);
    socket.once("error", onError);
    socket.once("close", onClose);
  });
}

async function openProxySocket(proxyUrl, targetHost, targetPort, connectTimeoutMs) {
  const pu = new URL(proxyUrl);
  const proxyHost = pu.hostname;
  const proxyPort = Number(pu.port) || (pu.protocol.startsWith("socks") ? 1080 : pu.protocol === "https:" ? 443 : 8080);
  const user = decodeURIComponent(pu.username || "");
  const pass = decodeURIComponent(pu.password || "");

  const socket = await new Promise((resolve, reject) => {
    const s =
      pu.protocol === "https:"
        ? tls.connect({ host: proxyHost, port: proxyPort, servername: proxyHost })
        : net.connect({ host: proxyHost, port: proxyPort });
    const timer = setTimeout(() => {
      s.destroy();
      reject(new Error("proxy connect timeout"));
    }, connectTimeoutMs);
    const okEvent = pu.protocol === "https:" ? "secureConnect" : "connect";
    s.once(okEvent, () => {
      clearTimeout(timer);
      resolve(s);
    });
    s.once("error", (err) => {
      clearTimeout(timer);
      reject(err);
    });
  });

  if (pu.protocol === "socks5:" || pu.protocol === "socks5h:") {
    const methods = user || pass ? Buffer.from([0x05, 0x02, 0x00, 0x02]) : Buffer.from([0x05, 0x01, 0x00]);
    socket.write(methods);
    const greet = await readExact(socket, 2, connectTimeoutMs);
    if (greet[0] !== 0x05 || greet[1] === 0xff) {
      socket.destroy();
      throw new Error("socks5 no acceptable auth method");
    }
    if (greet[1] === 0x02) {
      const ub = Buffer.from(user, "utf8");
      const pb = Buffer.from(pass, "utf8");
      if (ub.length > 255 || pb.length > 255) {
        socket.destroy();
        throw new Error("socks5 credentials too long");
      }
      socket.write(Buffer.concat([Buffer.from([0x01, ub.length]), ub, Buffer.from([pb.length]), pb]));
      const authResp = await readExact(socket, 2, connectTimeoutMs);
      if (authResp[1] !== 0x00) {
        socket.destroy();
        throw new Error("socks5 authentication failed");
      }
    }
    const hb = Buffer.from(targetHost, "utf8");
    if (hb.length > 255) {
      socket.destroy();
      throw new Error("socks5 target hostname too long");
    }
    const portBuf = Buffer.alloc(2);
    portBuf.writeUInt16BE(targetPort, 0);
    socket.write(Buffer.concat([Buffer.from([0x05, 0x01, 0x00, 0x03, hb.length]), hb, portBuf]));
    const head = await readExact(socket, 4, connectTimeoutMs);
    if (head[0] !== 0x05 || head[1] !== 0x00) {
      socket.destroy();
      throw new Error(`socks5 connect failed (code ${head[1]})`);
    }
    if (head[3] === 0x01) {
      await readExact(socket, 6, connectTimeoutMs);
    } else if (head[3] === 0x03) {
      const len = (await readExact(socket, 1, connectTimeoutMs))[0];
      await readExact(socket, len + 2, connectTimeoutMs);
    } else if (head[3] === 0x04) {
      await readExact(socket, 18, connectTimeoutMs);
    }
    return socket;
  }

  // HTTP CONNECT
  const authHeader =
    user || pass ? `Proxy-Authorization: Basic ${Buffer.from(`${user}:${pass}`).toString("base64")}\r\n` : "";
  socket.write(`CONNECT ${targetHost}:${targetPort} HTTP/1.1\r\nHost: ${targetHost}:${targetPort}\r\n${authHeader}\r\n`);
  await new Promise((resolve, reject) => {
    let acc = "";
    const timer = setTimeout(() => {
      cleanup();
      socket.destroy();
      reject(new Error("proxy CONNECT timeout"));
    }, connectTimeoutMs);
    function onData(chunk) {
      acc += chunk.toString("latin1");
      const end = acc.indexOf("\r\n\r\n");
      if (end !== -1) {
        cleanup();
        const statusLine = acc.slice(0, acc.indexOf("\r\n"));
        if (/^HTTP\/\d\.\d\s+200\b/.test(statusLine)) {
          resolve();
        } else {
          socket.destroy();
          reject(new Error(`proxy CONNECT rejected: ${statusLine.slice(0, 80)}`));
        }
      } else if (acc.length > 8192) {
        cleanup();
        socket.destroy();
        reject(new Error("proxy CONNECT header too large"));
      }
    }
    function onError(err) {
      cleanup();
      reject(err);
    }
    function cleanup() {
      clearTimeout(timer);
      socket.off("data", onData);
      socket.off("error", onError);
    }
    socket.on("data", onData);
    socket.once("error", onError);
  });
  return socket;
}

// ---------------------------------------------------------------------------
// Gateway Instance Factory (testable + standalone runnable)
// ---------------------------------------------------------------------------

export function createGatewayInstance(options = {}) {
  const configDir = options.configDir || CONFIG_DIR;
  const configPath = options.configPath || join(configDir, "allin.json");
  const statePath = options.statePath || join(configDir, "allin.state.json");
  const tokenFile = options.tokenFile ?? TOKEN_FILE;
  const host = options.host || ENV_HOST;
  const forcedPort = options.port !== undefined ? options.port : ENV_PORT;
  const onStop = options.onStop || null;

  const health = new Map(); // accountId -> { fail, cooldownUntil, lastError }
  const cursors = new Map(); // providerId -> number
  const flows = new Map(); // flowId -> flow
  const refreshLocks = new Map(); // accountId -> Promise
  const liveModelsCache = new Map(); // providerId -> { at, models }

  let cfg = null;
  let server = null;
  let boundPort = forcedPort ?? DEFAULT_PORT;

  function readTokenFile() {
    if (!tokenFile || !existsSync(tokenFile)) return "";
    try {
      return readFileSync(tokenFile, "utf8").trim();
    } catch {
      return "";
    }
  }

  function defaultConfig() {
    const fileToken = readTokenFile();
    const providers = {};
    for (const [id, def] of Object.entries(BUILTIN_PROVIDERS)) {
      providers[id] = {
        enabled: true,
        custom: false,
        name: def.name,
        lane: def.lane,
        baseUrl: def.baseUrl,
        authScheme: def.authScheme,
        authFlow: def.authFlow,
        loginUrl: def.loginUrl,
        keyProvider: def.keyProvider !== false,
        modelsLive: Boolean(def.modelsLive),
        models: [...def.models],
        headers: {},
        oauthConfig: def.oauthPreset ? { flow: def.authFlow, ...def.oauthPreset, clientId: "", usePkce: true } : null,
        accounts: [],
        keys: [],
        notes: "",
      };
    }
    return {
      version: VERSION,
      enabled: true,
      server: {
        host,
        port: forcedPort ?? DEFAULT_PORT,
        authKey: fileToken || crypto.randomBytes(24).toString("base64url"),
      },
      providers,
      groups: JSON.parse(JSON.stringify(DEFAULT_GROUPS)),
      guard: {
        enabled: true,
        maxBodyBytes: MAX_BODY_BYTES,
        requestTimeoutSeconds: Math.round(REQUEST_TIMEOUT_MS / 1000),
        connectTimeoutSeconds: Math.round(CONNECT_TIMEOUT_MS / 1000),
      },
      proxies: [],
      privacy: {
        enabled: true,
        maskApiKeys: true,
        maskEmails: true,
        maskPhones: true,
        maskPasswords: true,
      },
    };
  }

  function saveConfig() {
    try {
      mkdirSync(configDir, { recursive: true, mode: 0o700 });
      const tmp = `${configPath}.tmp.${process.pid}`;
      writeFileSync(tmp, JSON.stringify(cfg, null, 2), { mode: 0o600 });
      renameSync(tmp, configPath);
      try {
        chmodSync(configPath, 0o600);
      } catch {}
    } catch {}
  }

  function writeState(extra = {}) {
    try {
      mkdirSync(configDir, { recursive: true, mode: 0o700 });
      const payload = {
        version: VERSION,
        pid: process.pid,
        host,
        port: boundPort,
        authKey: cfg.server.authKey,
        startedAt: new Date().toISOString(),
        ...extra,
      };
      const tmp = `${statePath}.tmp.${process.pid}`;
      writeFileSync(tmp, JSON.stringify(payload, null, 2), { mode: 0o600 });
      renameSync(tmp, statePath);
      try {
        chmodSync(statePath, 0o600);
      } catch {}
    } catch {}
  }

  function loadConfig() {
    const d = defaultConfig();
    if (existsSync(configPath)) {
      const saved = safeJson(readFileSync(configPath, "utf8"));
      if (saved && typeof saved === "object") {
        cfg = { ...d, ...saved, version: VERSION };
        cfg.server = { ...d.server, ...(saved.server || {}) };
        const fileToken = readTokenFile();
        if (fileToken) cfg.server.authKey = fileToken;
        if (forcedPort !== null && Number.isInteger(forcedPort) && forcedPort >= 0) {
          cfg.server.port = forcedPort;
        }
        cfg.guard = { ...d.guard, ...(saved.guard || {}) };
        cfg.privacy = { ...d.privacy, ...(saved.privacy || {}) };
        cfg.groups = saved.groups && typeof saved.groups === "object" ? saved.groups : d.groups;
        cfg.proxies = Array.isArray(saved.proxies) ? saved.proxies : [];
        const merged = { ...d.providers };
        for (const [id, p] of Object.entries(saved.providers || {})) {
          if (!p || typeof p !== "object") continue;
          const base = d.providers[id];
          merged[id] = base
            ? {
                ...base,
                ...p,
                oauthConfig: p.oauthConfig
                  ? { ...(base.oauthConfig || {}), ...p.oauthConfig }
                  : base.oauthConfig,
                accounts: Array.isArray(p.accounts) ? p.accounts : [],
                keys: Array.isArray(p.keys) ? p.keys : [],
                models: Array.isArray(p.models) && p.models.length ? p.models : base.models,
                headers: sanitizeHeaders(p.headers),
              }
            : {
                enabled: p.enabled !== false,
                custom: true,
                name: String(p.name || id),
                lane: p.lane === "anthropic" ? "anthropic" : "openai",
                baseUrl: String(p.baseUrl || "").replace(/\/+$/, ""),
                authScheme: p.authScheme === "x-api-key" ? "x-api-key" : "bearer",
                authFlow: p.authFlow || "manual-token",
                loginUrl: String(p.loginUrl || ""),
                keyProvider: true,
                modelsLive: Boolean(p.modelsLive),
                models: Array.isArray(p.models) ? p.models.filter((m) => typeof m === "string" && m.trim()) : [],
                headers: sanitizeHeaders(p.headers),
                oauthConfig: p.oauthConfig || null,
                accounts: Array.isArray(p.accounts) ? p.accounts : [],
                keys: Array.isArray(p.keys) ? p.keys : [],
                notes: String(p.notes || ""),
              };
        }
        cfg.providers = merged;
        saveConfig();
        return;
      }
    }
    cfg = d;
    saveConfig();
  }

  function healthOf(id) {
    return health.get(id) || { fail: 0, cooldownUntil: 0, lastError: "" };
  }

  function markFailure(id, status, errMsg) {
    const h = healthOf(id);
    const ms =
      status === 429
        ? 60_000
        : status === 401 || status === 403
          ? 120_000
          : status >= 500
            ? 30_000
            : 25_000;
    health.set(id, {
      fail: h.fail + 1,
      cooldownUntil: now() + ms,
      lastError: maskTextPrivacy(String(errMsg || `HTTP ${status}`).slice(0, 200), cfg.privacy),
    });
  }

  function markSuccess(id) {
    health.set(id, { fail: 0, cooldownUntil: 0, lastError: "" });
  }

  function maskAccount(acc) {
    const h = healthOf(acc.id);
    return {
      id: acc.id,
      label: acc.label || acc.id,
      type: acc.type || "token",
      access: redactSecret(acc.access),
      hasRefresh: Boolean(acc.fields?.refresh),
      expiresAt: acc.fields?.expiresAt || 0,
      email: acc.fields?.email ? maskTextPrivacy(acc.fields.email, cfg.privacy) : "",
      proxy: acc.proxy ? redactProxyUrl(acc.proxy) : null,
      enabled: acc.enabled !== false,
      createdAt: acc.createdAt || null,
      health: {
        fail: h.fail,
        cooldownUntil: h.cooldownUntil > now() ? h.cooldownUntil : 0,
        lastError: h.lastError,
      },
    };
  }

  function registerAccount(pid, acc) {
    const p = cfg.providers[pid];
    if (!p) throw new Error(`unknown provider: ${pid}`);
    const entry = {
      id: acc.id || uid("acc"),
      label: String(acc.label || `${pid}-${p.accounts.length + 1}`).slice(0, 80),
      type: acc.type || "token",
      access: String(acc.access || "").trim(),
      fields: acc.fields && typeof acc.fields === "object" ? acc.fields : {},
      proxy: acc.proxy && isValidProxyUrl(acc.proxy) ? acc.proxy.trim() : null,
      enabled: acc.enabled !== false,
      createdAt: new Date().toISOString(),
    };
    if (!entry.access) throw new Error("missing access token or API key");
    p.accounts.push(entry);
    saveConfig();
    return entry;
  }

  function findAccount(accountId) {
    for (const [pid, p] of Object.entries(cfg.providers)) {
      const idx = (p.accounts || []).findIndex((a) => a.id === accountId);
      if (idx !== -1) return { pid, provider: p, account: p.accounts[idx], index: idx };
    }
    return null;
  }

  // -------------------------------------------------------------------------
  // Upstream HTTP helper with optional proxy tunnel + timeouts
  // -------------------------------------------------------------------------

  async function upstreamRequest(urlStr, opts = {}) {
    const u = new URL(urlStr);
    const isHttps = u.protocol === "https:";
    const targetPort = Number(u.port) || (isHttps ? 443 : 80);
    const connectTimeoutMs = Math.max(2000, (cfg.guard?.connectTimeoutSeconds || 30) * 1000);
    const reqTimeoutMs = opts.timeoutMs || Math.max(5000, (cfg.guard?.requestTimeoutSeconds || 300) * 1000);

    let agent;
    if (opts.proxy && isValidProxyUrl(opts.proxy)) {
      const rawSocket = await openProxySocket(opts.proxy, u.hostname, targetPort, connectTimeoutMs);
      const transportSocket = isHttps
        ? tls.connect({ socket: rawSocket, servername: u.hostname })
        : rawSocket;
      agent = new (isHttps ? https.Agent : http.Agent)({ keepAlive: false });
      agent.createConnection = () => transportSocket;
    }

    return new Promise((resolve, reject) => {
      const lib = isHttps ? https : http;
      const req = lib.request(
        {
          protocol: u.protocol,
          hostname: u.hostname,
          port: targetPort,
          path: `${u.pathname}${u.search}`,
          method: opts.method || "GET",
          headers: opts.headers || {},
          agent,
          timeout: reqTimeoutMs,
          signal: opts.signal,
        },
        (res) => {
          if (opts.stream) {
            resolve({ status: res.statusCode || 502, headers: res.headers, stream: res });
            return;
          }
          const chunks = [];
          let total = 0;
          const limit = Math.max(cfg.guard?.maxBodyBytes || MAX_BODY_BYTES, 4 * 1024 * 1024);
          res.on("data", (chunk) => {
            total += chunk.length;
            if (total <= limit) chunks.push(chunk);
          });
          res.on("end", () => {
            const text = Buffer.concat(chunks).toString("utf8");
            resolve({
              status: res.statusCode || 502,
              headers: res.headers,
              text,
              data: safeJson(text),
            });
          });
          res.on("error", reject);
        },
      );
      req.on("timeout", () => {
        req.destroy(new Error(`upstream timeout after ${reqTimeoutMs}ms`));
      });
      req.on("error", reject);
      if (opts.body !== undefined && opts.body !== null) req.write(opts.body);
      req.end();
    });
  }

  // -------------------------------------------------------------------------
  // Standards-based OAuth 2.0 Flows (RFC 7636 PKCE loopback + RFC 8628 Device)
  // -------------------------------------------------------------------------

  function cleanupFlow(f) {
    try {
      f.data?.release?.();
    } catch {}
  }

  function pruneFlows() {
    const t = now();
    for (const [id, f] of flows) {
      if (f.deadline < t) {
        flows.delete(id);
        cleanupFlow(f);
      }
    }
  }

  function newFlow(provider, kind, data = {}) {
    pruneFlows();
    const f = {
      id: uid("flow"),
      provider,
      kind,
      data,
      deadline: now() + FLOW_TTL_MS,
      status: "pending",
      result: null,
    };
    flows.set(f.id, f);
    return f;
  }

  function finishFlow(f, result) {
    flows.delete(f.id);
    cleanupFlow(f);
    return result;
  }

  function createPkcePair() {
    const verifier = crypto.randomBytes(32).toString("base64url");
    const challenge = crypto.createHash("sha256").update(verifier).digest("base64url");
    return { verifier, challenge };
  }

  function loopbackHtml(title, detail, ok) {
    const accent = ok ? "#74ccf8" : "#e87aa4";
    return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${escapeHtml(title)}</title>
<style>
  body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#07070a;color:#ececef;font-family:system-ui,-apple-system,sans-serif}
  .card{max-width:420px;padding:32px;border-radius:16px;border:1px solid rgba(255,255,255,.12);background:linear-gradient(155deg,rgba(16,20,30,.9),rgba(10,12,18,.96));text-align:center}
  h2{margin:0 0 10px;color:${accent};font-weight:600}
  p{margin:0 0 8px;color:#9a9aa6;font-size:14px;line-height:1.6}
  .hint{margin-top:16px;font-size:12px;color:#656572}
</style>
</head>
<body>
  <div class="card">
    <h2>${escapeHtml(title)}</h2>
    <p>${escapeHtml(detail)}</p>
    <p class="hint">You can close this tab and return to HaizhuCode.</p>
  </div>
</body>
</html>`;
  }

  function listenLoopback(f, { port = 0, path = "/oauth/callback", onHit }) {
    return new Promise((resolve, reject) => {
      const cbServer = http.createServer(async (req, res) => {
        try {
          const actualPort = cbServer.address()?.port || port;
          const u = new URL(req.url || "/", `http://127.0.0.1:${actualPort}`);
          if (u.pathname !== path) {
            res.writeHead(404, { "content-type": "text/plain; charset=utf-8" });
            res.end("not found");
            return;
          }
          f.status = "binding";
          const out = (await onHit(u)) || { status: "failed", error: "empty callback result" };
          f.result = out;
          const ok = out.status === "done";
          res.writeHead(200, {
            "content-type": "text/html; charset=utf-8",
            "cache-control": "no-store",
          });
          res.end(
            loopbackHtml(
              ok ? "Authorization Complete" : "Authorization Failed",
              ok
                ? "Your account has been registered in the Allin gateway pool."
                : out.error || "Please return to HaizhuCode and try again.",
              ok,
            ),
          );
        } catch (err) {
          f.result = { status: "failed", error: maskTextPrivacy(err?.message || String(err), cfg.privacy) };
          res.writeHead(200, { "content-type": "text/html; charset=utf-8" });
          res.end(loopbackHtml("Authorization Error", f.result.error.slice(0, 180), false));
        }
      });
      cbServer.once("error", (err) => {
        reject(new Error(`loopback port ${port || "(auto)"} bind failed: ${err.message}`));
      });
      cbServer.listen(port, "127.0.0.1", () => {
        const actual = cbServer.address().port;
        f.data.loopbackPort = actual;
        f.data.release = () => {
          try {
            cbServer.close();
          } catch {}
        };
        resolve(actual);
      });
    });
  }

  function extractCodeAndState(rawInput) {
    const trimmed = String(rawInput || "").trim();
    if (!trimmed) return { code: "", state: "" };
    if (/^https?:\/\//i.test(trimmed)) {
      try {
        const u = new URL(trimmed);
        return {
          code: u.searchParams.get("code") || "",
          state: u.searchParams.get("state") || "",
        };
      } catch {
        return { code: trimmed, state: "" };
      }
    }
    if (trimmed.includes("code=")) {
      const qs = new URLSearchParams(trimmed.replace(/^[?#]/, ""));
      if (qs.get("code")) return { code: qs.get("code"), state: qs.get("state") || "" };
    }
    return { code: trimmed, state: "" };
  }

  async function resolveOAuthLabel(pid, accessToken, userinfoUrl, idToken, proxy) {
    let email = "";
    let name = "";
    if (idToken && typeof idToken === "string" && idToken.split(".").length >= 2) {
      try {
        const claims = JSON.parse(Buffer.from(idToken.split(".")[1], "base64url").toString("utf8"));
        email = String(claims.email || "");
        name = String(claims.name || claims.preferred_username || "");
      } catch {}
    }
    if (!email && !name && userinfoUrl && isValidHttpUrl(userinfoUrl)) {
      try {
        const u = await upstreamRequest(userinfoUrl, {
          method: "GET",
          headers: {
            authorization: `Bearer ${accessToken}`,
            accept: "application/json",
            "user-agent": `HaizhuCode-Allin/${VERSION}`,
          },
          proxy,
          timeoutMs: 12_000,
        });
        const d = u.data || {};
        email = String(d.email || "");
        name = String(d.login || d.name || d.username || "");
      } catch {}
    }
    return { email, label: email ? `${pid}:${email}` : name ? `${pid}:${name}` : pid };
  }

  async function exchangeOAuthCode(f, rawCode) {
    const { code, state } = extractCodeAndState(rawCode);
    if (!code) return { status: "failed", error: "missing authorization code" };
    if (state && f.data.state && state !== f.data.state) {
      return { status: "failed", error: "OAuth state mismatch (CSRF check failed)" };
    }
    const oc = f.data.oauth;
    const form = new URLSearchParams({
      grant_type: "authorization_code",
      code,
      redirect_uri: f.data.redirectUri,
      client_id: oc.clientId,
    });
    if (oc.clientSecret) form.set("client_secret", oc.clientSecret);
    if (f.data.verifier) form.set("code_verifier", f.data.verifier);

    const r = await upstreamRequest(oc.tokenUrl, {
      method: "POST",
      headers: {
        "content-type": "application/x-www-form-urlencoded",
        accept: "application/json",
      },
      body: form.toString(),
      proxy: f.data.proxy,
      timeoutMs: 20_000,
    });
    const d = r.data || {};
    if (r.status >= 400 || d.error || !d.access_token) {
      const msg = d.error_description || d.error || `HTTP ${r.status}`;
      return { status: "failed", error: maskTextPrivacy(`token exchange failed: ${msg}`, cfg.privacy) };
    }
    const expiresIn = Number(d.expires_in) || 0;
    const { email, label } = await resolveOAuthLabel(
      f.provider,
      d.access_token,
      oc.userinfoUrl,
      d.id_token,
      f.data.proxy,
    );
    const acc = registerAccount(f.provider, {
      label: f.data.label || label,
      type: "oauth",
      access: d.access_token,
      proxy: f.data.proxy || null,
      fields: {
        refresh: d.refresh_token || "",
        tokenType: d.token_type || "Bearer",
        scope: d.scope || oc.scope || "",
        email,
        expiresAt: expiresIn > 0 ? now() + expiresIn * 1000 : 0,
        tokenUrl: oc.tokenUrl,
        clientId: oc.clientId,
        clientSecret: oc.clientSecret || "",
      },
    });
    return { status: "done", account: maskAccount(acc) };
  }

  async function refreshOAuthAccount(pid, account) {
    if (refreshLocks.has(account.id)) return refreshLocks.get(account.id);
    const p = cfg.providers[pid];
    const refreshToken = account.fields?.refresh;
    const tokenUrl = account.fields?.tokenUrl || p?.oauthConfig?.tokenUrl;
    const clientId = account.fields?.clientId || p?.oauthConfig?.clientId;
    const clientSecret = account.fields?.clientSecret || p?.oauthConfig?.clientSecret || "";
    if (!refreshToken || !tokenUrl || !clientId) {
      throw new Error("account does not have refresh_token / tokenUrl / clientId configured");
    }
    const task = (async () => {
      const form = new URLSearchParams({
        grant_type: "refresh_token",
        refresh_token: refreshToken,
        client_id: clientId,
      });
      if (clientSecret) form.set("client_secret", clientSecret);
      const r = await upstreamRequest(tokenUrl, {
        method: "POST",
        headers: {
          "content-type": "application/x-www-form-urlencoded",
          accept: "application/json",
        },
        body: form.toString(),
        proxy: account.proxy || null,
        timeoutMs: 20_000,
      });
      const d = r.data || {};
      if (r.status >= 400 || d.error || !d.access_token) {
        throw new Error(d.error_description || d.error || `refresh failed (${r.status})`);
      }
      account.access = d.access_token;
      if (d.refresh_token) account.fields.refresh = d.refresh_token;
      const expiresIn = Number(d.expires_in) || 3600;
      account.fields.expiresAt = now() + expiresIn * 1000;
      saveConfig();
      markSuccess(account.id);
      return account;
    })();
    refreshLocks.set(account.id, task);
    try {
      return await task;
    } finally {
      refreshLocks.delete(account.id);
    }
  }

  async function startAuthFlow(input) {
    const pid = String(input?.provider || "").trim();
    const p = cfg.providers[pid];
    if (!p) throw new Error(`unknown provider: ${pid}`);

    const mergedOAuth = {
      ...(p.oauthConfig || {}),
      ...(input?.oauthConfig && typeof input.oauthConfig === "object" ? input.oauthConfig : {}),
    };
    const requestedFlow = String(input?.flow || mergedOAuth.flow || p.authFlow || "manual-token");
    const proxy = input?.proxy && isValidProxyUrl(input.proxy) ? input.proxy.trim() : null;
    const label = input?.label ? String(input.label).trim().slice(0, 80) : "";

    if (requestedFlow === "oauth-device") {
      const clientId = String(mergedOAuth.clientId || "").trim();
      const deviceUrl = String(mergedOAuth.deviceAuthorizationUrl || "").trim();
      const tokenUrl = String(mergedOAuth.tokenUrl || "").trim();
      if (!clientId || !isValidHttpUrl(deviceUrl) || !isValidHttpUrl(tokenUrl)) {
        throw new Error("oauth-device requires clientId, deviceAuthorizationUrl, and tokenUrl");
      }
      const usePkce = mergedOAuth.usePkce === true;
      const pair = usePkce ? createPkcePair() : null;
      const form = new URLSearchParams({ client_id: clientId });
      if (mergedOAuth.scope) form.set("scope", String(mergedOAuth.scope));
      if (pair) {
        form.set("code_challenge", pair.challenge);
        form.set("code_challenge_method", "S256");
      }
      for (const [k, v] of Object.entries(mergedOAuth.extraParams || {})) {
        if (k && v !== undefined && v !== null) form.set(k, String(v));
      }
      const r = await upstreamRequest(deviceUrl, {
        method: "POST",
        headers: {
          "content-type": "application/x-www-form-urlencoded",
          accept: "application/json",
        },
        body: form.toString(),
        proxy,
        timeoutMs: 20_000,
      });
      const d = r.data || {};
      if (r.status >= 400 || !d.device_code) {
        const msg = d.error_description || d.error || `HTTP ${r.status}`;
        throw new Error(maskTextPrivacy(`device authorization failed: ${msg}`, cfg.privacy));
      }
      const intervalMs = Math.max(Number(d.interval) || 5, 1) * 1000;
      const f = newFlow(pid, "device-poll", {
        deviceCode: d.device_code,
        userCode: d.user_code || "",
        verifier: pair?.verifier || "",
        intervalMs,
        lastPoll: 0,
        oauth: {
          clientId,
          clientSecret: String(mergedOAuth.clientSecret || ""),
          tokenUrl,
          userinfoUrl: String(mergedOAuth.userinfoUrl || ""),
          scope: String(mergedOAuth.scope || ""),
        },
        proxy,
        label,
      });
      if (Number(d.expires_in) > 0) {
        f.deadline = Math.min(f.deadline, now() + Number(d.expires_in) * 1000);
      }
      const authorizeUrl = d.verification_uri_complete || d.verification_uri || d.verification_url || p.loginUrl || "";
      return {
        flowId: f.id,
        kind: f.kind,
        provider: pid,
        authorizeUrl,
        userCode: d.user_code || "",
        intervalMs,
        instructions: d.user_code
          ? `Open ${authorizeUrl} and enter code ${d.user_code}.`
          : `Open ${authorizeUrl} to authorize this device.`,
      };
    }

    if (requestedFlow === "oauth-pkce") {
      const clientId = String(mergedOAuth.clientId || "").trim();
      const authUrl = String(mergedOAuth.authorizationUrl || "").trim();
      const tokenUrl = String(mergedOAuth.tokenUrl || "").trim();
      if (!clientId || !isValidHttpUrl(authUrl) || !isValidHttpUrl(tokenUrl)) {
        throw new Error("oauth-pkce requires clientId, authorizationUrl, and tokenUrl");
      }
      const usePkce = mergedOAuth.usePkce !== false;
      const pair = usePkce ? createPkcePair() : null;
      const state = crypto.randomBytes(16).toString("hex");
      const redirectPort = Number.isInteger(mergedOAuth.redirectPort) && mergedOAuth.redirectPort >= 0
        ? mergedOAuth.redirectPort
        : 0;
      const redirectPath =
        typeof mergedOAuth.redirectPath === "string" && mergedOAuth.redirectPath.startsWith("/")
          ? mergedOAuth.redirectPath
          : "/oauth/callback";
      const f = newFlow(pid, "loopback", {
        state,
        verifier: pair?.verifier || "",
        redirectUri: "",
        oauth: {
          clientId,
          clientSecret: String(mergedOAuth.clientSecret || ""),
          tokenUrl,
          userinfoUrl: String(mergedOAuth.userinfoUrl || ""),
          scope: String(mergedOAuth.scope || ""),
        },
        proxy,
        label,
      });
      try {
        const actualPort = await listenLoopback(f, {
          port: redirectPort,
          path: redirectPath,
          onHit: async (u) => {
            const err = u.searchParams.get("error");
            if (err) {
              return { status: "failed", error: u.searchParams.get("error_description") || err };
            }
            const code = u.searchParams.get("code") || "";
            const st = u.searchParams.get("state") || "";
            if (st !== f.data.state) {
              return { status: "failed", error: "OAuth state mismatch (CSRF check failed)" };
            }
            return exchangeOAuthCode(f, code);
          },
        });
        const redirectHost = mergedOAuth.redirectHost === "localhost" ? "localhost" : "127.0.0.1";
        f.data.redirectUri = `http://${redirectHost}:${actualPort}${redirectPath}`;
      } catch (err) {
        flows.delete(f.id);
        cleanupFlow(f);
        throw err;
      }

      const target = new URL(authUrl);
      target.searchParams.set("response_type", "code");
      target.searchParams.set("client_id", clientId);
      target.searchParams.set("redirect_uri", f.data.redirectUri);
      target.searchParams.set("state", state);
      if (mergedOAuth.scope) target.searchParams.set("scope", String(mergedOAuth.scope));
      if (pair) {
        target.searchParams.set("code_challenge", pair.challenge);
        target.searchParams.set("code_challenge_method", "S256");
      }
      for (const [k, v] of Object.entries(mergedOAuth.extraParams || {})) {
        if (k && v !== undefined && v !== null) target.searchParams.set(k, String(v));
      }
      return {
        flowId: f.id,
        kind: f.kind,
        provider: pid,
        authorizeUrl: target.toString(),
        redirectUri: f.data.redirectUri,
        instructions:
          "Sign in with your browser. Redirect completes automatically, or paste the authorization code / callback URL below.",
      };
    }

    // Fallback: manual API key / token paste
    const f = newFlow(pid, "code-paste", { proxy, label });
    return {
      flowId: f.id,
      kind: f.kind,
      provider: pid,
      authorizeUrl: p.loginUrl || "",
      manualHint: true,
      instructions: "Create or copy an API key from the provider console and paste it below.",
    };
  }

  async function pollAuthFlow(flowId) {
    pruneFlows();
    const f = flows.get(flowId);
    if (!f) return null;
    if (f.kind === "loopback") {
      if (f.result) return finishFlow(f, f.result);
      return { status: f.status === "binding" ? "binding" : "pending" };
    }
    if (f.kind === "code-paste") {
      return { status: f.result ? f.result.status : "pending" };
    }
    if (f.kind === "device-poll") {
      if (now() - f.data.lastPoll < f.data.intervalMs) {
        return { status: "pending", retryAfterMs: f.data.intervalMs };
      }
      f.data.lastPoll = now();
      const oc = f.data.oauth;
      const form = new URLSearchParams({
        grant_type: "urn:ietf:params:oauth:grant-type:device_code",
        device_code: f.data.deviceCode,
        client_id: oc.clientId,
      });
      if (oc.clientSecret) form.set("client_secret", oc.clientSecret);
      if (f.data.verifier) form.set("code_verifier", f.data.verifier);

      const r = await upstreamRequest(oc.tokenUrl, {
        method: "POST",
        headers: {
          "content-type": "application/x-www-form-urlencoded",
          accept: "application/json",
        },
        body: form.toString(),
        proxy: f.data.proxy,
        timeoutMs: 20_000,
      });
      const d = r.data || {};
      if (d.error === "authorization_pending") return { status: "pending", intervalMs: f.data.intervalMs };
      if (d.error === "slow_down") {
        f.data.intervalMs += 5000;
        return { status: "pending", intervalMs: f.data.intervalMs };
      }
      if (d.error === "expired_token" || d.error === "access_denied") {
        return finishFlow(f, { status: d.error === "expired_token" ? "expired" : "failed", error: d.error_description || d.error });
      }
      if (d.error || !d.access_token) {
        return finishFlow(f, { status: "failed", error: d.error_description || d.error || `HTTP ${r.status}` });
      }
      const expiresIn = Number(d.expires_in) || 0;
      const { email, label } = await resolveOAuthLabel(
        f.provider,
        d.access_token,
        oc.userinfoUrl,
        d.id_token,
        f.data.proxy,
      );
      const acc = registerAccount(f.provider, {
        label: f.data.label || label,
        type: "oauth",
        access: d.access_token,
        proxy: f.data.proxy || null,
        fields: {
          refresh: d.refresh_token || "",
          tokenType: d.token_type || "Bearer",
          scope: d.scope || oc.scope || "",
          email,
          expiresAt: expiresIn > 0 ? now() + expiresIn * 1000 : 0,
          tokenUrl: oc.tokenUrl,
          clientId: oc.clientId,
          clientSecret: oc.clientSecret || "",
        },
      });
      return finishFlow(f, { status: "done", account: maskAccount(acc) });
    }
    return { status: "pending" };
  }

  async function submitAuthCode(flowId, rawCode) {
    pruneFlows();
    const f = flows.get(flowId);
    if (!f) return null;
    if (f.kind === "loopback") {
      const result = await exchangeOAuthCode(f, rawCode);
      if (result.status === "done") return finishFlow(f, result);
      return result;
    }
    if (f.kind === "code-paste") {
      const token = String(rawCode || "").trim();
      if (!token) return { status: "failed", error: "token cannot be empty" };
      const acc = registerAccount(f.provider, {
        label: f.data.label || f.provider,
        type: "token",
        access: token,
        proxy: f.data.proxy || null,
      });
      return finishFlow(f, { status: "done", account: maskAccount(acc) });
    }
    return { status: "failed", error: `flow kind ${f.kind} does not accept manual codes` };
  }

  // -------------------------------------------------------------------------
  // Routing, account selection & OpenAI <-> Anthropic translation
  // -------------------------------------------------------------------------

  function credentialsFor(pid) {
    const p = cfg.providers[pid];
    if (!p || p.enabled === false) return [];
    const list = [];
    for (const acc of p.accounts || []) {
      if (acc.enabled !== false && acc.access) list.push({ kind: "account", account: acc });
    }
    for (const key of p.keys || []) {
      if (key) {
        const keyId = `key_${crypto.createHash("sha256").update(key).digest("hex").slice(0, 8)}`;
        list.push({
          kind: "key",
          account: { id: keyId, label: `key:${redactSecret(key)}`, type: "key", access: key, fields: {}, proxy: null, enabled: true },
        });
      }
    }
    return list;
  }

  function pickCredentialsOrder(pid) {
    const all = credentialsFor(pid);
    if (!all.length) return [];
    const t = now();
    const ready = all.filter((c) => healthOf(c.account.id).cooldownUntil <= t);
    if (!ready.length) return [];
    const cur = (cursors.get(pid) || 0) % ready.length;
    cursors.set(pid, cur + 1);
    return [...ready.slice(cur), ...ready.slice(0, cur)];
  }

  function routeModel(modelStr) {
    const s = String(modelStr || "").trim();
    if (!s) return [];
    const slash = s.indexOf("/");
    if (slash > 0) {
      const pid = s.slice(0, slash);
      const model = s.slice(slash + 1);
      if (cfg.providers[pid] && cfg.providers[pid].enabled !== false) {
        return [{ pid, model }];
      }
    }
    if (cfg.groups[s]) {
      const targets = [];
      for (const pid of cfg.groups[s].targets || []) {
        const p = cfg.providers[pid];
        if (!p || p.enabled === false) continue;
        const models = p.models || [];
        const chosen = models.includes(s) ? s : models[0];
        if (chosen) targets.push({ pid, model: chosen });
      }
      return targets;
    }
    const bare = [];
    for (const [pid, p] of Object.entries(cfg.providers)) {
      if (p.enabled === false) continue;
      if ((p.models || []).includes(s)) bare.push({ pid, model: s });
    }
    if (bare.length) return bare;
    if (s !== "auto" && cfg.groups.auto) return routeModel("auto");
    return [];
  }

  function flattenContent(content) {
    if (typeof content === "string") return content;
    if (!Array.isArray(content)) return "";
    return content
      .map((part) => {
        if (typeof part === "string") return part;
        if (part?.type === "text" && typeof part.text === "string") return part.text;
        return "";
      })
      .join("");
  }

  function openAiToAnthropicRequest(body, model) {
    const systemParts = [];
    const messages = [];
    for (const m of body.messages || []) {
      if (m.role === "system" || m.role === "developer") {
        const txt = flattenContent(m.content);
        if (txt) systemParts.push(txt);
      } else if (m.role === "user" || m.role === "assistant") {
        messages.push({ role: m.role, content: m.content ?? "" });
      }
    }
    const payload = {
      model,
      max_tokens: Number(body.max_completion_tokens || body.max_tokens) || 4096,
      messages,
      stream: Boolean(body.stream),
    };
    if (systemParts.length) payload.system = systemParts.join("\n\n");
    if (typeof body.temperature === "number") payload.temperature = body.temperature;
    if (typeof body.top_p === "number") payload.top_p = body.top_p;
    if (Array.isArray(body.stop) && body.stop.length) payload.stop_sequences = body.stop;
    return payload;
  }

  function anthropicToOpenAiResponse(data, model) {
    const blocks = Array.isArray(data?.content) ? data.content : [];
    const text = blocks.filter((b) => b?.type === "text").map((b) => b.text || "").join("");
    const reasoning = blocks.filter((b) => b?.type === "thinking").map((b) => b.thinking || "").join("");
    const finish =
      data?.stop_reason === "max_tokens"
        ? "length"
        : data?.stop_reason === "tool_use"
          ? "tool_calls"
          : "stop";
    const message = { role: "assistant", content: text };
    if (reasoning) message.reasoning_content = reasoning;
    return {
      id: data?.id || `chatcmpl_${crypto.randomBytes(8).toString("hex")}`,
      object: "chat.completion",
      created: Math.floor(now() / 1000),
      model,
      choices: [{ index: 0, message, finish_reason: finish }],
      usage: {
        prompt_tokens: data?.usage?.input_tokens || 0,
        completion_tokens: data?.usage?.output_tokens || 0,
        total_tokens: (data?.usage?.input_tokens || 0) + (data?.usage?.output_tokens || 0),
      },
    };
  }

  function anthropicInboundToOpenAiRequest(body) {
    const messages = [];
    if (typeof body.system === "string" && body.system) {
      messages.push({ role: "system", content: body.system });
    } else if (Array.isArray(body.system)) {
      const txt = body.system.map((b) => (typeof b?.text === "string" ? b.text : "")).join("\n\n");
      if (txt) messages.push({ role: "system", content: txt });
    }
    for (const m of body.messages || []) {
      messages.push({ role: m.role, content: flattenContent(m.content) });
    }
    return {
      model: body.model,
      messages,
      max_tokens: body.max_tokens || 4096,
      temperature: body.temperature,
      top_p: body.top_p,
      stream: Boolean(body.stream),
      ...(Array.isArray(body.stop_sequences) ? { stop: body.stop_sequences } : {}),
    };
  }

  function openAiToAnthropicResponse(data, model) {
    const choice = data?.choices?.[0] || {};
    const text = choice?.message?.content ?? "";
    const stopReason =
      choice?.finish_reason === "length"
        ? "max_tokens"
        : choice?.finish_reason === "tool_calls"
          ? "tool_use"
          : "end_turn";
    return {
      id: data?.id || `msg_${crypto.randomBytes(8).toString("hex")}`,
      type: "message",
      role: "assistant",
      model,
      content: [{ type: "text", text }],
      stop_reason: stopReason,
      stop_sequence: null,
      usage: {
        input_tokens: data?.usage?.prompt_tokens || 0,
        output_tokens: data?.usage?.completion_tokens || 0,
      },
    };
  }

  async function maybeRefreshBeforeCall(pid, cred) {
    if (cred.kind !== "account") return;
    const acc = cred.account;
    const exp = Number(acc.fields?.expiresAt) || 0;
    if (acc.fields?.refresh && exp > 0 && exp < now() + REFRESH_MARGIN_MS) {
      try {
        await refreshOAuthAccount(pid, acc);
      } catch {
        // Proceed with existing token; 401 handler below will mark cooldown.
      }
    }
  }

  async function dispatchOpenAiChat(pid, cred, model, body, res, inboundMode) {
    const p = cfg.providers[pid];
    const base = String(p.baseUrl || "").replace(/\/+$/, "");
    await maybeRefreshBeforeCall(pid, cred);
    const acc = cred.account;
    const wantStream = Boolean(body.stream);
    const extraHeaders = sanitizeHeaders(p.headers);

    if (p.lane === "anthropic") {
      const headers = {
        "content-type": "application/json",
        accept: wantStream ? "text/event-stream" : "application/json",
        "anthropic-version": BUILTIN_PROVIDERS[pid]?.anthropicVersion || "2023-06-01",
        ...extraHeaders,
      };
      if (p.authScheme === "bearer" || acc.type === "oauth") {
        headers.authorization = `Bearer ${acc.access}`;
      } else {
        headers["x-api-key"] = acc.access;
      }
      const wire = openAiToAnthropicRequest(body, model);
      const r = await upstreamRequest(`${base}/v1/messages`, {
        method: "POST",
        headers,
        body: JSON.stringify(wire),
        proxy: acc.proxy || null,
        stream: wantStream,
      });
      if (r.status !== 200) {
        let errText = r.text || "";
        if (wantStream && r.stream) {
          const chunks = [];
          for await (const c of r.stream) chunks.push(c);
          errText = Buffer.concat(chunks).toString("utf8");
        }
        return { ok: false, status: r.status, error: errText };
      }
      markSuccess(acc.id);
      if (inboundMode === "anthropic") {
        if (wantStream) {
          res.writeHead(200, { "content-type": "text/event-stream; charset=utf-8", "cache-control": "no-cache" });
          r.stream.pipe(res);
          return { ok: true };
        }
        sendJson(res, 200, r.data || {});
        return { ok: true };
      }
      if (!wantStream) {
        sendJson(res, 200, anthropicToOpenAiResponse(r.data, `${pid}/${model}`));
        return { ok: true };
      }
      // Translate Anthropic SSE -> OpenAI SSE
      res.writeHead(200, { "content-type": "text/event-stream; charset=utf-8", "cache-control": "no-cache" });
      const cid = `chatcmpl_${crypto.randomBytes(8).toString("hex")}`;
      const created = Math.floor(now() / 1000);
      let buf = "";
      const stallTimer = setInterval(() => {
        if (res.writableEnded) clearInterval(stallTimer);
      }, STREAM_STALL_MS);
      try {
        for await (const chunk of r.stream) {
          buf += chunk.toString("utf8");
          let nl;
          while ((nl = buf.indexOf("\n")) !== -1) {
            const line = buf.slice(0, nl).trim();
            buf = buf.slice(nl + 1);
            if (!line.startsWith("data:")) continue;
            const ev = safeJson(line.slice(5).trim());
            if (!ev) continue;
            if (ev.type === "content_block_delta" && ev.delta?.type === "text_delta") {
              res.write(
                `data: ${JSON.stringify({
                  id: cid,
                  object: "chat.completion.chunk",
                  created,
                  model: `${pid}/${model}`,
                  choices: [{ index: 0, delta: { content: ev.delta.text || "" }, finish_reason: null }],
                })}\n\n`,
              );
            } else if (ev.type === "content_block_delta" && ev.delta?.type === "thinking_delta") {
              res.write(
                `data: ${JSON.stringify({
                  id: cid,
                  object: "chat.completion.chunk",
                  created,
                  model: `${pid}/${model}`,
                  choices: [{ index: 0, delta: { reasoning_content: ev.delta.thinking || "" }, finish_reason: null }],
                })}\n\n`,
              );
            } else if (ev.type === "message_stop") {
              res.write(
                `data: ${JSON.stringify({
                  id: cid,
                  object: "chat.completion.chunk",
                  created,
                  model: `${pid}/${model}`,
                  choices: [{ index: 0, delta: {}, finish_reason: "stop" }],
                })}\n\n`,
              );
            }
          }
        }
        res.write("data: [DONE]\n\n");
        res.end();
      } finally {
        clearInterval(stallTimer);
      }
      return { ok: true };
    }

    // OpenAI-compatible lane
    const headers = {
      "content-type": "application/json",
      accept: wantStream ? "text/event-stream" : "application/json",
      ...extraHeaders,
    };
    if (p.authScheme === "x-api-key") {
      headers["x-api-key"] = acc.access;
    } else {
      headers.authorization = `Bearer ${acc.access}`;
    }
    const wire = { ...body, model };
    const r = await upstreamRequest(`${base}/chat/completions`, {
      method: "POST",
      headers,
      body: JSON.stringify(wire),
      proxy: acc.proxy || null,
      stream: wantStream,
    });
    if (r.status !== 200) {
      let errText = r.text || "";
      if (wantStream && r.stream) {
        const chunks = [];
        for await (const c of r.stream) chunks.push(c);
        errText = Buffer.concat(chunks).toString("utf8");
      }
      return { ok: false, status: r.status, error: errText };
    }
    markSuccess(acc.id);
    if (inboundMode === "anthropic") {
      if (!wantStream) {
        sendJson(res, 200, openAiToAnthropicResponse(r.data, `${pid}/${model}`));
        return { ok: true };
      }
      // Translate OpenAI SSE -> Anthropic SSE
      res.writeHead(200, { "content-type": "text/event-stream; charset=utf-8", "cache-control": "no-cache" });
      const msgId = `msg_${crypto.randomBytes(8).toString("hex")}`;
      res.write(
        `event: message_start\ndata: ${JSON.stringify({
          type: "message_start",
          message: { id: msgId, type: "message", role: "assistant", model: `${pid}/${model}`, content: [], stop_reason: null, usage: { input_tokens: 0, output_tokens: 0 } },
        })}\n\n`,
      );
      res.write(`event: content_block_start\ndata: ${JSON.stringify({ type: "content_block_start", index: 0, content_block: { type: "text", text: "" } })}\n\n`);
      let buf = "";
      for await (const chunk of r.stream) {
        buf += chunk.toString("utf8");
        let nl;
        while ((nl = buf.indexOf("\n")) !== -1) {
          const line = buf.slice(0, nl).trim();
          buf = buf.slice(nl + 1);
          if (!line.startsWith("data:")) continue;
          const payload = line.slice(5).trim();
          if (payload === "[DONE]") continue;
          const ev = safeJson(payload);
          const delta = ev?.choices?.[0]?.delta?.content;
          if (typeof delta === "string" && delta) {
            res.write(
              `event: content_block_delta\ndata: ${JSON.stringify({
                type: "content_block_delta",
                index: 0,
                delta: { type: "text_delta", text: delta },
              })}\n\n`,
            );
          }
        }
      }
      res.write(`event: content_block_stop\ndata: ${JSON.stringify({ type: "content_block_stop", index: 0 })}\n\n`);
      res.write(`event: message_delta\ndata: ${JSON.stringify({ type: "message_delta", delta: { stop_reason: "end_turn" }, usage: { output_tokens: 0 } })}\n\n`);
      res.write(`event: message_stop\ndata: ${JSON.stringify({ type: "message_stop" })}\n\n`);
      res.end();
      return { ok: true };
    }
    if (wantStream) {
      res.writeHead(200, { "content-type": "text/event-stream; charset=utf-8", "cache-control": "no-cache" });
      r.stream.pipe(res);
      return { ok: true };
    }
    sendJson(res, 200, r.data || {});
    return { ok: true };
  }

  async function handleRoutedCompletion(req, res, body, inboundMode) {
    const requested = String(body?.model || "auto").trim();
    const candidates = routeModel(requested);
    if (!candidates.length) {
      return sendJson(res, 404, { error: { message: `No enabled provider matched model '${requested}'`, type: "invalid_request_error" } });
    }
    let lastStatus = 503;
    let lastError = "No active accounts or API keys available (all missing or cooling down)";
    for (const { pid, model } of candidates) {
      const creds = pickCredentialsOrder(pid);
      for (const cred of creds) {
        try {
          const out = await dispatchOpenAiChat(pid, cred, model, body, res, inboundMode);
          if (out.ok) return;
          lastStatus = out.status || 502;
          lastError = maskTextPrivacy(String(out.error || `HTTP ${lastStatus}`).slice(0, 300), cfg.privacy);
          markFailure(cred.account.id, lastStatus, lastError);
        } catch (err) {
          lastStatus = 502;
          lastError = maskTextPrivacy(err?.message || String(err), cfg.privacy);
          markFailure(cred.account.id, 502, lastError);
        }
      }
    }
    sendJson(res, lastStatus, { error: { message: lastError, type: "upstream_error" } });
  }

  async function fetchLiveModels(pid) {
    const p = cfg.providers[pid];
    if (!p?.modelsLive || p.enabled === false) return [];
    const cached = liveModelsCache.get(pid);
    if (cached && now() - cached.at < 5 * 60_000) return cached.models;
    const creds = credentialsFor(pid);
    const headers = { accept: "application/json", ...sanitizeHeaders(p.headers) };
    if (creds.length) headers.authorization = `Bearer ${creds[0].account.access}`;
    try {
      const r = await upstreamRequest(`${String(p.baseUrl).replace(/\/+$/, "")}/models`, {
        method: "GET",
        headers,
        timeoutMs: 8000,
      });
      const list = Array.isArray(r.data?.data)
        ? r.data.data.map((m) => String(m?.id || "")).filter(Boolean).slice(0, 80)
        : [];
      liveModelsCache.set(pid, { at: now(), models: list });
      return list;
    } catch {
      return cached?.models || [];
    }
  }

  function listCatalogModelIds() {
    const ids = [];
    for (const gid of Object.keys(cfg.groups || {})) {
      ids.push({ id: gid, owned_by: "allin-group" });
    }
    for (const [pid, p] of Object.entries(cfg.providers)) {
      if (p.enabled === false) continue;
      const seen = new Set();
      for (const m of p.models || []) {
        if (!seen.has(m)) {
          seen.add(m);
          ids.push({ id: `${pid}/${m}`, owned_by: pid });
        }
      }
      const live = liveModelsCache.get(pid)?.models || [];
      for (const m of live) {
        if (!seen.has(m)) {
          seen.add(m);
          ids.push({ id: `${pid}/${m}`, owned_by: pid });
        }
      }
    }
    return ids;
  }

  function adminState() {
    const providers = {};
    for (const [id, p] of Object.entries(cfg.providers)) {
      providers[id] = {
        id,
        name: p.name,
        lane: p.lane,
        enabled: p.enabled !== false,
        custom: Boolean(p.custom),
        baseUrl: p.baseUrl,
        authScheme: p.authScheme,
        authFlow: p.authFlow,
        loginUrl: p.loginUrl || "",
        models: [...(p.models || [])],
        modelsLive: Boolean(p.modelsLive),
        keyProvider: p.keyProvider !== false,
        headers: p.headers || {},
        oauthConfig: maskOAuthConfig(p.oauthConfig),
        accounts: (p.accounts || []).map(maskAccount),
        keys: (p.keys || []).map(redactSecret),
        notes: p.notes || "",
      };
    }
    return {
      version: VERSION,
      host,
      port: boundPort,
      enabled: cfg.enabled !== false,
      providers,
      groups: cfg.groups,
      proxies: (cfg.proxies || []).map((px) => ({
        id: px.id,
        url: redactProxyUrl(px.url),
      })),
      guard: cfg.guard,
      privacy: cfg.privacy,
      models: listCatalogModelIds().length,
    };
  }

  // -------------------------------------------------------------------------
  // HTTP helpers & router
  // -------------------------------------------------------------------------

  function sendJson(res, status, data) {
    if (res.headersSent) return;
    const wire = JSON.stringify(data);
    res.writeHead(status, {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
    });
    res.end(wire);
  }

  function readJsonBody(req) {
    const limit = Math.max(1024, Number(cfg.guard?.maxBodyBytes) || MAX_BODY_BYTES);
    return new Promise((resolve, reject) => {
      const chunks = [];
      let total = 0;
      req.on("data", (chunk) => {
        total += chunk.length;
        if (total > limit) {
          reject(Object.assign(new Error(`payload exceeds ${limit} bytes`), { status: 413 }));
          req.destroy();
          return;
        }
        chunks.push(chunk);
      });
      req.on("end", () => {
        const text = Buffer.concat(chunks).toString("utf8").trim();
        if (!text) return resolve({});
        const parsed = safeJson(text);
        if (parsed === null) {
          return reject(Object.assign(new Error("invalid JSON body"), { status: 400 }));
        }
        resolve(parsed);
      });
      req.on("error", reject);
    });
  }

  async function handleRequest(req, res) {
    const method = (req.method || "GET").toUpperCase();
    const u = new URL(req.url || "/", `http://${host}:${boundPort}`);
    const pathname = u.pathname;

    if (method === "GET" && pathname === "/health") {
      return sendJson(res, 200, { ok: true, version: VERSION, port: boundPort, enabled: cfg.enabled !== false });
    }

    // All /admin/* and /v1/* routes require the gateway Bearer key
    const authOk =
      timingSafeBearerMatch(req.headers.authorization || "", cfg.server.authKey) ||
      (pathname.startsWith("/v1/messages") &&
        typeof req.headers["x-api-key"] === "string" &&
        timingSafeBearerMatch(`Bearer ${req.headers["x-api-key"]}`, cfg.server.authKey));

    if (!authOk) {
      return sendJson(res, 401, { error: { message: "Unauthorized", type: "authentication_error" } });
    }

    try {
      // ----- Inbound LLM API -----
      if (method === "GET" && pathname === "/v1/models") {
        if (u.searchParams.get("live") === "1") {
          await Promise.all(Object.keys(cfg.providers).map(fetchLiveModels));
        }
        const created = Math.floor(now() / 1000);
        return sendJson(res, 200, {
          object: "list",
          data: listCatalogModelIds().map((m) => ({
            id: m.id,
            object: "model",
            created,
            owned_by: m.owned_by,
          })),
        });
      }

      if (method === "POST" && pathname === "/v1/chat/completions") {
        const body = await readJsonBody(req);
        return await handleRoutedCompletion(req, res, body, "openai");
      }

      if (method === "POST" && pathname === "/v1/messages") {
        const body = await readJsonBody(req);
        const mapped = anthropicInboundToOpenAiRequest(body);
        return await handleRoutedCompletion(req, res, mapped, "anthropic");
      }

      // ----- Admin API -----
      if (method === "GET" && pathname === "/admin/state") {
        return sendJson(res, 200, adminState());
      }

      if (method === "GET" && pathname === "/admin/models") {
        return sendJson(res, 200, { models: listCatalogModelIds() });
      }

      if (method === "POST" && pathname === "/admin/enabled") {
        const body = await readJsonBody(req);
        cfg.enabled = body.enabled !== false;
        saveConfig();
        if (!cfg.enabled) {
          writeState({ stoppedAt: new Date().toISOString() });
          sendJson(res, 200, { ok: true, enabled: false });
          if (onStop) setTimeout(() => onStop(), 60);
          return;
        }
        writeState();
        return sendJson(res, 200, { ok: true, enabled: true });
      }

      if (method === "GET" && pathname === "/admin/providers") {
        return sendJson(res, 200, { providers: adminState().providers });
      }

      if (method === "POST" && pathname === "/admin/providers") {
        const body = await readJsonBody(req);
        const id = String(body.id || "").trim().toLowerCase();
        if (!PROVIDER_ID_RE.test(id)) {
          return sendJson(res, 400, { error: "invalid provider id (lowercase alphanumeric, _, -)" });
        }
        if (cfg.providers[id]) {
          return sendJson(res, 409, { error: `provider '${id}' already exists` });
        }
        const baseUrl = String(body.baseUrl || "").trim().replace(/\/+$/, "");
        if (!isValidHttpUrl(baseUrl)) {
          return sendJson(res, 400, { error: "invalid baseUrl (must be http or https)" });
        }
        const models = Array.isArray(body.models)
          ? body.models.map((m) => String(m || "").trim()).filter(Boolean)
          : [];
        cfg.providers[id] = {
          enabled: body.enabled !== false,
          custom: true,
          name: String(body.name || id).trim().slice(0, 80),
          lane: body.lane === "anthropic" ? "anthropic" : "openai",
          baseUrl,
          authScheme: body.authScheme === "x-api-key" ? "x-api-key" : "bearer",
          authFlow: ["oauth-pkce", "oauth-device", "manual-token"].includes(body.authFlow)
            ? body.authFlow
            : "manual-token",
          loginUrl: isValidHttpUrl(body.loginUrl) ? String(body.loginUrl).trim() : "",
          keyProvider: true,
          modelsLive: Boolean(body.modelsLive),
          models: models.length ? models : ["default"],
          headers: sanitizeHeaders(body.headers),
          oauthConfig: body.oauthConfig && typeof body.oauthConfig === "object" ? body.oauthConfig : null,
          accounts: [],
          keys: [],
          notes: String(body.notes || "").slice(0, 200),
        };
        saveConfig();
        return sendJson(res, 201, { ok: true, provider: adminState().providers[id] });
      }

      const provMatch = pathname.match(/^\/admin\/providers\/([^/]+)$/);
      if (provMatch) {
        const pid = decodeURIComponent(provMatch[1]);
        const p = cfg.providers[pid];
        if (!p) return sendJson(res, 404, { error: "provider not found" });
        if (method === "PATCH") {
          const body = await readJsonBody(req);
          if (typeof body.enabled === "boolean") p.enabled = body.enabled;
          if (typeof body.name === "string" && body.name.trim()) p.name = body.name.trim().slice(0, 80);
          if (typeof body.baseUrl === "string" && body.baseUrl.trim()) {
            const url = body.baseUrl.trim().replace(/\/+$/, "");
            if (!isValidHttpUrl(url)) return sendJson(res, 400, { error: "invalid baseUrl" });
            p.baseUrl = url;
          }
          if (Array.isArray(body.models)) {
            const clean = body.models.map((m) => String(m || "").trim()).filter(Boolean);
            if (clean.length) p.models = clean;
          }
          if (body.headers && typeof body.headers === "object") {
            p.headers = sanitizeHeaders(body.headers);
          }
          if (typeof body.notes === "string") p.notes = body.notes.slice(0, 200);
          if (body.oauthConfig !== undefined) {
            if (body.oauthConfig === null) {
              p.oauthConfig = null;
            } else if (typeof body.oauthConfig === "object") {
              const prev = p.oauthConfig || {};
              const next = { ...prev, ...body.oauthConfig };
              // Preserve stored clientSecret when the caller leaves it blank
              if (body.oauthConfig.clientSecret === undefined || body.oauthConfig.clientSecret === "") {
                next.clientSecret = prev.clientSecret || "";
              }
              if (body.oauthConfig.clearClientSecret === true) {
                next.clientSecret = "";
              }
              delete next.clearClientSecret;
              p.oauthConfig = next;
            }
          }
          saveConfig();
          return sendJson(res, 200, { ok: true, provider: adminState().providers[pid] });
        }
        if (method === "DELETE") {
          if (!p.custom) return sendJson(res, 400, { error: "cannot delete built-in provider; disable it instead" });
          delete cfg.providers[pid];
          saveConfig();
          return sendJson(res, 200, { ok: true });
        }
      }

      if (method === "POST" && pathname === "/admin/accounts") {
        const body = await readJsonBody(req);
        const pid = String(body.provider || "").trim();
        if (!cfg.providers[pid]) return sendJson(res, 404, { error: "provider not found" });
        const acc = registerAccount(pid, {
          label: body.label,
          type: body.type || "token",
          access: body.access,
          proxy: body.proxy || null,
          fields: body.fields || {},
          enabled: body.enabled !== false,
        });
        return sendJson(res, 201, { ok: true, account: maskAccount(acc) });
      }

      const accReset = pathname.match(/^\/admin\/accounts\/([^/]+)\/reset-cooldown$/);
      if (accReset && method === "POST") {
        const id = decodeURIComponent(accReset[1]);
        const found = findAccount(id);
        if (!found) return sendJson(res, 404, { error: "account not found" });
        markSuccess(id);
        return sendJson(res, 200, { ok: true, account: maskAccount(found.account) });
      }

      const accMatch = pathname.match(/^\/admin\/accounts\/([^/]+)$/);
      if (accMatch) {
        const id = decodeURIComponent(accMatch[1]);
        const found = findAccount(id);
        if (!found) return sendJson(res, 404, { error: "account not found" });
        if (method === "PATCH") {
          const body = await readJsonBody(req);
          if (typeof body.enabled === "boolean") found.account.enabled = body.enabled;
          if (typeof body.label === "string" && body.label.trim()) {
            found.account.label = body.label.trim().slice(0, 80);
          }
          if (body.proxy !== undefined) {
            if (!body.proxy) found.account.proxy = null;
            else if (isValidProxyUrl(body.proxy)) found.account.proxy = String(body.proxy).trim();
            else return sendJson(res, 400, { error: "invalid proxy url" });
          }
          saveConfig();
          return sendJson(res, 200, { ok: true, account: maskAccount(found.account) });
        }
        if (method === "DELETE") {
          found.provider.accounts.splice(found.index, 1);
          health.delete(id);
          saveConfig();
          return sendJson(res, 200, { ok: true });
        }
      }

      if (pathname === "/admin/keys" && method === "POST") {
        const body = await readJsonBody(req);
        const pid = String(body.provider || "").trim();
        const p = cfg.providers[pid];
        if (!p) return sendJson(res, 404, { error: "provider not found" });
        const rawList = Array.isArray(body.keys)
          ? body.keys
          : String(body.text || body.keys || "").split(/[\r\n,]+/);
        const existing = new Set(p.keys || []);
        let added = 0;
        for (const item of rawList) {
          const k = String(item || "").trim();
          if (k && !existing.has(k)) {
            existing.add(k);
            added++;
          }
        }
        p.keys = [...existing];
        saveConfig();
        return sendJson(res, 200, { ok: true, added, total: p.keys.length });
      }

      if (pathname === "/admin/keys" && method === "DELETE") {
        const body = await readJsonBody(req);
        const pid = String(body.provider || "").trim();
        const p = cfg.providers[pid];
        if (!p) return sendJson(res, 404, { error: "provider not found" });
        if (Number.isInteger(body.index) && body.index >= 0 && body.index < p.keys.length) {
          p.keys.splice(body.index, 1);
        } else if (body.clearAll === true) {
          p.keys = [];
        } else {
          return sendJson(res, 400, { error: "provide index or clearAll: true" });
        }
        saveConfig();
        return sendJson(res, 200, { ok: true, total: p.keys.length });
      }

      if (pathname === "/admin/groups" && method === "PUT") {
        const body = await readJsonBody(req);
        const incoming = body.groups && typeof body.groups === "object" ? body.groups : body;
        const clean = {};
        for (const [gid, g] of Object.entries(incoming || {})) {
          if (!GROUP_ID_RE.test(gid) || !g || typeof g !== "object") continue;
          const targets = Array.isArray(g.targets)
            ? g.targets.map((t) => String(t || "").trim()).filter((t) => Boolean(cfg.providers[t]))
            : [];
          clean[gid] = {
            display: String(g.display || gid).slice(0, 60),
            targets,
          };
        }
        cfg.groups = clean;
        saveConfig();
        return sendJson(res, 200, { ok: true, groups: cfg.groups });
      }

      const grpDel = pathname.match(/^\/admin\/groups\/([^/]+)$/);
      if (grpDel && method === "DELETE") {
        const gid = decodeURIComponent(grpDel[1]);
        delete cfg.groups[gid];
        saveConfig();
        return sendJson(res, 200, { ok: true, groups: cfg.groups });
      }

      if (pathname === "/admin/proxies" && method === "GET") {
        return sendJson(res, 200, {
          proxies: cfg.proxies.map((px) => ({ id: px.id, url: redactProxyUrl(px.url) })),
        });
      }

      if (pathname === "/admin/proxies" && method === "POST") {
        const body = await readJsonBody(req);
        const rawList = Array.isArray(body.proxies)
          ? body.proxies
          : String(body.text || body.url || "").split(/[\r\n]+/);
        const existing = new Set(cfg.proxies.map((px) => px.url));
        let added = 0;
        let skipped = 0;
        for (const raw of rawList) {
          const line = String(raw || "").trim();
          if (!line || line.startsWith("#")) continue;
          if (!isValidProxyUrl(line) || existing.has(line)) {
            skipped++;
            continue;
          }
          existing.add(line);
          cfg.proxies.push({ id: uid("px"), url: line });
          added++;
        }
        saveConfig();
        return sendJson(res, 200, { ok: true, added, skipped, total: cfg.proxies.length });
      }

      if (pathname === "/admin/proxies/assign" && method === "POST") {
        if (!cfg.proxies.length) {
          return sendJson(res, 400, { error: "proxy pool is empty" });
        }
        let assigned = 0;
        for (const p of Object.values(cfg.providers)) {
          for (const acc of p.accounts || []) {
            acc.proxy = cfg.proxies[assigned % cfg.proxies.length].url;
            assigned++;
          }
        }
        saveConfig();
        return sendJson(res, 200, { ok: true, assigned });
      }

      const pxTest = pathname.match(/^\/admin\/proxies\/([^/]+)\/test$/);
      if (pxTest && method === "POST") {
        const id = decodeURIComponent(pxTest[1]);
        const px = cfg.proxies.find((item) => item.id === id);
        if (!px) return sendJson(res, 404, { error: "proxy not found" });
        const body = await readJsonBody(req);
        const targetHost = String(body.host || "api.github.com").trim();
        const targetPort = Number(body.port) || 443;
        const started = now();
        try {
          const sock = await openProxySocket(px.url, targetHost, targetPort, 10_000);
          sock.destroy();
          return sendJson(res, 200, { ok: true, latencyMs: now() - started });
        } catch (err) {
          return sendJson(res, 200, {
            ok: false,
            latencyMs: now() - started,
            error: maskTextPrivacy(err?.message || String(err), cfg.privacy),
          });
        }
      }

      const pxDel = pathname.match(/^\/admin\/proxies\/([^/]+)$/);
      if (pxDel && method === "DELETE") {
        const id = decodeURIComponent(pxDel[1]);
        const idx = cfg.proxies.findIndex((item) => item.id === id);
        if (idx === -1) return sendJson(res, 404, { error: "proxy not found" });
        const [removed] = cfg.proxies.splice(idx, 1);
        for (const p of Object.values(cfg.providers)) {
          for (const acc of p.accounts || []) {
            if (acc.proxy === removed.url) acc.proxy = null;
          }
        }
        saveConfig();
        return sendJson(res, 200, { ok: true });
      }

      if (pathname === "/admin/config" && method === "PATCH") {
        const body = await readJsonBody(req);
        if (body.guard && typeof body.guard === "object") {
          if (typeof body.guard.enabled === "boolean") cfg.guard.enabled = body.guard.enabled;
          if (Number(body.guard.maxBodyBytes) >= 4096) {
            cfg.guard.maxBodyBytes = Math.min(Number(body.guard.maxBodyBytes), 128 * 1024 * 1024);
          }
          if (Number(body.guard.requestTimeoutSeconds) >= 5) {
            cfg.guard.requestTimeoutSeconds = Math.min(Number(body.guard.requestTimeoutSeconds), 900);
          }
          if (Number(body.guard.connectTimeoutSeconds) >= 2) {
            cfg.guard.connectTimeoutSeconds = Math.min(Number(body.guard.connectTimeoutSeconds), 120);
          }
        }
        if (body.privacy && typeof body.privacy === "object") {
          for (const key of ["enabled", "maskApiKeys", "maskEmails", "maskPhones", "maskPasswords"]) {
            if (typeof body.privacy[key] === "boolean") cfg.privacy[key] = body.privacy[key];
          }
        }
        saveConfig();
        return sendJson(res, 200, { ok: true, guard: cfg.guard, privacy: cfg.privacy });
      }

      // ----- Admin Auth Flows -----
      if (pathname === "/admin/auth/start" && method === "POST") {
        const body = await readJsonBody(req);
        const info = await startAuthFlow(body);
        return sendJson(res, 200, info);
      }

      if (pathname === "/admin/auth/poll" && method === "POST") {
        const body = await readJsonBody(req);
        const out = await pollAuthFlow(String(body.flowId || ""));
        if (!out) return sendJson(res, 404, { error: "auth flow not found or expired" });
        return sendJson(res, 200, out);
      }

      if (pathname === "/admin/auth/code" && method === "POST") {
        const body = await readJsonBody(req);
        const out = await submitAuthCode(String(body.flowId || ""), body.code);
        if (!out) return sendJson(res, 404, { error: "auth flow not found or expired" });
        return sendJson(res, 200, out);
      }

      if (pathname === "/admin/auth/cancel" && method === "POST") {
        const body = await readJsonBody(req);
        const fid = String(body.flowId || "");
        const f = flows.get(fid);
        if (f) finishFlow(f, { status: "cancelled" });
        return sendJson(res, 200, { ok: true });
      }

      if (pathname === "/admin/auth/refresh" && method === "POST") {
        const body = await readJsonBody(req);
        const found = findAccount(String(body.accountId || ""));
        if (!found) return sendJson(res, 404, { error: "account not found" });
        await refreshOAuthAccount(found.pid, found.account);
        return sendJson(res, 200, { ok: true, account: maskAccount(found.account) });
      }

      return sendJson(res, 404, { error: "not found" });
    } catch (err) {
      const status = Number(err?.status) || 400;
      const msg = maskTextPrivacy(err?.message || String(err), cfg.privacy);
      return sendJson(res, status, { error: msg });
    }
  }

  async function start() {
    loadConfig();
    server = http.createServer((req, res) => {
      handleRequest(req, res).catch((err) => {
        sendJson(res, 500, { error: maskTextPrivacy(err?.message || String(err), cfg.privacy) });
      });
    });
    const listenPort = forcedPort !== null ? forcedPort : Number(cfg.server.port) || DEFAULT_PORT;
    await new Promise((resolve, reject) => {
      server.once("error", reject);
      server.listen(listenPort, host, () => {
        boundPort = server.address().port;
        writeState();
        resolve();
      });
    });
    return { host, port: boundPort, authKey: cfg.server.authKey };
  }

  async function stop() {
    for (const f of flows.values()) cleanupFlow(f);
    flows.clear();
    if (server) {
      await new Promise((resolve) => server.close(() => resolve()));
      server = null;
    }
    writeState({ stoppedAt: new Date().toISOString() });
  }

  return { start, stop, getConfig: () => cfg, getPort: () => boundPort };
}

// ---------------------------------------------------------------------------
// Standalone entrypoint
// ---------------------------------------------------------------------------

const isMain = process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1];
if (isMain) {
  const gw = createGatewayInstance({
    onStop: async () => {
      await gw.stop();
      process.exit(0);
    },
  });
  gw.start()
    .then(({ host, port }) => {
      process.stdout.write(`haizhu-allin-gw v${VERSION} listening on http://${host}:${port}\n`);
    })
    .catch((err) => {
      if (err?.code === "EADDRINUSE") {
        process.stdout.write(`haizhu-allin-gw already running on port (EADDRINUSE); exiting\n`);
        process.exit(0);
      }
      process.stderr.write(`haizhu-allin-gw failed to start: ${err?.message || err}\n`);
      process.exit(1);
    });
  for (const sig of ["SIGINT", "SIGTERM"]) {
    process.on(sig, () => {
      gw.stop().finally(() => process.exit(0));
    });
  }
}
