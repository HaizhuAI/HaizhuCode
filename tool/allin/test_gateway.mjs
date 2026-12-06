import test from "node:test";
import assert from "node:assert/strict";
import http from "node:http";
import crypto from "node:crypto";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import {
  createGatewayInstance,
  redactSecret,
  redactProxyUrl,
  maskTextPrivacy,
} from "./haizhu-allin-gw.mjs";

function startMockServer(handler) {
  return new Promise((resolve) => {
    const srv = http.createServer(async (req, res) => {
      const chunks = [];
      for await (const c of req) chunks.push(c);
      const bodyText = Buffer.concat(chunks).toString("utf8");
      await handler(req, res, bodyText);
    });
    srv.listen(0, "127.0.0.1", () => {
      const port = srv.address().port;
      resolve({
        url: `http://127.0.0.1:${port}`,
        close: () => new Promise((r) => srv.close(() => r())),
      });
    });
  });
}

async function api(baseUrl, authKey, method, path, body) {
  const headers = {};
  if (authKey) headers.authorization = `Bearer ${authKey}`;
  if (body !== undefined) headers["content-type"] = "application/json";
  const res = await fetch(`${baseUrl}${path}`, {
    method,
    headers,
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let json = null;
  try {
    json = JSON.parse(text);
  } catch {}
  return { status: res.status, text, json, headers: res.headers };
}

test("privacy redaction helpers mask secrets, proxies, emails, phones", () => {
  assert.equal(redactSecret("sk-1234567890abcdef"), "sk-1…cdef");
  assert.equal(redactSecret("short"), "****");
  assert.equal(
    redactProxyUrl("socks5://alice:supersecret@127.0.0.1:1080"),
    "socks5://al***:***@127.0.0.1:1080",
  );
  const masked = maskTextPrivacy(
    "key sk-abcdef12345678 email bob@example.com phone 13812345678 password=hunter2",
    { enabled: true, maskApiKeys: true, maskEmails: true, maskPhones: true, maskPasswords: true },
  );
  assert.ok(!masked.includes("abcdef12345678"));
  assert.ok(!masked.includes("bob@example.com"));
  assert.ok(!masked.includes("13812345678"));
  assert.ok(!masked.includes("hunter2"));
});

test("gateway lifecycle, auth enforcement, provider CRUD, keys, groups, proxies", async () => {
  const dir = mkdtempSync(join(tmpdir(), "hz-allin-"));
  const tokenFile = join(dir, "admin.token");
  writeFileSync(tokenFile, "fixed-test-bearer-token-1234567890\n", { mode: 0o600 });
  const gw = createGatewayInstance({ configDir: dir, port: 0, tokenFile });
  const { port, authKey } = await gw.start();
  const base = `http://127.0.0.1:${port}`;
  try {
    assert.equal(authKey, "fixed-test-bearer-token-1234567890");

    // Health is open on loopback
    const h = await api(base, null, "GET", "/health");
    assert.equal(h.status, 200);
    assert.equal(h.json.ok, true);

    // Admin requires Bearer token
    const unauth = await api(base, null, "GET", "/admin/state");
    assert.equal(unauth.status, 401);
    const wrong = await api(base, "wrong-token", "GET", "/admin/state");
    assert.equal(wrong.status, 401);

    // Admin state snapshot
    const st = await api(base, authKey, "GET", "/admin/state");
    assert.equal(st.status, 200);
    assert.ok(st.json.providers.openai);
    assert.ok(st.json.providers.anthropic);
    assert.ok(st.json.models > 20);

    // Custom provider create + reject duplicate + patch + delete
    const created = await api(base, authKey, "POST", "/admin/providers", {
      id: "local-vllm",
      name: "Local vLLM",
      lane: "openai",
      baseUrl: "http://127.0.0.1:8000/v1",
      models: ["qwen-32b"],
    });
    assert.equal(created.status, 201);
    const dup = await api(base, authKey, "POST", "/admin/providers", {
      id: "local-vllm",
      baseUrl: "http://127.0.0.1:8000/v1",
    });
    assert.equal(dup.status, 409);

    // Bulk keys deduplicated and masked in /admin/state
    const keysRes = await api(base, authKey, "POST", "/admin/keys", {
      provider: "local-vllm",
      text: "sk-key-one-111111\nsk-key-two-222222\nsk-key-one-111111\n",
    });
    assert.equal(keysRes.status, 200);
    assert.equal(keysRes.json.added, 2);
    assert.equal(keysRes.json.total, 2);

    const st2 = await api(base, authKey, "GET", "/admin/state");
    assert.equal(st2.json.providers["local-vllm"].keys.length, 2);
    assert.ok(!JSON.stringify(st2.json).includes("sk-key-one-111111"));

    // Proxies import (skips invalid lines), assign, delete
    const px = await api(base, authKey, "POST", "/admin/proxies", {
      text: "http://user:pass@127.0.0.1:8888\nnot-a-proxy\nsocks5://127.0.0.1:1080\n",
    });
    assert.equal(px.status, 200);
    assert.equal(px.json.added, 2);
    assert.equal(px.json.skipped, 1);

    const acc = await api(base, authKey, "POST", "/admin/accounts", {
      provider: "local-vllm",
      label: "node-a",
      access: "sk-account-secret-999999",
    });
    assert.equal(acc.status, 201);
    const assigned = await api(base, authKey, "POST", "/admin/proxies/assign");
    assert.equal(assigned.status, 200);
    assert.equal(assigned.json.assigned, 1);

    // Groups overwrite
    const grp = await api(base, authKey, "PUT", "/admin/groups", {
      groups: {
        fast: { display: "Fast Local", targets: ["local-vllm", "nonexistent"] },
      },
    });
    assert.equal(grp.status, 200);
    assert.deepEqual(grp.json.groups.fast.targets, ["local-vllm"]);

    // Delete custom provider; built-in provider cannot be deleted
    const delBuiltin = await api(base, authKey, "DELETE", "/admin/providers/openai");
    assert.equal(delBuiltin.status, 400);
    const delCustom = await api(base, authKey, "DELETE", "/admin/providers/local-vllm");
    assert.equal(delCustom.status, 200);
  } finally {
    await gw.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test("round-robin failover, cooldown, and OpenAI <-> Anthropic translation", async () => {
  const seenAuth = [];
  const mockOpenAi = await startMockServer(async (req, res, bodyText) => {
    const auth = req.headers.authorization || "";
    seenAuth.push(auth);
    if (auth === "Bearer sk-rate-limited") {
      res.writeHead(429, { "content-type": "application/json" });
      res.end(JSON.stringify({ error: { message: "rate limited" } }));
      return;
    }
    const body = JSON.parse(bodyText);
    if (body.stream) {
      res.writeHead(200, { "content-type": "text/event-stream" });
      res.write(`data: ${JSON.stringify({ choices: [{ delta: { content: "hi " } }] })}\n\n`);
      res.write(`data: ${JSON.stringify({ choices: [{ delta: { content: "there" } }] })}\n\n`);
      res.write("data: [DONE]\n\n");
      res.end();
      return;
    }
    res.writeHead(200, { "content-type": "application/json" });
    res.end(
      JSON.stringify({
        id: "cmpl-1",
        object: "chat.completion",
        model: body.model,
        choices: [{ index: 0, message: { role: "assistant", content: `echo:${body.model}` }, finish_reason: "stop" }],
        usage: { prompt_tokens: 5, completion_tokens: 3, total_tokens: 8 },
      }),
    );
  });

  const mockAnthropic = await startMockServer(async (req, res, bodyText) => {
    assert.equal(req.headers["x-api-key"], "sk-ant-valid-123456");
    const body = JSON.parse(bodyText);
    if (body.stream) {
      res.writeHead(200, { "content-type": "text/event-stream" });
      res.write(`data: ${JSON.stringify({ type: "content_block_delta", delta: { type: "thinking_delta", thinking: "hmm" } })}\n\n`);
      res.write(`data: ${JSON.stringify({ type: "content_block_delta", delta: { type: "text_delta", text: "ok!" } })}\n\n`);
      res.write(`data: ${JSON.stringify({ type: "message_stop" })}\n\n`);
      res.end();
      return;
    }
    res.writeHead(200, { "content-type": "application/json" });
    res.end(
      JSON.stringify({
        id: "msg-9",
        type: "message",
        role: "assistant",
        content: [
          { type: "thinking", thinking: "step 1" },
          { type: "text", text: `claude:${body.system || ""}` },
        ],
        stop_reason: "end_turn",
        usage: { input_tokens: 10, output_tokens: 4 },
      }),
    );
  });

  const dir = mkdtempSync(join(tmpdir(), "hz-allin-route-"));
  const gw = createGatewayInstance({ configDir: dir, port: 0 });
  const { port, authKey } = await gw.start();
  const base = `http://127.0.0.1:${port}`;
  try {
    await api(base, authKey, "PATCH", "/admin/providers/openai", { baseUrl: mockOpenAi.url });
    await api(base, authKey, "PATCH", "/admin/providers/anthropic", { baseUrl: mockAnthropic.url });
    const badAcc = await api(base, authKey, "POST", "/admin/accounts", {
      provider: "openai",
      label: "bad",
      access: "sk-rate-limited",
    });
    await api(base, authKey, "POST", "/admin/accounts", {
      provider: "openai",
      label: "good",
      access: "sk-good-key-123456",
    });
    await api(base, authKey, "POST", "/admin/accounts", {
      provider: "anthropic",
      label: "ant",
      access: "sk-ant-valid-123456",
    });

    // First call hits sk-rate-limited -> 429 cooldown -> fails over to sk-good-key
    const r1 = await api(base, authKey, "POST", "/v1/chat/completions", {
      model: "openai/gpt-4o",
      messages: [{ role: "user", content: "hello" }],
    });
    assert.equal(r1.status, 200);
    assert.equal(r1.json.choices[0].message.content, "echo:gpt-4o");
    assert.deepEqual(seenAuth, ["Bearer sk-rate-limited", "Bearer sk-good-key-123456"]);

    // Second call skips cooling-down account
    const r2 = await api(base, authKey, "POST", "/v1/chat/completions", {
      model: "openai/gpt-4o",
      messages: [{ role: "user", content: "again" }],
    });
    assert.equal(r2.status, 200);
    assert.equal(seenAuth.length, 3);
    assert.equal(seenAuth[2], "Bearer sk-good-key-123456");

    // Reset cooldown clears health
    const reset = await api(base, authKey, "POST", `/admin/accounts/${badAcc.json.account.id}/reset-cooldown`);
    assert.equal(reset.status, 200);
    assert.equal(reset.json.account.health.cooldownUntil, 0);

    // OpenAI inbound -> Anthropic upstream (non-stream + stream)
    const antRes = await api(base, authKey, "POST", "/v1/chat/completions", {
      model: "anthropic/claude-sonnet-4-6",
      messages: [
        { role: "system", content: "be brief" },
        { role: "user", content: "hi" },
      ],
    });
    assert.equal(antRes.status, 200);
    assert.equal(antRes.json.choices[0].message.content, "claude:be brief");
    assert.equal(antRes.json.choices[0].message.reasoning_content, "step 1");

    const antStream = await api(base, authKey, "POST", "/v1/chat/completions", {
      model: "anthropic/claude-sonnet-4-6",
      stream: true,
      messages: [{ role: "user", content: "stream" }],
    });
    assert.equal(antStream.status, 200);
    assert.ok(antStream.text.includes('"reasoning_content":"hmm"'));
    assert.ok(antStream.text.includes('"content":"ok!"'));
    assert.ok(antStream.text.includes("[DONE]"));

    // Anthropic inbound (/v1/messages) -> OpenAI upstream (non-stream + stream)
    const msgRes = await api(base, authKey, "POST", "/v1/messages", {
      model: "openai/gpt-4.1",
      max_tokens: 64,
      messages: [{ role: "user", content: "hi" }],
    });
    assert.equal(msgRes.status, 200);
    assert.equal(msgRes.json.type, "message");
    assert.equal(msgRes.json.content[0].text, "echo:gpt-4.1");

    const msgStream = await api(base, authKey, "POST", "/v1/messages", {
      model: "openai/gpt-4.1",
      stream: true,
      max_tokens: 64,
      messages: [{ role: "user", content: "hi" }],
    });
    assert.equal(msgStream.status, 200);
    assert.ok(msgStream.text.includes("event: content_block_delta"));
    assert.ok(msgStream.text.includes('"text":"there"'));
  } finally {
    await gw.stop();
    await mockOpenAi.close();
    await mockAnthropic.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test("OAuth 2.0 PKCE loopback (with CSRF state validation) and refresh_token", async () => {
  let expectedChallenge = "";
  let refreshCalls = 0;
  const mockIdp = await startMockServer(async (req, res, bodyText) => {
    if (req.url === "/token") {
      const form = new URLSearchParams(bodyText);
      const grant = form.get("grant_type");
      if (grant === "authorization_code") {
        const verifier = form.get("code_verifier") || "";
        const actualChallenge = crypto.createHash("sha256").update(verifier).digest("base64url");
        assert.equal(actualChallenge, expectedChallenge);
        assert.equal(form.get("client_id"), "my-public-client");
        assert.equal(form.get("client_secret"), "my-optional-secret");
        res.writeHead(200, { "content-type": "application/json" });
        res.end(
          JSON.stringify({
            access_token: "oauth-access-initial-123456",
            refresh_token: "oauth-refresh-1",
            expires_in: 3600,
          }),
        );
        return;
      }
      if (grant === "refresh_token") {
        refreshCalls++;
        assert.equal(form.get("refresh_token"), "oauth-refresh-1");
        res.writeHead(200, { "content-type": "application/json" });
        res.end(
          JSON.stringify({
            access_token: "oauth-access-refreshed-789012",
            refresh_token: "oauth-refresh-2",
            expires_in: 7200,
          }),
        );
        return;
      }
    }
    if (req.url === "/userinfo") {
      res.writeHead(200, { "content-type": "application/json" });
      res.end(JSON.stringify({ email: "dev@example.com" }));
      return;
    }
    res.writeHead(404);
    res.end();
  });

  const dir = mkdtempSync(join(tmpdir(), "hz-allin-oauth-"));
  const gw = createGatewayInstance({ configDir: dir, port: 0 });
  const { port, authKey } = await gw.start();
  const base = `http://127.0.0.1:${port}`;
  try {
    // Save provider oauthConfig; verify clientSecret is write-only in /admin/state
    const patch = await api(base, authKey, "PATCH", "/admin/providers/openai", {
      oauthConfig: {
        flow: "oauth-pkce",
        clientId: "my-public-client",
        clientSecret: "my-optional-secret",
        authorizationUrl: `${mockIdp.url}/authorize`,
        tokenUrl: `${mockIdp.url}/token`,
        userinfoUrl: `${mockIdp.url}/userinfo`,
        scope: "openid email",
      },
    });
    assert.equal(patch.status, 200);
    assert.equal(patch.json.provider.oauthConfig.hasClientSecret, true);
    assert.ok(!JSON.stringify(patch.json).includes("my-optional-secret"));

    // Start PKCE loopback flow
    const started = await api(base, authKey, "POST", "/admin/auth/start", {
      provider: "openai",
      flow: "oauth-pkce",
    });
    assert.equal(started.status, 200);
    assert.equal(started.json.kind, "loopback");
    const authUrl = new URL(started.json.authorizeUrl);
    expectedChallenge = authUrl.searchParams.get("code_challenge");
    const state = authUrl.searchParams.get("state");
    const redirectUri = authUrl.searchParams.get("redirect_uri");
    assert.ok(expectedChallenge && state && redirectUri);

    // Wrong state is rejected
    const badCb = await fetch(`${redirectUri}?code=abc&state=wrong-state`);
    assert.equal(badCb.status, 200);
    const badHtml = await badCb.text();
    assert.ok(badHtml.includes("Authorization Failed"));

    // Valid callback exchanges code and stores account
    const okCb = await fetch(`${redirectUri}?code=good-code&state=${state}`);
    assert.equal(okCb.status, 200);
    const okHtml = await okCb.text();
    assert.ok(okHtml.includes("Authorization Complete"));

    const polled = await api(base, authKey, "POST", "/admin/auth/poll", { flowId: started.json.flowId });
    assert.equal(polled.status, 200);
    assert.equal(polled.json.status, "done");
    assert.equal(polled.json.account.type, "oauth");
    assert.equal(polled.json.account.hasRefresh, true);

    // On-demand token refresh
    const refreshed = await api(base, authKey, "POST", "/admin/auth/refresh", {
      accountId: polled.json.account.id,
    });
    assert.equal(refreshed.status, 200);
    assert.equal(refreshCalls, 1);
    assert.equal(refreshed.json.account.access, redactSecret("oauth-access-refreshed-789012"));
  } finally {
    await gw.stop();
    await mockIdp.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test("OAuth 2.0 Device Authorization Grant (RFC 8628) handles pending -> done", async () => {
  let polls = 0;
  const mockIdp = await startMockServer(async (req, res) => {
    if (req.url === "/device") {
      res.writeHead(200, { "content-type": "application/json" });
      res.end(
        JSON.stringify({
          device_code: "dev-code-1",
          user_code: "ABCD-1234",
          verification_uri: "https://example.com/device",
          interval: 1,
          expires_in: 600,
        }),
      );
      return;
    }
    if (req.url === "/token") {
      polls++;
      res.writeHead(200, { "content-type": "application/json" });
      if (polls === 1) {
        res.end(JSON.stringify({ error: "authorization_pending" }));
      } else {
        res.end(
          JSON.stringify({
            access_token: "device-access-token-555555",
            refresh_token: "device-refresh-1",
            expires_in: 3600,
          }),
        );
      }
      return;
    }
    res.writeHead(404);
    res.end();
  });

  const dir = mkdtempSync(join(tmpdir(), "hz-allin-dev-"));
  const gw = createGatewayInstance({ configDir: dir, port: 0 });
  const { port, authKey } = await gw.start();
  const base = `http://127.0.0.1:${port}`;
  try {
    const started = await api(base, authKey, "POST", "/admin/auth/start", {
      provider: "github-models",
      flow: "oauth-device",
      oauthConfig: {
        clientId: "device-client-id",
        deviceAuthorizationUrl: `${mockIdp.url}/device`,
        tokenUrl: `${mockIdp.url}/token`,
        scope: "read:user",
      },
    });
    assert.equal(started.status, 200);
    assert.equal(started.json.kind, "device-poll");
    assert.equal(started.json.userCode, "ABCD-1234");

    const p1 = await api(base, authKey, "POST", "/admin/auth/poll", { flowId: started.json.flowId });
    assert.equal(p1.status, 200);
    assert.equal(p1.json.status, "pending");

    await new Promise((r) => setTimeout(r, 1050));
    const p2 = await api(base, authKey, "POST", "/admin/auth/poll", { flowId: started.json.flowId });
    assert.equal(p2.status, 200);
    assert.equal(p2.json.status, "done");
    assert.equal(p2.json.account.access, redactSecret("device-access-token-555555"));
  } finally {
    await gw.stop();
    await mockIdp.close();
    rmSync(dir, { recursive: true, force: true });
  }
});
