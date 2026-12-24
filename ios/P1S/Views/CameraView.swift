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
                // Its own small view, so a new frame redraws only the
                // picture and not the whole screen around it.
                CameraFrame(dimmed: !model.cameraRunning)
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
                } else if !model.hasCameraImage {
                    CameraWaiting { model.stopCamera(); model.startCamera(owner: id) }
                } else {
                    LiveBadge().padding(12)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { if model.hasCameraImage { fullScreen = true } }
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
                    .dsTransition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.dsSpring, value: model.cameraRunning)
            .animation(.dsSpring, value: model.status?.jobActive)
            // What the picture can't show. Wide: one line of readings
            // under it. Tall (portrait): bigger tiles, two to a row, that
            // use the room under the picture instead of leaving it empty.
            readingsSection
            Spacer()
        }
        .padding()
        .scrollsAsPage()
        .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width * 1.1 } action: { tall = $0 }
        .screenBackground()
        .navigationTitle("Camera")
        .fullScreenCover(isPresented: $fullScreen) { CameraFullScreen().followsAppTheme() }
        .toolbar {
            Button { fullScreen = true } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .accessibilityLabel("Full screen")
            .keyboardShortcut("f", modifiers: .command)
            .disabled(!model.hasCameraImage)
            // Always in the bar, dimmed until there's a picture: adding it
            // when the first frame arrived rebuilt the whole toolbar on that
            // frame, which was the longest stall of the Camera's first visit.
            CameraShareButton()
            Button {
                let on = !(model.status?.chamberLight ?? false)
                model.perform("Chamber light") { try await $0.setLight(on: on) }
            } label: {
                Image(systemName: model.status?.chamberLight == true ? "lightbulb.fill" : "lightbulb")
                    .contentTransition(.symbolEffect(.replace))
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

    /// Apart from the body, so the compiler checks it in reasonable time.
    @ViewBuilder private var readingsSection: some View {
        if let s = model.status, s.hasData {
            if tall {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(readings(s), id: \.0) { tile($0.0, $0.1) }
                }
            } else {
                if s.jobActive {
                    HStack(spacing: 0) {
                        strip("Progress", "\(s.percent ?? 0)%")
                        Divider().frame(height: 32)
                        strip("Time left", Format.duration(minutes: s.remainingMinutes))
                        if let layer = s.layer, let total = s.totalLayers, total > 0 {
                            Divider().frame(height: 32)
                            strip("Layer", "\(layer) of \(total)")
                        }
                    }
                    .padding(.vertical, 10)
                    .background(Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
                }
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
        }
    }

    /// The readings as label and value pairs, for the portrait tiles.
    private func readings(_ s: StatusSnapshot) -> [(String, String)] {
        var list: [(String, String)] = []
        if s.jobActive {
            list.append(("Progress", "\(s.percent ?? 0)%"))
            list.append(("Time left", Format.duration(minutes: s.remainingMinutes)))
            if let layer = s.layer, let total = s.totalLayers, total > 0 {
                list.append(("Layer", "\(layer) of \(total)"))
            }
        }
        list.append(("State", s.stateLabel))
        list.append(("Nozzle", Format.tempWithTarget(s.nozzleTemp, s.nozzleTarget)))
        list.append(("Bed", Format.tempWithTarget(s.bedTemp, s.bedTarget)))
        if let chamber = s.chamberTemp { list.append(("Chamber", Format.temp(chamber))) }
        return list
    }

    private func tile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func strip(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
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

/// The latest camera frame, apart from the screen so only it redraws.
private struct CameraFrame: View {
    @Environment(PrinterModel.self) private var model
    let dimmed: Bool

    var body: some View {
        if let image = model.cameraImage {
            Image(uiImage: image)
                .resizable()
                .interpolation(.medium)
                .scaledToFit()
                .opacity(dimmed ? 0.4 : 1)
        }
    }
}

/// Shares the frame on screen; its own view so frames don't redraw the bar.
private struct CameraShareButton: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        let shot = model.cameraImage ?? UIImage()
        ShareLink(item: Image(uiImage: shot), preview: SharePreview("Printer camera", image: Image(uiImage: shot)))
            .disabled(model.cameraImage == nil)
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


/// The first picture is on its way. A spinner with no end looked stuck, so
/// after 8 seconds it says so and offers to try again.
private struct CameraWaiting: View {
    let retry: () -> Void
    @State private var slow = false

    var body: some View {
        VStack(spacing: 10) {
            ProgressView().tint(.white)
            if slow {
                Text("Still waiting for the first picture. The printer's camera serves one viewer at a time, so close the camera in Bambu Studio or any other app watching it. It also needs LAN Only Mode and Developer Mode on.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                Button("Try again") {
                    slow = false
                    retry()
                }
                .primaryActionStyle()
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: slow) {
            guard !slow else { return }
            try? await Task.sleep(for: .seconds(8))
            slow = true
        }
    }
}
