// Copyright 2024–2026 Skip
#if !SKIP_BRIDGE
import Foundation
import SwiftUI
import OSLog
import Combine
#if !SKIP
import WebKit
public typealias PlatformWebView = WKWebView
#else
public typealias PlatformWebView = android.webkit.WebView
//import android.webkit.WebView // not imported because it conflicts with SkipWeb.WebView

import androidx.compose.runtime.Composable
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.viewinterop.AndroidView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat.startActivity

import android.webkit.WebViewClient
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.view.ViewGroup

import androidx.webkit.WebSettingsCompat
import androidx.webkit.WebViewAssetLoader
import androidx.webkit.WebViewClientCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
#endif

/// Metadata for a browser navigation that the platform runtime wants to treat as a download.
public struct WebDownloadRequest: Equatable, Hashable, Sendable {
    public let url: URL?
    public let suggestedFilename: String?
    public let mimeType: String?
    public let contentDisposition: String?
    public let contentLength: Int64?

    public init(
        url: URL?,
        suggestedFilename: String? = nil,
        mimeType: String? = nil,
        contentDisposition: String? = nil,
        contentLength: Int64? = nil
    ) {
        self.url = url
        self.suggestedFilename = suggestedFilename
        self.mimeType = mimeType
        self.contentDisposition = contentDisposition
        if let contentLength, contentLength >= 0 {
            self.contentLength = contentLength
        } else {
            self.contentLength = nil
        }
    }

    /// Returns whether a response should be treated as a download instead of a page.
    public static func shouldTreatResponseAsDownload(
        canShowMIMEType: Bool,
        contentDisposition: String?,
        mimeType: String? = nil,
        url: URL? = nil
    ) -> Bool {
        if let dispositionType = normalizedContentDispositionType(contentDisposition) {
            if dispositionType == "attachment" {
                return true
            }
        }

        let isInlineDisposition = normalizedContentDispositionType(contentDisposition) == "inline"

        if normalizedMIMEType(mimeType) == "application/octet-stream" {
            if hasKnownPlayableMediaSignal(url) {
                return false
            }
            return !isInlineDisposition || !canShowMIMEType
        }

        if hasKnownPlayableMediaSignal(url) {
            return false
        }

        if isInlineDisposition, canShowMIMEType {
            return false
        }

        return !canShowMIMEType
    }

