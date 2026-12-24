# Sea Monster in the Notch Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An 8-bit sea monster in the MacBook notch shows live status of the Claude chats running on this Mac.

**Architecture:** `Core` parses `claude agents --json` and turns successive lists into one scene (pure, unit-tested). The app target polls the command, draws the scene as pixels, and hosts it in a non-activating panel over the notch.

**Tech Stack:** Swift 5, AppKit panel and drawing, SwiftUI settings, XCTest. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-24-notch-sea-monster-design.md` (approved 2026-12-24)

**Execution:** native, in one session on `claude/project-thread-ju36am`.

## Global Constraints

- macOS 14+. No change to Claude settings, the database or the board. Nothing sent or stored.
- Poll every 2 s while a chat is working or waiting, 5 s otherwise, paused while the display sleeps; 5 s limit per call; never two calls at once.
- Messages last 6 s. Priority: needs you, finished, working, dozing.
- Copy: "needs your answer", "needs your permission", "finished, take a look", "2 chats need you".
- 8 frames a second while something happens; still pictures and no flashing with Reduce Motion.
- Switch "Show the sea monster in the notch": on in release, off in dev.
- Claude Desktop's session files are read only, and every use has a fallback.

## Review Focus

1. `/clear` gives a running chat a new session id: it must not look like one chat ending and another starting. Track by process id (Task 1).
2. Window closed, then the Dock icon clicked: the main window must open even though the panel is visible (Task 4).
3. Long, empty or emoji chat names: cut to fit, never blank (Tasks 2 and 4).
4. The lid closes, or a display is added or removed: the monster hides or moves to the notch without a restart (Task 4).
5. Claude updates itself and the command is missing for a moment: keep the last state, hide after three failures, come back by itself (Task 4).

---

### Task 1: Chat list and state machine

**Files:** Create `Core/Sources/MarkdownProCore/ChatStatus.swift`, test `Core/Tests/MarkdownProCoreTests/ChatStatusTests.swift`

**Interfaces, produces:**
- `enum ChatActivity { case working, needsAnswer, needsPermission, idle }`
- `struct Chat: Equatable { pid: Int; sessionId: String?; name: String; activity: ChatActivity? }` (`nil` = unknown word)
- `enum ChatList { static func parse(_ data: Data) throws -> [Chat] }`
- `enum PetScene: Equatable { case dozing, working(count: Int), needsYou(title: String, detail: String), needsYouSmall, finished(title: String) }`
- `struct ChatTracker { mutating func update(_ chats: [Chat], now: Date, claudeInFront: Bool); mutating func scene(now: Date, claudeInFront: Bool) -> PetScene; var isActive: Bool }`

- [x] Write failing tests: parse real-shaped output; bad output throws; unknown status gives `nil`; name falls back to the folder; `sandbox request` and `permission prompt` are permission, every other wait is an answer.
- [x] Write failing tests for scenes: chats idle at start are not announced; busy → idle is finished for 6 s; waiting → idle too; waiting shows the message for 6 s, then small until answered; two waiting reads "2 chats need you"; needs you beats finished; two finishing show one after the other; a vanished chat gives no tick; a finished chat that starts again is not announced; an unknown status keeps the last known one; a new session id on the same pid changes nothing; Claude in front skips finished and goes straight to small.
- [x] A finished hint held back by "needs you" is dropped after 60 s, so it is never old news.
- [x] Implement, run `cd Core && swift test`, commit.

### Task 2: Chat titles

**Files:** Create `Core/Sources/MarkdownProCore/ChatTitles.swift`, test `Core/Tests/MarkdownProCoreTests/ChatTitlesTests.swift`

**Interfaces, produces:** `final class ChatTitles { init(directory: URL); func title(forSession id: String, now: Date) -> String? }`

- [x] Write failing tests with a temporary folder shaped `<a>/<b>/local_x.json` holding `cliSessionId` and `title`: found; missing folder gives `nil`; broken file is skipped; blank title gives `nil`; a renamed chat is picked up after 30 s.
- [x] Implement: newest files first, remember the file for each session, look again at most every 30 s. Run tests, commit.

### Task 3: The monster

**Files:** Create `MarkdownPro/Pet/SeaMonster.swift`

**Interfaces, produces:**
- `struct NotchShape { cutWidth: Int; cutHeight: Int }` in art pixels (1 art pixel = 2 points)
- `struct PetFrame { width, height: Int; pixels: [(x, y, w, h, color)]; body: [CGRect]; flash: color?; text: (x, y, width, title, detail)? }`
- `enum SeaMonster { static func frame(_ scene: PetScene, tick: Int, shape: NotchShape) -> PetFrame }`

- [x] Port the "Monster at sea" sprites from the mockup, placed relative to the notch so other notch sizes work. Above six chats, draw six spines and "+N".
- [x] Render every scene to an image outside the app for three notch sizes and compare with the mockup. Nothing important may sit behind the camera cut-out.
- [x] Commit.

### Task 4: Panel, polling and settings

**Files:** Create `MarkdownPro/Pet/ChatWatcher.swift`, `PetPanel.swift`, `PetController.swift`; modify `MarkdownProApp.swift` (start after launch), `Views/AppSettingsView.swift` (switch and problem text)

**Interfaces:** consumes Tasks 1 to 3. Produces `PetController.shared` with `start()`, `isOn` and a published `problem: String?`.

- [x] `ChatWatcher`: finds `claude` in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.claude/local`; `MARKDOWNPRO_CLAUDE` overrides it for testing with a stand-in script.
- [x] `PetPanel`: borderless, non-activating, above the menu bar, on the screen with a notch, follows display changes, click brings Claude Desktop forward, clicks outside the shape pass through, hidden over full-screen apps unless there is a message.
- [x] Switch and problem text in Settings. Build, then walk each scene with a stand-in script. Check Review Focus 2 to 5. Commit.

### Task 5: Real chats and paperwork

**Files:** Modify `docs/QA_CHECKLIST.md`, `CLAUDE.md` (layout), `README.md`

- [x] Real chats: working, needs you and finished; permission question from macOS or not; full-screen app.
- [x] Measure CPU with nothing running and with three chats working.
- [x] Core and UI tests, Release build. Add the QA section. Commit, push, open a pull request.
