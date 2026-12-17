# Ignite Changelog

## Ignite `0900`

### v0.9.0 — Session safety, transport reliability and dependency fixes

- Pin publicly accessible JinguiSSL and JinguiCore revisions and update TLS private-key handling through lisi. Review the [migration guide](manual/docs-md/middleware-hardening.md) before upgrading custom stores.

- Add a shared `ignite.contract.echo.v1` Contract-to-Wire sample: one typed request, response and error contract is consumed by both a Server route and the Ignite Client over a real loopback socket, with success, malformed JSON, wrong content type, refused connection and post-error recovery checks.

- Create request-local storage on first write and pass resolved route parameters and handlers directly into the dispatch context. Preserve string/typed value replacement and isolation between requests while avoiding unused containers.

- Windows 10 x64 with Cangjie 1.1.3 / stdx 1.1.3.1: all 1763 tests and an independent library-source consumer build pass. Fix temporary paths, HTTP-date parsing, failed-connect cleanup and H2/WebSocket terminal writes. Enable O2 for Windows; low-concurrency throughput and tail latency remain separate evaluation criteria, without a general performance-lead claim.

- Pin the existing SeaJson/lisi revisions instead of following moving refs.

- Require explicit session-bound CSRF tokens; atomically validate sessions; isolate response caches and preserve response metadata; reserve idempotent work atomically.
- Preserve route-specific parameter names and strict trailing slashes; maintain HPACK dynamic state through refused HEADERS/CONTINUATION.
- Enforce Config.concurrency at native listener connection admission and restore capacity after close.
- Custom session/cache/idempotency stores require the new safety contracts. See manual/docs-md/middleware-hardening.md for migration, streaming and failure limits.

- Use transport body-size metadata for cache eligibility, including H2 DATA without Content-Length; expose non-consuming Ctx.requestBodySize and bypass unknown sizes.
- Align the cjpm.toml Linux/macOS stdx directory names from the old `*_llvm` names to the stdx 1.2.x `*_cjnative` layout and bump the pinned lisi revision; clean stdx layouts no longer need a directory alias.
- Bump the pinned lisi revision: `lisi.net.TlsTool` now wraps the raw DER in `RawPemPrivateKey`, bypassing the `GeneralPrivateKey.decodeFromPem` -> `GeneralPrivateKey.describe` SIGABRT on stdx 1.2.0.1.

## Ignite `0800`
> Native H1 default, native H2 preview, SeaJson streaming JSON, and hosted dependency closure

### v0.8.17 `Ignite Preview`

- `=Boundary` Freeze the current IG0900 verified-platform scope to macOS arm64; declared Linux, Windows, and OpenHarmony targets remain available for experiments but are not a current support promise without matching native build/test and package-consumer evidence
- `=Validation` The exact Cangjie 1.1.3 Linux x86_64 replay stopped at the low-memory host-capacity gate without compiler diagnostics; this is neither platform acceptance nor an Ignite failure and can reopen only as a future named platform packet
- `+Validation` Remove hard-coded macOS temporary-directory, Darwin arm64 stdx, and Homebrew OpenSSL assumptions from native-platform and source-bundle consumer receipts; every declared target must exactly match `cjc -v`, the consumer reuses that target configuration, and explicit environment repair is recorded separately
- `=Docs` Reframe platform acceptance for the static-library deliverable: desktop/server targets require native build/test and package-projection consumer receipts; signing, install, launch, and device proof belong only to applicable downstream app integration, and `not-applicable` is not a pass
- `=Docs` Grade the trilingual platform matrix as current-host verified, release-baseline built, target-declared/receipt-pending, or undeclared; remove unsupported all-green and OpenHarmony x86_64 certification wording, and state that a target is not build/test/package/install/device acceptance
- `=Docs` Extend the trilingual README with the 0.8.16 capability boundaries, and document Native H1 100/417, typed request admission, plus ClientResponse owned-header compatibility in the Manual
- `=Docs` Split the sample index into getting-started, advanced, and maintainer verification tracks; add standalone README files for middleware, dualport, Native H2 interop, proxy, Brotli, and Zstd so every sample directory has a public role
- `=Docs` Replace the docs-web placeholder with an auditable route/source map, and remove worktree, internal-role, and internal-process wording from public docs and scripts
- `+Validation` Recheck Markdown relative links, public external links, all shell/Node script syntax, version surfaces, internal-term leakage, build, and full serial regression before tagging
- `=Boundary` Center upload, public indexing, and a fresh consumer are distinct states; until public indexing is confirmed, README keeps `0.7.7` as the center-stable version and `0.8.17` as a hosted-branch Preview
- `=Misc` Package metadata, framework constant, banner, Benchmark, trilingual README, and the 0800 Manual are aligned to `0.8.17`