    private static func normalizedContentDispositionType(_ contentDisposition: String?) -> String? {
        contentDisposition?
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func normalizedMIMEType(_ mimeType: String?) -> String? {
        mimeType?
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func hasKnownPlayableMediaSignal(_ url: URL?) -> Bool {
        guard let pathExtension = url?.pathExtension.lowercased(),
              !pathExtension.isEmpty else {
            return false
        }

        switch pathExtension {
        case "3gp", "aac", "flac", "m3u8", "m4a", "m4v", "mkv", "mov", "mp3", "mp4", "mpeg", "mpg", "mpd", "oga", "ogg", "opus", "ts", "wav", "webm":
            return true
        default:
            return false
        }
    }
}

#if SKIP || os(iOS)

/// An embedded WebKit view. It is configured using a `WebEngineConfiguration`
/// and driven with a `WebViewNavigator` which can be associated
/// with user interface controls like back/forward buttons and a URL bar.
///
/// For single-page flows, a navigator is usually enough to keep one browser runtime warm.
/// For multi-tab browsers, use `persistentWebViewID` so each tab can own and later rebind
/// its own cached `WebEngine`. A persistent ID opts into explicit lifetime management:
/// SkipWeb strongly retains that engine until ``removePersistentWebView(id:)`` or
/// ``removePersistentWebViews(ids:)`` removes it from the cache.
public struct WebView : View {
    fileprivate let config: WebEngineConfiguration
    let navigator: WebViewNavigator

    @Binding var state: WebViewState

    var scriptCaller: WebViewScriptCaller? = nil
    let htmlInState: Bool = false
    let schemeHandlers: [(URLSchemeHandler, String)] = []
    let onNavigationCommitted: (() -> Void)?
    let onNavigationFinished: (() -> Void)?
    let onNavigationFailed: (() -> Void)?
    let onDownloadRequested: ((WebDownloadRequest) -> Void)?
    let onContentRuleBlockedNavigation: ((_ url: URL) -> Void)?
    let scrollDelegate: (any SkipWebScrollDelegate)?
    let shouldOverrideUrlLoading: ((_ url: URL, _ isMainFrame: Bool) -> Bool)?
    let persistentWebViewID: String?

    private static var engineCache: [String: WebEngine] = [:]

    //let onWarm: (() async -> Void)?
    //@State fileprivate var isWarm = false

    /// Creates an embedded web view backed by a `WebEngine`.
    ///
    /// Think of it as the view wrapper around one browser runtime. If you are building
    /// a multi-tab browser, `persistentWebViewID` is the mechanism that lets each tab
    /// keep its own live engine while the SwiftUI view mounts and unmounts around it.
    ///
    /// Use a stable per-tab identifier, such as a tab UUID string, when each tab should
    /// resume its own history and in-page state after being rebound. Omit
    /// `persistentWebViewID` when the web view does not need cross-mount identity.
    /// Mounting a cached or navigator-owned engine replaces its script-message delegate
    /// and window callbacks with this view's configuration, including nil callbacks.
    /// Provide the current owner's delegate when adopting a prepared or popup engine.
    /// The existing document, user scripts, and registered channel names are preserved.
    ///
    /// - Important: A non-`nil` `persistentWebViewID` stores the engine in a process-wide,
    ///   strongly held cache. Unmounting this view does not release the engine, and SkipWeb
    ///   does not automatically evict engines for memory pressure or limit the cache size.
    ///   Call ``removePersistentWebView(id:)`` when the tab closes or is evicted from the
    ///   app's warm-tab pool. Each retained engine can keep a native web view, page state,
    ///   history, and related browser resources in memory.
    ///
    /// - Parameter onContentRuleBlockedNavigation: Called on Android when a content rule
    ///   cancels an HTTP(S) main-frame navigation before the target document loads.
    /// - Parameter shouldOverrideUrlLoading: Called with the requested URL and whether
    ///   the navigation targets the main frame. Return `true` to cancel the navigation.
    /// - Parameter persistentWebViewID: A stable cache key for explicit cross-mount engine
    ///   retention. IDs share one process-wide namespace. The same ID resolves to the first
    ///   cached engine and configuration object until removal; mounting updates callback
    ///   ownership as described above.
    public init(
        configuration: WebEngineConfiguration = WebEngineConfiguration(),
        navigator: WebViewNavigator = WebViewNavigator(),
        url initialURL: URL? = nil,
        html initialHTML: String? = nil,
        state: Binding<WebViewState> = .constant(WebViewState()),
        scrollDelegate: (any SkipWebScrollDelegate)? = nil,
        onNavigationCommitted: (() -> Void)? = nil,
        onNavigationFinished: (() -> Void)? = nil,
        onNavigationFailed: (() -> Void)? = nil,
        onDownloadRequested: ((WebDownloadRequest) -> Void)? = nil,
        onContentRuleBlockedNavigation: ((_ url: URL) -> Void)? = nil,
        shouldOverrideUrlLoading: ((_ url: URL, _ isMainFrame: Bool) -> Bool)? = nil,
        persistentWebViewID: String? = nil
    ) {
        self.config = configuration
        self.navigator = navigator
        if let initialURL = initialURL {
            navigator.initialURL = initialURL
        }
        if let initialHTML = initialHTML {
            navigator.initialHTML = initialHTML
        }
        self._state = state
        self.scrollDelegate = scrollDelegate
        self.onNavigationCommitted = onNavigationCommitted
        self.onNavigationFinished = onNavigationFinished
        self.onNavigationFailed = onNavigationFailed
        self.onDownloadRequested = onDownloadRequested
        self.onContentRuleBlockedNavigation = onContentRuleBlockedNavigation
        self.shouldOverrideUrlLoading = shouldOverrideUrlLoading
        self.persistentWebViewID = persistentWebViewID
    }

    /// Creates an embedded web view using the original URL-only navigation callback.
    @available(*, deprecated, message: "Use shouldOverrideUrlLoading with a closure that accepts both the URL and isMainFrame.")
    public init(
        configuration: WebEngineConfiguration = WebEngineConfiguration(),
        navigator: WebViewNavigator = WebViewNavigator(),
        url initialURL: URL? = nil,
        html initialHTML: String? = nil,
        state: Binding<WebViewState> = .constant(WebViewState()),
        scrollDelegate: (any SkipWebScrollDelegate)? = nil,
        onNavigationCommitted: (() -> Void)? = nil,
        onNavigationFinished: (() -> Void)? = nil,
        onNavigationFailed: (() -> Void)? = nil,
        onDownloadRequested: ((WebDownloadRequest) -> Void)? = nil,
        shouldOverrideUrlLoading: @escaping (_ url: URL) -> Bool,
        persistentWebViewID: String? = nil
    ) {
        self.init(
            configuration: configuration,
            navigator: navigator,
            url: initialURL,
            html: initialHTML,
            state: state,
            scrollDelegate: scrollDelegate,
            onNavigationCommitted: onNavigationCommitted,
            onNavigationFinished: onNavigationFinished,
            onNavigationFailed: onNavigationFailed,
            onDownloadRequested: onDownloadRequested,
            onContentRuleBlockedNavigation: nil,
            shouldOverrideUrlLoading: { url, _ in
                shouldOverrideUrlLoading(url)
            },
            persistentWebViewID: persistentWebViewID
        )
    }

    /// Prepares a cached engine for navigation without mounting its native view.
    ///
    /// Preparation does not load content. Repeated calls return the original engine and
    /// configuration until `removePersistentWebView(id:)` releases the cache entry.
    /// Mount a `WebView` with the same persistent ID to adopt its content and history.
    /// Mounting updates script-message and window callback ownership from that view's
    /// configuration without replacing the original scripts or channel names.
    @MainActor
    public static func preparePersistentEngine(id: String, configuration: WebEngineConfiguration) -> WebEngine {
        let resolved = resolvePersistentWebEngine(id: id) {
            #if SKIP
            // Detached creation still needs the activity's window context when later mounted.
            if configuration.context == nil {
                configuration.context = UIApplication.shared.androidActivity
            }
            #endif
            return WebEngine(configuration: configuration)
        }
        if !resolved.reused {
            let owner = WebView(configuration: configuration)
            owner.configureEngineForLoading(resolved.engine)
            #if !SKIP
            let coordinator = owner.makeCoordinator()
            resolved.engine.preparedUIDelegate = coordinator
            resolved.engine.webView.uiDelegate = coordinator
            #endif
        }
        return resolved.engine
    }

    /// Removes one cached persistent web view so the next mount recreates its engine.
    ///
    /// Call this after the view using the ID has been unmounted. On Android, removal also
    /// destroys the cached native web view, so removing an engine that is still mounted is
    /// unsupported. The method does nothing when the ID is not cached.
    /// Removal cancels queued and in-flight navigation and prevents further URL loads
    /// through the removed engine; prepare the ID again to obtain a usable replacement.
    ///
    /// Removing the cache entry releases SkipWeb's strong reference. It does not force
    /// deallocation while a navigator, mounted view, or application-owned reference still
    /// retains the engine. Do not use any remaining reference after Android removal because
    /// its native web view has been destroyed.
    @MainActor
    public static func removePersistentWebView(id: String) {
        guard let engine = engineCache.removeValue(forKey: id) else {
            return
        }
        engine.endPersistentOwnership()
        #if !SKIP
        engine.preparedUIDelegate = nil
        #endif
        #if SKIP
        teardownPersistentWebEngine(engine)
        #endif
    }

    /// Removes multiple cached persistent web views so the next mount recreates their engines.
    ///
    /// Use this after the corresponding views have been unmounted when trimming a warm-tab
    /// pool, responding to memory pressure, ending a session, or closing multiple tabs.
    /// As with ``removePersistentWebView(id:)``, other strong references can keep an engine
    /// alive after its cache entry is removed.
    @MainActor
    public static func removePersistentWebViews(ids: [String]) {
        for id in ids {
            removePersistentWebView(id: id)
        }
    }

    @MainActor
    static func cachedPersistentWebEngine(id: String) -> WebEngine? {
        engineCache[id]
    }

    @MainActor
    static func resolvePersistentWebEngine(
        id: String?,
        make: () -> WebEngine
    ) -> (engine: WebEngine, reused: Bool) {
        if let id, let cachedEngine = engineCache[id] {
            return (cachedEngine, true)
        }

        let engine = make()
        if let id {
            engineCache[id] = engine
        }
        return (engine, false)
    }

    #if SKIP
    @MainActor
    private static func teardownPersistentWebEngine(_ engine: WebEngine) {
        engine.destroyNativeView()
    }
    #endif
}

/// The current state of a web page, including the loading status and the current URL
@available(macOS 14.0, iOS 17.0, *)
@Observable public final class WebViewState: @unchecked Sendable {
    public internal(set) var isLoading: Bool = false
    public internal(set) var isProvisionallyNavigating: Bool = false
    /// Preferred URL accessor for parity with `WKWebView.url`.
    /// Using a typed `URL` avoids string parsing at call sites.
    public internal(set) var url: URL?
    /// Deprecated string URL accessor kept for source compatibility.
    /// Prefer `url` to mirror `WKWebView` ergonomics.
    @available(*, deprecated, renamed: "url")
    public internal(set) var pageURL: String? {
        get {
            url?.absoluteString
        }
        set {
            if let newValue {
                url = URL(string: newValue)
            } else {
                url = nil
            }
        }
    }
    public internal(set) var estimatedProgress: Double?
    public internal(set) var pageTitle: String?
    public internal(set) var pageHTML: String?
    public internal(set) var error: Error?
    // SKIP @nobridge
    public internal(set) var themeColor: Color?
    // SKIP @nobridge
    public internal(set) var backgroundColor: Color?
    public internal(set) var canGoBack: Bool = false
    public internal(set) var canGoForward: Bool = false
    public internal(set) var backList: [WebHistoryItem] = []
    public internal(set) var forwardList: [WebHistoryItem] = []
    public internal(set) var scrollingDown: Bool = false

    public init() {
    }

    @MainActor func updatePageState(webView: PlatformWebView) {
        self.url = webView.currentURL
        self.isLoading = webView.isLoading
        self.estimatedProgress = webView.estimatedProgress
        self.pageTitle = webView.title
        self.canGoBack = webView.canGoBack
        self.canGoForward = webView.canGoForward
        self.backList = webView.backList
        self.forwardList = webView.forwardList
    }
}

/// A controller that can drive a `WebEngine` from a user interface.
public final class WebViewNavigator: @unchecked Sendable {
    /// The URL the navigator's `webEngine.didSet` will reload onto a
    /// freshly-attached engine when it has no existing back/forward
    /// history. Hosts that need their content to survive engine
    /// recreation — for example a `TabView` with `PageTabViewStyle`
    /// that dismantles off-screen `WKWebView`s and reinstantiates them
    /// on return — should keep this in sync with the user's current
    /// navigation, not just set it at construction time.
    public var initialURL: URL?
    public var initialHTML: String?
    #if SKIP
    @MainActor var androidScrollTracker: AndroidScrollTracker?
    #endif

    @MainActor public var webEngine: WebEngine? {
        didSet {
            logger.info("assigned webEngine: \(self.webEngine?.description ?? "NULL")")

            // Allow re-use of an already-warm WebView engine (for example when
            // navigating away and back to the same WebView screen).
            guard oldValue !== self.webEngine else { return }
            guard let webEngine = self.webEngine else { return }
            let hasExistingContent = webEngine.hasRequestedContent || webEngine.webView.currentURL != nil
                || !webEngine.webView.backList.isEmpty
                || !webEngine.webView.forwardList.isEmpty
            guard !hasExistingContent else { return }

            if let initialURL = initialURL {
                logger.log("loading initialURL: \(initialURL)")
                load(url: initialURL)
            } else if let initialHTML = initialHTML {
                load(html: initialHTML)
            }
        }
    }

    public init(initialURL: URL? = nil, initialHTML: String? = nil) {
        self.initialURL = initialURL
        self.initialHTML = initialHTML
    }

    @MainActor public func load(html: String, baseURL: URL? = nil, mimeType: String = "text/html") {
        // TODO: handle newTab
        webEngine?.loadHTML(html, baseURL: baseURL, mimeType: mimeType)
    }

    /// Reserves the engine's initial content request synchronously, then schedules loading.
    /// A subsequent mount preserves this request even before the platform exposes a URL.
    /// Does nothing without an attached engine; use `loadOrThrow(url:)` to receive errors.
    @MainActor public func load(url: URL) {
        webEngine?.scheduleLoad(url: url)
    }

    /// Loads a URL and throws any profile setup/navigation preflight errors.
    @MainActor public func loadOrThrow(url: URL) async throws {
        // TODO: handle newTab
        let urlString = url.absoluteString
        logger.info("load URL=\(urlString) webView: \(self.webEngine?.description ?? "NONE")")
        guard let webEngine else { return }
        try await webEngine.load(url: url)
    }

    @MainActor public func reload() {
        logger.info("reload webView: \(self.webEngine?.description ?? "NONE")")
        webEngine?.reload()
    }

    @MainActor public func stopLoading() {
        logger.info("stopLoading webView: \(self.webEngine?.description ?? "NONE")")
        webEngine?.stopLoading()
    }

    @MainActor public func go(_ item: WebHistoryItem) {
        logger.info("go: \(item.item) webView: \(self.webEngine?.description ?? "NONE")")
        webEngine?.go(to: item)
    }

    @MainActor public func goBack() {
        logger.info("goBack webView: \(self.webEngine?.description ?? "NONE")")
        webEngine?.goBack()
    }

    @MainActor public func goForward() {
        logger.info("goForward webView: \(self.webEngine?.description ?? "NONE")")
        webEngine?.goForward()
    }

    @MainActor public func evaluateJavaScript(_ js: String) async throws -> String? {
        logger.info("evaluateJavaScript: \(js)")
        return try await webEngine?.evaluate(js: js)
    }

    @MainActor public func takeSnapshot(configuration: SkipWebSnapshotConfiguration? = nil) async throws -> SkipWebSnapshot {
        guard let webEngine else {
            throw WebSnapshotError.emptySnapshot
        }
        return try await webEngine.takeSnapshot(configuration: configuration)
    }

    @MainActor public func cookies(for url: URL) async -> [WebCookie] {
        guard let webEngine else {
            return []
        }
        return await webEngine.cookies(for: url)
    }

    @MainActor public func cookieHeader(for url: URL) async -> String? {
        guard let webEngine else {
            return nil
        }
        return await webEngine.cookieHeader(for: url)
    }

    @MainActor public func setCookie(_ cookie: WebCookie, requestURL: URL? = nil) async throws {
        guard let webEngine else {
            return
        }
        try await webEngine.setCookie(cookie, requestURL: requestURL)
    }

    @MainActor public func applySetCookieHeaders(_ headers: [String], for responseURL: URL) async throws {
        guard let webEngine else {
            return
        }
        try await webEngine.applySetCookieHeaders(headers, for: responseURL)
    }

    @MainActor public func clearCookies() async {
        guard let webEngine else {
            return
        }
        await webEngine.clearCookies()
    }

    @MainActor public func removeData(ofTypes types: Set<WebSiteDataType>, modifiedSince: Date) async throws {
        guard let webEngine else {
            return
        }
        try await webEngine.removeData(ofTypes: types, modifiedSince: modifiedSince)
    }
}


// MARK: SkipUI interop with legacy UIKit/AndroidView system

#if SKIP
protocol ViewRepresentable {

}
#elseif canImport(UIKit)
typealias ViewRepresentable = UIViewRepresentable
#elseif canImport(AppKit)
typealias ViewRepresentable = NSViewRepresentable
#else
#error("Unsupported platform")
#endif

#if SKIP

public struct MessageHandlerRouter {
    let webEngine: WebEngine
    // SKIP INSERT: @android.webkit.JavascriptInterface
    public func postMessage(_ name: String, bodyJSON: String, sourceURL: String, isMainFrame: Bool) {
        guard webEngine.configuration.allRegisteredMessageHandlerNames.contains(name) else {
            logger.error("no scriptMessageHandler for \(name)")
            return
        }
        let message = WebViewScriptMessage(
            name: name,
            bodyJSON: bodyJSON,
            sourceURL: sourceURL.isEmpty ? nil : sourceURL,
            isMainFrame: isMainFrame
        )
        Task { @MainActor [webEngine, message] in
            webEngine.configuration.scriptMessageDelegate?.webEngine(webEngine, didReceiveScriptMessage: message)
        }
        if let messageHandler = webEngine.configuration.legacyMessageHandlers[name] {
            let frameURL = URL(string: sourceURL.isEmpty ? "about:blank" : sourceURL) ?? URL(string: "about:blank")!
            let frameInfo = FrameInfo(isMainFrame: isMainFrame, request: URLRequest(url: frameURL), securityOrigin: SecurityOrigin(), webView: webEngine.webView)
            let body = try JSONSerialization.jsonObject(with: bodyJSON.data(using: .utf8)!, options: [])
            let legacyMessage = WebViewMessage(frameInfo: frameInfo, uuid: UUID(), name: name, body: body)
            Task {
                await messageHandler(legacyMessage)
            }
        }
    }
}

struct WebViewClient : android.webkit.WebViewClient {
    let isDetachedPopup: Bool
    let state: WebViewState
    let onNavigationCommitted: (() -> Void)?
    let onNavigationFinished: (() -> Void)?
    let onNavigationFailed: (() -> Void)?
    let onContentRuleBlockedNavigation: ((_ url: URL) -> Void)?
    let shouldOverrideUrlLoadingHandler: ((_ url: URL, _ isMainFrame: Bool) -> Bool)?

    /// Reports a main-frame navigation rejected by SkipWeb's Android content rules.
    func contentRuleDidBlockNavigation(to url: URL, in engine: WebEngine) {
        if isDetachedPopup, engine.androidNavigationDelegate?.webEngineDidBlockContentRuleNavigation(engine, to: url) == true {
            return
        }
        onContentRuleBlockedNavigation?(url)
    }

    override func onPageFinished(view: PlatformWebView, url: String) {
        state.updatePageState(webView: view)

        if let onNavigationFinished {
            onNavigationFinished()
        }
    }
    
    override func onPageStarted(view: PlatformWebView, url: String, favicon: android.graphics.Bitmap?) {
        state.updatePageState(webView: view)

        if let onNavigationCommitted {
            onNavigationCommitted()
        }
    }
    
    override func onReceivedError(view: PlatformWebView, request: android.webkit.WebResourceRequest, error: android.webkit.WebResourceError) {
        state.updatePageState(webView: view)

        if let onNavigationFailed {
            onNavigationFailed()
        }
    }
    
    override func shouldOverrideUrlLoading(view: PlatformWebView, request: android.webkit.WebResourceRequest) -> Bool {
        guard let url = URL(string: request.url.toString()) else {
            return false
        }
        let result = shouldOverrideUrlLoadingHandler?(url, request.isForMainFrame) ?? false
        if result {
            logger.log("Override URL loading for \(url)")
        }
        return result
    }
}

struct WebViewDownloadListener : android.webkit.DownloadListener {
    let state: WebViewState
    let onDownloadRequested: ((WebDownloadRequest) -> Void)?

    static func suggestedFilename(url: String, contentDisposition: String, mimeType: String) -> String? {
        let filename = android.webkit.URLUtil.guessFileName(url, contentDisposition, mimeType)
        if filename.isEmpty {
            return nil
        }
        return filename
    }

    override func onDownloadStart(
        url: String,
        userAgent: String,
        contentDisposition: String,
        mimetype: String,
        contentLength: Int64
    ) {
        state.isLoading = false
        state.isProvisionallyNavigating = false
        state.estimatedProgress = 0
        state.error = nil

        onDownloadRequested?(
            WebDownloadRequest(
                url: URL(string: url),
                suggestedFilename: Self.suggestedFilename(
                    url: url,
                    contentDisposition: contentDisposition,
                    mimeType: mimetype
                ),
                mimeType: mimetype.isEmpty ? nil : mimetype,
                contentDisposition: contentDisposition.isEmpty ? nil : contentDisposition,
                contentLength: contentLength
            )
        )
    }
}

/// Receives the anchor href separately from the image source returned by Android hit testing.
private final class LinkHrefHandler: android.os.Handler {
    let present: (String) -> Void

    init(present: @escaping (String) -> Void) {
        self.present = present
        super.init(android.os.Looper.getMainLooper())
    }

    override func handleMessage(message: android.os.Message) {
        if let url = message.data.getString("url"), !url.isEmpty {
            present(url)
        }
    }
}

/// Holder tying the composition-scoped file-chooser launcher to the engine currently mounted.
final class FileChooserEngineBox {
    var engine: WebEngine?
    /// This composition's launcher, so results and teardown can be matched to the requests it started.
    var launcher: androidx.activity.result.ActivityResultLauncher<android.content.Intent>?
}

final class SkipWebChromeClient : android.webkit.WebChromeClient {
    let webView: WebView
    let webEngine: WebEngine
    private var childEnginesByWebViewHash: [Int32: WebEngine] = [:]

    init(webView: WebView, webEngine: WebEngine) {
        self.webView = webView
        self.webEngine = webEngine
    }

    private func inheritParentConfiguration(for childEngine: WebEngine) -> Bool {
        let parentConfig = webEngine.configuration
        childEngine.inheritAndroidContentBlockerRuntimeIfNeeded(from: webEngine)
        if let profileError = childEngine.inheritAndroidProfile(from: parentConfig) {
            logger.error("onCreateWindow: failed to inherit parent WebProfile \(String(describing: parentConfig.profile)): \(String(describing: profileError))")
            return false
        }
        let settings = childEngine.webView.settings

        settings.setJavaScriptEnabled(parentConfig.javaScriptEnabled)
        settings.setJavaScriptCanOpenWindowsAutomatically(parentConfig.javaScriptCanOpenWindowsAutomatically)
        settings.setSupportMultipleWindows(parentConfig.uiDelegate != nil)
        settings.setSafeBrowsingEnabled(false)
        settings.setAllowContentAccess(true)
        settings.setAllowFileAccess(true)
        settings.setDomStorageEnabled(true)
        if parentConfig.customUserAgent != nil {
            settings.setUserAgentString(parentConfig.customUserAgent)
        }

        childEngine.webView.setBackgroundColor(0x000000)
        childEngine.webView.addJavascriptInterface(MessageHandlerRouter(webEngine: childEngine), "skipWebAndroidMessageHandler")
        childEngine.installAndroidScriptMessageFacadeIfNeeded()
        childEngine.installAndroidDocumentStartUserScriptsIfNeeded()
        // A detached popup must not publish its URL, title, or history into the opener.
        // setupWebView replaces these listeners with the child's owner when mounted.
        let childState = WebViewState()
        childEngine.webView.setDownloadListener(WebViewDownloadListener(
            state: childState,
            onDownloadRequested: self.webView.onDownloadRequested
        ))
        childEngine.setAndroidEmbeddedNavigationClient(WebViewClient(
            isDetachedPopup: true,
            state: childState,
            onNavigationCommitted: nil,
            onNavigationFinished: nil,
            onNavigationFailed: nil,
            onContentRuleBlockedNavigation: self.webView.onContentRuleBlockedNavigation,
            shouldOverrideUrlLoadingHandler: self.webView.shouldOverrideUrlLoading
        ))
        childEngine.webView.webChromeClient = self
        return true
    }

    override func onShowFileChooser(webView: PlatformWebView, filePathCallback: android.webkit.ValueCallback<kotlin.Array<android.net.Uri>>, fileChooserParams: android.webkit.WebChromeClient.FileChooserParams) -> Bool {
        if let handler = webEngine.configuration.androidFileChooserHandler {
            // The handler is consulted first and does not touch an outstanding default picker: when it declines,
            // `presentAndroidFileChooser` applies its one-picker-at-a-time rule to the request.
            if handler(self.webView, filePathCallback, fileChooserParams) {
                return true
            }
        }
        return self.webEngine.presentAndroidFileChooser(callback: filePathCallback, params: fileChooserParams)
    }

    override func onCreateWindow(view: PlatformWebView, isDialog: Bool, isUserGesture: Bool, resultMsg: android.os.Message) -> Bool {
        let createWindowHandler = webEngine.configuration.androidCreateWindowHandler
        let uiDelegate = webEngine.configuration.uiDelegate
        guard createWindowHandler != nil || uiDelegate != nil else {
            return false
        }

        let sourceURL = URL(string: view.getUrl() ?? "")
        let request = WebWindowRequest(
            sourceURL: sourceURL,
            targetURL: nil,
            isUserGesture: isUserGesture,
            isDialog: isDialog,
            isMainFrame: nil
        )
        let params = AndroidCreateWindowParams(
            isDialog: isDialog,
            isUserGesture: isUserGesture,
            resultMessage: resultMsg,
            parentConfigurationSnapshot: webEngine.configuration
        )

        let childEngine: WebEngine?
        if let createWindowHandler {
            childEngine = createWindowHandler(webView, request, params)
        } else {
            childEngine = uiDelegate?.webView(
                webView,
                createWebViewWith: request,
                platformContext: params
            )
        }
        guard let childEngine else {
            return false
        }

        guard inheritParentConfiguration(for: childEngine) else {
            return false
        }

        guard let transport = resultMsg.obj as? android.webkit.WebView.WebViewTransport else {
            logger.error("onCreateWindow: invalid WebViewTransport message payload")
            return false
        }

        transport.setWebView(childEngine.webView)
        resultMsg.sendToTarget()
        childEnginesByWebViewHash[childEngine.webView.hashCode()] = childEngine
        return true
    }

    override func onCloseWindow(window: PlatformWebView) {
        defer {
            super.onCloseWindow(window)
        }
        guard let childEngine = childEnginesByWebViewHash.removeValue(forKey: window.hashCode()) else {
            return
        }
        if let closeWindowHandler = webEngine.configuration.androidCloseWindowHandler {
            closeWindowHandler(self.webView, childEngine)
        } else {
            webEngine.configuration.uiDelegate?.webViewDidClose(self.webView, child: childEngine)
        }
    }
}

#endif

@available(macOS 14.0, iOS 17.0, *)
extension WebView : ViewRepresentable {
    public typealias Coordinator = WebViewCoordinator

    public func makeCoordinator() -> Coordinator {
        WebViewCoordinator(webView: self, navigator: navigator, scriptCaller: scriptCaller, config: config)
    }

    /// Applies engine settings and script/window transport before either detached or mounted loading.
    @MainActor private func configureEngineForLoading(_ webEngine: WebEngine) {
        // configure JavaScript
        #if SKIP
        let settings = webEngine.webView.settings
        settings.setJavaScriptEnabled(config.javaScriptEnabled)
        settings.setJavaScriptCanOpenWindowsAutomatically(config.javaScriptCanOpenWindowsAutomatically)
        settings.setSupportMultipleWindows(
            config.uiDelegate != nil || config.androidCreateWindowHandler != nil
        )
        settings.setSafeBrowsingEnabled(false)
        settings.setAllowContentAccess(true)
        settings.setAllowFileAccess(true)
        settings.setDomStorageEnabled(true)
        if (config.customUserAgent != nil ) {
            settings.setUserAgentString(config.customUserAgent)
        }
        webEngine.webView.setBackgroundColor(0x000000) // prevents screen flashing: https://issuetracker.google.com/issues/314821744
        webEngine.webView.addJavascriptInterface(MessageHandlerRouter(webEngine: webEngine), "skipWebAndroidMessageHandler")
        webEngine.installAndroidScriptMessageFacadeIfNeeded()
        webEngine.installAndroidDocumentStartUserScriptsIfNeeded()
        // Always install our client: it also provides <input type="file"> support (onShowFileChooser).
        webEngine.webView.webChromeClient = SkipWebChromeClient(webView: self, webEngine: webEngine)
        #else
        let configuration = webEngine.webView.configuration
        configuration.allowsAirPlayForMediaPlayback = true
        configuration.suppressesIncrementalRendering = false
        //configuration.mediaTypesRequiringUserActionForPlayback =
        //configuration.userContentController =
        //configuration.allowsInlinePredictions =
        //configuration.applicationNameForUserAgent =
        //configuration.limitsNavigationsToAppBoundDomains =
        //configuration.upgradeKnownHostsToHTTPS =

        let preferences = configuration.defaultWebpagePreferences!
        preferences.allowsContentJavaScript = config.javaScriptEnabled
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = config.javaScriptCanOpenWindowsAutomatically
        preferences.preferredContentMode = .recommended
        // preferences.isLockdownModeEnabled = false // The 'com.apple.developer.web-browser' restricted entitlement is required to disable lockdown mode

        webEngine.refreshMessageHandlers()
        webEngine.updateUserScripts()

        if (config.customUserAgent != "" ) {
            webEngine.webView.customUserAgent = config.customUserAgent
        }
        #endif
    }

    @MainActor private func setupWebView(_ webEngine: WebEngine, coordinator: WebViewCoordinator? = nil) -> WebEngine {
        webEngine.linkMenuGeneration += 1
        // Adopt the mounted owner's callbacks when reusing a prepared or popup engine.
        // In particular, a popup must not retain its parent's script-message delegate.
        webEngine.configuration.scriptMessageDelegate = config.scriptMessageDelegate
        webEngine.configuration.httpAuthenticationHandler = config.httpAuthenticationHandler
        webEngine.configuration.uiDelegate = config.uiDelegate
        #if SKIP
        webEngine.configuration.androidCreateWindowHandler = config.androidCreateWindowHandler
        webEngine.configuration.androidCloseWindowHandler = config.androidCloseWindowHandler
        webEngine.configuration.androidFileChooserHandler = config.androidFileChooserHandler
        #endif
        configureEngineForLoading(webEngine)
        #if SKIP
        webEngine.webView.setDownloadListener(WebViewDownloadListener(
            state: state,
            onDownloadRequested: onDownloadRequested
        ))
        webEngine.setAndroidEmbeddedNavigationClient(WebViewClient(
            isDetachedPopup: false,
            state: state,
            onNavigationCommitted: onNavigationCommitted,
            onNavigationFinished: onNavigationFinished,
            onNavigationFailed: onNavigationFailed,
            onContentRuleBlockedNavigation: onContentRuleBlockedNavigation,
            shouldOverrideUrlLoadingHandler: shouldOverrideUrlLoading
        ))
        coordinator?.configureAndroidScrollTracking(webView: webEngine.webView)

        // Cross-platform link context menu on Android: when the
        // user long-presses a link or image-link, build the same
        // `WebContextMenuAction` list the iOS WKUIDelegate uses and
        // render it as a centered `AlertDialog`. Without
        // `linkContextMenuActions` configured, fall through to
        // Android's default text-selection action mode.
        //
        // `PopupMenu` was rejected here: it anchors to the WebView
        // and bottom-lefts itself in the viewport, which feels
        // disconnected from the link the user pressed. `AlertDialog`
        // centers on screen and shows the URL as the dialog title so
        // the user can confirm what they're acting on.
        let configRef = self.config
        webEngine.webView.setOnLongClickListener { view in
            let nativeWebView = view as android.webkit.WebView
            let hitTest = nativeWebView.hitTestResult
            guard configRef.linkContextMenuActions != nil else { return false }
            let generation = webEngine.linkMenuGeneration
            let pageURL = nativeWebView.url
            let present: (String) -> Void = { urlString in
                guard webEngine.isCurrentLinkMenu(generation: generation, pageURL: pageURL),
                      let url = URL(string: urlString),
                      let provider = configRef.linkContextMenuActions else { return }
                let actions = provider(url)
                guard !actions.isEmpty else { return }
                let titles: kotlin.Array<CharSequence> = kotlin.Array(actions.count) { i in
                    actions[i].title as CharSequence
                }
                let builder = android.app.AlertDialog.Builder(UIApplication.shared.androidActivity ?? view.context)
                builder.setTitle(url.absoluteString)
                builder.setItems(titles) { _, which in
                    if webEngine.isCurrentLinkMenu(generation: generation, pageURL: pageURL),
                       which >= 0 && which < actions.count {
                        actions[which].handler(url)
                    }
                }
                builder.create().show()
            }
            if hitTest.type == android.webkit.WebView.HitTestResult.SRC_IMAGE_ANCHOR_TYPE {
                let handler = LinkHrefHandler(present: present)
                nativeWebView.requestFocusNodeHref(handler.obtainMessage())
                return true
            }
            if hitTest.type == android.webkit.WebView.HitTestResult.SRC_ANCHOR_TYPE,
               let url = hitTest.extra {
                present(url)
                return true
            }
            return false
        }

        //settings.setAlgorithmicDarkeningAllowed(boolean allow)
        //settings.setAllowContentAccess(boolean allow)
        //settings.setAllowFileAccess(boolean allow)
        //settings.setAllowFileAccessFromFileURLs(boolean flag) // deprecated
        //settings.setAllowUniversalAccessFromFileURLs(boolean flag) // deprecated
        //settings.setBlockNetworkImage(boolean flag)
        //settings.setBlockNetworkLoads(boolean flag)
        //settings.setBuiltInZoomControls(boolean enabled)
        //settings.setCacheMode(int mode)
        //settings.setCursiveFontFamily(String font)
        //settings.setDatabaseEnabled(boolean flag)
        //settings.setDatabasePath(String databasePath) // deprecated
        //settings.setDefaultFixedFontSize(int size)
        //settings.setDefaultFontSize(int size)
        //settings.setDefaultTextEncodingName(String encoding)
        //settings.setDefaultZoom(WebSettings.ZoomDensity zoom) // deprecated
        //settings.setDisabledActionModeMenuItems(int menuItems)
        //settings.setDisplayZoomControls(boolean enabled)
        //settings.setEnableSmoothTransition(boolean enable) // deprecated
        //settings.setFantasyFontFamily(String font)
        //settings.setFixedFontFamily(String font)
        //settings.setForceDark(int forceDark) // deprecated
        //settings.setGeolocationDatabasePath(String databasePath) // deprecated
        //settings.setGeolocationEnabled(boolean flag)
        //settings.setJavaScriptCanOpenWindowsAutomatically(boolean flag)
        //settings.setLayoutAlgorithm(WebSettings.LayoutAlgorithm l)
        //settings.setLightTouchEnabled(boolean enabled) // deprecated
        //settings.setLoadWithOverviewMode(boolean overview)
        //settings.setLoadsImagesAutomatically(boolean flag)
        //settings.setMediaPlaybackRequiresUserGesture(boolean require)
        //settings.setMinimumFontSize(int size)
        //settings.setMinimumLogicalFontSize(int size)
        //settings.setMixedContentMode(int mode)
        //settings.setNeedInitialFocus(boolean flag)
        //settings.setOffscreenPreRaster(boolean enabled)
        //settings.setPluginState(WebSettings.PluginState state) // deprecated
        //settings.setRenderPriority(WebSettings.RenderPriority priority) // deprecated
        //settings.setSansSerifFontFamily(String font)
        //settings.setSaveFormData(boolean save) // deprecated
        //settings.setSavePassword(boolean save) // deprecated
        //settings.setSerifFontFamily(String font)
        //settings.setStandardFontFamily(String font)
        //settings.setSupportMultipleWindows(boolean support)
        //settings.setSupportZoom(boolean support)
        //settings.setTextSize(WebSettings.TextSize t)
        //settings.setTextZoom(int textZoom)
        //settings.setUseWideViewPort(boolean use)
        //settings.setUserAgentString(String ua)
        #else
        #endif

        if navigator.webEngine !== webEngine {
            // Rebind only when needed so we do not re-trigger initial content loading.
            navigator.webEngine = webEngine
        }

        return webEngine
    }

    public func update(webView: PlatformWebView, coordinator: WebViewCoordinator? = nil) {
        coordinator?.update(from: self)
        #if !SKIP
        if let coordinator, webView.navigationDelegate == nil {
            WebEngine.bindNavigationDelegate(coordinator, to: webView)
        }
        webView.uiDelegate = coordinator
        webView.scrollView.delegate = coordinator
        webView.scrollView.isScrollEnabled = config.isScrollEnabled
        #endif
        //logger.info("WebView.update: \(webView)")
    }

    #if SKIP

    // Without `remember` recompositions recreate WebViewCoordinator, which resets scroll-tracking state and can swap scrollViewProxy identity mid-session
    @Composable
    private func rememberedCoordinator() -> WebViewCoordinator {
        // SKIP INSERT: return androidx.compose.runtime.remember { makeCoordinator() }
        return makeCoordinator()
    }

    @Composable
    private func rememberedFileChooserBox() -> FileChooserEngineBox {
        // SKIP INSERT: return androidx.compose.runtime.remember { FileChooserEngineBox() }
        return FileChooserEngineBox()
    }

    /// Registers the Activity Result launcher that backs `<input type="file">`, and cancels the request this
    /// composition's launcher started, if any is still pending, when the composition leaves.
    ///
    /// Returns nil when the host provides no `ActivityResultRegistryOwner` (for example a ComposeView outside a
    /// `ComponentActivity`): file requests are then declined instead of failing the whole composition.
    ///
    /// Limitation: if the host activity is destroyed and recreated while a picker is open (for example by a
    /// configuration change the activity does not handle itself), the selection is discarded. The new composition's
    /// launcher registers under a new key (`rememberSaveable` does not restore it here), so the registry's pending
    /// result is never claimed, and the request is cancelled when the old composition leaves.
    @Composable
    private func rememberFileChooserLauncher(_ box: FileChooserEngineBox) -> androidx.activity.result.ActivityResultLauncher<android.content.Intent>? {
        // SKIP INSERT: if (androidx.activity.compose.LocalActivityResultRegistryOwner.current == null) { return null }
        // SKIP INSERT: val launcher = androidx.activity.compose.rememberLauncherForActivityResult(androidx.activity.result.contract.ActivityResultContracts.StartActivityForResult()) { result -> box.engine?.completeAndroidFileChooser(resultCode = result.resultCode, data = result.data, launcher = box.launcher) }
        // SKIP INSERT: androidx.compose.runtime.DisposableEffect(box) { onDispose { if (box.engine?.pendingFileChooserOwner === launcher) { box.engine?.cancelPendingFileChooser() }; if (box.engine?.androidFileChooserLauncher == launcher) { box.engine?.androidFileChooserLauncher = null } } }
        // SKIP INSERT: return launcher
        return nil
    }

    public var body: some View {
        ComposeView { ctx in
            let coordinator = rememberedCoordinator()
            let fileChooserBox = rememberedFileChooserBox()
            let fileChooserLauncher = rememberFileChooserLauncher(fileChooserBox)
            fileChooserBox.launcher = fileChooserLauncher
            AndroidView(factory: { ctx in
                config.context = ctx
                let resolvedWebEngine: WebEngine
                if let persistentWebViewID {
                    resolvedWebEngine = Self.resolvePersistentWebEngine(id: persistentWebViewID) {
                        WebEngine(configuration: config)
                    }.engine
                } else {
                    // Preserve navigator-owned reuse for single WebViews without a tab cache ID.
                    resolvedWebEngine = navigator.webEngine ?? WebEngine(configuration: config)
                }
                let webEngine = setupWebView(resolvedWebEngine, coordinator: coordinator)
                navigator.webEngine = webEngine
                fileChooserBox.engine = webEngine
                webEngine.androidFileChooserLauncher = fileChooserLauncher
                let view = webEngine.webView
                if let parent = view.parent as? ViewGroup {
                    parent.removeView(view)
                }
                // AndroidView does not reliably push the parent's fill constraints into the
                // embedded WebView on the first layout pass, so we request fill sizing from both
                // Compose and the native view to avoid a zero-height viewport.
                view.layoutParams = ViewGroup.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                )
                view.minimumHeight = 1
                return view
            }, modifier: ctx.modifier.fillMaxSize(), update: { webView in
                webView.layoutParams = ViewGroup.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                )
                coordinator.update(from: self)
                coordinator.configureAndroidScrollTracking(webView: webView)
                self.update(webView: webView, coordinator: coordinator)
            })
        }
    }
    #else
    @MainActor private func makeWebEngine(id: String?, config: WebEngineConfiguration, coordinator: WebViewCoordinator) -> WebEngine {
        let resolvedEngine: (engine: WebEngine, reused: Bool)
        if let id {
            resolvedEngine = Self.resolvePersistentWebEngine(id: id) {
                let engine = WebEngine(configuration: config)
                logger.info("created WebEngine \(id): \(engine)")
                return engine
            }
        } else if let navigatorEngine = navigator.webEngine {
            // A popup WKWebView is created by WebKit before SwiftUI mounts its tab. Preserve
            // that navigator-owned child instead of creating a second WKWebView for the same
            // page when the popup intentionally has no persistent cache identifier.
            resolvedEngine = (navigatorEngine, true)
            logger.info("adopted navigator-owned WebEngine noid: \(navigatorEngine)")
        } else {
            let engine = WebEngine(configuration: config)
            resolvedEngine = (engine, false)
            logger.info("created WebEngine noid: \(engine)")
        }
        let web = resolvedEngine.engine
        if let preparedCoordinator = web.preparedUIDelegate {
            // Move popup ownership before releasing the detached coordinator.
            for (id, child) in preparedCoordinator.childEnginesByWebViewID {
                coordinator.childEnginesByWebViewID[id] = child
            }
            preparedCoordinator.childEnginesByWebViewID.removeAll()
        }
        web.preparedUIDelegate = nil

        if resolvedEngine.reused {
            for messageHandlerName in coordinator.messageHandlerNames {
                web.webView.configuration.userContentController.removeScriptMessageHandler(
                    forName: messageHandlerName,
                    contentWorld: .page
                )
            }
        }
        _ = setupWebView(web, coordinator: coordinator)

        #if !os(macOS) // API unavailable on macOS
        web.webView.isOpaque = false
        web.webView.backgroundColor = .clear
        //web?.backgroundColor = .white
        #endif

        return web
    }

