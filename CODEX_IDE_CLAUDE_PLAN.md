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

Works.  "Signs in the prompt" below proposes changes to how `$` and `/` are
typed and sent in both agents.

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

**Signs in the prompt: a proposal for both agents** (2026-12-16; discussed with
the user, nothing is decided).  One open choice: `/` and `!` only lead a prompt,
so they could stay as they are, found by the first character when the prompt is
sent, with a type only for a literal one.  That changes much less, but a pasted
`/model` or `!ls` then still runs.

Now `$name` and `/name` are found in the text when a prompt
is sent, by the UI and again by Claude's backend.  So `/pdf` runs in Claude's
sessions though `/` does not offer it, and with a skill named `path`,
`$path is a variable` runs it.

Instead, **a prompt is text in which some pieces have a type that records the
intention, and each backend writes these in its agent's language.**  The type
is given when a piece is typed and kept as a text property.  The prompt stays
ordinary text that can be edited.

| Type | Comes from | When sent |
|---|---|---|
| skill, command | picking with `$` or `/` | the backend has the agent run it |
| own command, shell command | picking with `/`, or `!` | Emacs runs it |
| file | picking with `@` | the backend names the file |
| literal | pressing a sign until it is itself | the backend keeps it from acting |
| none | all other text, also what is pasted | sent as it is |

For example, press `$` and pick pdf, `@` and pick a.pdf, type ` costs `, and
press `$` `$` `5`.  The prompt shows `$pdf @a.pdf costs $5`.  Its first `$` is
of a skill and its last is literal.  What follows a skill are its arguments, and
they can have pieces with types too.

**1. Typing.**  Each press of a sign moves to its next choice.  When none is
left, one sign is inserted, as a literal.  The presses are never stored.

| Sign | Where it has choices | Presses |
|---|---|---|
| `$` | where a skill can begin | skills, then `$` |
| `/` | empty prompt | commands, then `/` |
| `!` | empty prompt | shell command, then `!` |
| `@` | where a file can begin | open buffers, all files, then `@` |

- A sign means the same in every session: a skill is `$`, a command is `/`.
- Where a sign has no choices, such as `/` before other text, it is literal at
  once.
- In a list or minibuffer the next press counts only while the input is empty,
  so that `/` and `@` can be typed in file names.
- `C-g` inserts nothing.  Nor does a list that is empty or still loading, which
  says so; the next press still gives the literal.
- A list offers exactly what can be picked.  The backend provides its skills
  and commands, each with a name, a description, a hint of its arguments, and
  where it can be.  codex-ide's own commands are added to `/` and win where
  names clash.
- One table of signs and one key handler replace the four there are now.

**2. Sending.**  Emacs reads the pieces and their types from the prompt, and
never looks for signs in the text.  The list of pieces is made only then, and
is not kept beside the text.

- A literal is kept from acting by the mechanism the agent has, or the least
  change that works.
- Text without a type is sent as it is, and what it means is left to the
  backend.  Claude's and Codex's pass it on to the agent and do not look for
  names in it either.  A pasted `/model` or `!ls` is text.
- Claude's backend sends the prompt in a block of its own, the last one, so
  that what happens does not depend on the Emacs context before it.
- The backend checks the pieces first.  It explains why it refuses a skill
  placed where its agent cannot run it (in Claude's sessions after other text,
  or as a second skill), or one that is gone or switched off.
- Queued and steered prompts keep their types until they are sent.

**3. History.**  `M-p` and `M-n` bring back the types with the text.  The history
that is kept between Emacs sessions needs a written form for them.  Old entries
have none.

**4. Copying** within session buffers and undo keep the types.  In a session of
another agent a skill or command is looked up by name, and loses its type if it
is not there.

**5. Text from elsewhere** has no types.  That includes the earlier prompts of a
resumed session, which the agent returns as text.

**6. Faces** show the type, so one sees before sending what will happen, also
when a skill is where it cannot run.  A literal has a tip, such as "Plain text,
not the skill pdf", if it would mean something otherwise.  Text without a type
looks as usual.

Editing the name of something picked removes its type.  Prompts that are not
typed in a session, from loop buffers or Lisp, have to say what they mean in
the same way; loops that use `/` or `!` work now and must go on working.

Tested 2026-12-16 with 2.1.348 and Codex, in text:

- Claude runs `/context` only as the very start of the last block.  A space or
  a newline before it makes it text.  An unknown `/name` is text anyway.
- Claude puts the content of a file named by `@name` in the prompt, anywhere in
  the last block.  A backslash before the `@` stops it.  `!` and `#` do nothing.
- Codex runs a skill for `$name` anywhere, also after a backslash, in backticks,
  and after a letter or another `$`.  A zero-width space after the `$` stops
  it, so add one where a literal sign names a skill that exists.  `/status` is
  text.

Steps:

- [ ] The types, reading the pieces of a prompt, and how each backend checks and
      writes them.  These are plain functions, tested without a session.
- [ ] See what Codex does with `@` and `!` in text, and whether it has a
      mechanism of its own for a literal `$name`
- [ ] The table of signs, and repeated presses
- [ ] Faces and tips; types removed by editing, kept by copying, undo, and
      history
- [ ] Submitting, queueing, and steering by the types; drop what looks for
      signs in the text
- [ ] Loop buffers and prompts from Lisp
- [ ] Explain how to pick a skill with `$` when the user looks for it under
      `/`

**Skills are like functions, plugins like packages** (2026-12-16, by the
user).  A skill is used, switched on or off, and visited, but never removed.
It is known by its name, and where it comes from is only information.  A
plugin is installed and removed, and known by its id and scope.

Scopes, not built:

- [ ] One row for each installed copy, with its scope; removing one leaves the
      others.  Claude reports whether a plugin is enabled for all of them
      together only, so it is shown so.  Codex reports no scopes.
- [ ] Ask for the scope when installing
- Claude reports one of several skills with the same name, the one that runs,
  and switches them all by that name.  codex-ide does not look for the others.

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
- [ ] Until scopes are built (above), plugins are installed for the user, and
      uninstalling one that is in several scopes is refused.
- [ ] Switching a skill for one project only.  Optional; now it is done for the
      user.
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
  what its agent understands.  See section 9.

- **No list mixes the plugins of two agents** (2026-12-15, by the user).

## Open questions

- Could a skill after other text, or a second one, work in Claude's sessions?
  Codex allows both, but Claude's commands only start a message, so for now
  this is refused.  Perhaps naming the skill in the text is enough, since
  Claude can run skills by itself.  To test.
- Skills run during a turn: a command sent then ran as a turn of its own after
  the current one, in one test.  Codex's steering adds to the current turn.
- Does a running turn survive quitting Emacs?  Codex's daemon keeps it;
  Claude's process probably ends with Emacs.
