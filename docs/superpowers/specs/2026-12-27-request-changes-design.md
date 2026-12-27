# Request changes on any Markdown file

Board task 191. Status: approved by Maxim on 2026-12-27; changed the same day, at Maxim's
request, to run Claude hidden.

## Goal

Comment on any Markdown file open in the app, hand the comments to Claude, and
see when the changes are in. Today comments work only in Review, for documents
an agent attached to a task.

## What you'd see

**1. Comment.** Select text and press the comment button or `c`, as in Review.
The comments panel opens with the first comment, and a bar with **Update**
appears under the document. A file with no comments looks the same as today.

![Mockup: the comments panel on the right, Copy Request and Update at the bottom right](2026-12-27-request-changes-design-images/commenting.png)

**2. Update.** Claude makes the changes in the background, with no window, and
the bar shows "Claude is working…" with **Stop**. The file gets an orange dot in
its tab and in the sidebar while it waits. If Claude fails, stops, or leaves a
comment without a reply, the bar says why and offers **Try Again**, and you get a
notification.

(The mockups are from the first version, where Update opened Claude Desktop.)

![Mockup: orange dots next to notes.md, and the waiting bar at the bottom](2026-12-27-request-changes-design-images/waiting.png)

- **Open in Claude Desktop** opens a new Code chat with the request written, and
  you press Send there. It suits bigger changes you want to discuss.
- **Copy Request** copies the same text, for a chat that is already open or for
  another agent that has the MCP server. It also marks the file as waiting.
- **Cancel** takes the file out of waiting and keeps the comments.
- You can still add comments while waiting. The agent can't finish while any
  comment has no reply.

**3. Changes done.** You get a macOS notification, and clicking it opens the
file. The dot turns green until you open the file. The changed parts are
highlighted until you press **Done**, and each comment shows Claude's reply. Commenting again starts the
next round.

![Mockup: notes.md is open with the changed line highlighted and the reply under the comment; architecture.md has a green dot because its changes haven't been looked at yet](2026-12-27-request-changes-design-images/done.png)

**In Review.** After **Request Changes**, a message offers **Open in Claude
Desktop** and **Copy Request**. It doesn't open a chat by itself, because the
chat that wrote the document is often still open and is the better place to
paste the request.

## Approaches

1. **Open Claude Desktop with the request written.** Picked first, and kept as
   the second button.
2. **Only mark the file as waiting.** Simplest, but you have to remember to ask.
3. **Run Claude hidden in the background (picked).** One press and you stay in
   the app. It works with Claude Code only, and it can't ask you anything, so an
   unclear comment gets a reply that says so.

## How it works

**The hidden run** is one `claude -p` process per request, using the Claude Code
already installed and signed in on the Mac. The Agent SDK exists only for Python
and TypeScript and runs this same program. The run can:

- edit that one file, and nothing else;
- read the file's git repository, or its own folder outside one;
- use four MCP tools: `list_requested_changes`, `get_review_feedback`,
  `resolve_annotation` and `finish_changes`.

It has no shell and no web access, ignores the user's and the repository's
settings and hooks, and anything else is refused without asking. It starts the
MCP server inside this copy of the app, on the database that is open, so nothing
needs to be registered. It ends after 15 minutes at most, and when the app quits
or switches environment. Then the file stays in waiting.

**The link.** `claude://code/new?q=<request>&folder=<folder>`, as described in
[Anthropic's documentation](https://support.claude.com/en/articles/14729294-open-claude-desktop-with-a-link).
The folder is the file's git repository, or its own folder outside one. Claude
Desktop asks you to confirm the folder.

**The request** is short and holds no comment text. The agent reads the comments
through MCP, so later comments are included and long ones are never cut:

> Apply my review comments to `/full/path/notes.md`. Use the markdownpro MCP
> server: read them with `get_review_feedback` (document_id 171), edit the file,
> answer each comment with `resolve_annotation`, then call `finish_changes`.

For a document in Review, the last step is `submit_for_review`, as today.

**MCP server.** Reading and answering comments use the existing tools. Two are new:

- `list_requested_changes`: every document waiting for changes, so "apply my
  comments" also works in any chat without the request text.
- `finish_changes(document_id)`: marks the changes done. It is refused while a
  comment has no reply. If the agent decides against a change, it says so in the
  reply.

**Storage.** Comments use the existing tables. A file gets one entry of its own,
tied to no task or project, with the first comment. "Changes done" is a new state
value. No database migration is needed. These comments stay on this Mac: they
are not synced and not part of project exports.

**Highlights** compare the file as it was when you pressed Update with the file
when the agent finished, using the same comparison as Review. If you edit the
file yourself in between, your edits are highlighted too.

## Limits

- The app can't close the Claude chat when it's finished.
- With Claude Desktop, the app can't tell whether you pressed Send or whether Claude stopped halfway.
  The file stays in waiting until the agent finishes or you cancel.
- Notifications arrive while Markdown Pro is running. Otherwise the green dot is
  there at the next launch.
- An [open bug report](https://github.com/anthropics/claude-code/issues/106542)
  says Claude Desktop on macOS can ignore the folder in the link. On this Mac
  (20.3155.1) it asked to confirm the right folder and used it.

## Not included

Editing Markdown in the app, live progress of the Claude chat, comments on files
that aren't Markdown.

## Builder's calls

- A file that is waiting for your verdict in Review shows an **Open in Review**
  bar instead of a second set of comments.
- Notification permission is asked on the first Update, not at launch. If you
  decline, the dots still work.
- Update needs Claude Code, and Open in Claude Desktop needs Claude Desktop. A
  button whose app is missing isn't shown.
- In Review, Request Changes still offers only Open in Claude Desktop and Copy
  Request.
- The comments panel is moved out of the Review screen and shared, so both places
  behave the same.
- Built on top of the document width and tab changes from task 190.
