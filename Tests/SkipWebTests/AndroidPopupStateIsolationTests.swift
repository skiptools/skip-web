// Copyright 2024–2026 Skip
// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import SkipWeb

#if SKIP
/// Exercises popup transport and its installed listeners without network or popup timing.
// SKIP INSERT: @org.junit.runner.RunWith(androidx.test.ext.junit.runners.AndroidJUnit4::class)
final class AndroidPopupStateIsolationTests: XCTestCase {
    /* SKIP INSERT:
    @get:org.junit.Rule
    val composeRule = androidx.compose.ui.test.junit4.createComposeRule()

    @Test
    fun testBlankPopupNavigationDoesNotOverwriteParentStateOrNotifyParent() {
        composeRule.runOnIdle {
            val popup = PopupFixture()
            try {
                val client = popup.childView.webViewClient
                client.onPageStarted(popup.childView, "about:blank", null)
                client.onPageCommitVisible(popup.childView, "about:blank")
                client.onPageFinished(popup.childView, "about:blank")
                popup.assertParentUnchanged()
                org.junit.Assert.assertEquals(emptyList<String>(), popup.parentEvents)
                org.junit.Assert.assertEquals(listOf("started", "committed", "finished"), popup.childEvents)
            } finally {
                popup.close()
            }
        }
    }

    @Test
    fun testOwnerClosingDetachedChildDestroysItOnce() {
        val popup = composeRule.runOnIdle { PopupFixture() }
        try {
            composeRule.runOnIdle {
                popup.childEngine.closeAndroidPopup()
                popup.childEngine.closeAndroidPopup()
            }
            composeRule.runOnIdle {
                org.junit.Assert.assertEquals(1, popup.childView.destroyCount)
                popup.assertParentUnchanged()
            }
        } finally {
            composeRule.runOnIdle { popup.close() }
        }
    }

    @Test
    fun testPopupDownloadIsForwardedWithoutChangingParentLoadingState() {
        composeRule.runOnIdle {
            val popup = PopupFixture()
            try {
                popup.childView.recordedDownloadListener!!.onDownloadStart(
                    "https://example.test/movie.mp4", "test-agent", "", "video/mp4", 123L
                )
                org.junit.Assert.assertEquals(1, popup.downloads.size)
                org.junit.Assert.assertEquals("https://example.test/movie.mp4", popup.downloads.single().url!!.absoluteString)
                popup.assertParentUnchanged()
                org.junit.Assert.assertEquals(emptyList<String>(), popup.parentEvents)
            } finally {
                popup.close()
            }
        }
    }

    @Test
    fun testMountedPopupUpdatesItsOwnStateAndCallbacks() {
        val popup = composeRule.runOnIdle {
            val blocker = WebContentBlockerTests.StaticContentBlockingProvider(decision = AndroidRequestBlockDecision.block)
            PopupFixture(WebContentBlockerConfiguration(androidMode = AndroidContentBlockingMode.custom(blocker)), true)
        }
        val childState = WebViewState()
        val mountedEvents = mutableListOf<String>()
        val visible = androidx.compose.runtime.mutableStateOf(true)
        val navigator = composeRule.runOnIdle {
            WebViewNavigator().also { it.webEngine = popup.childEngine }
        }
        try {
            composeRule.setContent {
                if (visible.value) {
                    WebView(
                        navigator = navigator,
                        state = skip.ui.Binding.constant(childState),
                        onNavigationCommitted = { mountedEvents.add("committed") },
                        onNavigationFinished = { mountedEvents.add("finished") },
                        onContentRuleBlockedNavigation = { mountedEvents.add(it.absoluteString) }
                    ).Compose()
                }
            }
            composeRule.runOnIdle {
                org.junit.Assert.assertTrue(popup.childView.isAttachedToWindow)
                mountedEvents.clear()
                popup.childView.documentURL = "https://example.test/allowed-popup"
                popup.childView.documentTitle = "Allowed popup"
                val client = popup.childView.webViewClient
                client.onPageStarted(popup.childView, popup.childView.documentURL, null)
                client.onPageFinished(popup.childView, popup.childView.documentURL)
                org.junit.Assert.assertEquals(popup.childView.documentURL, childState.url!!.absoluteString)
                org.junit.Assert.assertEquals("Allowed popup", childState.pageTitle)
                org.junit.Assert.assertEquals(listOf("committed", "finished"), mountedEvents)
                val target = "https://example.test/blocked-after-mount"
                val priorChildEvents = popup.childEvents.toList()
                org.junit.Assert.assertTrue(client.shouldOverrideUrlLoading(popup.childView, Request(target)))
                org.junit.Assert.assertEquals(listOf("committed", "finished", target), mountedEvents)
                org.junit.Assert.assertEquals(priorChildEvents, popup.childEvents)
                val closed = mutableListOf<WebEngine>()
                popup.parentEngine.configuration.androidCloseWindowHandler = { _, child -> closed.add(child); Unit }
                val chrome = popup.childView.webChromeClient!!
                chrome.onCloseWindow(popup.childView)
                chrome.onCloseWindow(popup.childView)
                org.junit.Assert.assertEquals(listOf(popup.childEngine), closed)
                popup.childEngine.closeAndroidPopup()
                org.junit.Assert.assertEquals(0, popup.childView.destroyCount)
                popup.assertParentUnchanged()
                org.junit.Assert.assertEquals(emptyList<String>(), popup.parentEvents)
            }
        } finally {
            composeRule.runOnIdle { visible.value = false }
            composeRule.runOnIdle {
                try {
                    org.junit.Assert.assertEquals(1, popup.childView.destroyCount)
                } finally {
                    popup.close()
                }
            }
        }
    }

    @Test
    fun testPopupPreservesNavigationPolicyForwarding() {
        composeRule.runOnIdle {
            val popup = PopupFixture()
            try {
                val client = popup.childView.webViewClient
                org.junit.Assert.assertTrue(client.shouldOverrideUrlLoading(popup.childView, Request("https://example.test/blocked")))
                org.junit.Assert.assertFalse(client.shouldOverrideUrlLoading(popup.childView, Request("https://example.test/allowed")))
                org.junit.Assert.assertEquals(listOf("https://example.test/blocked", "https://example.test/allowed"), popup.policyURLs)
                popup.assertParentUnchanged()
            } finally {
                popup.close()
            }
        }
    }

    @Test
    fun testExplicitAllowAnswersOnlySameTabHttpMainFrames() {
        composeRule.runOnIdle {
            val popup = PopupFixture()
            try {
                val actions = mutableListOf<String>()
                popup.childEngine.configuration.navigationDelegate = object: SkipWebNavigationDelegate {
                    override fun webEngine(engine: WebEngine, decidePolicyFor: SkipWebNavigationAction): SkipWebNavigationActionPolicy {
                        org.junit.Assert.assertSame(popup.childEngine, engine)
                        actions.add(decidePolicyFor.url.absoluteString)
                        return SkipWebNavigationActionPolicy.allow
                    }
                }
                val client = popup.childView.webViewClient
                val target = "https://example.test/blocked"
                org.junit.Assert.assertFalse(client.shouldOverrideUrlLoading(popup.childView, Request(target)))
                org.junit.Assert.assertTrue(popup.policyURLs.isEmpty())
                org.junit.Assert.assertTrue(client.shouldOverrideUrlLoading(popup.childView, Request(target, mainFrame = false)))
                client.shouldOverrideUrlLoading(popup.childView, Request("about:blank"))
                org.junit.Assert.assertEquals(listOf(target), actions)
                org.junit.Assert.assertEquals(listOf(target, "about:blank"), popup.policyURLs)
            } finally {
                popup.close()
            }
        }
    }

    @Test
    fun testOrdinaryLoadCanBeCancelledBeforeAndroidDispatch() {
        composeRule.runOnIdle {
            val config = WebEngineConfiguration()
            val origins = mutableListOf<WebMainFrameNavigationOrigin>()
            config.navigationDelegate = object: SkipWebNavigationDelegate {
                override fun webEngine(engine: WebEngine, decidePolicyFor: SkipWebNavigationAction): SkipWebNavigationActionPolicy {
                    origins.add(decidePolicyFor.origin)
                    return SkipWebNavigationActionPolicy.cancel
                }
            }
            val context = androidx.test.platform.app.InstrumentationRegistry.getInstrumentation().targetContext
            val view = object: android.webkit.WebView(context) {
                override fun loadUrl(url: String) {
                    org.junit.Assert.fail("A cancelled load reached WebView.loadUrl")
                }
            }
            val engine = WebEngine(configuration = config, webView = view)
            try {
                kotlinx.coroutines.runBlocking {
                    try {
                        engine.load(url = skip.foundation.URL(string = "https://example.test/page")!!)
                        org.junit.Assert.fail("Expected load cancellation")
                    } catch (_: skip.lib.CancellationError) {}
                }
                org.junit.Assert.assertEquals(listOf(WebMainFrameNavigationOrigin.page), origins)
                org.junit.Assert.assertFalse(engine.hasPendingURLLoad)
            } finally {
                view.destroy()
            }
        }
    }

    @Test
    fun testExplicitDocumentDecisionPrecedesBothAndroidBlockers() {
        composeRule.runOnIdle {
            val blocker = WebContentBlockerTests.StaticContentBlockingProvider(decision = AndroidRequestBlockDecision.block)
            val popup = PopupFixture(WebContentBlockerConfiguration(androidMode = AndroidContentBlockingMode.custom(blocker)))
            try {
                val client = popup.childView.webViewClient
                val request = Request("https://example.test/blocked")
                var allowed = true
                popup.childEngine.configuration.navigationDelegate = object: SkipWebNavigationDelegate {
                    override fun webEngine(engine: WebEngine, decidePolicyFor: SkipWebNavigationAction): SkipWebNavigationActionPolicy {
                        return if (allowed) SkipWebNavigationActionPolicy.allowWithContentBlockingException else SkipWebNavigationActionPolicy.allow
                    }
                }
                org.junit.Assert.assertFalse(client.shouldOverrideUrlLoading(popup.childView, request))
                org.junit.Assert.assertNull(client.shouldInterceptRequest(popup.childView, request))
                org.junit.Assert.assertTrue(popup.policyURLs.isEmpty())
                allowed = false
                org.junit.Assert.assertTrue(client.shouldOverrideUrlLoading(popup.childView, request))
            } finally {
                popup.close()
            }
        }
    }

    @Test
    fun testDetachedContentRuleBlockRespectsChildDelegateResponse() {
        composeRule.runOnIdle {
            val target = "https://example.test/ad"
            val blocker = WebContentBlockerTests.StaticContentBlockingProvider(decision = AndroidRequestBlockDecision.block)
            val rules = WebContentBlockerConfiguration(androidMode = AndroidContentBlockingMode.custom(blocker))
            for (handlesBlock in listOf(true, false, null)) {
                val popup = PopupFixture(rules, handlesBlock)
                try {
                    val client = popup.childView.webViewClient
                    org.junit.Assert.assertTrue(client.shouldOverrideUrlLoading(popup.childView, Request(target)))
                    org.junit.Assert.assertEquals(if (handlesBlock != null) listOf(target) else emptyList<String>(), popup.childEvents)
                    org.junit.Assert.assertEquals(if (handlesBlock == true) emptyList<String>() else listOf(target), popup.parentEvents)
                } finally {
                    popup.close()
                }
            }
        }
    }

    private class Request(private val address: String, private val mainFrame: Boolean = true): android.webkit.WebResourceRequest {
        override fun getUrl() = android.net.Uri.parse(address)
        override fun isForMainFrame() = mainFrame
        override fun isRedirect() = false
        override fun hasGesture() = true
        override fun getMethod() = "GET"
        override fun getRequestHeaders() = emptyMap<String, String>()
    }

    private class PopupPlatformView(context: android.content.Context): android.webkit.WebView(context) {
        var destroyCount = 0
        override fun destroy() {
            destroyCount += 1
            super.destroy()
        }
        var documentURL = "about:blank"
        var documentTitle = "about:blank"
        var recordedDownloadListener: android.webkit.DownloadListener? = null
        override fun getUrl() = documentURL
        override fun getTitle() = documentTitle
        override fun setDownloadListener(listener: android.webkit.DownloadListener?) {
            recordedDownloadListener = listener
            super.setDownloadListener(listener)
        }
    }

    private class PopupFixture(rules: WebContentBlockerConfiguration? = null, handlesBlock: Boolean? = null) {
        val parentState = WebViewState()
        val parentEvents = mutableListOf<String>()
        val childEvents = mutableListOf<String>()
        val downloads = mutableListOf<WebDownloadRequest>()
        val policyURLs = mutableListOf<String>()
        val parentURL = skip.foundation.URL(string = "https://example.test/article")
        val parentEngine = WebEngine(configuration = WebEngineConfiguration(contentBlockers = rules))
        val childView = PopupPlatformView(parentEngine.webView.context)
        private open class ChildDelegate(val childEvents: MutableList<String>): SkipWebNavigationDelegate {
            override fun webEngineDidStartProvisionalNavigation(engine: WebEngine) { childEvents.add("started") }
            override fun webEngineDidCommitNavigation(engine: WebEngine) { childEvents.add("committed") }
            override fun webEngineDidFinishNavigation(engine: WebEngine) { childEvents.add("finished") }
        }
        private val childDelegate = if (handlesBlock == null) ChildDelegate(childEvents) else object: ChildDelegate(childEvents) {
            override fun webEngineDidBlockContentRuleNavigation(engine: WebEngine, to: skip.foundation.URL): Boolean {
                org.junit.Assert.assertSame(childView, engine.webView)
                childEvents.add(to.absoluteString)
                return handlesBlock
            }
        }
        val childEngine = WebEngine(configuration = WebEngineConfiguration(navigationDelegate = childDelegate), webView = childView)
        val owner: WebView

        init {
            parentState.url = parentURL
            parentState.pageTitle = "Parent article"
            parentState.canGoBack = true
            parentState.canGoForward = true
            parentState.isLoading = true
            parentState.isProvisionallyNavigating = true
            parentState.estimatedProgress = 0.5
            parentEngine.configuration.androidCreateWindowHandler = { _, _, _ -> childEngine }
            owner = WebView(
                configuration = parentEngine.configuration,
                state = skip.ui.Binding.constant(parentState),
                onNavigationCommitted = { parentEvents.add("committed") },
                onNavigationFinished = { parentEvents.add("finished") },
                onNavigationFailed = { parentEvents.add("failed") },
                onDownloadRequested = { downloads.add(it) },
                onContentRuleBlockedNavigation = { parentEvents.add(it.absoluteString) },
                shouldOverrideUrlLoading = { url, _ ->
                    policyURLs.add(url.absoluteString)
                    url.absoluteString.endsWith("/blocked")
                }
            )
            val chrome = SkipWebChromeClient(webView = owner, webEngine = parentEngine)
            parentEngine.webView.webChromeClient = chrome
            val transport = parentEngine.webView.WebViewTransport()
            val message = android.os.Message.obtain(android.os.Handler(android.os.Looper.getMainLooper()))
            message.obj = transport
            org.junit.Assert.assertTrue(chrome.onCreateWindow(parentEngine.webView, false, true, message))
            org.junit.Assert.assertSame(childView, transport.webView)
        }

        fun assertParentUnchanged() {
            org.junit.Assert.assertEquals(parentURL, parentState.url)
            org.junit.Assert.assertEquals("Parent article", parentState.pageTitle)
            org.junit.Assert.assertTrue(parentState.canGoBack)
            org.junit.Assert.assertTrue(parentState.canGoForward)
            org.junit.Assert.assertTrue(parentState.isLoading)
            org.junit.Assert.assertTrue(parentState.isProvisionallyNavigating)
            org.junit.Assert.assertEquals(0.5, parentState.estimatedProgress!!, 0.0)
        }

        fun close() {
            if (childView.destroyCount == 0) childView.destroy()
            parentEngine.webView.destroy()
        }
    }
    */
}
#endif
