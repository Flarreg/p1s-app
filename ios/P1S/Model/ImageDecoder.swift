import ImageIO
import SwiftUI
import UIKit

/// Decodes images at the size they are drawn, not the size they were saved.
///
/// `UIImage(data:)` keeps the compressed bytes and decodes the full bitmap
/// lazily on the main thread the first time the image is drawn. A 1920 x 1080
/// frame is about 8 MB of bitmap; a 2000 px model render is 16 MB. ImageIO's
/// thumbnail path decodes straight to the target size, and
/// `kCGImageSourceShouldCacheImmediately` makes it do so on the calling
/// thread, so the main thread only ever receives a ready-to-draw bitmap.
enum ImageDecoder {
    static func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixel)),
        ] as CFDictionary
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        // Also into the pixel format the screen draws directly: otherwise
        // Core Animation can still convert (copy) the bitmap on the main
        // thread the first time it's shown, which counts against the frame.
        let image = UIImage(cgImage: cgImage)
        return image.preparingForDisplay() ?? image
    }
}

/// A small in-memory image cache shared by the library, the print sheet and
/// Explore. `NSCache` empties itself when iOS sends a memory warning, which
/// matters on a 4 GB iPad running the camera stream at the same time.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    private let cache = NSCache<NSString, UIImage>()

    private init() {
        // About 48 MB of decoded bitmaps: roughly 75 Explore cards at
        // 560 x 340 px, or 300 library tiles at 200 x 200 px.
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 400
    }

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func insert(_ image: UIImage, for key: String) {
        cache.setObject(image, forKey: key as NSString, cost: Self.cost(of: image))
    }

    func remove(_ key: String) {
        cache.removeObject(forKey: key as NSString)
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    private static func cost(of image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 1 }
        return cg.bytesPerRow * cg.height
    }
}

/// A remote thumbnail that loads once, decodes off the main thread at the
/// drawn size, and is kept in `ImageCache`. Leaving the screen cancels the
/// download. This replaces `AsyncImage`, which has no memory cache, decodes
/// at full size and starts over each time a card scrolls back into view.
struct RemoteThumbnail<Placeholder: View>: View {
    let url: URL?
    /// Height in points; the width follows the layout.
    let height: CGFloat
    let placeholder: (_ failed: Bool) -> Placeholder

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var failed = false

    init(url: URL?, height: CGFloat, @ViewBuilder placeholder: @escaping (_ failed: Bool) -> Placeholder) {
        self.url = url
        self.height = height
        self.placeholder = placeholder
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            } else {
                placeholder(failed)
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else { failed = true; return }
        let key = url.absoluteString
        if let cached = ImageCache.shared.image(for: key) {
            image = cached
            return
        }
        // Cards are at most about 300 pt wide on an iPad in landscape; decode
        // for the longer of that and the height, at the screen's scale.
        let maxPixel = max(300, height * 1.8) * displayScale
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                failed = true
                return
            }
            let decoded = await Task.detached(priority: .utility) {
                ImageDecoder.downsample(data, maxPixel: maxPixel)
            }.value
            try Task.checkCancellation()
            guard let decoded else { failed = true; return }
            ImageCache.shared.insert(decoded, for: key)
            withAnimation(.dsSpring) { image = decoded }
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                failed = true
            }
        }
    }
}