    @MainActor private func create(from context: Context) -> WebEngine {
        let webEngine = makeWebEngine(id: persistentWebViewID, config: config, coordinator: context.coordinator)
        context.coordinator.navigator.webEngine = webEngine

        let webView = webEngine.webView
        Task { @MainActor in
            if let error = await webEngine.awaitContentBlockerSetup().first {
                context.coordinator.state.error = error
            }
        }

        webView.allowsLinkPreview = true
        WebEngine.bindNavigationDelegate(context.coordinator, to: webView)
        webView.scrollView.delegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = config.allowsBackForwardNavigationGestures

        #if os(iOS)
        webView.scrollView.contentInsetAdjustmentBehavior = .always
        //webView.scrollView.contentInsetAdjustmentBehavior = .scrollableAxes
        webView.scrollView.isScrollEnabled = config.isScrollEnabled
        webView.pageZoom = config.pageZoom
        webView.isOpaque = config.isOpaque
        webView.isInspectable = true
        webView.isFindInteractionEnabled = true

        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true

        if config.allowsPullToRefresh == true {
            // add a pull-to-refresh control to the page

            webView.scrollView.refreshControl = UIRefreshControl()
            webView.scrollView.refreshControl?.addTarget(context.coordinator, action: #selector(Coordinator.handleRefreshControl), for: .valueChanged)
        }

        let coordinator = context.coordinator

        webView.publisher(for: \.title)
            .receive(on: DispatchQueue.main)
            .sink { [weak coordinator] title in
                if let title = title, !title.isEmpty {
                    coordinator?.state.pageTitle = title
                }
            }
            .store(in: &coordinator.subscriptions)

        webView.publisher(for: \.url)
            .receive(on: DispatchQueue.main)
            .sink { [weak coordinator] url in
                coordinator?.state.url = url
            }
            .store(in: &coordinator.subscriptions)

        webView.publisher(for: \.estimatedProgress)
            .receive(on: DispatchQueue.main)
            .sink { [weak coordinator] progress in
                withAnimation(progress == 0.0 ? .none : .interpolatingSpring) {
                    coordinator?.state.estimatedProgress = progress
                }
            }
            .store(in: &coordinator.subscriptions)

        webView.publisher(for: \.themeColor)
            .receive(on: DispatchQueue.main)
            .sink { [weak coordinator] themeColor in
                coordinator?.state.themeColor = themeColor.flatMap(Color.init(uiColor:))
            }
            .store(in: &coordinator.subscriptions)

        webView.publisher(for: \.underPageBackgroundColor)
            .receive(on: DispatchQueue.main)
            .sink { [weak coordinator] backgroundColor in
                coordinator?.state.backgroundColor = backgroundColor.flatMap(Color.init(uiColor:))
            }
            .store(in: &coordinator.subscriptions)

        webView.publisher(for: \.canGoBack)
            .receive(on: DispatchQueue.main)
            .sink { [weak coordinator] canGoBack in
                coordinator?.state.canGoBack = canGoBack
            }
            .store(in: &coordinator.subscriptions)

        webView.publisher(for: \.canGoForward)
            .receive(on: DispatchQueue.main)
            .sink { [weak coordinator] canGoForward in
                coordinator?.state.canGoForward = canGoForward
            }
            .store(in: &coordinator.subscriptions)

        #endif

        if context.coordinator.scriptCaller == nil, let scriptCaller = scriptCaller {
            context.coordinator.scriptCaller = scriptCaller
        }
        context.coordinator.scriptCaller?.caller = { [weak webView] script, completion in
            guard let webView else {
                completion?(nil, CancellationError())
                return
            }
            webView.evaluateJavaScript(script, completionHandler: completion)
        }

        context.coordinator.scriptCaller?.asyncCaller = { [weak webView] js, args, frame, world in
            guard let webView else {
                throw CancellationError()
            }
            // work-around for iOS<18.4 crash: https://github.com/skiptools/skip-web/issues/8
            return try await webView.evaluateJavaScript(js)

            #if false
            let world = world ?? .defaultClient
            if let args = args {
                return try await webView.callAsyncJavaScript(js, arguments: args, in: frame, contentWorld: world)
            } else {
                return try await webView.callAsyncJavaScript(js, in: frame, contentWorld: world)
            }
            #endif
        }

        // In case we retrieved a cached web view that is already warm but we don't know it.
        //webView.evaluateJavaScript("window.webkit.messageHandlers.swiftUIWebViewIsWarm.postMessage({})")

        //return WebViewController(webView: webView, persistentWebViewID: persistentWebViewID)

        return webEngine
    }

    #if canImport(UIKit)
    public func makeUIView(context: Context) -> WKWebView { create(from: context).webView }
    public func updateUIView(_ uiView: WKWebView, context: Context) { update(webView: uiView, coordinator: context.coordinator) }
    #elseif canImport(AppKit)
    public func makeNSView(context: Context) -> WKWebView { create(from: context).webView }
    public func updateNSView(_ nsView: WKWebView, context: Context) { update(webView: nsView, coordinator: context.coordinator) }
    #endif
    #endif
}

@available(macOS 14.0, iOS 17.0, *)
@MainActor public class WebViewCoordinator: WebObjectBase {
    private var webView: WebView

