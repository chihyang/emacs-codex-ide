# AGENTS.md

This file gives project-specific instructions for agents working on `codex-ide`.

## Purpose

`codex-ide` is a Codex agent UI that runs inside Emacs. It is not a terminal wrapper. The primary UX is native Emacs buffers, windows, commands, and editor context, with Codex sessions backed by `codex app-server`.

## Architecture

### Principles

The architecture of this project is evolving. Some things to follow when making changes:
- Organize code into single purpose elisp files.
- Aim for clean unidirectional dependencies.
- Within reason, write code in a DRY way.
- Look for code reuse opportunities to factor out duplicative functionality.

### UI and backend

The UI is kept apart from the Codex backend so that another agent backend can be added later. Keep to these rules:
- Everything Codex sends is received in `codex-ide-protocol-receive.el`, which parses, classifies, logs, and filters it, then hands the UI session events and request kinds through the two functions the UI registers there. The transcript handles events and kinds, never JSON-RPC messages or Codex method names; `codex-ide-protocol-events.el` translates notifications into events.
- Server requests are mapped to kinds and answered in `codex-ide-protocol-requests.el`, which keeps their params until they are answered: the UI gets a request's kind, id, and what its prompt shows, and answers by id with codex-ide's own values. UI code never sees a request's params or builds a JSON-RPC response.
- The UI asks the backend for things only through the protocol layer's functions, one per operation, listed in `codex-ide-protocol.el`'s commentary. UI modules never call `codex-ide--request-sync`, `codex-ide--request-async`, or `codex-ide--jsonrpc-send`, and never name a Codex method. A new operation gets a new protocol function.
- The operations that more than one backend supports are generic functions dispatching on the session's class; the default implementation is Codex's. Other Codex requests signal an error for a session of another backend (`codex-ide--require-codex-backend`). Do not test for a backend in UI code: make the operation generic. Code that asks about a stored thread gets its session from `codex-ide--query-session-for-thread`, and code that asks about all threads asks each of `codex-ide--available-backends`; a backend registers itself in `codex-ide-backends`. Messages name a session's agent with `codex-ide--agent-name`. Code that needs any session to ask Codex something uses `codex-ide--query-session-for-thread-selection`, which returns only Codex sessions.
- Items and threads are codex-ide's own models, documented in `codex-ide-items.el` and `codex-ide-threads.el`: Codex's schemas adopted as codex-ide's, read with `alist-get`. When a backend's shapes differ, the backend translates; views are not changed for them. Fields a view starts reading are added to the model's documentation.
- Other payloads Codex returns or reports (token usage, rate limits, skills, plugins, collaboration modes, request params) reach the UI converted into plain plists by `codex-ide-protocol-payloads.el` (and `codex-ide-protocol-requests-read` for server requests). Protocol functions return converted values; UI code reads them with `plist-get` and never reads Codex's field names. A new payload gets a converter there. In the other direction, the UI builds user input in codex-ide's own form (see `codex-ide--user-input-items`), which the protocol turns into Codex's input items.
- Backend bookkeeping (remembering reported config, syncing plan mode) runs before the transcript handles an event, in `codex-ide-protocol-turn-config.el`, not in the transcript's handlers.
- Backend-side modules (`codex-ide-protocol*.el`, `codex-ide-items.el`) never require UI modules (transcript, renderer, session, header, or views), and do not call them either. When the backend needs the UI, it calls a function the UI registers: `codex-ide-protocol-receive-event-function` and `-request-function` for what Codex sends, and `codex-ide-protocol-query-session-function` for a session to ask.

### Directory structure

Following summarizes the intended module structure:

