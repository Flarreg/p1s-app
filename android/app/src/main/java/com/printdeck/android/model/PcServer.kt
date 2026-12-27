package com.printdeck.android.model

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext
import org.json.JSONObject
import uniffi.p1s_ffi.FailureWatch
import java.net.URL
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.Executors
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/** The person's PC, paired with `p1s-server pair`. */
data class PcPairing(
    /** `https://192.168.1.20:8766` */
    val url: String,
    /** SHA-256 of the PC's certificate, lower-case hex. Nothing else is trusted. */
    val fingerprint: String,
    val name: String,
    val pairedAt: Long,
) {
    val host: String? get() = runCatching { URL(url).host }.getOrNull()
    val port: Int get() = runCatching { URL(url).port }.getOrDefault(-1)
    /** The first 16 characters, as `p1s-server pair` prints them. */
    val shortFingerprint: String get() = fingerprint.take(16)
}

/**
 * Talks to the paired PC: pairing, health, and camera frames for failure
 * detection. Every connection is HTTPS pinned to the PC's certificate, as
 * the iPad's PCServerClient. The token is kept encrypted with the phone's
 * keystore.
 */
class PcServer(context: Context, private val prefs: Prefs) {
    private val store = context.getSharedPreferences("pcserver", Context.MODE_PRIVATE)
    private val crypt = SecretBox("printdeck.pcserver")
    private val lock = Any()
    private var token: String? = null
    private val _pairing = MutableStateFlow<PcPairing?>(null)
    /** Null when not paired. */
    val pairing: StateFlow<PcPairing?> = _pairing

    private val frames = Executors.newSingleThreadExecutor { Thread(it, "pc-frames").apply { isDaemon = true } }
    private var frameInFlight = false
    private var offlineUntil = 0L
    @Volatile var lastError: String? = null; private set
    @Volatile var framesSent = 0; private set

    init {
        val saved = store.getString(KEY, null)?.let { runCatching { parse(JSONObject(it)) }.getOrNull() }
        val t = store.getString(TOKEN, null)?.let { crypt.open(it) }
        if (saved != null && t != null) { _pairing.value = saved; token = t }
    }

    val current: PcPairing? get() = synchronized(lock) { if (token == null) null else _pairing.value }
    val deviceToken: String? get() = synchronized(lock) { token }

    /** The fingerprint to require for this host and port, if it is the PC. */
    fun pinnedFingerprint(host: String, port: Int): String? {
        val p = current ?: return null
        return if (p.host.equals(host, true) && p.port == port) p.fingerprint else null
    }

    class PairFailure(message: String) : Exception(message)

