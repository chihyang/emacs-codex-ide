# Claude Code backend plan

Started 2026-12-15 on branch `feature/claude-backend`, on the seam made by
`CODEX_IDE_BACKEND_SEAM_PLAN.md`.

## Goal and rules

Run Claude Code sessions in codex-ide's buffers, next to Codex ones.

- Codex stays the default and behaves the same after every commit.
- The backend belongs to the session, so both kinds can be open at once.
- codex-ide runs the user's own, unmodified `claude`, already logged in.
  It never handles login or credentials.
- No new dependency: no Node, no SDK.
- The package keeps its name.
- Claude's code lives in `codex-ide-claude-*.el`.  Views see only
  codex-ide's events, items, and request kinds.

## How Claude is driven

One process per session, JSON lines both ways:

    claude -p --input-format stream-json --output-format stream-json
           --verbose --include-partial-messages --permission-prompt-tool stdio

Checked against 2.1.347 on 2026-12-15 by running it:

- Control requests go both ways, matched by `request_id`.  These work:
  `initialize` (models, commands), `set_model`, `set_permission_mode`,
  `set_max_thinking_tokens`, `interrupt`, `get_usage`, `get_settings`,
  `get_context_usage`, `mcp_status`.
- `system init` comes at the start of *every* turn, `result` at its end.
- `--session-id UUID` sets the id, so it is known before the first turn.
- Effort is set by `apply_flag_settings` with `effortLevel`.
- `/compact` is sent as a prompt.  Its `status: compacting` comes first;
  `init` comes only when it is done.
- A user message sent during a turn steers it: Claude reads it after the
  running tool.
- `interrupt` ends the turn with an error result whose `terminal_reason`
  starts with `aborted`; the process goes on.
- Claude asks with `can_use_tool`.  An answer may leave out `updatedInput`.
- `set_permission_mode` works at once, also during a turn.  Auto is refused
  for models without it (`supportsAutoMode` in `initialize`), and
  `bypassPermissions` unless `claude` was started with a flag for it.
- What a mode refuses without asking comes as `system permission_denied`,
  with the reason.
- When a plan is approved, Claude goes back to the mode it had before.
- Thinking arrives empty by default; only its size is reported.
- Command output arrives when the command is done, not while it runs.
- Nothing lists or reads sessions.  They are JSON lines files in
  `~/.claude/projects/DIR/ID.jsonl`, a format I found no promise about.
- `--resume ID` continues a session.  With `--fork-session --session-id NEW`
  it continues a copy, which is stored only once Claude runs.
- `--resume-session-at MESSAGE-ID` makes that copy end with a message.
  `--help` does not list it.  Checked with 2.1.350 for turns that ran tools,
  were interrupted, or came before a compaction.  The copy keeps the
  messages' ids.  A compaction moves the last few messages after its
  summary, so a copy that ends with one of them starts with the summary, and
  the fork graph cannot tell where it was forked.
- `rename_session` with a `title` renames a running session.  A stored one
  is renamed by adding a `custom-title` record.
- Claude does not stop two processes from resuming the same session: both
  write to its file.  So codex-ide refuses to open, rename, or delete a
  session that another Claude has open.  Running ones are listed in
  `~/.claude/sessions/PID.json`.

Not seen in a recording, so written from memory of the documentation:
`api_retry` messages.  Check them when they occur.

## Features

`[x]` done, `[ ]` to do, `[-]` not planned.  Numbers are the order of work.

### 1. Translators: new files only (done 2026-12-15)

- [x] Tool calls as items: commands, file reads and searches, edits,
      web, MCP, subagents, anything else (`codex-ide-claude-items.el`)
- [x] Messages as events: turns, streamed text, thinking, tools, plans,
      errors, retries, compaction, usage (`codex-ide-claude-events.el`)
- [x] Permission requests and questions, and their answers
      (`codex-ide-claude-requests.el`)
- [x] Token usage, rate limits, models (`codex-ide-claude-payloads.el`)

The answers were checked against real Claude, and the recorded sessions
were rendered by the unchanged transcript.