- `codex-ide.el`: top-level entrypoint only. This should mainly hold package metadata, customization variables, and module wiring. Avoid placing substantive business logic here.
- `codex-ide-core.el`: core session/state primitives shared across the codebase. This is the bottom dependency layer and should not depend on other `codex-ide-*.el` files.
- `codex-ide-errors.el`: error normalization, classification, guidance text, and recovery decisions shared by session, protocol, and transcript code.
- `codex-ide-log.el`: log buffer creation, trimming, and stderr capture. This owns implementation-facing diagnostics, not user-facing transcript rendering.
- `codex-ide-window.el`: buffer/window display policy. This owns reuse, split, focus, and presentation decisions when showing Codex buffers.
- `codex-ide-context.el`: prompt context extraction and payload composition. This owns Emacs/session context formatting and prompt payload assembly.
- `codex-ide-protocol.el`: JSON-RPC transport helpers plus thread/config/model request helpers. This owns app-server request/response formatting and protocol-level bookkeeping, not transcript mutations. Its functions are the backend API, listed in its commentary: one function per operation, and UI modules never name a Codex method or build request params.
- `codex-ide-protocol-receive.el`: receives every message Codex sends: parses and classifies each line, completes responses, and passes notifications (as session events) and server requests (as kinds) to the functions the UI registers, so the protocol layer never calls UI code.
- `codex-ide-protocol-events.el`: translates Codex app-server notifications into backend-neutral session events (a symbol and a plist), purely. The transcript handles events in `codex-ide--handle-session-event`, never Codex method names.
- `codex-ide-protocol-requests.el`: Codex's server requests (approvals, elicitations, questions): maps their methods to request kinds, keeps each request's params by id, reads what its prompt shows, and sends every answer. The transcript never sees params or builds JSON-RPC responses itself.
- `codex-ide-protocol-payloads.el`: converters from Codex's payloads (token usage, rate limits, skills, plugins, collaboration modes) into the plain plists the UI reads, each documented in its commentary. It depends on no other `codex-ide-*.el` file.
- `codex-ide-protocol-skills.el`: the skills each session's agent can use, remembered and refreshed for every backend. The UI reads them with `codex-ide--backend-skills`, as it reads the agent's commands with `codex-ide--backend-slash-commands`, and never asks for a listing itself to offer completion.
- `codex-ide-protocol-turn-config.el`: turn start (params and request) and backend bookkeeping run for each session event before the transcript handles it, in two phases: recording remembers the model and reasoning effort Codex reports and syncs plan mode; checking warns when the reported turn config differs from what was submitted.
- `codex-ide-claude.el`: the commands `codex-ide-claude`, which starts a session backed by Claude Code, and `codex-ide-claude-skills` and `codex-ide-claude-plugins`, which open the shared browsers for Claude.
- `codex-ide-claude-*.el`: the Claude Code backend, in progress; see `CODEX_IDE_CLAUDE_PLAN.md` for its features and their order. They are backend-side modules: they never require or call UI modules. All but the first, the store, and the extensions are pure translators, tested with recorded sessions in `tests/fixtures/claude/`:
  - `codex-ide-claude-protocol.el`: runs `claude` for sessions of class `codex-ide-claude-session`, talks to it in JSON lines, and implements the backend operations as methods for that class.
  - `codex-ide-claude-items.el`: Claude's tool calls and results as items of codex-ide's model.
  - `codex-ide-claude-events.el`: Claude's messages as session events. Claude does not name turns and items as Codex does, so translating keeps a state for each session.
  - `codex-ide-claude-requests.el`: Claude's permission requests as request kinds, and the user's answers as Claude's responses. An answer never allows more than its prompt shows.
  - `codex-ide-claude-store.el`: reads, renames, and deletes the conversations Claude stores in its own files. Nothing else knows their format; unknown records are skipped. It never changes a session another Claude has open.
  - `codex-ide-claude-payloads.el`: Claude's usage, rate limits, models, skills, and plugins as plain plists.
  - `codex-ide-claude-extensions.el`: lists and changes Claude's skills and plugins by running `claude`, and writes the user's Claude settings to switch a skill on or off. It needs no running session.
