# react-native-ssl-pinning — Architecture & Design

## 1. What this library does

`react-native-ssl-pinning` is a React Native native module that provides a
drop-in replacement for `fetch()` which performs HTTP(S) requests over a
connection that is **SSL/TLS pinned**: the app refuses to trust the server
unless the certificate (or public key) it presents matches a certificate /
key that was bundled into the app ahead of time.

It exposes three JS functions (`index.js`, typed in `index.d.ts`):

| Function | Purpose |
|---|---|
| `fetch(url, options, callback?)` | Performs a pinned (or unpinned) HTTP request. Returns a `Promise` (via the `q` library) and optionally supports a Node-style callback. |
| `getCookies(domain)` | Reads cookies stored by the native layer for a domain. |
| `removeCookieByName(name)` | Deletes a cookie by name across all stored domains. |

Under the hood, each platform implements pinning with its own native HTTP
stack:

- **Android** (`android/src/main/java/com/toyberman/`): a `ReactContextBaseJavaModule` (`RNSslPinningModule`) that builds and drives an **OkHttp3** `OkHttpClient`, using OkHttp's `CertificatePinner` (public-key pinning) or a custom `X509TrustManager` built from bundled `.cer` files (certificate pinning).
- **iOS** (`ios/RNSslPinning/`): an Objective-C `RCTBridgeModule` (`RNSslPinning`) that calls into a small Swift wrapper (`RNSslPinningNetworking.swift`) driving **Alamofire**'s `Session`, configured with a `ServerTrustManager` using `PinnedCertificatesTrustEvaluator` or `PublicKeysTrustEvaluator`. (Previously AFNetworking's `AFURLSessionManager`/`AFSecurityPolicy` — migrated after AFNetworking was deprecated/archived by its maintainers in 2023.)

The module is a classic (old-architecture) React Native **Native Module**
exposed via the bridge — there is no TurboModule/Fabric (New Architecture)
implementation.

## 2. High-level design

```
┌─────────────────────────────────────────────────────────────────┐
│  JS layer (index.js / index.d.ts)                                 │
│  - normalizes headers (case sensitivity)                          │
│  - wraps native callback in a Q promise                           │
│  - attaches .json()/.text() helpers + .url onto the response      │
└───────────────────────────┬───────────────────────────────────────┘
                             │ React Native Bridge (NativeModules.RNSslPinning)
              ┌──────────────┴──────────────┐
              ▼                              ▼
┌───────────────────────────┐   ┌───────────────────────────────┐
│ Android native module      │   │ iOS native module               │
│ RNSslPinningModule.java     │   │ RNSslPinning.m                  │
│  - routes to OkHttpUtils    │   │  - calls RNSslPinningNetworking │
│  - manages CookieJar        │   │    (Swift, wraps Alamofire)     │
│  - builds Request, callback │   │  - handles multipart/body       │
└───────────┬─────────────────┘   └───────────────┬─────────────────┘
            ▼                                      ▼
┌───────────────────────────┐   ┌───────────────────────────────┐
│ OkHttpUtils.java            │   │ Alamofire (ServerTrustManager)  │
│  - CertificatePinner (PK)   │   │  - PinnedCertificatesEvaluator   │
│  - X509TrustManager (cert)  │   │  - PublicKeysTrustEvaluator      │
│  - per-domain client cache  │   │  - DisabledTrustEvaluator (off)  │
└───────────────────────────┘   └───────────────────────────────┘
```

Request flow (both platforms follow the same shape):

