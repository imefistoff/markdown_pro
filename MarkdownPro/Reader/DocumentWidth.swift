import SwiftUI
import WebKit

/// How wide the text column of a rendered document may get. Shared by the
/// document tabs and Review, and remembered across launches.
enum DocumentWidth {
    static let key = "documentWidth"
    /// The column fills the window.
    static let fit = 0.0
    static let range = 500.0...1600.0
    /// Where the slider starts when "Fit to window" is turned off.
    static let initial = 860.0
}

extension WKWebView {
    /// Needs renderer.html to have loaded.
    func setDocumentWidth(_ width: Double) {
        let value = width == DocumentWidth.fit ? "none" : "\(Int(width))px"
        evaluateJavaScript("document.documentElement.style.setProperty('--doc-width', '\(value)')")
    }
}

/// Opens the width setting: fit to the window, or a fixed maximum.
struct DocumentWidthButton: View {
    @AppStorage(DocumentWidth.key, store: ScratchRun.defaults) private var width = DocumentWidth.fit
    @State private var isOpen = false

    private var fits: Binding<Bool> {
        Binding { width == DocumentWidth.fit } set: { width = $0 ? DocumentWidth.fit : DocumentWidth.initial }
    }

    var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            Image(systemName: "arrow.left.and.right")
        }
        .help("Document Width")
        .accessibilityLabel("Document Width")
        .accessibilityIdentifier("documentWidthButton")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Fit to window", isOn: fits)
                HStack {
                    Slider(value: Binding {
                        width == DocumentWidth.fit ? DocumentWidth.range.upperBound : width
                    } set: {
                        width = $0.rounded()
                    }, in: DocumentWidth.range) {
                        Text("Maximum width")
                    }
                    .labelsHidden()
                    Text(width == DocumentWidth.fit ? "Full" : "\(Int(width)) px")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .trailing)
                }
            }
            .padding(14)
            .frame(width: 270)
        }
    }
}
