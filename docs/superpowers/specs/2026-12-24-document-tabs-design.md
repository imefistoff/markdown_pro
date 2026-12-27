# Document tabs and faster lookup

Board task 189, second half. Opening `.md` files from Finder and dragging them
in is already built; this covers tabs and finding a document. Status: approved by
Maxim on 2026-12-27, with a right-click menu on tabs added.

## Goal

Keep several markdown files open at once, switch between them quickly, and find
a file without unfolding folders in the sidebar.

## What you'd see

```
 Documents            +  │ [architecture.md ×] [spec.md ×] [notes.md ×]
 [ Find document…     ]  │ ─────────────────────────────────────────────
   notes.md              │
 > docs                  │  # Architecture
 > Downloads             │  …
```

- A row of tabs sits above the document. It shows only while a document is
  showing, so the board, Progress and Review look the same as today.
- Clicking a file in the sidebar shows it in the current tab. ⌘-click, or
  right-click → **Open in New Tab**, gives it a tab of its own.
- A file opened from Finder, dropped on the window or opened from a task gets
  a new tab, so it never replaces what you were reading.
- A file that is already open switches to its tab instead of opening twice.
- Each tab keeps its scroll position and reloads when its file changes on disk.
- ⌘W closes the tab while a document is showing, and the window otherwise.
  ⌃Tab and ⌃⇧Tab move between tabs. Tabs can be reordered by dragging.
- Open tabs come back after a relaunch. Files that no longer exist are dropped.
- **Find document** at the top of the Documents section filters by file name
  across all listed folders and files. ⌘P puts the cursor in it, Return opens
  the first match.

## Right-click menu on a tab

Asked for by Maxim ("like in Android Studio … Close all"); the other items are
the builder's pick, keeping what helps in a viewer.

- **Close** (⌘W), **Close Other Tabs**, **Close All Tabs**, **Close Tabs to the
  Left**, **Close Tabs to the Right**. Items with nothing to close are disabled.
- **Reopen Closed Tab** (⇧⌘T).
- **Pin Tab** / **Unpin Tab**. Pinned tabs stay at the left, survive every
  multi-tab close, and a sidebar click opens a new tab instead of replacing them.
  Close and ⌘W still close a pinned tab.
- **Copy Path**, **Show in Finder**, **Open With ▸** (the app only reads
  markdown, so this is the way to edit).

Left out: split, bookmarks, git, local history, rename, gist, unmodified tabs
(nothing is edited here).

## Approaches

1. **A tab row inside the window (recommended).** Tabs belong to documents only,
   and one sidebar serves them all.
2. **Native macOS window tabs.** Little to build, but every tab is a full window
   with its own sidebar and board, and tabs would mix boards with documents.
3. **An "Open files" list in the sidebar, no tabs.** Simplest, but it makes the
   sidebar longer and isn't the tabs the task asks for.

## Not included

Editing markdown, split view, searching inside file contents.

## Builder's calls

- Dropping several files opens each in its own tab.
- Tabs share the width equally, 110 to 200 pt each, and scroll when they don't fit.
- Two open files with the same name also show the folder that tells them apart.
- At most 5 web views stay loaded; other tabs reload at their scroll position.
- Leaving for the board and coming back keeps the tabs: the Documents header gets
  a "Show Open Tabs" button, and ⌃Tab does the same.
- Closing the last tab returns to the section you were in before.
- macOS's own window tabs are turned off, as they claim ⌃Tab.
