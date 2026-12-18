import SwiftUI
import WebKit

/// A model site in an in-app browser.
///
/// The person browses and signs in on the site's own pages as they would in
/// Safari; the app never sees or stores their password. When they tap the
/// site's Download button and the file is a model (3MF, STL, OBJ, STEP or a
/// ZIP of them), the browser hands the file to `onDownload` instead of saving it.
struct SiteBrowserView: View {
    let source: ExploreSource
    let start: URL
    let onDownload: (Data, String, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var state = BrowserState()

    // Written out because a private @State with a default value makes the
    // synthesized memberwise initializer private, and ExploreView calls this.
    init(source: ExploreSource, start: URL, onDownload: @escaping (Data, String, String?) -> Void) {
        self.source = source
        self.start = start
        self.onDownload = onDownload
    }

    var body: some View {
        NavigationStack {
            WebView(start: start, state: state, onDownload: onDownload)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .bottom) {
                    if let note = state.note {
                        Label {
                            Text(note)
                        } icon: {
                            if state.downloading {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "checkmark.circle")
                            }
                        }
                        .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .glassSurface(in: Capsule())
                            .padding()
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.dsSpring, value: state.note)
                .navigationTitle(source.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button { state.webView?.goBack() } label: { Image(systemName: "chevron.backward") }
                            .disabled(!state.canGoBack)
                        Button { state.webView?.goForward() } label: { Image(systemName: "chevron.forward") }
                            .disabled(!state.canGoForward)
                        Spacer()
                        if state.downloading { ProgressView().transition(.opacity) }
                        Spacer()
                        Text("Tap the site's Download button to print")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
        }
    }
}

@MainActor
@Observable
final class BrowserState {
    weak var webView: WKWebView?
    var canGoBack = false
    var canGoForward = false
    var downloading = false
    var note: String?
}

private struct WebView: UIViewRepresentable {
    let start: URL
    let state: BrowserState
    let onDownload: (Data, String, String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(state: state, onDownload: onDownload) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Keep the person's sign-ins between visits, as Safari would.
        config.websiteDataStore = .default()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        state.webView = view
        view.load(URLRequest(url: start))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKDownloadDelegate {
        private let state: BrowserState
        private let onDownload: (Data, String, String?) -> Void
        private struct Pending {
            var url: URL?
            var name = ""
            let page: String?
        }
        private var files: [ObjectIdentifier: Pending] = [:]
        /// Same limit as the Rust side (`MAX_DOWNLOAD`, 500 MB).
        static let maxBytes: Int64 = 500 * 1024 * 1024

        init(state: BrowserState, onDownload: @escaping (Data, String, String?) -> Void) {
            self.state = state
            self.onDownload = onDownload
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            // A note about an earlier download stops applying once the person moves on.
            if !state.downloading { state.note = nil }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            state.canGoBack = webView.canGoBack
            state.canGoForward = webView.canGoForward
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // <a download> links and blob: downloads.
            if action.shouldPerformDownload { return .download }
            // Only web pages; let iOS open mailto:, app links and so on.
            guard let scheme = action.request.url?.scheme?.lowercased(),
                  ["https", "http", "blob", "data", "about"].contains(scheme) else { return .cancel }
            return .allow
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
                state.note = "That file isn't a model this app can print"
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            start(download, page: webView.url)
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            start(download, page: webView.url)
        }

        private func start(_ download: WKDownload, page: URL?) {
            download.delegate = self
            state.downloading = true
            state.note = "Downloading…"
            files[ObjectIdentifier(download)] = Pending(page: page?.absoluteString)
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                      suggestedFilename: String) async -> URL? {
            let name = suggestedFilename.isEmpty ? "model" : suggestedFilename
            guard exploreIsModelDownload(fileName: name, mimeType: response.mimeType) else {
                files[ObjectIdentifier(download)] = nil
                state.downloading = !files.isEmpty
                state.note = "\(name) isn't a model this app can print"
                return nil
            }
            if response.expectedContentLength > Self.maxBytes {
                files[ObjectIdentifier(download)] = nil
                state.downloading = !files.isEmpty
                state.note = "\(name) is too big to print from the iPad"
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
            // Two downloads can run at once; the spinner stays for the other.
            let file = files.removeValue(forKey: ObjectIdentifier(download))
            state.downloading = !files.isEmpty
            guard let file, let url = file.url else { return }
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            // The server may not have sent a length; check what actually arrived.
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard Int64(size) <= Self.maxBytes else {
                state.note = "\(file.name) is too big to print from the iPad"
                return
            }
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                state.note = "Couldn't read the download"
                return
            }
            state.note = nil
            onDownload(data, file.name, file.page)
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            let url = files.removeValue(forKey: ObjectIdentifier(download))?.url
            state.downloading = !files.isEmpty
            if let url {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
            state.note = "Download failed: \(error.localizedDescription)"
        }
    }
}
