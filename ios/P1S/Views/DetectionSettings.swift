import SwiftUI
import VisionKit

// Settings › Failure detection and Settings › PC server.

struct FailureDetectionSettings: View {
    @Environment(PrinterModel.self) private var model
    @AppStorage(PrefKey.watchEnabled) private var enabled = true
    @AppStorage(PrefKey.watchSensitivity) private var sensitivity = WatchSensitivityChoice.normal
    @AppStorage(PrefKey.watchAutoPause) private var autoPause = false
    @AppStorage(PrefKey.watchNotify) private var notify = true
    @AppStorage(PrefKey.watchUsePC) private var usePC = true
    @State private var notificationsBlocked = false

    var body: some View {
        Form {
            Section {
                Toggle("Watch prints for failures", isOn: $enabled)
            } footer: {
                Text("While a print runs and this app is open, it looks at a camera frame about every two seconds and at every report from the printer. Nothing leaves your home network.")
            }

            if enabled {
                Section {
                    Picker("Sensitivity", selection: $sensitivity) {
                        ForEach(WatchSensitivityChoice.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Sensitivity")
                } footer: {
                    Text(sensitivity.detail)
                }

                Section {
                    Toggle("Pause the print on an alert", isOn: $autoPause)
                    Toggle("Send a notification", isOn: $notify)
                } footer: {
                    Text(autoPause
                         ? "The print pauses once per kind of problem, when detection is confident. You can resume from the alert if it was wrong."
                         : "You decide from the alert: resume, stop or ignore it for this print.")
                }

                Section {
                    // Off, not a greyed "on", while there's no PC to use.
                    Toggle("Let the PC measure frames",
                           isOn: PCServerClient.shared.current == nil ? .constant(false) : $usePC)
                        .disabled(PCServerClient.shared.current == nil)
                } footer: {
                    Text(PCServerClient.shared.current == nil
                         ? "With a PC paired in Settings › PC server, it can do the image work and save the iPad's battery."
                         : "Frames go to your PC over the encrypted connection. If it doesn't answer, the iPad does the work for a minute and tries again.")
                }

                Section("What it catches") {
                    capability("Spaghetti", "Loose strands spreading over the plate.", true)
                    capability("A part that came loose", "The print moving or knocked over.", true)
                    capability("Heater trouble", "Nozzle or bed drifting from its target.", true)
                    capability("A stalled print", "No new layer for much longer than usual.", true)
                    capability("Part fan stopped", "During PLA or PETG prints, after the first layers.", true)
                    capability("Spool running out", "Under 5% left with much of the print to go.", true)
                }

                Section {
                    Text("It measures the picture; it isn't a trained model. It needs the chamber light on, can miss filament the same color as the plate and very small or flat parts, and takes 10 to 30 seconds to be sure. Blobs on the nozzle and clogs only show indirectly, through temperature and stalled layers. A real camera's lighting can cause false alarms: lower the sensitivity or ignore a finding for the print.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Limits")
                }

                if model.isDemo {
                    Section {
                        Text("Settings › Demo printer can turn a demo print to spaghetti or knock its part loose, to see an alert.")
                            .font(.callout)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Failure detection")
        .onChange(of: sensitivity) { _, new in model.setWatchSensitivity(new) }
        .onChange(of: notify) { _, on in
            guard on else { return }
            Task { notificationsBlocked = !(await PrintNotifier.requestPermission()) }
        }
        .alert("Notifications are off for P1S", isPresented: $notificationsBlocked) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Turn them on in iPadOS Settings › Notifications › P1S.")
        }
    }

    private func capability(_ title: String, _ detail: String, _ on: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - PC server

struct PCServerSettings: View {
    @Environment(ExploreModel.self) private var explore
    @State private var pairing = PCServerClient.shared.current
    @State private var health: PCServerClient.Health?
    @State private var healthError: String?
    @State private var showPair = false
    @State private var confirmUnpair = false

    var body: some View {
        Form {
            if let pairing {
                Section {
                    LabeledContent("Computer", value: health?.name ?? pairing.name)
                    LabeledContent("Address", value: pairing.url.replacingOccurrences(of: "https://", with: ""))
                    LabeledContent("Certificate") {
                        Text(pairing.shortFingerprint).font(.body.monospaced())
                    }
                    LabeledContent("Status") {
                        if let health {
                            Text("Connected, version \(health.version)").foregroundStyle(.statusGreen)
                        } else if let healthError {
                            Text(healthError).foregroundStyle(.statusOrange).multilineTextAlignment(.trailing)
                        } else {
                            ProgressView()
                        }
                    }
                } header: {
                    Text("Paired")
                }
                Section {
                    LabeledContent("Failure detection", value: "Measures camera frames")
                    LabeledContent("Slicing", value: slicingText)
                } header: {
                    Text("Work it takes on")
                } footer: {
                    Text(health?.slicer.isEmpty == true
                         ? "Install OrcaSlicer or Bambu Studio on the PC and restart p1s-server to slice there."
                         : "Models from Explore and the CAD tab are sliced on the PC.")
                }
                Section {
                    Button("Check again") { Task { await check() } }
                    Button("Pair again") { showPair = true }
                    Button("Unpair", role: .destructive) { confirmUnpair = true }
                }
            } else {
                Section {
                    Button("Pair with my PC") { showPair = true }
                } footer: {
                    Text("Optional. A PC running p1s-server takes on slicing and the image work of failure detection. The app does everything on its own without one.")
                }
                Section("Set up the PC") {
                    step(1, "Install p1s-server from the p1s-server-arch download:", command: "makepkg -si")
                    step(2, "Start it:", command: "systemctl --user enable --now p1s-server")
                    step(3, "Pair it, then scan the QR code it shows:", command: "p1s-server pair")
                }
                Section {
                    Text("The connection is encrypted with a certificate made on your PC. The pairing code proves it's your PC before anything is sent, and after pairing this iPad accepts no other certificate.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("PC server")
        .task(id: pairing?.url) { await check() }
        .sheet(isPresented: $showPair) {
            PairSheet { new in
                pairing = new
                useForSlicing(new)
            }
        }
        .confirmationDialog("Unpair this PC?", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) { unpair() }
        } message: {
            Text("The iPad forgets the PC. To remove the iPad on the PC too, run p1s-server unpair there.")
        }
    }

    private var slicingText: String {
        guard let health else { return "–" }
        if health.slicer.isEmpty { return "No slicer installed" }
        return health.meshProfiles ? "\(health.slicer), all files" : "\(health.slicer), 3MF projects"
    }

    private func step(_ n: Int, _ text: String, command: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.callout.weight(.semibold)).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.callout)
                if let command {
                    // Monospaced on one line, with a copy button.
                    HStack(spacing: 8) {
                        Text(command)
                            .font(.callout.monospaced())
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button {
                            UIPasteboard.general.string = command
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Copy \(command)")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    private func check() async {
        guard pairing != nil else { return }
        health = nil
        healthError = nil
        do {
            health = try await PCServerClient.shared.health()
        } catch {
            healthError = error.localizedDescription
        }
    }

    /// Slicing goes to the paired PC unless another slice server is set up.
    private func useForSlicing(_ p: PCPairing) {
        var s = explore.settings
        let previous = s.slicerUrl ?? ""
        if previous.isEmpty || previous.hasPrefix("https://") {
            s.slicerUrl = p.url
            s.slicerToken = PCServerClient.shared.deviceToken
            explore.save(s)
        }
    }

    private func unpair() {
        let url = pairing?.url
        PCServerClient.shared.unpair()
        if let url, explore.settings.slicerUrl == url {
            var s = explore.settings
            s.slicerUrl = nil
            s.slicerToken = nil
            explore.save(s)
        }
        pairing = nil
        health = nil
    }
}

/// Scan the QR code from `p1s-server pair`, or type the address and code.
struct PairSheet: View {
    var onPaired: (PCPairing) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var code = ""
    @State private var scanning = false
    @State private var working = false
    @State private var error: String?
    @FocusState private var focus: Field?

    private enum Field { case address, code }

    private var canScan: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    var body: some View {
        NavigationStack {
            Form {
                if canScan {
                    Section {
                        Button {
                            scanning = true
                        } label: {
                            Label("Scan the QR code", systemImage: "qrcode.viewfinder")
                        }
                    } footer: {
                        Text("Run p1s-server pair on the PC; it shows the code in the terminal.")
                    }
                }
                Section {
                    TextField("192.168.1.20:8766", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .address)
                        .submitLabel(.next)
                        .onSubmit { focus = .code }
                    TextField("XXXXX-XXXXX-XXXXX-XXXXX", text: $code)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .code)
                        .submitLabel(.go)
                        .onSubmit { pair(code) }
                } header: {
                    Text(canScan ? "Or type them" : "Address and code")
                } footer: {
                    if let error {
                        Text(error).foregroundStyle(.statusRed)
                    } else {
                        Text("Both are printed by p1s-server pair. The code works once, for 10 minutes.")
                    }
                }
            }
            .formStyle(.grouped)
            .listSectionSpacing(28)
            .navigationTitle("Pair with your PC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Pair") { pair(code) }
                            .disabled(code.filter { $0.isLetter || $0.isNumber }.count != 20)
                    }
                }
            }
            .fullScreenCover(isPresented: $scanning) {
                QRScanner { text in
                    scanning = false
                    if text.lowercased().hasPrefix("p1spair://") {
                        pair(text)
                    } else {
                        error = "That QR code isn't from p1s-server pair."
                    }
                }
                .ignoresSafeArea()
                .overlay(alignment: .topTrailing) {
                    Button("Cancel") { scanning = false }
                        .buttonStyle(.borderedProminent)
                        .padding(24)
                }
            }
        }
    }

    private func pair(_ input: String) {
        guard !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let p = try await PCServerClient.shared.pair(input: input, address: address)
                onPaired(p)
                dismiss()
            } catch {
                self.error = describe(error)
            }
        }
    }
}

/// VisionKit's live scanner, reporting the first QR code it reads.
struct QRScanner: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                           qualityLevel: .balanced,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var done = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let code) = item, let text = code.payloadStringValue {
                    done = true
                    onCode(text)
                    return
                }
            }
        }
    }
}
