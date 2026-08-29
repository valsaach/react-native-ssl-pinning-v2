# Maintenance & Improvement Checklist

This is a working checklist of deprecated/risky items and recommended
improvements, based on a review of the current codebase (v1.6.0). Organized
by severity so it can double as a roadmap.

## 🔴 Deprecated / at-risk dependencies (fix first)

- [ ] **iOS: replace AFNetworking.** AFNetworking (`RNSslPinning.podspec` pins `~> 4.0`) has had no significant release in years and is widely considered legacy in the iOS community; Apple's own guidance has pointed toward `URLSession` directly for a long time. Its `AFSecurityPolicy` pinning implementation has also had historical CVEs/bypass issues (e.g., pinning being bypassable when `allowInvalidCertificates`/`validatesDomainName` are misconfigured — which this library itself sets to insecure values under `disableAllSecurity`, see `RNSslPinning.m`). Migrating to native `URLSession` + `URLSessionDelegate`'s `didReceiveChallenge` for pinning removes an unmaintained third-party dependency and fixes the current architecture's reliance on "scan the app bundle for certs" (no per-request cert list like Android has).
- [ ] **JS: drop the `q` promise library.** `index.js` builds on `Q.defer()` / `Q.fcall()` purely to get `.nodeify()`-style optional-callback support. Native `Promise` (plus a small manual callback wrapper) covers this with zero runtime dependency. `q` has been in maintenance mode for years.
- [ ] **Old React Native architecture only.** The module is implemented as a legacy Bridge `NativeModule` (`ReactContextBaseJavaModule` / `RCTBridgeModule`), not a TurboModule/Fabric-compatible module. React Native's roadmap is moving to the New Architecture by default; this library will need a TurboModule (codegen'd spec, `NativeSslPinning.ts`) and, if it exposes any views (it doesn't currently), Fabric support to keep working as the old bridge is phased out.
- [ ] **Install instructions are for RN < 0.60 manual linking.** README still documents `react-native link` and manual Xcode/gradle wiring; RN 0.60+ autolinking has made this the primary path for years, and the README's own note ("for RN 0.60.0 or later use react-native-ssl-pinning@latest") suggests the doc itself hasn't been fully reconciled. Trim manual-linking instructions or clearly mark them as legacy/pre-0.60 only.
- [ ] **CI publish workflow uses Node 10.** `.github/workflows/npm-publish.yml` pins `node-version: 10.0.0`, which is long past EOL (April 2021) and unsupported by current npm/yarn tooling; bump to an actively supported LTS.

## 🟠 Security & correctness gaps

- [ ] **No enforced backup pin / minimum pin count.** Neither platform requires more than one pin. A single-pin deployment risks bricking connectivity on unplanned key/cert rotation — see [ARCHITECTURE.md §4.2](./ARCHITECTURE.md#42-public-key-pinning-sslpinning--pkpinning-true). Consider validating `certs.length >= 2` (with an explicit opt-out) and documenting the "pin current + pin next" rotation pattern in the README.
- [ ] **`disableAllSecurity` is a silent, per-request footgun.** It's a plain boolean in the same options bag as everything else, with no build-mode guard (e.g., "only allowed when `__DEV__`"). Recommend the module refuse to honor `disableAllSecurity` in release/production builds (mirroring the `BuildConfig.DEBUG` guard already used for the debug interceptor), or at minimum log a loud warning.
- [ ] **iOS ignores the JS `sslPinning.certs` value.** Android reads the cert *filenames* from JS and loads exactly those `.cer` files; iOS scans the entire app bundle for `.cer`/`.der` files regardless of what's passed from JS (`AFSecurityPolicy certificatesInBundle:`). This is a cross-platform behavior mismatch that the shared `Options` TypeScript type hides — either make iOS respect the passed cert list, or update `index.d.ts`/README to call out the platform difference explicitly.
- [ ] **Errors are swallowed via `printStackTrace()`.** `OkHttpUtils.initSSLPinning` and `Utilities.copyInputStreamToFile` catch broad `Exception`/`IOException` and only `printStackTrace()` — a malformed/missing `.cer` file fails *silently* into a `null` trust manager, which then NPEs later (`sslContext.getSocketFactory()` in `buildOkHttpClient` when `initSSLPinning` returns `null`). Should surface a clear rejected-promise error back to JS (e.g., "certificate `cert1.cer` not found in assets/") instead of crashing or silently misconfiguring TLS.
- [ ] **Potential NPE on Android response body.** `RNSslPinningModule.fetch`'s `onResponse` calls `okHttpResponse.body().bytes()` without a null check; OkHttp can return a null body for some responses (e.g., certain redirects/204s), which would throw inside the callback with no `try/catch`.
- [ ] **Static mutable state without full synchronization.** `OkHttpUtils.clientsByDomain` is a plain `HashMap` (not thread-safe) written from `buildOkHttpClient`, which can be invoked concurrently from multiple in-flight `fetch()` calls on different threads; should be a `ConcurrentHashMap` (the pattern is already used correctly for `cookieStore` in `RNSslPinningModule`). Likewise `sslContext` is a single static field reused/overwritten across concurrent pinning setups for different domains.
- [ ] **iOS `performMultipartRequest:` has shadowed/duplicated local variables** (`httpResp`, `bodyString`, `statusCode` declared twice in the same completion block in `RNSslPinning.m`) — dead code left over from a refactor; harmless today but a maintenance trap.
- [ ] **No hostname validation option surfaced beyond "on" or "fully off."** iOS's `disableAllSecurity` path explicitly sets `validatesDomainName = NO`; there's no middle ground (e.g., pin the key but still validate hostname/expiry independently) exposed to JS.
- [ ] **No certificate expiry / revocation awareness.** Neither platform warns the app (at runtime or build time) when a bundled pinned certificate is nearing expiration — a common cause of pinning-induced outages.

## 🟡 API design & DX improvements

- [ ] **Not a real `Response`/`fetch` polyfill.** The returned object only has `.json()`/`.text()`, no `.ok`, `.status` checks are manual, no `.blob()`/streaming, and headers aren't a `Headers`-like object (just a plain map). Consider aligning closer to the WHATWG `fetch` `Response` shape so it's a closer drop-in.
- [ ] **`credentials` option is declared in `index.d.ts` but unused** by both native implementations — either implement it (e.g., wiring to cookie/credential inclusion behavior) or remove it from the type to stop misleading consumers.
- [ ] **No TypeScript types for the debug interceptor / observer APIs** (`OkHttpUtils.addInterceptorForDebug`, iOS `setRequestObserver:`/`setResponseObserver:`) since those are native-only entry points not exposed through `index.d.ts` — fine since they're invoked from native host code, but worth a short "Native API" doc section since they're easy to miss.
- [ ] **Silent header lower-casing by default** (`caseSensitiveHeaders` defaults to `false` in `index.js`) mutates caller-provided header casing without being obvious from the function signature; worth calling out prominently in the README (it already documents the opt-out, but not the default behavior's surprise potential for e.g. `SOAPAction`-style APIs).
- [ ] **No `AbortController`/cancellation support** — a long-standing gap versus the standard `fetch` API; requests can't be cancelled once issued from JS.

## 🟢 Testing, tooling & process

- [ ] **No test suite.** `package.json`'s `test` script is a placeholder (`echo "Error: no test specified" && exit 1`). At minimum, add JS-level unit tests for `index.js` (header normalization, response wrapping, error paths) and consider native instrumentation tests for the Android pinning logic (e.g., verifying `buildOkHttpClient` throws/handles missing cert files correctly).
- [ ] **No linting/formatting config** visible for JS or native code — adding ESLint/Prettier for JS and checkstyle/swiftlint-equivalent (or Objective-C clang-format) for native code would catch issues like the duplicated-variable bug in `RNSslPinning.m` earlier.
- [ ] **No CHANGELOG.md.** Version bumps aren't documented beyond git log / npm publish commit messages; consider adopting Keep a Changelog format, especially given the security-sensitive nature of this library (users need to know when pinning behavior itself changes).
- [ ] **License holder metadata is a placeholder.** `RNSslPinning.podspec` sets `s.author = { "author" => "author@domain.cn" }` — cosmetic, but worth fixing for a library that's otherwise attributed to a real maintainer in `package.json`.
- [ ] **README debug-interceptor section is undocumented in `index.d.ts`/TypeScript consumers** — it's Java/Obj-C-only, which is fine, but the README should clarify this is a *native* integration point, not something reachable from the JS `fetch()` call, to avoid confusion.

## Suggested prioritized roadmap

1. Harden error handling (NPE/null-body/null-trust-manager paths) — low effort, prevents crashes.
2. Guard `disableAllSecurity` against accidental production use.
3. Reconcile Android/iOS pin-list behavior (or document the divergence loudly).
4. Add a minimal test suite + linting to CI so future changes don't regress pinning logic silently.
5. Plan the AFNetworking → `URLSession` migration (bigger effort, biggest long-term payoff: removes an unmaintained dependency from the security-critical path).
6. Plan New Architecture (TurboModule) support ahead of React Native fully retiring the old bridge.
7. Drop `q`, tidy the JS API surface closer to standard `fetch`.
