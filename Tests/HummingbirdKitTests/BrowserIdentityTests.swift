import XCTest
import PlatformSupport

/// Sign-in pages present an identity coherent with the WebKit engine that
/// renders them (SwiftOpenUI's `BrowserIdentity`): Google refused the YouTube
/// plugin's Android Chrome user agent on iOS ("This browser or app may not be
/// secure"). A coherent request is kept; an incoherent one becomes the
/// platform's browser in the form factor asked for.
final class BrowserIdentityTests: XCTestCase {
    private let androidChrome = "Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.6099.230 Mobile Safari/537.36"
    private let desktopChrome = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    private let iPhoneSafari = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
    private let macSafari = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private let iOSChrome = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0.6778.73 Mobile/15E148 Safari/604.1"
    private let linuxSafari = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private let linuxFirefox = "Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0"

    func testAndroidChromeOnIOSBecomesMobileSafari() {
        XCTAssertEqual(BrowserIdentity.coherent(requested: androidChrome, on: .iOS), .platformBrowser(mobile: true))
    }

    func testAndroidChromeOnTheMacStaysMobile() {
        // Another engine and system: the Mac's own browser, still mobile, so
        // the plugin's mobile pages (and its completion URL) are kept.
        XCTAssertEqual(BrowserIdentity.coherent(requested: androidChrome, on: .macOS), .platformBrowser(mobile: true))
    }

    func testDesktopChromeOnTheMacBecomesDesktopSafari() {
        XCTAssertEqual(BrowserIdentity.coherent(requested: desktopChrome, on: .macOS), .platformBrowser(mobile: false))
    }

    func testDesktopSafariOnTheMacIsKept() {
        XCTAssertEqual(BrowserIdentity.coherent(requested: macSafari, on: .macOS), .requested(macSafari))
    }

    func testIPhoneSafariOnIOSIsKept() {
        XCTAssertEqual(BrowserIdentity.coherent(requested: iPhoneSafari, on: .iOS), .requested(iPhoneSafari))
    }

    func testIPhoneSafariOnTheMacIsAnotherSystem() {
        XCTAssertEqual(BrowserIdentity.coherent(requested: iPhoneSafari, on: .macOS), .platformBrowser(mobile: true))
    }

    func testChromeOnIOSIsWebKitAndKept() {
        XCTAssertEqual(BrowserIdentity.coherent(requested: iOSChrome, on: .iOS), .requested(iOSChrome))
    }

    func testDesktopRequestOnIOSIsKeptAsIPadSafariDoes() {
        XCTAssertEqual(BrowserIdentity.coherent(requested: macSafari, on: .iOS), .requested(macSafari))
    }

    func testGTKKeepsWebKitOnLinuxAndReplacesOtherEngines() {
        XCTAssertEqual(BrowserIdentity.coherent(requested: linuxSafari, on: .linux), .requested(linuxSafari))
        XCTAssertEqual(BrowserIdentity.coherent(requested: linuxFirefox, on: .linux), .platformBrowser(mobile: false))
        XCTAssertEqual(BrowserIdentity.coherent(requested: androidChrome, on: .linux), .platformBrowser(mobile: true))
    }

    func testNoRequestIsThePlatformsBrowser() {
        XCTAssertEqual(BrowserIdentity.coherent(requested: nil, on: .iOS), .platformBrowser(mobile: true))
        XCTAssertEqual(BrowserIdentity.coherent(requested: "", on: .macOS), .platformBrowser(mobile: false))
    }
}