### v0.8.16 `Ignite Preview`

- `+Feature` Promote accepted product checkpoint `e99283f`, including bounded H2 deadline/priority/admission, handler-time HEADERS/DATA, complete SSE lifecycle, response transforms, and pre-header reconnect replay
- `+Security` Complete bounded Native H1 Server/Client request-target, authority, framing, metadata, trailer, timeout, typed-error, and `Expect: 100-continue` containment
- `=Boundary` ClientResponse, request/response headers, WebSocket upgrade, and raw-context compatibility move behind Ignite-owned seams; stdx live WebSocket remains blocked by a provider/runtime abort and is not certified
- `+Validation` The product checkpoint passed build plus full serial `1660/1660`; the release candidate reruns build, regression, and public-leak checks before push
- `=Boundary` This remains a Preview checkpoint; center publication, tag, hosted Release, main merge, LTS, production-network matrices, and complete platform certification are not claimed by 0.8.16
- `=Misc` Package metadata, framework constant, banner, Benchmark, trilingual README, and the 0800 Manual are aligned to `0.8.16`

### v0.8.7 `Ignite Preview`

- `+Feature` Native H2 completes RFC 7541 HPACK Huffman 256-octet decoding, encode-when-smaller output, EOS/padding validation, sensitive-header never-index policy, and a bounded dynamic table
- `+Feature` Native TLS H2 ingress is wired into the existing runtime, with H2 response streaming, graceful drain, and bounded multiplex sessions
- `+Feature` Explicit cleartext/TLS H2 sessions provide independent concurrent stream leases plus buffered, exact-length, and EOF-terminated unknown-length one-pass request streams
- `+Feature` H2 `ctx.jsonWrite(...)` reuses a bounded producer and flow-controlled DATA path instead of aggregating a complete JSON carrier before the handler returns
- `+Feature` Consume the lisi transport contract across stream/lifecycle/backpressure adapter boundaries, and harden compression identity refusal plus private precompressed-representation trust
- `+Validation` This release promotes accepted development checkpoint `036383d`; clean update, build, full serial tests, and public-leak audit are rerun before the review branch is published
- `=Boundary` System CA, automatic replay, per-stream deadline/priority, H2 WebSocket, complete Brotli/Zstd entropy coding, final scheduling/default flip, tag, Release, main merge, and LTS remain unclaimed
- `=Misc` Package metadata, framework constant, banner, Benchmark, trilingual README, 0800 Manual, and bilingual changelog are aligned to `0.8.7`

### v0.8.2 `Ignite Preview`

