# CLIProxyAPI backend

Burn can read and manage the accounts of a [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI)
server running on the same computer. This page documents the client layer and how the app uses it
(see [In the app](#in-the-app)).

| | Code | Tests |
|---|---|---|
| macOS | `Sources/Burn/CLIProxy/` | `Tests/BurnTests/CLIProxy*.swift` |
| Windows | `windows/crates/burn-core/src/cliproxy/` | `windows/crates/burn-core/tests/cliproxy.rs`, unit tests in each file |

Both clients implement the same contract. It was checked against the CLIProxyAPI **8.1.28** source
(tag `v8.1.28`, the Homebrew version) and its `docs/management-api-v8.md`. The default port is **8317**.
All tests use fixtures and fakes. No test talks to a real proxy, reads real credentials or changes a
local install.

## Security model

- **Loopback only.** An endpoint is `127.0.0.1` or `::1` over plain HTTP, nothing else can be expressed.
  `localhost` is mapped to `127.0.0.1` and never resolved. The transport checks every URL again before it
  sends anything.
- **No proxies, no redirects.** The macOS transport sets an empty proxy dictionary and refuses every
  redirect. The Windows transport turns off ureq's default use of `HTTP(S)_PROXY` and sets
  `max_redirects(0)`. A 3xx answer becomes `redirectRefused`, so the key is never replayed to a
  redirect target. No cookies, cache or stored credentials.
- **Key in the OS secret store.** macOS: Keychain generic password, service
  `Burn CLIProxyAPI management key`, account `<host>|<port>`, `WhenUnlockedThisDeviceOnly`. Windows:
  Credential Manager generic credential `Burn/CLIProxyAPI/<host>|<port>`, `CRED_PERSIST_LOCAL_MACHINE`
  (never roams). The key is trimmed and rejected if empty, over 1024 bytes or containing control
  characters. It never appears in errors, logs or `Debug`/`description` output.
- **No lockout.** CLIProxyAPI bans a client IP for 30 minutes after 5 failed key checks, and a request
  without a key counts as a failure. So discovery never calls management routes, a call without a stored
  key is never sent, and a key the proxy rejected (401) is never sent again; a different key is tried
  once. Calls with a key the proxy has not accepted yet go out one at a time, so a wrong key costs one
  failed check, not one per queued call. Only SHA-256 digests of rejected keys are kept, in memory.
  An IP ban (403 `IP banned ... Try again in 29m59s`) blocks every key: nothing is sent until the time
  the proxy reported has passed (30 minutes when it cannot be read), then requests resume by themselves.
- **Writes need a user action.** Every call that changes the proxy takes a `CLIProxyUserAction`
  (Swift, constructible only on the main actor) or `UserAction` (Rust). Background refresh only reads.
- **Provider tokens never reach Burn.** Live quota reads use the proxy's `api-call` with a `$TOKEN$`
  placeholder. The proxy fills in the account's token. Only four fixed provider URLs are ever requested.
- **Login pages are checked.** The sign-in URL the proxy returns must be `https` on the provider's own
  host (`claude.ai`, `auth.openai.com`, `accounts.google.com`), or it is refused with
  `untrustedLoginURL`. A process squatting the port cannot make Burn open a phishing page.
- **Narrow writes.** Delete never sends `all` and refuses `*` or path separators. Field patches send only
  `priority` and `weight`, though the endpoint accepts arbitrary metadata.

## Discovery (no key)

1. Optional port hint from the proxy config: `/opt/homebrew/etc/cliproxyapi.conf` or
   `/usr/local/etc/cliproxyapi.conf` (macOS Homebrew). On Windows the proxy reads `config.yaml` from its
   working directory, so the app has to pass a path the user picked. The file also holds API keys, so it
   is scanned line by line for `server.port` / `server.tls.enable` (v8 layout) or top-level `port` /
   `tls.enable` (legacy) only, at most 1 MB. Nothing else is kept.
2. Candidates: hinted port on `127.0.0.1` then `::1`, then 8317 on both.
3. Probe each: `GET /healthz` must return `200 {"status":"ok"}`, and `GET /` must return `200` with
   `"message":"CLI Proxy API Server"`. No key is sent.

## Routes used

All management calls send `Authorization: Bearer <key>` to `http://127.0.0.1:<port>`.

| Purpose | Request | Response used |
|---|---|---|
| Server and key check | `GET /v8/management/server/server-id` | `server-id`; headers `X-CPA-VERSION`, `X-CPA-COMMIT`, `X-CPA-BUILD-DATE` |
| Accounts | `GET /v8/management/credentials` | `files[]`: `name`, `auth_index`, `id`, `provider`, `label`, `email`, `account_type`, `status`, `status_message`, `disabled`, `unavailable`, `requires_sign_in`, `quota_blocked`, `next_retry_after`, `last_refresh`, `id_token.plan_type`, `id_token.chatgpt_account_id`, `organization_type`, `rate_limit_tier`, `project_id`, `priority`, `weight`, `quota.signals`, `quota.observed_at` |
| Models of an account | `GET /v8/management/credentials/models?name=<name>` | `models[]`: `id`, `display_name`, `owned_by` |
| Model catalog | `GET /v8/management/routing/model-definitions/<claude\|codex\|antigravity>` | `models[]` |
| Live quota | `POST /v8/management/requests/api-call` `{"auth_index","method","url","header","data"}` | `status_code`, `body` (provider JSON as a string) |
| Routing | `GET /v8/management/config/routing` | `strategy`, `session-affinity`, `session-affinity-ttl`, `ETag` header; 404 means defaults |
| Login status | `GET /v8/management/oauth/status?state=<state>` | `status`: `wait`, `ok` (+ `auth_id`), `error` (+ `error`) |
| **Write:** start login | `POST /v8/management/oauth/auth-url` `{"provider","is_webui":true,"name"?}` | `url`, `state` |
| **Write:** cancel login | `DELETE /v8/management/oauth/session?state=<state>` | |
| **Write:** enable/disable | `PATCH /v8/management/credentials/status` `{"name","auth_index","disabled"}` | |
| **Write:** delete account | `DELETE /v8/management/credentials?name=<name>` | |
| **Write:** priority/weight | `PATCH /v8/management/credentials/fields` `{"name","priority"?,"weight"?}` | |
| **Write:** reset cooldown | `POST /v8/management/routing/cooldown/reset` `{"auth_index"}` | |
| **Write:** strategy | `PUT /v8/management/config/routing/strategy` body `"round-robin"` \| `"weighted-round-robin"` \| `"fill-first"`, `If-Match: <etag>` | new `ETag` |
| **Write:** session affinity | `PUT /v8/management/config/routing/session-affinity` body `true`/`false`, `If-Match` | new `ETag` |
| **Write:** affinity TTL | `PUT /v8/management/config/routing/session-affinity-ttl` body `"30m"` (Go duration), `If-Match` | new `ETag` |
| **Write:** release affinity | `DELETE /v8/management/routing/session-affinity?auth_index=<i>` or `?session_id=<id>` | `removed`, `active` |

`is_webui: true` makes the proxy listen on the provider's fixed localhost callback port (Codex 1455,
Claude 54545, Antigravity 51121) and forward the browser redirect to itself, which is what a desktop app on
the same machine needs. Passing `name` targets an existing account: the proxy then rejects a different
account instead of overwriting it.

### Status mapping

| Proxy answer | Error |
|---|---|
| connection refused | `notRunning` |
| 3xx | `redirectRefused` (never followed) |
| 401 | `unauthorized`, this key is never sent again |
| 403 `IP banned ...` | `locked(message)`, nothing sent until the reported time has passed |
| 403 `remote management key not set` | `managementKeyNotSet` (`management.secret-key` is empty) |
| 404 without JSON `error` | `managementUnavailable` (no secret key configured, Home mode, or no v8 API) |
| 404 with `error` | `notFound(message)` |
| 409, 412 | `conflict`: re-read routing and retry |

### Quota sources per provider

| Provider | Live (`api-call`) | Fallback without a request |
|---|---|---|
| Claude | `GET https://api.anthropic.com/api/oauth/usage`, `anthropic-beta: oauth-2025-04-20` | `quota.signals` `anthropic-ratelimit-unified-{5h,7d}-{utilization,reset}` |
| Codex | `GET https://chatgpt.com/backend-api/wham/usage`, `ChatGPT-Account-Id` from the ID token claims | `quota.signals` `x-codex-{primary,secondary}-{used-percent,window-minutes,reset-at,reset-after-seconds}`, `x-codex-plan-type` |
| Antigravity | `POST https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary`, then `:fetchAvailableModels`, body `{"project": <project_id>}` | none (the proxy does not record Antigravity headers) |

Responses are parsed by the same code Burn uses for its own providers, so windows have the same ids
(`5h`, `week`, `quota`, ...) and the result plugs into `LimitWindow` directly. Plans: Codex from
`plan_type`, Claude from `rate_limit_tier` / `organization_type` (`Max 20x`, `Max 5x`, `Max`, `Pro`, ...).

## Limitations

- **v8 API only.** Builds older than CLIProxyAPI 8 answer 404 and surface as `managementUnavailable`;
  there is no v0 fallback.
- **TLS listeners are not supported.** Discovery skips a config with `tls.enable: true`.
- **The local server is not authenticated.** Plain HTTP on loopback cannot prove which process answers.
  The fingerprint check and the login host allowlist limit what a squatter gets, but whoever holds the
  port receives the key once the user stores it for that endpoint.
- **Live quota reads cost upstream requests** made by the proxy with the account's token. They also may
  make the proxy refresh that token. Call them on a modest interval, not per frame.
- **Antigravity plan tier is not read** (`loadCodeAssist` is not called through the proxy).
- **Plugin quota providers** (`/v8/management/plugins/<id>/quota`, `/v0/management/quota/fetch`) are not
  used.
- **The first v8 config write migrates the proxy's config file to the v8 layout** (upstream behavior,
  comments are kept). Strategy, affinity and TTL writes are v8 config writes.
