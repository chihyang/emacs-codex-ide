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
- Can draw LaTeX math in replies as typeset images, when you turn it on
  and the optional `latex-to-svg-backend` package and a TeX installation
  are present (see [Math formulas](#math-formulas)); formulas still copy
  as LaTeX.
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
- Optional, to see math typeset (off by default): Emacs 29.1 or higher, the
  `latex-to-svg-backend` package, and `latex` and `dvisvgm` from a TeX
  installation (see [Math formulas](#math-formulas))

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

Its Agent configuration submenu (`C`, or `/settings` in a session) sets the
model, reasoning, permissions, and personality, for the current session or
for all of them.  It shows the settings that the session's agent has.  `v` there sets who answers approval requests: you, or Codex's
auto-review, where a reviewer subagent approves or denies each request by
its risk, as Claude Code's auto mode does.  The Auto-review preset turns it
on with the `on-request` policy and a workspace-write sandbox, as `codex
--approve-for-me` does.

![The main menu is the recommended starting point for everyday Codex IDE commands.](https://github.com/dgillis/emacs-codex-ide/blob/1c0bb00a35c8fcb20e8a30e28cdc56d774267049/screenshots/codex-ide-menu.png)

### Agents reviewing each other: `codex-ide-talk`

`M-x codex-ide-talk` links two sessions, such as one of Claude and one of
Codex, existing or new.  When the agent in either finishes some work, the other
reviews it, the first fixes the findings it agrees with, and the other reviews
again, all without you.  This ends when:

- the reviewer finds no more problems,
- the working agent needs a decision from you,
- you interrupt either agent, or a turn fails, or
- you run `codex-ide-talk-stop`, which also ends the link.

The agents know that they can ask for a review: a short note goes with the
prompts you send while they are linked.  They should not ask for one after just
answering a question.  `C-c C-t` has the last answer reviewed anyway, or the
coming one while the agent still works; with `C-u` you can say what to look at.
By default, a loop allows up to ten review rounds. If the final review has
findings, the working agent gets one last turn to address them before the loop
pauses for you. Set `codex-ide-talk-max-rounds` to change the limit, or to
`nil` for unlimited reviews.

Each message is an ordinary prompt, so you can read along in both buffers.  It
waits while the receiving agent is busy, and does not disturb a prompt you are
writing.  What you add to a review while it runs can show up in the answer that
the other agent gets.  Each agent keeps its own permissions: to be sure that a
reviewer changes nothing, make its session read-only.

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

### With Evil

In lists, logs, diffs, and detail pages, Evil's keys work as everywhere else,
and the buffer's own keys come after your local leader: `SPC m` in Doom, `,`
in Spacemacs and plain Evil, or the one you set with `evil-set-leader`.  With
`,`, for example, `, d` marks a session for deletion in the agents list, and
`, l a` draws the fork graph in a session log.

`RET`, `TAB`, `q`, and `?` need no leader.  In the menu that `?` opens, type
the keys as shown, without it: `? d`.

To use another key, or nil for none, set it before Evil and codex-ide are
loaded:

```emacs-lisp
(setq codex-ide-evil-leader "-")
```

Session buffers, where you type prompts, are left as they are.  Evil is
optional, and codex-ide does not load it.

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

Links in replies, to files or web pages, open with `RET` or a click.  As
with `markdown-hide-urls`, a link shows its target as one character,
`[label](∞)`, while its markdown source stays in the buffer, so copying
a link copies `[label](target)`.  `M-x codex-ide-renderer-toggle-url-hiding`
shows or hides targets in the current buffer, like
`markdown-toggle-url-hiding`; set `codex-ide-renderer-hide-urls` to nil
to show them everywhere, and `codex-ide-renderer-url-character` to change
the character.  Links inside tables show their labels only, as in eww,
so tables keep their layout; the target shows in the echo area.  `w` on
any link copies its target, and copying a whole table copies its
markdown.

#### Mentioning buffers and files: `@`

- Typing `@` at a prompt boundary opens completion over file-backed Emacs
  buffers, most recent first, annotated with their paths.  Press `@` again
  in that picker to switch to native file-name completion.  With no
  file-backed buffers, file-name completion opens directly.
- Path mentions are highlighted immediately and are read-only tokens.
- To change a mention's target, type `@` on it or press `C-c C-e`.  Editing
  starts with the buffer picker too; switching to file completion with `@`
  starts from the mention's current path.
- To remove a mention, press `C-c C-r`, Backspace at its end, or Delete at
  its beginning; this leaves no stale path binding.

#### Mentioning skills: `$`

At a mention boundary, `$` reads a skill with completion over the
session's skills, annotated with their descriptions, and inserts it as
`$name`.  Codex receives it as that skill, read from its `SKILL.md`.
Anywhere else, `$` inserts itself.  The completion list follows skill and
plugin changes.

#### Running shell commands: `!`

At an empty prompt, `!` reads a shell command in the minibuffer, with
Emacs's usual command and file name completion and the history of
`shell-command`, and runs it.  Submitting a prompt that starts with `!`
does the same.

- The command runs locally and synchronously, in the session's directory.
- The command and its output are sent to Codex with your next prompt, so you
  can refer to them.  The line below that prompt says so.  The middle of a
  very long output is left out.
- The transcript shows the command, its output, and how it ended, such as
  its exit code.
- `C-g` interrupts it.

#### Slash commands

At an empty prompt, `/` reads one of these with completion and runs it;
you can also type a command and submit it:

| Command | What it does |
| --- | --- |
| `/agents` | Open the agents list of every session (see [Managing sessions](#managing-sessions-the-agents-list)) |
| `/sessions` | Open the agents list filtered to this session's directory |
| `/subagents` | Choose among this session and its nested subagents |
| `/compact` | Ask the app server to compact the conversation context, keeping what later turns need |
| `/cd` | Move the session to another working directory without losing the conversation |
| `/fork` | Fork the session's complete stored history, after confirming |
| `/permissions` | Choose what the agent may do without asking (see below) |
| `/plan` | Toggle Plan mode (see below) |
| `/settings` | Open the Agent configuration menu, with all settings |
| `/status` | Show the session's status, including its collaboration mode |
| `/skills` | Open the [skills browser](#skills-browser) |
| `/plugins` | Open the [plugin browser](#plugin-browser) |

Details:

- `/subagents` reuses existing session buffers; a stored subagent thread
  opens in a normal session buffer.
- `/cd`, like Codex CLI, forks the stored history into the chosen
  directory.  The same Emacs buffer follows it and updates its working
  directory, generated name, and displayed project path.  It is also
  `M-x codex-ide-change-working-directory`.
- `/fork` opens the new thread in the same working directory.

#### Permissions

`/permissions` sets what the agent of the current session may do, and who
approves the rest.  It is also `M-x codex-ide-set-permissions`, and `A` in
`codex-ide-menu`.

| Level | What it means |
| --- | --- |
| Read-only | Codex reads files, and asks you before anything else |
| Ask | Codex works in the project, in a sandbox, and asks you to go beyond it |
| Auto | As Ask, but Codex's reviewer agent answers instead of you |
| Full access | No sandbox and no questions; you have to confirm this one |

- The header shows the level, such as `Permissions: Ask`.  A turn that is
  already running keeps the level it started with.
- A level stands for an approval policy, reviewer, and sandbox mode.  You
  can still set these one by one in the Agent configuration menu, also for
  future sessions; a combination that is none of the levels shows as
  `Custom`.  Settings or presets that amount to Full access, such as the
  Danger preset, have to be confirmed too.
- Permissions are independent of Plan mode: you can plan with any level.

#### Plan mode

`/plan` toggles Plan mode for the current session:

- The next submitted turn uses the selected Plan or Default collaboration
  mode.  `/status` shows the mode, and the header shows `Mode: Plan` or
  `Mode: Default`.
- Reopened threads restore their collaboration mode from the app server.
- Model and reasoning-effort presets for both modes come from
  `collaborationMode/list` and are reused for later turns.
- An explicit `plan_mode_reasoning_effort` in the effective Codex config
  overrides the Plan preset, including the value `none`; it does not
  affect Default mode.
- When Plan mode asks a `request_user_input` question, the choices and any
  permitted free-form answer are shown inline in the session buffer.

#### Math formulas

Codex often writes math as LaTeX.  The session buffer recognizes these
formulas:

| Written as | Kind |
| --- | --- |
| `$$ … $$`, `\[ … \]` | Display math; may span lines, but not a blank line |
| `$ … $`, `\( … \)` | Inline math, on one line |

A `$` counts only when it plausibly delimits math, so prices (`$5 and
$10`) and skill mentions (`$skill-a/$skill-b`) stay text.  Nothing in code
is treated as math, and `*` or `_` in a formula is never taken for bold or
italics.

Out of the box, formulas show as LaTeX.  To see them typeset as images,
install these yourself:

1. **Emacs 29.1 or higher**, in a graphical frame with SVG support
   (`(image-type-available-p 'svg)` returns `t`).
2. **The `latex-to-svg-backend` package**, version 0.16.1 or newer, from
   MELPA: `M-x package-install RET latex-to-svg-backend RET`.
3. **`latex` and `dvisvgm`** on your `PATH`, from a TeX installation such
   as [TeX Live](https://tug.org/texlive/) or MiKTeX.  On recent Debian
   or Ubuntu, `sudo apt install texlive-latex-base dvisvgm`; on macOS,
   MacTeX includes both.

Then turn drawing on.  It is off by default, because it runs LaTeX on
formulas Codex writes, without asking each time.  LaTeX can read local
files, so a formula like `\input{~/.ssh/config}` would show that file's
contents in the image (on your screen only; nothing is sent back to
Codex), and Codex's replies can be steered by files and pages it reads.
Turning it on is your choice to accept that:

```elisp
(codex-ide-renderer-math-images-mode 1)
```

or `M-x codex-ide-renderer-math-images-mode` for the current session.

Until drawing works, formulas stay as LaTeX.  The first time a reply has
math that a graphical frame could show, a message says what to install,
or, when all is installed, how to turn drawing on; set
`codex-ide-renderer-math-images-hint` to nil to silence it.  When drawing
is on and the package is installed but `latex` or `dvisvgm` is not, the
package itself warns, naming the missing program.

Once drawing works:

- Images compile in the background and are cached on disk, so a formula
  shows as LaTeX for a moment the first time, and at once after that.
- They take the text's color and size, and follow theme changes, font
  changes, and `text-scale-adjust`.
- Hovering over a formula shows its LaTeX.  A formula LaTeX rejects stays
  as LaTeX, and hovering shows why.
- Copying text copies formulas as LaTeX.
- Turning `codex-ide-renderer-math-images-mode` off shows every
  formula's LaTeX again.
  `codex-ide-renderer-math-images-display-scale` sets the size of display
  math relative to inline math.


### Managing sessions: the agents list

The agents list shows every session, with archived ones alongside active
ones (`Archived` in the Status column).  Open it with `/agents`, `C-c C-a`
in a session buffer, `M-x codex-ide-agents`, or the main menu.  `/sessions`,
`m` (Manage sessions) in the main menu, or `M-x codex-ide-sessions` open it
filtered to the current session's directory.

Keys:

- `RET` opens or resumes the session at point.
- `SPC` shows its detail view in another window, scrolling it when already
  shown; `DEL` scrolls back.  While the view is visible, `n` and `p`
  update it, as in the session log.
- `l` opens the session log, and `e` renames the session through the app
  server.
- `c` starts a new session in the row's working directory.  In a list
  filtered to a directory, with no session at point, it starts one there.
- `g` refreshes now, and `t` turns automatic refreshing off or on for this
  buffer.

The detail view has foldable Overview, Relationships, and Preview sections:

- Relationships links the parent and subagents, and the session it was
  forked from and its forks, with a fork's directory when `/cd` moved it
  elsewhere.  A link shows that session's detail in place.
- `^` moves to the parent.  `o` opens or resumes the displayed session and
  `l` opens its log, as do the buttons at the top.

#### Marks and actions

Session operations use `ibuffer`-style marks:

| Mark key | Marker | Action | Marks only | Acts on `>` marks |
| --- | --- | --- | --- | --- |
| `d` | `D` | delete | any session | `D` |
| `k` | `K` | close | sessions running in this Emacs | `K` |
| `a` | `A` | archive | unarchived sessions | `A` |
| `r` | `R` | restore | archived sessions | `R` |
| `f` | `F` | fork | sessions whose directory exists | `F` |

- `x` runs every mnemonic mark in one confirmed batch.  Generic `>` marks
  are ignored and stay marked.
- `m` places a generic `>` mark.  The capital keys act, after confirming,
  on every `>` mark, or on the current row when there is none, and say why
  when they cannot act.
- `% t`, `% s`, `% r`, `% u`, and `% d` add `>` marks by a case-insensitive
  regexp over the full Title, Status, Running In, Updated, or Directory.
- `u` removes one mark, and `U` clears all marks.
- As in the plugin and skill lists, mark keys always move to the next line
  and only mark sessions the action applies to.
- Rows that succeed lose their marks.  Rows that fail keep them and appear
  in the operation error buffer with a recovery tip.
- A fork copies the complete stored conversation, stays in the same
  directory, and opens as a normal Codex session.

#### Filters

As in the package menu, `/` filters the list:

- `/ d` shows one directory, including sessions recorded through a symbolic
  link to it; `/ t`, `/ s`, `/ r`, and `/ u` filter by Title, Status,
  Running In, or Updated; `/ m` shows the marked rows; `/ /` shows every
  session again.
- `/ d`, `/ s`, and `/ r` complete from the fetched values: choosing one
  matches it exactly, and anything else typed is a regexp.  `/ t` and `/ u`
  read a regexp.
- A new filter replaces the current one, including the directory
  `M-x codex-ide-sessions` starts with.  The mode line shows it.
- Filtering reuses the fetched sessions, and marks on rows a filter hides
  come back with the rows.

#### Automatic refresh

While the agents buffer is visible, local session events and a five-second
fallback timer update it.  Customize `codex-ide-agents-auto-refresh-interval`
to change or disable the timer, or press `t` to turn all automatic refreshes
off for the current buffer.

### Skills browser

Open it with `/skills` or `M-x codex-ide-skills`.  It lists the current
project's discovered skills with their availability, scope, description,
and location.

- `RET` opens a skill's details, and `SPC` shows them in another window
  (`DEL` scrolls back): metadata, dependencies, discovery errors, and the
  locally available `SKILL.md` instructions.  While they are visible, `n`
  and `p` update them.  `v` visits the local source.
- `e` and `d` place enable and disable marks for `x` to run.  Capital `E`
  and `D` act on generic `>` marks, or the current row when there are none.
- `u` clears one mark and `U` clears all marks.
- `% n`, `% a`, `% c`, `% d`, and `% l` add `>` marks by Name,
  Availability, Scope, Description, and Location.
- `/ n`, `/ a`, `/ c`, `/ d`, and `/ l` filter by the same columns, `/ m`
  shows the marked rows, and `/ /` shows every skill again.
- `g` asks the app server to rescan skills.

As in `package-menu-mode`, mark keys always move to the next line and only
mark skills the operation applies to.  Skill changes refresh `$skill`
completion automatically.

### Plugin browser

Open it with `/plugins` or `M-x codex-ide-plugins`.  Like the package list,
it shows installed and available marketplace plugins together, with Name,
Version, Installed, Enabled, Available, Marketplace, and Description
columns, installed plugins first and by name within each group.

- `RET` opens a plugin's details, and `SPC` shows them in another window
  (`DEL` scrolls back).  While they are visible, `n` and `p` update them.
- `i`, `k`, `e`, and `d` place install, remove, enable, and disable marks
  for `x` to run.  `m` places a generic `>` mark, and capital `I`, `K`,
  `E`, and `D` act on `>` marks, or the current row when there are none.
- `u` clears one mark and `U` clears all marks.
- `% i`, `% e`, `% a`, `% n`, `% m`, `% v`, and `% d` add `>` marks by
  Installed, Enabled, Available, Name, Marketplace, Version, and
  Description.
- `/ i`, `/ e`, `/ a`, `/ n`, `/ M`, `/ v`, and `/ d` filter by the same
  columns (Marketplace is on `/ M`, since `/ m` shows the marked rows in
  every list), and `/ /` shows every plugin again.  A new filter replaces
  the current one, shows in the mode line, and reuses the loaded catalog.
- `g` asks, then reloads from Codex's catalog cache, keeping the current
  rows visible with progress in the mode line.  `C-u g` asks, then has
  Codex refetch the remote catalog and update its cache.

As in `package-menu-mode`, mark keys always move to the next line and only
mark rows the operation applies to.

How it loads and updates:

- Opening the browser loads the full catalog from Codex's local catalog
  cache through `plugin/list` and shows it once complete; there is no
  paging.
- Plugin detail reads and marked operations run asynchronously.
- After an operation, only the changed rows update in place, with the
  operation's outcome (Codex's installed list can lag behind remote
  installs).  Plugin changes refresh `$skill` completion in live sessions.

Without opening the browser:

- `M-x codex-ide-plugin-install`, `codex-ide-plugin-uninstall`,
  `codex-ide-plugin-enable`, and `codex-ide-plugin-disable` read one
  plugin with completion, offering only plugins the operation applies to,
  annotated with version, marketplace, and description.  Uninstall, enable,
  and disable complete over the small `plugin/installed` response; install
  reuses an open browser's catalog, or reads Codex's cached catalog first.
  An open browser updates the changed row.
- `M-x codex-ide-describe-plugin` describes one installed or installable
  plugin (every plugin with a prefix argument), defaulting to the row at
  point in the browser.  Like `RET` in the browser, it shows the catalog
  record at once and fills in skills, apps, MCP servers, and hooks when
  `plugin/read` answers.  The view shows whether the plugin is installed,
  enabled, and available, with `Install`, `Uninstall`, `Enable`, and
  `Disable` buttons for the operations that apply, as in
  `describe-package`; `g` reloads it, and after any plugin operation an
  open view shows the new state.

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
