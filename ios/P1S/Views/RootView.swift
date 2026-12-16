import SwiftUI

struct RootView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        Group {
            if model.isConfigured {
                NavigationSplitView {
                    List(Router.Section.allCases, selection: $router.section) { section in
                        NavigationLink(value: section) {
                            Label {
                                Text(section.title)
                            } icon: {
                                Image(systemName: section.icon)
                                    .symbolEffect(.bounce, value: router.section == section)
                            }
                        }
                    }
                    .sensoryFeedback(.selection, trigger: router.section)
                    .navigationTitle(model.settings?.name.isEmpty == false ? model.settings!.name : "P1S")
                    .safeAreaInset(edge: .bottom) { ConnectionFooter().padding() }
                } detail: {
                    NavigationStack {
                        detail(for: router.section ?? .dashboard)
                            .id(router.section)
                            .transition(.blurReplace)
                    }
                    .animation(.dsSpring, value: router.section)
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
        case .settings: SetupView(isFirstRun: false)
        }
    }
}

/// Connection state at the bottom of the sidebar, with the fix for each failure.
struct ConnectionFooter: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                PulsingDot(color: color, active: isLive, size: 9)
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
        .padding(14)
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
                        .symbolEffect(.bounce, value: banner.id)
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassSurface(in: Capsule(), tint: banner.isError ? Color.red.opacity(0.3) : nil, interactive: true)
                .padding(.top, 8)
                .padding(.horizontal)
                .id(banner.id)
                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .scale(scale: 0.8)).combined(with: .opacity),
                                        removal: .opacity.combined(with: .scale(scale: 0.95))))
                .onTapGesture { model.banner = nil }
                .accessibilityAddTraits(.isStaticText)
                .sensoryFeedback(banner.isError ? .error : .success, trigger: banner.id)
            }
        }
        .animation(.dsPop, value: model.banner?.id)
    }
}
