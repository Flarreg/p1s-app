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
            .sheet(item: $model.watchAlert) { finding in
                WatchAlertSheet(finding: finding)
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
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
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: finding.kind.icon)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.statusRed)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(finding.title).font(.title3.weight(.semibold))
                    Text(finding.detail).foregroundStyle(.secondary)
                    Text("\(Int((finding.confidence * 100).rounded()))% sure, from the \(finding.kind.fromCamera ? "camera" : "printer's reports")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
            if finding.kind.fromCamera, let image = model.cameraImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .frame(maxHeight: 220)
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                if s?.state == .paused {
                    Button {
                        model.perform("Resume", success: "Resumed") { try await $0.resume() }
                        model.ignoreFinding(finding.kind)
                        dismiss()
                    } label: {
                        Text("Resume").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else if s?.state == .printing {
                    Button {
                        model.perform("Pause", success: "Paused") { try await $0.pause() }
                        dismiss()
                    } label: {
                        Text("Pause").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                if s?.jobActive == true {
                    Button(role: .destructive) { confirmStop = true } label: {
                        Text("Stop print").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
            Button("Ignore for this print") {
                model.ignoreFinding(finding.kind)
                dismiss()
            }
            .frame(maxWidth: .infinity)
        }
        .padding(24)
        .confirmationDialog("Stop this print?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop print", role: .destructive) {
                model.perform("Stop", success: "Print stopped") { try await $0.stop() }
                dismiss()
            }
        } message: {
            Text("The job is canceled and can't be resumed.")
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
