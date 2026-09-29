import SwiftUI
import AppKit
import MarkdownProCore

/// Shown whenever the task has a launchable document. Attention deliberately
/// doesn't gate this — clearing the chip must not disarm a plan you walked
/// away from (#53). With a repo path it launches; without one it links to
/// project settings — a button that explains itself beats a hidden one.
struct LaunchButton: View {
    @EnvironmentObject private var store: Store
    let task: TaskItem
    var compact = false
    /// Set when this button lives inside another sheet — see `presentSheet`.
    var closeEnclosingSheet: DismissAction?

    var body: some View {
        // Gated on the document, not on the attention chip: clearing a chip
        // must not disarm a plan you walked away from (#53).
        if task.launchKind != nil {
            let hasRepo = store.launchableProjects.contains(task.projectId)
            Button {
                presentSheet(closing: closeEnclosingSheet) {
                    if hasRepo { store.beginLaunch(task: task) }
                    else { store.activeSheet = .projectSettings(task.projectId) }
                }
            } label: {
                if compact {
                    SwiftUI.Label("Launch", systemImage: "play.fill").labelStyle(.iconOnly)
                } else {
                    SwiftUI.Label(hasRepo ? "Launch" : "Set repo path…", systemImage: "play.fill")
                }
            }
            .controlSize(.small)
            .buttonStyle(hasRepo ? AnyButtonStyle(.borderedProminent) : AnyButtonStyle(.bordered))
            .tint(hasRepo ? .green : .secondary)
            .help(hasRepo ? "Launch a Claude Code session for this task"
                          : "Set the project repo path to enable launch")
            .accessibilityIdentifier("launchButton-\(task.id)")
        }
    }
}

/// Opens a Claude Code session on the task itself — no spec, no plan, no
/// approval. Offered for every task, which is the point: the board is full of
/// bugs and half-formed ideas that want a conversation, not a pipeline.
struct StartSessionButton: View {
    @EnvironmentObject private var store: Store
    let task: TaskItem
    /// Set when this button lives inside another sheet — see `presentSheet`.
    var closeEnclosingSheet: DismissAction?

    var body: some View {
        let hasRepo = store.launchableProjects.contains(task.projectId)
        Button {
            presentSheet(closing: closeEnclosingSheet) {
                if hasRepo { store.beginDiscussion(task: task) }
                else { store.activeSheet = .projectSettings(task.projectId) }
            }
        } label: {
            SwiftUI.Label(hasRepo ? "Start session" : "Set repo path…",
                          systemImage: "bubble.left.and.text.bubble.right")
        }
        .controlSize(.small)
        .help(hasRepo ? "Open a Claude Code session on this task (plan mode)"
                      : "Set the project repo path to enable sessions")
        .accessibilityIdentifier("startSessionButton-\(task.id)")
    }
}

/// macOS will not present a sheet from inside another sheet: `store.activeSheet`
/// is set, ContentView tries to present, and the window goes modal-blocked with
/// nothing on screen — no error, just a dead button. Buttons rendered inside the
/// task-detail sheet therefore close it first and present on the next beat.
@MainActor
private func presentSheet(closing dismiss: DismissAction?, _ present: @escaping () -> Void) {
    guard let dismiss else { return present() }
    dismiss()
    Task { @MainActor in
        // Long enough for the enclosing sheet's dismissal to complete; the
        // presentation is a no-op again if it lands too early.
        try? await Task.sleep(nanoseconds: 300_000_000)
        present()
    }
}

/// Type-erases the two button styles so the ternary above type-checks.
private struct AnyButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: PrimitiveButtonStyle>(_ style: S) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

/// Confirm sheet: always shows the exact composed script; warns on unsafe
/// presets. Run opens an in-app tab and needs no Warp; "Open in Warp" is the
/// escape hatch for a session that must outlive the app, offered only when
/// Warp is installed.
struct LaunchConfirmSheet: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var registry: SessionRegistry
    let request: Store.LaunchRequest

    @State private var script: LaunchScript?
    @State private var roundTable = false

    /// What the sheet displays and what Run launches — always the same value.
    private var shownScript: LaunchScript { script ?? request.script }

    /// A discussion launch has no document, so there is nothing to be missing.
    private var fileExists: Bool {
        guard let path = shownScript.documentPath else { return true }
        return FileManager.default.fileExists(atPath: path)
    }

    private var heading: String {
        shownScript.purpose == .discussion ? "Start a session on this task" : "Launch Claude Code"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(heading)
                .font(.headline)
            Text(request.taskTitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if request.script.purpose == .discussion, request.task != nil {
                Toggle("Round table — architect / designer / product owner / domain expert",
                       isOn: $roundTable)
                    .onChange(of: roundTable) { _, on in
                        script = store.discussionScript(for: request, roundTable: on)
                    }
                    .help("Explore from four perspectives and submit a brief for review")
                    .accessibilityIdentifier("roundTableToggle")
            }

            if request.task?.attention == .executing { alreadyExecutingBand }

            if shownScript.isUnsafe { unsafeBand }

            ScrollView {
                Text(shownScript.script)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 220)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))

            if !fileExists {
                SwiftUI.Label("The document no longer exists on disk — nothing to launch.",
                              systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Button("Copy") { copyScript() }
                    .help("Copy the script to run manually")
                Spacer()
                Button("Cancel") { store.activeSheet = nil }
                    .keyboardShortcut(.cancelAction)
                if request.warpAvailable {
                    Button("Open in Warp") { store.launchInWarp(shownScript) }
                        .disabled(!request.warpAvailable)
                }
                runButton
            }
        }
        .padding(20)
        .frame(width: 580)
    }

    // Run is focused (Return) only for safe presets; unsafe presets must cost a deliberate click.
    @ViewBuilder private var runButton: some View {
        if shownScript.isUnsafe {
            Button("Run") { store.confirmLaunch(request, script: shownScript, in: registry) }
                .buttonStyle(.borderedProminent)
                .disabled(!fileExists)
                .accessibilityIdentifier("launchRunButton")
        } else {
            Button("Run") { store.confirmLaunch(request, script: shownScript, in: registry) }
                .buttonStyle(.borderedProminent)
                .disabled(!fileExists)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("launchRunButton")
        }
    }

    /// Shown when the task is already `.executing` — the normal mid-flow state
    /// once a plan gets attached while its writing session is still alive
    /// (#53). Nothing else on the board signals that a session is running, so
    /// this is the one place a second, colliding launch into the same
    /// worktree can be caught before it happens. Warns; does not block —
    /// `LaunchButton` deliberately keeps no `.executing` gate (see its doc
    /// comment).
    private var alreadyExecutingBand: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text("This task is already marked Executing — a session may still be running. Launching now starts a second session in the same worktree.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.12)))
        .accessibilityIdentifier("alreadyExecutingBand")
    }

    private var unsafeBand: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill")
                .foregroundStyle(.red)
            Text("Permission mode “\(presetName)” lets the agent act without asking. Review the command before running.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.12)))
    }

    private var presetName: String {
        // Pull the mode out of the exec line for the warning copy.
        guard let range = shownScript.command.range(of: "--permission-mode ") else { return "" }
        return shownScript.command[range.upperBound...].split(separator: " ").first.map(String.init) ?? ""
    }

    private func copyScript() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(shownScript.script, forType: .string)
    }
}
