import SwiftUI
import MarkdownProCore

/// The review queue + annotation surface: pick a proposal on the left,
/// comment inline on the right, issue a verdict at the bottom.
struct ReviewCenterView: View {
    @EnvironmentObject private var store: Store
    @State private var selectedId: Int64?
    /// The document changes were just requested on, until its request is handed over.
    @State private var sentBack: LinkedDocument?

    private var current: Repository.ReviewQueueItem? {
        store.manualReviewDocument
            ?? store.reviewQueue.first { $0.id == selectedId }
            ?? store.reviewQueue.first
    }

    var body: some View {
        HSplitView {
            queue
                .frame(minWidth: 220, idealWidth: 260, maxWidth: 340)
            if let item = current {
                ReviewDocumentView(item: item,
                                   allowsVerdict: item.document.kind.isReviewable
                                       && item.document.state == .needsReview) { verdict in
                    if verdict == .requestChanges { sentBack = item.document }
                    selectedId = store.reviewQueue.first { $0.id != item.id }?.id
                    store.manualReviewDocument = nil
                }
                .id(item.id) // reset per-document state when switching
            } else {
                ContentUnavailableView("Nothing to review", systemImage: "checkmark.seal",
                                       description: Text("Proposals Claude submits will appear here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let sentBack { handOff(sentBack) }
        }
        .navigationTitle("Review")
    }

    /// Nothing tells the agent about the verdict, so offer it the request.
    private func handOff(_ document: LinkedDocument) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Text("Changes requested on “\(document.title)”")
                    .lineLimit(1)
                Spacer()
                Button("Copy Request") {
                    ClaudeDesktop.copy(ChangeRequest(document: document))
                    sentBack = nil
                }
                .help("Paste it into the chat that wrote the document, or into any agent with the MCP server")
                if ClaudeDesktop.isInstalled {
                    Button("Open in Claude Desktop") {
                        ClaudeDesktop.open(ChangeRequest(document: document))
                        sentBack = nil
                    }
                }
                Button { sentBack = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("requestHandOff")
    }

    // A manually-opened document outranks the whole queue; picking a queue row
    // must win it back — even a re-click of the already-selected row, which
    // `.onChange(of:)` would miss because the id doesn't change (#53 S1).
    private var selection: Binding<Int64?> {
        Binding(get: { selectedId }, set: { id in
            selectedId = id
            if id != nil { store.manualReviewDocument = nil }
        })
    }

    private var queue: some View {
        List(store.reviewQueue, selection: selection) { item in
            VStack(alignment: .leading, spacing: 3) {
                Text(item.document.title)
                    .font(.callout)
                    .lineLimit(2)
                    // Without fixedSize, a List row can propose a 1-line height
                    // and clip a 2-line title mid-word; this pins the full height.
                    .fixedSize(horizontal: false, vertical: true)
                    .help(item.document.title)
                Text(item.taskTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(item.taskTitle)
                HStack(spacing: 6) {
                    Text(item.projectName)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    if item.document.round > 1 {
                        Text("round \(item.document.round)")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.orange.opacity(0.2)))
                    }
                    Spacer()
                    Text((item.document.updatedAt ?? item.document.createdAt).timeAgo)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 2)
            .tag(item.id)
            .accessibilityIdentifier("reviewQueueRow-\(item.document.title)")
        }
        .listStyle(.inset)
    }
}
// Queue traversal: native List selection gives ↑/↓ arrow-key navigation,
// which covers the spec's "⌘↓/⌘↑ or click" intent with the platform-standard
// keys. Deliberate simplification — do not add custom ⌘-arrow handling.

/// One proposal: rendered document + comments panel + verdict bar.
private struct ReviewDocumentView: View {
    @EnvironmentObject private var store: Store
    let item: Repository.ReviewQueueItem
    /// False for a document opened on demand that no verdict applies to (a
    /// plan): it renders and annotates, but nothing may approve it.
    let allowsVerdict: Bool
    /// Called with nil when the document was discarded without a verdict.
    let onVerdict: (Repository.ReviewVerdict?) -> Void

    @State private var markdown = ""
    @State private var annotations: [MarkdownProCore.Annotation] = []
    @State private var anchored: [Int64: Bool] = [:]
    @State private var pendingSelection: ReviewSelection?
    @State private var editingAnnotation: MarkdownProCore.Annotation?
    @State private var scrollTarget: Int64?
    @State private var confirmReject = false
    @State private var confirmApproveWithComments = false
    @State private var confirmDiscard = false
    @State private var fileMissing = false
    @State private var navIndex = -1
    @State private var roundChanges: LineDiff.Changes = .none
    @State private var showChanges = false
    @State private var changeIndex = -1
    @State private var changeCount = 0
    @State private var changeScrollSeq = 0

    private var currentRound: Int { item.document.round }

    // Visual order for annotation-jump (⌥←/⌥→): current round first, then earlier.
    private var navAnnotations: [MarkdownProCore.Annotation] { currentComments + pastComments }
    /// Open comments made this round — painted in the doc, sent with the verdict.
    private var currentComments: [MarkdownProCore.Annotation] {
        annotations.open(in: currentRound)
    }
    /// Everything already handled: earlier rounds and addressed comments.
    private var pastComments: [MarkdownProCore.Annotation] {
        annotations.handled(in: currentRound)
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if fileMissing { missingFileBanner }
                ReviewWebView(markdown: markdown,
                              baseURL: URL(fileURLWithPath: item.document.path).deletingLastPathComponent(),
                              annotations: currentComments,
                              changes: showChanges ? roundChanges : nil,
                              changeScrollSeq: changeScrollSeq,
                              changeIndex: changeIndex,
                              onSelection: { if editingAnnotation == nil { pendingSelection = $0 } },
                              onAnnotationClicked: { scrollTarget = $0 },
                              onAnchors: { anchored = $0 },
                              onChangeCount: { changeCount = $0 })
                Divider()
                verdictBar
            }
            Divider()
            CommentsPanel(round: currentRound, annotations: annotations, anchored: anchored,
                          activeId: navAnnotations.indices.contains(navIndex) ? navAnnotations[navIndex].id : nil,
                          pendingSelection: $pendingSelection, editingAnnotation: $editingAnnotation,
                          scrollTarget: $scrollTarget) { selection, comment in
                store.addAnnotation(documentId: item.document.id, quote: selection.quote,
                                    prefix: selection.prefix, suffix: selection.suffix, comment: comment)
            }
            .frame(width: 300)
        }
        .onAppear(perform: load)
        // A resubmission bumps the round on the same document row; reload so
        // the rendered text can't go stale while this doc stays selected.
        .onChange(of: item.document.round) { _, _ in load() }
        .onChange(of: showChanges) { _, _ in changeIndex = -1 }
        // Claude may resolve an annotation without resubmitting (round unchanged);
        // the poll refreshes reviewQueue, so reload annotations to drop the
        // resolved one from the panel while the doc stays open.
        .onReceive(store.$reviewQueue) { _ in reloadAnnotations() }
        .confirmationDialog("Reject this proposal?", isPresented: $confirmReject) {
            Button("Reject — task returns to Todo", role: .destructive) { verdict(.reject) }
        } message: {
            Text("The proposal is marked rejected and its task drops back to Todo.")
        }
        .confirmationDialog("Approve with unsent comments?", isPresented: $confirmApproveWithComments) {
            Button("Approve — send \(currentComments.count) comments as FYI notes") { verdict(.approve) }
        } message: {
            Text("Claude sees them via get_review_feedback but no changes are requested.")
        }
        .confirmationDialog("Discard this document from review?", isPresented: $confirmDiscard) {
            Button("Discard — delete the review entry", role: .destructive) { discard() }
        } message: {
            Text("Removes the document\(annotations.isEmpty ? "" : " and its \(annotations.count) comment\(annotations.count == 1 ? "" : "s")") "
                 + "from Markdown Pro without a verdict. The file on disk is not touched. Cannot be undone.")
        }
    }

    /// A proposal whose file is gone (deleted worktree, moved repo) can't be
    /// meaningfully approved or rejected — point at Discard instead (#51).
    private var missingFileBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("This document’s file is missing")
                    .font(.callout.weight(.medium))
                Text(item.document.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("Discard…", role: .destructive) { confirmDiscard = true }
                .accessibilityIdentifier("discardBannerButton")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    private func load() {
        markdown = (try? String(contentsOfFile: item.document.path, encoding: .utf8))
            ?? "⚠️ Could not read `\(item.document.path)`"
        fileMissing = !FileManager.default.fileExists(atPath: item.document.path)
        annotations = store.annotations(documentId: item.document.id)
        navIndex = -1
        roundChanges = store.roundChanges(documentId: item.document.id)
        showChanges = false
        changeIndex = -1
        changeCount = 0
    }

    private func reloadAnnotations() {
        annotations = store.annotations(documentId: item.document.id)
    }

    private func verdict(_ v: Repository.ReviewVerdict) {
        store.applyVerdict(v, documentId: item.document.id)
        onVerdict(v)
    }

    /// Drop the document out of the queue entirely — the escape hatch for a
    /// proposal no verdict fits. Advances like a verdict does.
    private func discard() {
        store.removeDocument(id: item.document.id)
        onVerdict(nil)
    }

    // Cycle the "active" annotation and scroll the panel to it.
    private func jump(_ delta: Int) {
        let list = navAnnotations
        guard !list.isEmpty else { return }
        navIndex = navIndex < 0 ? (delta > 0 ? 0 : list.count - 1)
                                : (navIndex + delta + list.count) % list.count
        scrollTarget = list[navIndex].id
    }

    // Cycle the active change and scroll the document to it (mirrors jump(_:),
    // but drives the web view rather than the comments panel).
    private func jumpChange(_ delta: Int) {
        guard changeCount > 0 else { return }
        changeIndex = changeIndex < 0 ? (delta > 0 ? 0 : changeCount - 1)
                                      : (changeIndex + delta + changeCount) % changeCount
        changeScrollSeq += 1
    }

    private var verdictBar: some View {
        HStack(spacing: 10) {
            if !navAnnotations.isEmpty {
                Button { jump(-1) } label: { Image(systemName: "chevron.left") }
                    .keyboardShortcut(.leftArrow, modifiers: .option)
                    .help("Previous annotation (⌥←)")
                Text(navIndex >= 0 ? "\(navIndex + 1)/\(navAnnotations.count)" : "\(navAnnotations.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button { jump(1) } label: { Image(systemName: "chevron.right") }
                    .keyboardShortcut(.rightArrow, modifiers: .option)
                    .help("Next annotation (⌥→)")
                Divider().frame(height: 14)
            }
            if currentRound >= 2 {
                let hasDiff = !(roundChanges.ranges.isEmpty && roundChanges.removedAfter.isEmpty)
                Toggle("Changes", isOn: $showChanges)
                    .toggleStyle(.button)
                    .disabled(!hasDiff)
                    .help(hasDiff
                          ? "Highlight changes since round \(currentRound - 1)"
                          : "Nothing to compare with round \(currentRound - 1) — no snapshot (submitted before change tracking) or content unchanged")
                    .accessibilityIdentifier("changesToggle")
                if showChanges, changeCount > 0 {
                    Button { jumpChange(-1) } label: { Image(systemName: "chevron.up") }
                        .keyboardShortcut(.upArrow, modifiers: .option)
                        .help("Previous change (⌥↑)")
                    Text(changeIndex >= 0 ? "\(changeIndex + 1)/\(changeCount)" : "\(changeCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button { jumpChange(1) } label: { Image(systemName: "chevron.down") }
                        .keyboardShortcut(.downArrow, modifiers: .option)
                        .help("Next change (⌥↓)")
                }
                Divider().frame(height: 14)
            }
            Text("\(currentComments.count) comment\(currentComments.count == 1 ? "" : "s") this round")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button { confirmDiscard = true } label: { Image(systemName: "trash") }
                .help("Discard — remove this document from review without a verdict")
                .accessibilityIdentifier("discardButton")
            if allowsVerdict {
                Button("Reject") { confirmReject = true }
                    .accessibilityIdentifier("rejectButton")
                Button("Request Changes") { verdict(.requestChanges) }
                    .disabled(currentComments.isEmpty)
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .help("⌘⇧⏎ — needs at least one comment")
                    .accessibilityIdentifier("requestChangesButton")
                Button("Approve") {
                    if currentComments.isEmpty { verdict(.approve) } else { confirmApproveWithComments = true }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .help("⌘⏎")
                .accessibilityIdentifier("approveButton")
            } else {
                Text("Comments only — no verdict applies here")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("noVerdictNotice")
                Button("Back to queue") { store.manualReviewDocument = nil }
                    .accessibilityIdentifier("backToQueueButton")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