    /**
     * Pair with what the person scanned or typed. [address] is used when the
     * input is a bare code. The certificate is accepted only if the code or
     * QR code was made for it.
     */
    suspend fun pair(input: String, address: String?, deviceName: String): PcPairing = withContext(Dispatchers.IO) {
        val ticket = try { uniffi.p1s_ffi.pairingParse(input) } catch (e: Exception) { throw PairFailure(describe(e)) }
        val url = ticket.url ?: addressUrl(address)
            ?: throw PairFailure("Type the PC's address, shown by p1s-server pair, like 192.168.1.20:8766")
        val endpoint = runCatching { URL("$url/v1/pair") }.getOrElse { throw PairFailure("$url isn't an address the app can use") }
        var seen: String? = null
        var refused = false
        val tm = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = throw CertificateException("no client certs")
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull() ?: throw CertificateException("no certificate")
                val fp = HttpBridge.sha256(leaf.encoded)
                if (uniffi.p1s_ffi.pairingAccepts(input, fp)) seen = fp else { refused = true; throw CertificateException("not the PC the code was made for") }
            }
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        val c = endpoint.openConnection() as? HttpsURLConnection ?: throw PairFailure("$url isn't an https address")
        c.sslSocketFactory = SSLContext.getInstance("TLS").apply { init(null, arrayOf<TrustManager>(tm), null) }.socketFactory
        // The certificate is checked by its fingerprint, not its name.
        c.hostnameVerifier = javax.net.ssl.HostnameVerifier { _, _ -> true }
        c.connectTimeout = 10_000; c.readTimeout = 10_000
        c.requestMethod = "POST"; c.doOutput = true; c.useCaches = false
        c.setRequestProperty("Content-Type", "application/json")
        val status: Int
        val body: String
        try {
            c.outputStream.use { it.write(JSONObject().put("code", ticket.code).put("device_name", deviceName).toString().toByteArray()) }
            status = c.responseCode
            body = runCatching { (if (status >= 400) c.errorStream else c.inputStream)?.use { String(it.readBytes()) } }.getOrNull() ?: ""
        } catch (e: Exception) {
            if (refused) throw PairFailure("The computer at $url has a different certificate than the code was made for. Check the address, or run p1s-server pair again.")
            throw PairFailure("Couldn't reach $url: ${e.message ?: e}. Check the PC is on, p1s-server is running and both are on the same Wi-Fi.")
        } finally { c.disconnect() }
        val json = runCatching { JSONObject(body) }.getOrNull()
        val newToken = json?.optString("token")?.takeIf { it.length >= 32 }
        val fp = seen
        if (status != 200 || newToken == null || fp == null) {
            val m = json?.optString("error")?.takeIf { it.isNotEmpty() } ?: "the PC answered $status"
            throw PairFailure(m.replaceFirstChar { it.uppercase() })
        }
        val p = PcPairing(url, fp, json.optString("name").ifEmpty { "PC" }, System.currentTimeMillis())
        store.edit().putString(KEY, toJson(p).toString()).putString(TOKEN, crypt.seal(newToken)).apply()
        synchronized(lock) { token = newToken; offlineUntil = 0; lastError = null }
        _pairing.value = p
        p
    }

    fun unpair() {
        synchronized(lock) { token = null }
        _pairing.value = null
        store.edit().remove(KEY).remove(TOKEN).apply()
    }

    class Health(val name: String, val slicer: String, val meshProfiles: Boolean, val version: String)

    suspend fun health(): Health = withContext(Dispatchers.IO) {
        val p = current ?: throw PairFailure("Not paired")
        val t = deviceToken ?: throw PairFailure("Not paired")
        val c = pinnedConnection(URL("${p.url}/v1/health"), p.fingerprint)
        c.setRequestProperty("Authorization", "Bearer $t")
        c.connectTimeout = 5_000; c.readTimeout = 5_000
        try {
            val status = try { c.responseCode } catch (e: Exception) { throw PairFailure("Couldn't reach the PC: ${e.message ?: e}") }
            if (status == 401) throw PairFailure("The PC no longer knows this phone. Pair again.")
            val json = runCatching { JSONObject(c.inputStream.use { String(it.readBytes()) }) }.getOrNull()
            if (status != 200 || json == null) throw PairFailure("The PC answered $status")
            Health(json.optString("name").ifEmpty { p.name }, json.optString("slicer"), json.optBoolean("mesh_profiles"), json.optString("version"))
        } finally { c.disconnect() }
    }

    /**
     * Measure a camera frame for the detector: on the PC when one is paired,
     * turned on in Settings and answering; otherwise here. [done] runs once
     * the detector has it. Called on the camera thread; the PC's answer
     * comes back on a thread of its own, so frames never wait on the network.
     */
    fun analyse(jpeg: ByteArray, watch: FailureWatch, done: () -> Unit) {
        val p: PcPairing?; val t: String?
        synchronized(lock) {
            val use = prefs.bool(USE_PC, true) && token != null && _pairing.value != null && !frameInFlight && System.currentTimeMillis() >= offlineUntil
            p = if (use) _pairing.value else null
            t = if (use) token else null
            if (use) frameInFlight = true
        }
        if (p == null || t == null) { runCatching { watch.addFrame(jpeg) }; done(); return }
        frames.execute {
            var handled = false
            var status = 0
            var error: String? = null
            try {
                val c = pinnedConnection(URL("${p.url}/v1/detect/frame"), p.fingerprint)
                c.connectTimeout = 3_000; c.readTimeout = 3_000
                c.requestMethod = "POST"; c.doOutput = true
                c.setRequestProperty("Authorization", "Bearer $t")
                c.setRequestProperty("Content-Type", "image/jpeg")
                try {
                    c.outputStream.use { it.write(jpeg) }
                    status = c.responseCode
                    if (status == 200) {
                        val json = c.inputStream.use { String(it.readBytes()) }
                        handled = runCatching { watch.addSampleJson(json) }.isSuccess
                    }
                } finally { c.disconnect() }
            } catch (e: Exception) { error = e.message ?: e.toString() }
            synchronized(lock) {
                frameInFlight = false
                if (handled) { framesSent++; lastError = null }
                else {
                    // A sleeping PC costs one timeout a minute, not one per frame.
                    offlineUntil = System.currentTimeMillis() + 60_000
                    lastError = error ?: if (status == 401) "The PC no longer knows this phone" else "HTTP $status"
                }
            }
            if (!handled) runCatching { watch.addFrame(jpeg) }
            done()
        }
    }

    private fun pinnedConnection(url: URL, fingerprint: String): HttpsURLConnection {
        val c = url.openConnection() as HttpsURLConnection
        val tm = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = throw CertificateException("no client certs")
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull() ?: throw CertificateException("no certificate")
                if (HttpBridge.sha256(leaf.encoded) != fingerprint.lowercase()) throw CertificateException("the PC's certificate changed")
            }
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        c.sslSocketFactory = SSLContext.getInstance("TLS").apply { init(null, arrayOf<TrustManager>(tm), null) }.socketFactory
        c.hostnameVerifier = javax.net.ssl.HostnameVerifier { _, _ -> true }
        c.useCaches = false
        return c
    }

    companion object {
        const val USE_PC = "pref.watch.usePC"
        private const val KEY = "pairing"
        private const val TOKEN = "token"

        fun parse(o: JSONObject) = PcPairing(o.getString("url"), o.getString("fingerprint"), o.optString("name", "PC"), o.optLong("pairedAt"))
        fun toJson(p: PcPairing): JSONObject = JSONObject().put("url", p.url).put("fingerprint", p.fingerprint).put("name", p.name).put("pairedAt", p.pairedAt)

        /** `192.168.1.20` or `192.168.1.20:8766` or `[fe80::1]:8766`, as an https address with the default port filled in. */
        fun addressUrl(address: String?): String? {
            var s = (address ?: "").trim()
            if (s.isEmpty()) return null
            s.indexOf("://").takeIf { it >= 0 }?.let { s = s.substring(it + 3) }
            s = s.trimEnd('/')
            if (s.isEmpty() || s.any { it in "/?#@ " }) return null
            val hasPort = when {
                s.startsWith("[") -> s.contains("]:")
                s.count { it == ':' } > 1 -> { s = "[$s]"; false }
                else -> s.split(":").let { it.size == 2 && it[1].toIntOrNull() != null }
            }
            return if (hasPort) "https://$s" else "https://$s:${uniffi.p1s_ffi.pairingDefaultPort()}"
        }
    }
}
