# Migration record: iOS AFNetworking → Alamofire

Status: **Implemented, not yet build-verified.** Source changes are
complete; a real `pod install` + Xcode build and the manual smoke tests
below still need to run in an environment with the iOS toolchain (not
available in the session that authored this migration).

## Why

AFNetworking (`RNSslPinning.podspec` pinned `~> 4.0`) was officially
deprecated and archived by its maintainers on 2023-01-17, with no further
releases; they publicly recommended migrating to Alamofire. This was
tracked as a 🔴 priority item in [`MAINTENANCE.md`](./MAINTENANCE.md).

Two replacements were evaluated — native `URLSession` vs. Alamofire — see
the comparison and reasoning in the [chat-derived decision, summarized
below]. The chosen direction, confirmed by the maintainer before
implementation, was **Alamofire**, specifically its purpose-built
`ServerTrustManager` with `PinnedCertificatesTrustEvaluator` /
`PublicKeysTrustEvaluator`, because these map almost 1:1 onto the prior
`AFSSLPinningModeCertificate` / `AFSSLPinningModePublicKey` modes and avoid
hand-writing new `SecTrust` challenge-handling code in a security-critical
path — this repo already had real pinning-adjacent bugs (the
`allowInvalidCertificates`/`validatesDomainName` misconfiguration under
`disableAllSecurity`, shadowed variables in the old
`performMultipartRequest:`), and reusing a maintained, widely-used trust
evaluator lowers the odds of repeating that class of mistake versus writing
fresh TLS trust code from scratch.

| | Native `URLSession` | Alamofire (chosen) |
|---|---|---|
| Dependency footprint | Zero third-party dependency | Third-party, but foundation-backed and actively maintained (v5.12.0, May 2026) |
| Pinning support | Hand-write `SecTrust` evaluation in a `URLSessionDelegate` challenge callback | Ships tested `PinnedCertificatesTrustEvaluator`/`PublicKeysTrustEvaluator` |
| Risk of reintroducing security bugs | Higher — new hand-rolled TLS trust code | Lower — reuses battle-tested trust evaluation |
| `disableAllSecurity` footgun | Fully on us to guard | `DisabledTrustEvaluator()` is an explicit, per-host, structurally-separate choice — harder to half-set than the old boolean pair |

## What changed (as implemented)

| File | Change |
|---|---|
| `RNSslPinning.podspec` | `s.dependency "AFNetworking", "~> 4.0"` → `s.dependency "Alamofire", "~> 5.12"`. Bumped `s.platform` to iOS 12.0 (required for `SecCertificateCopyKey`, used in public-key pin extraction). Added `s.swift_version = "5.0"` and `s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }` for Obj-C/Swift interop. `s.source_files` now includes `*.swift`. |
| `ios/RNSslPinning/RNSslPinningNetworking.swift` *(new)* | `@objc(RNSslPinningNetworking)` wrapper. `performRequest:pkPinning:disableAllSecurity:completion:` and `performMultipartRequest:pkPinning:disableAllSecurity:parts:completion:` build an Alamofire `Session` via `makeSession(host:pkPinning:disableAllSecurity:)`, apply `.validate(statusCode: 200..<300)`, and call back with `(HTTPURLResponse?, Data?, NSError?)` — deliberately the *real* `HTTPURLResponse` object (toll-free bridged to `NSHTTPURLResponse`) so the Obj-C side and the debug response-observer need no reconstruction logic. |
| `ios/RNSslPinning/RNSslPinning.m` | Removed all `AFSecurityPolicy`/`AFURLSessionManager`/`AFHTTPRequestSerializer` usage. `fetch:obj:callback:` no longer builds a policy/manager — it just extracts `pkPinning`/`disableAllSecurity` booleans and threads them into `performRequest:`/`performMultipartRequest:`, which now call `RNSslPinningNetworking`. Removed now-dead `isFilePart:`/`appendFormDataFilePart:` Obj-C helpers (multipart part-walking moved into Swift's `appendParts`). Request/response observer logic (`setRequestObserver:`/`setResponseObserver:`, DEBUG-gated) and cookie methods (`getCookies:`/`removeCookieByName:`, which never touched AFNetworking) are unchanged. |
| `docs/ARCHITECTURE.md` | §1 summary, §2 diagram/flow, and §3.3 updated to describe Alamofire instead of AFNetworking. §4.1 updated to describe the trust-bypass mechanism in terms of the new evaluator classes, explicitly noting the mechanism itself (bypassing the OS trust store) is unchanged — only the library changed. |
| `docs/MAINTENANCE.md` | The "replace AFNetworking" 🔴 item and the corresponding roadmap line marked done, with a note that `DisabledTrustEvaluator` is a structural improvement over the old boolean pair for `disableAllSecurity` (though still not build-mode guarded — that item stays open). |
| `README.md` | Two prose mentions of AFNetworking corrected to Alamofire. |

## Explicitly out of scope

- Android (`OkHttpUtils`/`RNSslPinningModule`) — untouched; already on
  actively-maintained OkHttp3.
- The JS layer (`index.js`/`index.d.ts`) — no public API changes; this is a
  native-implementation-only swap.
- New Architecture / TurboModule migration — tracked separately in
  `docs/MAINTENANCE.md`.
- `disableAllSecurity`'s *reachability* from JS — unchanged (still a
  per-request boolean, no build-mode guard added). Only its native
  implementation changed.