### 2. Transport (`codex-ide-claude-protocol.el`, done 2026-12-15)

- [x] The command line, and the messages codex-ide sends
- [x] Control requests with callbacks, errors, and timeouts
- [x] Receiving: lines to events and requests, logging, non-JSON output
- [x] Keeping requests until answered; `control_cancel_request`, with which
      Claude withdraws one

### 3. Choosing a backend: touches shared code

- [x] Claude sessions are a subclass of `codex-ide-session`
- [x] The functions listed in `codex-ide-protocol.el` that Claude supports
      are generic, as are answering requests and starting turns
- [x] Any other Codex request on a Claude session is an error that says so,
      and Claude sessions are never used to ask Codex something
- [ ] A chosen backend that stays in use until changed (after the
      prototype, which has only `codex-ide-claude`)
- [x] The settings menu shows only what the session's agent has
- [x] Only the slash commands that Claude supports are offered: no `/fast` or
      `/subagents`
- [ ] Once a backend can be chosen, and all features are done: merge
      `codex-ide-claude`, `codex-ide-claude-skills`, and
      `codex-ide-claude-plugins` into `codex-ide`, `codex-ide-skills`, and
      `codex-ide-plugins`.  These pick the agent that is meant, and ask for it
      with `C-u`.  `C-u` now asks `codex-ide-claude` for the directory, so that
      needs another place.

### 4. Live sessions: first usable version

- [x] Start a Claude session in a project (`codex-ide-claude`); stop it;
      reset it; notice it exiting
- [x] Send prompts, with Emacs context and images
- [x] Steer, queue, interrupt, compact
- [x] Approvals
- [x] Questions and plans (shown and answered in live sessions, but the
      question form itself was not filled in by hand)
- [x] Log buffer

### 5. Settings

- [x] Model and effort of a session, with the models Claude reports;
      defaults in `codex-ide-claude-model` and `codex-ide-claude-effort`
- [x] Changing those defaults from the menu: "all" and "future sessions"
      mean those of the session's own agent
- [x] Permission levels (`/permissions`), in place of approval policy,
      sandbox, and reviewer: Don't ask, Ask, Accept edits, Auto
- [x] Plan mode
- [ ] Presets for each backend
- [x] Header and usage
- [ ] The Emacs MCP bridge, by `--mcp-config`

### 6. Polish in the views (2026-12-15)

Seen when rendering the recordings:

- [x] File reads showed as "Ran command: Read FILE"; items now have a `title`
- [x] Claude writes its plan to a file first, so a plan showed twice
- [x] Plans showed as raw markdown; they are now shown as replies
- [x] A new file's change showed as `((type . add))`, with Codex too
- [x] "Codex" in messages about Claude sessions
- [ ] Questions that allow several choices take one, or free text

### 7. Saved sessions (`codex-ide-claude-store.el`, done 2026-12-15)

- [x] List sessions, with titles, next to Codex's
- [x] Resume, and replay the history
- [x] Rename, delete, fork
- [x] Session list, agents list, detail page, session log
- [x] Fork from an earlier turn, with `--resume-session-at`

All reading of Claude's files is in that module, which skips what it does
not know.

### 8. Later, where they fit

- [ ] Check the fork graph with families of Claude forks
- [ ] Subagents' own messages (they carry `parent_tool_use_id`)
- [ ] Context details (`get_context_usage`)
- [-] Archiving: Claude has no counterpart

### 9. Skills, Claude's own commands, and plugins (2026-12-15)

Works, but for one question of design: which of `$` and `/` is for what in
Claude's sessions (see "To decide" below).

**Using skills: one UI, the backend does the rest.**  `$` mentions a skill in
every session.  The UI knows nothing of how an agent runs one:

- The backend provides the completion list: name, description, and, if the
  skill takes arguments, a hint of them.  Codex gives what it gives now;
  Claude gives what it reports when a session starts.
- The UI inserts `$name`, shows the hint, and lets the user type arguments
  after it, as any text.
- The UI sends a skill as codex-ide's own input part, as now.  The backend
  turns it into what its agent wants: for Codex its `skill` item, for Claude
  `/name arguments`.

