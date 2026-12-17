import SwiftUI

@main
struct P1SApp: App {
    @State private var model: PrinterModel
    @State private var library: LibraryModel
    @State private var explore: ExploreModel
    @State private var router = Router()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let printer = PrinterModel()
        _model = State(initialValue: printer)
        let library = LibraryModel(printer: printer)
        _library = State(initialValue: library)
        _explore = State(initialValue: ExploreModel(printer: printer, library: library))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(library)
                .environment(explore)
                .environment(router)
                .onOpenURL { url in
                    // A model file shared from Files or another app.
                    guard url.isFileURL else { return }
                    do {
                        ModelFiles.open(try ModelFiles.read(url), name: url.lastPathComponent, router: router)
                    } catch {
                        model.show(text: "Couldn't read \(url.lastPathComponent)", isError: true)
                    }
                }
        }
        .commands {
            CommandMenu("Printer") {
                Button("Refresh status") { Task { await model.refresh() } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!model.isConnected)
                Button(model.status?.chamberLight == true ? "Turn light off" : "Turn light on") {
                    let next = !(model.status?.chamberLight ?? false)
                    model.perform("Light") { try await $0.setLight(on: next) }
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(!model.isConnected || model.status?.chamberLight == nil)
                Divider()
                if model.status?.state == .paused {
                    Button("Resume print") {
                        model.perform("Resume", success: "Resumed") { try await $0.resume() }
                    }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(model.pending != nil)
                } else {
                    Button("Pause print") {
                        model.perform("Pause", success: "Paused") { try await $0.pause() }
                    }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(!(model.status?.jobActive ?? false) || model.pending != nil)
                }
            }
            // ⌘1 to ⌘9 jump to the sidebar items in the order shown there.
            CommandMenu("Go") {
                ForEach(Array(Router.Section.visible().prefix(9).enumerated()), id: \.element) { index, section in
                    Button(section.title) { router.section = section }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                PrintNotifier.cancel()
                model.wake()
            case .background:
                model.stopCamera()
                PrintNotifier.scheduleIfPrinting(model.status)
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
    /// Opens on the start screen chosen in Settings › Sidebar.
    var section: Section? = Prefs.startScreen
    var incomingFile: URL?
    /// A file handed over from the library to print with full settings.
    var incomingData: PendingPrint?
    /// A model file opened, shared or dropped that isn't a sliced 3MF:
    /// Explore converts and slices it, then prints.
    var incomingModel: PendingPrint?

    struct PendingPrint: Equatable {
        let data: Data
        let name: String
    }

    enum Section: String, CaseIterable, Identifiable {
        case dashboard, camera, print, explore, library, queue, history, files, controls, settings
        var id: String { rawValue }

        var title: String {
            switch self {
            case .dashboard: "Dashboard"
            case .camera: "Camera"
            case .print: "Print a file"
            case .explore: "Explore"
            case .library: "Library"
            case .queue: "Print queue"
            case .history: "History"
            case .files: "SD card"
            case .controls: "Controls"
            case .settings: "Settings"
            }
        }

        var icon: String {
            switch self {
            case .dashboard: "gauge.with.dots.needle.67percent"
            case .camera: "video"
            case .print: "printer"
            case .explore: "safari"
            case .library: "star.square.on.square"
            case .queue: "list.number"
            case .history: "clock.arrow.circlepath"
            case .files: "sdcard"
            case .controls: "slider.horizontal.3"
            case .settings: "gearshape"
            }
        }
    }
}
