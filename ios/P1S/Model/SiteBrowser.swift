import Foundation
import Observation
import UIKit
import WebKit

/// The app's own web browser for model sites.
///
/// Each site opened stays open as a tab, with its page kept alive, so going
/// back to a site is instant instead of loading it again. Up to
/// `maxTabs` stay open; opening another closes the one used longest ago.
///
/// The person browses and signs in on the site's own pages, as in Safari.
/// The app never sees or stores their password. When they tap the site's
/// Download button and the file is a model (3MF, STL, OBJ, STEP or a ZIP of
/// them), the browser hands it to `onDownload` instead of saving it.
@MainActor
@Observable
final class SiteBrowser {
    private(set) var tabs: [BrowserTab] = []
    var selectedID: UUID?
    /// The full-screen browser is showing.
    var isPresented = false
    /// A short line over the page, like "Downloading…".
    private(set) var note: String?
    /// A download is in progress, in any tab.
    private(set) var downloading = false

    /// Called with the file, its name and the page it came from.
    @ObservationIgnored var onDownload: ((Data, String, String?) -> Void)?

    /// Four tabs keep memory in check on an iPad with 4 GB.
    static let maxTabs = 4

    @ObservationIgnored private var spare: WKWebView?
    @ObservationIgnored private var noteTask: Task<Void, Never>?
    @ObservationIgnored private var memoryObserver: NSObjectProtocol?

    var selected: BrowserTab? { tabs.first { $0.id == selectedID } }

    init() {
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.trimForMemory() }
        }
    }

    // MARK: Opening and closing

    /// Show a site. A tab already open for it comes back as it was, unless
    /// `url` asks for a different page, such as a new search.
    func open(_ source: ExploreSource, url: URL) {
        if let tab = tabs.first(where: { $0.source.id == source.id }) {
            if tab.openedURL != url {
                tab.openedURL = url
                tab.webView.load(URLRequest(url: url))
            }
            select(tab)
        } else {
            if tabs.count >= Self.maxTabs, let oldest = tabs.filter({ $0.id != selectedID }).min(by: { $0.lastUsed < $1.lastUsed }) {
                close(oldest)
            }
            let tab = BrowserTab(source: source, url: url, webView: makeWebView(), browser: self)
            if Self.blocker == nil, blocksTrackers {
                // The first site can open before the rules are ready; they
                // apply from its next page.
                Task {
                    if let list = await Self.loadBlocker() {
                        tab.webView.configuration.userContentController.add(list)
                    }
                }
            }
            tabs.append(tab)
            select(tab)
            flash("Tap the site's Download button to print", seconds: 4)
        }
        isPresented = true
    }

    func select(_ tab: BrowserTab) {
        tab.lastUsed = .now
        selectedID = tab.id
    }

    func close(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tab.tearDown()
        tabs.remove(at: index)
        if selectedID == tab.id {
            if let next = tabs.max(by: { $0.lastUsed < $1.lastUsed }) {
                select(next)
            } else {
                selectedID = nil
                isPresented = false
            }
        }
    }

    /// Start the web processes before the first site is opened, so the
    /// first page appears sooner. Cheap to call more than once.
    func prewarm() {
        guard spare == nil else { return }
        let view = WKWebView(frame: .zero, configuration: Self.configuration())
        view.loadHTMLString("", baseURL: nil)
        spare = view
        Task { await Self.loadBlocker() }
    }

    private func makeWebView() -> WKWebView {
        if let spare {
            self.spare = nil
            return spare
        }
        return WKWebView(frame: .zero, configuration: Self.configuration())
    }

    /// Low memory: close every tab but the one in view.
    private func trimForMemory() {
        spare = nil
        for tab in tabs where tab.id != selectedID { close(tab) }
    }

    // MARK: Notes and downloads

    func flash(_ text: String, seconds: Double = 3) {
        noteTask?.cancel()
        note = text
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, !self.downloading else { return }
            self.note = nil
        }
    }

    func clearNote() {
        guard !downloading else { return }
        noteTask?.cancel()
        note = nil
    }

    fileprivate func downloadStarted() {
        noteTask?.cancel()
        downloading = true
        note = "Downloading…"
    }

    fileprivate func downloadEnded(_ message: String?) {
        downloading = tabs.contains { $0.delegate.hasDownloads }
        if let message { flash(message, seconds: 4) } else if !downloading { note = nil }
    }

    fileprivate func delivered(_ data: Data, name: String, page: String?) {
        downloading = tabs.contains { $0.delegate.hasDownloads }
        note = nil
        isPresented = false
        onDownload?(data, name, page)
    }

    // MARK: Ads and trackers

    /// Ads and trackers are blocked unless turned off in the browser's menu.
    var blocksTrackers: Bool {
        get {
            access(keyPath: \.blocksTrackers)
            return UserDefaults.standard.object(forKey: PrefKey.browserBlockTrackers) as? Bool ?? true
        }
        set {
            withMutation(keyPath: \.blocksTrackers) {
                UserDefaults.standard.set(newValue, forKey: PrefKey.browserBlockTrackers)
            }
            Task {
                let list = await Self.loadBlocker()
                for tab in self.tabs {
                    let controller = tab.webView.configuration.userContentController
                    if let list {
                        if newValue { controller.add(list) } else { controller.remove(list) }
                    }
                    tab.webView.reload()
                }
            }
        }
    }

    private static var blocker: WKContentRuleList?

    /// Third-party ad and tracking hosts. Model sites are heavy with them,
    /// and skipping them is most of the speed-up on an A14.
    static let blockedHosts = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "google-analytics.com",
        "googletagservices.com", "adservice.google.com", "amazon-adsystem.com", "adnxs.com",
        "pubmatic.com", "rubiconproject.com", "openx.net", "criteo.com", "criteo.net", "taboola.com",
        "outbrain.com", "scorecardresearch.com", "quantserve.com", "moatads.com", "adsafeprotected.com",
        "doubleverify.com", "casalemedia.com", "indexww.com", "sharethrough.com", "teads.tv",
        "hotjar.com", "clarity.ms", "facebook.net", "connect.facebook.net", "ads-twitter.com",
        "tiktok.com", "snapchat.com", "bing.com", "yandex.ru", "mixpanel.com", "segment.io",
        "fullstory.com", "mouseflow.com", "crazyegg.com", "newrelic.com", "nr-data.net",
    ]

    /// The rule list, compiled once and kept by WebKit between launches.
    @discardableResult
    static func loadBlocker() async -> WKContentRuleList? {
        if let blocker { return blocker }
        let id = "p1s-blocker-v1"
        guard let store = WKContentRuleListStore.default() else { return nil }
        if let found = await lookUp(id, in: store) {
            blocker = found
            return found
        }
        let rules = blockedHosts.map { host -> [String: Any] in
            let escaped = host.replacingOccurrences(of: ".", with: "\\.")
            return [
                "trigger": [
                    "url-filter": "^https?://([^/:]+\\.)?\(escaped)[/:]",
                    "load-type": ["third-party"],
                ],
                "action": ["type": "block"],
            ]
        }
        guard let json = try? JSONSerialization.data(withJSONObject: rules),
              let text = String(data: json, encoding: .utf8),
              let list = await compile(text, id: id, in: store)
        else { return nil }
        blocker = list
        return list
    }

    private static func lookUp(_ id: String, in store: WKContentRuleListStore) async -> WKContentRuleList? {
        await withCheckedContinuation { done in
            store.lookUpContentRuleList(forIdentifier: id) { list, _ in done.resume(returning: list) }
        }
    }

    private static func compile(_ json: String, id: String, in store: WKContentRuleListStore) async -> WKContentRuleList? {
        await withCheckedContinuation { done in
            store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { list, _ in
                done.resume(returning: list)
            }
        }
    }

    private static func configuration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        // Keep the person's sign-ins between visits, as Safari would.
        config.websiteDataStore = .default()
        // Videos wait for a tap: autoplaying clips are the heaviest thing on
        // most model pages.
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsInlineMediaPlayback = true
        config.dataDetectorTypes = []
        if let blocker, UserDefaults.standard.object(forKey: PrefKey.browserBlockTrackers) as? Bool ?? true {
            config.userContentController.add(blocker)
        }
        return config
    }
}

