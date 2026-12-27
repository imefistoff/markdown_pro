import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One image attached to a task. `number` is the N in the description's
/// `[image N]` marker. It comes from the file name, so it never shifts when
/// another image goes away.
public struct TaskImage: Identifiable, Hashable, Sendable {
    public let number: Int
    public let url: URL

    public var id: URL { url }
    public var marker: String { Self.marker(number) }

    public static func marker(_ number: Int) -> String { "[image \(number)]" }
}

public enum TaskImageError: Error, Equatable, CustomStringConvertible {
    case notAnImage
    case taskNotFound(Int64)

    public var description: String {
        switch self {
        case .notAnImage: "the data is not an image this Mac can read"
        case .taskNotFound(let id): "task \(id) not found"
        }
    }
}

/// Image files on disk: `<database folder>/attachments/<task uuid>/<N>.<ext>`.
/// Keyed by uuid, not row id: SQLite reuses the id of a deleted last task, and
/// Dev and Test share a folder, so an id would show one task's images on another.
/// The files stay on this Mac; they are neither synced nor exported.
enum TaskImageFiles {
    private static let extensions: Set<String> = ["png", "jpg", "jpeg", "tiff"]

    static func list(in directory: URL) -> [TaskImage] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            guard extensions.contains(url.pathExtension.lowercased()),
                  let number = Int(url.deletingPathExtension().lastPathComponent) else { return nil }
            return TaskImage(number: number, url: url)
        }
        .sorted { $0.number < $1.number }
    }

    static func add(_ data: Data, to directory: URL) throws -> TaskImage {
        let (bytes, ext) = try storable(data)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let number = (list(in: directory).last?.number ?? 0) + 1
        let url = directory.appendingPathComponent("\(number).\(ext)")
        try bytes.write(to: url, options: .withoutOverwriting)
        return TaskImage(number: number, url: url)
    }

    /// PNG and JPEG are kept byte for byte; everything else becomes PNG.
    private static func storable(_ data: Data) throws -> (Data, String) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw TaskImageError.notAnImage }
        if type == UTType.png.identifier { return (data, "png") }
        if type == UTType.jpeg.identifier { return (data, "jpg") }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            throw TaskImageError.notAnImage
        }
        // Carries the orientation over, so a rotated HEIC photo stays upright.
        CGImageDestinationAddImage(destination, image, CGImageSourceCopyPropertiesAtIndex(source, 0, nil))
        guard CGImageDestinationFinalize(destination) else { throw TaskImageError.notAnImage }
        return (output as Data, "png")
    }
}