1. JS calls `fetch(url, options)`.
2. The native module inspects `options.disableAllSecurity`, `options.sslPinning`, `options.pkPinning` to decide which security policy/trust manager to build.
3. A native HTTP client (OkHttp on Android, Alamofire's `Session` via the `RNSslPinningNetworking` Swift wrapper on iOS) is configured with that policy and used to perform the request.
4. The response (status, headers, body) is marshalled back across the bridge as a plain JS object; on Android success/failure routes through `okhttp3.Callback`, on iOS through Alamofire's `.responseData` completion handler.
5. JS wraps the raw object in a `Response`-like shape with `.json()` / `.text()` convenience methods and resolves/rejects a promise.

## 3. Detailed design

### 3.1 JS bridge layer (`index.js`)

- Lower-cases header keys by default (`caseSensitiveHeaders: false`), matching typical HTTP semantics but silently mutating what the caller passed in.
- Uses `Q` (a pre-ES6 promise library) to build the returned promise and to optionally `nodeify` it into an error-first callback — this is legacy: native `Promise` supports everything needed here.
- Normalizes the native response: if the native side returns a raw string, it's wrapped as `{ bodyString }`; `.json()` and `.text()` are added as methods on the plain object (not a real `Response`/`Headers` Web API surface — no `.ok`, `.statusText`, `.blob()`, streamed bodies, etc.).
- Errors and successes are distinguished by the shape of the first callback argument (`err`) — the same object shape carries both success and error data.

### 3.2 Android native module

**`RNSslPinningModule`** (`ReactMethod`s exposed to JS):

- `fetch(hostname, options, callback)` — the main entry point.
  - Extracts domain name from the URL (`getDomainName`).
  - Chooses a client:
    - `disableAllSecurity: true` → `OkHttpUtils.buildDefaultOHttpClient` (no pinning, default trust store).
    - `sslPinning.certs` present → `OkHttpUtils.buildOkHttpClient`, which picks certificate or public-key pinning based on `pkPinning`.
    - Neither → rejects with `"sslPinning key was not added"`.
  - Builds an OkHttp `Request` via `OkHttpUtils.buildRequest` (headers, method, body — string, JSON, or multipart `FormData`).
  - Executes asynchronously (`client.newCall(request).enqueue(...)`), translates the OkHttp `Response` into a `WritableMap` (`status`, `headers`, `bodyString` or base64 `data`), and invokes the JS callback.
- `getCookies` / `removeCookieByName` — operate over an in-memory `ConcurrentHashMap<String, List<Cookie>>` (`cookieStore`) that is populated by a custom `CookieJar` implementation wired into every OkHttp client. Cookies are also forwarded into RN's own `ForwardingCookieHandler` so they interoperate with RN's built-in `fetch`/`XMLHttpRequest` cookie jar.

**`OkHttpUtils`** (the actual pinning logic):

- `buildOkHttpClient` — for a given domain:
  - **Public-key pinning** (`pkPinning: true`): builds an OkHttp `CertificatePinner` from `sha256/...` base64 pin strings (`initPublicKeyPinning`).
  - **Certificate pinning** (default): loads `.cer` files bundled under `android/app/src/main/assets/<name>.cer`, adds them to an in-memory `KeyStore`, derives a `TrustManagerFactory` → `X509TrustManager`, and installs a custom `SSLContext` (`initSSLPinning`).
  - Adds an `HttpLoggingInterceptor` and an optional caller-supplied `Interceptor` (`addInterceptorForDebug`) **only when `BuildConfig.DEBUG` is true** — this is the "custom debug interceptor" feature.
  - **Caches one `OkHttpClient` per domain** (`clientsByDomain`, a plain `HashMap`) so pinning setup isn't repeated per request; `timeoutInterval` is applied by cloning the client (`client.newBuilder()...`) per request.
- `buildDefaultOHttpClient` — a single shared client with no pinning, used when `disableAllSecurity` is set.
- `buildRequest` — builds headers/body, including multipart `FormData` support (`buildFormDataRequestBody`) that mirrors RN's `FormData._parts` internal shape.

### 3.3 iOS native module

**`RNSslPinning`** (`RCT_EXPORT_METHOD`s) drives an **Alamofire** `Session`
via a small Swift wrapper (`RNSslPinningNetworking.swift`) — as of this
migration, iOS no longer depends on AFNetworking (deprecated/archived by its
maintainers since 2023-01-17; they publicly recommended Alamofire as the
successor).

- `fetch:obj:callback:` — the main entry point.
  - Reads `pkPinning`/`disableAllSecurity`/`method`/`timeoutInterval`/`headers`/`body` from the options object — `obj[@"sslPinning"]` (the JS-supplied cert list) is still **never read anywhere in `RNSslPinning.m`**; this behavior is unchanged by the migration. See §4.5 for what this means in practice.
  - Delegates the actual pinning-mode selection to `RNSslPinningNetworking.makeSession(host:pkPinning:disableAllSecurity:)`, which builds an Alamofire `ServerTrustManager` scoped to the request's host:
    - `disableAllSecurity` → `DisabledTrustEvaluator()` for that host (no trust evaluation at all).
    - `pkPinning: true` → `PublicKeysTrustEvaluator`, built from `SecCertificateCopyKey(_:)` on each bundled cert's public key.
    - default → `PinnedCertificatesTrustEvaluator`, comparing against the full bundled certificate.
  - Certificates are still sourced by scanning every `.cer` file at the app bundle's resource root (`Bundle.main.paths(forResourcesOfType: "cer", inDirectory: nil)`) — the same non-recursive, bundle-wide scan `AFSecurityPolicy certificatesInBundle:` used to perform, so the iOS pinning behavior documented in §4.1/§4.5 is unchanged by this migration; only the underlying trust-evaluation library changed.
  - Dispatches either a normal request (`performRequest:`, → `RNSslPinningNetworking.performRequest:pkPinning:disableAllSecurity:completion:`) or a multipart upload (`performMultipartRequest:`, → `RNSslPinningNetworking.performMultipartRequest:pkPinning:disableAllSecurity:parts:completion:`) depending on the body shape. Both apply `.validate(statusCode: 200..<300)` before calling back, preserving the old AFNetworking behavior where a non-2xx response was treated as an "error" callback arg (carrying the response body) rather than a success.
  - Supports optional, DEBUG-only `requestObserver` / `responseObserver` blocks (set via class methods `setRequestObserver:` / `setResponseObserver:`) that let a host app tap into outgoing requests/incoming responses for debugging — mirrors the Android debug interceptor feature. Unchanged by the migration; the observer still receives the real `NSHTTPURLResponse`.
- `getCookies:` / `removeCookieByName:` — operate directly on `NSHTTPCookieStorage.sharedHTTPCookieStorage` (the system-wide cookie jar), unlike Android's private in-memory store. Not part of the Alamofire migration — these never touched AFNetworking.

One behavioral improvement from the migration worth noting: `disableAllSecurity` is now expressed as an explicit, single, host-scoped `DisabledTrustEvaluator()` rather than the old pairing of two independently-settable booleans (`allowInvalidCertificates` + `validatesDomainName`). That pairing was flagged in `docs/MAINTENANCE.md` as a footgun (easy to leave a validation gap by setting one but not the other); Alamofire's `ServerTrustManager` API makes "trust nothing" and "trust with pinning" mutually exclusive, structurally-enforced choices per host.

### 3.4 Options contract (`index.d.ts`)

```ts
interface Options {
  body?: string | object;
  responseType?: 'text' | 'base64';
  credentials?: string;          // accepted but not used by either native impl
  headers?: Header;
  method?: 'DELETE' | 'GET' | 'POST' | 'PUT';
  pkPinning?: boolean;
  sslPinning: { certs: string[] };  // required on Android; ignored on iOS (bundle-scanned instead)
  timeoutInterval?: number;
  disableAllSecurity?: boolean;
  caseSensitiveHeaders?: boolean;
}
```

Notable asymmetry: `sslPinning.certs` is **required by the TS type** but iOS
never reads it at all (it just needs *some* `.cer` files present anywhere in
the bundle) — the JS API pretends the two platforms behave identically when
they don't. See §4.5 below for what this means in practice.

## 4. Certificate pinning vs. public key pinning

Both techniques defend against the same threat: a Certificate Authority (CA)
being compromised or coerced (or a malicious/enterprise MITM proxy with a
trusted root installed on-device) issuing a certificate for your domain that
a client would normally trust. Pinning tells the client "don't trust *any*
valid chain — trust only *this specific* cert/key."

### 4.1 How pinning bypasses the OS trust store (no CA required)

A common point of confusion: does the pinned certificate need to be issued
by a CA the device already trusts, or can it be a self-signed cert the OS
would normally reject? **It can be either — and, critically, a self-signed
cert works *without* first manually installing it as a trusted root on the
device.** This library's own README instructs exactly that workflow: pull a
cert straight off a server with `openssl s_client`, drop the `.cer` into the
app, and it works — no "add trusted certificate" step in iOS Settings or
Android's system/user CA store is ever required.

This works because pinning doesn't add an extra check *on top of* the
normal OS trust-chain walk — it **replaces** that walk with the app's own
comparison logic, at the exact point in the TLS handshake where trust is
normally decided:

- **Android** (`OkHttpUtils.initSSLPinning`): builds a brand-new, empty
  `KeyStore` (`keyStore.load(null, null)` — *not* the system trust store),
  adds only the bundled `.cer` file(s) to it, derives a `TrustManagerFactory`
  → `X509TrustManager` from that isolated keystore, and installs a custom
  `SSLContext` built from that trust manager. When OkHttp performs the
  handshake, it asks *this* trust manager "do you trust this server cert?" —
  the answer depends solely on whether the server's cert matches what's in
  the app-local keystore. The system-wide Android trust store (`/system/etc/
  security/cacerts` plus user-added certs) is never consulted for this
  connection.
- **iOS** (`RNSslPinningNetworking.makeSession`, Alamofire's `ServerTrustManager`
  with `PinnedCertificatesTrustEvaluator`/`PublicKeysTrustEvaluator`):
  intercepts the TLS server-trust authentication challenge and compares the
  server's presented certificate (or, in public-key mode, its extracted
  public key, via `SecCertificateCopyKey`) directly against the `.cer` files
  bundled into the app, instead of letting the OS's default
  `SecTrustEvaluate` chain-of-trust walk (which would consult the Keychain's
  trusted root list) make the decision. (Prior to the Alamofire migration,
  `AFSecurityPolicy`/`AFURLSessionManager` performed this same interception;
  the mechanism — and the "no OS trust store consulted" behavior — is
  unchanged, only the library implementing it changed.)

