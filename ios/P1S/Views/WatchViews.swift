import SwiftUI

extension WatchFinding: Identifiable {
    public var id: String { "\(kind)" }
}

/// Shows failure detection's alerts as a sheet from any screen. Lives in a
/// background view of its own so only it redraws when an alert comes.
struct WatchAlertPresenter: View {
    @Environment(PrinterModel.self) private var model
    /// Set once the alert is on screen. Another sheet that's already open
    /// stops this one showing, so until then it's offered again every
    /// 2 seconds (see CriticalAlertPresenter).
    @State private var appeared: String?

    var body: some View {
        @Bindable var model = model
        Color.clear
            .task(id: model.watchAlert?.id) {
                guard let finding = model.watchAlert else { appeared = nil; return }
                try? await Task.sleep(for: .seconds(2))
                guard model.watchAlert?.id == finding.id, appeared != finding.id else { return }
                model.watchAlert = nil
                try? await Task.sleep(for: .milliseconds(50))
                model.watchAlert = finding
            }
            // Full screen, like every critical warning (WarningScreen):
            // only findings that look like a failure come here.
            .fullScreenCover(item: $model.watchAlert) { finding in
                WatchAlertSheet(finding: finding)
                    .followsAppTheme()
                    .onAppear { appeared = finding.id }
            }
    }
}

struct WatchAlertSheet: View {
    let finding: WatchFinding
    @Environment(PrinterModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmStop = false

    var body: some View {
        let s = model.status
        WarningScreen(
            kind: s?.state == .paused ? "Print paused: it may be failing" : "Your print may be failing",
            icon: finding.kind.icon,
            title: finding.title,
            subtitle: finding.detail
        ) {
            if finding.kind.fromCamera, let image = model.cameraImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: 360)
                    .accessibilityLabel("Camera picture of the print")
            }
            VStack(alignment: .leading, spacing: 10) {
                fact("How sure", "\(Int((finding.confidence * 100).rounded()))%, from the \(finding.kind.fromCamera ? "camera" : "printer's reports")")
                fact("What to do", advice(s))
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.statusRed.opacity(0.5), lineWidth: 1))
        } actions: {
            if s?.state == .paused {
                Button {
                    model.perform("Resume", success: "Resumed") { try await $0.resume() }
                    model.ignoreFinding(finding.kind)
                    dismiss()
                } label: {
                    Text("It's fine, resume").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } else if s?.state == .printing {
                // Pausing is the safe first step: it can be resumed.
                Button {
                    model.perform("Pause", success: "Paused") { try await $0.pause() }
                    dismiss()
                } label: {
                    Text("Pause the print").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            if s?.jobActive == true {
                Button(role: .destructive) { confirmStop = true } label: {
                    Text("Stop the print").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            Button {
                model.ignoreFinding(finding.kind)
                dismiss()
            } label: {
                Text("Ignore for this print").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.cancelAction)
            .accessibilityHint("Failure detection stops warning about this until the next print")
        }
        .confirmationDialog("Stop this print?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop print", role: .destructive) {
                model.perform("Stop", success: "Print stopped") { try await $0.stop() }
                dismiss()
            }
        } message: {
            Text("The job is canceled and can't be resumed.")
        }
    }

    private func advice(_ s: StatusSnapshot?) -> String {
        switch s?.state {
        case .paused: "The print is paused. Look at it, then resume if it's fine or stop it if it isn't."
        case .printing: "Pause the print and look at it. If it's fine, resume it from here."
        default: "Look at the printer before you start another print."
        }
    }

    private func fact(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The dashboard's line on failure detection: what it watches and anything
/// it has seen.
struct WatchPanel: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        if let verdict = model.watchVerdict {
            Panel(title: "Failure detection") {
                Button("Settings") { router.openSettings(.detection) }
                    .buttonStyle(.borderless)
            } content: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(color(for: verdict))
                            .frame(width: 8, height: 8)
                        Text(verdict.mode.label).font(.subheadline)
                        Spacer()
                    }
                    .panelRow()
                    ForEach(verdict.findings.filter { $0.level != .info || $0.kind == .cameraDark }) { f in
                        RowDivider()
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: f.kind.icon)
                                .foregroundStyle(f.level == .alert ? Color.statusRed : f.level == .watch ? Color.statusOrange : Color.secondary)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.title).font(.subheadline.weight(.medium))
                                Text(f.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Button("Ignore") { model.ignoreFinding(f.kind) }
                                .buttonStyle(.borderless)
                                .font(.caption)
                        }
                        .panelRow()
                    }
                }
            }
        }
    }

    private func color(for v: WatchVerdict) -> Color {
        if v.findings.contains(where: { $0.level == .alert }) { return .statusRed }
        if v.findings.contains(where: { $0.level == .watch }) { return .statusOrange }
        switch v.mode {
        case .watching: return .statusGreen
        case .learning, .reportsOnly: return .yellow
        case .idle: return .gray
        }
    }
}
