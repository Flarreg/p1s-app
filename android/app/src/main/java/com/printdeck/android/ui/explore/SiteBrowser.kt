package com.printdeck.android.ui.explore

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.util.Base64
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.URLUtil
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.InputChip
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.printdeck.android.PrintDeckApp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import uniffi.p1s_ffi.ExploreSource
import java.io.ByteArrayInputStream
import java.net.HttpURLConnection
import java.net.URL

/** A model file linked on a page. */
class ModelLink(val url: String, val name: String)

/** One open site, with its page kept alive so going back is instant. */
class BrowserTab(val source: ExploreSource, val webView: WebView) {
    val id = System.nanoTime()
    var url by mutableStateOf<String?>(null)
    var title by mutableStateOf("")
    var loading by mutableStateOf(false)
    var progress by mutableFloatStateOf(0f)
    var canBack by mutableStateOf(false)
    var canForward by mutableStateOf(false)
    var desktop by mutableStateOf(false)
    val links = mutableStateListOf<ModelLink>()
    val host get() = (url ?: source.homeUrl).let { runCatching { Uri.parse(it).host }.getOrNull() }?.removePrefix("www.") ?: source.name
    val secure get() = (url ?: source.homeUrl).startsWith("https:")
}

/**
 * The app's own browser for model sites, as on the iPad (SiteBrowser). Each
 * site stays open as a tab; up to [MAX_TABS], oldest closed first. The person
 * browses and signs in on the sites' own pages; the app never sees their
 * password. When the site's Download button gives a model file (3MF, STL,
 * OBJ, STEP or a ZIP of them), the browser hands it to Explore instead of
 * saving it. Android way: WebView, with the download fetched by the app using
 * the page's own cookies.
 */
class SiteBrowser(private val app: PrintDeckApp) {
    val tabs = mutableStateListOf<BrowserTab>()
    var selectedId by mutableStateOf<Long?>(null)
    var presented by mutableStateOf(false)
    var note by mutableStateOf<String?>(null)
    var downloading by mutableStateOf(false)
    private val prefs = app.getSharedPreferences("prefs", Context.MODE_PRIVATE)
    var blocksTrackers by mutableStateOf(prefs.getBoolean("pref.browser.blockTrackers", true))
        private set
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val selected get() = tabs.firstOrNull { it.id == selectedId }

    fun setBlocking(on: Boolean) {
        blocksTrackers = on
        prefs.edit().putBoolean("pref.browser.blockTrackers", on).apply()
        tabs.forEach { it.webView.reload() }
    }

    /** Show a site. A tab already open for it comes back as it was, unless [url] asks for another page. */
    fun open(context: Context, source: ExploreSource, url: String) {
        prefs.edit().putString("pref.browser.lastSite", source.id).apply()
        val existing = tabs.firstOrNull { it.source.id == source.id }
        if (existing != null) {
            if (existing.url != url && url != source.homeUrl) existing.webView.loadUrl(url)
            selectedId = existing.id
        } else {
            if (tabs.size >= MAX_TABS) close(tabs.first())
            val tab = BrowserTab(source, makeWebView(context))
            setUp(tab)
            tabs += tab
            selectedId = tab.id
            tab.webView.loadUrl(url)
        }
        presented = true
    }

    fun select(t: BrowserTab) { tabs.remove(t); tabs += t; selectedId = t.id }

    fun close(t: BrowserTab) {
        tabs.remove(t)
        t.webView.stopLoading(); t.webView.destroy()
        if (selectedId == t.id) selectedId = tabs.lastOrNull()?.id
        if (tabs.isEmpty()) presented = false
    }

    fun flash(text: String, seconds: Long = 3) {
        note = text
        scope.launch { delay(seconds * 1000); if (note == text) note = null }
    }

