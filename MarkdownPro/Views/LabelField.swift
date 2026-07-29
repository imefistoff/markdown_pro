import SwiftUI
import MarkdownProCore

/// Tag editor shared by the new-task sheet and the task detail. Three ways in,
/// because tags used to be MCP-only and the vocabulary was invisible from the
/// app: browse the full list from the tag menu, type with live suggestions, or
/// just type a new name and press Return.
///
/// Presentational on purpose — the new-task sheet holds names in memory until
/// the task exists, while the detail writes straight through to the database.
struct LabelField: View {
    @EnvironmentObject private var store: Store

    /// Applied tag names, in display order.
    let labels: [String]
    let onAdd: (String) -> Void
    let onRemove: (String) -> Void

    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    private var known: [String] { store.allLabels().map(\.name) }

    private var suggestions: [String] {
        guard !draft.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return LabelCatalog.suggestions(query: draft, known: known, applied: labels, limit: 5)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(labels, id: \.self) { name in
                    chip(name)
                        .contextMenu {
                            Button("Remove tag", role: .destructive) { onRemove(name) }
                        }
                }
                TextField("+ tag", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.caption)
                    .frame(width: 90)
                    .focused($fieldFocused)
                    .onSubmit { commit(draft) }
                    .accessibilityIdentifier("labelField")
                browseMenu
                Spacer()
            }
            if !suggestions.isEmpty { suggestionRow }
        }
    }

    private var browseMenu: some View {
        Menu {
            let all = LabelCatalog.suggestions(query: "", known: known, applied: labels, limit: 30)
            if all.isEmpty {
                Text("Every tag is already on this task")
            } else {
                ForEach(all, id: \.self) { name in
                    Button(name) { commit(name) }
                }
            }
        } label: {
            Image(systemName: "tag")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Browse tags")
        .accessibilityIdentifier("labelBrowseMenu")
    }

    private var suggestionRow: some View {
        HStack(spacing: 4) {
            ForEach(suggestions, id: \.self) { name in
                Button { commit(name) } label: { chip(name) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("labelSuggestion-\(name)")
            }
        }
    }

    private func chip(_ name: String) -> some View {
        let color = known.isEmpty ? LabelCatalog.color(for: name)
            : (store.allLabels().first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.color
               ?? LabelCatalog.color(for: name))
        return Text(name)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(hex: color).opacity(0.18))
            .foregroundStyle(Color(hex: color))
            .clipShape(Capsule())
    }

    private func commit(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !labels.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            draft = ""
            return
        }
        onAdd(trimmed)
        draft = ""
        fieldFocused = true
    }
}
