import SwiftUI

struct CameraView: View {
    @Environment(PrinterModel.self) private var model
    @AppStorage(PrefKey.cameraAutoStart) private var autoStart = true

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
                        Button("Start camera") { model.startCamera() }
                            .primaryActionStyle()
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.cameraImage == nil {
                    ProgressView().tint(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    LiveBadge().padding(14)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
            .overlay(alignment: .bottom) {
                // Job stats float on glass over the picture while printing.
                if let s = model.status, s.jobActive {
                    GlassGroup(spacing: 10) {
                        HStack(spacing: 10) {
                            hudItem(s.percent.map { "\($0)%" } ?? "–", icon: "percent")
                            hudItem(Format.duration(minutes: s.remainingMinutes), icon: "hourglass")
                            hudItem(Format.tempWithTarget(s.nozzleTemp, s.nozzleTarget), icon: "flame")
                            hudItem(Format.tempWithTarget(s.bedTemp, s.bedTarget), icon: "square.stack.3d.down.forward")
                        }
                    }
                    .padding(14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .shadow(color: .black.opacity(0.25), radius: 20, y: 10)
            .animation(.dsSpring, value: model.cameraRunning)
            .animation(.dsSpring, value: model.status?.jobActive)
            Spacer()
        }
        .padding()
        .screenBackground()
        .navigationTitle("Camera")
        .toolbar {
            if let image = model.cameraImage {
                ShareLink(item: Image(uiImage: image), preview: SharePreview("Printer camera", image: Image(uiImage: image)))
            }
            Button {
                let on = !(model.status?.chamberLight ?? false)
                model.perform("Light") { try await $0.setLight(on: on) }
            } label: {
                Image(systemName: model.status?.chamberLight == true ? "lightbulb.fill" : "lightbulb")
            }
            .accessibilityLabel("Chamber light")
        }
        .onAppear { if autoStart { model.startCamera() } }
        .onDisappear { model.stopCamera() }
    }

    private func hudItem(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .contentTransition(.numericText())
            .animation(.dsSpring, value: text)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassSurface(in: Capsule(), tint: .black.opacity(0.2))
    }
}