    /** Go to what was typed: an address, or else a search on this site. */
    fun go(t: BrowserTab, text: String) {
        val s = text.trim()
        if (s.isEmpty()) return
        val target = when {
            s.startsWith("http://") || s.startsWith("https://") -> s
            s.contains('.') && !s.contains(' ') -> "https://$s"
            else -> uniffi.p1s_ffi.exploreBrowseUrl(t.source.id, s) ?: t.source.homeUrl
        }
        t.webView.loadUrl(target)
    }

    fun toggleDesktop(t: BrowserTab) {
        t.desktop = !t.desktop
        val s = t.webView.settings
        s.userAgentString = if (t.desktop) DESKTOP_UA else null
        s.useWideViewPort = t.desktop
        s.loadWithOverviewMode = t.desktop
        t.webView.reload()
    }

    fun download(t: BrowserTab, link: ModelLink) = fetch(link.url, link.name, t.url, null)

    @SuppressLint("SetJavaScriptEnabled")
    private fun makeWebView(context: Context): WebView = WebView(context.applicationContext).apply {
        layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        settings.setSupportMultipleWindows(false)
        settings.javaScriptCanOpenWindowsAutomatically = false
        settings.allowFileAccess = false
        settings.allowContentAccess = false
        settings.mediaPlaybackRequiresUserGesture = true
        CookieManager.getInstance().setAcceptCookie(true)
        CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
    }

