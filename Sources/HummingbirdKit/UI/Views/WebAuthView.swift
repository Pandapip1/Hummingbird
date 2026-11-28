#if canImport(WebKit) && !BACKEND_GTK
import Foundation
import Observation
import SwiftOpenUI
import PlatformSupport
import WebKit

@MainActor
struct WebAuthSheet: View {
    let spec: WebAuthSpec
    let onFinish: (SourceAuth?) -> Void
    @State private var session: WebAuthSession

    init(spec: WebAuthSpec, onFinish: @escaping (SourceAuth?) -> Void) {
        self.spec = spec
        self.onFinish = onFinish
        _session = State(wrappedValue: WebAuthSession(spec: spec, onFinish: onFinish))
    }

    var body: some View {
        // GTK's presented-window host does not currently deliver SwiftUI task
        // or appearance callbacks reliably. Starting here is idempotent and
        // ensures completion/cookie polling is active as soon as the sheet is
        // rendered. Completion and cancellation both stop the task.
        let _ = session.start()
        NavigationStack {
            VStack(spacing: 0) {
                SwiftOpenUI.WebView(session.page)
                // A web view has no intrinsic content size. Give presented
                // windows an initial proposal while still allowing them to
                // fill whatever space the platform provides.
                .frame(
                    minWidth: 320, maxWidth: .infinity,
                    minHeight: 320, maxHeight: .infinity
                )
                .ignoresSafeArea(edges: .bottom)
                if session.credentialsReady {
                    HStack {
                        Text("Credentials ready").font(.headline)
                        Spacer()
                        Button("Done") { Task { await session.finish() } }
                    }
                    .padding()
                    .foregroundStyle(.white)
                    .background(Color.black.opacity(0.85))
                }
            }
                .navigationTitle(spec.title)
                .detailNavigationStyle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { session.cancel() } }
                    if !spec.hasExplicitCompletion {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { Task { await session.finish() } }
                        }
                    }
                }
                .onDisappear { session.stop() }
        }
    }
}

@MainActor
@Observable
final class WebAuthSession {
    let page: SwiftOpenUI.WebPage
    private(set) var credentialsReady = false
    private let dataStore: WKWebsiteDataStore
    private let spec: WebAuthSpec
    private let onFinish: (SourceAuth?) -> Void
    private var headers: [String: [String: String]] = [:]
    private var cookies: [String: [String: String]] = [:]
    private var completionSeen: Bool
    private var userAgent: String?
    private var finished = false
    private var clickedLoginButton = false
    private var pollingTask: Task<Void, Never>?