- `+Feature` Native TLS H1/H2 client pools now enforce a default 30-second idle bound, exact-policy reuse, expiry/close retirement, and instance-local lifecycle snapshots
- `+Feature` Cleartext native H1 exposes stable backend policy, final selection/fallback reasons, connection/request counters, and contains expected timeout/reset termination at the connection-task boundary
- `+Feature` Native H1, Jingui accepted transport, and Native H2 share one form-query component decode, avoiding application-side compensating double decode
- `+Feature` Native H1 WebSocket adds complete-message bounds, strict RSV/opcode/masking/length/UTF-8/Close admission, fragmentation, subprotocol selection, and serialized concurrent writers
- `+Validation` WebSocket focused `14/14`, full serial `1537/1537`, and the repository h2spec profile `145 passed / 1 skipped / 0 failed`; canonical regression/build are rerun before publication
- `=Boundary` WSS, H2 extended CONNECT, permessage-deflate, client Dialer, system CA, TLS1.2/resumption, mTLS, browser/proxy/long-window matrices, and lisi broker/provider acceptance remain open
- `=Misc` Package metadata, framework constant, banner, Benchmark, trilingual README, 0800 Manual, and bilingual changelog are aligned to `0.8.2`

### v0.8.1 `Ignite Preview`

- `+Security` Default Native H1 now returns a fixed bodyless `408 Request Timeout` when `readHeaderTimeout` expires before the request head is complete, then closes that connection while leaving the listener available
- `=Boundary` The fixed 408 covers only request-head waiting; incomplete EOF, peer abort, body-stage timeout, handler failure, and custom error bodies remain distinct
- `+Security` Default Native H1 now uses typed request-head classification to return fixed bodyless `414 URI Too Long`, `431 Request Header Fields Too Large`, or `505 HTTP Version Not Supported`, then closes that connection while leaving the listener available
- `=Boundary` 414 covers request-target/request-line limits, 431 covers request-head byte or field-count limits, and 505 covers unsupported HTTP versions; this does not add custom error bodies or body-stage error policy
- `+Security` Default Native H1 now returns a fixed bodyless `400 Bad Request` for complete requests explicitly rejected by head/session parsing or request-target dispatch validation, then closes that connection
- `=Boundary` The fixed 400 path excludes incomplete EOF, header timeout, peer abort, handler failure, and a custom error-page API
- `+Security` Default Native H1 now rejects `CONNECT` without authority-form, authority-form on non-`CONNECT` methods, and asterisk-form on non-`OPTIONS` methods before App dispatch
- `=Boundary` Valid `CONNECT authority`, `OPTIONS *`, resource-specific `OPTIONS /path`, and ordinary origin/absolute-form routing remain compatible; this does not implement CONNECT tunneling or proxy forwarding
- `+Performance` Optional buffered compression now requires at least `64` bytes of net savings by default; marginal gains fall back to identity, material gains stay encoded, and `minSavingsBytes` is configurable
- `=Boundary` Mandatory coding still wins when identity is refused; this policy does not enable dynamic Brotli/Zstd by default or claim general entropy coding
- `+Security` The explicit Native H1 client now accepts only valid HTTP status codes in `100..599`; an ordinary REST path fails before body exposure and retires the connection when it receives `101 Switching Protocols`
- `=Boundary` Cleartext and Native TLS H1 share this status/Upgrade containment; this does not add upgraded-transport ownership, a WebSocket API, or complete HTTP interoperability certification
- `+Security` The explicit Native H1 client now validates chunked response trailer lines, names, and values under a 65536-byte aggregate trailer budget before a connection can return to its pool
- `=Boundary` Cleartext and Native TLS H1 share trailer validation and budgeting; malformed trailers retire the connection without adding a public trailer-access API or claiming complete HTTP/proxy certification
- `+Security` The explicit Native H1 client now requires an `HTTP/1.1` response version and rejects colonless field lines, invalid field names, plus NUL, DEL, and other forbidden field-value controls before exposing a response body
- `=Boundary` Cleartext and Native TLS H1 share this response-head parser; valid RFC token punctuation and horizontal-tab whitespace remain accepted, while malformed connections are retired without claiming complete HTTP or proxy interoperability certification
- `+Security` The explicit Native H1 client now rejects `Transfer-Encoding + Content-Length`, conflicting duplicate `Content-Length`, and unsupported transfer coding before exposing a response body; cleartext and Native TLS H1 share the same decision
- `=Boundary` Equal duplicate `Content-Length` values remain accepted; malformed-response connections are retired instead of pooled, without claiming complete HTTP interoperability certification
- `+Security` The default Native H1 path now requires exactly one non-empty Host per HTTP/1.1 request and rejects comma-joined authority plus forbidden control bytes in request field values
- `=Boundary` Malformed requests receive a fixed bodyless 400 and close their current connection before App dispatch; this does not claim independent proxy-chain certification
- `+Feature` Explicit cleartext and Native TLS H2 sessions can opt into bounded pre-response broken-transport replay for idempotent buffered requests through `sendWithRetry(..., reconnectOnConnectionFailure: true)`, then continue using the replacement session
- `=Boundary` Reconnect requires an idle session and remains off by default; active leases, one-pass/non-idempotent requests, and response-body failures after a head are never migrated or replayed
- `+Feature` Add `ResponseTransportTransformFactory`, `Ctx.registerResponseTransportTransform(...)`, and `responseTransportTransformMiddleware(...)` so plain `transportWriter()` calls can compose fresh stateful transforms in response-onion order
- `=Boundary` Transform registration freezes when the first transport writer opens; this does not automatically wrap `writer()`, SSE, sendStream/pull JSON, or integrate the existing compression-policy middleware
- `+Feature` Buffered and streamed dynamic gzip/deflate responses now use an Ignite-owned safe Cangjie DEFLATE/GZIP codec; product paths no longer construct `stdx.compress.zlib` codecs
- `+Feature` Buffered responses use fixed Huffman coding with bounded LZ77 matching; streamed responses emit incremental stored blocks without capturing the complete response
- `+Feature` Brotli/Zstd remain available through precompressed `.br` / `.zst` static representations while preserving Range, HEAD, Vary, and MIME semantics
- `=Boundary` The native codec currently prioritizes safety and protocol correctness; higher compression ratios, dictionaries, SIMD, and dynamic Brotli/Zstd remain later performance/provider work
- `=Misc` Package metadata, framework version, banner fixtures, trilingual README, and bilingual changelog are aligned to `0.8.1`

