import SwiftUI
import WebKit

/// The app's own browser, full screen: tabs for the sites that are open, an
/// address bar that also searches the site, and the usual Safari controls.
/// Model files the person downloads go straight to the printer.
struct SiteBrowserView: View {
    @Bindable var browser: SiteBrowser
    @Environment(ExploreModel.self) private var explore
    @FocusState private var addressFocused: Bool
    @State private var address = ""

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if browser.tabs.count > 1 { tabStrip }
            Divider()
            WebContainer(webView: browser.selected?.webView)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .bottom) { noteView }
                .animation(.dsSpring, value: browser.note)
        }
        .background(Color(uiColor: .systemBackground))
        .background { shortcuts }
        .onChange(of: browser.selectedID) { _, _ in addressFocused = false }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 18) {
            Button("Done") { browser.isPresented = false }
                .fontWeight(.semibold)
            Button { browser.selected?.webView.goBack() } label: {
                Image(systemName: "chevron.backward")
            }
            .disabled(!(browser.selected?.canGoBack ?? false))
            .accessibilityLabel("Back")
            Button { browser.selected?.webView.goForward() } label: {
                Image(systemName: "chevron.forward")
            }
            .disabled(!(browser.selected?.canGoForward ?? false))
            .accessibilityLabel("Forward")

            Spacer(minLength: 8)
            addressField.frame(maxWidth: 620)
            Spacer(minLength: 8)

            if let tab = browser.selected, !tab.modelLinks.isEmpty {
                filesMenu(tab)
            }
            if let tab = browser.selected {
                Button { tab.reloadOrStop() } label: {
                    Image(systemName: tab.isLoading ? "xmark" : "arrow.clockwise")
                }
                .accessibilityLabel(tab.isLoading ? "Stop loading" : "Reload")
                if let url = tab.url {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share")
                }
            }
            moreMenu
        }
        .font(.system(size: 17, weight: .regular))
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var addressField: some View {
        let tab = browser.selected
        return ZStack {
            TextField(tab.map { "Search \($0.source.name) or enter an address" } ?? "Address", text: $address)
                .focused($addressFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.webSearch)
                .submitLabel(.go)
                .onSubmit {
                    tab?.go(address)
                    addressFocused = false
                }
                .padding(.leading, 12)
                .padding(.trailing, 30)
                .opacity(addressFocused ? 1 : 0)
                .accessibilityHidden(!addressFocused)
            if addressFocused {
                if !address.isEmpty {
                    HStack {
                        Spacer()
                        Button { address = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear")
                        .padding(.trailing, 8)
                    }
                }
            } else {
                // The host alone, as Safari shows it until the field is tapped.
                HStack(spacing: 5) {
                    if tab?.isSecure == true {
                        Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(tab?.host ?? "")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { beginEditing() }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Address, \(tab?.host ?? "")")
            }
        }
        .frame(height: 36)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .bottom) { progressLine(tab) }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private func progressLine(_ tab: BrowserTab?) -> some View {
        if let tab, tab.isLoading, !addressFocused {
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: geo.size.width * max(0.05, tab.progress), height: 2)
                    .animation(.easeOut(duration: 0.2), value: tab.progress)
            }
            .frame(height: 2)
            .transition(.opacity)
        }
    }

    private func beginEditing() {
        address = browser.selected?.url?.absoluteString ?? ""
        addressFocused = true
    }

    /// Every model file linked on the page; one tap downloads and prints.
    private func filesMenu(_ tab: BrowserTab) -> some View {
        Menu {
            Section("Files on this page") {
                ForEach(tab.modelLinks) { link in
                    Button(link.name, systemImage: "arrow.down.circle") { tab.download(link) }
                }
            }
        } label: {
            Label("Files \(tab.modelLinks.count)", systemImage: "arrow.down.circle")
                .labelStyle(.titleAndIcon)
                .font(.subheadline.weight(.semibold))
        }
        .disabled(browser.downloading)
        .accessibilityLabel("\(tab.modelLinks.count) model files on this page")
    }

    private var moreMenu: some View {
        Menu {
            if let tab = browser.selected {
                if let url = tab.url {
                    Button("Open in Safari", systemImage: "safari") { UIApplication.shared.open(url) }
                    Button("Copy link", systemImage: "doc.on.doc") { UIPasteboard.general.url = url }
                }
                Button(tab.contentMode == .desktop ? "Request mobile website" : "Request desktop website",
                       systemImage: tab.contentMode == .desktop ? "iphone" : "desktopcomputer") {
                    tab.toggleDesktop()
                }
            }
            Toggle(isOn: $browser.blocksTrackers) {
                Label("Block ads and trackers", systemImage: "hand.raised")
            }
            Divider()
            Menu("Open site", systemImage: "plus") { siteButtons }
            if let tab = browser.selected {
                Button("Close tab", systemImage: "xmark", role: .destructive) { browser.close(tab) }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("More")
    }

    @ViewBuilder
    private var siteButtons: some View {
        ForEach(explore.browserSources, id: \.id) { source in
            Button(source.name) { explore.browse(source) }
        }
    }

    // MARK: Tabs

    private var tabStrip: some View {
        HStack(spacing: 6) {
            ForEach(browser.tabs) { tab in
                TabButton(tab: tab, selected: tab.id == browser.selectedID,
                          select: { browser.select(tab) }, close: { browser.close(tab) })
            }
            Menu { siteButtons } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 30)
            }
            .disabled(browser.tabs.count >= SiteBrowser.maxTabs)
            .accessibilityLabel("Open another site")
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .background(.bar)
    }

    // MARK: Notes and keys

    @ViewBuilder
    private var noteView: some View {
        if let note = browser.note {
            Label {
                Text(note)
            } icon: {
                if browser.downloading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.down.circle")
                }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassSurface(in: Capsule())
            .padding(.bottom, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// Safari's keys with a keyboard attached.
    private var shortcuts: some View {
        Group {
            Button("Address") { beginEditing() }.keyboardShortcut("l", modifiers: .command)
            Button("Reload") { browser.selected?.webView.reload() }.keyboardShortcut("r", modifiers: .command)
            Button("Back") { browser.selected?.webView.goBack() }.keyboardShortcut("[", modifiers: .command)
            Button("Forward") { browser.selected?.webView.goForward() }.keyboardShortcut("]", modifiers: .command)
            Button("Close tab") {
                if let tab = browser.selected { browser.close(tab) }
            }
            .keyboardShortcut("w", modifiers: .command)
            Button("Close browser") {
                // Escape first leaves the address field, as in Safari.
                if addressFocused { addressFocused = false } else { browser.isPresented = false }
            }
            .keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// One tab in the strip under the toolbar.
private struct TabButton: View {
    let tab: BrowserTab
    let selected: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .opacity(selected ? 1 : 0)
            .allowsHitTesting(selected)
            .accessibilityLabel("Close \(tab.source.name)")
            Text(tab.displayTitle)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            if tab.isLoading {
                ProgressView().controlSize(.mini)
            } else {
                Color.clear.frame(width: 20, height: 20)
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 30)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(uiColor: .tertiarySystemFill))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Shows the selected tab's web view. Switching tabs swaps the view in place,
/// so a tab's page, scroll position and sign-in stay as they were.
private struct WebContainer: UIViewRepresentable {
    let webView: WKWebView?

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .systemBackground
        return view
    }

    func updateUIView(_ container: UIView, context: Context) {
        guard container.subviews.first !== webView else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        guard let webView else { return }
        webView.frame = container.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(webView)
    }
}
