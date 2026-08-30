# Changelog

All notable changes to this project are documented here. Format loosely
follows [Keep a Changelog](https://keepachangelog.com/).

## [1.0.0]

Initial release of `react-native-ssl-pinning-v2`, a maintained fork of
[`react-native-ssl-pinning`](https://github.com/MaxToyberman/react-native-ssl-pinning)
(forked at its `1.6.0`, published under a new package name/version to
avoid colliding with the original).

### Changed

- **iOS: AFNetworking replaced with Alamofire.** AFNetworking was
  deprecated and archived by its maintainers in 2023 with no further
  releases; Alamofire is their own recommended successor. Certificate
  pinning, public-key pinning, `disableAllSecurity`, multipart `FormData`
  uploads, and the DEBUG-only request/response observers all preserve
  their existing behavior. See
  [`docs/MIGRATION_AFNETWORKING_TO_ALAMOFIRE.md`](./docs/MIGRATION_AFNETWORKING_TO_ALAMOFIRE.md)
  for the full before/after mapping.
- **Breaking: minimum iOS deployment target raised from 9.0 to 12.0**, a
  requirement of the certificate/public-key trust-evaluation APIs used by
  the Alamofire integration (`SecCertificateCopyKey`). Apps still
  targeting iOS 9–11 cannot adopt this release.
- Package renamed/republished as `react-native-ssl-pinning-v2`; the public
  JS API (`fetch`, `getCookies`, `removeCookieByName`) is unchanged, so
  upgrading from `react-native-ssl-pinning` is otherwise a drop-in
  dependency swap.

### Added

- `docs/ARCHITECTURE.md` — design and certificate/public-key pinning
  explainer.
- `docs/MAINTENANCE.md` — deprecated-items and improvement checklist.
- `docs/MIGRATION_AFNETWORKING_TO_ALAMOFIRE.md` — migration record and
  verification checklist for the AFNetworking → Alamofire swap.

### Known gaps at release time

Not yet verified: this release has not been build-tested against a real
Xcode/CocoaPods toolchain (`pod install` + manual smoke tests for cert
pinning, public-key pinning, `disableAllSecurity`, multipart upload, and
debug observers). See the checklist in
`docs/MIGRATION_AFNETWORKING_TO_ALAMOFIRE.md` before relying on this
release in production. Other pre-existing items (no test suite, `q`
dependency, old React Native bridge architecture, etc.) are tracked in
`docs/MAINTENANCE.md` and are unchanged by this release.