### v0.8.0 `Ignite Preview`

- `+Feature` Cleartext servers default to Ignite native H1 while preserving `serverPreferredBackendHint: "stdx-default"` rollback
- `+Feature` The native H1 client covers connection reuse, streamed request/response bodies, timeouts, redirects, and real client/server loopback
- `+Feature` Native H2 server/client provide bounded multiplexing, dual-window flow control, non-dropping DATA queues, and RST/GOAWAY/timeout/peer-close lifecycle slices
- `+Feature` Native H1 WebSocket and SSE have real wire regressions; H2 extended CONNECT remains outside this release
- `+Feature` SeaJson `JsonWriterEncodable` and `SeaJsonWriter` can serialize incrementally through OutputStream instead of forcing every JSON API through a complete String
- `+Feature` Static assets support precompressed `.br` / `.zst` selection; dynamic gzip/deflate retain the current provider boundary
- `=Dependency` Release dependencies now consume hosted GitCode JinguiSSL Contract and SeaJson, verified by a clean consumer build
- `=Docs` Trilingual README, the 0800 manual preview, H2 sample guidance, and a dedicated 0800 web entry are synchronized
- `=Boundary` HTTPS keeps the stable stdx TLS path by default; JinguiSSL native TLS/ALPN remains explicit experimental opt-in
- `=Boundary` Native H2 does not yet claim browser-matrix, complete h2spec, dynamic HPACK, production TLS default, or release-grade closure
- `=Misc` Package metadata, framework version constant, and banner fixtures are aligned to `0.8.0`

## Ignite `0700`
> Asset compression, collaboration governance, and H1/H2 truth closeout

### v0.7.2 `Ignite Now`
> official client full-consumer-surface wave

