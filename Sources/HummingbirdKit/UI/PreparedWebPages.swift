import Foundation
import SwiftOpenUI

/// The kinds of web page the app prepares ahead of time.
enum PreparedPageKind {
    /// A plugin's sign-in page (`WebAuthSheet`).
    static let webAuth = "web-auth"
    /// An AT Protocol sign-in tab.
    static let oauthSignIn = "oauth-sign-in"
}

/// Keeps one sign-in page of each kind prepared, made while the main thread
/// is idle: creating a web view on the main thread (the first one above all,
/// when WebKit registers fonts and starts its processes) is a stall at the
/// moment a sign-in opens. Prepared pages are as isolated as any: each is used
/// once and has its own new, non-persistent store. The plugin browser is not
/// prepared: its store carries the plugin's egress proxy from the moment it
/// is made.
@MainActor
enum PreparedWebPages {
    /// `defersWork` answers whether non-urgent work should wait (the app's
    /// background-work policy); meanwhile nothing is prepared ahead of time.
    static func start(defersWork: @escaping @MainActor () -> Bool = { false }) {
        WebPagePreparation.defersPreparation = defersWork
        WebPagePreparation.prepare(PreparedPageKind.webAuth)
        WebPagePreparation.prepare(PreparedPageKind.oauthSignIn)
    }
}