- `codex-ide-items.el`: codex-ide's item model (Codex's `ThreadItem` schema adopted as its own) and the item kind classifier. Every backend delivers items in this model, translating when its own schema differs; views read items with `alist-get` and never parse a backend's own shapes.
- `codex-ide-threads.el`: thread selection and thread list candidate formatting helpers.
- `codex-ide-session-mode.el`: major/minor modes, prompt-local navigation, and mode-specific buffer behavior for session buffers.
- `codex-ide-session.el`: session/process lifecycle. This owns CLI startup, process filters/sentinels, session creation/teardown, and primary interactive session commands.
- `codex-ide-renderer.el`: transcript view: faces and theme colors, prompts, transcript block insertion, approval and elicitation widgets, command output, and status display. It requires the renderer modules below so callers need only `codex-ide-renderer`. Like them, it should not depend on any `codex-ide-*.el` file outside the renderer modules.
- `codex-ide-renderer-core.el`: the renderer's bottom layer: undo and read-only helpers, link and action-button keymaps, button navigation, file and web links (kept as their markdown source, their targets shown in full or as one character, toggled by `codex-ide-renderer-toggle-url-hiding`, or as their label alone for tables; `w` copies a target), and small markdown text helpers. It depends on no other `codex-ide-*.el` file.
- `codex-ide-renderer-code.el`: fontifies code with its language's major mode and renders fenced code blocks. Depends only on `codex-ide-renderer-core.el`.
- `codex-ide-renderer-table.el`: markdown tables as box tables fitted to the window, re-rendered on resize with point kept in its cell, and copied whole as their markdown; links in cells show their labels only, rendered by the core's link renderer. Depends only on `codex-ide-renderer-core.el`.
- `codex-ide-renderer-markdown.el`: the markdown pass pipeline (code blocks, tables, file links, inline code, math, emphasis), clearing, and incremental rendering while streaming. Depends on the core, code, table, and math modules.
- `codex-ide-renderer-math.el`: finds LaTeX math formulas in rendered markdown and marks them with text properties (source unchanged), for later drawing. It depends on no other `codex-ide-*.el` file.
- `codex-ide-renderer-math-images.el`: draws marked formulas as SVG images through the optional `latex-to-svg-backend` package, under `codex-ide-renderer-math-images-mode` (off by default, since it runs LaTeX on reply text; does nothing when the package or SVG support is missing). Depends only on `codex-ide-renderer-math.el`.
- `codex-ide-transcript.el`: transcript controller logic. This owns the orchestration that maps session state and session events into transcript updates, prompt submission flow, approvals, elicitation rendering, and transcript-specific state transitions. It should use `codex-ide-renderer.el` for rendering primitives rather than duplicating renderer policy.
- `codex-ide-transient.el`: transient-based command menus and configuration UI. Treat this as command-surface glue, not the home for core business logic.
- `codex-ide-mcp-bridge.el`: Emacs-side bridge helpers. Owns optional bridge configuration, server readiness checks, tool dispatch, and context reporting for the external bridge process.
- `codex-ide-mcp-elicitation.el`: MCP elicitation payload normalization and formatting helpers shared by bridge/transcript code.
- `codex-ide-help.el`: the `?` command menu shared by every Codex buffer. Modes register their groups with `codex-ide-help-define` next to their keymaps; keys are looked up when the menu opens. It depends on no other `codex-ide-*.el` file.
- `codex-ide-evil.el`: the leader key that gives Evil users the keys of codex-ide's read-only buffers. Evil is optional: the code waits for it with `with-eval-after-load` and never loads it. It names no command or key of a mode, so modes need no Evil code of their own; a new read-only mode not derived from the section or session list modes is added to `codex-ide-evil--keymaps`. It depends only on `codex-ide-help.el`.
- `codex-ide-config.el`: session-aware settings (model, reasoning, approval policy, approvals reviewer, sandbox, personality): descriptors, scope, session-local overrides, presets, and effective-value lookup. Protocol and transcript code read settings through it.
- `codex-ide-permissions.el`: permission levels, one named choice of what a session's agent may do and who approves the rest. Generic functions list, read, and change them, so each backend has its own; Codex's are combinations of `codex-ide-config.el` settings. Independent of Plan mode.
- `codex-ide-settings.el`: the one way to change a setting, used by the menu and the slash commands: whether the session has it, its value, reading, confirming, applying, and telling. The UI has the whole set of settings with a fixed menu key for each; a backend says which it has through `codex-ide-config-session-variable` and `codex-ide-permissions-levels`, and the others are hidden.
- `codex-ide-slash-command.el`: the slash commands, the same for every backend, and what each needs: a setting, or a feature that a backend says it has through `codex-ide-session-supports-p`. Commands the session's backend does not support are not offered.
- `codex-ide-thread-history.el`: rebuilds a thread's history for replay from `thread/read`. `codex-ide-rollout.el` parses Codex's rollout files and is only a fallback for app servers that leave items out of turns; prefer the protocol and do not extend it.
- `codex-ide-session-graph-model.el`: the session graph data model, holding every raw thread, turn, and item. `codex-ide-session-graph-lanes.el` lays out a fork family's turns as lanes, purely, returning rows. `codex-ide-session-log.el` renders the magit-log-style session log and its entry pages and loads fork families through the protocol.
- `codex-ide-agent-detail.el`: a session's detail page, including its parent, subagent, fork-source, and fork links.
- `codex-ide-talk.el`: links two sessions of any agents, whose work is then reviewed by the other and fixed in a loop until no problem is left, the worker needs the user, or a turn does not succeed. An agent asks for a review by its answer's last line. It knows no backend: messages are ordinary prompts.
- `codex-ide-skills.el`, `codex-ide-plugins.el`: browsers for the skills and plugins of one agent at a time, named in the buffer's title. They know no backend: each buffer keeps its backend's symbol and asks through the protocol's generic functions.
- `codex-ide-nav.el`, `codex-ide-section.el`, `codex-ide-session-list.el`, `codex-ide-session-buffer-list.el`, `codex-ide-debug-info.el`, `codex-ide-delete-session-thread.el`, `codex-ide-utils.el`: focused support modules whose names should continue to match their single responsibility.
- `codex-ide-*.el`: if a new concern does not fit an existing file cleanly, prefer creating a new focused module over growing an unrelated one.
- `bin/codex-ide-mcp-server.py`: standalone MCP proxy that talks to a running Emacs via `emacsclient` and forwards JSON tool calls into `codex-ide-mcp-bridge--json-tool-call`.
- `tests/*-tests.el`: ERT coverage organized alongside the source modules they exercise.