- **OAuth sessions are process-local in the proxy**, and it waits at most five minutes for the browser
  callback. Poll `loginStatus` every 1–2 s while the browser is open and stop on `completed` or `failed`.
- Codex SIWC binding, API-key providers (`/config/api-keys/*`), credential upload/verify and log routes
  are out of scope.

## Spend

On macOS and Windows, Burn also scans `~/.claude-proxy/projects`, `~/.codex-proxy/sessions` and
`~/.codex-proxy/archived_sessions` when present. These are separate Claude Code and Codex profiles.
Their local transcripts count toward the usual Claude and Codex totals at the same rates, even
when the proxy is offline. Copies with the same usage IDs count once.

Burn does not consume the proxy's usage queue. Requests from other clients that leave no
supported local transcript are outside these totals.

## In the app

| | macOS | Windows |
|---|---|---|
| Settings page | `Sources/Burn/UI/CLIProxySettingsView.swift` | `windows/ui/src/lib/components/ProxySettingsView.svelte` |
| State and actions | `CLIProxyController` | `windows/crates/burn-app/src/proxy.rs` (`cli_proxy` Tauri command) |
| Account source | `CLIProxyAccounts`, source id `cliproxy` | `Proxy::source()`, source id `cliproxy` |

- **Discovery** runs at launch and when the page opens, without a key. The endpoint that answered is
  remembered (macOS `UserDefaults` `cliproxy.endpoint`, Windows `cliproxy-endpoint` in the data folder).
  The user can type another loopback address.