    private fun setUp(t: BrowserTab) {
        val w = t.webView
        w.addJavascriptInterface(object {
            @JavascriptInterface fun links(json: String) {
                val found = runCatching {
                    val arr = JSONArray(json)
                    (0 until minOf(arr.length(), 50)).mapNotNull { i ->
                        val o = arr.getJSONObject(i)
                        val u = o.getString("url"); val n = o.getString("name")
                        if ((u.startsWith("https:") || u.startsWith("http:")) && n.isNotEmpty() && uniffi.p1s_ffi.exploreIsModelDownload(n, null)) ModelLink(u, n) else null
                    }
                }.getOrDefault(emptyList())
                scope.launch { t.links.clear(); t.links.addAll(found) }
            }
            @JavascriptInterface fun blob(b64: String, name: String, page: String) {
                val bytes = runCatching { Base64.decode(b64, Base64.DEFAULT) }.getOrNull() ?: return
                scope.launch { deliver(bytes, name, page) }
            }
        }, "p1sBridge")
        w.webViewClient = object : WebViewClient() {
            override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
                note = null
                t.loading = true; t.url = url; t.links.clear()
            }
            override fun onPageFinished(view: WebView, url: String?) {
                t.loading = false; t.url = url; t.title = view.title ?: ""
                t.canBack = view.canGoBack(); t.canForward = view.canGoForward()
                view.evaluateJavascript(LINK_SCRIPT, null)
                if (blocksTrackers) view.evaluateJavascript(HIDE_SCRIPT, null)
            }
            override fun doUpdateVisitedHistory(view: WebView, url: String?, isReload: Boolean) {
                t.url = url; t.canBack = view.canGoBack(); t.canForward = view.canGoForward()
            }
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val scheme = request.url.scheme?.lowercase()
                // Only web pages; mailto:, app links and the like are left alone.
                return scheme !in setOf("https", "http", "blob", "data", "about")
            }
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                if (!blocksTrackers) return null
                val host = request.url.host?.lowercase() ?: return null
                if (BLOCKED.any { host == it || host.endsWith(".$it") }) {
                    return WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(ByteArray(0)))
                }
                return null
            }
            override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail): Boolean {
                // The page's process ended (often for memory): close the tab
                // rather than leave the app with a dead view.
                scope.launch { close(t); flash("The page closed. Open the site again to carry on.", 5) }
                return true
            }
        }
        w.webChromeClient = object : android.webkit.WebChromeClient() {
            override fun onProgressChanged(view: WebView, newProgress: Int) { t.progress = newProgress / 100f }
            override fun onReceivedTitle(view: WebView, title: String?) { t.title = title ?: "" }
        }
        w.setDownloadListener { url, userAgent, disposition, mime, length ->
            val name = URLUtil.guessFileName(url, disposition, mime)
            when {
                url.startsWith("blob:") -> w.evaluateJavascript(blobScript(url, name), null)
                !uniffi.p1s_ffi.exploreIsModelDownload(name, mime) -> flash("$name isn't a model this app can print")
                length > MAX_BYTES -> flash("$name is too big to print from the phone")
                else -> fetch(url, name, t.url, userAgent)
            }
        }
    }

    /** The site's own download, fetched with the page's cookies so a signed-in download works. */
    private fun fetch(url: String, name: String, page: String?, userAgent: String?) {
        if (downloading) return
        downloading = true
        note = "Downloading $name…"
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    var u = URL(url)
                    var redirects = 0
                    while (true) {
                        val c = u.openConnection() as HttpURLConnection
                        c.instanceFollowRedirects = false
                        CookieManager.getInstance().getCookie(u.toString())?.let { c.setRequestProperty("Cookie", it) }
                        userAgent?.let { c.setRequestProperty("User-Agent", it) }
                        page?.let { c.setRequestProperty("Referer", it) }
                        c.connectTimeout = 30_000; c.readTimeout = 120_000
                        val code = c.responseCode
                        if (code in 300..399 && redirects < 10) {
                            u = URL(u, c.getHeaderField("Location") ?: throw IllegalStateException("redirect with no address")); redirects++; c.disconnect(); continue
                        }
                        if (code !in 200..299) throw IllegalStateException("the site answered $code")
                        if (c.contentLengthLong > MAX_BYTES) throw IllegalStateException("$name is too big to print from the phone")
                        val out = java.io.ByteArrayOutputStream()
                        c.inputStream.use { input ->
                            val buf = ByteArray(64 * 1024); var total = 0L
                            while (true) { val n = input.read(buf); if (n < 0) break; total += n
                                if (total > MAX_BYTES) throw IllegalStateException("$name is too big to print from the phone"); out.write(buf, 0, n) }
                        }
                        c.disconnect()
                        return@runCatching out.toByteArray()
                    }
                    @Suppress("UNREACHABLE_CODE") ByteArray(0)
                }
            }
            downloading = false
            result.onSuccess { deliver(it, name, page) }.onFailure { flash("Couldn't download $name: ${it.message}", 5) }
        }
    }

    private fun deliver(bytes: ByteArray, name: String, page: String?) {
        note = null
        presented = false
        app.explore.importAndPrint(bytes, name, page)
    }

    companion object {
        /** Four tabs keep memory in check, as on the iPad. */
        const val MAX_TABS = 4
        const val MAX_BYTES = 500L * 1024 * 1024
        const val DESKTOP_UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36"

        /** Third-party ad and tracking hosts, the iPad's list. */
        val BLOCKED = listOf(
            "doubleclick.net", "googlesyndication.com", "googleadservices.com", "google-analytics.com",
            "googletagservices.com", "adservice.google.com", "amazon-adsystem.com", "adnxs.com",
            "pubmatic.com", "rubiconproject.com", "openx.net", "criteo.com", "criteo.net", "taboola.com",
            "outbrain.com", "scorecardresearch.com", "quantserve.com", "moatads.com", "adsafeprotected.com",
            "doubleverify.com", "casalemedia.com", "indexww.com", "sharethrough.com", "teads.tv",
            "hotjar.com", "clarity.ms", "facebook.net", "connect.facebook.net", "ads-twitter.com",
            "tiktok.com", "snapchat.com", "bing.com", "yandex.ru", "mixpanel.com", "segment.io",
            "fullstory.com", "mouseflow.com", "crazyegg.com", "newrelic.com", "nr-data.net",
        )

        private val HIDE_SCRIPT = """
            (function(){var s=document.createElement('style');s.textContent="ins.adsbygoogle,.adsbygoogle,[id^='div-gpt-ad'],[id^='google_ads_'],iframe[src*='doubleclick.net'],iframe[src*='googlesyndication.com'],[data-ad-slot],[data-google-query-id]{display:none!important}";document.documentElement.appendChild(s);})();
        """.trimIndent()

        /** Only reads links; never clicks or changes anything. Rescans at most every 0.8 s. */
        private val LINK_SCRIPT = """
            (function () {
              if (window.__p1sLinks) return; window.__p1sLinks = true;
              var ext = /\.(3mf|stl|obj|step|stp|ply|off|amf|gltf|glb|zip|tar|tgz|gz)$/i;
              var last = "", timer = null;
              function scan() {
                timer = null;
                var seen = {}, out = [];
                var links = document.querySelectorAll("a[href]");
                for (var i = 0; i < links.length && out.length < 50; i++) {
                  var a = links[i], u;
                  try { u = new URL(a.href, location.href); } catch (e) { continue; }
                  if (u.protocol !== "https:" && u.protocol !== "http:") continue;
                  var file = u.pathname.split("/").pop() || "";
                  try { file = decodeURIComponent(file); } catch (e) {}
                  var named = a.getAttribute("download") || "";
                  if (!ext.test(file) && !ext.test(named)) continue;
                  if (seen[u.href]) continue;
                  seen[u.href] = true;
                  out.push({ url: u.href, name: (ext.test(named) ? named : file).slice(0, 120) });
                }
                var text = JSON.stringify(out);
                if (text !== last) { last = text; p1sBridge.links(text); }
              }
              scan();
              new MutationObserver(function () { if (!timer) timer = setTimeout(scan, 800); })
                .observe(document.documentElement, { childList: true, subtree: true });
            })();
        """.trimIndent()

        private fun blobScript(url: String, name: String) = """
            (function(){fetch(${org.json.JSONObject.quote(url)}).then(function(r){return r.blob()}).then(function(b){
              var f=new FileReader();f.onloadend=function(){p1sBridge.blob(f.result.split(',')[1]||'',${org.json.JSONObject.quote(name)},location.href)};f.readAsDataURL(b)})})();
        """.trimIndent()
    }
}

