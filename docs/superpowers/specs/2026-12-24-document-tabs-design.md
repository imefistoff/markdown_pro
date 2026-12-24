# Document tabs and faster lookup

Board task 189, second half. Opening `.md` files from Finder and dragging them
in is already built; this covers tabs and finding a document. Status: proposal,
nothing here is built.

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

## Approaches

1. **A tab row inside the window (recommended).** Tabs belong to documents only,
   and one sidebar serves them all.
2. **Native macOS window tabs.** Little to build, but every tab is a full window
   with its own sidebar and board, and tabs would mix boards with documents.
3. **An "Open files" list in the sidebar, no tabs.** Simplest, but it makes the
   sidebar longer and isn't the tabs the task asks for.

## Not included

Editing markdown, split view, searching inside file contents.

## Left to the builder

Tab width and overflow, how many web views stay alive at once.