    var navigator: WebViewNavigator
    var scriptCaller: WebViewScriptCaller?
    var config: WebEngineConfiguration
    let scrollViewProxy: WebScrollViewProxy
    var lastScrollOffset: CGPoint = .zero
    
    var compiledContentRules = [String: ContentRuleList]()

    #if !SKIP
    var subscriptions: Set<AnyCancellable> = []
    var childEnginesByWebViewID: [ObjectIdentifier: WebEngine] = [:]
    var suppressNextPageLoadPolicyCancellationFailure = false
    #else
    var androidScrollTracker: AndroidScrollTracker?
    #endif

    var state: WebViewState {
        get { webView.state }
        set { webView.state = newValue }
    }

    var messageHandlerNames: [String] {
        Array(config.allRegisteredMessageHandlerNames)
    }

    init(webView: WebView, navigator: WebViewNavigator, scriptCaller: WebViewScriptCaller? = nil, config: WebEngineConfiguration) {
        self.webView = webView
        self.navigator = navigator
        self.scriptCaller = scriptCaller
        self.config = config
        self.scrollViewProxy = WebScrollViewProxy(isScrollEnabled: config.isScrollEnabled)
        #if SKIP
        self.androidScrollTracker = nil
        #endif

        // TODO: Make about:blank history initialization optional via configuration.
//        #warning("confirm this still works")
//        if  webView.state.backList.isEmpty && webView.state.forwardList.isEmpty && webView.state.url?.absoluteString == "about:blank" {
//            Task { @MainActor in
//                webView.action = .load(URLRequest(url: URL(string: "about:blank")!))
//            }
//        }
    }