## Development Practices

Unless instructed otherwise, adhere to the practices below.

### Testing & Validation

- Add/update ERT tests to ensure coverage of all changes.
- Avoid overly brittle tests (e.g., things like asserting exact values of defvar defaults).
- Validate all non-trivial changes via the `run-tests` skill.
- After successful test runs, reload modified elisp files (excluding tests) via the `elisp-reload` skill.
- Do NOT run integration tests (these are for human driven use).

### Tooling & Libraries

- This project should be compatible with stock Emacs without requiring external packages.
- Prefer built-in Emacs facilities and stock-Emacs-compatible code paths.
- Favor built-in libraries and simple data structures over framework-style abstractions.
- Keep MCP bridge functionality optional and conservative by default.
- Do not add new external dependencies.

### Coding Conventions

- When defining key maps, place the `define-key` calls at the top-level of the package so they will take effect when reloading files.
- Use `cl` keywords when functions have many (more than 3) parameters.
- Tests should be organized in files resembling the source code. Ex: tests for "codex-ide-foo.el" should go in "tests/codex-ide-foo-tests.el".

### Change management

- Remove any `.elc` files generated during testing/validation.
- Never commit code unless the user explicitly asks for a commit.

### Agent behavior
- If it's unclear whether a prompt is requesting action/changes or just asking question(s), avoid making changes until explitictly requested.
