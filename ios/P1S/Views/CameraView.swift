import SwiftUI

struct CameraView: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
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
                            .buttonStyle(.borderedProminent)
                    }
                    .foregroundStyle(.white)
                } else if model.cameraImage == nil {
                    ProgressView().tint(.white)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            if let s = model.status, s.jobActive {
                HStack(spacing: 24) {
                    Label(s.percent.map { "\($0)%" } ?? "–", systemImage: "percent")
                    Label(Format.duration(minutes: s.remainingMinutes), systemImage: "hourglass")
                    Label(Format.tempWithTarget(s.nozzleTemp, s.nozzleTarget), systemImage: "flame")
                    Label(Format.tempWithTarget(s.bedTemp, s.bedTarget), systemImage: "square.stack.3d.down.forward")
                }
                .font(.headline.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding()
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
        .onAppear { model.startCamera() }
        .onDisappear { model.stopCamera() }
    }
}
