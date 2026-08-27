import Foundation

/// How the spawned `claude` session treats permissions. `rawValue` is the exact
/// `--permission-mode` flag value.
public enum PermissionPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case manual
    case plan
    case acceptEdits
    case auto
    case dontAsk
    case bypassPermissions

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .manual: return "Manual — ask every time"
        case .plan: return "Plan mode"
        case .acceptEdits: return "Accept edits"
        case .auto: return "Auto"
        case .dontAsk: return "Don't ask"
        case .bypassPermissions: return "Bypass permissions"
        }
    }

    /// Modes that let the agent act without per-action confirmation. The confirm
    /// sheet adds a warning band and does not focus Run for these.
    public var isUnsafe: Bool {
        switch self {
        case .auto, .dontAsk, .bypassPermissions: return true
        case .manual, .plan, .acceptEdits: return false
        }
    }
}

/// Built-in prompt templates — the superpowers chain shipped as the seeded
/// default. Per-project overrides live in the `launch_templates` table; a row
/// exists only when a template has been changed from these defaults.
public enum LaunchTemplates {
    /// What an approved brief launches: the session that writes the spec.
    public static let defaultBriefPrompt =
        "Write the implementation spec for MarkdownPro task {task_id} — {task_title} " +
        "from the approved brief @{doc}. Call get_review_feedback first and honour the " +
        "comments on the brief. Submit the spec with submit_for_review."

    public static let defaultSpecPrompt =
        "Use the superpowers:writing-plans skill on @{doc} to produce an " +
        "implementation plan for MarkdownPro task {task_id} — {task_title}. " +
        "Submit the plan with submit_for_review."

    public static let defaultPlanPrompt =
        "Use the superpowers:subagent-driven-development skill to execute @{doc}. " +
        "This is MarkdownPro task {task_id} — {task_title}. Call get_review_feedback first " +
        "and honour the comments on the plan. Call add_progress_note " +
        "as each task lands; call submit_for_review with the final report when done."

    /// The "just open a session on this task" prompt: no document, so the task
    /// itself is the brief. Brainstorming first, because a bare task is exactly
    /// the case where the requirements aren't pinned down yet.
    public static let defaultDiscussPrompt =
        "MarkdownPro task {task_id} in project {project} — “{task_title}” " +
        "({status}, {priority} priority).\n\n{task_details}\n\n" +
        "Use the superpowers:brainstorming skill to work through this with me " +
        "before writing any code. Keep the task current with add_progress_note " +
        "and update_task as we go."

    /// The round table: four perspectives, then a brief. The method lives in
    /// the `round-table` skill, not here — tuning it is editing a document.
    public static let defaultRoundTablePrompt =
        "MarkdownPro task {task_id} in project {project} — “{task_title}” " +
        "({status}, {priority} priority).\n\n{task_details}\n\n" +
        "Use the round-table skill to explore this from four independent " +
        "perspectives before any solution is chosen. Synthesize them into a brief " +
        "and submit it with submit_for_review(kind: \"brief\")."

    public static func defaultPrompt(for kind: DocumentKind) -> String? {
        switch kind {
        case .brief: return defaultBriefPrompt
        case .spec: return defaultSpecPrompt
        case .plan: return defaultPlanPrompt
        case .note, .wiki, .proposal: return nil
        }
    }
}

/// A project's launch configuration, resolved from the `projects` row plus any
/// `launch_templates` overrides.
public struct ProjectLaunchSettings: Sendable, Equatable {
    public var projectId: Int64
    public var projectName: String
    /// Working directory. Nil ⇒ launch is disabled for this project.
    public var repoPath: String?
    public var permissionPreset: PermissionPreset
    public var useWorktree: Bool
    public var briefPrompt: String
    public var specPrompt: String
    public var planPrompt: String
    /// Prompt for a document-free session opened on the task itself.
    public var discussPrompt: String
    /// Prompt for a document-free round-table session opened on the task itself.
    public var roundTablePrompt: String

    public init(projectId: Int64,
                projectName: String,
                repoPath: String? = nil,
                permissionPreset: PermissionPreset = .acceptEdits,
                useWorktree: Bool = true,
                briefPrompt: String = LaunchTemplates.defaultBriefPrompt,
                specPrompt: String = LaunchTemplates.defaultSpecPrompt,
                planPrompt: String = LaunchTemplates.defaultPlanPrompt,
                discussPrompt: String = LaunchTemplates.defaultDiscussPrompt,
                roundTablePrompt: String = LaunchTemplates.defaultRoundTablePrompt) {
        self.projectId = projectId
        self.projectName = projectName
        self.repoPath = repoPath
        self.permissionPreset = permissionPreset
        self.useWorktree = useWorktree
        self.briefPrompt = briefPrompt
        self.specPrompt = specPrompt
        self.planPrompt = planPrompt
        self.discussPrompt = discussPrompt
        self.roundTablePrompt = roundTablePrompt
    }

    public func prompt(for kind: DocumentKind) -> String? {
        switch kind {
        case .brief: return briefPrompt
        case .spec: return specPrompt
        case .plan: return planPrompt
        case .note, .wiki, .proposal: return nil
        }
    }
}
