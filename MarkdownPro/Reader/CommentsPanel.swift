import SwiftUI
import MarkdownProCore

/// The comments beside a document, in Review and in the document tabs: the
/// composer, this round's open comments, and the ones already handled.
struct CommentsPanel: View {
    @EnvironmentObject private var store: Store
    let round: Int
    let annotations: [MarkdownProCore.Annotation]
    /// Whether each painted comment still finds its quote in the text.
    let anchored: [Int64: Bool]
    /// The comment to outline, when stepping through them.
    var activeId: Int64?
    @Binding var pendingSelection: ReviewSelection?
    @Binding var editingAnnotation: MarkdownProCore.Annotation?
    @Binding var scrollTarget: Int64?
    let onAdd: (ReviewSelection, String) -> Void

    @State private var draftComment = ""
    @FocusState private var isWriting: Bool

    private var currentComments: [MarkdownProCore.Annotation] { annotations.open(in: round) }
    private var pastComments: [MarkdownProCore.Annotation] { annotations.handled(in: round) }

    private func saveDraft() {
        guard let sel = pendingSelection else { return }
        let text = draftComment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onAdd(sel, text)
        pendingSelection = nil
        draftComment = ""
    }

    private func saveEdit() {
        guard let editing = editingAnnotation else { return }
        let text = draftComment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        store.updateAnnotation(id: editing.id, comment: text)
        editingAnnotation = nil
        draftComment = ""
    }

    @ViewBuilder private func activeBorder(_ id: Int64) -> some View {
        if id == activeId {
            RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2)
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    composer
                    if !currentComments.isEmpty {
                        panelSection("Round \(round)") {
                            ForEach(currentComments) { a in
                                commentRow(a).id(a.id).overlay(activeBorder(a.id))
                            }
                        }
                    }
                    if !pastComments.isEmpty {
                        panelSection("Earlier") {
                            ForEach(pastComments) { a in resolvedRow(a).id(a.id).overlay(activeBorder(a.id)) }
                        }
                    }
                }
                .padding(12)
            }
            .onChange(of: scrollTarget) { _, target in
                if let target {
                    withAnimation { proxy.scrollTo(target) }
                    scrollTarget = nil
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var composer: some View {
        if let editing = editingAnnotation {
            VStack(alignment: .leading, spacing: 6) {
                Text("“\(editing.quote)”")
                    .font(.caption.italic())
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                TextField("Comment…", text: $draftComment, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveEdit)
                    .focused($isWriting)
                    .onAppear { isWriting = true }
                    .accessibilityIdentifier("commentField")
                HStack {
                    Button("Cancel") { editingAnnotation = nil; draftComment = "" }
                        .controlSize(.small)
                    Spacer()
                    Button("Save", action: saveEdit)
                        .controlSize(.small)
                        .disabled(draftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
        } else if let sel = pendingSelection {
            VStack(alignment: .leading, spacing: 6) {
                Text("“\(sel.quote)”")
                    .font(.caption.italic())
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                TextField("Comment…", text: $draftComment, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveDraft)
                    .focused($isWriting)
                    .onAppear { isWriting = true }
                    .accessibilityIdentifier("commentField")
                HStack {
                    Button("Cancel") { pendingSelection = nil; draftComment = "" }
                        .controlSize(.small)
                    Spacer()
                    Button("Save", action: saveDraft)
                        .controlSize(.small)
                        .disabled(draftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
        } else {
            Text("Select text in the document to comment")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private func commentRow(_ a: MarkdownProCore.Annotation) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("“\(a.quote)”")
                .font(.caption.italic())
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Text(a.comment)
                .font(.callout)
            if anchored[a.id] == false {
                SwiftUI.Label("Unanchored — quoted text changed", systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .contextMenu {
            Button("Edit comment") {
                editingAnnotation = a
                draftComment = a.comment
            }
            Button("Delete comment", role: .destructive) {
                store.deleteAnnotation(id: a.id)
            }
        }
    }

    private func resolvedRow(_ a: MarkdownProCore.Annotation) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: a.state == .addressed ? "checkmark.circle.fill" : "circle")
                    .font(.caption)
                    .foregroundStyle(a.state == .addressed ? Color.green : Color.secondary)
                Text("Round \(a.round)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Text("“\(a.quote)”")
                .font(.caption.italic())
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Text(a.comment)
                .font(.caption)
            if let reply = a.reply {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text(reply)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor).opacity(0.6)))
    }

    @ViewBuilder
    private func panelSection(_ title: String, @ViewBuilder body: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            body()
        }
    }
}

extension [MarkdownProCore.Annotation] {
    /// Open comments made in this round: painted in the document and sent to the agent.
    func open(in round: Int) -> Self { filter { $0.round == round && $0.state == .open } }
    /// Everything else: earlier rounds and answered comments.
    func handled(in round: Int) -> Self { filter { $0.round < round || $0.state == .addressed } }
}
