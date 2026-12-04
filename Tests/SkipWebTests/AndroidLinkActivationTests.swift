// Copyright 2026-2026 Skip
// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import SkipWeb

#if SKIP
// SKIP INSERT: @org.junit.runner.RunWith(androidx.test.ext.junit.runners.AndroidJUnit4::class)
final class AndroidLinkActivationTests: XCTestCase {
    /* SKIP INSERT:
    @Test
    fun testPageBridgeCannotRecordLinkActivation() {
        val pageMethods = MessageHandlerRouter::class.java.methods.filter {
            it.isAnnotationPresent(android.webkit.JavascriptInterface::class.java)
        }
        org.junit.Assert.assertEquals(listOf("postMessage"), pageMethods.map { it.name })
    }

    @Test
    fun testTapOnImageOpensItsAnchorAsAConfirmedLink() {
        org.junit.Assume.assumeFalse("Requires touch input in Chromium", isRobolectric)
        val scenario = androidx.test.core.app.ActivityScenario.launch(androidx.activity.ComponentActivity::class.java)
        val id = java.util.UUID.randomUUID().toString()
        val server = WebsiteDataTestServer()
        val base = kotlinx.coroutines.runBlocking { server.start() }.absoluteString.removeSuffix("/fixture")
        val destination = base + "/watch"
        val tapped = kotlinx.coroutines.channels.Channel<WebMainFrameNavigationOrigin>(kotlinx.coroutines.channels.Channel.UNLIMITED)
        val supportsIsolatedWorld = androidx.webkit.WebViewFeature.isFeatureSupported(
            androidx.webkit.WebViewFeature.JS_INJECTION_IN_FRAME_AND_WORLD)
        lateinit var engine: WebEngine
        try {
            scenario.onActivity { activity ->
                val config = WebEngineConfiguration()
                config.context = activity
                config.navigationDelegate = object: SkipWebNavigationDelegate {
                    override fun webEngine(engine: WebEngine, decidePolicyFor: SkipWebNavigationAction): SkipWebNavigationActionPolicy {
                        if (decidePolicyFor.url.absoluteString == destination) {
                            tapped.trySend(decidePolicyFor.origin)
                            return SkipWebNavigationActionPolicy.cancel
                        }
                        return SkipWebNavigationActionPolicy.allow
                    }
                }
                engine = WebView.preparePersistentEngine(id, config)
                activity.setContentView(engine.webView)
            }
            kotlinx.coroutines.runBlocking {
                kotlinx.coroutines.withTimeout(15_000) {
                    kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Main) {
                        engine.load(skip.foundation.URL(string = base + "/image-link")!!)
                        val view = engine.webView
                        val pointer = android.view.MotionEvent.PointerProperties().apply {
                            this.id = 0
                            toolType = android.view.MotionEvent.TOOL_TYPE_FINGER
                        }
                        val position = android.view.MotionEvent.PointerCoords().apply {
                            x = view.width / 2f
                            y = view.height / 2f
                            pressure = 1f
                            size = 1f
                        }
                        val expected = if (supportsIsolatedWorld) WebMainFrameNavigationOrigin.confirmedLink else WebMainFrameNavigationOrigin.page
                        repeat(3) {
                            val start = android.os.SystemClock.uptimeMillis()
                            for (action in listOf(android.view.MotionEvent.ACTION_DOWN, android.view.MotionEvent.ACTION_UP)) {
                                val event = android.view.MotionEvent.obtain(start, android.os.SystemClock.uptimeMillis(), action,
                                    1, kotlin.arrayOf(pointer), kotlin.arrayOf(position), 0, 0, 1f, 1f, 0, 0,
                                    android.view.InputDevice.SOURCE_TOUCHSCREEN, 0)
                                view.dispatchTouchEvent(event)
                                event.recycle()
                                kotlinx.coroutines.delay(50)
                            }
                            org.junit.Assert.assertEquals(expected, tapped.receive())
                            kotlinx.coroutines.delay(android.view.ViewConfiguration.getDoubleTapTimeout().toLong())
                        }
                    }
                }
            }
        } finally {
            scenario.onActivity { activity ->
                activity.setContentView(android.widget.FrameLayout(activity))
                WebView.removePersistentWebView(id)
            }
            scenario.close()
            server.stop()
        }
    }
    */
}
#endif
