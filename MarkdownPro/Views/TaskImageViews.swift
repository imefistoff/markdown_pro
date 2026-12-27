import SwiftUI
import AppKit
import ImageIO
import MarkdownProCore

/// An image shown in the strip: already on disk (task details), or still in
/// memory because the task doesn't exist yet (the New Task sheet).
struct StripImage: Identifiable, Hashable {
    enum Source: Hashable {
        case file(URL)
        case data(Data)
    }

    let number: Int
    let source: Source

    var id: Int { number }
    var label: String { "image \(number)" }

    init(_ image: TaskImage) {
        number = image.number
        source = .file(image.url)
    }

    init(number: Int, data: Data) {
        self.number = number
        source = .data(data)
    }

    func load() -> NSImage? {
        switch source {
        case .file(let url): NSImage(contentsOf: url)
        case .data(let data): NSImage(data: data)
        }
    }

    /// Decodes at thumbnail size, so a strip of large screenshots stays cheap.
    func thumbnail(maxPixels: Int) -> NSImage? {
        let imageSource: CGImageSource? = switch source {
        case .file(let url): CGImageSourceCreateWithURL(url as CFURL, nil)
        case .data(let data): CGImageSourceCreateWithData(data as CFData, nil)
        }
        guard let imageSource else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}

/// The row of labelled images under a description. Clicking one opens it.
struct TaskImageStrip: View {
    let images: [StripImage]
    @State private var preview: StripImage?

    var body: some View {
        if !images.isEmpty {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(images) { image in
                        Button { preview = image } label: { TaskImageThumbnail(image: image) }
                            .buttonStyle(.plain)
                            .help("Open \(image.label)")
                            .accessibilityLabel(image.label)
                            .accessibilityIdentifier("taskImage-\(image.number)")
                    }
                }
                .padding(.vertical, 2)
            }
            .sheet(item: $preview) { ImagePreviewSheet(images: images, current: $0) }
        }
    }
}

private struct TaskImageThumbnail: View {
    let image: StripImage
    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5))
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 140, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            Text(image.label).font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .task(id: image) { thumbnail = image.thumbnail(maxPixels: 320) }
    }
}

/// Full-size preview. The arrow keys step through the task's images.
struct ImagePreviewSheet: View {
    let images: [StripImage]
    @State var current: StripImage
    @Environment(\.dismiss) private var dismiss

    private var index: Int { images.firstIndex { $0.id == current.id } ?? 0 }

    var body: some View {
        VStack(spacing: 12) {
            if let image = current.load() {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 900, maxHeight: 600)
            } else {
                ContentUnavailableView("Could not load \(current.label)", systemImage: "photo")
            }
            HStack {
                Text(current.label).foregroundStyle(.secondary)
                Spacer()
                if images.count > 1 {
                    Button { current = images[index - 1] } label: { Image(systemName: "chevron.left") }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        .disabled(index == 0)
                        .help("Previous image")
                    Button { current = images[index + 1] } label: { Image(systemName: "chevron.right") }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        .disabled(index >= images.count - 1)
                        .help("Next image")
                }
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 420, minHeight: 240)
        .accessibilityIdentifier("imagePreview")
    }
}