    init(spec: WebAuthSpec, onFinish: @escaping (SourceAuth?) -> Void) {
        self.spec = spec
        self.onFinish = onFinish
        completionSeen = spec.completionURL == nil
        dataStore = .nonPersistent()
        var configuration = SwiftOpenUI.WebPage.Configuration()
        configuration.websiteDataStore = dataStore
        // The plugin's sign-in user agent, unless it contradicts the engine
        // that renders the page, which identity providers refuse to sign in.
        configuration.identity = .coherent(requested: spec.userAgent)
        #if DEBUG
        if spec.debugPresentsUserAgentAsIs { configuration.identity = spec.userAgent.map(BrowserIdentity.requested) }
        #endif
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.captureScript.replacingOccurrences(of: "__CAPTURE_CHANNEL__", with: UUID().uuidString),
            injectionTime: .atDocumentStart, forMainFrameOnly: false
        ))
        // Every frame stays within the sheet's own hosts. With no UI
        // delegate, WebKit opens no popups or new windows either.
        page = SwiftOpenUI.WebPage(configuration: configuration,
                                   navigationDecider: WebAuthNavigationDecider(spec: spec))
        if let html = spec.html {
            page.load(html: html, baseURL: spec.startURL ?? URL(string: "about:blank")!)
        } else {
            page.load(spec.startURL)
        }
    }

    func start() {
        guard pollingTask == nil else { return }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard await self?.pollOnce() == true else { return }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func stop() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    private func pollOnce() async -> Bool {
        guard !finished else { return false }
        await inspectPage()
        return !finished
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        page.stopLoading()
        pollingTask?.cancel()
        onFinish(nil)
    }

    func finish() async {
        guard !finished else { return }
        await inspectPage()
        guard !finished else { return }
        finished = true
        page.stopLoading()
        pollingTask?.cancel()
        onFinish(SourceAuth(cookieMap: cookies, headers: headers, userAgent: userAgent ?? spec.userAgent))
    }

    private func inspectPage() async {
        guard let url = page.url else { return }
        #if DEBUG
        if let probe = spec.debugProbe,
           let report = try? await page.callJavaScript(Self.probeScript, arguments: ["account": probe.account, "secret": probe.secret]) as? String {
            probe.report(report)
        }
        #endif
        checkCompletion(url)
        if let snapshot = try? await page.callJavaScript(Self.snapshotScript) as? String,
           let data = snapshot.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            userAgent = object["userAgent"] as? String ?? userAgent
            for item in object["requests"] as? [[String: Any]] ?? [] {
                guard item["completed"] as? Bool == true,
                      let rawURL = item["url"] as? String, let url = URL(string: rawURL) else { continue }
                var requestHeaders: [String: String] = [:]
                for (name, value) in item["headers"] as? [String: Any] ?? [:] {
                    requestHeaders[name] = String(describing: value)
                }
                recordHeaders(requestHeaders, url: url)
                // Some plugins complete at a fetch/XHR API endpoint. Required
                // headers must come from this successful request, not an
                // earlier failed or unrelated request.
                if spec.hasCompletionHeaders(requestHeaders, url: url) { checkCompletion(url) }
            }
        }

        if !clickedLoginButton, page.url != nil, let selector = spec.loginButtonSelector,
           selector.range(of: "^[a-zA-Z\\-\\.#:_ ]*$", options: .regularExpression) != nil {
            clickedLoginButton = true
            _ = try? await page.callJavaScript(
                "const element = document.querySelector(selector); if (element) { element.click(); }",
                arguments: ["selector": selector]
            )
        }

        for cookie in await dataStore.httpCookieStore.allCookies() {
            let host = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            guard spec.mayExportCredentials(for: host) else { continue }
            if spec.cookiesExclOthers && !spec.cookiesToFind.contains(cookie.name) { continue }
            let domain = cookie.domain.hasPrefix(".") ? cookie.domain : "." + cookie.domain
            cookies[domain.lowercased(), default: [:]][cookie.name] = cookie.value
        }
        if satisfied() { credentialsReady = true }
    }

    private func recordHeaders(_ requestHeaders: [String: String], url: URL) {
        guard let host = url.host?.lowercased(), spec.mayExportCredentials(for: host) else { return }
        if let allowed = spec.allowedDomains, !allowed.isEmpty,
           !allowed.contains(where: { domainMatches(host: host, domain: $0.lowercased()) }) { return }
        for (rawName, value) in requestHeaders {
            let name = rawName.lowercased()
            if name == "authorization", value == "undefined" { continue }
            if spec.headersToFind.contains(where: { $0.lowercased() == name }) {
                headers[host, default: [:]][name] = value
            }
            for (domain, names) in spec.domainHeadersToFind where domainMatches(host: host, domain: domain) {
                if names.contains(where: { $0.lowercased() == name }) {
                    headers[domain, default: [:]][name] = value
                }
            }
        }
    }

    private func checkCompletion(_ url: URL) {
        if !completionSeen, spec.matchesCompletion(url) { completionSeen = true }
    }

    private func satisfied() -> Bool {
        guard completionSeen, spec.hasExplicitCompletion else { return false }
        let foundHeaderNames = Set(headers.values.flatMap(\.keys))
        for name in spec.headersToFind where !foundHeaderNames.contains(name.lowercased()) { return false }
        for (domain, names) in spec.domainHeadersToFind {
            let found = headers[domain] ?? [:]
            for name in names where found[name.lowercased()] == nil { return false }
        }
        let foundCookieNames = Set(cookies.values.flatMap(\.keys))
        for name in spec.cookiesToFind where !foundCookieNames.contains(name) { return false }
        return true
    }

    /// Applies `WebAuthSpec.allowsNavigation` to every navigation, redirects included.
    @MainActor
    private final class WebAuthNavigationDecider: SwiftOpenUI.WebPage.NavigationDeciding {
        let spec: WebAuthSpec
        init(spec: WebAuthSpec) { self.spec = spec }

        func decidePolicy(for action: SwiftOpenUI.WebPage.NavigationAction) -> SwiftOpenUI.WebPage.NavigationActionPolicy {
            spec.allowsNavigation(to: action.request.url) ? .allow : .cancel
        }
    }

    private static let captureScript = #"""
    (() => {
      if (window.__hummingbirdAuthCapture) return;
      window.__hummingbirdAuthCapture = [];
      const channel = '__CAPTURE_CHANNEL__';
      // Each frame has a separate JS global. Forward cross-origin iframe
      // events to the top frame, whose queue is drained by the native poller.
      if (window === window.top) window.addEventListener('message', event => {
        if (event.data && event.data.channel === channel && event.data.request)
          window.__hummingbirdAuthCapture.push(event.data.request);
      });
      const record = (url, headers) => {
        try {
          const request = {url, headers, completed: true};
          if (window === window.top) window.__hummingbirdAuthCapture.push(request);
          else window.top.postMessage({channel, request}, '*');
        } catch (_) {}
      };
      const originalFetch = window.fetch;
      if (originalFetch) window.fetch = function(input, init) {
        let url;
        const headers = {};
        try {
          url = String(new URL(input && input.url !== undefined ? input.url : String(input), document.baseURI));
          const source = (init && init.headers) || (input && input.headers);
          if (source && typeof source.forEach === 'function') source.forEach((value, name) => headers[name] = value);
          else if (Array.isArray(source)) source.forEach(pair => headers[pair[0]] = pair[1]);
          else if (source) Object.keys(source).forEach(name => headers[name] = source[name]);
        } catch (_) {}
        return originalFetch.apply(this, arguments).then(response => {
          if (response.ok && url) record(url, headers);
          return response;
        });
      };
      const open = XMLHttpRequest.prototype.open;
      const setHeader = XMLHttpRequest.prototype.setRequestHeader;
      const send = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(method, url) {
        this.__hb = {url: String(new URL(url, document.baseURI)), headers: {}};
        return open.apply(this, arguments);
      };
      XMLHttpRequest.prototype.setRequestHeader = function(name, value) { if (this.__hb) this.__hb.headers[name] = value; return setHeader.apply(this, arguments); };
      XMLHttpRequest.prototype.send = function() {
        const request = this.__hb;
        if (request) {
          this.addEventListener('loadend', () => {
            if (this.status >= 200 && this.status < 300) record(request.url, request.headers);
          }, {once: true});
        }
        return send.apply(this, arguments);
      };
    })();
    """#

    private static let snapshotScript = #"""
    const requests = window.__hummingbirdAuthCapture || [];
    window.__hummingbirdAuthCapture = [];
    return JSON.stringify({requests, userAgent: navigator.userAgent});
    """#

    #if DEBUG
    /// Signs the test account in, one step per poll (address, then password,
    /// then the first profile on YouTube's profile picker), and reports what
    /// the page exposes and shows, with the account's address replaced and
    /// whether a password is typed in (screenshots wait until it isn't).
    private static let probeScript = #"""
    const setValue = (input, value) => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(input, value);
      input.dispatchEvent(new Event('input', {bubbles: true}));
      input.dispatchEvent(new Event('change', {bubbles: true}));
    };
    const visible = (element) => element && element.offsetParent !== null;
    window.__hummingbirdProbe = window.__hummingbirdProbe || {};
    const done = window.__hummingbirdProbe;
    const identifier = document.querySelector('#identifierId, input[type=email], input[name=identifier]');
    const password = document.querySelector('input[type=password][name=Passwd], input[type=password]');
    if (visible(identifier) && !done.identifier) {
      done.identifier = true;
      setValue(identifier, account);
      setTimeout(() => (document.querySelector('#identifierNext button, #identifierNext') || {click() {}}).click(), 400);
    } else if (visible(password) && !done.password) {
      done.password = true;
      setValue(password, secret);
      setTimeout(() => (document.querySelector('#passwordNext button, #passwordNext') || {click() {}}).click(), 400);
    } else if (/channel_switcher/.test(location.href) && !done.profile) {
      const profile = document.querySelector('a[href*="/signin"], ytm-channel-switcher-item-renderer a, a[href*="authuser"]');
      if (profile) { done.profile = true; profile.click(); }
    }
    const text = document.body ? document.body.innerText.replace(/\s+/g, ' ') : '';
    return JSON.stringify({
      url: location.origin + location.pathname, ua: navigator.userAgent, platform: navigator.platform,
      chrome: typeof window.chrome, touch: navigator.maxTouchPoints,
      inputs: [...document.querySelectorAll('input')].filter(visible).map(i => i.type + '#' + i.id).join(','),
      passwordFilled: !!(password && password.value),
      text: text.split(account).join('<account>').slice(0, 400)
    });
    """#
    #endif
}

#endif
