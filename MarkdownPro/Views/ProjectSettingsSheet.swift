import SwiftUI
import AppKit
import MarkdownProCore

/// Per-project settings: the folder on this Mac that holds the project's code.
struct ProjectSettingsSheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let projectId: Int64

    @State private var repoPath: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Project Settings").font(.headline)
                Spacer()
                Button("Done") {
                    store.setRepoPath(repoPath, projectId: projectId)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Repository").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                HStack {
                    Text(repoPath ?? "No repo path set")
                        .foregroundStyle(repoPath == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if repoPath != nil {
                        Button("Clear") { repoPath = nil }
                            .controlSize(.small)
                    }
                    Button("Choose…", action: chooseRepo)
                        .controlSize(.small)
                }
                Text("Links this folder to the project, so an agent session started there is briefed on its open tasks.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .frame(width: 520)
        .onAppear { repoPath = store.repoPath(projectId: projectId) }
    }

    private func chooseRepo() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if let repoPath {
            panel.directoryURL = URL(fileURLWithPath: repoPath)
        }
        if panel.runModal() == .OK, let url = panel.url {
            repoPath = url.path
        }
    }
}
