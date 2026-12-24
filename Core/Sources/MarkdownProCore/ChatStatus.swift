import Foundation

/// What a Claude Code chat is doing, from `claude agents --json`.
public enum ChatActivity: Equatable, Sendable {
    case working, needsAnswer, needsPermission, idle

    var needsYou: Bool { self == .needsAnswer || self == .needsPermission }
}

public struct Chat: Equatable, Sendable {
    /// Identity. The session id changes on `/clear`; the process does not.
    public let pid: Int
    public let sessionId: String?
    public var name: String
    /// `nil` when Claude reports a status this version doesn't know.
    public let activity: ChatActivity?

    public init(pid: Int, sessionId: String?, name: String, activity: ChatActivity?) {
        self.pid = pid
        self.sessionId = sessionId
        self.name = name
        self.activity = activity
    }
}

public enum ChatList {
    private struct Entry: Decodable {
        let pid: Int?
        let sessionId: String?
        let name: String?
        let cwd: String?
        let status: String?
        let waitingFor: String?
    }

    /// Entries without a process are skipped: they are not running on this Mac now.
    public static func parse(_ data: Data) throws -> [Chat] {
        try JSONDecoder().decode([Entry].self, from: data).compactMap { entry in
            guard let pid = entry.pid else { return nil }
            let name = entry.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let folder = entry.cwd.map { ($0 as NSString).lastPathComponent } ?? ""
            return Chat(pid: pid, sessionId: entry.sessionId,
                        name: [name, folder, "A chat"].first { !$0.isEmpty }!,
                        activity: activity(entry.status, waitingFor: entry.waitingFor))
        }
    }

    private static func activity(_ status: String?, waitingFor: String?) -> ChatActivity? {
        switch status {
        case "busy": .working
        case "idle": .idle
        case "waiting":
            ["permission prompt", "sandbox request"].contains(waitingFor) ? .needsPermission : .needsAnswer
        default: nil
        }
    }
}

/// What the notch shows.
public enum PetScene: Equatable, Sendable {
    case dozing
    case working(count: Int)
    case needsYou(title: String, detail: String)
    case needsYouSmall
    case finished(title: String)
}

/// Turns successive chat lists into one scene. Pure: time and the front app are
/// passed in. Priority: needs you, finished, working, dozing.
public struct ChatTracker {
    static let messageTime: TimeInterval = 6
    /// A finished hint held back by "needs you" longer than this is old news.
    static let staleAfter: TimeInterval = 60

    private struct Finished {
        let pid: Int
        let name: String
        let at: Date
        var shownAt: Date?
    }

    private var chats: [(chat: Chat, activity: ChatActivity)] = []
    private var finished: [Finished] = []
    private var messageUntil: Date?

    public init() {}

    /// True while any chat is working or waiting.
    public var isActive: Bool { chats.contains { $0.activity != .idle } }

    public mutating func update(_ list: [Chat], now: Date, claudeInFront: Bool) {
        let before = Dictionary(chats.map { ($0.chat.pid, $0.activity) }, uniquingKeysWith: { $1 })
        chats = list.compactMap { chat in
            (chat.activity ?? before[chat.pid]).map { (chat, $0) }
        }
        for (chat, activity) in chats where activity != before[chat.pid] {
            finished.removeAll { $0.pid == chat.pid }
            if activity.needsYou {
                messageUntil = now.addingTimeInterval(Self.messageTime)
            } else if activity == .idle, before[chat.pid] != nil, !claudeInFront {
                finished.append(Finished(pid: chat.pid, name: chat.name, at: now))
            }
        }
        if claudeInFront { messageUntil = nil }
    }

    public mutating func scene(now: Date, claudeInFront: Bool) -> PetScene {
        if claudeInFront {
            messageUntil = nil
            finished = []
        }
        let waiting = chats.filter { $0.activity.needsYou }
        if let first = waiting.first {
            guard let messageUntil, now < messageUntil else { return .needsYouSmall }
            if waiting.count > 1 {
                return .needsYou(title: "\(waiting.count) chats need you",
                                 detail: waiting.map(\.chat.name).joined(separator: ", "))
            }
            return .needsYou(title: first.chat.name,
                             detail: first.activity == .needsPermission ? "needs your permission" : "needs your answer")
        }
        while let next = finished.first {
            if let shownAt = next.shownAt {
                if now < shownAt.addingTimeInterval(Self.messageTime) { return .finished(title: next.name) }
            } else if now.timeIntervalSince(next.at) <= Self.staleAfter {
                finished[0].shownAt = now
                return .finished(title: next.name)
            }
            finished.removeFirst()
        }
        let working = chats.filter { $0.activity == .working }.count
        return working > 0 ? .working(count: working) : .dozing
    }
}