/** The browser, full screen: tabs for open sites, an address bar that also searches the site, and the usual controls. */
@Composable
fun SiteBrowserScreen(app: PrintDeckApp, browser: SiteBrowser) {
    val context = LocalContext.current
    val tab = browser.selected
    var editing by remember { mutableStateOf(false) }
    var address by remember { mutableStateOf("") }
    var more by remember { mutableStateOf(false) }
    var files by remember { mutableStateOf(false) }
    var sites by remember { mutableStateOf(false) }
    BackHandler {
        if (tab?.webView?.canGoBack() == true) tab.webView.goBack() else browser.presented = false
    }
    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().testTag("browser")) {
        Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
            Column {
                Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    TextButton(onClick = { browser.presented = false }) { Text("Done", fontWeight = FontWeight.SemiBold) }
                    Box(Modifier.weight(1f).height(40.dp).background(MaterialTheme.colorScheme.surfaceContainerHighest, RoundedCornerShape(10.dp))
                        .clickable { address = tab?.url ?: ""; editing = true }, contentAlignment = Alignment.Center) {
                        if (editing) {
                            TextField(address, { address = it }, singleLine = true,
                                placeholder = { Text(tab?.let { "Search ${it.source.name} or enter an address" } ?: "Address", maxLines = 1) },
                                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go),
                                keyboardActions = KeyboardActions(onGo = { tab?.let { browser.go(it, address) }; editing = false }),
                                colors = TextFieldDefaults.colors(focusedContainerColor = Color.Transparent, unfocusedContainerColor = Color.Transparent,
                                    focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent),
                                modifier = Modifier.fillMaxWidth())
                        } else Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            if (tab?.secure == true) Icon(Icons.Outlined.Lock, null, Modifier.height(14.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text(tab?.host ?: "", style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    if (tab != null && tab.links.isNotEmpty()) Box {
                        TextButton(onClick = { files = true }, enabled = !browser.downloading) {
                            Icon(Icons.Outlined.Download, null); Text(" Files ${tab.links.size}", fontWeight = FontWeight.SemiBold)
                        }
                        DropdownMenu(expanded = files, onDismissRequest = { files = false }) {
                            Text("Files on this page", style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
                            tab.links.forEach { l -> DropdownMenuItem(text = { Text(l.name) }, onClick = { files = false; browser.download(tab, l) }) }
                        }
                    }
                    Box {
                        IconButton(onClick = { more = true }) { Icon(Icons.Outlined.MoreVert, "More") }
                        DropdownMenu(expanded = more, onDismissRequest = { more = false }) {
                            tab?.url?.let { u ->
                                DropdownMenuItem(text = { Text("Share") }, onClick = { more = false
                                    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, u), null)) })
                                DropdownMenuItem(text = { Text("Open in browser") }, onClick = { more = false
                                    runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(u)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) } })
                                DropdownMenuItem(text = { Text("Copy link") }, onClick = { more = false
                                    context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("Link", u)) })
                            }
                            tab?.let { t -> DropdownMenuItem(text = { Text(if (t.desktop) "Request mobile website" else "Request desktop website") }, onClick = { more = false; browser.toggleDesktop(t) }) }
                            DropdownMenuItem(text = { Text("Block ads and trackers") }, trailingIcon = { Checkbox(browser.blocksTrackers, null) },
                                onClick = { browser.setBlocking(!browser.blocksTrackers) })
                            HorizontalDivider()
                            DropdownMenuItem(text = { Text("Open site…") }, onClick = { more = false; sites = true })
                            tab?.let { t -> DropdownMenuItem(text = { Text("Close tab") }, onClick = { more = false; browser.close(t) }) }
                        }
                        DropdownMenu(expanded = sites, onDismissRequest = { sites = false }) {
                            app.explore.browserSources.forEach { s -> DropdownMenuItem(text = { Text(s.name) }, onClick = { sites = false; browser.open(context, s, app.explore.browseUrl(s)) }) }
                        }
                    }
                }
                Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { tab?.webView?.goBack() }, enabled = tab?.canBack == true) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") }
                    IconButton(onClick = { tab?.webView?.goForward() }, enabled = tab?.canForward == true) { Icon(Icons.AutoMirrored.Outlined.ArrowForward, "Forward") }
                    IconButton(onClick = { tab?.let { if (it.loading) it.webView.stopLoading() else it.webView.reload() } }) {
                        Icon(if (tab?.loading == true) Icons.Outlined.Close else Icons.Outlined.Refresh, if (tab?.loading == true) "Stop loading" else "Reload")
                    }
                    if (browser.tabs.size > 1) Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        browser.tabs.forEach { t ->
                            InputChip(selected = t.id == browser.selectedId, onClick = { browser.select(t) }, label = { Text(t.source.name, maxLines = 1) },
                                trailingIcon = { Icon(Icons.Outlined.Close, "Close ${t.source.name}", Modifier.clickable { browser.close(t) }) })
                        }
                    }
                }
                if (tab?.loading == true) LinearProgressIndicator(progress = { maxOf(0.05f, tab.progress) }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            tab?.let { t ->
                androidx.compose.runtime.key(t.id) {
                    AndroidView(factory = { (t.webView.parent as? ViewGroup)?.removeView(t.webView); t.webView }, modifier = Modifier.fillMaxSize())
                }
            }
            browser.note?.let { n ->
                Surface(Modifier.align(Alignment.BottomCenter).padding(16.dp), shape = RoundedCornerShape(14.dp),
                    color = MaterialTheme.colorScheme.inverseSurface) {
                    Text(n, color = MaterialTheme.colorScheme.inverseOnSurface, modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp))
                }
            }
        }
    }
}
