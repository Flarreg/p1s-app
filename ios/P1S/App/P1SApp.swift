import SwiftUI

@main
struct P1SApp: App {
    @State private var model = PrinterModel()
    @State private var router = Router()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(router)
                .onOpenURL { url in
                    // A .3mf shared from Files or another app.
                    guard url.pathExtension.lowercased() == "3mf" else { return }
                    router.incomingFile = url
                    router.section = .print
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await model.refresh() }
            case .background:
                model.stopCamera()
            default:
                break
            }
        }
    }
}

/// Which screen is showing, and a file waiting to be printed.
@MainActor
@Observable
final class Router {
    var section: Section? = .dashboard
    var incomingFile: URL?

    enum Section: String, CaseIterable, Identifiable {
        case dashboard, camera, print, files, controls, settings
        var id: String { rawValue }

        var title: String {
            switch self {
            case .dashboard: "Dashboard"
            case .camera: "Camera"
            case .print: "Print a file"
            case .files: "SD card"
            case .controls: "Controls"
            case .settings: "Printer"
            }
        }

        var icon: String {
            switch self {
            case .dashboard: "gauge.with.dots.needle.67percent"
            case .camera: "video"
            case .print: "printer"
            case .files: "sdcard"
            case .controls: "slider.horizontal.3"
            case .settings: "gearshape"
            }
        }
    }
}