- **Key entry** is a secure field. The key goes straight to the OS secret store and is never shown again.
  Storing the same key the proxy already rejected does not lift the block: only a different key does.
  The key is the plaintext `management.secret-key` (v8 layout; legacy `remote-management.secret-key`).
  CLIProxyAPI replaces it with a bcrypt hash in the file when it starts, so the hash never works as a key.
  The page says, before the key is entered, that a connected proxy is asked for each account's limits.
- **Accounts** of Claude, Codex and Antigravity join the shared account cache, keyed by `auth_index`
  (`name` when the proxy has none), so they get the same cards, groups and stale-limit handling as local
  accounts. Other providers are counted on the page and kept off the cards. Accounts that need a sign-in
  show as signed out; disabled ones keep their last limits with the reason.
- **Quota**: the account list on every limits refresh, a live `api-call` read at most every 10 minutes per
  account. A failed read is retried after a minute, a rejected token (upstream 401/403) after 10 minutes,
  so neither causes a request per refresh. The proxy's observed headers count only while recent (10
  minutes) and newer than Burn's own read; after a rejected token, only if observed later. Otherwise the
  failure shows and the cache keeps the last limits, marked stale. A rejected account shows as signed out
  with no old values.
- **Outages.** When the proxy stops answering, is looked for again or is not found, its accounts stay with
  their last limits, marked stale. Rechecks probe the public routes without the key first. Accounts go
  only when the proxy stops listing them, the key is forgotten or another proxy is chosen.
