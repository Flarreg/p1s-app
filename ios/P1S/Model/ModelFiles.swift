import Foundation
import UniformTypeIdentifiers

/// The model files the app opens, and which screen each one goes to.
///
/// A sliced 3MF opens on Print a file, where every print setting can be
/// changed. Everything else (an unsliced 3MF, STL, OBJ, STEP, PLY, OFF, AMF,
/// glTF, GLB, or a ZIP, TAR or GZ of them) goes through the same steps as an
/// Explore download: unpack, convert to STL if needed, slice, save.
enum ModelFiles {
    static let extensions: Set<String> = [
        "3mf", "stl", "obj", "step", "stp", "ply", "off", "amf", "gltf", "glb",
        "zip", "tar", "tgz", "gz",
    ]

    /// For file pickers. `.data` keeps every file selectable, so a download
    /// with an odd name can still be tried.
    static let importTypes: [UTType] = [.threeMF, .zip, .gzip, .data]

    static func isModelFile(_ name: String) -> Bool {
        extensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// Only a `.3mf` can be sliced already, so other files skip the check
    /// (it copies the whole file into Rust).
    static func isSliced(_ data: Data, name: String) -> Bool {
        guard name.lowercased().hasSuffix(".3mf") else { return false }
        return exploreSniffFile(fileName: name, bytes: data) == .sliced
    }

    /// Reads a file that was shared, opened or dropped. Read it straight
    /// away: the system may remove a temporary copy soon after.
    static func read(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url)
    }

    /// Sends the file to the screen that handles it.
    @MainActor
    static func open(_ data: Data, name: String, router: Router) {
        let pending = Router.PendingPrint(data: data, name: name)
        if isSliced(data, name: name) {
            router.incomingData = pending
            router.section = .print
        } else {
            router.incomingModel = pending
            router.section = .explore
        }
    }
}
