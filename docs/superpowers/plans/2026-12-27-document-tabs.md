# Document tabs implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Several markdown files open at once in tabs, with a right-click menu and a Find document field.

**Architecture:** The tab rules are a value type in Core (`DocumentTabs`), so they are unit-tested. `DocumentsModel` owns one, persists it and holds the text of loaded tabs. `ContentView.selection` still decides what the detail pane shows; it and `tabs.active` are kept in step.

**Tech Stack:** SwiftUI (macOS 14), WebKit, XCTest. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-24-document-tabs-design.md`

## Review Focus

- Two open files with the same name: tabs are told apart by folder.
- A restored tab whose file is gone: dropped; if it was active, another becomes active.
- Closing tabs around an inactive tab: the active one closes, the clicked tab takes over.
- ⌘W in Settings or with a sheet up: never closes a document tab.
- Files created after launch: Find document sees them (the tree is rescanned on focus).

### Task 1: Tab rules and search in Core

**Files:** create `Core/Sources/MarkdownProCore/DocumentTabs.swift`, `Core/Tests/MarkdownProCoreTests/DocumentTabsTests.swift`; modify `DocumentList.swift` and its tests.

**Produces:** `DocumentTabs` (`tabs`, `active`, `show`, `open`, `activate`, `closable(_:around:)`, `close(_:around:)`, `reopenClosed`, `setPinned`, `move(_:to:)`, `step(_:)`, `remove(where:)`, `folderHint(for:)`), `DocumentTabs.CloseScope` (`tab, others, all, left, right`), `DocumentList.search(_:in:)`; `DocumentList.add` returns `files: [String]` in place of `show`.

- [ ] Write the tests, see them fail, implement, see `swift test` pass, commit.

### Task 2: Tabs in the app

**Files:** create `MarkdownPro/Reader/DocumentTabsView.swift` (tab row, menu, pane), `MarkdownPro/Reader/DocumentCommands.swift` (⌘W, ⇧⌘W, ⇧⌘T, ⌘P, ⌃Tab, ⌃⇧Tab); modify `DocumentsModel.swift`, `MarkdownWebView.swift` (scroll position, hidden state), `ContentView.swift`, `MarkdownProApp.swift`.

- [ ] Build, check in a dev build on a scratch database, commit.

### Task 3: Find document

**Files:** modify `ContentView.swift` (field and flat results in the Documents section), `DocumentsModel.swift` (`refreshTree()` off the main thread).

- [ ] Build, check ⌘P, Return and Esc in a dev build, commit.

### Task 4: Checklist and wrap-up

- [ ] Add tab checks to `docs/QA_CHECKLIST.md` section 6, run `swift test` and the UI suite, merge `origin/main`, push.
