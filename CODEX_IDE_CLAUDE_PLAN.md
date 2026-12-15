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
- A user message sent during a turn steers it: Claude reads it after the
  running tool.
- `interrupt` ends the turn with an error result whose `terminal_reason`
  starts with `aborted`; the process goes on.
- Claude asks with `can_use_tool`.  An answer may leave out `updatedInput`.
- Thinking arrives empty by default; only its size is reported.
- Command output arrives when the command is done, not while it runs.
- Nothing lists, reads, or forks sessions.  They are JSON lines files in
  `~/.claude/projects/DIR/ID.jsonl`, a format I found no promise about.

Not seen in a recording, so written from memory of the documentation:
`api_retry` and `compact_boundary` messages.  Check them when they occur.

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

### 2. Transport: new files only

- [ ] The command line, and the messages codex-ide sends
- [ ] Control requests with callbacks, errors, and timeouts
- [ ] Receiving: lines to events and requests, logging, non-JSON output
- [ ] Keeping requests until answered; `control_cancel_request`, with which
      Claude withdraws one

### 3. Choosing a backend: touches shared code

- [ ] A backend slot in the session; Codex when not set
- [ ] The functions listed in `codex-ide-protocol.el` act by backend
- [ ] The same for answering requests and for starting turns
- [ ] What each backend can do, so that commands Claude lacks say so

### 4. Live sessions: first usable version

- [ ] Start a Claude session in a project; stop it; notice it exiting
- [ ] Send prompts, with Emacs context and images
- [ ] Steer, queue, interrupt
- [ ] Approvals, questions, plans
- [ ] Log buffer

### 5. Settings

- [ ] Model and effort, with the models Claude reports
- [ ] Permission mode, in place of approval policy, sandbox, and reviewer
- [ ] Plan mode
- [ ] Presets for each backend
- [ ] Header and usage (a `rate_limit_event` has no plan name: keep the one
      from `get_usage`)
- [ ] The Emacs MCP bridge, by `--mcp-config`

### 6. Polish in the views

Seen when rendering the recordings:

- [ ] File reads show as "Ran command: Read FILE"; summaries should use
      `commandActions`
- [ ] Claude writes its plan to a file first, so a plan shows twice
- [ ] Plans show as raw markdown
- [ ] "Codex" in messages about Claude sessions
- [ ] Questions that allow several choices take one, or free text

### 7. Saved sessions

- [ ] List a project's sessions, with titles
- [ ] Resume, and replay the history
- [ ] Rename, delete
- [ ] Session list, agents list, detail page

All reading of Claude's files goes in one module that skips what it does
not know.

### 8. Later, where they fit

- [ ] Fork, session log, fork graph
- [ ] Subagents' own messages (they carry `parent_tool_use_id`)
- [ ] Slash commands and skills
- [ ] Context details (`get_context_usage`)
- [-] Codex plugins, archiving: Claude has no counterpart

## Decisions

- **Approvals grant no more than the prompt shows** (2026-12-15).  "Accept
  for session" on a command allows that exact command.  Commands with `*`
  are asked about again, since Claude reads it as a wildcard in rules.  So
  are commands that write outside the project, because allowing them means
  allowing a directory.  To revisit if that asks too often in daily use.
- **Accepting an edit for the session uses Claude's `acceptEdits` mode**, as
  Claude Code itself does.  That mode also runs simple file commands, such
  as `touch`, without asking.

## Open questions

- Does a running turn survive quitting Emacs?  Codex's daemon keeps it;
  Claude's process probably ends with Emacs.
- How to pick the backend: a command of its own, an option, or a prefix
  argument.  To settle before step 4.
