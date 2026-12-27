import SwiftUI
import WebKit

/// WKWebView accepts file drags itself and would navigate to the dropped file.
/// Not registering lets the drag reach the window's own drop handler.
final class NonDropWebView: WKWebView {
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
}

/// Renders markdown via the bundled renderer.html (marked + highlight.js
/// + mermaid, all local — no network). Content is passed in with
/// callAsyncJavaScript after the page loads.
struct MarkdownWebView: NSViewRepresentable {
    let markdown: String
    /// Directory of the source file, used so relative image paths resolve.
    let baseURL: URL?
    @AppStorage(DocumentWidth.key, store: ScratchRun.defaults) private var width = DocumentWidth.fit
    var isVisible = true
    /// Where to scroll once the document has rendered for the first time.
    var initialScroll: Double = 0
    var onScroll: (Double) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(initialScroll: initialScroll)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // Runs apart from the page's own scripts, which the document can't add to anyway.
        configuration.userContentController.addUserScript(WKUserScript(
            source: "addEventListener('scroll', () => webkit.messageHandlers.scroll.postMessage(scrollY), { passive: true })",
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        configuration.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "scroll")
        let webView = NonDropWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground") // let SwiftUI background through
        context.coordinator.webView = webView

        if let rendererURL = Bundle.main.url(forResource: "renderer", withExtension: "html") {
            // Read access to / lets the page load local images referenced by docs.
            webView.loadFileURL(rendererURL, allowingReadAccessTo: URL(fileURLWithPath: "/"))
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        webView.isHidden = !isVisible
        context.coordinator.onScroll = onScroll
        context.coordinator.width = width
        context.coordinator.render(markdown: markdown, baseURL: baseURL)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onScroll: (Double) -> Void = { _ in }
        private var initialScroll: Double
        var width = DocumentWidth.fit {
            didSet { if pageLoaded, width != oldValue { webView?.setDocumentWidth(width) } }
        }
        weak var webView: WKWebView?
        private var pageLoaded = false
        private var pending: (markdown: String, baseURL: URL?)?
        private var lastRendered: String?

        init(initialScroll: Double) {
            self.initialScroll = initialScroll
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let y = message.body as? Double { onScroll(y) }
        }

        func render(markdown: String, baseURL: URL?) {
            guard pageLoaded else {
                pending = (markdown, baseURL)
                return
            }
            let key = (baseURL?.path ?? "") + "|" + markdown
            guard key != lastRendered else { return }
            lastRendered = key
            // Diagrams change the height, so scroll only after they are drawn.
            webView?.callAsyncJavaScript(
                "await window.renderMarkdown(markdown, base); if (y > 0) window.scrollTo(0, y);",
                arguments: ["markdown": markdown, "base": baseURL?.absoluteString ?? "", "y": initialScroll],
                in: nil, in: .page)
            initialScroll = 0
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            pageLoaded = true
            webView.setDocumentWidth(width)
            if let pending {
                self.pending = nil
                render(markdown: pending.markdown, baseURL: pending.baseURL)
            }
        }

        // Open clicked links in the default browser instead of navigating the view.
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
