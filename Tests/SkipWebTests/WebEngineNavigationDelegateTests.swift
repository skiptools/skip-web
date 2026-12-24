// Copyright 2024–2026 Skip
// SPDX-License-Identifier: MPL-2.0
#if os(iOS) && !SKIP
import XCTest
import WebKit
@testable import SkipWeb

final class WebEngineNavigationDelegateTests: XCTestCase {
    @MainActor
    private final class RecordingNavigationDelegate: SkipWebNavigationDelegate {
        var requestedURLs: [URL] = []
        var rejectedURL: URL?
        var events: [String] = []

        func webEngine(_ engine: WebEngine, shouldOverrideURLLoading url: URL) -> Bool {
            requestedURLs.append(url)
            return url == rejectedURL
        }

        func webEngineDidStartProvisionalNavigation(_ engine: WebEngine) {
            events.append("started")
        }

        func webEngineDidCommitNavigation(_ engine: WebEngine) {
            events.append("committed")
        }

        func webEngineDidFinishNavigation(_ engine: WebEngine) {
            events.append("finished")
        }

        func webEngine(_ engine: WebEngine, didFailNavigation error: Error) {
            events.append("failed")
        }
    }

    @MainActor
    func testLoadForwardsNavigationCallbacksToConfigurationDelegate() async throws {
        let delegate = RecordingNavigationDelegate()
        let configuration = WebEngineConfiguration(navigationDelegate: delegate)
        let engine = WebEngine(configuration: configuration)
        let url = try XCTUnwrap(URL(string: "about:blank"))

        try await engine.load(url: url)

        XCTAssertEqual(delegate.requestedURLs, [url])
        XCTAssertEqual(delegate.events, ["started", "committed", "finished"])
        XCTAssertFalse(engine.hasPendingURLLoad)
    }

    @MainActor
    func testPageLoadCompletesWithoutNavigationObject() async throws {
        let delegate = RecordingNavigationDelegate()
        let engine = WebEngine(configuration: WebEngineConfiguration(navigationDelegate: delegate))
        let view = engine.webView

        try await engine.awaitPageLoaded {
            view.navigationDelegate?.webView?(view, didFinish: nil)
        }
        XCTAssertEqual(delegate.events, ["finished"])
    }

    @MainActor
    func testPageLoadPropagatesErrorsWithoutNavigationObject() async throws {
        let delegate = RecordingNavigationDelegate()
        let engine = WebEngine(configuration: WebEngineConfiguration(navigationDelegate: delegate))
        let view = engine.webView
        let error = URLError(.timedOut)

        for provisional in [true, false] {
            do {
                try await engine.awaitPageLoaded {
                    if provisional {
                        view.navigationDelegate?.webView?(view, didFailProvisionalNavigation: nil, withError: error)
                    } else {
                        view.navigationDelegate?.webView?(view, didFail: nil, withError: error)
                    }
                }
                XCTFail("Expected the load to fail")
            } catch let failure as URLError {
                XCTAssertEqual(failure.code, error.code)
            }
        }
        XCTAssertEqual(delegate.events, ["failed", "failed"])
    }

    @MainActor
    func testRedirectReturningDefaultHandlingConsultsTheNavigationDelegate() async throws {
        let server = try WebsiteDataTestServer()
        let finalURL = try await server.start()
        defer { server.stop() }
        let initialURL = finalURL.deletingLastPathComponent().appendingPathComponent("redirect")
        var origins: [WebMainFrameNavigationOrigin] = []
        let decided = expectation(description: "Redirect decision")
        let delegate = NavigationPolicyRecorder { url, origin in
            origins.append(origin)
            if url == initialURL { return .allow }
            decided.fulfill()
            return .performDefaultHandling
        }
        delegate.rejectLegacyURL = finalURL
        let engine = WebEngine(configuration: WebEngineConfiguration(navigationDelegate: delegate))
        let navigator = WebViewNavigator()
        navigator.webEngine = engine
        navigator.loadUserSelectedURL(initialURL)
        await fulfillment(of: [decided], timeout: 5)
        XCTAssertEqual(origins, [.hostCommand, .redirectOfUserNavigation])
        XCTAssertEqual(delegate.actionURLs + delegate.responseURLs, [initialURL, finalURL])
        if #unavailable(iOS 27) { XCTAssertEqual(delegate.responseURLs, [finalURL]) }
        XCTAssertEqual(delegate.legacyURLs, [finalURL])
        XCTAssertNil(engine.committedNavigationURL)
    }