/// One open site.
@MainActor
@Observable
final class BrowserTab: Identifiable {
    let id = UUID()
    let source: ExploreSource
    let webView: WKWebView
    var openedURL: URL
    var lastUsed = Date.now

    private(set) var title = ""
    private(set) var url: URL?
    private(set) var progress = 0.0
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    /// Desktop or mobile layout; the site's own choice by default.
    var contentMode: WKWebpagePreferences.ContentMode = .recommended

    @ObservationIgnored fileprivate let delegate: TabDelegate
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init(source: ExploreSource, url: URL, webView: WKWebView, browser: SiteBrowser) {
        self.source = source
        self.webView = webView
        self.openedURL = url
        delegate = TabDelegate(browser: browser)
        delegate.tab = self
        webView.navigationDelegate = delegate
        webView.uiDelegate = delegate
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true
        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak webView] _ in webView?.reload() }, for: .valueChanged)
        webView.scrollView.refreshControl = refresh
        observe()
        webView.load(URLRequest(url: url))
    }

    /// The address to show: the host, without "www.".
    var host: String {
        let h = url?.host() ?? openedURL.host() ?? source.name
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    var isSecure: Bool { (url ?? openedURL).scheme == "https" }

    var displayTitle: String { title.isEmpty ? source.name : title }

    func reloadOrStop() {
        if isLoading {
            webView.stopLoading()
        } else {
            webView.reload()
        }
    }

    func toggleDesktop() {
        contentMode = contentMode == .desktop ? .mobile : .desktop
        webView.reload()
    }

    /// Go to what was typed: an address, or else a search on this site.
    func go(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var target: URL?
        if t.contains("."), !t.contains(" ") {
            target = URL(string: t.contains("://") ? t : "https://\(t)")
        }
        if target == nil, let search = exploreBrowseUrl(sourceId: source.id, query: t) {
            target = URL(string: search)
        }
        guard let target, ["https", "http"].contains(target.scheme?.lowercased() ?? "") else { return }
        webView.load(URLRequest(url: target))
    }

    fileprivate func tearDown() {
        observations.removeAll()
        webView.stopLoading()
        delegate.cancelAll()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
    }

    private func observe() {
        // WebKit reports these on the main thread.
        observations = [
            webView.observe(\.estimatedProgress) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.progress = view.estimatedProgress }
            },
            webView.observe(\.isLoading) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    self?.isLoading = view.isLoading
                    if !view.isLoading { view.scrollView.refreshControl?.endRefreshing() }
                }
            },
            webView.observe(\.title) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.title = view.title ?? "" }
            },
            webView.observe(\.url) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.url = view.url }
            },
            webView.observe(\.canGoBack) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoBack = view.canGoBack }
            },
            webView.observe(\.canGoForward) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoForward = view.canGoForward }
            },
        ]
    }
}

