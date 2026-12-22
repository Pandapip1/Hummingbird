# Linux platform abstractions: three decisions

Status: proposed, nothing implemented. Each section gives the cause, the
options with their costs, and a recommendation. The decisions are the
maintainer's.

## Where this comes from

The Linux GTK package (`hummingbird-gtk`, built by the nixos repo with
Swift 6.4) fails to compile in HummingbirdKit, after the SwiftOpenUI and
ATAppSync fixes on branch `work/pandapipbot/linux-compat-isolation`. The
pre-commit hook builds the GTK backend on macOS only, so these errors never
showed. A Linux-target compile check is a separate backlog item.

Three of the failure groups are one mistake each: Linux has SwiftOpenUI
stand-in modules named `WebKit` and `Security`, so `canImport(WebKit)` and
`canImport(Security)` are true on Linux and the Apple code path is chosen
where the Apple framework does not exist.

The remaining errors are mechanical and need no decision: `@Observable` and
`@ObservationIgnored` (`import Observation`), `HTTPURLResponse` and
`URLResponse` (`import FoundationNetworking`), `sysconf` returning `Int`
(`UMPMediaCache.swift`), `startAccessingSecurityScopedResource` called from a
detached task (`FeedScreens.swift`), and `NSURLAuthenticationMethodServerTrust`
unavailable in swift-corelibs-foundation (`HostHTTP.swift`; this one touches
the plugin egress design, so it is listed under "Not decided here").

Rules applied: no platform branches in shared code, real OS differences live
behind one abstraction with one implementation per platform (Principle 7);
fix the mechanism, not the instance (1); no hidden repair or fallback (2);
remove what is replaced (10); the plugin containment in
`PluginSecurity.md` fails closed.

## 1. The plugin browser on Linux (`PluginBrowserPackage`)

Cause. `PluginBrowserPackage` is a hidden `WKWebView` with a per-plugin
`WKContentRuleList`, an egress proxy on the `WKWebsiteDataStore`, a script
message handler for callbacks, and `inactiveSchedulingPolicy`. It already has
an `#else` stub (`isSupported = false`), and `PluginSecurity.md` says GTK has
no plugin browser. The guard is `canImport(WebKit)`, which is true on Linux
because SwiftOpenUI's `WebKit` module has `WebPage`, `WKWebsiteDataStore`,
`WKUserScript` and `WKUserContentController`, but no `WKWebView`,
`WKNavigationDelegate`, script messages, content rules or proxy
configuration. So Linux takes the WKWebView path and fails.

| Option | What changes | Cost |
| --- | --- | --- |
| A. Use the stub on Linux | Guard on the real framework: the file compiles the WKWebView path where the Apple WebKit exists, the stub elsewhere. Plugins that need the `Browser` package are reported unsupported, as the design already says. | Smallest. Some plugins do not run on Linux. No containment weakened. The guard is a platform test in shared code, so it needs one named switch (for example an `isAppleWebKit` condition in one place) rather than repeating `#if os`. |
| B. Implement on SwiftOpenUI `WebPage` | Port `BrowserSession` to `WebPage` and `callJavaScript`. | Not possible without C: `WebPage` has no script message handler (the plugin callback channel), no content rule list, no proxy. Without those the containment table cannot be met, and shipping the browser without them contradicts "fails closed". |
| C. A and then extend the GTK backend | Add WebKitGTK shims (network session proxy, `WebKitUserContentFilter`, script message handler) to SwiftOpenUI, then B. | Largest. Gives plugin parity and keeps containment, but it is a feature, not a build fix. WebKitGTK has user content filters and `webkit_network_session_set_proxy_settings`, so it is feasible. |

Recommendation: A now, C as its own backlog item if Linux plugins that need
the browser matter. Never B alone.

Questions:
1. Is "no plugin browser on Linux for now" acceptable (A)?
2. If yes, is C wanted later, or is Linux permanently without browser plugins?

## 2. RSA signature verification (`ScriptSignature.verify`)