- `+Feature` the client full consumer story is now one coherent public path: `manual/samples/client/**` walks through setup, quick GET, JSON POST, builder path, hooks, body access, retained recovery, retry override, encrypted request, and cleanup
- `+Feature` `Ctx.jsonEncodeStream(obj, contentLength?)` is now the explicit streamed twin for the `JsonEncodable` family; `ctx.jsonEncode(...)` remains full-buffered and continues to be the only path that uses `Config.jsonEncoder`
- `+Tests` `ClientHookTestSuite`, `ClientRetryTestSuite`, `ClientStreamingTestSuite`, and `ClientResponseRecoveryAcceptanceTestSuite` now carry the focused regressions for that wave and still pass on the accepted serial `294/294` lane
- `+Tests` `JsonEncodeStreamCtxSugarTestSuite`, `JsonEncodeStreamMiddlewareCompatTestSuite`, and `CompressMiddlewareTestSuite` cover `jsonEncodeStream(...)` known-length / unknown-length / HEAD behavior, the current middleware boundary, and the real-HTTP streamed-compress subset
- `+Tests` add `ClientHostnameSensitiveTlsProofTestSuite` as the runtime-owned hostname/SNI blocker-anchor suite, keeping the public truth honestly at `not currently proven`
- `=Docs` sync the multilingual `README`, the client sample README, `manual/docs-md/client.md`, `manual/docs-md/api.md`, and source-local guidance to the latest client / JSON response wording
- `=Chore` sync the package version, framework version constant, and banner render fixtures to `0.7.2`

### v0.7.1 `Ignite Now`
> retained client recovery reset and failure-path freshness refresh

- `+Feature` `RestClient` now exposes `clearRecoverySnapshots()` so long-lived clients can explicitly reset retained client-side recovery before the next probe / retry / diagnosis wave
- `+Feature` The current `client` recovery surface is now documented in two layers: response-side replay via `observeSnapshot()/transportTouchpoint()`, and retained client-side recovery via `lastClientObserveSnapshot()/lastClientTransportTouchpoint()`
- `+Tests` `ClientResponseRecoveryAcceptanceTestSuite` now proves reset + fresh failure-path recovery, showing that an experimental failure still returns the current-round observe / touchpoint after old retained state is cleared
- `=Docs` README surfaces, the client sample, and `manual/docs-md/api.md` are now aligned with the retained-recovery and reset wording
- `=Chore` Sync the package version, framework version constant, and banner render fixtures to `0.7.1`

### v0.7.0 `Ignite Now`
> Public baseline refresh for the `0700` line

- `=Docs` Raise the current public baseline from `0.6.41` to `0.7.0`
- `=Docs` Realign `README.md`, `README-en.md`, and `README-ru.md` version surfaces, status wording, and the current `H1 ready-now / H2 guarded intake` truth
- `=Docs` Refresh `manual/docs-md/README.md` and `manual/samples/README.md` so the public entry lane now reflects the current `0700` and `H1/H2` first-read path
- `+Feature` The current line now keeps the `transport` accepted-answer proof and the `client` public recovery proof in a more handoff-friendly executor-facing truth form
- `+Feature` The self-hosted `server-socket` lane now has a longer parser/session/body/writer/runtime-experiment proof ladder, while still remaining an experiment/runway truth rather than a default public engine switch
- `=Chore` Sync the package version and framework version constant to `0.7.0`

## Ignite `0600`
> Transport decoupling begins, observability keeps tightening

### v0.6.41 `Ignite Now`
> Route-surface closeout refresh

- `=Fix` The router now lets `"/*"` match the root path `"/"` while still keeping an explicit `"/"` route ahead of the catch-all
- `+Feature` `App` / `Group` `get/post/put/delete/patch/head/options/all` now accept public `Array<Handler>` route chains, so per-route middleware no longer has to hide behind nested wrapper helpers
- `+Feature` `App` now exposes `notFound(...)` and `methodNotAllowed(...)` hooks while preserving the global middleware chain, `Allow` header behavior, and `OPTIONS` semantics
- `+Feature` `Ctx` now exposes `setLocalValue(...)` / `getLocalValue<T>(...)` so typed request locals can coexist with the legacy string-local API
- `=Docs` Synced `manual/docs-md/api.md`, multilingual README wording, route-facing positioning, and version constants to `0.6.41`