/// Navigation and downloads for one tab.
@MainActor
private final class TabDelegate: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private weak var browser: SiteBrowser?
    weak var tab: BrowserTab?

    private struct Pending {
        var url: URL?
        var name = ""
        let page: String?
    }
    private var files: [ObjectIdentifier: Pending] = [:]
    private var downloads: [WKDownload] = []
    /// Same limit as the Rust side (`MAX_DOWNLOAD`, 500 MB).
    static let maxBytes: Int64 = 500 * 1024 * 1024

    var hasDownloads: Bool { !files.isEmpty }

    init(browser: SiteBrowser) {
        self.browser = browser
    }

    func cancelAll() {
        for d in downloads { d.cancel(nil) }
        downloads.removeAll()
        for file in files.values {
            if let url = file.url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        }
        files.removeAll()
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        // A note about an earlier download stops applying once the person moves on.
        browser?.clearNote()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.preferredContentMode = tab?.contentMode ?? .recommended
        // <a download> links and blob: downloads.
        if action.shouldPerformDownload { return (.download, preferences) }
        // Only web pages; let iOS open mailto:, app links and so on.
        guard let scheme = action.request.url?.scheme?.lowercased(),
              ["https", "http", "blob", "data", "about"].contains(scheme) else { return (.cancel, preferences) }
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let http = response.response as? HTTPURLResponse
        let disposition = http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        let name = response.response.suggestedFilename ?? response.response.url?.lastPathComponent ?? ""
        let isModel = exploreIsModelDownload(fileName: name, mimeType: response.response.mimeType)
        if isModel && (disposition.hasPrefix("attachment") || !response.canShowMIMEType) {
            return .download
        }
        if !response.canShowMIMEType {
            if response.isForMainFrame { browser?.flash("That file isn't a model this app can print") }
            return .cancel
        }
        return .allow
    }

    /// The page's process was ended (often by iOS for memory): load it again
    /// rather than leave a blank page.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    /// Links that open a new window (target="_blank") open in this tab.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        start(download, page: webView.url)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        start(download, page: webView.url)
    }

    // MARK: Downloads

    private func start(_ download: WKDownload, page: URL?) {
        download.delegate = self
        downloads.append(download)
        files[ObjectIdentifier(download)] = Pending(page: page?.absoluteString)
        browser?.downloadStarted()
    }

    private func forget(_ download: WKDownload) -> Pending? {
        downloads.removeAll { $0 === download }
        return files.removeValue(forKey: ObjectIdentifier(download))
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        let name = suggestedFilename.isEmpty ? "model" : suggestedFilename
        guard exploreIsModelDownload(fileName: name, mimeType: response.mimeType) else {
            _ = forget(download)
            browser?.downloadEnded("\(name) isn't a model this app can print")
            return nil
        }
        if response.expectedContentLength > Self.maxBytes {
            _ = forget(download)
            browser?.downloadEnded("\(name) is too big to print from the iPad")
            return nil
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("explore-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Only the last part of the name, and never "/", "." or "..".
        let last = (name as NSString).lastPathComponent
        let safe = ["", "/", ".", ".."].contains(last) ? "model" : last
        let url = folder.appendingPathComponent(safe)
        files[ObjectIdentifier(download), default: Pending(page: nil)].url = url
        files[ObjectIdentifier(download), default: Pending(page: nil)].name = name
        return url
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = forget(download), let url = file.url else {
            browser?.downloadEnded(nil)
            return
        }
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        // The server may not have sent a length; check what actually arrived.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard Int64(size) <= Self.maxBytes else {
            browser?.downloadEnded("\(file.name) is too big to print from the iPad")
            return
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            browser?.downloadEnded("Couldn't read the download")
            return
        }
        browser?.delivered(data, name: file.name, page: file.page)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let url = forget(download)?.url {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        browser?.downloadEnded("Download failed: \(error.localizedDescription)")
    }
}
