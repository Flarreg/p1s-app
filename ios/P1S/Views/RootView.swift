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
                            Label(section.title, systemImage: section.icon)
                        }
                    }
                    .navigationTitle(model.settings?.name.isEmpty == false ? model.settings!.name : "P1S")
                    .safeAreaInset(edge: .bottom) { ConnectionFooter().padding() }
                } detail: {
                    NavigationStack {
                        detail(for: router.section ?? .dashboard)
                    }
                }
            } else {
                NavigationStack {
                    SetupView(isFirstRun: true)
                }
            }
        }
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
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 10, height: 10)
                Text(Format.connection(model.connection)).font(.subheadline.weight(.medium))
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
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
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
        if let banner = model.banner {
            Label(banner.text, systemImage: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(banner.isError ? Color.white : Color.primary)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(banner.isError ? AnyShapeStyle(Color.red.gradient) : AnyShapeStyle(.regularMaterial),
                            in: Capsule())
                .shadow(radius: 8, y: 4)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { model.banner = nil }
                .id(banner.id)
                .animation(.spring, value: banner.id)
        }
    }
}