### v0.6.1 `Ignite Now`
> First working baseline of the `0600` line

- `=Docs` Raise the current active baseline from `0.5.31` to `0.6.1` and mark the start of the `0600` iteration line
- `+Feature` Client now exposes structured observe snapshots through `onObserve(...)`, with both `JSON` and `log line` forms
- `+Feature` Client transport touchpoints are retained so the latest transport selection and observe snapshot can be read after a request
- `+Feature` Server startup observability keeps tightening, making startup failure classification, transport touchpoints, and observe snapshots easier to read as one diagnosis surface
- `=Fix` The transport error model now includes internal TLS handshake fallback-candidate semantics, while the public HTTPS default path and fallback promises remain unchanged
- `=Docs` Sync `README.md`, `README-en.md`, `README-ru.md`, Swagger sample metadata, and version constants to `0.6.1`

## Ignite `0500`
> Usable, trustworthy, quick to start

### v0.5.68 `bugFix`
> `0500` bugfix closeout for client / swagger observability and release sync

- `=Fix` Stop emitting `HTTP/1.1`-only streaming headers on `HTTP/2` responses so `transfer-encoding` / `connection` do not leak into `h2`
- `=Fix` Extend `RestClient` observed failures with `phase / causeCode / retryable`, and stop retrying `TLS` / `CRYPTO` failures
- `=Fix` Replace busy-spin retry backoff with `sleep` to avoid needless CPU burn
- `=Fix` Escape Swagger JSON `title / description / version` fields consistently, including control-character regression coverage
- `+Tests` Add client timeout / TLS transport coverage, response-hook observe-header assertions, and Swagger / JSON escaping regressions
- `=Docs` Close out the root README and manual entry surfaces, including the new `docs-md` entry lane and public documentation routing notes
- `=Chore` Sync package version, framework version constant, Swagger sample metadata, and self-check tests to `0.5.68`

### v0.5.31 `Ignite Now`
> Platform-matrix refinement and README front-page closeout refresh

- `=Docs` Raise the current public baseline from `0.5.27` to `0.5.31`
- `=Docs` Realign the README banner preview width and current-version surface with the actual runtime output
- `=Docs` Refine the support matrix so `OpenHarmony x86_64`, `EulerOS Taishan/x86_64`, and `HarmonyOS arm64` are tracked separately, while reserving room for `LoongArch64`
- `=Docs` Sync manual wording, Swagger sample metadata, and self-check test version strings to `0.5.31`
- `=Chore` Sync the package version and framework version constant to `0.5.31`

### v0.5.27 `Ignite Now`
> Local release-prep refresh

- `=Docs` Raise the current public baseline from `0.5.25` to `0.5.27`
- `=Docs` Sync the current-version display in `README.md`, `README-en.md`, and `README-ru.md` to `0.5.27`
- `+Feature` Close out the default `0500` banner into the new classic style: three-part top section, `Touchpoints` wording, and the small `_Ignite <framework-version>` signature
- `+Feature` Add `Config.enablePrintSwaggerUrl`, so Swagger routes can stay enabled while the startup `Swagger UI: ...` line is hidden
- `=Docs` Sync README / README-en / README-ru / manual / Swagger sample wording for the banner, Swagger print switch, and path semantics
- `=Docs` Clarify that the current HTTPS default remains the stdx TLS path or reverse-proxy TLS termination; `jinguissl` is not documented as the default listener replacement
- `=Chore` Sync package version, Swagger sample metadata, and related tests to `0.5.27`
- `=Chore` Prepare a local `v0.5.27` tag without pushing any remote refs in this step

### v0.5.25 `Ignite Now`
> Public-closeout and multilingual sync refresh for `0500`

