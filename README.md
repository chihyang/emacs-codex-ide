# Codex and Claude IDE for Emacs

[![Tests](https://github.com/chihyang/emacs-codex-ide/actions/workflows/test.yml/badge.svg)](https://github.com/chihyang/emacs-codex-ide/actions/workflows/test.yml)
[![GNU Emacs 28.1+](https://img.shields.io/badge/GNU%20Emacs-28.1%2B-blue.svg)](https://www.gnu.org/software/emacs/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

Codex and Claude IDE for Emacs is a pure Emacs client, inspired by [claude-code-ide.el](https://github.com/manzaltu/claude-code-ide.el).

It talks to each agent natively: to Codex through `codex app-server`, and to Claude through the `claude` CLI's streaming JSON mode (`stream-json`). Unlike terminal-based wrappers, it renders sessions as normal Emacs buffers and keeps all interaction inside Emacs.

## Overview

### Features

- [Codex and Claude sessions](#sessions) as real Emacs buffers, no terminal wrapper (`codex-ide`, `codex-ide-claude`).
- A powerful [agents manager](#agents-list) for Codex and Claude, with familiar Emacs keys and tabulated UI, to review, resume, rename, fork, archive (Codex only), or delete sessions (`codex-ide-agents`).
- A `magit-log` style [graph](#session-log) for reviewing session metadata, forking at any turn, and displaying the fork relationship between sessions (`codex-ide-session-log`).
- Two agents talking with each other back and forth for [code review](#agents-reviewing-each-other) (`codex-ide-talk`).
- Managing Codex and Claude [skills and plugins](#skills-and-plugins) within Emacs (`codex-ide-skills`, `codex-ide-claude-skills`, `codex-ide-plugins`, `codex-ide-claude-plugins`).
- Interactive [session configuration](#main-menu) for model choice, sandboxing, permissions, personality, and many other controls
  (by `/` or `codex-ide-menu`).
- Consistent keys across codex-ide's buffers, with [transient menu](#commands-in-each-buffer) (`?`).
- Familiar CLI [prompt keys](#writing-prompts) (`!`, `@`, `$`, `/`) with Emacs completion.
- Code rendering with full Emacs major-mode syntax highlighting.
- Math renders in real time (off by default, see [Math formulas](#math-formulas)); copying as LaTeX.
- Adaptive tables fitting the window.
- [Diff rendering](#session-diff) using Emacs diff.
- Expandable transcript detail.
- Live header-line status for quota and token usage.

### Screenshots

#### A session inside Emacs

![Emacs state aware](https://github.com/dgillis/emacs-codex-ide/blob/1c0bb00a35c8fcb20e8a30e28cdc56d774267049/screenshots/codex-mode-inside-emacs.png)
_Codex knows what file and region inside Emacs is active._

#### Multiple sessions

![Multiple codex sessions](https://github.com/dgillis/emacs-codex-ide/blob/1c0bb00a35c8fcb20e8a30e28cdc56d774267049/screenshots/run-multiple-codex-sessions.jpg)
_Run and manage multiple agents at once._

#### Expandable output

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
- The CLI of at least one agent, installed, logged in, and available on `PATH`:
  `codex` for Codex, `claude` for Claude Code
- `transient` 0.9.0 or higher, which the methods below install when needed
- `python3` and `emacsclient` available if you want the optional Emacs MCP bridge
- Optional, to see math typeset (off by default): Emacs 29.1 or higher, the
  `latex-to-svg-backend` package, and `latex` and `dvisvgm` from a TeX
  installation (see [Math formulas](#math-formulas))

### Installing the agents

- Codex: see the [Codex app-server docs](https://developers.openai.com/codex/app-server#api-overview).
- Claude Code: see the [Claude Code docs](https://docs.claude.com/en/docs/claude-code).

### Installing the Emacs Package

Pick the one that matches your setup.  Each installs from
[chihyang/emacs-codex-ide](https://github.com/chihyang/emacs-codex-ide), and
`transient` along with it if your Emacs needs a newer one.

NonGNU ELPA has a different package that is also called `codex-ide`, so
`M-x package-install RET codex-ide` does not install this one.

#### `use-package` with `:vc` (Emacs 30+)

```emacs-lisp
(require 'package-vc)
(add-to-list 'package-vc-selected-packages
             '(codex-ide :url "https://github.com/chihyang/emacs-codex-ide"))

(use-package codex-ide
  :vc (:url "https://github.com/chihyang/emacs-codex-ide" :rev :newest)
  :defer t)
```

Keep the `add-to-list` form: without it, Emacs uses the build settings of the
package on NonGNU ELPA, and the installation fails.

#### `package-vc-install` (Emacs 29+)

Evaluate this once:

```emacs-lisp
(require 'package-vc)
(let ((spec '(codex-ide :url "https://github.com/chihyang/emacs-codex-ide")))
  (add-to-list 'package-vc-selected-packages spec)
  (package-vc-install spec))
```

#### `use-package` with [straight.el](https://github.com/radian-software/straight.el)

```emacs-lisp
(use-package codex-ide
  :straight (:type git :host github :repo "chihyang/emacs-codex-ide"
             :files (:defaults "bin"))
  :defer t)
```

Here and below, `"bin"` adds the script of the optional Emacs MCP bridge.
Everything else works without it.

#### Doom Emacs

In `packages.el` in your Doom directory:

```emacs-lisp
(package! codex-ide
  :recipe (:host github :repo "chihyang/emacs-codex-ide"
           :branch "main" :files (:defaults "bin")))
```

Then run `doom sync` and restart Emacs.

#### Spacemacs

In your `.spacemacs`, add the package to `dotspacemacs-additional-packages`:

```emacs-lisp
dotspacemacs-additional-packages
'((codex-ide :location (recipe :fetcher github
                               :repo "chihyang/emacs-codex-ide"
                               :files (:defaults "bin"))))
```

Then restart Emacs, or reload the configuration with `SPC f e R`.

#### Starting

Run `M-x codex-ide` for Codex or `M-x codex-ide-claude` for Claude; see
[Sessions](#sessions).  `M-x codex-ide-menu` opens a menu of the main commands,
where starting and continuing a session are for Codex only.

codex-ide binds no global keys.  Bind the commands you use often to keys you
like.

## Guide

- [Sessions](#sessions): [prompts](#writing-prompts), [approvals](#approvals), [permissions](#permissions), [plan mode](#plan-mode), [diffs](#session-diff), [math](#math-formulas)
- [Agents list](#agents-list)
- [Session log](#session-log) and [fork graph](#fork-graph)
- [Agents reviewing each other](#agents-reviewing-each-other)
- [Skills and plugins](#skills-and-plugins)
- [Menus and keys](#menus-and-keys)

### Sessions

#### Starting a session

| To | Use |
| --- | --- |
| Start a Codex session | `M-x codex-ide` |
| Start a Claude session | `M-x codex-ide-claude` |
| Continue this directory's latest Codex session | `M-x codex-ide-continue` |
| Open or resume any session | `RET` in the [agents list](#agents-list) |
| Show the current project's session | `M-x codex-ide-switch-to-buffer` |

A new session works in the current buffer's directory; with `C-u`, the first
two ask for another.  Sessions of both agents can be open at the same time.

#### The session buffer

A session buffer has three parts:

- **The header line** shows the buffer the agent is told about (`Focus`), the
  mode, permissions, model, quota, and context use.
- **The transcript** holds your prompts, the agent's replies, and what it did:
  commands, file changes, and tool calls.  `C-c C-v` switches between standard
  and compact detail.
- **The prompt** at the end is ordinary editable text.

Keys:

| Key | What it does |
| --- | --- |
| `C-c RET` | Send the prompt |
| `C-c C-c`, `C-c C-k` | Interrupt the agent |
| `M-p`, `M-n` | Previous and next prompt in the history, at the prompt |
| `C-M-p`, `C-M-n` | Move between the prompts in the transcript |
| `TAB`, `S-TAB` | Move between buttons and links |
| `C-c C-v` | Switch the level of detail |
| `C-c C-d` | Open the [session diff](#session-diff) |
| `C-c C-l` | Open the [session log](#session-log) |
| `C-c C-a` | Open the [agents list](#agents-list) |
| `C-c C-t` | Have the answer [reviewed](#agents-reviewing-each-other) by the linked agent |
| `C-c C-p` | Apply a configuration preset |
| `C-c C-o` | Open the [main menu](#main-menu) |
| `C-c ?` | List the buffer's commands |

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

#### Writing prompts

Four characters have a meaning of their own in a prompt, as in the agents'
CLIs:

| Key | Where | What it does |
| --- | --- | --- |
| `@` | Where a word can begin | Mention a buffer or file |
| `$` | Where a word can begin | Mention a skill |
| `!` | Empty prompt | Run a shell command |
| `/` | Empty prompt | Run a slash command |

The agent also learns which file buffer you used last, where point is, and what
is selected there.  The selected text itself is sent up to 400 characters, and
only its position beyond that.

A prompt sent from the session's buffer while the agent works steers the
running turn.  Set `codex-ide-running-submit-action` to `queue` to have it wait
for the next turn instead; `S` and `Q` in the main menu do either once.  `i`
and `I` there attach an image from a file or the clipboard.

##### Prompting from any buffer

`M-x codex-ide-prompt`, or `p` in the main menu, reads a prompt in the
minibuffer and sends it to the project's session without your going there
first.  With several sessions, of either agent, it goes to the one last active;
the minibuffer shows which.  The agent learns where you are: the buffer, point,
and the selected region.  The buffer need not visit a file, so you can select
an error in a compilation buffer and ask about it.

If the project has no session, you are asked whether to start one, with Codex.
If the session is busy, the command refuses before it reads a prompt, unless
you call it in the session's own buffer: go there to steer the turn or queue a
prompt.

Once the prompt is sent, the session is shown in another window.  Text you had
typed but not sent in the session's prompt is replaced.

##### Buffers and files: `@`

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
- `C-c C-r` also removes every mention in the active region.

##### Skills: `$`

`$` reads a skill with completion over the session's skills, annotated with
their descriptions, and inserts it as `$name`.  Codex receives it as that
skill, read from its `SKILL.md`.  Claude runs the skill when the prompt starts
with it, and takes the text after it as its arguments.  Anywhere else, `$`
inserts itself.  The completion list follows skill and plugin changes.

##### Shell commands: `!`

At an empty prompt, `!` reads a shell command in the minibuffer, with
Emacs's usual command and file name completion and the history of
`shell-command`, and runs it.  Submitting a prompt that starts with `!`
does the same.

- The command runs locally and synchronously, in the session's directory.
- The command and its output are sent to the agent with your next prompt, so you
  can refer to them.  The line below that prompt says so.  The middle of a
  very long output is left out.
- The transcript shows the command, its output, and how it ended, such as
  its exit code.
- `C-g` interrupts it.

##### Slash commands: `/`

At an empty prompt, `/` reads one of these with completion and runs it;
you can also type a command and submit it:

| Command | What it does |
| --- | --- |
| `/agents` | Open the [agents list](#agents-list) with every session |
| `/sessions` | Open the agents list filtered to this session's directory |
| `/buffers` | List the open session buffers |
| `/subagents` | Choose among this session and its nested subagents (Codex only) |
| `/compact` | Compact the conversation context, keeping what later turns need |
| `/cd` | Move the session to another working directory without losing the conversation (Codex only) |
| `/fork` | Fork the session's complete stored history, after confirming |
| `/diff` | Open the [session diff](#session-diff) |
| `/loop` | Open this session's loop buffer, which sends a prompt at intervals |
| `/model`, `/reasoning` | Set the model, or only the reasoning effort |
| `/fast` | Toggle fast mode (Codex only) |
| `/permissions` | Choose what the agent may do [without asking](#permissions) |
| `/plan` | Toggle [Plan mode](#plan-mode) |
| `/settings` | Open the Agent configuration menu, with all settings |
| `/status` | Show the session's status, including its collaboration mode |
| `/skills` | Open the [skills browser](#skills-browser) |
| `/plugins` | Open the [plugin browser](#plugin-browser) |

Claude's own commands, such as `/context` and `/usage`, come after these in
Claude sessions.

Details:

- `/subagents` reuses existing session buffers; a stored subagent thread
  opens in a normal session buffer.
- `/cd`, like Codex CLI, forks the stored history into the chosen
  directory.  The same Emacs buffer follows it and updates its working
  directory, generated name, and displayed project path.  It is also
  `M-x codex-ide-change-working-directory`.
- `/fork` opens the new thread in the same working directory.

#### Approvals

When the agent needs your permission, the request appears in the session
buffer with the command or the proposed changes, and numbered choices.  Press
a choice's number, or use its button.  The prompt takes no text until you
answer.

#### Permissions

`/permissions` sets what the agent of the current session may do, and who
approves the rest.  It is also `M-x codex-ide-set-permissions`, and `A` in
`codex-ide-menu`.

For Codex:

| Level | What it means |
| --- | --- |
| Read-only | Codex reads files, and asks you before anything else |
| Ask | Codex works in the project, in a sandbox, and asks you to go beyond it |
| Auto | As Ask, but Codex's reviewer agent answers instead of you |
| Full access | No sandbox and no questions; you have to confirm this one |

For Claude:

| Level | What it means |
| --- | --- |
| Don't ask | Refuses what you have not allowed already, without asking |
| Ask | Asks you before it edits files or runs most commands |
| Accept edits | Edits the project's files without asking, and asks for the rest |
| Auto | Claude Code reviews each action and blocks risky ones |

- The header shows the level, such as `Permissions: Ask`.  A Codex turn
  that is already running keeps the level it started with; Claude changes at
  once.
- For Codex, a level stands for an approval policy, reviewer, and sandbox
  mode.  You can still set these one by one in the Agent configuration menu,
  also for future sessions; a combination that is none of the levels shows as
  `Custom`.  Settings or presets that amount to Full access, such as the
  Danger preset, have to be confirmed too.
- Permissions are independent of Plan mode: you can plan with any level.

#### Plan mode

`/plan` toggles Plan mode for the current session, in which the agent plans
before it changes anything:

- The next submitted turn uses the selected mode.  `/status` shows it, and the
  header shows `Mode: Plan` or `Mode: Default`.
- When the agent asks a question, the choices and any permitted free-form
  answer are shown inline in the session buffer.

For Codex:

- Reopened threads restore their collaboration mode from the app server.
- Model and reasoning-effort presets for both modes come from
  `collaborationMode/list` and are reused for later turns.
- An explicit `plan_mode_reasoning_effort` in the effective Codex config
  overrides the Plan preset, including the value `none`; it does not
  affect Default mode.

#### Session diff

Codex IDE can show a canonical diff buffer for each session. Open it with
`C-c C-d` from a session buffer, `M-x codex-ide-session-diff-open`, or from
`M-x codex-ide-menu` with the `D` / `Session diff` entry.

The session diff buffer is derived from `diff-mode`, so normal Emacs diff
navigation and font-locking apply. It is tied to one session and reuses a
stable buffer name ending in `-session-diff`, making it a good companion window
while the agent is editing files.

The buffer has three source states:

- `live`: show the latest or currently running turn diff. Use this while the agent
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

#### Math formulas

Agents often write math as LaTeX.  The session buffer recognizes these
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
formulas the agent writes, without asking each time.  LaTeX can read local
files, so a formula like `\input{~/.ssh/config}` would show that file's
contents in the image (on your screen only; nothing is sent back to
the agent), and its replies can be steered by files and pages it reads.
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

### Agents list

The agents list shows every Codex and Claude session, with archived ones
alongside active ones (`Archived` in the Status column).  Open it with `/agents`, `C-c C-a`
in a session buffer, `M-x codex-ide-agents`, or the main menu.  `/sessions`,
`m` (Manage sessions) in the main menu, or `M-x codex-ide-sessions` open it
filtered to the current session's directory.

Keys:

- `RET` opens or resumes the session at point.
- `SPC` shows its detail view in another window, scrolling it when already
  shown; `DEL` scrolls back.  While the view is visible, `n` and `p`
  update it, as in the session log.
- `l` opens the session log, and `e` renames the session.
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
| `a` | `A` | archive | unarchived Codex sessions | `A` |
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
  directory, and opens as a normal session.
- Claude Code has no archive, so its sessions cannot be archived.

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

### Session log

The session log is a read-only, `magit-log`-style map of one session. Open it
with `C-c C-l` from a session buffer, `l` in the agents list, or
`M-x codex-ide-session-log`. It reads the complete stored history, not only
the turns restored into the transcript, and works for sessions that are not
open.  If the session's log is already open, the command just shows it,
without reading the session again; press `g` in the log to refresh it.

Like `magit-log`, every line has fixed-width columns: a short id (the last
seven characters of its full id), the graph (`*` on a turn, `|` along the
session's lane), a one-character type, the message truncated
with `...` to fit the window, and how long ago it happened.  Turns are listed
in the order they happened, and point starts on the newest.  Each turn shows
its prompt (`>`) and, hanging off it in a tree, every item that followed:
commands, file changes, tool calls, and the agent's messages, ending with its final
reply (`<`).  `TAB` on any line of a turn collapses it to its prompt and final
reply; set `codex-ide-session-log-expand-turns` to nil to start collapsed.
Commands are shown without their shell wrapper, and reasoning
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
| `<` | Agent's message (the last one in a turn is its reply) |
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
  with `C-u` it copies the entry's full id.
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

Claude Code can resume some forks near a compaction from a summary.  In that
case, the graph may show the fork in a separate lane.

### Agents reviewing each other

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

### Skills and plugins

Both browsers show one agent at a time, named in the buffer's title, and work
like the package list.

#### Skills browser

Open it with `/skills` in a session, for that session's agent, or with
`M-x codex-ide-skills` for Codex and `M-x codex-ide-claude-skills` for
Claude.  It lists the current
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
- `g` scans for skills again.
- Claude's skills are switched on and off for all projects.

As in `package-menu-mode`, mark keys always move to the next line and only
mark skills the operation applies to.  Skill changes refresh `$skill`
completion automatically.

#### Plugin browser

Open it with `/plugins` in a session, for that session's agent, or with
`M-x codex-ide-plugins` for Codex and `M-x codex-ide-claude-plugins` for
Claude, whose plugins are installed for all projects.  Like the package list,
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
- For Codex, `g` asks, then reloads from its catalog cache, keeping the current
  rows visible with progress in the mode line.  `C-u g` asks, then has
  Codex refetch the remote catalog and update its cache.

As in `package-menu-mode`, mark keys always move to the next line and only
mark rows the operation applies to.

How it loads and updates, for Codex:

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

### Menus and keys

#### Main menu

`M-x codex-ide-menu`, or `C-c C-o` in a session buffer, opens a transient menu
of codex-ide's main commands: showing the project's session, [sending a prompt
from any buffer](#prompting-from-any-buffer) (`p`), the agent (`a`), plugin
(`P`), and skill (`$`) browsers, and settings.  Its commands to start (`s`) and
continue (`c`) a session are for Codex; start Claude with
`M-x codex-ide-claude`.

Its Agent configuration submenu (`C`, or `/settings` in a session) sets the
model, reasoning, permissions, and personality, for the current session or
for all of them.  It shows the settings that the session's agent has.  For
Codex, `v` there sets who answers approval requests: you, or Codex's
auto-review, where a reviewer subagent approves or denies each request by its
risk, as Claude Code's auto mode does.  The Auto-review preset turns it
on with the `on-request` policy and a workspace-write sandbox, as `codex
--approve-for-me` does.

![The main menu is the recommended starting point for everyday Codex IDE commands.](https://github.com/dgillis/emacs-codex-ide/blob/1c0bb00a35c8fcb20e8a30e28cdc56d774267049/screenshots/codex-ide-menu.png)

#### Commands in each buffer

Every codex-ide buffer lists its own commands in a transient menu, grouped and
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

#### With Evil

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

## Examples

#### A session at work

https://github.com/user-attachments/assets/e3e7be19-8774-4ae9-bef4-354ee45f9355

https://github.com/user-attachments/assets/ee21a396-9045-4b65-b0b4-0c17509a2841

## License

This project is licensed under the [MIT License](https://opensource.org/licenses/MIT).

## Disclaimer

Codex(R) is a trademark of OpenAI. Codex(R) is an application developed by OpenAI.

This project is not affiliated with, endorsed by, or sponsored by OpenAI.