The practical upshot: **the only place a pinned certificate needs to be
"installed" is inside the app bundle itself** — `android/app/src/main/
assets/<name>.cer` on Android, the Xcode target's bundled resources on iOS.
No device-level trust configuration is needed or used, for CA-signed or
self-signed certs alike. This is precisely *why* pinning is effective
against a compromised/coerced CA: since the OS trust path is bypassed
entirely, a rogue cert that the OS *would* accept is still rejected if it
doesn't match the app's own pinned value — and, symmetrically, a self-signed
cert the OS *would* reject is accepted if it does match.

One nuance this implies for iOS specifically (detailed further in §4.5):
because the trust evaluator pulls its trusted set from *every* `.cer` file in
the bundle rather than a per-call JS list, pinning on iOS is an
app-bundle-wide decision made at build time, not a per-request one made at
call time the way it is on Android.

### 4.2 Certificate pinning (`sslPinning`, `pkPinning: false`)

The app embeds a full copy of the server's leaf (or intermediate) certificate
and only accepts a TLS handshake if the server presents that *exact*
certificate (Android: matched via a custom `X509TrustManager`/`KeyStore`;
iOS: `AFSSLPinningModeCertificate`, byte-for-byte cert comparison).

**Pros**
- Simple mental model: "this exact cert, or fail."
- No dependency on correctly computing key hashes.