- **Switching proxies.** Reads and actions are scoped to the connection that started them. A late answer
  from the previous proxy is dropped, and the new proxy's accounts load even if a read from the old one
  was still running. Settings and the account cache share one credentials read on connect and after an
  account change (Windows) and routing is read back once per write.
- **Writes** (sign-in, enable/disable, delete, cooldown, priority and weight, release sessions, routing)
  start only from a button. Destructive ones and every routing change ask for confirmation first; routing
  writes send the last `ETag` and re-read on `conflict`.
- **Sign-in** opens the provider page in the default browser and polls every 1.5 s for up to five
  minutes. macOS keeps polling while Settings is hidden behind the browser; it ends on completion, Cancel,
  the timeout or a change of proxy or key, and cancels the session on the proxy that started it. On
  Windows, leaving the page cancels the session.
- **Local service.** macOS: with the Homebrew formula, Start, Stop (confirmed) and Restart run
  `brew services`; with Homebrew but no formula, Install runs `brew install cliproxyapi` after
  confirmation. Burn can create a loopback-only config with a new management key only where none
  exists (`O_EXCL`), and never edits an existing one. Windows: Burn can start the `.exe` the user picks
  with the config they pick, and stop or restart only a process it started.
- **Loopback only.** Start and Restart run only when the config the service actually reads binds to
  `127.0.0.1` or `[::1]`. The Homebrew example (`server.host: ""`) listens on every interface and is
  refused with guidance. The check reads a restricted YAML subset: one document, block mappings, no
  anchors, aliases, merge keys, tags or multi-line scalars, `config-version` 8 or absent, TLS off. Anything
  else is refused rather than guessed. The file is only read. macOS also confirms that the Homebrew
  binary is v8 and compiled with that config path, and that no `.env` or launchd variable points it at
  another store. Windows confirms the `.exe` is v8, refuses a config folder with `.env`, clears those
  variables, and finishes starting only when the public routes answer on the configured port; a process
  that exits early fails right away, and nothing is saved until it answers.
- **Connect tools**: copyable base URLs for T3 Code, Claude Code and Codex, using a client key from the
  proxy's `api-keys`.
- **Previews**: `.build/debug/Burn --preview --proxy --proxy-demo[=needsKey|notFound|off|locked|setup|manual|noConfig]`
  on macOS and `?proxy=setup|key` with `#settings/proxy` in the Windows dev server use made-up data. Neither
  touches a real proxy, the secret store or Homebrew.
