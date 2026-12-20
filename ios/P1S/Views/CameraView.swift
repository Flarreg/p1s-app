import SwiftUI

struct CameraView: View {
    @Environment(PrinterModel.self) private var model
    @AppStorage(PrefKey.cameraAutoStart) private var autoStart = true
    @State private var fullScreen = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var id = UUID()
    /// On screen: a tab kept alive in the background must not start the camera.
    @State private var visible = false
    /// Taller than wide: room under the picture for the printer's readings.
    @State private var tall = false

    var body: some View {
        VStack(spacing: 16) {
            ZStack(alignment: .topLeading) {
                Color.black
                if let image = model.cameraImage {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFit()
                        .opacity(model.cameraRunning ? 1 : 0.4)
                }
                if !model.cameraRunning {
                    VStack(spacing: 10) {
                        Image(systemName: "video.slash").font(.largeTitle)
                        Text(model.cameraMessage ?? "Camera is off")
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Button("Start camera") { model.startCamera(owner: id) }
                            .primaryActionStyle()
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.cameraImage == nil {
                    ProgressView().tint(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    LiveBadge().padding(12)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { if model.cameraImage != nil { fullScreen = true } }
            .accessibilityAction(named: "Full screen") { fullScreen = true }
            .overlay(alignment: .bottom) {
                // Job stats float on glass over the picture while printing.
                if let s = model.status, s.jobActive {
                    // One glass bar, not a glass capsule per figure.
                    HStack(spacing: 18) {
                        hudItem(s.percent.map { "\($0)%" } ?? "–", icon: "percent")
                        hudItem(Format.duration(minutes: s.remainingMinutes), icon: "hourglass")
                        hudItem(Format.tempWithTarget(s.nozzleTemp, s.nozzleTarget), icon: "flame")
                        hudItem(Format.tempWithTarget(s.bedTemp, s.bedTarget), icon: "square.stack.3d.down.forward")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .glassSurface(in: Capsule(), tint: .black.opacity(0.2))
                    .padding(12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.dsSpring, value: model.cameraRunning)
            .animation(.dsSpring, value: model.status?.jobActive)
            // What the picture can't show, under it, so a tall screen isn't
            // two thirds empty.
            if tall, let s = model.status, s.hasData {
                Panel(s.jobActive ? (s.jobName ?? "Printing") : "Printer") {
                    LabeledContent("State", value: s.stateLabel).panelRow()
                    if s.jobActive {
                        RowDivider()
                        LabeledContent("Progress", value: "\(s.percent ?? 0)% · \(Format.duration(minutes: s.remainingMinutes)) left")
                            .monospacedDigit().panelRow()
                        if let layer = s.layer, let total = s.totalLayers, total > 0 {
                            RowDivider()
                            LabeledContent("Layer", value: "\(layer) of \(total)").monospacedDigit().panelRow()
                        }
                    }
                    RowDivider()
                    LabeledContent("Nozzle", value: Format.tempWithTarget(s.nozzleTemp, s.nozzleTarget)).monospacedDigit().panelRow()
                    RowDivider()
                    LabeledContent("Bed", value: Format.tempWithTarget(s.bedTemp, s.bedTarget)).monospacedDigit().panelRow()
                    if let chamber = s.chamberTemp {
                        RowDivider()
                        LabeledContent("Chamber", value: Format.temp(chamber)).monospacedDigit().panelRow()
                    }
                    if let light = s.chamberLight {
                        RowDivider()
                        // The light matters most when you're watching.
                        Toggle("Chamber light", isOn: Binding(get: { light }, set: { on in
                            model.perform("Chamber light") { try await $0.setLight(on: on) }
                        }))
                        .panelRow()
                    }
                }
                .frame(maxWidth: 640)
            } else if let s = model.status, s.hasData {
                // Wide screens have room for one line of readings.
                HStack(spacing: 0) {
                    strip("State", s.stateLabel)
                    Divider().frame(height: 32)
                    strip("Nozzle", Format.tempWithTarget(s.nozzleTemp, s.nozzleTarget))
                    Divider().frame(height: 32)
                    strip("Bed", Format.tempWithTarget(s.bedTemp, s.bedTarget))
                    if let chamber = s.chamberTemp {
                        Divider().frame(height: 32)
                        strip("Chamber", Format.temp(chamber))
                    }
                }
                .padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
            }
            Spacer()
        }
        .padding()
        .scrollsAsPage()
        .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width * 1.1 } action: { tall = $0 }
        .screenBackground()
        .navigationTitle("Camera")
        .fullScreenCover(isPresented: $fullScreen) { CameraFullScreen() }
        .toolbar {
            Button { fullScreen = true } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .accessibilityLabel("Full screen")
            .keyboardShortcut("f", modifiers: .command)
            .disabled(model.cameraImage == nil)
            if let image = model.cameraImage {
                ShareLink(item: Image(uiImage: image), preview: SharePreview("Printer camera", image: Image(uiImage: image)))
            }
            Button {
                let on = !(model.status?.chamberLight ?? false)
                model.perform("Chamber light") { try await $0.setLight(on: on) }
            } label: {
                Image(systemName: model.status?.chamberLight == true ? "lightbulb.fill" : "lightbulb")
            }
            .accessibilityLabel("Chamber light")
        }
        .onAppear {
            visible = true
            if autoStart { model.startCamera(owner: id) }
        }
        // A full-screen cover hides this view without leaving it, so keep the
        // stream running for the cover.
        .onDisappear {
            visible = false
            if !fullScreen { model.stopCamera(owner: id) }
        }
        // The app stops the camera in the background; pick it up again on
        // return when this screen is the one showing.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && autoStart && visible { model.startCamera(owner: id) }
        }
    }

    private func strip(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.weight(.medium).monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func hudItem(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .contentTransition(.numericText())
            .animation(.dsSpring, value: text)
    }
}

/// The camera filling the screen, with pinch to zoom up to 4x, drag to look
/// around while zoomed, and double tap to switch between 1x and 2x.
private struct CameraFullScreen: View {
    @Environment(PrinterModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @State private var pinchStart: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                if let image = model.cameraImage {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(zoom > 1.5 ? .high : .medium)
                        .scaledToFit()
                        .scaleEffect(zoom)
                        .offset(offset)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .gesture(magnify(in: geo.size).simultaneously(with: pan(in: geo.size)))
                        .onTapGesture(count: 2) {
                            withAnimation(.dsSpring) {
                                zoom = zoom > 1 ? 1 : 2
                                offset = .zero
                                pinchStart = zoom
                                dragStart = .zero
                            }
                        }
                        .accessibilityLabel("Printer camera")
                } else {
                    ProgressView().tint(.white)
                }
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .topTrailing) {
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .primaryActionStyle()
                .padding(20)
        }
        .overlay(alignment: .topLeading) {
            if zoom > 1.01 {
                Text(String(format: "%.1fx", zoom))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .glassSurface(in: Capsule(), tint: .black.opacity(0.2))
                    .padding(20)
                    .transition(.opacity)
            }
        }
        .animation(.dsPop, value: zoom > 1.01)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    private func magnify(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                zoom = min(4, max(1, pinchStart * value.magnification))
            }
            .onEnded { _ in
                pinchStart = zoom
                if zoom <= 1.01 {
                    withAnimation(.dsSpring) { offset = .zero; dragStart = .zero }
                } else {
                    offset = clamped(offset, in: size)
                    dragStart = offset
                }
            }
    }

    private func pan(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                guard zoom > 1 else { return }
                offset = clamped(CGSize(width: dragStart.width + value.translation.width,
                                        height: dragStart.height + value.translation.height), in: size)
            }
            .onEnded { _ in dragStart = offset }
    }

    /// Keeps the zoomed picture covering the screen edge to edge.
    private func clamped(_ o: CGSize, in size: CGSize) -> CGSize {
        let maxX = size.width * (zoom - 1) / 2
        let maxY = size.height * (zoom - 1) / 2
        return CGSize(width: min(maxX, max(-maxX, o.width)), height: min(maxY, max(-maxY, o.height)))
    }
}