**Cons**
- **Brittle to renewal.** Certificates expire (typically 90 days–1 year with
  modern CAs like Let's Encrypt). Every renewal changes the certificate
  bytes, so the pin breaks — the app must ship an update with the new cert
  *before* the old one expires, or it goes dark for that domain.
- Couples the mobile release cycle to the TLS certificate lifecycle, which
  is operationally painful for backend teams.
- No rotation flexibility: if the CA or serial changes for any reason, pins
  break immediately.

### 4.3 Public key pinning (`sslPinning` + `pkPinning: true`)

Instead of pinning the whole certificate, the app pins a hash
(`sha256/base64...`) of the certificate's **public key** (Android: OkHttp
`CertificatePinner`; iOS: `AFSSLPinningModePublicKey`, which extracts and
compares the `SubjectPublicKeyInfo`).

**Pros**
- **Survives certificate renewal** as long as the same key pair is reused
  when the cert is reissued — a common and recommended CA practice.
- Enables safer pin rotation: a server operator can generate a *new* key
  pair in advance, publish both old and new pins, ship the app update, then
  switch the server to the new key — a standard "pin two, deploy, rotate"
  pattern (RFC 7469 / former HPKP guidance).
- Decouples pin lifetime from certificate lifetime.

**Cons**
- Requires extracting/recomputing the SPKI hash correctly (a common source
  of misconfiguration — see the README's own "turn on pinning with a broken
  config and read the failure log" workaround, which exists precisely
  because getting the hash right by hand is error-prone).
