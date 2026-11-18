import Foundation
import SwiftOpenUI
#if canImport(WebKit) && !BACKEND_GTK && (os(macOS) || os(iOS) || os(visionOS))
import WebKit

extension SwiftOpenUI.WebPage.Kind {
    /// A plugin's sign-in page (`WebAuthSheet`).
    static let webAuth = Self("web-auth")
    /// An AT Protocol sign-in tab.
    static let oauthSignIn = Self("oauth-sign-in")
}

/// Keeps one sign-in page of each kind prepared, made while the main thread
/// is idle: creating a web view on the main thread (the first one above all,
/// when WebKit registers fonts and starts its processes) is a stall at the
/// moment a sign-in opens. The plugin browser is not prepared: its store
/// carries the plugin's egress proxy from the moment it is made. Prepared pages are as
/// isolated as any: each is used once and has its own new, non-persistent
/// store.
@MainActor
enum PreparedWebPages {
    /// `defersWork` answers whether non-urgent work should wait (the app's
    /// background-work policy); meanwhile nothing is prepared ahead of time.
    static func start(defersWork: @escaping @MainActor () -> Bool = { false }) {
        PreparedWebViews.shared.defersPreparation = defersWork
        SwiftOpenUI.WebPage.prepare(.webAuth)
        SwiftOpenUI.WebPage.prepare(.oauthSignIn)
    }
}
#elseif BACKEND_GTK_WEBKIT
import WebKit

extension WebKit.WebPage.Kind {
    /// An AT Protocol sign-in tab.
    static let oauthSignIn = Self("oauth-sign-in")
}

@MainActor
enum PreparedWebPages {
    static func start(defersWork: @escaping @MainActor () -> Bool = { false }) {
        WebKit.WebPage.prepare(.oauthSignIn)
    }
}
#else
@MainActor
enum PreparedWebPages {
    /// This platform has no web pages.
    static func start(defersWork: @escaping @MainActor () -> Bool = { false }) {}
}
#endif
