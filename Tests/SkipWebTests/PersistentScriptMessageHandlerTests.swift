// Copyright 2024–2026 Skip
import XCTest
#if os(iOS) && !SKIP
import WebKit
@testable import SkipWeb

final class PersistentScriptMessageHandlerTests: XCTestCase {
    @MainActor
    func testPopupSharingMessageControllerDeliversMessagesToTheSendingEngine() async throws {
        let received = expectation(description: "All three page messages were delivered")
        received.expectedFulfillmentCount = 3
        let sink = RecordingScriptDelegate(received: received)
        let config = WebEngineConfiguration(scriptMessageHandlerNames: ["ownerProbe"], scriptMessageDelegate: sink)
        let shared = WKWebViewConfiguration()
        let opener = WebEngine(configuration: config, webView: WKWebView(frame: .zero, configuration: shared))
        opener.refreshMessageHandlers()
        try await loadProbePage(in: opener)

        let popupID: String
        do {
            let popup = WebEngine(configuration: config.popupChildMirroredConfiguration(),
                                  webView: WKWebView(frame: .zero, configuration: shared))
            popupID = popup.engineIdentity
            popup.refreshMessageHandlers()
            try await loadProbePage(in: popup)
            _ = try await opener.webView.evaluateJavaScript("window.webkit.messageHandlers.ownerProbe.postMessage('opener'); true")
            _ = try await popup.webView.evaluateJavaScript("window.webkit.messageHandlers.ownerProbe.postMessage('popup'); true")
        }
        _ = try await opener.webView.evaluateJavaScript("window.webkit.messageHandlers.ownerProbe.postMessage('opener again'); true")
        await fulfillment(of: [received], timeout: 3)
        XCTAssertEqual(sink.senders, [
            "\"opener\"": opener.engineIdentity, "\"popup\"": popupID, "\"opener again\"": opener.engineIdentity
        ])
    }

    @MainActor
    func testPopupUnsubscribingFromSharedHandlerPreservesOpenerSubscription() async throws {
        let received = expectation(description: "The opener still receives its message")
        let sink = RecordingScriptDelegate(received: received)
        let config = WebEngineConfiguration(scriptMessageHandlerNames: ["ownerProbe"], scriptMessageDelegate: sink)
        let shared = WKWebViewConfiguration()
        let opener = WebEngine(configuration: config, webView: WKWebView(frame: .zero, configuration: shared))
        opener.refreshMessageHandlers()
        let popup = WebEngine(configuration: config.popupChildMirroredConfiguration(),
                              webView: WKWebView(frame: .zero, configuration: shared))
        popup.refreshMessageHandlers()
        popup.configuration.scriptMessageHandlerNames = []
        popup.refreshMessageHandlers()

        try await loadProbePage(in: popup)
        try await loadProbePage(in: opener)
        _ = try await popup.webView.evaluateJavaScript("window.webkit.messageHandlers.ownerProbe.postMessage('unsubscribed'); true")
        _ = try await opener.webView.evaluateJavaScript("window.webkit.messageHandlers.ownerProbe.postMessage('opener'); true")
        await fulfillment(of: [received], timeout: 3)
        XCTAssertEqual(sink.senders, ["\"opener\"": opener.engineIdentity])
    }

    @MainActor
    private final class RecordingScriptDelegate: WebViewScriptMessageDelegate {
        let received: XCTestExpectation
        var senders: [String: String] = [:]

        init(received: XCTestExpectation) { self.received = received }

        func webEngine(_ webEngine: WebEngine, didReceiveScriptMessage message: WebViewScriptMessage) {
            senders[message.bodyJSON] = webEngine.engineIdentity
            received.fulfill()
        }
    }

    @MainActor
    func testRefreshingAfterPersistentWebViewRebindRestoresPageWorldMessageHandler() async throws {
        let handlerName = "persistentBridge"
        let configuration = WebEngineConfiguration(
            scriptMessageHandlerNames: [handlerName],
            capturesConsoleOutput: false
        )
        let engine = WebEngine(configuration: configuration)

        engine.refreshMessageHandlers()
        try await loadProbePage(in: engine)
        let initiallyInstalledType = try await handlerType(named: handlerName, in: engine)
        XCTAssertEqual(initiallyInstalledType, "object")

        // Match WebView.makeWebEngine's cached-engine rebind path.
        engine.webView.configuration.userContentController.removeScriptMessageHandler(
            forName: handlerName,
            contentWorld: .page
        )
        engine.refreshMessageHandlers()
        try await loadProbePage(in: engine)

        let refreshedType = try await handlerType(named: handlerName, in: engine)
        XCTAssertEqual(refreshedType, "object")
    }

    @MainActor
    private func loadProbePage(in engine: WebEngine) async throws {
        try await engine.awaitPageLoaded {
            engine.loadHTML("<html><body>message-handler probe</body></html>")
        }
    }

    @MainActor
    private func handlerType(named handlerName: String, in engine: WebEngine) async throws -> String {
        let result = try await engine.evaluate(
            js: "typeof window.webkit?.messageHandlers?.\(handlerName)"
        )
        let encodedResult = try XCTUnwrap(result)
        let data = try XCTUnwrap(encodedResult.data(using: .utf8))
        return try JSONDecoder().decode(String.self, from: data)
    }
}
#endif
