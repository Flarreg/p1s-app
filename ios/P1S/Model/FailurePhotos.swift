import UIKit

/// One camera picture per failed print, saved with its History entry, so
/// the cause can be seen afterwards. Taken by `PrinterModel` when it sees a
/// print fail, which may be when the app next opens rather than at the
/// moment it failed: the file's date says when it was taken.
enum FailurePhotos {
    private static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("failure-photos", isDirectory: true)
    }

    private static func url(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).jpg") }
    private static func busyURL(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).busy") }
    private static func lateURL(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).late") }

    /// `late`: the app didn't see the moment it failed (it was closed or
    /// not connected), so the picture shows the plate some time after.
    static func save(_ image: UIImage, for id: UUID, late: Bool) {
        guard let data = image.jpegData(compressionQuality: 0.8) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: url(id), options: .atomic)
        try? FileManager.default.removeItem(at: busyURL(id))
        if late { FileManager.default.createFile(atPath: lateURL(id).path, contents: Data()) }
    }

    static func wasTakenLate(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: lateURL(id).path) }

    /// The camera couldn't be read (another app had it, or it didn't
    /// answer), so History can say why there's no picture.
    static func markUnavailable(_ id: UUID) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: busyURL(id).path, contents: Data())
    }

    static func image(_ id: UUID) -> UIImage? { UIImage(contentsOfFile: url(id).path) }

    static func hasPhoto(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: url(id).path) }

    static func wasUnavailable(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: busyURL(id).path) }

    static func takenAt(_ id: UUID) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url(id).path))?[.modificationDate] as? Date
    }

    static func remove(_ ids: some Sequence<UUID>) {
        for id in ids {
            try? FileManager.default.removeItem(at: url(id))
            try? FileManager.default.removeItem(at: busyURL(id))
            try? FileManager.default.removeItem(at: lateURL(id))
        }
    }

    static func removeAll() { try? FileManager.default.removeItem(at: folder) }
}
