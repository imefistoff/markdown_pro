# Sea Monster in the Notch — Design

> **Removed on 2026-12-24.** Built and merged in pull request 2, then taken out at
> Maxim's request in favor of Claude Status Bar. It could not see chats that run in
> the cloud. Kept as a record.

Task: #43. Mockups: [Notch pet ideas](https://claude.ai/artifact/XhTYX3VZqQuE5w9fKhXdC3), "Monster at sea".

## Goal

An 8-bit sea monster lives in the MacBook notch and shows what your Claude chats
are doing, so you notice when one needs you without keeping Claude Desktop in view.

**You decided:** a pet in the notch with live chat status, a wavy animation while
work is in progress, a visible count of working chats, a clear moment when your
input is needed, and the sea monster as the character.

Everything else below is a proposal. Approving this document approves it.

## What you see

| State | Notch | Leaves when |
|---|---|---|
| **Nothing running** | It dozes in a small bump beside the camera. | A chat starts working |
| **Working** | A strip of sea opens under the notch. One glowing spine per working chat, up to six, then "+2" and so on. | The last chat stops |
| **Needs you** | It bursts out of the water, the edge flashes red and yellow, and the message names the chat. After 6 seconds it shrinks to a small strip with a red "!" that stays. | You answer in Claude |
| **Finished** | It pops its head up with a green tick and the chat's name, for 6 seconds. | Time runs out |

- "Needs you" wins over "Finished", and "Finished" wins over "Working".
- Several chats needing you show as one message: "2 chats need you".
- Several chats finishing are shown one after another.
- "Needs you" says "needs your answer" or "needs your permission".
- "Finished" always says "finished, take a look". It means Claude stopped, so it
  also covers a question asked in plain text and a chat stopped by an error.
- While Claude Desktop is the front app, the finished hint is skipped and "Needs
  you" goes straight to its small strip.
- Clicking the monster or a message brings Claude Desktop forward. Clicks anywhere
  else pass through to the app below.
- With Reduce Motion on, each state is a still picture and the edge does not flash.

**Settings:** one switch, "Show the sea monster in the notch". On in the release
app and off in MarkdownPro Dev, so two monsters never overlap.

## What it can't see

- Cloud chats, and ordinary Chat or Cowork conversations.
- The difference between finished, a plain-text question and an error.
- A shell command left running in the background after a chat stops.
- Anything while MarkdownPro is not running. Closing its window is fine.

Claude Code sessions in a terminal on this Mac are counted too.

## Approaches

1. **Inside MarkdownPro, reading Claude's own list of chats (recommended).** The app
   runs `claude agents --json` every 2 seconds. Nothing to install, and your Claude
   settings stay untouched. Changes show up to 2 seconds late, and errors look like
   "finished".
2. **Inside MarkdownPro, using Claude Code hooks.** Instant, and it can tell errors
   apart. It has to edit your Claude settings, and every chat then runs our script.
   This can be added later on top of 1.
3. **A separate small app.** Works when MarkdownPro is closed, but is a second app to
   build, sign, update and start.

## How it works

- **`Core`: `ChatStatus.swift`.** Parses the list and holds a pure state machine:
  previous state + new list + time → what to show. No UI and no process launching, so
  it is fully unit-tested. `busy` is working, `waiting` is needs you, `busy` or
  `waiting` → `idle` is finished. A chat that disappears just leaves, with no tick.
  Chats already idle when the app starts are not announced.
- **`MarkdownPro/Pet/ChatWatcher.swift`.** Runs the command off the main thread, one
  at a time, with a 5-second limit. Every 2 seconds while a chat is working or
  waiting, every 5 seconds otherwise, and paused while the display sleeps.
- **`MarkdownPro/Pet/PetPanel.swift`.** A borderless, non-activating panel above the
  menu bar on the display that has the notch, sized from the screen's own notch
  measurements. It never takes keyboard focus. It shows on every Space; over a
  full-screen app it shows only "Needs you" and "Finished". No notch: no monster.
- **`MarkdownPro/Pet/SeaMonster.swift`.** The pixel art from the mockup, drawn in
  code. It animates at 8 frames a second while something is happening and stays
  nearly still while dozing.
- **Finding `claude`:** the usual install folders, starting with `~/.local/bin`. If it
  is missing or fails three times in a row, the monster hides and Settings says why.
- **Chat names:** the command returns the real title for some chats and a made-up one
  such as `markdown-pro-54` for others. Claude Desktop's own session files on this Mac
  have the title you see in the sidebar. Those files are undocumented, so they are
  only read, never relied on: if one is missing, use the command's name, then the
  folder name.
- Nothing is sent anywhere, stored, or written to the board. No database change.

## Checked on 2026-12-24

Claude Code 2.1.355, macOS 26.7.3.

- The command lists the open Desktop chats and takes about 0.06 seconds.
- In a test session, permission prompts and question cards read `waiting`, and a
  background subagent kept it `busy`.
- Matching by session id gave the sidebar title for all four open Desktop chats.
- The app is not sandboxed, so it can run the command.

**To confirm first when building:** `waiting` in a real Desktop chat, that macOS
shows no permission prompt for reading Claude's session files, and the panel over a
full-screen app.

## Not in this version

Error alerts, approving permissions from the notch, sounds, opening the exact chat,
other pets, displays without a notch, starting MarkdownPro at login.

## Done when

- Unit tests cover every state change, several chats at once, names, bad output and a
  missing command.
- By hand: a real chat goes through working, needs you and finished; clicking opens
  Claude; clicks beside the monster reach the menu bar; the switch works. These steps
  are added to `docs/QA_CHECKLIST.md`.
- CPU use is measured with nothing running and with three chats working.
