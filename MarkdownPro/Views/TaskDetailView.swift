import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MarkdownProCore

struct TaskDetailView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let taskId: Int64

    @State private var detail: TaskDetail?
    @State private var title = ""
    @State private var details = ""
    @State private var newSubtask = ""
    @State private var newLabel = ""
    @State private var newNote = ""
    @State private var attachments: [URL] = []
    @State private var preview: AttachmentPreview?

    var body: some View {
        VStack(spacing: 0) {
            if let detail {
                content(detail)
            } else {
                ContentUnavailableView("Task not found", systemImage: "questionmark.circle")
                    .frame(width: 560, height: 300)
            }
        }
        .onAppear(perform: reload)
        .sheet(item: $preview) { p in ImagePreviewSheet(url: p.url) }
    }

    private func reload() {
        detail = store.taskDetail(id: taskId)
        if let detail {
            title = detail.task.title
            details = detail.task.details
        }
        attachments = TaskAttachments.imageURLs(taskId: taskId)
    }

    private func content(_ detail: TaskDetail) -> some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("#\(detail.task.id)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                Spacer()
                Button {
                    store.deleteTask(id: taskId)
                    dismiss()
                } label: {
                    Image(systemName: "trash")
                }
                .help("Delete task")
                Button("Done") { commitTextEdits(); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    TextField("Title", text: $title, axis: .vertical)
                        .font(.title2.bold())
                        .textFieldStyle(.plain)
                        .onSubmit(commitTextEdits)
                        .accessibilityIdentifier("taskTitleField")

                    // Metadata: status / priority / due date
                    HStack(spacing: 16) {
                        Picker("Status", selection: statusBinding(detail)) {
                            ForEach(TaskStatus.boardColumns) { s in
                                SwiftUI.Label(s.displayName, systemImage: s.iconName).tag(s)
                            }
                        }
                        .fixedSize()
                        Picker("Priority", selection: priorityBinding(detail)) {
                            ForEach(TaskPriority.allCases) { p in
                                Text(p.displayName).tag(p)
                            }
                        }
                        .fixedSize()
                        dueDateControl(detail)
                        Spacer()
                    }

                    // Actions: attention chip + optional Clear, right-aligned session
                    // controls. Always rendered — Start session needs no approved
                    // document, so it can't hide behind an attention flag.
                    HStack(spacing: 12) {
                        if let attention = detail.task.attention {
                            AttentionChip(text: attention.displayName,
                                          icon: attention.iconName,
                                          color: attention.color)
                            if attention == .executing {
                                Button("Cancel execution") {
                                    store.cancelExecution(taskId: taskId)
                                    reload()
                                }
                                .controlSize(.small)
                                .help("Stop tracking this session and make the task launchable again")
                            }
                        }
                        Spacer()
                        // Both present a sheet, and this view *is* a sheet, so
                        // they have to close it first (see presentSheet).
                        StartSessionButton(task: detail.task, closeEnclosingSheet: dismiss)
                        LaunchButton(task: detail.task, closeEnclosingSheet: dismiss)
                    }

                    // Labels
                    HStack(spacing: 6) {
                        ForEach(detail.task.labels) { label in
                            LabelChip(label: label)
                                .contextMenu {
                                    Button("Remove label") {
                                        store.removeLabel(taskId: taskId, labelId: label.id)
                                        reload()
                                    }
                                }
                        }
                        TextField("+ label", text: $newLabel)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .frame(width: 80)
                            .onSubmit {
                                let name = newLabel.trimmingCharacters(in: .whitespaces)
                                guard !name.isEmpty else { return }
                                store.addLabel(taskId: taskId, name: name)
                                newLabel = ""
                                reload()
                            }
                    }

                    // Description
                    section("Description") {
                        TextEditor(text: $details)
                            .font(.body.monospaced())
                            .frame(minHeight: 80, maxHeight: 180)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                            .onPasteCommand(of: [.image]) { _ in pasteImage() }
                        if details != detail.task.details {
                            Button("Save description", action: commitTextEdits)
                                .controlSize(.small)
                        }
                        attachmentStrip
                    }

                    // Subtasks
                    section("Subtasks \(detail.subtasks.isEmpty ? "" : "· \(detail.subtasks.filter(\.done).count)/\(detail.subtasks.count)")") {
                        ForEach(detail.subtasks) { subtask in
                            HStack(spacing: 8) {
                                Button {
                                    store.setSubtaskDone(id: subtask.id, done: !subtask.done)
                                    reload()
                                } label: {
                                    Image(systemName: subtask.done ? "checkmark.square.fill" : "square")
                                        .foregroundStyle(subtask.done ? Color.accentColor : .secondary)
                                }
                                .buttonStyle(.plain)
                                Text(subtask.title)
                                    .strikethrough(subtask.done)
                                    .foregroundStyle(subtask.done ? .secondary : .primary)
                                Spacer()
                                Button {
                                    store.deleteSubtask(id: subtask.id)
                                    reload()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        TextField("Add subtask…", text: $newSubtask)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                let text = newSubtask.trimmingCharacters(in: .whitespaces)
                                guard !text.isEmpty else { return }
                                store.addSubtask(taskId: taskId, title: text)
                                newSubtask = ""
                                reload()
                            }
                    }

                    // Linked documents
                    if !detail.documents.isEmpty {
                        section("Linked documents") {
                            ForEach(detail.documents) { doc in
                                HStack(spacing: 8) {
                                    Image(systemName: "doc.text")
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(doc.title)
                                        Text(doc.path)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    if let state = doc.state {
                                        AttentionChip(text: state.displayName,
                                                      icon: "doc.badge.ellipsis",
                                                      color: state.color)
                                    }
                                    Spacer()
                                    Button("Open in Reader") {
                                        store.openInReader(path: doc.path)
                                        dismiss()
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }

                    // Activity
                    section("Activity") {
                        HStack(spacing: 8) {
                            TextField("Add a note…", text: $newNote)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit(addNote)
                            Button("Add", action: addNote)
                                .disabled(newNote.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        ForEach(detail.activity) { entry in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: entry.actor == "claude" ? "sparkles" : "person.fill")
                                    .font(.caption)
                                    .foregroundStyle(entry.actor == "claude" ? Color.orange : Color.secondary)
                                    .frame(width: 16)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.message)
                                        .font(.callout)
                                    Text("\(entry.actor == "claude" ? "Claude" : "You") · \(entry.createdAt.timeAgo)")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.vertical, 1)
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 580, height: 640)
    }

    @ViewBuilder
    private func section(_ heading: String, @ViewBuilder body: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(heading)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            body()
        }
    }

    private func statusBinding(_ detail: TaskDetail) -> Binding<TaskStatus> {
        Binding(get: { detail.task.status }, set: { newValue in
            store.updateTask(id: taskId, changes: .init(status: newValue))
            reload()
        })
    }

    private func priorityBinding(_ detail: TaskDetail) -> Binding<TaskPriority> {
        Binding(get: { detail.task.priority }, set: { newValue in
            store.updateTask(id: taskId, changes: .init(priority: newValue))
            reload()
        })
    }

    @ViewBuilder
    private func dueDateControl(_ detail: TaskDetail) -> some View {
        if let due = detail.task.dueDate {
            HStack(spacing: 4) {
                DatePicker("Due", selection: Binding(get: { due }, set: { newValue in
                    store.updateTask(id: taskId, changes: .init(dueDate: .some(DateCoding.encodeDay(newValue))))
                    reload()
                }), displayedComponents: .date)
                Button {
                    store.updateTask(id: taskId, changes: .init(dueDate: .some(nil)))
                    reload()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear due date")
            }
        } else {
            Button("Set due date") {
                store.updateTask(id: taskId, changes: .init(dueDate: .some(DateCoding.encodeDay(Date()))))
                reload()
            }
            .controlSize(.small)
        }
    }

    // Pasted image → save to the task's attachment folder, drop an [image N]
    // token at the end of the description, and refresh the thumbnail strip.
    private func pasteImage() {
        guard let image = NSImage(pasteboard: .general) else { return }
        do {
            let n = try TaskAttachments.save(image, taskId: taskId)
            let sep = (details.isEmpty || details.hasSuffix("\n")) ? "" : "\n"
            details += "\(sep)[image \(n)]"
            commitTextEdits()   // persists the token; reload() refreshes attachments
        } catch {
            store.errorMessage = "Couldn't attach image: \(error)"
        }
    }

    @ViewBuilder private var attachmentStrip: some View {
        if !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(attachments.enumerated()), id: \.element) { idx, url in
                        if let img = NSImage(contentsOf: url) {
                            Button { preview = AttachmentPreview(url: url) } label: {
                                VStack(spacing: 2) {
                                    Image(nsImage: img)
                                        .resizable().scaledToFill()
                                        .frame(width: 48, height: 48).clipped()
                                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
                                    Text("image \(idx + 1)").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .help("Preview \(url.lastPathComponent)")
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func commitTextEdits() {
        var changes = Repository.TaskChanges()
        let trimmedTitle = title.trimmingCharacters(in: .whitespaces)
        if !trimmedTitle.isEmpty, trimmedTitle != detail?.task.title {
            changes.title = trimmedTitle
        }
        if details != detail?.task.details {
            changes.details = details
        }
        if changes.title != nil || changes.details != nil {
            store.updateTask(id: taskId, changes: changes)
            reload()
        }
    }

    private func addNote() {
        let text = newNote.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        store.addNote(taskId: taskId, message: text)
        newNote = ""
        reload()
    }
}