- `=Docs` Sync the current public baseline version to `0.5.25`
- `=Docs` Align `README.md`, `README-en.md`, and `README-ru.md` with the current repository layout, dependency syntax, and public entrypoints
- `=Docs` Keep `manual/` as the public documentation surface and continue tightening the public entrypoint and directory view
- `=Docs` Keep first-run guidance on a verifiable path instead of presenting this repository itself as a directly runnable `cjpm run` application
- `=Chore` Sync package version, Swagger sample metadata, and related tests to `0.5.25`

### v0.5.21 `Ignite Now` `Git`
As the current baseline of the `0500` group, `0.5.21` now includes:

- `+Feature` Server / Client capabilities are aligned more tightly, reducing the split between service-side and client-side utility layers
- `+Feature` Compression middleware closeout: `compressMiddleware`, `CompressConfig`, `Accept-Encoding` negotiation, `gzip/deflate`, minimum compression threshold, `skipIfNoGain`
- `+Feature` JWT middleware is now part of the mainline: `JwtConfig`, `jwtMiddleware`, claims injection, standard `WWW-Authenticate` responses
- `+Feature` `bindJsonOr400` unifies request binding failures into `invalid_json`, `invalid_payload`, and `validation_failed`
- `+Feature` `handleForTest` and `AppTestResponse` provide in-proc request assertions without manual `listen`
- `+Feature` `nameRoute` / `urlFor`, with `RouteOption.operationId` support as a direct route name
- `+Feature` `IgniteKit` for lightweight HTML / CSS / dynamic page resource mapping
- `+Feature` Minimum self-check API loop: `RequestBodySpec`, `TestOption`, `InterfaceSpec`, `App.interfaceSpecs()`
- `+Feature` Swagger semantics extended with request body metadata, response examples, and `x-ignite-test`
- `+Feature` `kmode` supports minimal mock / probe self-check responses triggered by `x-ignite-test` or `__ignite_test`, with `IGTEST-0500` marker output
- `+Feature` Sample matrix expanded and tightened: `hello`, `api`, `ignitekit`, `dualport`, `swagger`, `files`, `middleware`
- `=Fix` TLS path keeps closing out: `enableTlsPrecheck`, jinkuiSSL precheck, and stdx TLS construction / fallback paths coexist
- `=Fix` File download and Range flows now cover streaming send, `HEAD` semantics, and large-file regression paths
- `=Docs` README, samples, freeze docs, benchmark notes, and release reports are synced with the current implementation
- `=Chore` Release guard, sample compile guard, `cjlint` baseline, and server/client API freeze are wired end to end

### v0.5.01
> Early placeholder release in the `0500` group. Kept only as a numbered trace.

- `=Chore` Reserved as an early `0500` numbering placeholder
- `=Chore` Android app placeholder experiment

---

## Ignite `0400`
> Security governance integration, stepping toward production

### v0.4.71
> `0400` workspace closeout refresh

- `=Docs` Sync `cjpm.toml` and README / README-en / README-ru current-version surfaces to `0.4.71`
- `=Docs` Refine the support matrix to restore `OpenHarmony x86_64` and `EulerOS Taishan/x86_64`
- `=Docs` Backfill the Swagger `enablePrintSwaggerUrl` and path semantics in the English and Russian README copies

### v0.4.67 `Git` `CangjiePkg`
> Theoretical last release of the `0400` stage

- `=Fix` `api2` / local IP detection issue
- `=Chore` Transitional release heading into `0500` closeout

### v0.4.57 `Git` `CangjiePkg`
> Network event listening

- `+Feature` IP change listening for network interface address changes

### v0.4.47 `Git` `CangjiePkg`
> Compile-time version macro, IP ordering, Windows encoding fixes

- `+Feature` Read framework version from `cjpm.toml` at compile time
- `+Feature` `getNetworkInfo().ips` ordering for startup banner display
- `+Feature` Static SPA support: `staticSpa(prefix, root, indexFile)`
- `+Feature` `api2.getPreferredLocalIP()` helper
- `=Fix` UTF-8 decoding issue in Windows `ipconfig` output
- `=Docs` Added Russian README and refreshed English README
- `=Chore` Continued Windows / Linux compile and link optimization

