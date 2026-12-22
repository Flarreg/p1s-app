import AVFoundation
import SwiftUI
import UIKit

/// Timelapses on the printer's SD card. The P1S records MJPEG AVI files that
/// iOS can't play, so the app indexes the frames in Rust, plays them itself
/// and turns them into MP4 to share.
struct TimelapseListView: View {
    @Environment(PrinterModel.self) private var model
    @State private var files: [SdFile]?
    @State private var error: String?

    var body: some View {
        List {
            if let files {
                if files.isEmpty {
                    ContentUnavailableView("No timelapses", systemImage: "film",
                                           description: Text("Turn on timelapse when you start a print and it's saved to the SD card."))
                }
                ForEach(files, id: \.name) { file in
                    NavigationLink { TimelapsePlayerView(file: file) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Format.listingDate(file.modified)).lineLimit(1)
                            Text("\(ByteCountFormatter.string(fromByteCount: Int64(clamping: file.size), countStyle: .file)) · \(file.name)")
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            } else if let error {
                ContentUnavailableView {
                    Label("Can't read the SD card", systemImage: "sdcard")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") { Task { await load() } }
                }
            } else {
                HStack { ProgressView(); Text("Reading the SD card…").foregroundStyle(.secondary) }
            }
        }
        .screenBackground()
        .navigationTitle("Timelapses")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let session = model.currentSession else {
            error = "Not connected to the printer."
            return
        }
        do {
            let all = try await session.listFolder(path: "/timelapse")
            files = all.filter { !$0.isDir && ($0.name.lowercased().hasSuffix(".avi") || $0.name.lowercased().hasSuffix(".mp4")) }
                // Newest first, by the date itself: the listing's text ("Dec 14
                // 10:02") sorted as text came out in month-name order.
                .map { ($0, Format.listingDateValue($0.modified) ?? .distantPast) }
                .sorted { $0.1 > $1.1 }
                .map(\.0)
            error = nil
        } catch {
            self.error = describe(error)
        }
    }
}

/// Downloads one timelapse (cached), then plays it frame by frame.
struct TimelapsePlayerView: View {
    let file: SdFile
    @Environment(PrinterModel.self) private var model
    @State private var clip: Clip?
    @State private var error: String?
    @State private var frame = 0
    @State private var image: UIImage?
    @State private var playing = false
    @State private var exporting = false
    @State private var exported: URL?

    /// A downloaded timelapse and where its frames are.
    struct Clip {
        let data: Data
        let index: TimelapseIndex
        let local: URL

        var count: Int { index.offsets.count }
        var fps: Double { index.fps.isFinite && index.fps > 0 ? min(index.fps, 60) : 30 }

