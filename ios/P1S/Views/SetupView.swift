import SwiftUI

/// First-run setup and the printer settings screen.
struct SetupView: View {
    var isFirstRun: Bool
    /// Adding another printer: the form starts empty, and saving keeps the
    /// current printer among the saved ones.
    var addingNew = false

    // Written out: the private @State properties below would otherwise make
    // the memberwise initializer private, and RootView and Settings call it.
    init(isFirstRun: Bool, addingNew: Bool = false) {
        self.isFirstRun = isFirstRun
        self.addingNew = addingNew
    }
    @Environment(PrinterModel.self) private var model
    @Environment(LibraryModel.self) private var library

    @State private var name = ""
    @State private var host = ""
    @State private var serial = ""
    @State private var accessCode = ""
    @State private var showCode = false
    @State private var useCustomPorts = false
    @State private var mqttPort = ""
    @State private var ftpsPort = ""
    @State private var cameraPort = ""
    @State private var error: String?
    @State private var confirmRemove = false
    @State private var confirmTrust = false
    @State private var startingDemo = false

    var body: some View {
        Form {
            if isFirstRun {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "printer.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.tint)
                        Text("Connect your P1S").font(.largeTitle.bold())
                        Text("This app talks to the printer directly on your home network. No Bambu account or cloud is involved.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                DeveloperModeHelp()
                demoSection
            }

            if model.isDemo {
                Section {
                    LabeledContent("Demo P1S") {
                        DemoBadge()
                    }
                    Button("Stop using the demo printer", role: .destructive) { model.leaveDemoPrinter() }
                } header: {
                    Text("Demo printer")
                } footer: {
                    Text("A simulated P1S running on this iPad. Fill in your real printer below to switch to it.")
                }
                // Switching from the demo to a real printer happens here,
                // so the steps for finding the details belong here too.
                DeveloperModeHelp()
            }

            Section {
                TextField("Name (optional)", text: $name)
                TextField("IP address, e.g. 192.168.1.50", text: $host)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Serial number", text: $serial)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                HStack {
                    Group {
                        if showCode {
                            TextField("Access code", text: $accessCode)
                        } else {
                            SecureField("Access code", text: $accessCode)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    Button { showCode.toggle() } label: {
                        Image(systemName: showCode ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(showCode ? "Hide access code" : "Show access code")
                }
            } header: {
                Text("Printer")
            } footer: {
                Text("Your router can hand the printer a new IP address after a restart. To keep it the same, reserve the address for the printer in your router's settings.")
            }

            Section {
                Toggle("Custom ports", isOn: $useCustomPorts)
                if useCustomPorts {
                    LabeledContent("MQTT") { TextField("8883", text: $mqttPort).keyboardType(.numberPad) }
                    LabeledContent("File transfer") { TextField("990", text: $ftpsPort).keyboardType(.numberPad) }
                    LabeledContent("Camera") { TextField("6000", text: $cameraPort).keyboardType(.numberPad) }
                }
            } header: {
                Text("Advanced")
            } footer: {
                Text("Only needed for a printer simulator on a computer. A real P1S always uses the standard ports.")
            }

            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.statusRed) }
            }

            Section {
                Button(isFirstRun || addingNew ? "Connect" : "Save and reconnect", action: save)
                    .frame(maxWidth: .infinity)
                    .fontWeight(.semibold)
                    .disabled([host, serial, accessCode].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            }

            if !isFirstRun && !addingNew && !model.isDemo {
                demoSection
                Section("Security") {
                    LabeledContent("Certificate") {
                        Text(model.settings?.certFingerprint.map { String($0.prefix(16)) + "…" } ?? "Not yet trusted")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Button("Trust the printer's certificate again…") { confirmTrust = true }
                        .confirmationDialog("Trust the printer's certificate again?", isPresented: $confirmTrust, titleVisibility: .visible) {
                            Button("Trust it again") { model.forgetCertificate() }
                        } message: {
                            Text(CertificateTrust.message)
                        }
                }
                DeveloperModeHelp()
                Section {
                    Button("Remove this printer", role: .destructive) { confirmRemove = true }
                }
            }
        }
        .screenBackground()
        .navigationTitle(isFirstRun ? "Welcome" : addingNew ? "Add a printer" : "Printer connection")
        .onAppear(perform: load)
        .confirmationDialog("Remove this printer from the app?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { model.removePrinter() }
        } message: {
            Text("The access code is deleted from this iPad. The printer itself isn't changed.")
        }
    }

    /// A way to try every screen without a printer.
    private var demoSection: some View {
        Section {
            Button {
                startingDemo = true
                Task {
                    await model.useDemoPrinter()
                    library.addDemoSamples()
                    startingDemo = false
                }
            } label: {
                HStack {
                    Label("Try the demo printer", systemImage: "printer.dotmatrix")
                    Spacer()
                    if startingDemo { ProgressView() }
                }
            }
            .disabled(startingDemo)
        } footer: {
            Text("A simulated P1S that runs on this iPad, with an AMS, a camera and two sample prints. Nothing is sent over the network, and your printer settings are kept.")
        }
    }

    private func load() {
        guard !addingNew, let s = model.savedPrinter else { return }
        name = s.name
        host = s.host
        serial = s.serial
        accessCode = s.accessCode
        useCustomPorts = s.mqttPort != nil || s.ftpsPort != nil || s.cameraPort != nil
        mqttPort = s.mqttPort.map(String.init) ?? ""
        ftpsPort = s.ftpsPort.map(String.init) ?? ""
        cameraPort = s.cameraPort.map(String.init) ?? ""
    }

    private func save() {
        func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        // A typed port must be 1–65535; a blank one uses the standard port.
        func port(_ text: String, _ label: String) throws -> UInt16? {
            let t = clean(text)
            guard useCustomPorts, !t.isEmpty else { return nil }
            guard let p = UInt16(t), p > 0 else {
                throw P1sError.Invalid(message: "The \(label) port must be a number from 1 to 65535.")
            }
            return p
        }
        let newHost = clean(host)
        let newSerial = clean(serial).uppercased()
        // The stored serial is upper case, so compare it that way; otherwise
        // a serial typed in lower case dropped the trusted certificate on
        // every save.
        // A printer saved before keeps the certificate it was trusted with.
        let saved = SettingsStore.savedPrinters().first { $0.serial.uppercased() == newSerial } ?? (addingNew ? nil : model.savedPrinter)
        let keepFingerprint = saved?.serial.uppercased() == newSerial && saved?.host == newHost
        let ports: (UInt16?, UInt16?, UInt16?)
        do {
            ports = (try port(mqttPort, "MQTT"), try port(ftpsPort, "file transfer"), try port(cameraPort, "camera"))
        } catch {
            self.error = describe(error)
            return
        }
        let settings = PrinterSettings(
            name: clean(name),
            host: newHost,
            serial: newSerial,
            accessCode: clean(accessCode),
            certFingerprint: keepFingerprint ? saved?.certFingerprint : nil,
            mqttPort: ports.0,
            ftpsPort: ports.1,
            cameraPort: ports.2
        )
        do {
            try model.save(settings)
            error = nil
            model.show(text: "Connecting to \(settings.host)…", isError: false)
        } catch {
            self.error = describe(error)
        }
    }
}

struct DeveloperModeHelp: View {
    var body: some View {
        Section {
            DisclosureGroup("How to get these details") {
                VStack(alignment: .leading, spacing: 10) {
                    step(1, "On the printer's screen, open Settings, then WLAN, and join your home Wi-Fi if it hasn't yet. The P1S uses 2.4 GHz only; this iPad can be on either band of the same router, but not a guest network.")
                    step(2, "Turn on LAN Only Mode.")
                    step(3, "Scroll down to Developer Mode, read the notice and turn it on. It only shows once LAN Only Mode is on. Current firmware ignores commands from apps like this one without it.")
                    step(4, "Switch the printer off and on again. Developer Mode doesn't apply until it restarts.")
                    step(5, "Copy the IP address and the access code from the WLAN page, and the serial number from Settings, Device.")
                    Label("The access code changes every time LAN Only Mode or Developer Mode is switched, so copy it last. While they're on, Bambu Handy and cloud printing are off.",
                          systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.caption.bold()).frame(width: 20, height: 20)
                .background(Circle().fill(Color.appAccent.opacity(0.2)))
            Text(text).font(.subheadline)
        }
    }
}

/// Marks the simulated printer wherever its name shows, so it is never taken
/// for a real one.
struct DemoBadge: View {
    var body: some View {
        Text("Demo")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(.secondary.opacity(0.5), lineWidth: 1))
            .accessibilityLabel("Demo printer")
    }
}