- iOS's bundle-wide `.cer` scanning behavior (vs. Android's per-call cert
  list) — deliberately preserved as-is; see `docs/ARCHITECTURE.md` §4.5.
  Not something this migration was scoped to fix.

## Preserved behavior (verified by inspection, not yet by build/test)

- Non-2xx responses are still treated as an "error" callback argument
  (carrying `status`/`headers`/`bodyString`), matching the old
  AFNetworking behavior where `AFHTTPResponseSerializer`'s default
  `acceptableStatusCodes` (200–299) turned non-2xx into an `NSError` — now
  reproduced explicitly via `.validate(statusCode: 200..<300)`.
- `responseType: "base64"` handling, header casing, and the
  `bodyString`/`data` response shape sent to JS are byte-for-byte the same
  logic, just fed by Alamofire's response instead of AFNetworking's.
- DEBUG-only request/response observers still fire with the real
  `NSURLRequest`/`NSHTTPURLResponse` objects at the same points in the flow.
- Multipart `FormData` field/file handling (`_parts` walking, `uri`/`path`,
  `name`/`fileName`, mime `type`) ported 1:1 into Swift's `appendParts`.

## Verification checklist (not yet run — no iOS toolchain in this session)

1. **Build check**: `pod install` in a scratch/example RN iOS app (or this
   library's own `ios/` project) against the updated podspec; confirm the
   `Alamofire` pod resolves and the app target builds, including the
   auto-generated `RNSslPinning-Swift.h` bridging header.
2. **Certificate pinning**: bundle a `.cer` for a real domain (per the
   README's `openssl s_client` instructions), issue a `GET` via `fetch()`,
   confirm success. Then bundle a wrong/expired cert and confirm the
   request fails with a pinning error, not a crash.
3. **Public key pinning**: repeat with `pkPinning: true` and a
   `sha256/...` hash pin — success and failure paths.
4. **`disableAllSecurity: true`** against a self-signed/staging endpoint —
   confirm it still connects.
5. **Multipart `FormData` upload** (mirroring the README's file-upload
   example) — confirm fields and the file part arrive correctly
   server-side.
6. **DEBUG-only `setRequestObserver:`/`setResponseObserver:`** — confirm
   blocks still fire with the same request/response objects and timing.
7. **Cookies** (`getCookies`/`removeCookieByName`) — unaffected by this
   migration, but worth one smoke check since they share the module file.

## Traceability

- Full planning session and per-step reasoning: see the conversation this
  migration was authored in (Alamofire vs. `URLSession` analysis, plan
  review, implementation).
- Working plan file used during implementation:
  `/Users/uma/.claude/plans/synthetic-zooming-storm.md` (local to the
  authoring machine — not part of this repo; this document is the durable,
  in-repo record).