Cause. `verify` has two paths: Security.framework (`SecKeyCreateWithData`,
`SecKeyVerifySignature`) under `canImport(Security)`, and swift-crypto
`_CryptoExtras` `_RSA.Signing` otherwise. `canImport(Security)` is true on
Linux (SwiftOpenUI's stand-in, which has `SecItem` only), so Linux takes the
Apple path. `_CryptoExtras` is already a dependency on non-Apple platforms
(`Package.swift`, `condition: .when(platforms: nonApple)`).

| Option | What changes | Cost |
| --- | --- | --- |
| A. Swap the guard to `canImport(_CryptoExtras)` | Same two paths, chosen by which library is linked. | Smallest. Two implementations of the same check stay, with two sets of behaviours to keep equal (padding, key parsing, error cases). |
| B. One path: `_CryptoExtras` everywhere | Verification always uses `_RSA.Signing.PublicKey(derRepresentation:)` and `isValidSignature(... .insecurePKCS1v1_5)`. Delete the Security path and `rsaPublicKeyBody(fromSPKI:)` (its only job is converting SPKI for `SecKey`). Make `_CryptoExtras` unconditional. | One behaviour on every platform, less code. Adds `_CryptoExtras` (BoringSSL RSA) to Apple builds: binary size and the `scripts/check-app-store-symbols` check must pass. Needs the existing signer test (`testSignerScriptOutputVerifies`) and the SPKI cases to prove the same results as before, run against the old path first. |
| C. Give SwiftOpenUI's `Security` stand-in `SecKey` | Implement `SecKeyCreateWithData` and `SecKeyVerifySignature` on Linux. | Writes and owns a crypto API shim to keep a path that B deletes. Not recommended. |

Recommendation: B. It matches "one behaviour everywhere" and removes code.
Fall back to A only if the App Store symbol check or size rules out
`_CryptoExtras` on Apple.

Questions:
3. B (one path) or A (two paths, smaller step)?
4. If B, are existing signed plugins' real signatures to be used as
   fixtures for the before and after comparison?

## 3. The credential vault (`accounts()`)

Cause. `KeychainCredentialStore` calls `fallback.accounts()` for the
login-keychain fallback (revoke, list, migrate). `PlatformCredentialVault`
defines `accounts()` only `#if !os(Linux)`, and the fallback exists only
where `CredentialStorageMode.optInFallback` is non-nil, which is macOS only.
On Linux `fallback` is always `nil`, but its type is
`PlatformCredentialVault?`, so the calls still have to type-check.

| Option | What changes | Cost |
| --- | --- | --- |
| A. Implement `accounts()` on Linux | Enumerate Secret Service items by attribute (libsecret search, attributes only) in the stand-in and the vault. | Real code for a method no Linux caller reaches, because there is no fallback store on Linux. Untestable end to end, so it would be dead and unproven. |
| B. Capability protocol | Add `ListableCredentialVault: CredentialDataVault { func accounts() throws -> [String] }` in the SwiftOpenUI vault file. `PlatformCredentialVault` conforms where it can enumerate; Hummingbird's `fallback` becomes `(any ListableCredentialVault)?`. | No `#if` in Hummingbird, no dead code, the type says what the fallback needs. The conditional conformance sits in the platform layer (SwiftOpenUI), where platform differences belong. Small. |
| C. Put `accounts()` in `CredentialDataVault` | Every vault must enumerate. | Forces A, or a throwing "not supported" stub, which is a repair step. Not recommended. |

Recommendation: B.

Questions:
5. B, or do you want enumeration on Linux for another reason (for example
   cleaning up probe items)?

## Not decided here

- `HostHTTP.swift:665` uses `NSURLAuthenticationMethodServerTrust` to answer
  server-trust challenges "as usual". swift-corelibs-foundation does not
  offer it. The plugin egress design says Linux `URLSession` ignores proxy
  settings (see the DNS TOCTOU row of `PluginSecurity.md`), so the answer
  belongs with that design: what Linux does for server trust and pinning is a
  separate question to bring after the three above.

## Backlog

- Linux-target compile check in the pre-commit hook and CI (a Linux build of
  `Hummingbird-gtk`, through the nix package or a Linux builder), so Linux
  breakage is caught when it is introduced.
- Upstream the SwiftOpenUI fixes (`nonisolated` Compat helpers,
  `Foundation.DateComponents`, `isolated deinit` in `GTKWebView`). Sending
  needs approval.
- Build the Linux GTK package again and re-enable it on edamame (nixos
  `programs.hummingbird-gtk.enable`), then bump the pin.