- Still requires **at least one backup pin** to be safe: if the only pinned
  key is lost/rotated without warning (e.g., a security incident forcing an
  unplanned key change), the app becomes unable to reach the server until
  updated — this library does not enforce a minimum/backup pin count.
- On iOS specifically, this library does not accept pins from JS for public
  key mode any differently from certificate mode in a meaningful way — it
  pins against whatever certs are in the app bundle, so "public key
  pinning" on iOS is really "certificate pinning, but comparing keys
  instead of full certs" — the operational flexibility of true pin rotation
  still requires bundling the *new* certificate ahead of time.

### 4.4 `disableAllSecurity`

An escape hatch that turns pinning (and, on iOS, hostname validation and
invalid-certificate rejection) off entirely. Necessary for local
development against self-signed/staging certs, but it is a foot-gun: it is
a boolean deep inside a request-options object with no separate build-time
guard, so a debug-only flag left set in a shared code path can silently ship
to production and disable TLS trust validation for that request.

### 4.5 What the Android/iOS `sslPinning.certs` asymmetry means in practice

Since §4.1 establishes that pinning works by substituting the app's own
trust logic for the OS's, it matters *where* that trust logic gets its list
of "certs I accept" from — and the two platforms differ here in a way that's
easy to miss as a consumer of this library:

- **Android**: the trusted set is built **per call**, from exactly the
  filenames in `options.sslPinning.certs` for that request's domain
  (`OkHttpUtils.buildOkHttpClient`, cached per-domain in `clientsByDomain`).
  Two different `fetch()` calls to two different domains, each passing its
  own cert list, get two independently-scoped trust managers.
- **iOS**: the trusted set is **fixed at app-build time** as "every `.cer`
  file anywhere in the compiled app bundle," regardless of what (if
  anything) you pass to `sslPinning.certs` in that specific `fetch()` call.
  There is no per-call or per-domain scoping — if the app bundles certs for
  both a production and a staging domain, both are simultaneously part of
  the trusted set for *every* pinned iOS request the app makes.

Consequences for anyone building against this library:

1. You cannot dynamically choose "use this cert only for this request" on
   iOS the way you can on Android — the JS `sslPinning.certs` array is
   effectively decorative there (kept only to satisfy the shared
   `Options` TypeScript type).
2. Bundling certs for multiple environments/domains into one iOS app is
   safe from a false-trust standpoint (a server's own cert still has to
   match one of the bundled ones — bundling `staging.cer` doesn't let an
   attacker impersonate the production domain), but it does mean you lose
   the ability to *scope* which cert is expected for which domain the way
   Android's per-domain client cache does.
3. This is consistent with the README's own install instructions (iOS:
   "drag `mycert.cer` to Xcode project... no extra step needed for public
   key pinning") — the docs and the native code agree; the mismatch is
   purely in the cross-platform JS API surface implying a single shared
   contract that only Android actually honors.

### 4.6 General pinning trade-offs (both techniques)

| Pros | Cons |
|---|---|
| Defeats CA compromise / mis-issuance | Risk of "bricking" connectivity if pins aren't rotated correctly before expiry/rotation |
| Defeats malicious/corporate MITM proxies that install trusted root CAs | Adds operational coupling between app release cadence and TLS infrastructure changes |
| Raises the bar for on-device traffic interception (debugging/RE) | Does not protect against a compromised device (root/jailbreak can still bypass pinning, including in this library, since `disableAllSecurity` and the native trust logic are reachable from JS/Frida-instrumented runtimes) |
| Works well for a small number of first-party API domains | Poor fit for apps that talk to many third-party domains (large CDNs, OAuth providers, etc.) — pin maintenance overhead scales with domain count |
| Lets you connect to self-signed/dev certs without any OS-level trust installation (§4.1) | Since the OS trust store is bypassed, your app — not the OS/CA ecosystem — is now fully responsible for getting the trust decision right; there's no safety net if a self-signed dev cert or stale pin ships to production |

