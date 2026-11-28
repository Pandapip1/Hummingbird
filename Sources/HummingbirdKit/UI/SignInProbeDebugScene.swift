#if DEBUG
import Foundation
import SwiftOpenUI

/// UI test of the YouTube plugin's sign-in sheet as Google sees it
/// (`HUMMINGBIRD_DEBUG_SCENE=sign-in-probe`): the real sheet, with the
/// plugin's published sign-in settings, in its own isolated store.
/// `HUMMINGBIRD_DEBUG_PROBE_UA=as-requested` presents the plugin's user
/// agent as it is (Google refuses it on iOS); otherwise the sheet presents
/// what ships, a coherent identity. A test account, if the test passes one
/// (`HUMMINGBIRD_DEBUG_PROBE_ACCOUNT`, `_SECRET`), is signed in; the report
/// never carries the secret, nor the address.
@MainActor
struct SignInProbeDebugScene: View {
    @State private var report = ""

    private static let spec: WebAuthSpec? = {
        let json = #"""
        {"name":"Youtube","id":"35ae969a-a7db-11ed-afa1-0242ac120002","version":375,"author":"FUTO",
         "description":"Sign-in probe","sourceUrl":"https://plugins.grayjay.app/Youtube/YoutubeConfig.json",
         "allowUrls":["youtube.com","m.youtube.com","www.youtube.com","youtu.be","s.youtube.com","consent.youtube.com",
                      "youtubei.googleapis.com","www.google.com","google.com",".googlevideo.com","jnn-pa.googleapis.com"],
         "authentication":{
           "userAgent":"Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.6099.230 Mobile Safari/537.36",
           "completionUrl":"https://m.youtube.com/youtubei/v1/guide?*",
           "loginUrl":"https://accounts.google.com/ServiceLogin?service=youtube&uilel=3&passive=true&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26app%3Ddesktop%26hl%3Den%26next%3Dhttps%253A%252F%252Fwww.youtube.com%252Fchannel_switcher&hl=en&ec=65620",
           "headersToFind":["authorization"],"domainHeadersToFind":{".youtube.com":["authorization"]},
           "cookiesToFind":["SIDCC"],"cookiesExclOthers":false}}
        """#
        guard let config = try? JSONDecoder().decode(PluginConfig.self, from: Data(json.utf8)),
              var spec = WebAuthSpec.login(for: config) else { return nil }
        // "as-requested": the plugin's user agent as it is, as before the sheet
        // kept identities coherent. Otherwise what ships.
        spec.debugPresentsUserAgentAsIs = ProcessInfo.processInfo.environment["HUMMINGBIRD_DEBUG_PROBE_UA"] == "as-requested"
        return spec
    }()

    private var probedSpec: WebAuthSpec? {
        guard var spec = Self.spec else { return nil }
        let report = $report
        let environment = ProcessInfo.processInfo.environment
        spec.debugProbe = (account: environment["HUMMINGBIRD_DEBUG_PROBE_ACCOUNT"] ?? "",
                           secret: environment["HUMMINGBIRD_DEBUG_PROBE_SECRET"] ?? "",
                           report: { report.wrappedValue = $0 })
        return spec
    }

    var body: some View {
        VStack(spacing: 0) {
            // What the page exposes and shows, for the test to read without
            // querying the web content.
            Text(report).font(.caption2).lineLimit(6).accessibilityIdentifier("sign-in-probe-report")
            if let spec = probedSpec {
                WebAuthSheet(spec: spec) { auth in
                    // Names only: what the plugin would be handed, never its values.
                    let headers = auth?.headers.values.flatMap(\.keys).sorted() ?? []
                    let cookies = auth?.cookieMap.values.flatMap(\.keys).sorted() ?? []
                    report = auth == nil ? "SIGN-IN CANCELLED" : "SIGNED IN headers=\(headers) cookies=\(cookies.count)"
                }
            } else {
                Text("The probe's sign-in settings didn't decode")
            }
        }
    }
}
#endif
