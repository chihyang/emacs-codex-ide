# Codex IDE for Emacs

[![Tests](https://github.com/chihyang/emacs-codex-ide/actions/workflows/test.yml/badge.svg)](https://github.com/chihyang/emacs-codex-ide/actions/workflows/test.yml)
[![GNU Emacs 28.1+](https://img.shields.io/badge/GNU%20Emacs-28.1%2B-blue.svg)](https://www.gnu.org/software/emacs/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

Codex IDE for Emacs is a pure Emacs Codex client, inspired by [claude-code-ide.el](https://github.com/manzaltu/claude-code-ide.el).

This package provides native integration with `codex app-server` which, unlike terminal-based wrappers, renders Codex sessions as normal Emacs buffers and keeps the interaction surface fully inside Emacs.

## Overview

### Features

- Runs Codex as an Emacs major mode with no terminal wrapper.
- Renders code blocks with full Emacs major-mode syntax highlighting instead of terminal-style formatting.
- Displays diffs using Emacs diff rendering, so patches look and read like they belong in Emacs, including a canonical session diff buffer that can follow live work or transcript position.
- Turns Codex file and code references into clickable Emacs widgets that jump straight to real buffers.
- Keeps approvals in-buffer with an interactive review flow for confirming commands and changes without leaving the session.
- Lets you expand or collapse transcript detail, so you can skim the headline progress or inspect the full turn-by-turn output.
- Uses MCP integration to give Codex awareness of your live Emacs window and buffer state when that extra context is available.
- Provides an interactive configuration menu for model choice, sandboxing, personality, and other session controls.
- Shows live header-line status for quota and token usage while a session is running.
- Lists a project's sessions, or those of every working directory, to
  resume, rename, fork, archive, or delete them, with a detail view for
  metadata and parent/subagent navigation.

### Screenshots

#### Codex mode inside Emacs

![Emacs state aware](https://github.com/dgillis/emacs-codex-ide/blob/1c0bb00a35c8fcb20e8a30e28cdc56d774267049/screenshots/codex-mode-inside-emacs.png)
_Codex knows what file and region inside Emacs is active._

#### Run multiple Codex sessions

![Multiple codex sessions](https://github.com/dgillis/emacs-codex-ide/blob/1c0bb00a35c8fcb20e8a30e28cdc56d774267049/screenshots/run-multiple-codex-sessions.jpg)
_Run and manage multiple agents at once._

#### Expandable Codex output

![Toggle agent output](https://github.com/dgillis/emacs-codex-ide/blob/1c0bb00a35c8fcb20e8a30e28cdc56d774267049/screenshots/expandable-codex-output.jpg)
_Expand or collapse detail within Codex output_

<!--
#### Emacs mode-based code rendering

![Major-mode syntax coloring](https://github.com/user-attachments/assets/2dc363f4-ab76-44c2-b45b-51729c908465)
_Code blocks rendered according to Emacs major mode._

#### Interactive approvals

![Interactive approvals](https://github.com/user-attachments/assets/0ab2989b-4cc1-47f9-adbf-cd273ae9fe1f)
_Emacs-widget based interactive approvals_
-->

## Installation

### Prerequisites

- Emacs 28.1 or higher
- Codex CLI installed and available on `PATH`
- `transient` installed
- `python3` and `emacsclient` available if you want the optional Emacs MCP bridge

### Installing Codex CLI

See the official app-server documentation: [OpenAI Codex app-server docs](https://developers.openai.com/codex/app-server#api-overview).

### Installing the Emacs Package

To install using `use-package` with `:vc` on Emacs 30+:

```emacs-lisp
(use-package codex-ide
  :vc (:url "https://github.com/dgillis/emacs-codex-ide" :rev :newest)
  :bind ("C-c C-;" . codex-ide-menu))
```

To install using `use-package` and [straight.el](https://github.com/radian-software/straight.el):

```emacs-lisp
(use-package codex-ide
  :straight (:type git :host github :repo "dgillis/emacs-codex-ide")
  :bind ("C-c C-;" . codex-ide-menu))
```

After installation, run `M-x codex-ide-menu` or `M-x codex-ide` to start a
session in the current buffer's directory.  Use `C-u M-x codex-ide` to choose
a different working directory.

## Getting Started

### `codex-ide-menu`

Use `M-x codex-ide-menu` as the main entry point. It opens a transient menu for starting a new session, continuing the most recent session, sending a prompt from the minibuffer, switching to existing buffers, opening buffer lists and the agent, plugin
(`P`), and skill (`$`) browsers, and adjusting configuration.  In a session
buffer, `C-c C-o` opens it.

Its Agent configuration submenu (`C`) sets the model, reasoning, approval
policy, sandbox, and personality, for the current session or for all of
them.  `v` there sets who answers approval requests: you, or Codex's
auto-review, where a reviewer subagent approves or denies each request by
its risk, as Claude Code's auto mode does.  The Auto-review preset turns it
on with the `on-request` policy and a workspace-write sandbox, as `codex
--approve-for-me` does.

![The main menu is the recommended starting point for everyday Codex IDE commands.](https://github.com/dgillis/emacs-codex-ide/blob/1c0bb00a35c8fcb20e8a30e28cdc56d774267049/screenshots/codex-ide-menu.png)

### Commands in each buffer: `?`

Every Codex buffer lists its own commands in a transient menu, grouped and
described, as `?` does in Magit: press `?` in lists, logs, diffs, and detail
pages, and `C-c ?` in session and loop buffers, where `?` is typed text.
Typing a key in the menu runs its command.  The menu shows the keys that
work in that buffer, including your own bindings, and leaves out commands
with no key.  The first time you open each kind of buffer, the echo area
says which key opens the menu; set `codex-ide-help-show-hint` to nil to
turn that off.

In detail pages, such as a log entry or an agent, `RET` on a section's
heading folds it, as on an ibuffer filter group, unless the heading names
a file to visit.
Lists, logs, diffs, and detail pages hide the line numbers of
`global-display-line-numbers-mode`, like Magit's buffers; set
`codex-ide-disable-line-numbers` to nil to keep them.

### `codex-ide-session-mode`

`codex-ide-session-mode` is the buffer interface to Codex. It renders the conversation transcript, keeps the active prompt editable in-place, streams assistant output, turns file references into links, and handles interruption or approval flows from inside Emacs.

Key bindings:

- `C-c RET` submits the active prompt.
- `C-c C-c` or `C-c C-k` interrupts the current response.
- `C-c C-a` opens the global agents browser.
- `C-c C-o` opens the main menu (`codex-ide-menu`), whose `P` and `$` open
  the plugin and skill browsers.
- `C-c C-d` opens the session diff buffer.
- `C-c C-l` opens the session log.
- `C-c C-e` reselects the `@file` or `@directory` mention at point.
- `C-c C-r` removes the `@file` or `@directory` mention at point or in the active region.
- `C-M-p` and `C-M-n` move between prompt lines.
- `M-p` and `M-n` cycle prompt history while point is in the active prompt.
- `TAB` and `S-TAB` move between clickable buttons and file links.

Typing `@` at a prompt boundary first opens completion for file-backed Emacs
buffers, ordered by buffer recency and annotated with their paths. Press `@`
again in that picker to switch to native file-name completion. If there are no
file-backed buffers, file-name completion opens directly. Path mentions are
highlighted immediately. Type `@` again while point is on a path mention, or
use `C-c C-e`, to edit its existing target without deleting it. Editing starts
with the buffer picker too; switching from there with `@` seeds file completion
with the mention's current path.
Path mentions are read-only tokens; use `C-c C-r`, Backspace at the end, or
Delete at the beginning to remove one without leaving a stale path binding.

Type `/agents` at the active prompt to open the global agents browser. The same
browser is available as `M-x codex-ide-agents` and from the main menu. Archived
sessions appear alongside active sessions with `Archived` in the Status column.
Type `/sessions`, or use `m` (Manage sessions) in the main menu or `M-x
codex-ide-sessions`, for the same list filtered to the current session's
directory; `/ /` then shows every session again.
Type `/subagents` to choose among the current session and its nested subagents.
Existing Emacs session buffers are reused; stored subagent threads open in a
normal session buffer when selected.
Type `/compact` to ask the Codex app server to compact the current session's
conversation context while preserving the state needed by later turns.
Type `/cd` to choose a new working directory without losing the conversation.
As in Codex CLI, this forks the stored history into the selected directory;
the same Emacs session buffer follows it and updates its buffer-local working
directory, generated name, and displayed project path.  The command is also
available as `M-x codex-ide-change-working-directory`.
Type `/fork` to confirm and fork the current session's complete stored history;
the new thread opens in the same working directory.
Type `/plan` to toggle Plan mode for the current session.  The next submitted
turn uses the selected Plan or Default collaboration mode; `/status` shows the
current mode, and the session header keeps it visible as `Mode: Plan` or
`Mode: Default`.  Reopened threads restore their persisted collaboration mode
from the app server.  Model and reasoning-effort presets for both modes are
discovered from `collaborationMode/list` and reused for later turns.  An
explicit `plan_mode_reasoning_effort` in the effective Codex config overrides
the Plan preset, including the explicit value `none`; it does not affect
Default mode.  When Plan mode asks a `request_user_input` question, the choices
and any permitted free-form answer are shown inline in the session buffer.
Type `/skills` to open the skills browser for the current project; it is also
available as `M-x codex-ide-skills`.  The browser lists discovered skills with
their availability, scope, description, and location.  `RET` opens
details, and `SPC` shows them in another window (`DEL` scrolls back),
including metadata, dependencies, discovery errors, and locally
available `SKILL.md` instructions; `v` visits the local source.  `e` and `d`
place enable and disable marks for `x` to execute; capital `E` and `D` act on
generic `>` marks, or the current row when no generic marks exist.  `u` clears
one mark, `U` clears all marks, and `g` forces app-server to rescan skills.
Mark keys always move to the next line and only mark skills the operation
applies to, as in `package-menu-mode`.
`% n`, `% a`,
`% c`, `% d`, and `% l` generically mark rows by Name, Availability, Scope,
Description, and Location respectively.  As in the agents list, `/`
filters by the same columns (`/ n`, `/ a`, `/ c`, `/ d`, `/ l`), `/ m`
shows the marked rows, and `/ /` shows every skill again.  Skill changes
automatically refresh `$skill` completion.
Type `/plugins` to open one package-list-style plugin browser for the current
project; it is also available as `M-x codex-ide-plugins`.  Installed and
available marketplace plugins appear together with Name,
Version, Installed, Enabled, Available, Marketplace, and Description
columns, sorted with installed plugins first and by name within each group.
`RET` opens details, and `SPC` shows them in another window (`DEL` scrolls
back).  `i`, `k`, `e`, and `d` place install, remove,
enable, and disable marks for `x` to execute; `m` places a generic `>` mark, and
capital `I`, `K`, `E`, and `D` act on generic `>` marks, or the current row when
no generic marks exist.  `u` clears one mark and `U` clears all marks.  `g` asks
for confirmation and then refreshes from app-server caches; `C-u g` asks and
then forces remote catalog refetching.  `% i`, `% e`, `% a`, `% n`, `% m`,
`% v`, and `% d` generically mark rows by Installed, Enabled, Available, Name,
Marketplace, Version, and Description.  Like `package-menu-mode`, mark keys
always move to the next line and only mark rows the operation applies to.
`/ i`, `/ e`, `/ a`, `/ n`, `/ M`, `/ v`, and `/ d` filter by the same
columns (Marketplace is on `/ M`, since `/ m` shows the marked rows in every
list), and `/ /` shows every plugin again.  A new filter replaces the
current one; it shows in the mode line and reuses the loaded catalog.
Opening the browser loads the full catalog from Codex's local catalog cache
via `plugin/list` and shows it once complete; no paging is needed.  `g` keeps
the current rows visible while it reloads from that cache, with progress in
the mode line, and `C-u g` asks Codex to refetch the remote catalog and update
its cache.  Plugin detail
reads and marked operations run asynchronously.  After an operation, only the
changed rows are updated in place with the operation's outcome (Codex's
installed list can lag behind remote installs), and plugin changes refresh
`$skill` completion in live sessions.
Without opening the browser, `M-x codex-ide-plugin-install`,
`codex-ide-plugin-uninstall`, `codex-ide-plugin-enable`, and
`codex-ide-plugin-disable` read one plugin with completion, offering only
plugins the operation applies to, annotated with version, marketplace, and
description.  Uninstall, enable, and disable complete over the small
`plugin/installed` response; install reuses an open browser's catalog, or
reads Codex's cached catalog first.  An open browser updates the changed row.
`M-x codex-ide-describe-plugin` describes one installed or installable plugin
(every plugin with a prefix argument), defaulting to the row at point in the
browser.  Like `RET` in the browser, it shows the catalog record at once and
fills in skills, apps, MCP servers, and hooks when `plugin/read` answers.
The view shows whether the plugin is installed, enabled, and available, with
`Install`, `Uninstall`, `Enable`, and `Disable` buttons for the operations
that apply, as in `describe-package`, and `g` reloads it;
after any plugin operation an open view shows the new state.
In the agents list, `RET` opens or resumes a session, and `SPC` shows its
detail view in another window, scrolling it when already shown (`DEL`
scrolls back); while it is visible, `n` and `p` update it, as in the
session log, and the plugin and skill lists do the same.  The view has
foldable Overview, Relationships, and Preview
sections.  Relationships links the parent and subagents, and the session it
was forked from and its forks, with a fork's directory when `/cd` moved it
elsewhere; a link shows that session's detail in place.  `o` there opens the session
and `l` its log, as do the buttons at the top.  `l` opens the session log,
and `e` renames it through the Codex app server. `c` starts a new session in the
selected row's working directory. `f` marks a session for forking and `F` forks
generic marks, or the current row when none exist. A fork copies the complete
stored conversation, stays in the same directory, and opens as a normal Codex
session.  As in the plugin and skill lists, mark keys always move to the next
line and only mark sessions the action applies to: `k` marks only sessions
running in this Emacs, `a` only unarchived ones, `r` only archived ones, and
`f` only sessions whose directory exists.  Capital keys say why when they
cannot act. While the agents buffer is visible, local
session events and a five-second fallback timer update it automatically;
`g` remains available for an immediate manual refresh. Customize
`codex-ide-agents-auto-refresh-interval` to change or disable timer polling,
or press `t` to toggle all automatic refreshes for the current agents buffer.
Session operations use `ibuffer`-style marks. `m` uses the generic `>` marker;
`d`, `k`, `a`, `r`, and `f` use the mnemonic `D`, `K`, `A`, `R`, and `F`
markers. Capital `D`, `K`, `A`, `R`, and `F` respectively delete, close,
archive, restore, or fork all generic `>` marks after confirmation; if there
are no generic marks, they act on the current row. `u` removes one mark and
`U` clears all marks. `% t`,
`% s`, `% r`, `% u`, and `% d` add generic
`>` marks by a case-insensitive regexp over the full Title, Status, Running In,
Updated, or Directory value. `x` dispatches all mnemonic marks in one confirmed
batch. Generic `>` marks are ignored and remain marked. Successful action rows
lose their marks; failed rows retain their original marker and appear in the
operation error buffer with a recovery tip.
As in the package menu, `/` filters the list: `/ d` to a directory (sessions
recorded through a symbolic link to it included), `/ t`, `/ s`, `/ r`, and
`/ u` by Title, Status, Running In, or Updated, and `/ m` to the marked
rows.  `/ d`, `/ s`, and `/ r` complete from the fetched values: choosing
one matches it exactly, and anything else typed is a regexp; `/ t` and
`/ u` read a regexp.  As in the package menu, a new filter replaces the
current one, including the directory `M-x codex-ide-sessions` starts with;
the mode line shows it, and `/ /` clears it.  Filtering reuses the fetched sessions, and marks on rows a filter
hides come back with the rows.  With no session at point in a list
filtered to a directory, `c` starts a session there.
The detail view uses clickable parent and subagent names; `^` moves to the
parent and `o` opens or resumes the displayed session.

### Session diff buffer

Codex IDE can show a canonical diff buffer for each session. Open it with
`C-c C-d` from a session buffer, `M-x codex-ide-session-diff-open`, or from
`M-x codex-ide-menu` with the `D` / `Session diff` entry.

The session diff buffer is derived from `diff-mode`, so normal Emacs diff
navigation and font-locking apply. It is tied to one Codex session and reuses a
stable buffer name ending in `-session-diff`, making it a good companion window
while Codex is editing files.

The buffer has three source states:

- `live`: show the latest or currently running turn diff. Use this while Codex
  is actively making changes and you want a live view of what is being edited.
  Incoming file-change updates refresh the buffer automatically.
- `transcript`: show the diff for the prompt/response at point in the session
  transcript. Use this when reviewing earlier turns or comparing what changed
  at different points in the conversation. Moving point in the session buffer
  updates the diff buffer when the selected turn changes.
- `pinned`: keep showing one selected turn. Use this when you want the diff to
  stay fixed while you move around the transcript or while newer activity
  arrives.

Key bindings in `codex-ide-session-diff-mode`:

- `g` refreshes the diff buffer.
- `l` switches to `live`.
- `t` switches to `transcript`.
- `p` switches to `pinned`.
- `C-c TAB` toggles the file diff at point.
- `C-c C-a` collapses all file diffs.
- `C-c C-e` expands all file diffs.
- `RET` jumps from a diff line to the corresponding source file location when
  Codex IDE can resolve it.

When a session diff buffer refreshes, Codex IDE preserves the expanded or
collapsed state of existing file and hunk sections. Newly added file sections
start expanded while all existing file sections are expanded; if any existing
file section is collapsed, new file sections start collapsed as well. Customize
`codex-ide-diff-new-file-section-fold-predicate` to change this policy.

The session diff buffer is separate from static turn diff buffers. Use the
session diff when you want an automatically updating view; use a turn-specific
diff when you want a snapshot.

### Session log

The session log is a read-only, `magit-log`-style map of one session. Open it
with `C-c C-l` from a session buffer, `l` in the agents list, or
`M-x codex-ide-session-log`. It reads the complete stored history, not only
the turns restored into the transcript, and works for sessions that are not
open.  If the session's log is already open, the command just shows it,
without reading the session again; press `g` in the log to refresh it.

Like `magit-log`, every line has fixed-width columns: a short id (the last
seven characters of the Codex id), the graph (`*` on a turn, `|` along the
session's lane), a one-character type, the message truncated
with `...` to fit the window, and how long ago it happened.  Turns are listed
in the order they happened, and point starts on the newest.  Each turn shows
its prompt (`>`) and, hanging off it in a tree, every item that followed:
commands, file changes, tool calls, and Codex's messages, ending with its final
reply (`<`).  `TAB` on any line of a turn collapses it to its prompt and final
reply; set `codex-ide-session-log-expand-turns` to nil to start collapsed.
Commands are shown without their shell wrapper, and reasoning that Codex
stored without a readable summary gets no line.

```text
turn1   * > Fix the refresh race                   1 hour
c1      | | $ make test
f1      | | + a.el
a1      | `-< Fixed the race. Added a test.
turn2   * > Run the full suite                     2 minutes
```

Type characters:

| Type | Entry |
| --- | --- |
| `>` | Prompt |
| `<` | Codex message (the last one in a turn is its reply) |
| `~` / `=` | Reasoning / plan |
| `$` | Command |
| `+` | File change |
| `@` | MCP or other tool call |
| `&` | Subagent call |
| `?` | Web search |
| `#` | Image |
| `^` | Context compaction |
| `.` | Anything else |

You don't need to memorize these: eldoc names the type of the line at point
in the echo area, in the type's color, with what sets it apart, such as the
files a change touched, e.g. `file change: edited ev-view.c, ev-window.c ·
added ev-utils.h`.  Only the unusual is named: a failure (`failed with exit
2`) or an entry still running, but not a normal completion; otherwise the
entry's content is shown.  The full metadata, such as whole paths, the
command's directory and the files it read or searched, when the entry
started, and how long it took, is on its detail page (`SPC`).  Hovering an
item line with the mouse, or `C-h .` on it, lists the keys that act on it.

Columns are colored like `magit-log`: the id like `magit-hash`, the tree like
`magit-log-graph`, the time like `magit-log-date`, and the message in the
default face.  Type characters are colored like magit's ref labels (prompts
like local branches, replies like remote branches, tools like tags), and in
the error or warning face for failed or running entries.  Customize the
`codex-ide-session-log` face group to change them.  The full message stays in
the buffer, so `isearch` and `occur` find text past the truncation, and the
log re-renders when its window is resized.

Key bindings in `codex-ide-session-log-mode`:

- `TAB` expands or collapses the turn at point, from any of its lines.
- `S-TAB` collapses every turn, or expands them all when all are collapsed,
  from any line, as `S-TAB` folds the whole buffer in Magit and Org.
  Collapsed turns still show their prompt and final reply.  `S-TAB` folds
  every top-level section the same way in the other sectioned buffers:
  diffs, and the log entry and agent detail pages.
- `n` and `p` move between visible entries; `M-n` and `M-p` move between turns.
- `RET` goes to the entry at point in the session transcript: the item itself
  on an item line, or the prompt text (after its `> `) on a turn line.  It
  resumes the session first when it is not open.
- `SPC` shows the entry at point in another window and scrolls it when it
  is already shown; `DEL` scrolls back.  Like a Magit revision, the page
  starts with the entry's metadata (status, exit code, directory, start
  time, duration, id), then its content in sections that fold with `TAB`:
  a message's text, a command's output, each changed file with its diff, a
  tool call's arguments and result.  On a turn heading it shows the whole
  turn, one section per item.  Paths are links: `RET` or a click visits a
  file, and `RET` on a diff line visits that line of the file.  `j` there
  jumps to the entry in the transcript, like `RET` in the log, and `s`
  shows the session's detail page; the buttons at the top do the same.
  While that window is visible, `n` and `p` update it.
- `g` re-reads the session, keeping expanded turns and point.
- `w` copies the entry at point: a turn's prompt, or an item's content (a
  message's text, a command without its shell wrapper, the changed paths, a
  search query, and so on).  With an active region it copies the region;
  with `C-u` it copies the entry's full Codex id.
- `d` shows changes in a `diff-mode` buffer: on a file change (`+`) line,
  that change; on a turn's line, every change the turn made.  The diff
  comes from the stored session, so the session need not be open, and
  `diff-mode`'s keys work as usual (`RET` on a hunk visits the changed line,
  `q` closes the diff).
- `o` on a file change opens the changed file at its first changed line.
  When the change touched several files, it asks which, with the same picker
  as `@` mentions, listing only those files.
- `f` forks the session just before the turn at point (from its turn line or
  any of its item lines), to redo that turn: the fork keeps every earlier
  turn, and its prompt holds the turn's prompt, ready to edit and send.  On
  the first turn there is nothing to keep, so a new session starts instead.
  In the fork graph, it forks the session that owns the turn.
- `l a` shows the session's whole fork family as a graph, like
  `magit-log-all`; `l l` goes back to this session alone, like
  `magit-log-current`.  The family is read the first time it is shown;
  switching back and forth after that reads nothing, and `g` reads it
  again.  On an entry's `SPC` page, `l l` and `l a` go to its log, on the
  entry's line.  See below.
- `C-c C-a` opens the agents list, as in a session buffer.
- `q` quits the window.

#### Fork graph

`l a` draws the session, the session it was forked from, and all their forks,
recursively, as lanes, the way `magit-log --graph` draws branches, with the
same ASCII characters.  Time runs downward, as in the rest of the log, so a
fork's lane opens (`|\`) just below the turn it was forked at and ends at
its last turn, which shows the session's short name in parentheses, where
Magit shows refs.  A fork that has nothing of its own yet shows its name on
the turn it was forked at.

```text
4c1e2a9 * > Fix the refresh race in agents list           2 hours
7d03b1e * > Keep point on the renamed row                 2 hours
        |\
9a2f0c4 | * > Use a timer instead                         1 hour
b81e7d2 * | > Run the full suite                          1 hour
e5c93a0 | * > (use-a-timer-instead) Add a timer test      40 minutes
f02b6d8 * > (fix-the-refresh-race) Update README          10 minutes
```

Short names are the title's first words, lowercased and joined with `-`.
Sessions that share a title get the last characters of their ids.  On any
line, `RET`, `SPC`, `w`, `d`, `o`, and `f` act on the session that owns the
turn.  Finding the family reads every listed session, which takes a moment
with many sessions; `g` reads it again.

## Examples

#### Codex session buffer mode

https://github.com/user-attachments/assets/e3e7be19-8774-4ae9-bef4-354ee45f9355

https://github.com/user-attachments/assets/ee21a396-9045-4b65-b0b4-0c17509a2841

## License

This project is licensed under the [MIT License](https://opensource.org/licenses/MIT).

## Disclaimer

Codex(R) is a trademark of OpenAI. Codex(R) is an application developed by OpenAI.

This project is not affiliated with, endorsed by, or sponsored by OpenAI.
