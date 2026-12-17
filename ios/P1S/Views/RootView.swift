import SwiftUI

struct RootView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(LibraryModel.self) private var library
    @AppStorage(PrefKey.theme) private var theme = AppTheme.system
    @AppStorage(PrefKey.accent) private var accent = AccentChoice.blue
    @AppStorage(PrefKey.keepAwake) private var keepAwake = KeepAwake.whilePrinting
    @AppStorage(PrefKey.sidebarOrder) private var sidebarOrder = ""
    @AppStorage(PrefKey.sidebarHidden) private var sidebarHidden = ""

    private var sections: [Router.Section] {
        Router.Section.visible(order: sidebarOrder, hidden: sidebarHidden)
    }

    /// Keep the screen on while printing, or always, as chosen in Settings.
    private var screenStaysOn: Bool {
        switch keepAwake {
        case .never: false
        case .always: true
        case .whilePrinting: model.status?.jobActive ?? false
        }
    }

    var body: some View {
        @Bindable var router = router
        Group {
            if model.isConfigured {
                NavigationSplitView {
                    List(sections, selection: $router.section) { section in
                        NavigationLink(value: section) {
                            Label {
                                Text(section.title)
                            } icon: {
                                Image(systemName: section.icon)
                            }
                        }
                        .badge(badge(for: section))
                    }
                    .dsHaptic(.selection, trigger: router.section)
                    .navigationTitle(model.settings?.name.isEmpty == false ? model.settings!.name : "P1S")
                    .safeAreaInset(edge: .bottom) { ConnectionFooter().padding() }
                } detail: {
                    NavigationStack {
                        detail(for: router.section ?? .dashboard)
                            .id(router.section)
                    }
                }
            } else {
                NavigationStack {
                    SetupView(isFirstRun: true)
                }
                .transition(.opacity)
            }
        }
        .animation(.dsSpring, value: model.isConfigured)
        .overlay(alignment: .top) { BannerView() }
        .tint(accent.color)
        .preferredColorScheme(theme.colorScheme)
        .onChange(of: screenStaysOn, initial: true) { _, on in
            UIApplication.shared.isIdleTimerDisabled = on
        }
        .onChange(of: sections) { _, now in
            // A section hidden in Settings can't stay on screen.
            if let current = router.section, !now.contains(current) { router.section = .settings }
        }
    }

    /// Live counts beside sidebar items: print progress, and prints waiting.
    private func badge(for section: Router.Section) -> Text? {
        switch section {
        case .dashboard:
            guard let s = model.status, s.jobActive, let percent = s.percent else { return nil }
            return Text("\(percent)%").monospacedDigit()
        case .queue:
            let waiting = library.queue.filter { $0.state == .waiting }.count
            return waiting > 0 ? Text("\(waiting)") : nil
        default:
            return nil
        }
    }

    @ViewBuilder
    private func detail(for section: Router.Section) -> some View {
        switch section {
        case .dashboard: DashboardView()
        case .camera: CameraView()
        case .print: PrintView()
        case .explore: ExploreView()
        case .library: LibraryView()
        case .queue: QueueView()
        case .files: FilesView()
        case .controls: ControlsView()
        case .settings: SettingsView()
        }
    }
}

/// Connection state at the bottom of the sidebar, with the fix for each failure.
struct ConnectionFooter: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                PulsingDot(color: color, size: 9)
                Text(Format.connection(model.connection))
                    .font(.subheadline.weight(.medium))
                    .contentTransition(.interpolate)
            }
            switch model.connection {
            case .wrongAccessCode:
                Text("Check the access code on the printer screen under Settings › WLAN. It can change after a firmware update.")
                    .font(.caption).foregroundStyle(.secondary)
            case .certificateChanged:
                Text("The printer presented a different security certificate. If you reset or replaced it, trust it again.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Trust the printer again") { model.forgetCertificate() }
                    .font(.caption.weight(.semibold))
            case .reconnecting(let reason, _):
                Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            case .connected:
                // A link can look open while the printer has gone quiet.
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    if let age = model.secondsSinceUpdate(), age >= 20 {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("No update for \(age) s. The status may be out of date.")
                                .font(.caption).foregroundStyle(.orange)
                            Button("Check now") { model.wake() }.font(.caption.weight(.semibold))
                        }
                    }
                }
            case .closed:
                Button("Connect") { model.reconnect() }.font(.caption.weight(.semibold))
            default:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassSurface(in: DS.tile, tint: isLive ? nil : color.opacity(0.25))
        .animation(.dsSpring, value: Format.connection(model.connection))
    }

    /// Connected or trying to connect: the dot pulses.
    private var isLive: Bool {
        switch model.connection {
        case .connected, .connecting, .reconnecting: true
        default: false
        }
    }

    private var color: Color {
        switch model.connection {
        case .connected: .green
        case .connecting, .reconnecting: .orange
        case .wrongAccessCode, .certificateChanged: .red
        case .closed: .gray
        }
    }
}

struct BannerView: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        ZStack {
            if let banner = model.banner {
                Label {
                    Text(banner.text).lineLimit(3)
                } icon: {
                    Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(banner.isError ? Color.red : Color.green)
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16).padding(.vertical, 12)
                .glassSurface(in: Capsule(), tint: banner.isError ? Color.red.opacity(0.3) : nil, interactive: true)
                .padding(.top, 8)
                .padding(.horizontal)
                .id(banner.id)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { model.banner = nil }
                .accessibilityAddTraits(.isStaticText)
                .dsHaptic(banner.isError ? .error : .success, trigger: banner.id)
            }
        }
        .animation(.dsPop, value: model.banner?.id)
    }
}