    func update(from webView: WebView) {
        self.webView = webView
        self.navigator = webView.navigator
        if let scriptCaller = webView.scriptCaller {
            self.scriptCaller = scriptCaller
        }
        self.config = webView.config
        // A shared configuration already has the current handler. Writing its observed
        // closure back to itself would schedule another SwiftUI update indefinitely.
        if let engineConfiguration = navigator.webEngine?.configuration,
           engineConfiguration !== webView.config {
            engineConfiguration.httpAuthenticationHandler = webView.config.httpAuthenticationHandler
        }
        let snapshot = proxySnapshot()
        updateScrollProxy(
            contentOffset: snapshot.contentOffset,
            contentSize: snapshot.contentSize,
            visibleSize: snapshot.visibleSize,
            isTracking: scrollViewProxy.isTracking,
            isDragging: scrollViewProxy.isDragging,
            isDecelerating: scrollViewProxy.isDecelerating
        )
    }

    @discardableResult func openURL(url: URL, newTab: Bool) -> PlatformWebView? {
        // TODO: handle newTab
        navigator.load(url: url)
        return nil // TODO: return new PlatformWebView
    }

    #if canImport(UIKit)
    @objc func handleRefreshControl(sender: UIRefreshControl) {
        sender.endRefreshing()
        logger.log("refreshing")
        DispatchQueue.main.async {
            self.webView.navigator.reload()
        }
    }
    #endif

    var publicScrollDelegate: (any SkipWebScrollDelegate)? {
        webView.scrollDelegate
    }

    func finishDownloadRequest(_ request: WebDownloadRequest) {
        scriptCaller?.removeAllMultiTargetFrames()
        state.isLoading = false
        state.isProvisionallyNavigating = false
        state.estimatedProgress = 0
        state.error = nil
        webView.onDownloadRequested?(request)
    }

    #if !SKIP
    func consumePageLoadPolicyCancellationSuppression() -> Bool {
        let shouldSuppress = suppressNextPageLoadPolicyCancellationFailure
        suppressNextPageLoadPolicyCancellationFailure = false
        return shouldSuppress
    }

