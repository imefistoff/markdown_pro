import SwiftUI
import WebKit
import MarkdownProCore

/// A text selection captured in the rendered document, with W3C
/// TextQuoteSelector context so it can be re-anchored later.
struct ReviewSelection: Equatable {
    var quote: String
    var prefix: String
    var suffix: String
}

/// WKWebView accepts file drags itself and would navigate to the dropped file.
/// Not registering lets the drag reach the window's own drop handler.
final class NonDropWebView: WKWebView {
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
}

/// A rendered document, in Review and in the document tabs: renderer.html
/// (marked + highlight.js + mermaid, all local) plus the annotation layer,
/// bridged over the "review" script-message handler.
struct ReviewWebView: NSViewRepresentable {
    @AppStorage(DocumentWidth.key, store: ScratchRun.defaults) private var width = DocumentWidth.fit
    let markdown: String
    let baseURL: URL?
    /// Current-round open annotations, painted as highlights.
    let annotations: [MarkdownProCore.Annotation]
    /// Cross-round diff to decorate; nil when the Changes toggle is off.
    let changes: LineDiff.Changes?
    /// Bumped by the view each time it wants the document scrolled to `changeIndex`.
    let changeScrollSeq: Int
    let changeIndex: Int
    var onSelection: (ReviewSelection) -> Void
    var onAnnotationClicked: (Int64) -> Void
    var onAnchors: ([Int64: Bool]) -> Void
    var onChangeCount: (Int) -> Void
    var isVisible = true
    /// Off while the file has another place for comments.
    var canComment = true
    /// Where to scroll once the document has rendered for the first time.
    var initialScroll: Double = 0
    var onScroll: (Double) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "review")
        // Runs apart from the page's own scripts, which the document can't add to anyway.
        configuration.userContentController.addUserScript(WKUserScript(
            source: "addEventListener('scroll', () => webkit.messageHandlers.scroll.postMessage(scrollY), { passive: true })",
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        configuration.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "scroll")
        let webView = NonDropWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = webView
        if let rendererURL = Bundle.main.url(forResource: "renderer", withExtension: "html") {
            // Read access to / lets the page load local images referenced by docs.
            webView.loadFileURL(rendererURL, allowingReadAccessTo: URL(fileURLWithPath: "/"))
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        webView.isHidden = !isVisible
        context.coordinator.parent = self
        context.coordinator.push(markdown: markdown, baseURL: baseURL, annotations: annotations,
                                  changes: changes, changeScrollSeq: changeScrollSeq, changeIndex: changeIndex)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        // The content controller retains the handlers; break the cycles.
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "review")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "scroll", contentWorld: .defaultClient)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: ReviewWebView
        weak var webView: WKWebView?
        private var pageLoaded = false
        private var lastRendered: String?
        private var lastCanComment = true
        private var lastWidth: Double?
        private var lastAnnotationsJSON: String?
        private var lastChangesJSON: String?
        private var lastChangeScrollSeq = 0

        init(_ parent: ReviewWebView) {
            self.parent = parent
        }

        func push(markdown: String, baseURL: URL?, annotations: [MarkdownProCore.Annotation],
                  changes: LineDiff.Changes?, changeScrollSeq: Int, changeIndex: Int) {
            guard pageLoaded, let webView else { return }
            if parent.width != lastWidth {
                lastWidth = parent.width
                webView.setDocumentWidth(parent.width)
            }

            // Render first so annotations anchor against the CURRENT DOM. Setting
            // annotations against the old DOM (before a re-render) briefly flashes
            // them "Unanchored" until renderMarkdown's trailing __reviewRepaint()
            // corrects them.
            let key = (baseURL?.path ?? "") + "|" + markdown
            if key != lastRendered {
                // Diagrams change the height, so scroll only after they are drawn.
                let scroll = lastRendered == nil ? parent.initialScroll : 0
                lastRendered = key
                webView.callAsyncJavaScript(
                    "await window.renderMarkdown(markdown, base); if (y > 0) window.scrollTo(0, y);",
                    arguments: ["markdown": markdown, "base": baseURL?.absoluteString ?? "", "y": scroll],
                    in: nil, in: .page)
            }
            if parent.canComment != lastCanComment {
                lastCanComment = parent.canComment
                webView.evaluateJavaScript("window.setCommentsEnabled(\(parent.canComment))")
            }

            let list = annotations.map { a -> [String: Any] in
                ["id": a.id, "quote": a.quote, "prefix": a.prefix, "suffix": a.suffix]
            }
            if let data = try? JSONSerialization.data(withJSONObject: list) {
                let json = String(decoding: data, as: UTF8.self)
                if json != lastAnnotationsJSON {
                    lastAnnotationsJSON = json
                    webView.evaluateJavaScript("window.setReviewAnnotations(\(json))")
                }
            }

            let changesJSON: String
            if let changes {
                let payload: [String: Any] = [
                    "ranges": changes.ranges.map {
                        ["start": $0.startLine, "end": $0.endLine,
                         "kind": $0.kind == .modified ? "modified" : "added"]
                    },
                    "removedAfter": changes.removedAfter,
                ]
                let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("null".utf8)
                changesJSON = String(decoding: data, as: UTF8.self)
            } else {
                changesJSON = "null"
            }
            if changesJSON != lastChangesJSON {
                lastChangesJSON = changesJSON
                webView.evaluateJavaScript("window.setReviewChanges(\(changesJSON))")
            }
            if changeScrollSeq != lastChangeScrollSeq {
                lastChangeScrollSeq = changeScrollSeq
                if changeIndex >= 0 {
                    webView.evaluateJavaScript("window.scrollToChange(\(changeIndex))")
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            pageLoaded = true
            push(markdown: parent.markdown, baseURL: parent.baseURL, annotations: parent.annotations,
                 changes: parent.changes, changeScrollSeq: parent.changeScrollSeq, changeIndex: parent.changeIndex)
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            if message.name == "scroll" {
                if let y = message.body as? Double { parent.onScroll(y) }
                return
            }
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
            switch type {
            case "selection":
                let selection = ReviewSelection(quote: body["quote"] as? String ?? "",
                                                prefix: body["prefix"] as? String ?? "",
                                                suffix: body["suffix"] as? String ?? "")
                guard !selection.quote.isEmpty else { return }
                parent.onSelection(selection)
            case "annotationClicked":
                if let id = body["id"] as? Int { parent.onAnnotationClicked(Int64(id)) }
            case "anchors":
                guard let map = body["anchored"] as? [String: Bool] else { return }
                var anchored: [Int64: Bool] = [:]
                for (key, value) in map {
                    if let id = Int64(key) { anchored[id] = value }
                }
                parent.onAnchors(anchored)
            case "changeCount":
                parent.onChangeCount(body["count"] as? Int ?? 0)
            default:
                break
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