What stood in the way:

- A mention needed the path of a `SKILL.md`, which Claude does not report.  The
  path had to become the backend's own value, which the UI only hands back.
- Skill names had no `:` in the UI, but Claude's plugins have names such as
  `codex:review`.
- Claude runs a command only when it is the message's last content block
  (tested 2026-12-15), so the Emacs context and images go in blocks before it,
  not in the same text as before.

Steps, the first two from `main` with Codex unchanged:

- [x] Skills without a path, with `:` in names, and with argument hints
- [x] `/skills` split from using skills: a feature for managing them
- [x] Claude's list, and a leading `$name arguments` sent as `/name arguments`
- [x] Refresh the list when Claude sends `commands_changed`

**Claude's other commands**, such as `/context` and `/usage`, are not skills.

- [x] Offer them after codex-ide's own in `/`, also listed by the backend.
      Where names clash, codex-ide's wins.  `/clear` is left out at first: it
      moves to a new conversation with another id.
- [x] Choosing one of them in `/` inserts it, so that arguments can be typed;
      codex-ide's own commands take none and are still submitted at once.
      Claude's hints cannot decide this: `/goal` has none.
- [x] A typed name runs after `/` or `$` if Claude reported it, whichever
      list offers it: which commands are skills is not known before the first
      turn.  The UI only asks the backend whether its agent runs the name.

Claude's [command metadata](https://code.claude.com/docs/en/agent-sdk/typescript#slashcommand)
marks native commands with `builtin`. The first turn's `skills` list
also identifies bundled skills. ERT covers the handshake and command
updates with a fake process. Real Claude ran a skill with an argument, and
`/context`, sent after a block of editor context.

**To decide: `$` and `/` in Claude's sessions.**  Claude has one sign, `/`, for
skills and other commands alike.  `$` is Codex's sign for skills, and codex-ide
brought it to Claude's sessions.  There the lists and what runs do not agree:

| Sign | Its list offers | Typed by hand, it runs |
|---|---|---|
| `$` | skills | skills and Claude's other commands |
| `/` | codex-ide's and Claude's commands, no skills | all of these, and skills |

- `/pdf` runs, but `/` does not complete it.  Whatever a sign runs, its list
  should offer (the user, 2026-12-15).
- `$name` means a skill only at the start of a prompt, while Codex takes it
  anywhere.
- `$` is read twice, by the UI's mentions and by Claude's backend, and the two
  can disagree.  Mentions leave names of common variables alone, but the
  backend does not: with a skill named `path`, `$path is a variable` runs it.
  A fix that shares the list of names is written but not committed, since the
  design may do without it.

Proposed, not agreed: in Claude's sessions `/` lists and runs commands and
skills, and `$` is an ordinary character, with the backend saying whether its
agent has `$`.  Codex's sessions stay as they are.

- [ ] Decide, then make the lists and what runs agree
- [ ] Fix `$path`, by the design or by the fix that is written

**Managing skills and plugins** (2026-12-15).  The browsers are shared, and
show one agent at a time, named in the buffer's title.  For now each agent has
commands of its own, as sessions do:

- [x] `codex-ide-skills` and `codex-ide-plugins` always show Codex's, also when
      called in a Claude session.
- [x] `/skills` and `/plugins` show those of the session's agent.
- [x] `codex-ide-claude-skills` and `codex-ide-claude-plugins` show Claude's
      from anywhere, without a session.
- [x] A skill is not switched when other settings than the user's decide about
      it, or when Claude does not say clearly whether they do.
- [x] Running sessions reload their plugins after a change, busy ones when
      their turn ends and before a queued prompt.  Tried with a fake Claude,
      not yet in a busy session.
- [ ] Merge them once a default backend can be chosen (section 3)
- [ ] Choosing a scope: installing plugins, or switching skills, for one
      project only.  Now both are done for the user.  Uninstalling a plugin
      that is installed in several scopes is refused until one can be chosen.
- [ ] Settings given in `codex-ide-claude-cli-extra-flags` are not heeded by
      the skill list, which asks a `claude` without these flags.
