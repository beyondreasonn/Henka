package com.henka.app.convert

import android.content.Context
import android.graphics.Color
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintCallbacks
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.io.ByteArrayInputStream
import java.io.File
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * Renders trusted, self-contained HTML to PDF using Android WebView's print engine.
 * Network, file and content URL loading are blocked and JavaScript is disabled.
 * Ported from Henka's original Android implementation so platform behavior stays identical.
 */
object WebViewPdfRenderer {
    suspend fun render(
        context: Context,
        html: String,
        output: File,
        pageSize: String?,
        orientation: String?,
    ): Int = withContext(Dispatchers.Main) {
        output.parentFile?.mkdirs()
        if (output.exists()) output.delete()

        val webView = WebView(context)
        var finished = false
        var layoutStarted = false
        var activeAdapter: PrintDocumentAdapter? = null
        var activeSignal: CancellationSignal? = null
        var activeFd: ParcelFileDescriptor? = null

        suspendCancellableCoroutine<Int> { cont ->
            fun cleanup() {
                try {
                    activeSignal?.cancel()
                } catch (_: Throwable) {
                }
                try {
                    activeFd?.close()
                } catch (_: Throwable) {
                }
                try {
                    activeAdapter?.onFinish()
                } catch (_: Throwable) {
                }
                activeFd = null
                activeSignal = null
                activeAdapter = null
            }

            fun succeed(pages: Int) {
                if (finished) return
                finished = true
                cleanup()
                if (cont.isActive) cont.resume(maxOf(1, pages))
            }

            fun fail(message: String) {
                if (finished) return
                finished = true
                cleanup()
                if (cont.isActive) cont.resumeWithException(EngineFailure("PDF_RENDER_FAILED", message))
            }

            try {
                webView.setBackgroundColor(Color.WHITE)
                val settings: WebSettings = webView.settings
                settings.javaScriptEnabled = false
                settings.allowFileAccess = false
                settings.allowContentAccess = false
                settings.blockNetworkLoads = true
                settings.loadsImagesAutomatically = true
                settings.cacheMode = WebSettings.LOAD_NO_CACHE
                settings.domStorageEnabled = false
                settings.setSupportZoom(false)
                settings.builtInZoomControls = false

                webView.webViewClient = object : WebViewClient() {
                    override fun shouldInterceptRequest(view: WebView?, request: WebResourceRequest?): WebResourceResponse? {
                        val scheme = request?.url?.scheme?.lowercase()
                        return if (scheme == "http" || scheme == "https" || scheme == "file" || scheme == "content" || scheme == "ftp") {
                            WebResourceResponse("text/plain", "utf-8", java.io.ByteArrayInputStream(ByteArray(0)))
                        } else null
                    }

                    override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean = true

                    @Deprecated("Deprecated in Java")
                    override fun shouldOverrideUrlLoading(view: WebView?, url: String?): Boolean = true

                    override fun onReceivedError(view: WebView?, request: WebResourceRequest?, error: android.webkit.WebResourceError?) {
                        // Main-document failures are the only fatal ones. Subresource requests are
                        // blocked by policy above and should not abort the print.
                        if (request?.isForMainFrame == true) {
                            fail("WebView could not load the document for printing: ${error?.description ?: "load error"}")
                        }
                    }

                    override fun onPageFinished(view: WebView?, url: String?) {
                        if (finished || layoutStarted) return
                        layoutStarted = true
                        try {
                            val adapter = webView.createPrintDocumentAdapter("Henka")
                            activeAdapter = adapter
                            try {
                                adapter.onStart()
                            } catch (_: Throwable) {
                            }
                            val attributes = buildPrintAttributes(pageSize, orientation)
                            val fd = ParcelFileDescriptor.open(
                                output,
                                ParcelFileDescriptor.MODE_CREATE or ParcelFileDescriptor.MODE_READ_WRITE or ParcelFileDescriptor.MODE_TRUNCATE,
                            )
                            activeFd = fd
                            val signal = CancellationSignal()
                            activeSignal = signal
                            adapter.onLayout(
                                null,
                                attributes,
                                signal,
                                object : PrintCallbacks.LayoutCallback() {
                                    override fun onLayoutFinished(info: PrintDocumentInfo?, changed: Boolean) {
                                        if (finished) return
                                        try {
                                            adapter.onWrite(
                                                arrayOf(PageRange.ALL_PAGES),
                                                fd,
                                                signal,
                                                object : PrintCallbacks.WriteCallback() {
                                                    override fun onWriteFinished(pages: Array<out PageRange>?) {
                                                        val count = pages?.sumOf { (it.end - it.start + 1).toInt() } ?: 1
                                                        succeed(count)
                                                    }

                                                    override fun onWriteFailed(error: CharSequence?) {
                                                        fail("WebView could not write the PDF: ${error ?: "write failed"}")
                                                    }

                                                    override fun onWriteCancelled() {
                                                        fail("PDF rendering was cancelled.")
                                                    }
                                                },
                                            )
                                        } catch (t: Throwable) {
                                            fail("PDF write could not start: ${t.message ?: t.javaClass.simpleName}")
                                        }
                                    }

                                    override fun onLayoutFailed(error: CharSequence?) {
                                        fail("WebView could not lay out the document: ${error ?: "layout failed"}")
                                    }

                                    override fun onLayoutCancelled() {
                                        fail("PDF rendering was cancelled.")
                                    }
                                },
                                null,
                            )
                        } catch (t: Throwable) {
                            fail("PDF layout could not start: ${t.message ?: t.javaClass.simpleName}")
                        }
                    }
                }

                cont.invokeOnCancellation {
                    // Cancellation can arrive from another thread; clean up on the main thread.
                    android.os.Handler(android.os.Looper.getMainLooper()).post {
                        if (!finished) {
                            finished = true
                            cleanup()
                            try {
                                webView.stopLoading()
                                webView.destroy()
                            } catch (_: Throwable) {
                            }
                        }
                    }
                }

                webView.loadDataWithBaseURL(null, html, "text/html", "utf-8", null)
            } catch (t: Throwable) {
                fail("WebView could not be initialized: ${t.message ?: t.javaClass.simpleName}")
            }
        }.also {
            try {
                webView.stopLoading()
                webView.destroy()
            } catch (_: Throwable) {
            }
        }
    }

    private fun buildPrintAttributes(pageSize: String?, orientation: String?): PrintAttributes {
        val sizeKey = pageSize?.lowercase() ?: "a4"
        val landscape = orientation?.lowercase() == "landscape"
        val portraitWidth: Int
        val portraitHeight: Int
        val name: String
        when (sizeKey) {
            "letter" -> {
                portraitWidth = 8504 // 8.5 in in mils
                portraitHeight = 11000 // 11 in in mils
                name = "Letter"
            }
            else -> {
                // A4: 210 x 297 mm expressed in mils.
                portraitWidth = 8268
                portraitHeight = 11693
                name = "A4"
            }
        }
        val mediaSize = if (landscape) {
            PrintAttributes.MediaSize("HENKA_${name.uppercase()}_LANDSCAPE", "$name Landscape", portraitHeight, portraitWidth)
        } else {
            PrintAttributes.MediaSize("HENKA_${name.uppercase()}_PORTRAIT", "$name Portrait", portraitWidth, portraitHeight)
        }
        return PrintAttributes.Builder()
            .setMediaSize(mediaSize)
            .setResolution(PrintAttributes.Resolution("henka300", "Henka 300 dpi", 300, 300))
            .setMinMargins(PrintAttributes.Margins.NO_MARGINS)
            .build()
    }
}