    func shouldSuppressPolicyCancellationFailure(_ error: Error) -> Bool {
        guard suppressNextPageLoadPolicyCancellationFailure else {
            return false
        }
        let nsError = error as NSError
        guard nsError.domain == "WebKitErrorDomain", nsError.code == 102 else {
            return false
        }
        suppressNextPageLoadPolicyCancellationFailure = false
        return true
    }

    func contentDispositionHeader(from response: URLResponse) -> String? {
        guard let httpResponse = response as? HTTPURLResponse else {
            return nil
        }

        for (name, value) in httpResponse.allHeaderFields {
            guard String(describing: name).caseInsensitiveCompare("Content-Disposition") == .orderedSame else {
                continue
            }
            return String(describing: value)
        }

        return nil
    }

    func downloadRequest(from response: URLResponse, contentDisposition: String?) -> WebDownloadRequest {
        WebDownloadRequest(
            url: response.url,
            suggestedFilename: response.suggestedFilename,
            mimeType: response.mimeType,
            contentDisposition: contentDisposition,
            contentLength: response.expectedContentLength
        )
    }
    #endif

    func proxySnapshot() -> (contentOffset: CGPoint, contentSize: CGSize, visibleSize: CGSize) {
        (
            contentOffset: CGPoint(x: scrollViewProxy.contentOffset.x, y: scrollViewProxy.contentOffset.y),
            contentSize: CGSize(width: scrollViewProxy.contentSize.width, height: scrollViewProxy.contentSize.height),
            visibleSize: CGSize(width: scrollViewProxy.visibleSize.width, height: scrollViewProxy.visibleSize.height)
        )
    }

    func updateScrollProxy(contentOffset: CGPoint,
                           contentSize: CGSize,
                           visibleSize: CGSize,
                           isTracking: Bool,
                           isDragging: Bool,
                           isDecelerating: Bool) {
        scrollViewProxy.update(
            contentOffset: WebScrollPoint(x: Double(contentOffset.x), y: Double(contentOffset.y)),
            contentSize: WebScrollSize(width: Double(contentSize.width), height: Double(contentSize.height)),
            visibleSize: WebScrollSize(width: Double(visibleSize.width), height: Double(visibleSize.height)),
            isTracking: isTracking,
            isDragging: isDragging,
            isDecelerating: isDecelerating,
            isScrollEnabled: config.isScrollEnabled
        )
    }

    func updateScrollingDown(contentOffset: CGPoint,
                             contentSize: CGSize,
                             visibleSize: CGSize,
                             isTracking: Bool) {
        if state.isLoading {
            return
        }

        let offsetY = contentOffset.y
        // Tolerance covers Android's CSS-px vs device-px unit mismatch
        // between `getContentHeight()` and `getScrollY()` — without it
        // the comparison rounds just shy of the real bottom on most
        // Compose builds and the chrome never reappears at the footer.
        let atBottomEdge = (offsetY + visibleSize.height) >= (contentSize.height - 4.0)

        // Reaching the bottom edge is reported even during inertial
        // scroll (after the user has lifted their finger) so any
        // browser chrome tied to `scrollingDown` reappears once the
        // page can't be scrolled further. Without this carve-out the
        // chrome stays hidden because the existing `!isTracking` guard
        // below would drop the final-frame update that lands on the
        // bottom edge via momentum.
        if atBottomEdge {
            if state.scrollingDown {
                state.scrollingDown = false
            }
            lastScrollOffset = contentOffset
            return
        }

        // Preserve the existing toolbar-direction semantics: only user
        // tracking updates direction, inertial scrolling is ignored.
        if !isTracking {
            return
        }

        defer { lastScrollOffset = contentOffset }

        let isScrollingDown = offsetY > 0 && offsetY > lastScrollOffset.y
        if state.scrollingDown != isScrollingDown {
            state.scrollingDown = isScrollingDown
        }
    }

    #if SKIP
    func configureAndroidScrollTracking(webView: PlatformWebView) {
        if let existingTracker = navigator.androidScrollTracker {
            existingTracker.updateCoordinator(self)
            existingTracker.attach(to: webView)
            androidScrollTracker = existingTracker
            return
        }

        let tracker = AndroidScrollTracker(coordinator: self)
        tracker.attach(to: webView)
        navigator.androidScrollTracker = tracker
        androidScrollTracker = tracker
    }
    #endif
}

#if SKIP
@available(macOS 14.0, iOS 17.0, *)
@MainActor
final class AndroidScrollTracker {
    private weak var coordinator: WebViewCoordinator?
    private weak var attachedWebView: PlatformWebView?
    private var touchOrigin: CGPoint?
    private var velocityTracker: android.view.VelocityTracker?
    private var isTrackingTouch = false
    private var isDragging = false
    private var didBeginDragging = false
    private var isDecelerating = false
    private var touchCancelGeneration: Int = 0
    private var decelerationGeneration: Int = 0
    private let touchCancelGracePeriodNanoseconds: Int = 120_000_000
    private let decelerationQuietPeriodNanoseconds: Int = 120_000_000

    private var currentContentOffset: CGPoint {
        coordinator?.proxySnapshot().contentOffset ?? .zero
    }

    private var currentContentSize: CGSize {
        coordinator?.proxySnapshot().contentSize ?? .zero
    }

    private var currentVisibleSize: CGSize {
        coordinator?.proxySnapshot().visibleSize ?? .zero
    }

    init(coordinator: WebViewCoordinator) {
        self.coordinator = coordinator
    }

    func updateCoordinator(_ coordinator: WebViewCoordinator) {
        self.coordinator = coordinator
    }

    func attach(to webView: PlatformWebView) {
        attachedWebView = webView
        webView.setOnScrollChangeListener { [weak self, weak webView] _, scrollX, scrollY, oldScrollX, oldScrollY in
            guard let self, let webView else {
                return
            }
            let snapshot = self.snapshot(from: webView)
            self.handleScrollChanged(
                scrollX: scrollX,
                scrollY: scrollY,
                oldScrollX: oldScrollX,
                oldScrollY: oldScrollY,
                visibleSize: snapshot.visibleSize,
                contentSize: snapshot.contentSize
            )
        }
        webView.setOnTouchListener { [weak self, weak webView] _, motionEvent in
            guard let self, let webView else {
                return false
            }
            guard let motionEvent else {
                return false
            }
            self.handleMotionEvent(motionEvent, on: webView)
            return false
        }
    }

    static func scaledContentSize(visibleSize: CGSize,
                                  contentWidth: Double,
                                  contentHeight: Double,
                                  scale: Double) -> CGSize {
        CGSize(
            width: max(visibleSize.width, contentWidth * scale),
            height: max(visibleSize.height, contentHeight * scale)
        )
    }

    private func snapshot(from webView: PlatformWebView) -> (contentOffset: CGPoint, contentSize: CGSize, visibleSize: CGSize) {
        let visibleSize = CGSize(width: Double(webView.getWidth()), height: Double(webView.getHeight()))
        let scale = max(Double(webView.getScale()), 1.0)
        return (
            contentOffset: CGPoint(x: Double(webView.getScrollX()), y: Double(webView.getScrollY())),
            contentSize: Self.scaledContentSize(
                visibleSize: visibleSize,
                contentWidth: visibleSize.width / scale,
                contentHeight: Double(webView.getContentHeight()),
                scale: scale
            ),
            visibleSize: visibleSize
        )
    }

    func handleMotionEvent(_ motionEvent: android.view.MotionEvent, on webView: PlatformWebView) {
        switch motionEvent.actionMasked {
        case android.view.MotionEvent.ACTION_DOWN:
            touchCancelGeneration += 1
            resetVelocityTracker()
            velocityTracker = android.view.VelocityTracker.obtain()
            velocityTracker?.addMovement(motionEvent)
            handleTouchDown(at: CGPoint(x: Double(motionEvent.x), y: Double(motionEvent.y)), webView: webView)
        case android.view.MotionEvent.ACTION_MOVE:
            touchCancelGeneration += 1
            velocityTracker?.addMovement(motionEvent)
            handleTouchMove(to: CGPoint(x: Double(motionEvent.x), y: Double(motionEvent.y)), webView: webView)
        case android.view.MotionEvent.ACTION_UP:
            touchCancelGeneration += 1
            velocityTracker?.addMovement(motionEvent)
            velocityTracker?.computeCurrentVelocity(1000)
            let velocity = CGPoint(
                x: Double(velocityTracker?.xVelocity ?? 0.0),
                y: Double(velocityTracker?.yVelocity ?? 0.0)
            )
            handleTouchEnd(velocity: velocity)
            resetVelocityTracker()
        case android.view.MotionEvent.ACTION_CANCEL:
            scheduleTouchCancelFinalization()
        default:
            break
        }
    }

    func handleTouchDown(at point: CGPoint, webView: PlatformWebView) {
        isTrackingTouch = true
        if isDecelerating {
            finishDeceleration()
        }
        touchOrigin = point
        isDragging = false
        didBeginDragging = false
        // Keep the touch stream owned by WebView so ACTION_UP/CANCEL remains reliable.
        webView.getParent()?.requestDisallowInterceptTouchEvent(true)
        guard let coordinator else {
            return
        }
        coordinator.scrollViewProxy.dragEndContentVelocity = WebScrollPoint()
        let snapshot = snapshot(from: webView)
        coordinator.updateScrollProxy(
            contentOffset: snapshot.contentOffset,
            contentSize: snapshot.contentSize,
            visibleSize: snapshot.visibleSize,
            isTracking: true,
            isDragging: false,
            isDecelerating: isDecelerating
        )
    }

    func handleTouchMove(to point: CGPoint, webView: PlatformWebView) {
        guard let coordinator else {
            return
        }
        guard let touchOrigin else {
            return
        }
        guard !isDragging else {
            return
        }
        let touchSlop = Double(android.view.ViewConfiguration.get(webView.getContext()).scaledTouchSlop)
        let deltaX = abs(point.x - touchOrigin.x)
        let deltaY = abs(point.y - touchOrigin.y)
        guard max(deltaX, deltaY) > touchSlop else {
            return
        }
        isDragging = true
        didBeginDragging = true
        webView.getParent()?.requestDisallowInterceptTouchEvent(true)
        let snapshot = snapshot(from: webView)
        coordinator.updateScrollProxy(
            contentOffset: snapshot.contentOffset,
            contentSize: snapshot.contentSize,
            visibleSize: snapshot.visibleSize,
            isTracking: isTrackingTouch,
            isDragging: true,
            isDecelerating: false
        )
        coordinator.publicScrollDelegate?.scrollViewWillBeginDragging(coordinator.scrollViewProxy)
    }

