// Copyright 2023-2026 Skip
// SPDX-License-Identifier: MPL-2.0
#if os(iOS) && !SKIP
import XCTest
import WebKit
@testable import SkipWeb

/// Checks compiled WebKit behavior, since accepted rule JSON can still match no domains.
@MainActor
final class WebContentBlockerWhitelistTests: XCTestCase {
    private final class RecordingController: WKUserContentController {
        var removedLists = 0
        override func remove(_ contentRuleList: WKContentRuleList) {
            removedLists += 1
            super.remove(contentRuleList)
        }
    }

    func testSharedControllerKeepsItsInstalledRulesDuringAnAllowedLoad() async throws {
        let server = try WebsiteDataTestServer()
        let url = try await server.start()
        defer { server.stop() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try #"[{"trigger":{"url-filter":"unused"},"action":{"type":"block"}}]"#
            .write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let controller = RecordingController()
        let nativeConfig = WKWebViewConfiguration()
        nativeConfig.userContentController = controller
        let config = WebEngineConfiguration(contentBlockers: .init(iOSRuleListPaths: [file.path]))
        config.navigationDelegate = NavigationPolicyRecorder { _, _ in .allowWithContentBlockingException }
        let first = WebEngine(configuration: config, webView: WKWebView(frame: .zero, configuration: nativeConfig))
        var sibling: WebEngine? = WebEngine(configuration: config, webView: WKWebView(frame: .zero, configuration: nativeConfig))
        try await first.load(url: url)
        withExtendedLifetime(sibling) {}
        XCTAssertEqual(controller.removedLists, 0)
        sibling = nil
        try await first.load(url: url)
        XCTAssertGreaterThan(controller.removedLists, 0)
    }

    func testPermittedDocumentStillAppliesItsCosmeticRules() async throws {
        let server = try WebsiteDataTestServer()
        let url = try await server.start()
        defer { server.stop() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let rules = """
        [
          {"trigger":{"url-filter":"fixture$","resource-type":["document"]},"action":{"type":"block"}},
          {"trigger":{"url-filter":"fixture$","resource-type":["document"]},"action":{"type":"css-display-none","selector":"body"}}
        ]
        """
        try rules.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let config = WebEngineConfiguration(contentBlockers: .init(iOSRuleListPaths: [file.path]))
        config.navigationDelegate = NavigationPolicyRecorder { _, _ in .allowWithContentBlockingException }
        let engine = WebEngine(configuration: config)
        try await engine.load(url: url)
        XCTAssertEqual(server.requestCount(for: "/fixture"), 1)
        let display = try await engine.webView.evaluateJavaScript("getComputedStyle(document.body).display")
        XCTAssertEqual(display as? String, "none")
    }

    func testDefaultRedirectWithOnlySubresourceBlocksCanCommit() async throws {
        try await checkDefaultRedirect(blockedResourceType: "image", shouldCommit: true)
    }

    func testDefaultRedirectStillHonorsDocumentBlocks() async throws {
        try await checkDefaultRedirect(blockedResourceType: "document", shouldCommit: false)
    }

    private func checkDefaultRedirect(blockedResourceType: String, shouldCommit: Bool) async throws {
        let server = try WebsiteDataTestServer()
        let destination = try await server.start()
        defer { server.stop() }
        let initial = destination.deletingLastPathComponent().appendingPathComponent("redirect")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try #"[{"trigger":{"url-filter":"fixture$","resource-type":["\#(blockedResourceType)"]},"action":{"type":"block"}}]"#
            .write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let config = WebEngineConfiguration(contentBlockers: .init(iOSRuleListPaths: [file.path]))
        config.navigationDelegate = NavigationPolicyRecorder { target, _ in
            target == initial ? .allowWithContentBlockingException : .allow
        }
        let engine = WebEngine(configuration: config)
        if shouldCommit {
            try await engine.load(url: initial)
            XCTAssertEqual(engine.committedNavigationURL, destination)
            XCTAssertEqual(server.requestCount(for: "/fixture"), 1)
        } else {
            do {
                try await engine.load(url: initial)
                XCTFail("The document rule should reject the destination")
            } catch {
                XCTAssertNil(engine.committedNavigationURL)
            }
        }
    }

    func testPermittedDocumentUsesOneRulePerBlockOnIOS18_6AndLater() throws {
        let source = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]"#
        let variant = WebContentBlockerConfiguration.augmentedIOSRuleList(source,
            whitelistedDomains: [], allowTopDocument: true)
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(variant.content.utf8)) as? [[String: Any]])
        if #available(iOS 18.6, *) {
            XCTAssertEqual(rules.count, 1)
        } else {
            XCTAssertEqual(rules.count, 2)
        }
    }

    func testPermittedDocumentKeepsSubresourceAndChildFrameBlocks() throws {
        let source = """
        [
          {"trigger":{"url-filter":"all"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"top","load-context":["top-frame"],"resource-type":["document","image"]},"action":{"type":"block"}},
          {"trigger":{"url-filter":"exception"},"action":{"type":"ignore-previous-rules"}}
        ]
        """
        let variant = WebContentBlockerConfiguration.augmentedIOSRuleList(source,
            whitelistedDomains: [], allowTopDocument: true, supportsChildDocument: true).content
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(variant.utf8)) as? [[String: Any]])
        let triggers = rules.compactMap { $0["trigger"] as? [String: Any] }
        XCTAssertEqual(triggers.compactMap { $0["url-filter"] as? String }, ["all", "top", "exception"],
            "A rule list at WebKit's size limit must still fit after excluding top documents")
        guard triggers.count == 3 else { return }
        let subresources = try XCTUnwrap(triggers[0]["resource-type"] as? [String])
        XCTAssertTrue(subresources.contains("raw"))
        XCTAssertFalse(subresources.contains("document"))
        XCTAssertFalse(subresources.contains("top-document"))
        XCTAssertTrue(subresources.contains("child-document"))
        XCTAssertEqual(triggers[1]["load-context"] as? [String], ["top-frame"])
        XCTAssertEqual(triggers[1]["resource-type"] as? [String], ["image"])
    }

    func testLegacyRuleSyntaxKeepsChildDocumentBlocks() throws {
        let rules = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]"#
        let result = WebContentBlockerConfiguration.augmentedIOSRuleList(rules, whitelistedDomains: [],
            allowTopDocument: true, supportsChildDocument: false)
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.content.utf8)) as? [[String: Any]])
        let triggers = output.compactMap { $0["trigger"] as? [String: Any] }
        XCTAssertFalse(result.content.contains("child-document"))
        XCTAssertTrue(triggers.contains { ($0["resource-type"] as? [String])?.contains("image") == true })
        XCTAssertTrue(triggers.contains { ($0["load-context"] as? [String]) == ["child-frame"]
            && ($0["resource-type"] as? [String]) == ["document"] })
    }

    func testCompiledExemptionsMatchExactAndSubdomainPages() async throws {
        let cases: [(String, [String], String)] = [
            ("video.example.com", [], "none"),
            ("video.example.com", ["example.com", "*.example.com"], "block"),
            ("example.com", ["example.com", "*.example.com"], "block"),
            ("example.com", ["*.example.com"], "none"),
            ("video.example.com", ["example.com"], "none"),
            ("badexample.com", ["example.com", "*.example.com"], "none"),
            ("example.com.evil.test", ["example.com", "*.example.com"], "none")
        ]
        for (host, domains, expected) in cases {
            let content = WebContentBlockerConfiguration.augmentedIOSRuleList(
                ##"[{"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","selector":"#target"}}]"##,
                whitelistedDomains: domains).content
            let identifier = "whitelist-test-\(UUID().uuidString)"
            let ruleStore = WKContentRuleListStore.default()!
            let rule = try await ruleStore.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: content)
            let configuration = WKWebViewConfiguration()
            configuration.userContentController.add(try XCTUnwrap(rule))
            let webView = WKWebView(frame: .zero, configuration: configuration)
            let loader = WhitelistPageLoader()
            webView.navigationDelegate = loader
            await loader.load(webView, host: host)
            let display = try await webView.evaluateJavaScript("getComputedStyle(document.getElementById('target')).display")
            XCTAssertEqual(display as? String, expected, "host=\(host) domains=\(domains)")
            try await ruleStore.removeContentRuleList(forIdentifier: identifier)
        }
    }

    func testPopupPatternsMatchSourceSitesAndRejectLookalikeHosts() {
        let patterns = WebContentBlockerConfiguration.whitelistTopURLs(from: ["example.com"], includesBareSubdomains: true)
        for url in ["https://example.com/", "https://video.example.com:8443/page"] {
            XCTAssertTrue(patterns.contains { url.range(of: $0, options: .regularExpression) != nil })
        }
        for url in ["https://badexample.com/", "https://example.com.evil.test/", "https://example.com@evil.test/"] {
            XCTAssertFalse(patterns.contains { url.range(of: $0, options: .regularExpression) != nil })
        }
    }
}

@MainActor
private final class WhitelistPageLoader: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?

    func load(_ webView: WKWebView, host: String) async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            webView.loadHTMLString("<html><body><div id='target'>Target</div></body></html>",
                baseURL: URL(string: "https://\(host)/"))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }
}
#endif
