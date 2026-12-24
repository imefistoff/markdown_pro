import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A plain-text editor that also accepts pasted images. SwiftUI's `TextEditor`
/// can't: its text view takes Cmd+V before `.onPasteCommand` sees it, reads
/// only text, and never exposes the cursor.
struct DescriptionEditor: NSViewRepresentable {
    @Binding var text: String
    var font: NSFont = .preferredFont(forTextStyle: .body)
    /// Stores the images and returns the text to insert at the cursor, or nil
    /// to insert nothing.
    let onPasteImages: ([Data]) -> String?
    /// Runs once the inserted text has reached `text`.
    var onImagesInserted: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ImagePastingTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .textColor
        textView.font = font
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityIdentifier("descriptionEditor")
        textView.string = text

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? ImagePastingTextView else { return }
        textView.onPasteImages = { [coordinator = context.coordinator] in coordinator.parent.onPasteImages($0) }
        textView.onImagesInserted = { [coordinator = context.coordinator] in coordinator.parent.onImagesInserted() }
        // Never replace text an input method is still composing.
        if textView.string != text, !textView.hasMarkedText() {
            let cursor = min(textView.selectedRange().location, (text as NSString).length)
            textView.string = text
            textView.setSelectedRange(NSRange(location: cursor, length: 0))
            textView.undoManager?.removeAllActions(withTarget: textView)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: DescriptionEditor
        init(_ parent: DescriptionEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }
    }
}

final class ImagePastingTextView: NSTextView {
    var onPasteImages: ([Data]) -> String? = { _ in nil }
    var onImagesInserted: () -> Void = {}
    /// Replaced in tests, so they leave the real clipboard alone.
    var pasteSource: NSPasteboard = .general

    override func paste(_ sender: Any?) {
        let images = pasteSource.pastedImages()
        guard !images.isEmpty else { return super.paste(sender) }
        guard let marker = onPasteImages(images) else { return }
        insertText(marker, replacementRange: selectedRange())
        onImagesInserted()
    }

    /// Without this the Paste menu item is disabled for an image, and Cmd+V
    /// never gets as far as `paste`.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), isEditable, pasteSource.hasPastedImages { return true }
        return super.validateUserInterfaceItem(item)
    }
}

extension NSPasteboard {
    private enum ImageSource {
        case files([URL])
        case image
    }

    /// Image files copied in Finder, else a copied image. Nil when the clipboard
    /// also has plain text (a copied spreadsheet range carries a picture of
    /// itself), so text still pastes. Cheap: menus ask on every validation.
    private var imageSource: ImageSource? {
        let files = (readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !files.isEmpty {
            let images = files.filter(\.isReadableImage)
            return images.isEmpty ? nil : .files(images)
        }
        if let text = string(forType: .string), !text.isEmpty { return nil }
        return NSImage.canInit(with: self) ? .image : nil
    }

    var hasPastedImages: Bool { imageSource != nil }

    /// The images a paste should attach.
    func pastedImages() -> [Data] {
        switch imageSource {
        case .files(let files): files.compactMap { try? Data(contentsOf: $0) }
        case .image:
            (data(forType: .png) ?? data(forType: .tiff) ?? NSImage(pasteboard: self)?.tiffRepresentation).map { [$0] } ?? []
        case nil: []
        }
    }
}

private extension URL {
    /// Reads the header only. False for SVG and others ImageIO can't decode,
    /// which then paste as a path like any other file.
    var isReadableImage: Bool {
        guard UTType(filenameExtension: pathExtension)?.conforms(to: .image) == true,
              let source = CGImageSourceCreateWithURL(self as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }
}