        func jpeg(_ i: Int) -> Data? {
            guard i >= 0, i < count else { return nil }
            let start = Int(clamping: index.offsets[i])
            let end = start + Int(index.lengths[i])
            guard start >= 0, end <= data.count else { return nil }
            return data.subdata(in: start..<end)
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            if let clip {
                ZStack {
                    Color.black
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                    }
                }
                .aspectRatio(CGFloat(max(clip.index.width, 1)) / CGFloat(max(clip.index.height, 1)), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack(spacing: 16) {
                    Button { playing.toggle() } label: {
                        Image(systemName: playing ? "pause.fill" : "play.fill").font(.title2).frame(width: 32)
                    }
                    .accessibilityLabel(playing ? "Pause" : "Play")
                    Slider(value: Binding(get: { Double(frame) },
                                          set: { playing = false; frame = Int($0) }),
                           in: 0...Double(max(clip.count - 1, 1)))
                    Text("\(frame + 1)/\(clip.count)").monospacedDigit().foregroundStyle(.secondary)
                }
                Text("\(clip.count) frames, \(Int(clip.fps)) per second, \(clip.index.width)×\(clip.index.height)")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let error {
                ContentUnavailableView {
                    Label("Can't open this timelapse", systemImage: "film")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") { self.error = nil; Task { await load() } }
                }
            } else {
                VStack(spacing: 8) {
                    ProgressView("Downloading \(ByteCountFormatter.string(fromByteCount: Int64(clamping: file.size), countStyle: .file))…")
                    Text("This can take a minute. Leaving this screen stops the download.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .screenBackground()
        .navigationTitle(Format.listingDate(file.modified))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let exported {
                ShareLink(item: exported)
            } else if clip != nil {
                Button { export() } label: {
                    if exporting { ProgressView() } else { Text("Save as MP4") }
                }
                .disabled(exporting)
            }
        }
        .task { await load() }
        .task(id: playing) { await play() }
        .onChange(of: frame) { _, i in show(i) }
    }

    private func load() async {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("timelapses", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let local = dir.appendingPathComponent(file.name.replacingOccurrences(of: "/", with: "_"))
        do {
            let data: Data
            if let cached = try? Data(contentsOf: local, options: .mappedIfSafe), cached.count == Int(clamping: file.size) {
                data = cached
            } else {
                guard let session = model.currentSession else { throw TimelapseError.offline }
                let downloaded = try await session.downloadFile(name: "/timelapse/\(file.name)")
                // Up to 200 MB: write it away from the main thread, then play
                // from the memory-mapped copy instead of holding the download.
                data = await Task.detached(priority: .userInitiated) { () -> Data in
                    try? downloaded.write(to: local, options: .atomic)
                    Self.prune(dir, keeping: local)
                    return (try? Data(contentsOf: local, options: .mappedIfSafe)) ?? downloaded
                }.value
            }
            let index = try await Task.detached(priority: .userInitiated) { try timelapseIndex(bytes: data) }.value
            guard !index.offsets.isEmpty else { throw TimelapseError.empty }
            clip = Clip(data: data, index: index, local: local)
            show(0)
        } catch {
            self.error = describe(error)
        }
    }

    /// Each clip is 50 to 200 MB, so the cache keeps the newest few and
    /// their exported MP4s, about 1 GB at most.
    nonisolated private static func prune(_ dir: URL, keeping current: URL) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
        let dated = files.compactMap { url -> (URL, Date, Int)? in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, v.contentModificationDate ?? .distantPast, v.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        var total = 0
        for (url, _, size) in dated {
            total += size
            if url != current, total > 1_000_000_000 { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func show(_ i: Int) {
        guard let jpeg = clip?.jpeg(i) else { return }
        // Decoding a 1080p JPEG takes a few milliseconds; prepare it off the
        // main thread so the scrubber stays smooth.
        Task.detached(priority: .userInitiated) {
            let decoded = UIImage(data: jpeg)?.preparingForDisplay()
            await MainActor.run {
                if frame == i { image = decoded }
            }
        }
    }

    private func play() async {
        guard playing, let clip else { return }
        if frame >= clip.count - 1 { frame = 0 }
        let step = UInt64(1_000_000_000 / clip.fps)
        while playing, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: step)
            if frame >= clip.count - 1 {
                playing = false
                break
            }
            frame += 1
        }
    }

    private func export() {
        guard let clip else { return }
        exporting = true
        let out = clip.local.deletingPathExtension().appendingPathExtension("mp4")
        Task {
            do {
                try await TimelapseExporter.write(clip, to: out)
                exported = out
            } catch {
                model.show(text: "Couldn't make the MP4: \(describe(error))", isError: true)
            }
            exporting = false
        }
    }
}

enum TimelapseError: LocalizedError {
    case offline, empty, writer

    var errorDescription: String? {
        switch self {
        case .offline: "Not connected to the printer"
        case .empty: "The file has no frames"
        case .writer: "The video encoder stopped"
        }
    }
}

/// MJPEG frames to an H.264 MP4 with AVAssetWriter.
enum TimelapseExporter {
    static func write(_ clip: TimelapsePlayerView.Clip, to url: URL) async throws {
        try await Task.detached(priority: .utility) {
            try encode(clip, to: url)
        }.value
    }

    private static func encode(_ clip: TimelapsePlayerView.Clip, to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        // H.264 wants even dimensions.
        let width = Int(clip.index.width) & ~1
        let height = Int(clip.index.height) & ~1
        guard width > 0, height > 0 else { throw TimelapseError.empty }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: width * height * 4],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? TimelapseError.writer }
        writer.startSession(atSourceTime: .zero)
        let timescale = CMTimeScale(600)
        let perFrame = CMTime(value: CMTimeValue(Double(timescale) / clip.fps), timescale: timescale)
        for i in 0..<clip.count {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.005)
                if writer.status == .failed { throw writer.error ?? TimelapseError.writer }
            }
            guard let jpeg = clip.jpeg(i), let image = UIImage(data: jpeg)?.cgImage,
                  let pool = adaptor.pixelBufferPool else { continue }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                       bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                       space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let time = CMTimeMultiply(perFrame, multiplier: Int32(i))
            if !adaptor.append(buffer, withPresentationTime: time) {
                throw writer.error ?? TimelapseError.writer
            }
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed { throw writer.error ?? TimelapseError.writer }
    }
}
