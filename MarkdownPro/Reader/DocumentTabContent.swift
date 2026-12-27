import SwiftUI
import MarkdownProCore

/// One document tab: the rendered file, and once it has comments, the comments
/// panel and a bar to send them to an agent and show what came back.
struct DocumentTabContent: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var runner = ClaudeRunner.shared
    let docs: DocumentsModel
    let path: String
    let isActive: Bool

    @State private var annotations: [MarkdownProCore.Annotation] = []
    @State private var anchored: [Int64: Bool] = [:]
    @State private var pendingSelection: ReviewSelection?
    @State private var editingAnnotation: MarkdownProCore.Annotation?
    @State private var scrollTarget: Int64?
    @State private var changes: LineDiff.Changes?
    @State private var showsChanges = true
    @State private var changeCount = 0
    @State private var changeIndex = -1
    @State private var changeScrollSeq = 0
    @State private var appIsActive = NSApp.isActive

    private var document: LinkedDocument? { store.fileDocuments[path] }
    private var openComments: [MarkdownProCore.Annotation] { annotations.open(in: document?.round ?? 1) }
    /// Set while the file waits for a verdict; its comments belong there.
    private var inReview: Repository.ReviewQueueItem? {
        // Agents may spell the path differently, such as /private/tmp for /tmp.
        let file = URL(fileURLWithPath: path).standardizedFileURL
        return store.reviewQueue.first { URL(fileURLWithPath: $0.document.path).standardizedFileURL == file }
    }
    private var hasUnseenChanges: Bool { isActive && appIsActive && document?.state == .changesDone }

    var body: some View {
        let showsComments = inReview == nil
            && (pendingSelection != nil || !openComments.isEmpty || document?.state != nil)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ReviewWebView(markdown: docs.texts[path]?.markdown ?? "",
                              baseURL: URL(fileURLWithPath: path).deletingLastPathComponent(),
                              annotations: inReview == nil ? openComments : [],
                              changes: showsChanges ? changes : nil,
                              changeScrollSeq: changeScrollSeq,
                              changeIndex: changeIndex,
                              onSelection: { if editingAnnotation == nil { pendingSelection = $0 } },
                              onAnnotationClicked: { scrollTarget = $0 },
                              onAnchors: { anchored = $0 },
                              onChangeCount: { changeCount = $0 },
                              isVisible: isActive,
                              canComment: inReview == nil,
                              initialScroll: docs.scrollPositions[path] ?? 0,
                              onScroll: { docs.scrollPositions[path] = $0 })
                if let inReview {
                    bar { reviewBar(inReview) }
                } else if let document, document.state != nil || !openComments.isEmpty {
                    bar { changesBar(document) }
                }
            }
            if showsComments {
                Divider()
                CommentsPanel(round: document?.round ?? 1, annotations: annotations, anchored: anchored,
                              pendingSelection: $pendingSelection, editingAnnotation: $editingAnnotation,
                              scrollTarget: $scrollTarget) { selection, comment in
                    store.commentOnFile(path: path, selection: selection, comment: comment)
                }
                .frame(width: 300)
            }
        }
        .onAppear { reload(document) }
        .onReceive(store.$fileDocuments) { reload($0[path]) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in appIsActive = true }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in appIsActive = false }
        .onChange(of: hasUnseenChanges, initial: true) { _, unseen in
            if unseen, let document { store.markChangesSeen(documentId: document.id) }
        }
    }

    private func reload(_ document: LinkedDocument?) {
        annotations = document.map { store.annotations(documentId: $0.id) } ?? []
        switch document?.state {
        case .changesDone, .changesSeen:
            changes = document.map { store.roundChanges(documentId: $0.id) }
        default:
            changes = nil
            showsChanges = true
            changeIndex = -1
        }
    }

    private func jumpToChange(_ step: Int) {
        guard changeCount > 0 else { return }
        changeIndex = changeIndex < 0 ? (step > 0 ? 0 : changeCount - 1)
                                      : (changeIndex + step + changeCount) % changeCount
        changeScrollSeq += 1
    }

    // MARK: - Bar

    private func bar(@ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10, content: content)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        }
    }

    private func status(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .accessibilityIdentifier("fileChangesStatus")
    }

    @ViewBuilder
    private func reviewBar(_ item: Repository.ReviewQueueItem) -> some View {
        status("This file is waiting for your verdict in Review")
        Spacer()
        Button("Open in Review") { store.openInReview(documentId: item.id) }
    }

    @ViewBuilder
    private func changesBar(_ document: LinkedDocument) -> some View {
        let count = openComments.count
        if document.state == .changesRequested {
            waitingBar(document)
        } else if count > 0 {
            status("\(count) comment\(count == 1 ? "" : "s")")
            Spacer()
            handOverButtons(document)
            if ClaudeRunner.isAvailable {
                Button("Update") { store.updateFile(document) }
                    .buttonStyle(.borderedProminent)
                    .help("Claude makes the changes in the background")
                    .accessibilityIdentifier("updateFileButton")
            }
        } else {
            status(changeCount > 0 ? "Changes done · \(changeCount) change\(changeCount == 1 ? "" : "s")" : "Changes done")
            Spacer()
            if showsChanges, changeCount > 0 {
                Button { jumpToChange(-1) } label: { Image(systemName: "chevron.up") }
                    .help("Previous Change")
                Button { jumpToChange(1) } label: { Image(systemName: "chevron.down") }
                    .help("Next Change")
            }
            Button(showsChanges ? "Hide Changes" : "Show Changes") { showsChanges.toggle() }
            Button("Done") { store.dismissChanges(documentId: document.id) }
                .help("Close the comments and go back to reading")
        }
    }

    @ViewBuilder
    private func waitingBar(_ document: LinkedDocument) -> some View {
        let run = runner.statuses[document.id]
        if case .running(let since) = run {
            ProgressView().controlSize(.small)
            status("Claude is working…")
            Text(since, style: .timer)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Button("Stop") { runner.stop(document.id) }
                .help("Stop Claude. Edits already made to the file stay.")
        } else {
            if case .failed(let reason) = run {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                status(reason).help(reason)
            } else {
                status("Waiting since \((document.updatedAt ?? document.createdAt).formatted(date: .omitted, time: .shortened))")
            }
            Spacer()
            Button("Cancel") { store.cancelFileChanges(documentId: document.id) }
                .help("Stop waiting. Your comments stay.")
            handOverButtons(document)
            if ClaudeRunner.isAvailable {
                Button(run == nil ? "Update" : "Try Again") { store.updateFile(document) }
                    .buttonStyle(.borderedProminent)
                    .help("Claude makes the changes in the background")
            }
        }
    }

    /// The ways to have the changes made outside the app; a menu where they don't fit.
    private func handOverButtons(_ document: LinkedDocument) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                copyButton(document)
                desktopButton(document)
            }
            .fixedSize()
            Menu("More") {
                copyButton(document)
                desktopButton(document)
            }
            .fixedSize()
        }
    }

    @ViewBuilder
    private func desktopButton(_ document: LinkedDocument) -> some View {
        if ClaudeDesktop.isInstalled {
            Button("Open in Claude Desktop") { store.requestFileChanges(document, handOver: ClaudeDesktop.open) }
                .help("Open a new chat with the request written, ready to send")
        }
    }

    private func copyButton(_ document: LinkedDocument) -> some View {
        Button("Copy Request") { store.requestFileChanges(document, handOver: ClaudeDesktop.copy) }
            .help("Paste it into an open chat, or into any agent that has the MCP server")
            .accessibilityIdentifier("copyRequestButton")
    }
}

/// Marks a file as waiting for an agent's changes, or as changed and not opened yet.
struct ChangeDot: View {
    let state: DocumentState?

    var body: some View {
        if state == .changesRequested {
            dot(.orange, "Waiting for changes")
        } else if state == .changesDone {
            dot(.green, "Changes done")
        }
    }

    private func dot(_ color: Color, _ label: String) -> some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .help(label)
            .accessibilityLabel(label)
    }
}