    func handleTouchEnd(velocity: CGPoint) {
        touchCancelGeneration += 1
        guard let coordinator else {
            isTrackingTouch = false
            touchOrigin = nil
            isDragging = false
            didBeginDragging = false
            return
        }
        let snapshot = attachedWebView.map(snapshot(from:)) ?? (
            contentOffset: currentContentOffset,
            contentSize: currentContentSize,
            visibleSize: currentVisibleSize
        )
        let wasDragging = didBeginDragging
        defer {
            attachedWebView?.getParent()?.requestDisallowInterceptTouchEvent(false)
            isTrackingTouch = false
            touchOrigin = nil
            isDragging = false
            didBeginDragging = false
        }
        guard wasDragging else {
            coordinator.updateScrollProxy(
                contentOffset: snapshot.contentOffset,
                contentSize: snapshot.contentSize,
                visibleSize: snapshot.visibleSize,
                isTracking: false,
                isDragging: false,
                isDecelerating: isDecelerating
            )
            return
        }

        // Android reports pointer velocity. Negate it so the portable value follows
        // content-offset direction, matching increasing scroll X/Y on both platforms.
        coordinator.scrollViewProxy.dragEndContentVelocity = WebScrollPoint(
            x: -velocity.x,
            y: -velocity.y
        )
        let minimumFlingVelocity = Double(
            android.view.ViewConfiguration.get(
                attachedWebView?.getContext() ?? coordinator.config.context ?? ProcessInfo.processInfo.androidContext
            ).scaledMinimumFlingVelocity
        )
        let speed = max(abs(velocity.x), abs(velocity.y))
        let willDecelerate = speed >= minimumFlingVelocity

        coordinator.updateScrollProxy(
            contentOffset: snapshot.contentOffset,
            contentSize: snapshot.contentSize,
            visibleSize: snapshot.visibleSize,
            isTracking: false,
            isDragging: false,
            isDecelerating: willDecelerate
        )
        coordinator.publicScrollDelegate?.scrollViewDidEndDragging(coordinator.scrollViewProxy, willDecelerate: willDecelerate)

        if willDecelerate {
            isDecelerating = true
            coordinator.updateScrollProxy(
                contentOffset: snapshot.contentOffset,
                contentSize: snapshot.contentSize,
                visibleSize: snapshot.visibleSize,
                isTracking: false,
                isDragging: false,
                isDecelerating: true
            )
            coordinator.publicScrollDelegate?.scrollViewWillBeginDecelerating(coordinator.scrollViewProxy)
            scheduleDecelerationIdleCheck()
        } else {
            isDecelerating = false
            decelerationGeneration += 1
        }
    }

    private func scheduleTouchCancelFinalization() {
        guard isTrackingTouch || isDragging || didBeginDragging else {
            return
        }
        touchCancelGeneration += 1
        let generation = touchCancelGeneration
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            try? await Task.sleep(nanoseconds: UInt64(self.touchCancelGracePeriodNanoseconds))
            guard self.touchCancelGeneration == generation else {
                return
            }
            self.handleTouchEnd(velocity: .zero)
            self.resetVelocityTracker()
        }
    }

    func handleScrollChanged(scrollX: Int,
                             scrollY: Int,
                             oldScrollX: Int,
                             oldScrollY: Int,
                             visibleSize: CGSize,
                             contentSize: CGSize) {
        guard let coordinator else {
            return
        }
        let didMove = (scrollX != oldScrollX) || (scrollY != oldScrollY)

        // Some Android WebView builds do not deliver reliable ACTION_MOVE while
        // dragging. When touch is active and scroll delta appears, synthesize
        // drag-begin directly from scroll movement.
        if isTrackingTouch, !isDragging, didMove {
            isDragging = true
            didBeginDragging = true
            let contentOffset = CGPoint(x: Double(scrollX), y: Double(scrollY))
            coordinator.updateScrollProxy(
                contentOffset: contentOffset,
                contentSize: contentSize,
                visibleSize: visibleSize,
                isTracking: true,
                isDragging: true,
                isDecelerating: false
            )
            coordinator.publicScrollDelegate?.scrollViewWillBeginDragging(coordinator.scrollViewProxy)
        }

        let contentOffset = CGPoint(x: Double(scrollX), y: Double(scrollY))
        coordinator.updateScrollProxy(
            contentOffset: contentOffset,
            contentSize: contentSize,
            visibleSize: visibleSize,
            isTracking: isTrackingTouch,
            isDragging: isDragging,
            isDecelerating: isDecelerating
        )
        coordinator.publicScrollDelegate?.scrollViewDidScroll(coordinator.scrollViewProxy)
        coordinator.updateScrollingDown(
            contentOffset: contentOffset,
            contentSize: contentSize,
            visibleSize: visibleSize,
            isTracking: isTrackingTouch
        )

        if isDecelerating, didMove {
            scheduleDecelerationIdleCheck()
        }
    }

    private func scheduleDecelerationIdleCheck() {
        decelerationGeneration += 1
        let generation = decelerationGeneration
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            try? await Task.sleep(nanoseconds: UInt64(self.decelerationQuietPeriodNanoseconds))
            guard self.isDecelerating, self.decelerationGeneration == generation else {
                return
            }
            self.finishDeceleration()
        }
    }

    private func finishDeceleration() {
        guard let coordinator else {
            return
        }
        guard isDecelerating else {
            return
        }
        isDecelerating = false
        decelerationGeneration += 1
        let snapshot = attachedWebView.map(snapshot(from:)) ?? (
            contentOffset: currentContentOffset,
            contentSize: currentContentSize,
            visibleSize: currentVisibleSize
        )
        coordinator.updateScrollProxy(
            contentOffset: snapshot.contentOffset,
            contentSize: snapshot.contentSize,
            visibleSize: snapshot.visibleSize,
            isTracking: false,
            isDragging: false,
            isDecelerating: false
        )
        coordinator.publicScrollDelegate?.scrollViewDidEndDecelerating(coordinator.scrollViewProxy)
    }

    private func resetVelocityTracker() {
        velocityTracker?.recycle()
        velocityTracker = nil
    }
}
#endif

// Adaptations from android.webkit.WebView to WKWebView
extension PlatformWebView {
    var currentURL: URL? {
        #if !SKIP
        return url
        #else
        guard let raw = getUrl() else {
            return nil
        }
        return URL(string: raw)
        #endif
    }

    var backList: [WebHistoryItem] {
        #if !SKIP
        return backForwardList.backList.map { WebHistoryItem(item: $0) }
        #else
        let bfl = copyBackForwardList()
        if bfl.currentIndex == 0 { return [] }
        return (0..<bfl.currentIndex).map { WebHistoryItem(item: bfl.getItemAtIndex($0)) }
        #endif
    }

    var forwardList: [WebHistoryItem] {
        #if !SKIP
        return backForwardList.forwardList.map { WebHistoryItem(item: $0) }
        #else
        let bfl = copyBackForwardList()
        if bfl.currentIndex >= (bfl.size - 1) { return [] }
        return (bfl.currentIndex+1..<bfl.size).map { WebHistoryItem(item: bfl.getItemAtIndex($0)) }
        #endif
    }

    #if SKIP
    var canGoBack: Bool {
        canGoBack()
    }

    var canGoForward: Bool {
        canGoForward()
    }

    var isLoading: Bool {
        getProgress() < 100
    }

    var estimatedProgress: Double {
        // getProgress(): the progress for the current page between 0 and 100
        Double(getProgress()) / 100.0
    }
    #endif
}

#if !SKIP
@available(macOS 14.0, iOS 17.0, *)
extension WebViewCoordinator: WebUIDelegate {

    @MainActor public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        logger.log("createWebViewWith: \(configuration) \(navigationAction)")
        let request = WebWindowRequest(
            sourceURL: webView.url,
            targetURL: navigationAction.request.url,
            isUserGesture: nil,
            isDialog: nil,
            isMainFrame: navigationAction.targetFrame?.isMainFrame
        )
        let params = WebKitCreateWindowParams(
            configuration: configuration,
            navigationAction: navigationAction,
            windowFeatures: windowFeatures,
            parentConfigurationSnapshot: config.popupChildMirroredConfiguration(),
            parentIsInspectable: webView.isInspectable
        )
        guard let childEngine = config.uiDelegate?.webView(
            self.webView,
            createWebViewWith: request,
            platformContext: params
        ) else {
            return nil
        }

        // WebKit requires the returned child WKWebView to be initialized with the
        // exact `configuration` received in this callback. If that contract is
        // violated, WebKit can raise NSInternalInconsistencyException:
        // "Returned WKWebView was not created with the given configuration."
        switch PopupConfigRegistry.verifyAndConsume(
            childWebViewID: ObjectIdentifier(childEngine.webView),
            expectedConfigID: ObjectIdentifier(configuration)
        ) {
        case .matched:
            break
        case .mismatch:
            logger.error("SkipWeb popup contract violation: child WKWebView was not initialized with the WKWebViewConfiguration provided by WKUIDelegate createWebViewWith. This can trigger NSInternalInconsistencyException: 'Returned WKWebView was not created with the given configuration.' Popup creation will continue.")
        case .missingRegistration:
            if PopupConfigRegistry.shouldLogMissingRegistrationWarning() {
                logger.warning("SkipWeb popup contract could not be verified because no popup construction record was found. Return a child created by platformContext.makeChildWebEngine(...) from your createWebViewWith delegate. Violating this WebKit contract can trigger NSInternalInconsistencyException: 'Returned WKWebView was not created with the given configuration.'")
            }
        }

        childEnginesByWebViewID[ObjectIdentifier(childEngine.webView)] = childEngine
        logger.info(
            "retained popup child WebEngine owner=WebViewCoordinator childCount=\(self.childEnginesByWebViewID.count): \(childEngine)"
        )
        return childEngine.webView
    }

    @MainActor public func webViewDidClose(_ webView: WKWebView) {
        guard let childEngine = childEnginesByWebViewID.removeValue(forKey: ObjectIdentifier(webView)) else {
            return
        }
        logger.info(
            "released popup child WebEngine owner=WebViewCoordinator childCount=\(self.childEnginesByWebViewID.count): \(childEngine)"
        )
        config.uiDelegate?.webViewDidClose(self.webView, child: childEngine)
    }

    @MainActor public func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo, completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void) {
        guard let url = elementInfo.linkURL else {
            completionHandler(nil)
            return
        }

        logger.log("webView contextMenuConfigurationFor: \(url)")

        // Bridge the cross-platform `WebContextMenuAction` list from
        // the host app's configuration into native `UIAction`s. The
        // same actions list drives Android's long-click dialog.
        let actionsProvider = self.config.linkContextMenuActions
        logger.log("contextMenuConfigurationFor: configuration id=\(ObjectIdentifier(self.config).hashValue) provider set = \(actionsProvider != nil)")
        guard let actionsProvider else {
            completionHandler(nil)
            return
        }
        let actions = actionsProvider(url)
        logger.log("contextMenuConfigurationFor: \(actions.count) actions")
        guard !actions.isEmpty else {
            completionHandler(nil)
            return
        }
        let uiActions: [UIAction] = actions.map { action in
            UIAction(title: action.title) { _ in
                action.handler(url)
            }
        }
        let menu = UIMenu(title: "", children: uiActions)
        let configuration = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            return menu
        }

        completionHandler(configuration)
    }
}

