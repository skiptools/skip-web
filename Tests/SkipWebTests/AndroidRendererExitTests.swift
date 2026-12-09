// Copyright 2026 Skip
// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import SkipWeb

#if SKIP
/// Delivers synthetic exit details to the real engine client without killing a renderer.
// SKIP INSERT: @org.junit.runner.RunWith(androidx.test.ext.junit.runners.AndroidJUnit4::class)
final class AndroidRendererExitTests: XCTestCase {
    /* SKIP INSERT:
    @Test
    fun testCrashObservationDoesNotHandleExit() {
        verifyExit(crashed = true, priority = android.webkit.WebView.RENDERER_PRIORITY_IMPORTANT)
    }

    @Test
    fun testSystemKillObservationDoesNotHandleExit() {
        verifyExit(crashed = false, priority = android.webkit.WebView.RENDERER_PRIORITY_WAIVED)
    }

    @Test
    fun testObservationPrecedesEmbeddedHandlerAndPreservesItsResult() {
        verifyExit(crashed = true, priority = android.webkit.WebView.RENDERER_PRIORITY_BOUND,
            embeddedHandles = true)
    }

    @Test
    fun testPopupConfigurationInheritsExitObservation() {
        verifyExit(crashed = false, priority = android.webkit.WebView.RENDERER_PRIORITY_BOUND,
            mirrorForPopup = true)
    }

    private fun verifyExit(crashed: Boolean, priority: Int,
        embeddedHandles: Boolean = false, mirrorForPopup: Boolean = false) {
        val instrumentation = androidx.test.platform.app.InstrumentationRegistry.getInstrumentation()
        instrumentation.runOnMainSync {
            val observations = mutableListOf<Pair<Boolean, Int>>()
            val parentConfiguration = WebEngineConfiguration(capturesConsoleOutput = false)
            parentConfiguration.androidRendererExitObserver = { didCrash, priorityAtExit ->
                org.junit.Assert.assertEquals(android.os.Looper.getMainLooper(), android.os.Looper.myLooper())
                observations.add(Pair(didCrash, priorityAtExit))
            }
            val configuration = if (mirrorForPopup) parentConfiguration.popupChildMirroredConfiguration()
                else parentConfiguration
            val platformView = android.webkit.WebView(instrumentation.targetContext)
            var embeddedCalls = 0
            if (embeddedHandles) {
                platformView.webViewClient = object : android.webkit.WebViewClient() {
                    override fun onRenderProcessGone(view: android.webkit.WebView,
                        detail: android.webkit.RenderProcessGoneDetail): Boolean {
                        org.junit.Assert.assertEquals(listOf(Pair(crashed, priority)), observations)
                        embeddedCalls += 1
                        return true
                    }
                }
            }
            val engine = WebEngine(configuration = configuration, webView = platformView)
            try {
                val details = object : android.webkit.RenderProcessGoneDetail() {
                    override fun didCrash(): Boolean = crashed
                    override fun rendererPriorityAtExit(): Int = priority
                }
                val handled = engine.webView.webViewClient.onRenderProcessGone(engine.webView, details)
                org.junit.Assert.assertEquals(listOf(Pair(crashed, priority)), observations)
                org.junit.Assert.assertEquals(embeddedHandles, handled)
                org.junit.Assert.assertEquals(if (embeddedHandles) 1 else 0, embeddedCalls)
            } finally {
                engine.webView.destroy()
            }
        }
    }
    */
}
#endif
