# SkipWeb

SkipWeb provides two ways to display web content in [Skip Lite](https://skip.dev) apps:

- **[WebView](#webview-customizable-embedded-web-browser)** — A fully customizable embedded browser for app-integrated web content. Supports JavaScript execution, script messages, navigation control, scroll delegates, snapshots, popups, persistent tab engines, cookies/storage, profiles, and content blockers. Backed by `WKWebView` on iOS and `android.webkit.WebView` on Android.

- **[WebBrowser](#webbrowser-lightweight-in-app-browser)** — A lightweight View modifier that opens a URL in the platform's native in-app browser (`SFSafariViewController` on iOS, Chrome Custom Tabs on Android). Ideal for external links where you want a polished browsing experience with minimal code.

## When to use `openWebBrowser` vs `WebView`

| | `openWebBrowser` | `WebView` |
| --- | --- | --- |
| **Best for** | Links to external content: docs, terms of service, blog posts, OAuth flows | App-integrated web content where you need programmatic control |
| **Browser chrome** | Provided by the OS (address bar, back/forward, share) | You build your own toolbar and controls |
| **JavaScript access** | None — the page runs in a sandboxed browser | Full `evaluateJavaScript` support |
| **Navigation control** | None — the user navigates freely within the browser | Programmatic back/forward, reload, URL changes |
| **Cookie/session sharing** | Shares the user's browser cookies and autofill | Uses the app's WebView cookie store (shared across WebViews by default; not the same store as Safari/Chrome) |
| **Customization** | Custom share-sheet actions | Full layout control, scroll delegates, snapshot API |

Use `openWebBrowser` when you want to send the user to a web page with minimal code and maximum platform-native UX. Use `WebView` when you need to embed web content as part of your app's UI with programmatic control.

## Requirements

The package currently targets Apple platforms starting at iOS 17, macOS 14, tvOS 17, watchOS 10, and Mac Catalyst 17.

Current package dependencies are:

- `skip` from `1.8.9`
- `skip-ui` from `1.54.0`
- when `SKIP_BRIDGE` is enabled, `skip-bridge` in `0.0.0..<2.0.0` and `skip-fuse-ui` from `1.15.2`

## SwiftUI WebAssembly rendering

`SkipWebWasm` is the browser backend for SwiftUI-compatible Skip views. It renders the same
Swift view tree into DOM nodes, including nested `VStack`/`HStack` composition, `Text`, `Button`,
`TextField`, `@State`/`Binding`, and layout modifiers such as `padding` and `frame`. Flexbox and
responsive CSS keep stack layouts usable from compact phones through wide desktop windows.

Keep the normal application source spelling:

```swift
import SwiftUI
import SkipWebWasm

struct ContentView: View {
    var body: some View {
        VStack(spacing: 16) {
            Text("Hello World")
            Button("Tap") { print("tapped") }
        }
        .padding()
    }
}

@main
struct WebMain {
    static func main() {
        SkipWebWasm.mount { ContentView() }
    }
}
```

For a Wasm target, depend on the `SwiftUI` compatibility product from `skip-ui`, `SkipWebWasm`,
and JavaScriptKit's `PackageToJS` command plugin. Set `SKIP_WEB=1` so the web view-builder and
modifier implementations are enabled, then build with the matching Swift Wasm SDK using
`swift package js`; run `skip web` to generate the adaptive `index.html` shell. The package's
standard `SkipUI` product remains the Android implementation and is not replaced by the web
backend.

## WebView: Customizable Embedded Web Browser

SkipWeb provides an embedded WebView for [Skip Lite](https://skip.dev) transpiled Swift.
On iOS it uses a [WKWebView](https://developer.apple.com/documentation/webkit/wkwebview)
and on Android it uses an [android.webkit.WebView](https://developer.android.com/develop/ui/views/layout/webapps/webview).

A simple example of using an embedded WebView with a static URL can be seen:

```swift
import Foundation
import SwiftUI
import SkipWeb

struct EmbeddedWebView : View {
    let url: URL

    var body: some View {
        WebView(url: url)
    }
}
```


### Customization

The [`WebView`](https://github.com/skiptools/skip-web/blob/main/Sources/SkipWeb/WebView.swift) is backed by a
[`WebEngine`](https://github.com/skiptools/skip-web/blob/main/Sources/SkipWeb/WebEngine.swift).
It can be configured with a [`WebEngineConfiguration`](https://github.com/skiptools/skip-web/blob/main/Sources/SkipWeb/WebEngine.swift) instance. For example:

```swift
import Foundation
import SwiftUI
import SkipWeb

struct ConfigurableWebView : View {
    @State private var configuration = WebEngineConfiguration()
    @State private var navigator = WebViewNavigator(initialURL: URL(string: "https://skip.dev")!)
    @State private var state = WebViewState()

    var body: some View {
        WebView(configuration: configuration, navigator: navigator, state: $state)
    }
}

```

The main configuration knobs are:

```swift
let config = WebEngineConfiguration(
    javaScriptEnabled: true,
    javaScriptCanOpenWindowsAutomatically: false,
    allowsBackForwardNavigationGestures: true,
    allowsPullToRefresh: true,
    allowsInlineMediaPlayback: true,
    dataDetectorsEnabled: true,
    isScrollEnabled: true,
    pageZoom: 1.0,
    isOpaque: true,
    customUserAgent: nil,
    profile: .default,
    userScripts: [],
    scriptMessageHandlerNames: [],
    scriptMessageDelegate: nil,
    schemeHandlers: [:],
    uiDelegate: nil,
    navigationDelegate: nil,
    contentBlockers: nil,
    capturesConsoleOutput: true,
    contentBlockerRuntime: nil
)
```

`messageHandlers` is still accepted for source compatibility, but it is deprecated. Prefer `scriptMessageHandlerNames` plus `scriptMessageDelegate` for new code.

For Android renderer-exit diagnostics, set an observer on the configuration:

```swift
config.androidRendererExitObserver = { didCrash, priorityAtExit in
    // Record diagnostics while the app process is still alive.
}
```

The observer runs on the UI thread before the existing Android recovery delegates.
`didCrash` distinguishes a renderer crash from a system kill; priority is Android's
raw value: 0 (waived), 1 (bound), or 2 (important). Popup configurations inherit the
observer. It does not handle the exit or change the native callback's return value.
The affected WebView remains unusable, and unhandled exits can still terminate the
app. Apple platforms do not invoke this Android-only observation.

`WebViewState.url` is the preferred typed URL state. `pageURL` is still present for source compatibility, but is deprecated:

```swift
if let currentURL = state.url {
    print(currentURL.absoluteString)
}
```

Profile selection is configured on `WebEngineConfiguration`:

```swift
let config = WebEngineConfiguration(
    profile: .named("account-a")
)
```

Use `.ephemeral` when the web view should avoid the normal persistent website data store:

```swift
let config = WebEngineConfiguration(
    profile: .ephemeral
)
```

On iOS this uses `WKWebsiteDataStore.nonPersistent()`. On Android this requires AndroidX WebKit
`WebViewFeature.MULTI_PROFILE`; SkipWeb creates a generated named profile for the engine so
cookies and storage do not share the default WebView store.

On Android, `.named(...)` identifiers beginning with `skipweb-internal-` are reserved for
SkipWeb-owned profiles and fail with `WebProfileError.invalidProfileName`.

Use `.ephemeralSession(id)` when multiple web views should share one explicitly owned,
nonpersistent login or browsing session:

```swift
let sessionID = UUID().uuidString
let config = WebEngineConfiguration(
    profile: .ephemeralSession(sessionID)
)
```

Engines with the same session ID share cookies and website data. Release all engines using the
session, then clear its platform storage when the session ends. The ID must not be empty.

```swift
_ = try await WebEngine.clearEphemeralSessionProfile(identifier: sessionID)
```

On iOS, clearing releases SkipWeb's reference to the shared nonpersistent data store; any engine
that is still alive continues using its old store. On Android, clearing deletes browsing data in
the isolated profile. Android requires `WebViewFeature.MULTI_PROFILE`.

`WebViewNavigator` can keep a warm `WebEngine` and reuse it across view recreation.
When the same navigator is rebound to an engine that already has content/history, `initialURL`/`initialHTML` are not reloaded.
This lets apps preserve page state when navigating away and back with the same navigator instance.

### Managing multiple live tabs

If you are building a tabbed browser, `persistentWebViewID` is the mechanism you need to manage multiple live tabs.

Think of it as a stable parking spot for one browser engine. Each tab gets its own ID, and `SkipWeb`
reuses the same cached `WebEngine` whenever a `WebView` is mounted again with that ID.

```swift
WebView(
    configuration: configuration,
    navigator: navigator,
    url: tab.url,
    state: $state,
    persistentWebViewID: tab.id.uuidString
)
```

Use a stable per-tab identifier when engine identity should be tied to a tab ID instead of only
to a `WebViewNavigator` instance. A stable navigator can still preserve one warm engine across
view recreation; `persistentWebViewID` is for managing multiple live engines by explicit tab ID.
IDs share one process-wide namespace, so make them unique per logical tab. Reusing an ID returns
the first cached engine with its original configuration until that ID is removed.

**Important:** passing a non-`nil` `persistentWebViewID` opts into explicit lifetime management.
SkipWeb stores the engine in a process-wide cache that holds a strong reference. Removing the
`WebView` from the UI does not release that engine. SkipWeb does not automatically limit the cache,
evict old entries, or purge entries during memory pressure. Every distinct retained ID can keep a
native web view, page state, history, and related browser resources in memory.

The host browser must decide how many tab engines stay warm, when engines are created lazily, and
when to purge them. Call removal after the corresponding view has been unmounted; on Android,
removal destroys the cached native web view.

When a tab closes or a background tab should no longer keep its engine alive, remove it explicitly:

```swift
WebView.removePersistentWebView(id: tab.id.uuidString)
```

For bulk purges, such as memory pressure or session changes, use:

```swift
WebView.removePersistentWebViews(ids: tabIDs.map(\.uuidString))
```

Removal drops SkipWeb's cache reference and ensures the next mount for that ID creates a new
engine. It cannot force immediate deallocation if a `WebViewNavigator`, mounted view, or other
application object still holds the engine. Release those references as part of eviction; on
Android, they must not be used after removal because the cached native web view is destroyed.

Content blockers are also configured on `WebEngineConfiguration`:

```swift
let config = WebEngineConfiguration(
    contentBlockers: WebContentBlockerConfiguration(
        iOSRuleListPaths: [
            Bundle.main.path(forResource: "content-blockers", ofType: "json")!
        ],
        whitelistedDomains: [
            "example.com",
            "*.example.org"
        ],
        popupWhitelistedSourceDomains: [
            "example.com"
        ],
        androidMode: .custom(MyAndroidContentBlockingProvider())
    )
)

_ = await config.iOSPrepareContentBlockers()
```

For multiple independently created web views, create one `WebContentBlockerRuntime` and pass it to
each configuration. The runtime prepares one rule snapshot, is inherited by popup children, and
keeps only weak references to attached engines:

```swift
let runtime = WebContentBlockerRuntime(
    configuration: WebContentBlockerConfiguration(
        iOSRuleListPaths: ruleListPaths,
        androidMode: .custom(MyAndroidContentBlockingProvider())
    )
)

_ = await runtime.prepare()

let config = WebEngineConfiguration(
    contentBlockerRuntime: runtime
)
```

When the rules change, replace the complete runtime configuration once. Every live engine using
that runtime is updated; pass `reloadLiveWebViews: true` when current pages must reload:

```swift
let errors = await runtime.reapply(
    configuration: updatedBlockers,
    reloadLiveWebViews: true
)
```

The older `contentBlockers` property remains the simpler single-configuration API. After changing
it on an existing engine—including setting it to `nil`—call `engine.reapplyContentBlockers()`.

Android cosmetic domain guards accept `*example.com` for the root domain and its
subdomains, `*.example.com` for subdomains only, and `example.com` for an exact host.
Suffix matching respects domain-label boundaries, so `*example.com` excludes `badexample.com`.
`urlFilterIsCaseSensitive` defaults to `true` for existing custom providers. Providers
of WebKit-format lists should pass the source flag explicitly (WebKit defaults to `false`).

On Android, `AndroidCosmeticRule` can now carry current-frame guards directly:

```swift
AndroidCosmeticRule(
    hiddenSelectors: ["#subframe-ad"],
    urlFilterPattern: ".*\\/subframe\\.html",
    ifDomainList: ["127.0.0.1"],
    frameScope: .allFrames,
    preferredTiming: .documentStart
)
```

Think of it as "return selectors, render CSS once at the edge". On supported Android runtimes,
SkipWeb installs one fixed document-start hook, checks each frame's URL and host in the shared
runtime, and returns only matching `display: none !important` CSS. Older runtimes use lifecycle
injection as a fallback.

For Android navigation callbacks, prefer `WebEngineConfiguration.navigationDelegate`.
`WebEngine.engineDelegate` remains available as a deprecated compatibility escape hatch, but SkipWeb now keeps blocker enforcement on an internal engine-owned `WebViewClient`.

`SkipWebNavigationDelegate` runs on the main actor. Its
`webEngineDidStartProvisionalNavigation(_:)` callback exposes the first concrete URL of a
main-frame navigation. On Apple platforms, the configuration delegate is active while an engine
is detached, which lets it classify a popup engine that has been created but not mounted yet.
After an Apple engine is mounted in `WebView`, use the view's state and initializer callbacks.

On iOS, allowed navigations use WebKit's public `.allow` policy, including mounted
views and detached popup engines. WebKit may open universal links in their associated
apps. Hosts can handle navigation explicitly through their navigation callbacks.

For example, you can use `shouldOverrideURLLoading` to hand `mailto:` links or app deep links to native code before the `WebView` navigates:

```swift
final class AppNavigationDelegate: SkipWebNavigationDelegate {
    func webEngine(_ engine: WebEngine, shouldOverrideURLLoading url: URL) -> Bool {
        if url.scheme == "mailto" {
            openSystemMailComposer(url)
            return true
        }
        if url.scheme == "myapp" {
            routeIntoNativeScreen(url)
            return true
        }
        return false
    }
}

let config = WebEngineConfiguration()
config.navigationDelegate = AppNavigationDelegate()
```

For view-local interception, the `WebView` initializer closure now also reports whether the
request targets the main frame:

```swift
WebView(
    shouldOverrideUrlLoading: { url, isMainFrame in
        guard isMainFrame, url.scheme == "myapp" else { return false }
        routeIntoNativeScreen(url)
        return true
    }
)
```

On Android, content-blocking providers also receive HTTP(S) main-frame navigation requests. If a
provider blocks one, `WebView.onContentRuleBlockedNavigation` reports the rejected destination so
the host can explain why the visible page did not change. See
[SkipWebContentBlockers.md](SkipWebContentBlockers.md#request-blocking) for the request fields and an
integration example.

Navigation APIs:

- `load(url:)` is fire-and-forget and logs load failures.
- `loadOrThrow(url:)` is async/throwing and should be used when callers need explicit error handling (including `WebProfileError` preflight failures).
- Use `navigator.loadUserSelectedURL(bookmarkURL)` when the user picks a bookmark or submits an address in your UI. It schedules a load and marks that exact destination as a host command. For automatic loads, use `load(url:)`.

### Main-frame navigation policy

Set `WebEngineConfiguration.navigationDelegate` to decide which HTTP or HTTPS documents may open in the current tab. SkipWeb calls the delegate synchronously on the main actor. Each decision describes the destination and its origin. Read `engine.committedNavigationURL` for the last observed main-document commit, or `nil` before the first commit. Use `engine.engineIdentity` to identify the tab across native bridge projections.

For example, a reader can grant a document-blocking exception to a user who opens a documentation link. The reader checks the destination again on each reported redirect.

```swift
@MainActor
final class ReaderNavigationDelegate: SkipWebNavigationDelegate {
    func webEngine(_ engine: WebEngine, decidePolicyFor action: SkipWebNavigationAction) -> SkipWebNavigationActionPolicy {
        decision(for: action.url, origin: action.origin)
    }

    func webEngine(_ engine: WebEngine, decidePolicyFor response: SkipWebNavigationResponse) -> SkipWebNavigationActionPolicy {
        decision(for: response.url, origin: response.origin)
    }

    private func decision(for url: URL, origin: WebMainFrameNavigationOrigin) -> SkipWebNavigationActionPolicy {
        if url.host == "docs.example.org", origin != .page {
            return .allowWithContentBlockingException
        }
        return .allow
    }
}

let config = WebEngineConfiguration(navigationDelegate: ReaderNavigationDelegate())
```

| Which navigations reach the delegate? | Apple WebKit | Android WebView |
| --- | --- | --- |
| Same-tab HTTP(S) main-frame action | Loads, links, page navigations, history, reloads and form submissions that WebKit presents for a decision. The **target** determines whether a link in a child frame qualifies. | SkipWeb checks host loads, reloads and history commands. It checks links, page navigations and redirects that WebView reports to `shouldOverrideUrlLoading`. Android omits page-initiated POSTs. |
| Destination first identified at response time | The response overload decides a destination that WebKit could not identify at action time, including a final redirect. The server may already have received the request. A cancellation prevents commit. On iOS 27+ the action can carry the navigation identity. | Android supplies action decisions only. |
| Subframe targets, subresources and non-HTTP(S) URLs | Outside both overloads. | Outside both overloads. |

New windows use the [window delegate](SkipWebUIDelegate.md). A detached popup can have its own navigation delegate. A mirrored child uses legacy forwarding until assigned a delegate for its own decisions. Mounting the view binds decisions to its current owner. [WebKit navigation identity](https://developer.apple.com/documentation/webkit/wknavigationaction/mainframenavigation) · [Android navigation callback](https://developer.android.com/reference/android/webkit/WebViewClient#shouldOverrideUrlLoading(android.webkit.WebView,%20android.webkit.WebResourceRequest))

| `WebMainFrameNavigationOrigin` | What the engine observed |
| --- | --- |
| `.page` | No verified user action for this destination. Includes an automatic `load(url:)`, a script, and a click the engine could not verify. |
| `.hostCommand` | The destination matches `loadUserSelectedURL(_:)` or a host-issued reload or history command. |
| `.confirmedLink` | A trusted, unmodified primary click followed an anchor to this exact address in the main frame. Android reports `.page` when the provider lacks isolated-world verification. |
| `.redirectOfUserNavigation` | A recognized server redirect in a verified user navigation the delegate allowed. Each reported destination gets its own decision. Tracking ends on commit, failure, cancellation or stop. |

For example, WebKit reports a user-selected `HTTPS://Example.org:443` as `https://example.org/`. SkipWeb still reports `.hostCommand` for that request. Paths retain their case, so a command for `/Watch` grants no permission to open `/watch`.

On Android, SkipWeb uses Chromium’s spelling of the selected URL for the document-blocking exception when a live main frame supports isolated JavaScript. Before that frame is available, it uses the URL supplied by the host.

| `SkipWebNavigationActionPolicy` | Effect |
| --- | --- |
| `.allow` | Continue with ordinary content rules. The delegate has answered, so SkipWeb skips the older URL override callbacks. |
| `.cancel` | Cancel the proposed action or prevent the response from committing. |
| `.allowWithContentBlockingException` | Request a document-blocking exception for this destination. Child frames, subresources and cosmetic rules keep their usual filtering. A scripted navigation retains its `.page` origin. |
| `.performDefaultHandling` | Use the existing URL overrides and ordinary content rules. Both delegate methods default to this for existing conformers. |

#### Implementation tradeoffs

WebKit cannot reapply a document rule after the request has been sent. If SkipWeb relaxed document rules for the request and the response delegate returns `.allow`, SkipWeb cancels the commit. Returning `.allowWithContentBlockingException` accepts that response. With `.performDefaultHandling`, SkipWeb consults the existing URL override and applies the same rule. Rule lists containing only cosmetic or subresource rules do not trigger this cancellation. [Document exceptions and shared controllers](SkipWebContentBlockers.md#main-document-exceptions)

### Download detection

`WebView` can detect navigations that the platform runtime wants to treat as downloads.
This is a detect-only API: SkipWeb does not save files, show a destination picker, hand off
to the system browser, or provide download progress UI.

Attach `onDownloadRequested` when creating the `WebView`:

```swift
import Foundation
import SwiftUI
import SkipWeb

struct DownloadAwareWebView: View {
    @State private var navigator = WebViewNavigator(initialURL: URL(string: "https://example.com")!)
    @State private var state = WebViewState()
    @State private var downloadMessage: String?

    var body: some View {
        ZStack(alignment: .top) {
            WebView(
                navigator: navigator,
                state: $state,
                onDownloadRequested: { request in
                    let name = request.suggestedFilename ?? request.url?.lastPathComponent ?? "file"
                    downloadMessage = "Downloads are not supported yet: \(name)"
                }
            )

            if let downloadMessage {
                Text(downloadMessage)
                    .padding(12)
                    .background(Color.black.opacity(0.85))
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .padding(.top, 24)
            }
        }
    }
}
```

The callback receives a `WebDownloadRequest`:

```swift
public struct WebDownloadRequest {
    public let url: URL?
    public let suggestedFilename: String?
    public let mimeType: String?
    public let contentDisposition: String?
    public let contentLength: Int64? // nil means unknown
}
```

On iOS, SkipWeb detects downloads from `WKNavigationAction.shouldPerformDownload`,
`Content-Disposition: attachment`, MIME types WebKit cannot display, and
`application/octet-stream` responses that do not look like playable media.

On Android, SkipWeb emits the callback from `android.webkit.DownloadListener`.

When a download is detected, SkipWeb cancels the page navigation and clears the loading/provisional
state. The host app should decide what to show to the user and whether to restore any address-bar
text or other browser chrome state.

### JavaScript

JavaScript can be executed against the browser with:

```swift
let json: String? = try await navigator.evaluateJavaScript(javaScriptInput)
```

The JSON string that is returned may be an object, or may be 
fragmentary (that is, a top-level string or number, null, or array), so care
should be taken when attempting to deserialize it.

**Note**: since the browser's JavaScript engines are quite different
(V8 and Blink on Android versus JavaScriptCore and WebKit on iOS), results
from script execution are expected to vary somewhat depending on the different
quirks of the implementations.

### User Scripts and Script Messages

Use `WebViewUserScript` for scripts that should run as pages load:

```swift
let config = WebEngineConfiguration(
    userScripts: [
        WebViewUserScript(
            source: "window.appReady = true",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
    ]
)
```

On iOS this maps to `WKUserScript`. On Android, SkipWeb uses AndroidX document-start scripts when `WebViewFeature.DOCUMENT_START_SCRIPT` is available. If that feature is unavailable, document-start scripts are injected from `onPageStarted` and document-end scripts are injected from `onPageFinished`, so timing is best-effort.

For JavaScript-to-native messages, register handler names and provide a `WebViewScriptMessageDelegate`:

```swift
@MainActor
final class ScriptSink: WebViewScriptMessageDelegate {
    func webEngine(_ webEngine: WebEngine, didReceiveScriptMessage message: WebViewScriptMessage) {
        print("handler=\(message.name), body=\(message.bodyJSON)")
    }
}

let scriptSink = ScriptSink()
let config = WebEngineConfiguration(
    scriptMessageHandlerNames: ["native"],
    scriptMessageDelegate: scriptSink
)
```

JavaScript can then post through the familiar WebKit shape on both platforms:

```javascript
window.webkit.messageHandlers.native.postMessage({
  kind: "ready",
  href: window.location.href
})
```

Think of `WebViewScriptMessage` as the portable envelope around the message:

- `name` is the registered handler name.
- `bodyJSON` is the canonical payload. SkipWeb JSON-encodes posted values before crossing the Swift/Kotlin bridge.
- `sourceURL` is the sending frame URL when available.
- `isMainFrame` tells you whether the message came from the top frame when available.

A full example of a browser that can evaluate JavaScript and display
the results in a sheet can be implemented with the following View:

```swift
import SwiftUI
import SkipWeb

/// This component uses the `SkipWeb` module from https://source.skip.dev/skip-web
struct WebViewPlayground: View {
    @State var config = WebEngineConfiguration()
    @State var navigator = WebViewNavigator()
    @State var state = WebViewState()
    @State var showScriptSheet = false
    @State var javaScriptInput = "document.body.innerText"
    @State var javaScriptOutput = ""

    var body: some View {
        VStack {
            WebView(configuration: config, navigator: navigator, url: URL(string: "https://skip.dev")!, state: $state)
        }
        .toolbar {
            Button {
                navigator.goBack()
            } label: {
                Image(systemName: "arrow.left")
            }
            .disabled(!state.canGoBack)
            .accessibilityLabel(Text("Back"))

            Button {
                navigator.reload()
            } label: {
                Image(systemName: "arrow.clockwise.circle")
            }
            .accessibilityLabel(Text("Reload"))

            Button {
                navigator.goForward()
            } label: {
                Image(systemName: "arrow.forward")
            }
            .disabled(!state.canGoForward)
            .accessibilityLabel(Text("Forward"))

            Button {
                self.showScriptSheet = true
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel(Text("Evaluate JavaScript"))
        }
        .navigationTitle(state.pageTitle ?? "WebView")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showScriptSheet) {
            NavigationStack {
                VStack {
                    TextField("JavaScript", text: $javaScriptInput)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable) // also disables smart quotes
                        .textInputAutocapitalization(.never)
                        .onSubmit(of: .text) { evaluateJavaScript() }
                        .padding()
                    Text("Output")
                        .font(.headline)
                    TextEditor(text: $javaScriptOutput)
                        .font(Font.body.monospaced())
                        .border(Color.secondary)
                        .padding()
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Evaluate Script") {
                            evaluateJavaScript()
                        }
                        .disabled(javaScriptInput.isEmpty)
                    }

                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", role: .cancel) {
                            showScriptSheet = false
                        }
                    }
                }
            }
        }
    }

    /// Evaluate the script specified in the sheet
    func evaluateJavaScript() {
        let navigator = self.navigator
        Task {
            var scriptResult: String = ""
            do {
                if let resultJSON = try await navigator.evaluateJavaScript(javaScriptInput) {
                    // top-level fragments are nicer to display as strings, so we try to deserialize them
                    if let topLevelString = try? JSONSerialization.jsonObject(with: resultJSON.data(using: .utf8)!, options: .fragmentsAllowed) as? String {
                        scriptResult = topLevelString
                    } else {
                        scriptResult = resultJSON
                    }
                }
            } catch {
                scriptResult = error.localizedDescription
            }
            Task { @MainActor in
                self.javaScriptOutput = scriptResult
            }
        }
    }
}
```

### Window Creation & Popups

`SkipWeb` exposes popup/window creation through `SkipWebUIDelegate` on `WebEngineConfiguration`.
This delegate API lets host apps decide whether a popup should open and which child `WebEngine` should back it.

For full API details and usage examples, see [`SkipWebUIDelegate.md`](./SkipWebUIDelegate.md).

The `createWebViewWith` callback returns a `WebEngine?`:

- Return `nil` to deny child-window creation.
- Return a child `WebEngine` to allow child-window creation.
- Without `WebEngineConfiguration.uiDelegate`, `_blank` / `window.open(...)` falls back to platform defaults:
  on iOS the popup request is denied, while on Android the current `WebView` may navigate instead of opening a child window.

JavaScript popup behavior can be configured with:

- `WebEngineConfiguration.javaScriptCanOpenWindowsAutomatically` (maps to both iOS and Android platform settings).

#### Platform callback semantics

Callbacks are platform-agnostic, but invocation source differs:

| Callback | iOS (WebKit) | Android |
| --- | --- | --- |
| `webView(_:createWebViewWith:platformContext:)` | Called from `WKUIDelegate.createWebViewWith` | Called from `WebChromeClient.onCreateWindow` |
| `webViewDidClose(_:child:)` | Called from `WKUIDelegate.webViewDidClose` | Called from `WebChromeClient.onCloseWindow` |

On Android, call `child.closeAndroidPopup()` when you permanently discard a popup.
If it is displayed, remove it from the UI so SkipWeb can destroy the native view after it
detaches. See [closing an Android popup](SkipWebUIDelegate.md#closing-an-android-popup).

`WebWindowRequest.targetURL` may be `nil` on Android during `onCreateWindow`.
`PlatformCreateWindowContext` aliases `WebKitCreateWindowParams` on iOS and `AndroidCreateWindowParams` on Android.

#### iOS WebKit popup contract

When handling iOS popups through `WKUIDelegate.createWebViewWith`, WebKit requires that the returned child `WKWebView` be initialized with the exact `WKWebViewConfiguration` provided by WebKit for that callback.

If this contract is violated, WebKit can raise `NSInternalInconsistencyException` with:
`Returned WKWebView was not created with the given configuration.`

SkipWeb validates this contract at popup creation time:
- A warning is logged when verification cannot be performed.
- An error is logged when a contract violation is detected.

On both platforms, prefer returning a child created with `platformContext.makeChildWebEngine(...)`.
By default this mirrors the parent `WebEngineConfiguration`, including its profile and resolved
content-blocker runtime. On iOS it also preserves WebKit's required configuration identity and
mirrors inspectability. Pass an explicit configuration only when you intentionally want the child to diverge.
This default mirroring is configuration-level. Platform delegate assignments on the returned child (`WKUIDelegate`, `WKNavigationDelegate`) are not automatically copied from the parent, so assign them explicitly if your app depends on that behavior.
Popup children sharing the parent's runtime reuse prepared rules and receive later runtime reapplications.
On Android, once a child is returned from the delegate, SkipWeb also mirrors key parent web settings and verifies parent `WebProfile` inheritance; if profile inheritance fails, popup creation is denied.

Until mounted, an Android popup keeps its page and loading state separate from its opener
and does not call the opener's navigation committed, finished, or failed callbacks.
Navigation policy checks and download requests still forward to the opener. To handle a
content-rule block for a specific child before it mounts, implement
`webEngineDidBlockContentRuleNavigation(_:to:)` on its navigation delegate. Only Android
calls this method. Return `true` to consume the notification. By default,
the opener receives the block. Mounting the child in a `WebView` binds its state and
callbacks to that view’s owner. See [Handling a blocked Android popup](SkipWebUIDelegate.md#handling-a-blocked-android-popup).

### Scroll Delegate

`SkipWeb` exposes a `WebView`-attached scroll delegate API that follows `UIScrollViewDelegate` naming where practical while remaining portable across iOS and Android.

Attach a delegate through `WebView(scrollDelegate:)`:

```swift
import SwiftUI
import SkipWeb

final class ScrollProbe: SkipWebScrollDelegate {
    func scrollViewDidEndDragging(_ scrollView: WebScrollViewProxy, willDecelerate decelerate: Bool) {
        print("ended drag at y=\(scrollView.contentOffset.y), decelerate=\(decelerate)")
    }

    func scrollViewDidEndDecelerating(_ scrollView: WebScrollViewProxy) {
        print("scroll settled at y=\(scrollView.contentOffset.y)")
    }
}

struct ScrollHostView: View {
    private let scrollDelegate = ScrollProbe()
    @State private var navigator = WebViewNavigator()

    var body: some View {
        WebView(
            navigator: navigator,
            url: URL(string: "https://example.com")!,
            scrollDelegate: scrollDelegate
        )
    }
}
```

Supported callbacks:

- `scrollViewDidScroll(_:)`
- `scrollViewWillBeginDragging(_:)`
- `scrollViewDidEndDragging(_:willDecelerate:)`
- `scrollViewWillBeginDecelerating(_:)`
- `scrollViewDidEndDecelerating(_:)`

`WebScrollViewProxy` exposes portable geometry through `WebScrollPoint` and `WebScrollSize`:

- `contentOffset`
- `contentSize`
- `visibleSize`
- `dragEndContentVelocity` (content-offset units per second, with positive values toward increasing offsets)
- `isTracking`
- `isDragging`
- `isDecelerating`
- `isScrollEnabled`

#### Platform callback semantics

| Callback | iOS | Android |
| --- | --- | --- |
| `scrollViewDidScroll(_:)` | Native `UIScrollViewDelegate.scrollViewDidScroll` | `WebView.setOnScrollChangeListener` |
| `scrollViewWillBeginDragging(_:)` | Native `UIScrollViewDelegate.scrollViewWillBeginDragging` | Inferred from touch-slop crossing, or synthesized from first scroll delta while touch is active if `ACTION_MOVE` is missed |
| `scrollViewDidEndDragging(_:willDecelerate:)` | Native `UIScrollViewDelegate.scrollViewDidEndDragging` | Inferred from touch end; `willDecelerate` is computed from fling velocity vs Android minimum fling velocity |
| `scrollViewWillBeginDecelerating(_:)` | Native `UIScrollViewDelegate.scrollViewWillBeginDecelerating` | Emitted when fling velocity crosses the deceleration threshold |
| `scrollViewDidEndDecelerating(_:)` | Native `UIScrollViewDelegate.scrollViewDidEndDecelerating` | Emitted after a short idle period (~120 ms) with no new scroll deltas during momentum |

Android deceleration is heuristic-based because `android.webkit.WebView` does not expose a direct `didEndDecelerating` callback.

#### Important differences from `UIScrollViewDelegate`

- `SkipWebScrollDelegate` intentionally exposes a focused subset: no `scrollViewDidScrollToTop(_:)`, zoom callbacks, or scrolling-animation callbacks in the public API.
- On iOS, callback timing comes directly from `UIScrollViewDelegate`; on Android, drag/deceleration lifecycle callbacks are synthesized from touch and scroll signals.
- On Android, `ACTION_CANCEL` is finalized with a short grace period so nested gesture interception does not prematurely end a drag.
- On Android, a new touch during momentum immediately ends the synthetic deceleration phase before starting a new drag sequence.
- `scrollViewDidScroll(_:)` is offset-change-driven (including programmatic scroll changes), while drag/deceleration lifecycle callbacks are user-gesture-driven.

### Snapshots

`SkipWeb` provides `WebEngine.takeSnapshot(configuration:)` and `WebViewNavigator.takeSnapshot(configuration:)`
using `SkipWebSnapshotConfiguration`, which mirrors the core `WKSnapshotConfiguration` fields:

- `rect` (`.null` captures the full visible web view bounds)
- `snapshotWidth` (output width while preserving aspect ratio)
- `afterScreenUpdates`
- `androidCaptureMode` (`.webViewContent` by default, or `.visibleWindowPixels`)
- `imageFormat` (`.jpeg(quality: 0.85)` by default, or `.png`)

```swift
let snapshot = try await navigator.takeSnapshot(
    configuration: SkipWebSnapshotConfiguration(
        rect: .null,
        snapshotWidth: 240,
        afterScreenUpdates: true,
        androidCaptureMode: .webViewContent,
        imageFormat: .jpeg(quality: 0.85)
    )
)

let imageData = snapshot.imageData
let mimeType = snapshot.imageFormat.mimeType
```

On Android, capture timing and capture source are independent:

| Mode | Captures |
| --- | --- |
| `.webViewContent` | The WebView's rendered content, using `WebView.draw(Canvas)`. The capture compensates for the current scroll offset and excludes other window content, including overlays and blur effects. Some video, surface, or other compositor-backed content may not appear. |
| `.visibleWindowPixels` | The final pixels currently composited inside the WebView's window rectangle, using `PixelCopy`. This includes WebView content and anything drawn over it, including overlays and blur effects. |

`afterScreenUpdates` waits for the next UI tick before either capture mode. If the wait cannot be scheduled, `takeSnapshot` throws `WebSnapshotError.afterScreenUpdatesUnavailable`.

SkipWeb does not switch between these modes automatically. `.visibleWindowPixels` requires the WebView to be attached to a valid window. If PixelCopy is unavailable or fails, `takeSnapshot` throws `WebSnapshotError.visibleWindowPixelsCaptureFailed`.

### Website-specific desktop presentation

`WebEngineConfiguration.desktopWebsiteForURL` optionally resolves a main-frame URL to desktop
(`true`) or mobile (`false`) presentation. Supply a closure reading current preferences/access;
leave it nil to preserve existing configuration behavior. `WebEngine.isDesktopWebsite` reports the
effective mode. Explicit loads, reloads, main-frame navigations and mirrored popup configurations
use this policy; iframe navigations do not change the enclosing engine.

Desktop mode uses macOS Safari identity and desktop content mode on iOS. Android derives the
Chromium major from the installed WebView (provider version is the fallback), uses a Linux Chrome
identity, enables wide viewport/overview and configures Linux/non-mobile user-agent metadata when
supported. Mobile mode restores the original viewport and uses the platform's default WebView
user-agent unless `customUserAgent` is supplied. Android also restores its original user-agent
metadata, including after returning from desktop mode; it does not substitute mobile Chrome
branding or version information. Explicit mobile agents retain their original metadata.
No JavaScript navigator replacement is installed.

Android mode-changing GET navigations are cancelled and scheduled after the navigation callback,
preserving additional headers except the user-agent/client-hint headers regenerated by WebView.
POST is not exposed through Android's navigation override callback: it keeps its original body
and engine identity, with policy changes applied at the next safe GET/reload. It is never replayed
as GET. See Android's [navigation callback contract](https://developer.android.com/reference/android/webkit/WebViewClient#shouldOverrideUrlLoading(android.webkit.WebView,%20android.webkit.WebResourceRequest))
and [user-agent metadata API](https://developer.android.com/reference/androidx/webkit/WebSettingsCompat#setUserAgentMetadata(android.webkit.WebSettings,androidx.webkit.UserAgentMetadata)).

### HTTP authentication

`WebEngineConfiguration.httpAuthenticationHandler` receives an engine and a
`WebHTTPAuthenticationChallenge`. Present your UI, then call
`challenge.useCredential(username:password:)` or `challenge.cancel()` on the UI
thread. The challenge exposes `host`, optional `realm`, `isRetry`, and `id`.
`onResolved` lets a presenter dismiss UI when navigation invalidates a request;
`isResolved` and single-use responses make late submissions harmless.

On iOS this handles HTTP Basic challenges through mounted, detached, and async
loading delegates. Other authentication methods use WebKit's default handling.
On Android it uses `onReceivedHttpAuthRequest`; that callback does not expose the
authentication scheme. Missing handlers cancel HTTP authentication requests.
Popup configurations inherit the handler but pass the actual child engine.
`httpAuthenticationIdentity` returns the same value as `engineIdentity`. Use either
identifier to select the correct prompt owner across native bridge projections.

Requests are cancelled when loading stops, replacement navigation starts, or a
persistent engine is removed. User cancellation suppresses the same protection
space until the next navigation. Credentials are supplied to the web engine only:
iOS uses `URLCredential.Persistence.none`, and Android does not write the HTTP
authentication password database. Any in-memory reuse is controlled by the web
engine; this API does not promise cross-tab reuse or persist passwords.

### Prepare a persistent engine without mounting

```swift
// Run on the main actor.
let engine = WebView.preparePersistentEngine(id: tabID, configuration: config)
if !engine.hasRequestedContent {
    let navigator = WebViewNavigator()
    navigator.webEngine = engine
    navigator.load(url: linkURL)
}
// Later, mount WebView(configuration: config, persistentWebViewID: tabID).
```

Preparation configures JavaScript, scripts, message transport and engine services without
attaching the native view or navigating. The persistent cache retains the engine; preparing
an existing ID returns the same engine and original configuration. Mounting that ID adopts
its page, history and any initial navigation still in progress. On mount, the current configuration's
script-message delegate, HTTP authentication handler, and window handlers replace the engine's
previous callback owners, including when the new callback is nil. This also
applies to navigator-owned popup engines, which initially inherit their parent's script delegate.
The original user scripts and registered channel names remain in place; provide the mounted owner's
`scriptMessageDelegate` when adopting an existing engine. `hasRequestedContent` also
covers initial navigation awaiting preflight, when the platform URL can still be absent.
`WebViewNavigator.load(url:)` reserves navigation synchronously before scheduling it, including
across the native Swift/Android bridge. The engine owns the resulting navigation task.
Call `removePersistentWebView(id:)` after unmounting when the owner closes or evicts the tab.
This stops outstanding navigation and releases the cache entry. Cache limits and background
work policy remain the application's responsibility.

`hasRequestedContent` and `hasPendingURLLoad` help coordinate content loading across preparation,
mounting, and remounting. They let callers avoid duplicate initial loads while preserving an
existing request, even before the native view exposes a URL. They do not create a sequential
load queue.

`hasRequestedContent` records whether content has ever been requested; it remains true after
cancellation or failure. Use `hasPendingURLLoad` to check whether an explicit URL load is queued,
preparing content blockers, or awaiting completion. It becomes false after completion, failure,
or cancellation, including iOS content-process termination. An older load cannot clear a newer
load's pending state. This property tracks `WebEngine.load(url:)` and `WebViewNavigator.load(url:)`,
not every navigation initiated by a page, and is not a general page-loading indicator.

### Link Context Menu (long-press)

When the user long-presses a link or image-link in a `WebView`, SkipWeb can show a fully customizable native menu populated from an array of `WebContextMenuAction` items. The same closure drives both platforms — on iOS the items become `UIAction`s inside WKWebView's native preview menu, and on Android they become a centered Android `AlertDialog` with the link URL as its title.

Configure the menu by setting `WebEngineConfiguration.linkContextMenuActions` to a closure that receives the long-pressed `URL` and returns the actions to display:

```swift
let config = WebEngineConfiguration()
config.linkContextMenuActions = { url in
    return [
        WebContextMenuAction(title: NSLocalizedString("Open", comment: "")) { url in
            navigator.load(url: url)
        },
        WebContextMenuAction(title: NSLocalizedString("Open in New Tab", comment: "")) { url in
            openInNewTab(url)
        },
        WebContextMenuAction(title: NSLocalizedString("Copy Link", comment: "")) { url in
            UIPasteboard.general.url = url
        },
        WebContextMenuAction(title: NSLocalizedString("Share…", comment: "")) { url in
            // Present a UIActivityViewController on iOS / send an ACTION_SEND intent on Android
        },
    ]
}
```

`WebContextMenuAction` carries only a `title` (`String`) and a `handler` (`(URL) -> Void`). Items are title-only on both platforms.

On iOS, an empty array or nil provider suppresses the custom context menu. On Android, a nil provider leaves long presses to the platform; a configured provider returning no actions displays no custom dialog.

The closure is called every time the user long-presses, so dynamic actions (e.g. "Add Bookmark" / "Remove Bookmark" depending on store state) are straightforward — just branch on the URL when assembling the array.

On Android, an image-link resolves to its anchor URL rather than the image source.
Delayed menu results and selected actions are ignored if the engine navigates,
remounts, or its native view detaches before they are handled.

## WebBrowser: Lightweight In-App Browser

For cases where you want to display a web page without the full power and complexity of an embedded `WebView`, SkipWeb provides the `View.openWebBrowser()` modifier. This opens a URL in the platform's native in-app browser:

- **iOS**: [SFSafariViewController](https://developer.apple.com/documentation/safariservices/sfsafariviewcontroller) — a full-featured Safari experience presented within your app, complete with the address bar, share sheet, and reader mode.
- **Android**: [Chrome Custom Tabs](https://developer.android.com/develop/ui/views/layout/webapps/in-app-browsing-embedded-web) — a Chrome-powered browsing experience that shares cookies, autofill, and saved passwords with the user's browser.

### Basic Usage

Open a URL in the platform's native in-app browser:

```swift
import SwiftUI
import SkipWeb

struct MyView: View {
    @State var showPage = false

    var body: some View {
        Button("Open Documentation") {
            showPage = true
        }
        .openWebBrowser(
            isPresented: $showPage,
            url: "https://skip.dev/docs",
            mode: .embeddedBrowser(params: nil)
        )
    }
}
```

### Launch in System Browser

To open the URL in the user's default browser app instead of an in-app browser:

```swift
Button("Open in Safari / Chrome") {
    showPage = true
}
.openWebBrowser(
    isPresented: $showPage,
    url: "https://skip.dev",
    mode: .launchBrowser
)
```

### Presentation Mode

By default the embedded browser slides up vertically as a modal sheet. Set `presentationMode` to `.navigation` for a horizontal slide transition that feels like a navigation push:

```swift
Button("Open with Navigation Style") {
    showPage = true
}
.openWebBrowser(
    isPresented: $showPage,
    url: "https://skip.dev",
    mode: .embeddedBrowser(params: EmbeddedParams(
        presentationMode: .navigation
    ))
)
```

| Mode | iOS | Android |
| --- | --- | --- |
| `.sheet` (default) | Full-screen cover (slides up vertically) | [Partial Custom Tabs](https://developer.chrome.com/docs/android/custom-tabs/guide-partial-custom-tabs/) bottom sheet (resizable, initially half-screen height). Falls back to full-screen if the browser does not support partial tabs. |
| `.navigation` | Navigation push (slides in horizontally) | Standard full-screen Chrome Custom Tabs launch |

**Limitations:**
- **iOS:** The `.navigation` presentation mode requires the calling view to be inside a `NavigationStack` (or `NavigationView`). If the view is not hosted in a navigation container, the modifier will have no effect.
- **Android:** In `.sheet` mode, if the user's browser does not support the Partial Custom Tabs API, the tab launches full-screen as a fallback.

### Custom Actions

Add custom actions that appear in the share sheet (iOS) or as menu items (Android):

```swift
Button("Open with Actions") {
    showPage = true
}
.openWebBrowser(
    isPresented: $showPage,
    url: "https://skip.dev",
    mode: .embeddedBrowser(params: EmbeddedParams(
        customActions: [
            WebBrowserAction(label: "Copy Link") { url in
                // handle the action with the current page URL
            },
            WebBrowserAction(label: "Bookmark") { url in
                // save the URL
            }
        ]
    ))
)
```

On iOS, custom actions appear as `UIActivity` items in the Safari share sheet. On Android, they appear as menu items in Chrome Custom Tabs (maximum 5 items).

### API Reference

```swift
/// Controls how the embedded browser is presented.
public enum WebBrowserPresentationMode {
    /// Present as a vertically-sliding modal sheet (default).
    case sheet
    /// Present as a horizontally-sliding navigation push.
    case navigation
}

/// The mode for opening a web page.
public enum WebBrowserMode {
    /// Open the URL in the system's default browser application.
    case launchBrowser
    /// Open the URL in an embedded browser within the app.
    case embeddedBrowser(params: EmbeddedParams?)
}

/// Configuration for the embedded browser.
public struct EmbeddedParams {
    public var presentationMode: WebBrowserPresentationMode
    public var customActions: [WebBrowserAction]
}

/// A custom action available on a web page.
public struct WebBrowserAction {
    public let label: String
    public let handler: (URL) -> Void
}

/// View modifier to open a web page.
extension View {
    public func openWebBrowser(
        isPresented: Binding<Bool>,
        url: String,
        mode: WebBrowserMode
    ) -> some View
}
```

## Cookies, Storage, and Cache

`SkipWeb` exposes portable browser-data APIs through `WebEngine` and `WebViewNavigator`:

- `cookies(for:)`
- `cookieHeader(for:)`
- `setCookie(_:requestURL:)`
- `applySetCookieHeaders(_:for:)`
- `clearCookies()`
- `removeData(ofTypes:modifiedSince:)`

Supporting types:

- `WebCookie` (`name`, `value`, optional `domain`/`path`/`expires`, plus `isSecure`/`isHTTPOnly`)
- `WebProfile` (`.default`, `.named(String)`, `.ephemeral`)
- `WebSiteDataType` (`cookies`, `diskCache`, `memoryCache`, `offlineWebApplicationCache`, `localStorage`, `sessionStorage`, `webSQLDatabases`, `indexedDBDatabases`)

Example:

```swift
let url = URL(string: "https://example.com/path")!

try await navigator.setCookie(
    WebCookie(name: "session", value: "abc123"),
    requestURL: url
)

let header = await navigator.cookieHeader(for: url)
try await navigator.applySetCookieHeaders(
    ["pref=1; Path=/; HttpOnly"],
    for: url
)
await navigator.clearCookies()
try await navigator.removeData(
    ofTypes: Set([.diskCache, .memoryCache, .localStorage]),
    modifiedSince: .distantPast
)
```

Platform behavior:

- Profile mapping:

| `WebProfile` | iOS data store | Android data store |
| --- | --- | --- |
| `.default` | `WKWebsiteDataStore.default()` | Default process-wide store |
| `.named("id")` | `WKWebsiteDataStore(forIdentifier: "id")` | AndroidX WebKit named profile (requires `WebViewFeature.MULTI_PROFILE`) |
| `.ephemeral` | `WKWebsiteDataStore.nonPersistent()` | Generated AndroidX WebKit named profile (requires `WebViewFeature.MULTI_PROFILE`) |
| `.ephemeralSession("id")` | Shared `WKWebsiteDataStore.nonPersistent()` for that session ID | Shared AndroidX WebKit named profile for that session ID (requires `WebViewFeature.MULTI_PROFILE`) |

- iOS cookie scope follows the `WKWebsiteDataStore` attached to the `WKWebView`.
- Android `.default` uses `android.webkit.CookieManager` singleton.
- Android `.named("id")` requires `WebViewFeature.MULTI_PROFILE`; otherwise profile setup fails with `WebProfileError.unsupportedOnAndroid` (no fallback to default).
- Android `.named("id")` rejects the reserved `skipweb-internal-` prefix with `WebProfileError.invalidProfileName`.
- Android `.ephemeral` also requires `WebViewFeature.MULTI_PROFILE`; otherwise profile setup fails with `WebProfileError.unsupportedOnAndroid` instead of falling back to the default store.
- Each Android `.ephemeral` engine receives a generated named profile. Popup child engines inherit the parent's resolved generated profile so opener and child share the same isolated store.
- Android `.ephemeralSession("id")` shares one generated named profile across engines using the same ID. Release those engines and call `WebEngine.clearEphemeralSessionProfile(identifier:)` to delete its browsing data.
- On Android, always check profile support at runtime before using `.named("id")`, `.ephemeral`, or `.ephemeralSession("id")`. You can use `WebEngine.isAndroidMultiProfileSupported()` (or the underlying `WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)` check directly).
- `cookies(for:)` returns URL-matching cookies; on Android this is best-effort because `CookieManager` reads as a cookie-header string (limited metadata).
- `setCookie(_:requestURL:)` requires either `cookie.domain` or a `requestURL` host; otherwise it throws `WebCookieError.missingCookieDomain`.
- Android cookie removal through `clearCookies()` or `removeData` awaits the cookie manager's completion callback before returning.
- `removeData(ofTypes:modifiedSince:)` maps to iOS `WKWebsiteDataStore.removeData`.
- On Android, `removeData` requires `modifiedSince == .distantPast` when `ofTypes` is non-empty; otherwise it throws `WebDataRemovalError.unsupportedModifiedSinceOnAndroid`.
- Android data removal is bucket-level (cookies/cache/storage), not timestamp-granular, and may clear a broader bucket than an individual requested data type.

### Clearing selected categories within a profile

These APIs are additions to `WebEngine`; existing cookie and `removeData` calls remain available.
The new operations are main-actor isolated and are not forwarded by `WebViewNavigator`.

| API | Purpose |
| --- | --- |
| `WebEngine.supportsIsolatedDataRemoval() -> Bool` | Checks named-profile support. It does not promise completion callbacks for every removal category. |
| `WebEngine.stopRuntimes(for: WebProfile)` | Cancels loads in matching live engines while preserving their views and session storage. Use for cache-only clearing. |
| `WebEngine.retireRuntimes(for: WebProfile) async throws` | Stops page execution in matching live engines and makes them unusable for further URL loads. Use before clearing site data. |
| `engine.removeBrowsingData(cookiesAndStorage: Bool, cache: Bool, modifiedSince: Date) async throws -> Bool` | Removes the selected categories from the engine's configured data store. |

For user-selected cookie/site-data and cache categories:

```swift
// Run on the main actor.
let profile = WebProfile.named("account-a")
try await WebEngine.retireRuntimes(for: profile)
let engine = WebEngine(configuration: WebEngineConfiguration(profile: profile))
let completed = try await engine.removeBrowsingData(
    cookiesAndStorage: true, cache: true, modifiedSince: .distantPast
)
```

Retirement stops page execution and clears per-view session storage; recreate native views when
browsing resumes. For cache-only removal, use `stopRuntimes(for:)` to preserve the unchecked
session storage. Logical tabs belong to the caller and need not be closed.
On iOS, retirement also rejects HTML loads, reloads, and back/forward requests that are waiting
for content-blocker preparation.

Retirement does not remove entries from the persistent engine cache. Unmount affected views,
retire their runtimes, then remove their cached IDs with `WebView.removePersistentWebViews(ids:)`
before preparing or mounting replacements. Release or replace navigator references to retired
engines too. Cache-only clearing does not require this teardown. `stopRuntimes` cancels navigation;
it does not stop scripts in an already-loaded page.

`removeBrowsingData` uses the engine's configured store. On iOS it awaits WebKit completion and
initializes a fresh view with a blank document before removal, so cache clearing reaches the
profile's WebContent process. On iOS, cookie/site data includes Cache API entries and service-worker
registrations. WebKit removes registrations when deleting fetch caches, so both belong to site
data and are preserved by cache-only removal. On Android it requires all-time
scope and awaits the real cookie callback. When both categories are selected and
`DELETE_BROWSING_DATA` is supported, it uses
that profile's comprehensive operation and awaits completion. Individual Android cache/storage
operations have no completion callback, so the method returns `false` to mean requests were sent;
`true` means all selected operations reported completion. It never clears an unchecked category
as a fallback. `supportsIsolatedDataRemoval()` checks named-profile availability.

Profile setup errors are propagated. On Android, any `modifiedSince` value other than
`.distantPast` throws `WebDataRemovalError.unsupportedModifiedSinceOnAndroid`. A `false` completion
result is not a removal failure; it means the caller cannot confirm completion through the
platform API. `removeBrowsingData` does not stop or retire other engines automatically.

The instrumented `WebsiteDataRemovalTests` fixture verifies cookies, local/session storage,
IndexedDB and HTTP cache across two named profiles, including unchecked-category preservation.
The iOS `ModernWebsiteDataRemovalTests` additionally verifies Cache API entries and service-worker
registrations. Both suites start and stop their own on-device loopback HTTP server on an
automatically assigned port. No external process or Android port forwarding is required.
Cache assertions include per-URL server request counts to distinguish a cached response from
a new network request.

## Content Blockers

`SkipWeb` exposes portable content-blocking hooks through `WebEngineConfiguration.contentBlockers`.

For a fuller guide with a quick integration example, whitelist behavior, and up-to-date blocker API shapes, see [`SkipWebContentBlockers.md`](./SkipWebContentBlockers.md).

Quick summary:

- `iOSRuleListPaths` points to WebKit content-blocker JSON files that are compiled into `WKContentRuleList` values and attached by SkipWeb.
- `whitelistedDomains` accepts exact hosts such as `example.com` and subdomain-only patterns such as `*.example.com`, normalizes them, and disables blocking for matching page domains across both platforms. On Android, main-frame requests use the destination URL; subresources use their owning page. Navigating away from an exempt site does not exempt the next site.
- `popupWhitelistedSourceDomains` is the popup-only override. A bare entry like `example.com` means "this site", so it covers both `example.com` and common subdomains such as `www.example.com`; `*.example.com` remains subdomains-only.
- `androidMode: .custom(...)` is the Android content-blocking entry point.
- `WebEngineConfiguration.iOSClearContentBlockerCache()` explicitly removes the persisted iOS compiled rule-list cache so the next install recompiles from source.
- `iOSPrepareContentBlockers()` lets apps prewarm iOS blocker setup without importing `WebKit`.
- Popup children and caller-supplied `WKWebView` instances inherit the configured blocker setup.

## Contribution

Many delegates that are provided by `WKWebView` are not yet implemented in this project,
and so deeper customization may require custom implementation work.
To implement these, you may need to fork the repository and add it to your workspace,
as described in the [Contributing guide](https://skip.dev/docs/contributing/).
Please consider creating a [Pull Request](https://github.com/skiptools/skip-web/pulls)
with features and fixes that you create, as this benefits the entire Skip community.

## Building

This project is a Swift Package Manager module that uses the
[Skip](https://skip.dev) plugin to build the package for both iOS and Android.
The package manifest is the source of truth for dependency versions; see [Requirements](#requirements) for the current values.

## Testing

The module can be tested using the standard `swift test` command
or by running the test target for the macOS destination in Xcode,
which will run the Swift tests as well as the transpiled
Kotlin JUnit tests in the Robolectric Android simulation environment.

Tests that evaluate JavaScript inside WebView skip Robolectric, which does not execute
that JavaScript. This includes the prepared-engine script test and `testWebEngine`.
The separate Apple WebKit tests remain enabled.

The Android prepared-engine document-start script test also requires a WebView that
supports `WebViewFeature.DOCUMENT_START_SCRIPT`. It skips older WebViews that only
support best-effort injection through `onPageStarted`.

Parity testing can be performed with `skip test`,
which will output a table of the test results for both platforms.

## Revealing an attached WebView

`WebEngine.isAttachedToWindow` distinguishes a mounted platform view from an
allocated engine. After document readiness, `await engine.waitForPendingVisualUpdates()`
waits for Android's visual-state callback before revealing an enclosing view.
Keep the WebView attached and natively visible during this wait; an enclosing
view may have zero opacity. The method is a no-op on Apple platforms, preserving
their navigation-completion behavior. Callers own timeouts and must revalidate
their navigation or runtime identity after the wait.

## Contributing

We welcome contributions to this package in the form of enhancements and bug fixes.

The general flow for contributing to this and any other Skip package is:

1. Fork this repository and enable actions from the "Actions" tab
2. Check out your fork locally
3. When developing alongside a Skip app, add the package to a [shared workspace](https://skip.dev/docs/contributing) to see your changes incorporated in the app
4. Push your changes to your fork and ensure the CI checks all pass in the Actions tab
5. Add your name to the Skip [Contributor Agreement](https://github.com/skiptools/clabot-config)
6. Open a Pull Request from your fork with a description of your changes