@available(macOS 14.0, iOS 17.0, *)
extension WebViewCoordinator: WebNavigationDelegate {
    @MainActor
    public func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let engine = navigator.webEngine else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        engine.receiveHTTPAuthentication(challenge, completionHandler: completionHandler)
    }

    @MainActor
    public func webView(_ webView: PlatformWebView, didFinish navigation: WebNavigation!) {
        logger.log("webView \(webView) didFinish navigation \(webView.url?.absoluteString ?? "nil")")
        
        let state = self.webView.state
        state.isLoading = false
        state.url = webView.url
        state.isProvisionallyNavigating = false

        state.updatePageState(webView: webView)

        if let onNavigationFinished = self.webView.onNavigationFinished {
            onNavigationFinished()
        }
    }

    @MainActor
    public func webView(_ webView: PlatformWebView, didFailProvisionalNavigation navigation: WebNavigation!, withError error: Error) {
        if shouldSuppressPolicyCancellationFailure(error) {
            return
        }

        logger.log("webView(\(webView)) didFailProvisionalNavigation: \(navigation), withError: \(error)")
        scriptCaller?.removeAllMultiTargetFrames()
        self.webView.state.isLoading = false
        self.webView.state.isProvisionallyNavigating = false
        self.webView.state.error = error
        if let onNavigationFailed = self.webView.onNavigationFailed {
            onNavigationFailed()
        }
    }

    @MainActor
    public func webViewWebContentProcessDidTerminate(_ webView: PlatformWebView) {
        logger.log("webViewWebContentProcessDidTerminate: \(webView)")
    }

    @MainActor
    public func webView(_ webView: PlatformWebView, didFail navigation: WebNavigation!, withError error: Error) {
        logger.log("webView(\(webView)) didFail navigation: \(navigation), withError: \(error)")
        scriptCaller?.removeAllMultiTargetFrames()
        self.webView.state.isLoading = false
        self.webView.state.isProvisionallyNavigating = false
        self.webView.state.error = error

        state.updatePageState(webView: webView)

        if let onNavigationFailed = self.webView.onNavigationFailed {
            onNavigationFailed()
        }
    }

    @MainActor
    public func webView(_ webView: PlatformWebView, didCommit navigation: WebNavigation!) {
        scriptCaller?.removeAllMultiTargetFrames()
        self.webView.state.isLoading = true
        self.webView.state.isProvisionallyNavigating = false
        state.updatePageState(webView: webView)
        if let onNavigationCommitted = self.webView.onNavigationCommitted {
            onNavigationCommitted()
        }
    }

    @MainActor
    public func webView(_ webView: PlatformWebView, didStartProvisionalNavigation navigation: WebNavigation!) {
        navigator.webEngine?.beginHTTPAuthenticationNavigation()
        state.updatePageState(webView: webView)
        self.webView.state.estimatedProgress = 0.0
        self.webView.state.isProvisionallyNavigating = true
    }

    @MainActor
    public func webView(_ webView: PlatformWebView, decidePolicyFor navigationAction: WebNavigationAction, preferences: WebpagePreferences) async -> (NavigationActionPolicy, WebpagePreferences) {
        #if !SKIP
        suppressNextPageLoadPolicyCancellationFailure = false
        #endif

        guard let url = navigationAction.request.url else {
            return (.allow, preferences)
        }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
        if isMainFrame, let engine = navigator.webEngine, engine.configuration.desktopWebsiteForURL != nil {
            engine.prepareWebsiteMode(for: url)
            preferences.preferredContentMode = engine.isDesktopWebsite ? .desktop : .mobile
        }

        if (self.webView.shouldOverrideUrlLoading?(url, isMainFrame) ?? false) {
            logger.log("Override URL loading for \(url)")
            self.webView.state.isProvisionallyNavigating = false
            self.webView.state.isLoading = false
            return (.cancel, preferences)
        }

        #if !SKIP
        if navigationAction.shouldPerformDownload {
            finishDownloadRequest(WebDownloadRequest(url: url))
            suppressNextPageLoadPolicyCancellationFailure = true
            return (.cancel, preferences)
        }
        #endif

        return (.allow, preferences)
    }

    @MainActor
    public func webView(_ webView: PlatformWebView, decidePolicyFor navigationResponse: NavigationResponse) async -> NavigationResponsePolicy {
        #if !SKIP
        suppressNextPageLoadPolicyCancellationFailure = false

        if navigationResponse.isForMainFrame {
            let contentDisposition = contentDispositionHeader(from: navigationResponse.response)
            if WebDownloadRequest.shouldTreatResponseAsDownload(
                canShowMIMEType: navigationResponse.canShowMIMEType,
                contentDisposition: contentDisposition,
                mimeType: navigationResponse.response.mimeType,
                url: navigationResponse.response.url
            ) {
                finishDownloadRequest(
                    downloadRequest(
                        from: navigationResponse.response,
                        contentDisposition: contentDisposition
                    )
                )
                suppressNextPageLoadPolicyCancellationFailure = true
                return .cancel
            }
        }
        #endif

        if navigationResponse.isForMainFrame, let url = navigationResponse.response.url, self.webView.state.url != url {
            scriptCaller?.removeAllMultiTargetFrames()
            let newState = self.webView.state
            newState.url = url
            newState.pageHTML = nil
            newState.error = nil
            self.webView.state = newState
        }

        return .allow
    }

    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        // TODO: handle download delegate
        //download.delegate = downloadDelegate // track progress, cancellation, and file destination
    }
}

#if !SKIP
@available(macOS 14.0, iOS 17.0, *)
extension WebViewCoordinator: PageLoadNavigationForwarding {}
#endif

@available(macOS 14.0, iOS 17.0, *)
extension WebViewCoordinator: UIScrollViewDelegate {
    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateScrollProxy(
            contentOffset: scrollView.contentOffset,
            contentSize: scrollView.contentSize,
            visibleSize: scrollView.bounds.size,
            isTracking: scrollView.isTracking,
            isDragging: scrollView.isDragging,
            isDecelerating: scrollView.isDecelerating
        )
        publicScrollDelegate?.scrollViewDidScroll(scrollViewProxy)
        updateScrollingDown(
            contentOffset: scrollView.contentOffset,
            contentSize: scrollView.contentSize,
            visibleSize: scrollView.bounds.size,
            isTracking: scrollView.isTracking
        )
    }

    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        scrollViewProxy.dragEndContentVelocity = WebScrollPoint()
        updateScrollProxy(
            contentOffset: scrollView.contentOffset,
            contentSize: scrollView.contentSize,
            visibleSize: scrollView.bounds.size,
            isTracking: scrollView.isTracking,
            isDragging: true,
            isDecelerating: scrollView.isDecelerating
        )
        publicScrollDelegate?.scrollViewWillBeginDragging(scrollViewProxy)
    }

    public func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        // UIKit reports points per millisecond in content-offset direction.
        scrollViewProxy.dragEndContentVelocity = WebScrollPoint(
            x: Double(velocity.x) * 1_000,
            y: Double(velocity.y) * 1_000
        )
    }

    public func scrollViewWillBeginDecelerating(_ scrollView: UIScrollView) {
        updateScrollProxy(
            contentOffset: scrollView.contentOffset,
            contentSize: scrollView.contentSize,
            visibleSize: scrollView.bounds.size,
            isTracking: scrollView.isTracking,
            isDragging: scrollView.isDragging,
            isDecelerating: true
        )
        publicScrollDelegate?.scrollViewWillBeginDecelerating(scrollViewProxy)
    }

    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        updateScrollProxy(
            contentOffset: scrollView.contentOffset,
            contentSize: scrollView.contentSize,
            visibleSize: scrollView.bounds.size,
            isTracking: false,
            isDragging: false,
            isDecelerating: decelerate
        )
        publicScrollDelegate?.scrollViewDidEndDragging(scrollViewProxy, willDecelerate: decelerate)
    }

    public func scrollViewDidZoom(_ scrollView: UIScrollView) {
        logger.log("scrollViewDidZoom")
    }

    public func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        logger.log("scrollViewDidScrollToTop")
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        updateScrollProxy(
            contentOffset: scrollView.contentOffset,
            contentSize: scrollView.contentSize,
            visibleSize: scrollView.bounds.size,
            isTracking: false,
            isDragging: false,
            isDecelerating: false
        )
        publicScrollDelegate?.scrollViewDidEndDecelerating(scrollViewProxy)
    }
    
    public func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {

    }
}

extension UIView {
    func findViewController() -> UIViewController? {
        if let nextResponder = self.next as? UIViewController {
            return nextResponder
        } else if let nextResponder = self.next as? UIView {
            return nextResponder.findViewController()
        } else {
            return nil
        }
    }
}

#endif

// SKIP @nobridge
public class WebViewScriptCaller: Equatable, ObservableObject {
    let uuid = UUID().uuidString
    var caller: (@MainActor (String, ((Any?, Error?) -> Void)?) -> Void)? = nil
    var asyncCaller: (@MainActor (String, [String: Any]?, FrameInfo?, ContentWorld?) async throws -> Any?)? = nil

    private var multiTargetFrames = [String: FrameInfo]()

    public init() {
    }

    public static func == (lhs: WebViewScriptCaller, rhs: WebViewScriptCaller) -> Bool {
        return lhs.uuid == rhs.uuid
    }

    @MainActor
    public func evaluateJavaScript(_ js: String, completionHandler: ((Any?, Error?) -> Void)? = nil) {
        guard let caller = caller else {
            print("No caller set for WebViewScriptCaller \(uuid)") // TODO: Error
            return
        }
        caller(js, completionHandler)
    }

    @MainActor
    public func evaluateJavaScript(_ js: String, arguments: [String: Any]? = nil, frame: FrameInfo? = nil, duplicateInMultiTargetFrames: Bool = false, in world: ContentWorld? = ContentWorld.page, completionHandler: (@MainActor (Result<Any?, any Error>) async throws -> Void)? = nil) async {
        guard let asyncCaller = asyncCaller else {
            logger.error("evaluateJavaScript: no asyncCaller set for WebViewScriptCaller \(self.uuid)") // TODO: Error
            return
        }

        do {
            let result = try await asyncCaller(js, arguments, frame, world)
            // SKIP NOWARN
            try await completionHandler?(Result.success(result))
            if duplicateInMultiTargetFrames {
                for (uuid, targetFrame) in multiTargetFrames {
                    if targetFrame == frame { continue }
                    do {
                        _ = try await asyncCaller(js, arguments, targetFrame, world)
                    } catch {
                        logger.error("evaluateJavaScript error: \(error)")
                        #if !SKIP
                        if let error = error as? WKError, error.code == .javaScriptInvalidFrameTarget {
                            multiTargetFrames.removeValue(forKey: uuid)
                        } else {
                            logger.error("evaluateJavaScript: error: \(error)")
                        }
                        #endif
                    }
                }
            }
        } catch {
            // SKIP NOWARN
            try? await completionHandler?(Result.failure(error))
        }
    }

    /// Returns whether the frame was already added.
    @MainActor
    public func addMultiTargetFrame(_ frame: FrameInfo, uuid: String) -> Bool {
        var inserted = true
        if multiTargetFrames.keys.contains(uuid) && multiTargetFrames[uuid]?.request.url == frame.request.url {
            inserted = false
        }
        multiTargetFrames[uuid] = frame
        return inserted
    }

    @MainActor
    public func removeAllMultiTargetFrames() {
        multiTargetFrames.removeAll()
    }
}


#endif
#endif
