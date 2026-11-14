// Copyright 2026 Skip
import XCTest
import Foundation
@testable import SkipWeb
#if SKIP
import androidx.webkit.WebSettingsCompat
import androidx.webkit.WebViewFeature
#endif

#if SKIP || os(iOS)
final class WebsiteModeIdentityTests: XCTestCase {
    // Robolectric has no installed Chromium provider. Reflection keeps this fixture out of
    // device tests, where the real WebView supplies its version and metadata support.
    /* SKIP INSERT:
    @org.junit.Before
    fun seedRobolectricUserAgent() {
        if (isRobolectric) {
            Class.forName("org.robolectric.shadows.ShadowWebSettings")
                .getMethod("setDefaultUserAgent", String::class.java)
                .invoke(null, "Mozilla/5.0 (Linux; Android 16; Test; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/153.0.8010.36 Mobile Safari/537.36")
        }
    }

    @org.junit.After
    fun resetRobolectricUserAgent() {
        if (isRobolectric) {
            Class.forName("org.robolectric.shadows.ShadowWebSettings")
                .getMethod("reset").invoke(null)
        }
    }
    */

    @MainActor
    func testDesktopIdentityUsesInstalledChromiumMajor() {
        let defaultAgent = "Mozilla/5.0 (Linux; Android 16; SM-S721U Build/example; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/153.0.8010.36 Mobile Safari/537.36"
        let major = WebWebsiteModeController.chromiumMajor(defaultAgent: defaultAgent, providerVersion: "152.0.0.0")
        XCTAssertEqual(major, "153")
        XCTAssertEqual(WebWebsiteModeController.chromeDesktopAgent(major: major!),
            "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/153.0.0.0 Safari/537.36")
        XCTAssertEqual(WebWebsiteModeController.chromiumMajor(defaultAgent: "unknown", providerVersion: "154.1.2.3"), "154")
        XCTAssertNil(WebWebsiteModeController.chromiumMajor(defaultAgent: "unknown", providerVersion: nil))
    }

    #if SKIP
    // SKIP INSERT: @androidx.test.annotation.UiThreadTest
    @MainActor
    func testAbsentWebsitePolicyLeavesIdentityUntouched() {
        let id = "no-policy-\(UUID().uuidString)"
        let configuration = WebEngineConfiguration(customUserAgent: "CustomAgent")
        let engine = WebView.preparePersistentEngine(id: id, configuration: configuration)
        defer { WebView.removePersistentWebView(id: id) }
        let settings = engine.webView.settings
        let wideViewport = settings.useWideViewPort
        let overview = settings.loadWithOverviewMode
        XCTAssertFalse(WebWebsiteModeController().apply(url: URL(string: "https://desktop.example")!, engine: engine))
        XCTAssertEqual(settings.userAgentString, "CustomAgent")
        XCTAssertEqual(settings.useWideViewPort, wideViewport)
        XCTAssertEqual(settings.loadWithOverviewMode, overview)
    }

    // SKIP INSERT: @androidx.test.annotation.UiThreadTest
    @MainActor
    func testMobileDesktopMobileRestoresMatchingNativeIdentity() {
        let id = "identity-\(UUID().uuidString)"
        let configuration = WebEngineConfiguration()
        configuration.desktopWebsiteForURL = { url in url.host == "desktop.example" }
        let engine = WebView.preparePersistentEngine(id: id, configuration: configuration)
        defer { WebView.removePersistentWebView(id: id) }
        let settings = engine.webView.settings
        let wideViewport = settings.useWideViewPort
        let overview = settings.loadWithOverviewMode
        let controller = WebWebsiteModeController()
        let mobileURL = URL(string: "https://mobile.example")!
        let desktopURL = URL(string: "https://desktop.example")!
        let expected = android.webkit.WebSettings.getDefaultUserAgent(engine.webView.context)
        let originalMetadata = WebViewFeature.isFeatureSupported(WebViewFeature.USER_AGENT_METADATA)
            ? WebSettingsCompat.getUserAgentMetadata(settings) : nil
        XCTAssertFalse(controller.apply(url: mobileURL, engine: engine))
        XCTAssertEqual(settings.userAgentString, expected)
        if let originalMetadata {
            XCTAssertEqual(WebSettingsCompat.getUserAgentMetadata(settings), originalMetadata)
        }
        XCTAssertTrue(controller.apply(url: desktopURL, engine: engine))
        XCTAssertTrue(settings.userAgentString.contains("X11; Linux x86_64"))
        if originalMetadata != nil {
            let metadata = WebSettingsCompat.getUserAgentMetadata(settings)
            XCTAssertEqual(metadata.platform, "Linux")
            XCTAssertFalse(metadata.isMobile)
        }
        XCTAssertFalse(controller.apply(url: mobileURL, engine: engine))
        XCTAssertEqual(settings.userAgentString, expected)
        XCTAssertEqual(settings.useWideViewPort, wideViewport)
        XCTAssertEqual(settings.loadWithOverviewMode, overview)
        if let originalMetadata {
            XCTAssertEqual(WebSettingsCompat.getUserAgentMetadata(settings), originalMetadata)
        }
    }

    // SKIP INSERT: @androidx.test.annotation.UiThreadTest
    @MainActor
    func testExplicitMobileOverrideSurvivesDesktopRoundTrip() {
        let id = "custom-identity-\(UUID().uuidString)"
        let configuration = WebEngineConfiguration(customUserAgent: "CustomAgent")
        configuration.desktopWebsiteForURL = { url in url.host == "desktop.example" }
        let engine = WebView.preparePersistentEngine(id: id, configuration: configuration)
        defer { WebView.removePersistentWebView(id: id) }
        let controller = WebWebsiteModeController()
        XCTAssertTrue(controller.apply(url: URL(string: "https://desktop.example")!, engine: engine))
        XCTAssertFalse(controller.apply(url: URL(string: "https://mobile.example")!, engine: engine))
        XCTAssertEqual(engine.webView.settings.userAgentString, "CustomAgent")
    }
    #endif
}
#endif