- [ ] Plugins that run a command to install: Claude wants it shown to and
      accepted by the user, so codex-ide refuses them for now.

Checked against 2.1.348 by running it:

- `claude plugin list --available --json` lists the installed plugins and all
  others; the other `claude plugin` commands answer with `--json` too, except
  `details`.
- It lists a plugin once for each scope it is installed in, and also those
  installed only for other projects, with their `projectPath`.
- `get_context_usage` reports the skills with their source, path, and plugin,
  before any prompt.  It leaves out those only the user can run; `initialize`
  has them.
- `skillOverrides` in the settings switches a skill `off`.  Running sessions
  notice.  It has no effect on a plugin's skills.  `update_settings` refuses
  the key, so the settings file is changed.
- A synced skill has a second name, such as `anthropic-skills:pdf`, which
  `initialize` reports among its `aliases`.  `skillOverrides` can use either;
  the second wins.
- `get_settings` reports the settings that apply, and from which source each
  is.  codex-ide asks it which skills are off, and does not look for project
  settings itself: in a subdirectory or a worktree Claude finds the local file
  elsewhere.
- `reload_plugins` applies plugin changes to a running session.  With
  `refuse_if_busy` it refuses during a turn.

### 10. Extras of Claude Code's terminal UI (to investigate)

If codex-ide cannot have one without much trouble, leave it out.

**"Heads up" notes.**  While Claude works on longer tasks, a separate agent
without tools reads the conversation and writes short notes on what the user
might miss.  They show above the prompt, as "Heads up" (a decision Claude
made in this session) or "You should know" (how something works), and the
user can ask for more or dismiss them.  Found in the texts of the program
2.1.347: it is a built-in plugin, `cc-plugin-you-should-know`, and the main
conversation sees a note only if it is sent with a prompt.

- [ ] Does Claude report the notes to other programs, in the JSON codex-ide
      reads?  Run a longer task and look.  It may draw them in a terminal only.
- [ ] If it does: an event of codex-ide's own, so that another backend can
      have notes too, shown without moving point or the prompt being typed
- [ ] If it does not: could codex-ide ask for such a note itself, in a copy of
      the conversation?  That costs quota, so it would be off by default.
- [ ] See what else the terminal UI has that is worth having, such as side
      questions (`/btw`), and list it here

## Decisions

- **Approvals grant no more than the prompt shows** (2026-12-15).  "Accept
  for session" on a command allows that exact command.  Commands with `*`
  are asked about again, since Claude reads it as a wildcard in rules.  So
  are commands that write outside the project, because allowing them means
  allowing a directory.  To revisit if that asks too often in daily use.
- **Accepting an edit for the session uses Claude's `acceptEdits` mode**, as
  Claude Code itself does.  That mode also runs simple file commands, such
  as `touch`, without asking.

- **Choosing the backend** (2026-12-15, by the user).  In the end, the user
  chooses a backend and codex-ide keeps using it unless told otherwise.  For
  the prototype there is only a command of its own, `codex-ide-claude`.

- **Plan mode and permissions are two things** (2026-12-15).  Planning is what
  the agent does; a permission level is who approves its actions.  Claude has
  one list of modes for both, so its backend keeps them apart: a level chosen
  while planning is used once planning ends.

- **Skills have one UI in every session** (2026-12-15, by the user).  The
  backend provides the list and translates a skill with its arguments into
  what its agent understands.  Using `$` for this in Claude's sessions is
  open again; see section 9.

- **No list mixes the plugins of two agents** (2026-12-15, by the user).

## Open questions

- What does `$name` in the middle of a prompt mean to Claude, or two of them
  in one prompt?  Codex allows both, but Claude's commands only start a
  message.  Perhaps naming the skill in the text is enough, since Claude can
  run skills by itself.  To test.
- Skills run during a turn: a command sent then ran as a turn of its own after
  the current one, in one test.  Codex's steering adds to the current turn.
- Does a running turn survive quitting Emacs?  Codex's daemon keeps it;
  Claude's process probably ends with Emacs.
