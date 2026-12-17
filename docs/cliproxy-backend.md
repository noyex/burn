# CLIProxyAPI backend

Burn can read and manage the accounts of a [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI)
server running on the same computer. This page documents the client layer only: it has no UI and is not
wired into the app yet.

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
  key is never sent, and a key the proxy rejected (401, or 403 "banned") is not sent again until a
  different key is stored. Only the SHA-256 of the rejected key is kept, in memory.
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
| 401 | `unauthorized`, key blocked locally until replaced |
| 403 `IP banned ...` | `locked(message)`, key blocked locally until replaced |
| 403 `remote management key not set` | `managementKeyNotSet` |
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

## Next integration steps

1. **Settings, CLIProxyAPI section.** Run discovery on open, show the endpoint and server version, and a
   secure field for the management key (`storeManagementKey` with a `CLIProxyUserAction`). Show
   `managementKeyNotSet` / `locked` / `unauthorized` as actionable states.
2. **Account model.** Map `CLIProxyAccount` onto the multi-account model owned by the account work
   (keyed by `authIndex`, provider `.claude` / `.codex` / `.antigravity`). Keep `.other` providers out of
   the panel. Do not persist `chatGPTAccountID`, `email` or signals beyond what the UI shows.
3. **Refresh loop.** `accounts()` on the regular limits cadence (cheap, local). `quota(for:)` per account
   on a slower cadence, falling back to `CLIProxyQuotaReader.observed` between reads. Stop the loop when
   the client returns `unauthorized` or `locked` until the user stores a key. Keep one client per
   endpoint for the app's lifetime: the rejected-key guard lives in that instance.
4. **Sign-in flow.** Button per provider: `startLogin`, open `session.url` with
   `NSWorkspace.open` / `ShellExecuteW`, poll `loginStatus`, `cancelLogin` when the sheet closes. Use
   `recovering:` for accounts with `requiresSignIn`.
5. **Account actions** behind confirmation: disable, delete, reset cooldown, priority/weight, release
   affinity.
6. **Routing panel.** Read `routing()`, write with its `etag`, re-read on `conflict`. Warn once that the
   first write migrates the proxy config to the v8 layout.
7. **Windows wiring.** Construct `Client::new(endpoint, UreqTransport::default(), CredentialManagerStore)`
   on a worker thread in `burn-app` and expose it through Tauri commands, mirroring the macOS steps.