    @MainActor
    func testMirroredPopupPreservesOpenerLinkObserverOnNextDocument() async throws {
        let shared = WKWebViewConfiguration()
        let config = WebEngineConfiguration()
        config.navigationDelegate = NavigationPolicyRecorder()
        let opener = WebEngine(configuration: config, webView: WKWebView(frame: .zero, configuration: shared))
        opener.updateUserScripts()
        let child = WebEngine(configuration: config.popupChildMirroredConfiguration(),
                              webView: WKWebView(frame: .zero, configuration: shared))
        child.updateUserScripts()
        try await opener.load(url: XCTUnwrap(URL(string: "about:blank")))
        let hasObserver = try await opener.webView.callAsyncJavaScript(
            "return typeof globalThis.consumeSkipWebLink === 'function'",
            arguments: [:], in: nil, contentWorld: .world(name: "SkipWeb.LinkActivation"))
        XCTAssertEqual(hasObserver as? Bool, true)
        withExtendedLifetime(child) {}
    }

    @MainActor
    func testRejectedRedirectClearsMountedLoadingState() async throws {
        let server = try WebsiteDataTestServer()
        let destination = try await server.start()
        defer { server.stop() }
        let initial = destination.deletingLastPathComponent().appendingPathComponent("redirect")
        let config = WebEngineConfiguration()
        var rejected: [URL] = []
        config.navigationDelegate = NavigationPolicyRecorder { url, _ in
            if url == initial { return .allow }
            rejected.append(url)
            return .cancel
        }
        let navigator = WebViewNavigator()
        let state = WebViewState()
        let coordinator = WebView(configuration: config, navigator: navigator, state: .constant(state)).makeCoordinator()
        let engine = WebEngine(configuration: config)
        navigator.webEngine = engine
        WebEngine.bindNavigationDelegate(coordinator, to: engine.webView)
        _ = try? await engine.load(url: initial)

        XCTAssertEqual(rejected, [destination])
        XCTAssertNil(engine.committedNavigationURL)
        XCTAssertFalse(state.isProvisionallyNavigating)
        XCTAssertFalse(state.isLoading)
    }

    @MainActor
    func testSupersededResponsePreservesReplacementLoadingState() async throws {
        guard #available(iOS 27, *) else { throw XCTSkip("Requires navigation identity on a WebKit response") }
        let server = try WebsiteDataTestServer()
        let firstURL = try await server.start()
        defer { server.stop() }
        let started = expectation(description: "Replacement request started")
        let nativeConfig = WKWebViewConfiguration()
        nativeConfig.setURLSchemeHandler(StalledSchemeHandler(started: started), forURLScheme: "pending-test")
        let view = WKWebView(frame: .zero, configuration: nativeConfig)
        let recorder = ResponseRecorder()
        view.navigationDelegate = recorder
        view.load(URLRequest(url: firstURL))
        await fulfillment(of: [recorder.finished], timeout: 5)
        let firstResponse = try XCTUnwrap(recorder.response)

        let config = WebEngineConfiguration()
        config.navigationDelegate = NavigationPolicyRecorder()
        let engine = WebEngine(configuration: config, webView: view)
        let navigator = WebViewNavigator()
        navigator.webEngine = engine
        let state = WebViewState()
        let coordinator = WebView(configuration: config, navigator: navigator, state: .constant(state)).makeCoordinator()
        WebEngine.bindNavigationDelegate(coordinator, to: view)
        view.load(URLRequest(url: try XCTUnwrap(URL(string: "pending-test://replacement"))))
        defer { view.stopLoading() }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertTrue(state.isLoading)
        XCTAssertTrue(state.isProvisionallyNavigating)

        // Deliver the earlier response while the replacement is still provisional.
        let policy = await coordinator.webView(view, decidePolicyFor: firstResponse)
        XCTAssertEqual(policy, .cancel)
        XCTAssertTrue(state.isLoading)
        XCTAssertTrue(state.isProvisionallyNavigating)
    }