### v0.4.41 `Git` `CangjiePkg`
> `kmode` and logger abstraction

- `+Feature` `Config.kmode` and `kmodeMiddleware`
- `+Feature` `Logger` interface and `DefaultLogger`, including `enableEntityLog`
- `+Feature` Scripted framework version loading from `cjpm.toml`
- `=Fix` Skip `getPreferredLocalIP` on Windows to avoid false-positive port occupancy issues
- `=Docs` README sync

### v0.4.27 `Git` `CangjiePkg`
> Config and banner system refinement

- `+Feature` `Config.appVersion` for banner-facing custom app versions
- `+Feature` Finer `Config.enablePrintRoutes` switch behavior
- `=Fix` Startup banner robustness improvements
- `=Docs` README / CHANGELOG sync
- `=Chore` Version bumped to `0.4.27`

### v0.4.07 `Git` `CangjiePkg`
> Doc sync and foundational additions

- `+Feature` Swagger UI cache control
- `+Feature` JSON helper and encoding utilities
- `+Feature` File download and Range request support
- `=Docs` Added project links and baseline docs sync
- `=Chore` Version bumped to `0.4.07`

---

## Ignite `0300`
> Service-ready shape, fuller capability surface, steadier DX

### Core capabilities

- `+Feature` **Full middleware family**
  `AccessLog`, `Favicon`, `HealthCheck`, `StaticFile`, `Proxy`,
  `RequestID`, `RateLimit`, `Idempotency`, `Redirect`, `Rewrite`,
  `ETag`, `Cache`, `BodyLimit`, `Timeout`,
  `EncryptCookie`, `Session`,
  `Security Headers + CSRF`,
  `Basic Auth`, `Key Auth`,
  plus shared helpers (`base64`, `HMAC`, random strings)
- `+Feature` **Router upgrades**
  strict route conflict detection, `removeRoute`, param validation, path normalization,
  and the full consecutive-slash fix path
- `+Feature` **Context upgrades**
  `bodyBytes` caching, response body caching,
  multipart form APIs including `FormFile` and `MultipartForm`,
  `Ctx.query()` fallback to form fields, plus `queryFromUrl()` / `queryFromForm()`
- `+Feature` **TLS and Swagger**
  TLS support, configurable Swagger UI static assets,
  and stronger multipart / form support on the HTTP client
- `+Feature` **API2 foundation**
  cross-platform `getNetworkInfo()` for startup banner display when using `0.0.0.0`
- `+Feature` **Streaming and WebSocket**
  continued hardening of the core streaming and WebSocket path
- `+Feature` **Developer experience**
  richer terminal color output and fuller MIME compatibility
- `=Docs` README refresh for middleware list and usage
- `=Chore` Added `cjlintignore.cfg` and corrected package metadata

## Ignite `0200`
> Blueprint settling, shape emerging

- `=Fix` Request context (`ctx`) behavior adjustments
- `=Fix` Foundational handling for consecutive slashes in routes
- `=Chore` Follow-up cleanup
- `=Chore` Prepared initial publish assets
- `=Chore` MIME and terminal color refinements

## Ignite `0100`
> Cangjie core, Express flavor

- Experimental project incubated locally
- `+Feature` Core-layer foundations: streaming, baseline WebSocket support, basic HTTP client capability
- `+Feature` Colored terminal output
- `+Feature` Baseline MIME compatibility
- `+Feature` Minimal request/response handling via `httpServerKit`
- `=Chore` Initial commit
- `=Chore` Project layout initialization and `.gitignore` refinement

# Notes

- `+Feature` / `=Fix` / `=Docs` / `=Chore` are kept as markers for future visualization
- `Git` `CangjiePkg` means the release was synchronized to both Git and the Cangjie package center
- Releases without both markers were not concluded as fully dual-synced releases
- `0100` to `0300` stay as stage summaries and are no longer split into finer public sub-versions
