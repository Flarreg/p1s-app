package com.printdeck.android.model

import uniffi.p1s_ffi.HttpHeader
import uniffi.p1s_ffi.HttpRequest
import uniffi.p1s_ffi.HttpResponse
import uniffi.p1s_ffi.HttpTransport
import uniffi.p1s_ffi.TransportException
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.security.cert.X509Certificate
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/**
 * Does the HTTP for the Rust Explore code, as URLSessionTransport does on the
 * iPad. Rust calls [send] on its own thread and waits. Non-2xx answers are
 * returned, not thrown: Rust decides what a 401 or 429 means.
 *
 * Redirects are followed here so the app token stays on the host it was
 * meant for: Authorization is dropped when a redirect changes host or leaves
 * https. A body goes to a file first, so a wrong link to a huge file can't
 * fill the phone's memory before the 500 MB check.
 */
class HttpBridge(private val cacheDir: File, private val pinned: (host: String, port: Int) -> String? = { _, _ -> null }) : HttpTransport {
    override fun send(request: HttpRequest): HttpResponse {
        var url = runCatching { URL(request.url) }.getOrElse { throw TransportException.Failed("bad address ${request.url}") }
        var method = request.method
        var body = request.body
        val headers = request.headers.map { it.name to it.value }.toMutableList()
        repeat(MAX_REDIRECTS) {
            val c = open(url)
            try {
                c.instanceFollowRedirects = false
                c.requestMethod = method
                c.connectTimeout = (request.timeoutSeconds.toInt() * 1000).coerceAtLeast(1000)
                c.readTimeout = (request.timeoutSeconds.toInt() * 1000).coerceAtLeast(1000)
                c.useCaches = false
                headers.forEach { (k, v) -> c.setRequestProperty(k, v) }
                if (body.isNotEmpty()) {
                    c.doOutput = true
                    c.outputStream.use { it.write(body) }
                }
                val code = c.responseCode
                if (code in 300..399 && code != 304) {
                    val loc = c.getHeaderField("Location") ?: return read(c, code)
                    val next = URL(url, loc)
                    if (!next.host.equals(url.host, true) || (url.protocol == "https" && next.protocol != "https")) {
                        headers.removeAll { it.first.equals("Authorization", true) }
                    }
                    if (code == 303 || ((code == 301 || code == 302) && method == "POST")) { method = "GET"; body = ByteArray(0) }
                    url = next
                    return@repeat
                }
                return read(c, code)
            } catch (e: TransportException) {
                throw e
            } catch (e: Exception) {
                throw TransportException.Failed(e.message ?: e.toString())
            } finally {
                c.disconnect()
            }
        }
        throw TransportException.Failed("too many redirects")
    }

    private fun open(url: URL): HttpURLConnection {
        val c = url.openConnection() as HttpURLConnection
        if (c is HttpsURLConnection) {
            val port = if (url.port == -1) 443 else url.port
            pinned(url.host, port)?.let { fp -> pin(c, fp) }
        }
        return c
    }

    /** The paired PC has its own certificate: only that one is accepted for its address. */
    private fun pin(c: HttpsURLConnection, fingerprint: String) {
        val tm = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = throw java.security.cert.CertificateException("no client certs")
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull() ?: throw java.security.cert.CertificateException("no certificate")
                if (sha256(leaf.encoded) != fingerprint.lowercase()) throw java.security.cert.CertificateException("the PC's certificate changed")
            }
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        val ctx = SSLContext.getInstance("TLS").apply { init(null, arrayOf<TrustManager>(tm), null) }
        c.sslSocketFactory = ctx.socketFactory
        c.hostnameVerifier = javax.net.ssl.HostnameVerifier { _, _ -> true }
    }

    private fun read(c: HttpURLConnection, code: Int): HttpResponse {
        val stream = runCatching { if (code >= 400) c.errorStream else c.inputStream }.getOrNull()
        val bytes = stream?.use { input ->
            val tmp = File.createTempFile("dl", null, cacheDir)
            try {
                var total = 0L
                tmp.outputStream().use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf); if (n < 0) break
                        total += n
                        if (total > MAX_BODY) throw TransportException.Failed("the file is too big for the phone (over 500 MB)")
                        out.write(buf, 0, n)
                    }
                }
                tmp.readBytes()
            } finally { tmp.delete() }
        } ?: ByteArray(0)
        val headers = c.headerFields.filterKeys { it != null }.flatMap { (k, vs) -> vs.map { HttpHeader(k, it) } }
        return HttpResponse(code.toUShort(), headers, bytes)
    }

    companion object {
        const val MAX_BODY = 500L * 1024 * 1024
        const val MAX_REDIRECTS = 10
        fun sha256(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b).joinToString("") { "%02x".format(it) }
    }
}