    @MainActor
    private final class ResponseRecorder: NSObject, WKNavigationDelegate {
        let finished = XCTestExpectation(description: "First navigation finished")
        var response: WKNavigationResponse?

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            self.response = response
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished.fulfill()
        }
    }

    @MainActor
    func testUserSelectedURLsKeepTheirOriginAfterWebKitSerializesThem() async throws {
        let samples = [
            ("https://example.test", "https://example.test/"),
            ("HTTPS://EXAMPLE.TEST:00443", "https://example.test/"),
            ("http://example.test:80/watch/./clip", "http://example.test/watch/clip"),
            ("https://example.test:/old/%2e%2e/Watch?q=a'b#Part", "https://example.test/Watch?q=a%27b#Part"),
            ("http://127.1:8080/watch", "http://127.0.0.1:8080/watch"),
            ("http://[2001:0db8:0:0:0:0:0:1]/watch", "http://[2001:db8::1]/watch"),
        ]
        let delegate = NavigationPolicyRecorder()
        let engine = WebEngine(configuration: WebEngineConfiguration(navigationDelegate: delegate))
        let navigator = WebViewNavigator()
        navigator.webEngine = engine
        for (selected, expected) in samples {
            let decided = expectation(description: selected)
            delegate.decide = { destination, origin in
                XCTAssertEqual(destination.absoluteString, expected, selected)
                XCTAssertEqual(origin, .hostCommand, selected)
                decided.fulfill()
                return .cancel
            }
            navigator.loadUserSelectedURL(try XCTUnwrap(URL(string: selected)))
            await fulfillment(of: [decided], timeout: 5)
        }
    }

    @MainActor
    func testDifferentWebKitDestinationsDoNotInheritAHostCommand() async throws {
        let selected = try XCTUnwrap(URL(string: "https://EXAMPLE.test/Watch%2FClip?a=1&a=2#Part"))
        let destinations = [
            "https://other.test/Watch%2FClip?a=1&a=2#Part",
            "http://example.test/Watch%2FClip?a=1&a=2#Part",
            "https://example.test:8443/Watch%2FClip?a=1&a=2#Part",
            "https://example.test/watch%2FClip?a=1&a=2#Part",
            "https://example.test/Watch/Clip?a=1&a=2#Part",
            "https://example.test/Watch%2FClip/?a=1&a=2#Part",
            "https://example.test/Watch%2FClip?a=2&a=1#Part",
            "https://example.test/Watch%2FClip?a=1&a=2#Other",
        ]
        let delegate = NavigationPolicyRecorder()
        let engine = WebEngine(configuration: WebEngineConfiguration(navigationDelegate: delegate))
        for address in destinations {
            let decided = expectation(description: address)
            delegate.decide = { _, origin in
                XCTAssertEqual(origin, .page, address)
                decided.fulfill()
                return .cancel
            }
            engine.prepareHostNavigation(selected)
            engine.webView.load(URLRequest(url: try XCTUnwrap(URL(string: address))))
            await fulfillment(of: [decided], timeout: 5)
        }
    }

    @MainActor
    func testCommitEndsTheHostCommandsRedirectPermission() throws {
        let target = try XCTUnwrap(URL(string: "https://example.test/watch"))
        let configuration = WebEngineConfiguration()
        var origins: [WebMainFrameNavigationOrigin] = []
        configuration.navigationDelegate = NavigationPolicyRecorder { _, origin in
            origins.append(origin)
            return origin == .hostCommand ? .allow : .performDefaultHandling
        }
        let engine = WebEngine(configuration: configuration)
        XCTAssertEqual(engine.mainFrameDecision(for: target, origin: .hostCommand), .allow)
        XCTAssertTrue(engine.followsUserNavigation)
        engine.endMainFrameNavigation(committed: target)
        XCTAssertFalse(engine.followsUserNavigation)
        XCTAssertEqual(engine.mainFrameDecision(for: target, origin: .page), .performDefaultHandling)
        XCTAssertEqual(origins, [.hostCommand, .page])
        let child = configuration.popupChildMirroredConfiguration()
        XCTAssertNil(child.navigationPolicyDelegate)
        child.navigationDelegate = configuration.navigationDelegate
        XCTAssertNotNil(child.navigationPolicyDelegate)
    }

    @MainActor
    func testDocumentExceptionForPageNavigationDoesNotAuthorizeItsRedirects() throws {
        let delegate = NavigationPolicyRecorder { _, _ in .allowWithContentBlockingException }
        let engine = WebEngine(configuration: WebEngineConfiguration(navigationDelegate: delegate))
        let url = try XCTUnwrap(URL(string: "https://example.test/watch"))
        XCTAssertEqual(engine.mainFrameDecision(for: url, origin: .page), .allowWithContentBlockingException)
        XCTAssertFalse(engine.followsUserNavigation)
    }

    @MainActor
    func testOtherSchemesUseLegacyHandlingAndEndUserNavigation() throws {
        let delegate = NavigationPolicyRecorder { _, _ in .allow }
        let engine = WebEngine(configuration: WebEngineConfiguration(navigationDelegate: delegate))
        let https = try XCTUnwrap(URL(string: "https://example.test/watch"))
        let blank = try XCTUnwrap(URL(string: "about:blank"))
        XCTAssertEqual(engine.mainFrameDecision(for: https, origin: .confirmedLink), .allow)
        XCTAssertTrue(engine.followsUserNavigation)
        XCTAssertEqual(engine.mainFrameDecision(for: blank, origin: .page), .performDefaultHandling)
        XCTAssertFalse(engine.followsUserNavigation)
        XCTAssertEqual(delegate.actionURLs, [https])
    }

    @MainActor
    func testFailureOfReplacedNavigationPreservesCurrentPermission() throws {
        let config = WebEngineConfiguration()
        config.navigationDelegate = NavigationPolicyRecorder { _, _ in .allow }
        let engine = WebEngine(configuration: config)
        let delegate = try XCTUnwrap(engine.webView.navigationDelegate)
        let first = try XCTUnwrap(engine.webView.loadHTMLString("one", baseURL: nil))
        let second = try XCTUnwrap(engine.webView.loadHTMLString("two", baseURL: nil))
        let target = try XCTUnwrap(URL(string: "https://example.test/two"))
        _ = engine.mainFrameDecision(for: target, origin: .hostCommand)
        delegate.webView?(engine.webView, didStartProvisionalNavigation: first)
        engine.prepareHostNavigation(target, userSelected: false)
        XCTAssertFalse(engine.followsUserNavigation)
        _ = engine.mainFrameDecision(for: target, origin: .hostCommand)
        delegate.webView?(engine.webView, didStartProvisionalNavigation: second)
        delegate.webView?(engine.webView, didFailProvisionalNavigation: first, withError: URLError(.cancelled))
        XCTAssertTrue(engine.followsUserNavigation)
        delegate.webView?(engine.webView, didFailProvisionalNavigation: second, withError: URLError(.cancelled))
        XCTAssertFalse(engine.followsUserNavigation)
    }

    @MainActor
    func testOldFailureBeforeReplacementStartsStillChecksItsResponse() async throws {
        guard #unavailable(iOS 27) else { throw XCTSkip("Exercises WebKit's deferred action policy before iOS 27") }
        let server = try WebsiteDataTestServer()
        let url = try await server.start()
        defer { server.stop() }
        let config = WebEngineConfiguration()
        config.navigationDelegate = NavigationPolicyRecorder { _, origin in
            origin == .hostCommand ? .allow : .cancel
        }
        let engine = WebEngine(configuration: config)
        let old = try XCTUnwrap(WKWebView().loadHTMLString("previous", baseURL: nil))
        _ = engine.mainFrameDecision(for: url, origin: .hostCommand)
        engine.startedMainFrameNavigation(old)

        let checked = expectation(description: "Replacement response checked")
        let delegate = OverlappingLoadDelegate(engine: engine, old: old, checked: checked)
        let view = WKWebView()
        view.navigationDelegate = delegate
        view.load(URLRequest(url: url))
        await fulfillment(of: [checked], timeout: 5)
        withExtendedLifetime(delegate) {}
    }

    @MainActor
    private final class OverlappingLoadDelegate: NSObject, WKNavigationDelegate {
        let engine: WebEngine
        let old: WKNavigation
        let checked: XCTestExpectation

        init(engine: WebEngine, old: WKNavigation, checked: XCTestExpectation) {
            self.engine = engine
            self.old = old
            self.checked = checked
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            let policy = await engine.iosMainFrameDecision(action)
            XCTAssertEqual(policy, .allow)
            engine.finishedMainFrameNavigation(old)
            return .allow
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            engine.startedMainFrameNavigation(navigation)
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            XCTAssertEqual(engine.mainFrameResponsePolicy(response) { _ in false }, .cancelCurrent)
            checked.fulfill()
            return .cancel
        }
    }

    @MainActor
    func testRejectedProfileFinishesPendingURLLoad() async {
        let engine = WebEngine(configuration: WebEngineConfiguration(profile: .named("")))
        do {
            try await engine.load(url: URL(string: "about:blank")!)
            XCTFail("Invalid profile should reject navigation")
        } catch {
            XCTAssertTrue(engine.hasRequestedContent)
            XCTAssertFalse(engine.hasPendingURLLoad)
            XCTAssertNil(engine.url)
        }
    }
    @MainActor
    func testCancelledLoadCannotClearReplacementReservation() async throws {
        let started = expectation(description: "First navigation started")
        let handler = StalledSchemeHandler(started: started)
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: "pending-test")
        let engine = WebEngine(webView: WKWebView(frame: .zero, configuration: configuration))
        let first = Task { try await engine.load(url: URL(string: "pending-test://first")!) }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertTrue(engine.hasPendingURLLoad)

        engine.stopLoading()
        let navigator = WebViewNavigator()
        navigator.webEngine = engine
        navigator.load(url: URL(string: "pending-test://replacement")!)
        do {
            try await first.value
            XCTFail("Stopped navigation should fail")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertTrue(engine.hasPendingURLLoad, "Old completion must preserve the replacement")
        engine.stopLoading()
        XCTAssertFalse(engine.hasPendingURLLoad)
    }

    @MainActor
    func testContentProcessTerminationFinishesPendingURLLoad() async throws {
        let started = expectation(description: "Navigation started")
        let handler = StalledSchemeHandler(started: started)
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: "pending-test")
        let engine = WebEngine(webView: WKWebView(frame: .zero, configuration: configuration))
        let load = Task { try await engine.load(url: URL(string: "pending-test://terminated")!) }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertTrue(engine.hasPendingURLLoad)
        engine.webView.navigationDelegate?.webViewWebContentProcessDidTerminate?(engine.webView)
        do {
            try await load.value
            XCTFail("Terminated content process should fail navigation")
        } catch {
            XCTAssertEqual((error as NSError).domain, WKErrorDomain)
            XCTAssertEqual((error as NSError).code, WKError.webContentProcessTerminated.rawValue)
        }
        XCTAssertFalse(engine.hasPendingURLLoad)
        engine.stopLoading()
    }

    /// Holds real WebKit navigation open until the test cancels it or reports termination.
    private final class StalledSchemeHandler: NSObject, WKURLSchemeHandler {
        private var started: XCTestExpectation?

        init(started: XCTestExpectation) { self.started = started }

        func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
            started?.fulfill()
            started = nil
        }

        func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
    }

}
#endif
