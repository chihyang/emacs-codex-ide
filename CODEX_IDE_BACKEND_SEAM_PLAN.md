# Backend Seam Refactor: Plan

## Status

Started 2026-12-08 on branch `refactor/backend-seam`.

- Step 0 done: `tests/codex-ide-golden-tests.el` and its snapshots in
  `tests/fixtures/golden/`.
- Step 1 done: `codex-ide-protocol-events.el` translates notifications
  into session events; `codex-ide--handle-session-event` in the
  transcript handles them.
- Step 2 done: `codex-ide-protocol-requests.el` maps request methods to
  kinds and sends every answer (results, cancels, failures, rejections);
  the transcript dispatches on kinds and no longer sends JSON-RPC
  responses itself.
- Step 3 done: `codex-ide-items.el` documents the item model and holds
  the item kind classifier, shared with the session graph.
- Step 4 done: `codex-ide-protocol-turn-config.el` holds the config
  report checks and the bookkeeping, recording then checking, run for
  each event before the transcript handles it.
- Step 5 done: every backend operation is one named function in the
  protocol layer, listed in `codex-ide-protocol.el`'s commentary; no UI
  module names a Codex method.  The thread model is documented in
  `codex-ide-threads.el`.
- Step 6 done: `AGENTS.md` states the seam's rules under "UI and
  backend"; this plan records the result.
- Then: every incoming message is received in
  `codex-ide-protocol-receive.el`, and the payloads the UI read in
  Codex's shape are converted into plists in the protocol layer: event
  fields, request params and answers, token usage and rate limits,
  skills, plugins, and collaboration modes
  (`codex-ide-protocol-payloads.el`).

The branch is complete.  See "Result" below.

## Working notes

For whoever picks up or audits the next commit.

- **The gate:** `./bin/run-tests.sh` passes in full, golden snapshots
  included, and the snapshots are unchanged (`git diff
  tests/fixtures/golden` is empty).  Never record snapshots on this
  branch.  To check that the snapshots catch a change, alter a visible
  string, see them fail, and restore it.
- **Extending the snapshots:** record new scenario content from code
  that behaves like `main`, never from refactored code: check out the
  step-0 commit (`670c812`, whose production code equals `main`'s) in a
  temporary worktree, copy the new test file in, record there with
  `CODEX_IDE_GOLDEN_UPDATE=1`, copy the snapshots back, then confirm
  the branch's head reproduces them.
- **Auditing a step:** the commit message says what moved where; check
  that bodies moved verbatim (`git diff -w --color-moved` helps) and
  that nothing a user or the app server sees changed.
- **Gotchas paid for already:** arrays arrive as lists, so test data
  goes through a JSON round trip; snapshot helpers find buttons from the
  end of the buffer (earlier requests' buttons share labels); `sh-mode`
  setup messages are filtered as noise; log lines name Codex methods, so
  events carry `:method` for diagnostics only.
- **Step 1 left for later steps:** handlers still read raw `:params` for
  reasoning and plan deltas, errors, and elicitation details.  (Config
  reports and plan mode moved out in step 4; dispatching on item `type`
  is reading the item model of step 3.)
- **Step 2 left for later steps:** request params, and the values
  answers carry (decision strings such as `"acceptForSession"`,
  elicitation actions, question answers), are still Codex's.  Like
  items, they may be adopted as codex-ide's own model; to decide when a
  second backend's requests are known.
- **Step 4's ordering:** the bookkeeping runs in two phases, record and
  check, because on item events the header line refreshes between them:
  the echo area must end on a config mismatch warning, not on a header
  extra-summary error.  A test pins this.

## Goal

Separate the UI from the Codex backend as far as a pure refactor allows,
so that Codex's protocol is interpreted in a few backend modules and the
UI (transcript, session log, lists, detail pages, header) works on
backend-neutral events, items, and calls.  This is the groundwork for
other agents, Claude Code first, but no second backend is written here.

## The rule: no regression

After every commit on this branch, every feature behaves exactly as on
`main`: same buffer text, faces, properties, overlays, messages, requests
sent, and state.  Each commit:

- passes the full ERT suite, unchanged except for tests that call a
  renamed internal function (those follow the rename, asserting the same
  thing);
- reproduces the golden snapshots of step 0 byte for byte;
- adds no feature, fixes no bug, and changes no wording.  Bugs found on
  the way are noted under "Found along the way" and fixed on `main`
  separately.

## Result

What the branch delivered, every commit behavior-preserving (the full
suite, apart from the intermittent MCP bridge test that fails on `main`
too (see "Found along the way"), plus unchanged golden snapshots; each
commit audited by Codex):

- Notifications become session events; the transcript handles events.
- Server requests are mapped to kinds and answered in one module.
- Items and threads are codex-ide's own documented models (Codex's
  schemas, adopted), so a second backend has a target to translate
  into.
- Backend bookkeeping runs before events reach the transcript.
- Every backend operation is one protocol function; no UI module sends
  a request or names a Codex method.
- Every incoming message is received in the protocol layer
  (`codex-ide-protocol-receive.el`), which hands the UI session events
  and request kinds through functions the UI registers; the UI never
  sees a JSON-RPC message.
- Session events carry converted fields, never raw params; request
  params are read into plists and answers are codex-ide's own values
  (`accept-for-session`, `(:action accept)`, ...), turned into Codex's
  by `codex-ide-protocol-requests.el`.
- Every other payload the UI reads (token usage, rate limits, skills,
  plugins, collaboration modes) is converted into a documented plist
  by `codex-ide-protocol-payloads.el`; protocol functions return the
  converted values.
- `AGENTS.md` states these as rules.

Size: about +650 production lines, about +405 of them by step 6, most
of them documentation of the models and the API; the transcript shrank
by about 390 lines.  The payload conversions added the rest, mostly
the 290-line payloads module, while the views lost their own
flatteners.

Still Codex-shaped in the UI, for a second backend to settle:

- Outgoing user input is built in Codex's `UserInput` shape (`text`,
  `localImage`, and `skill` items in `codex-ide-context.el` and
  `codex-ide-mention.el`); the same shape comes back in `userMessage`
  items, so it may be adopted as a model like items.
- `codex-ide-session.el` remembers reported model and effort after
  thread start and resume itself, passing the resume result to the
  bookkeeping and the collaboration mode converter.
- Codex-only features (plugins, skills, the approvals reviewer, plan
  mode presets) have no capability flags.
- How a second backend dispatches: inside each protocol function, or a
  facade added then.
- The protocol layer still calls UI code at run time, without requiring
  it: `codex-ide--handle-server-model-name-resolved` refreshes the header
  line, and `codex-ide--available-models` uses session-owned
  helpers (`codex-ide--ensure-cli` and the query-session functions) to
  get a session to ask.  These calls run against the dependency
  direction; they would become session events or move up to the
  callers.

## Where it stood

Before the branch, measured per top-level definition, excluding tests
(33,200 lines):

| | Lines | Share |
| --- | --- | --- |
| Never touches the backend | ~26,400 | 80% |
| Reaches Codex only through `codex-ide-protocol.el` helpers | ~2,000 | 6% |
| Reads Codex's protocol directly (methods, item types, fields) | ~4,800 | 14% |
| ...of those two, also draws in buffers | ~2,100 | 6% |

- Already backend-only: `codex-ide-protocol.el`, `codex-ide-websocket.el`,
  `codex-ide-thread-history.el`, `codex-ide-rollout.el`, most of
  `codex-ide-session.el`.
- The mixing is concentrated in `codex-ide-transcript.el` (about 2,100
  of 7,800 lines):
  - `codex-ide--handle-notification` (300 lines) dispatches on method
    names, and each branch both interprets the protocol and updates the
    buffer;
  - server requests (approvals, elicitation, user input) are parsed and
    rendered together, and answered with raw JSON-RPC responses (17
    calls);
  - item rendering dispatches on Codex item types (`"commandExecution"`,
    `"fileChange"`, ...) in over 15 places and reads raw item fields
    (`'aggregatedOutput`, `'changes`, ...) throughout.
- Smaller pockets: the session log and graph model (raw turns and items),
  the agents list and agent detail (raw thread fields), the header and
  usage (raw token-usage and rate-limit objects), plugins and skills
  (Codex-only features).
- UI modules call about 60 protocol helpers by name; only
  `codex-ide-session.el` and the transcript call `codex-ide--request-sync`
  directly.

## Target shape

- **Session events:** the backend turns what the agent reports into
  events with neutral names and fields (`turn-started`, `item-started`,
  `message-delta`, `command-output-delta`, `item-completed`,
  `turn-completed`, `token-usage-updated`, `error`, ...).  The UI reacts
  to events, never to method names.
- **Requests:** approvals, elicitations, and questions arrive as neutral
  request objects and are answered through backend functions, never by
  building JSON-RPC responses in the UI.
- **Items:** codex-ide adopts Codex's item schema (`ThreadItem`) as its
  own item model, documented in `codex-ide-items.el`: alists read with
  `alist-get`, with no accessor layer.  The model belongs to codex-ide:
  every backend translates into it, Codex included once its schema
  drifts, and views never parse a backend's own shapes.  (Decided
  2026-12-08 over a neutral model behind accessors, which would have
  meant hundreds of edits and a get/set layer for little gain while
  Claude's tools map onto this schema well; to revisit if a second
  backend strains it.)
- **Threads:** likewise, thread metadata (title, cwd, updated time,
  status, fork source, parent, git info) as a documented model.
- **Calls:** the protocol layer's functions are the backend API, one per
  operation the UI needs (start, resume, fork, read, list threads and
  turns, send a turn, steer, interrupt, archive, rename, delete,
  compact, list models).  No facade module: it would only forward calls
  today.  A second backend dispatches inside these functions, or a
  facade is added then; either is mechanical, since each operation has
  one function.  (Decided 2026-12-08.)
- **Codex-only features** (plugins, skills, the approvals reviewer, plan
  mode presets) stay as they are; marking them as backend capabilities
  is later work.

## Steps

Each step is one or more commits; each commit obeys the rule above.

0. **Golden snapshots.**  A test harness that drives a scripted session
   and serializes the results: buffer text with faces and the package's
   own text properties, overlays and their properties, and point.
   Scenarios:
   - a live turn stream covering every notification the handler knows
     and every item type, with streamed message, reasoning, plan,
     command-output, and file-change deltas;
   - errors: retryable and final;
   - server requests: command, file-change, and permissions approvals,
     an MCP elicitation, a user-input question, and their answers;
   - restoring the same thread from a `thread/read` response;
   - the session log of that thread, a fork family's graph, and an
     entry's detail page.

   Messages are delivered as JSON lines through
   `codex-ide--process-message-1`, the process filter's own entry point,
   so they arrive exactly as the app server's would and the routing in
   `codex-ide-session.el` is covered too.  The clock, time zone, and
   timers are fixed, and the temporary project's path is replaced by a
   placeholder.  The input is synthetic, written from the app-server
   schema, never copied from real sessions.  Snapshots are generated once from the
   code at the branch point and committed; the test compares against
   them.  Regenerating them is a deliberate, reviewed act that this
   branch never needs.
   - Locally only (not committed): the same serializer run over real
     sessions' `thread/read` responses on `main` and on the branch,
     compared, as an extra check on data the synthetic input may miss.
1. **Notifications to events.**  A new `codex-ide-protocol-events.el`
   translates a Codex notification (method and params) into an event and
   a plist of neutral fields, purely.  `codex-ide--handle-notification`
   keeps its signature, so the 100-odd tests that drive it keep working:
   it logs, translates, checks that the event belongs to the session, and
   dispatches to a handler that matches events instead of methods.  The
   branch bodies move unchanged and in the same order.  Where a body
   still needs Codex's own data (config reports, plan mode, error
   details), the event carries the raw payload until a later step.
2. **Server requests.**  The same for approvals, elicitations, and
   user-input questions: parse into a neutral request, render that, and
   answer through backend functions that build the JSON-RPC response.
3. **Item model.**  A new `codex-ide-items.el` documents the item model
   and holds the kind classifier, moved from the session graph model,
   which keeps `codex-ide-graph-item-type` as an alias.
4. **Backend bookkeeping out of the UI.**  Remembering the model and
   reasoning effort, checking reported turn config, and syncing plan
   mode move to the Codex side, run before an event is dispatched, only
   where the order of visible effects is provably unchanged.
5. **Thread model and backend functions.**  The thread metadata views
   read, documented as a model like items; a named protocol function for
   each request the UI sent itself (initialize, thread start, resume and
   unsubscribe, turn steer and interrupt, rate limits), and turn start's
   params and request moved from the transcript to
   `codex-ide-protocol-turn-config.el`.
6. **Docs.**  `AGENTS.md` module structure and dependency rules; this
   plan's status.

## Size

Guidance, not a limit: a refactor should not grow the code much.  The
whole branch should stay around 1% of production code (about 330
lines), with steps after the new modules close to neutral; commit
messages state a step's net production lines.  Tests are not counted.

## Claude's tools in the item model

A starting point for a Claude Code backend, from memory of Claude Code's
streaming JSON mode; verify against its current documentation first.

| Claude | Item | Fit |
| --- | --- | --- |
| `text`, `thinking` blocks | `agentMessage`, `reasoning` | direct |
| `Bash` | `commandExecution` | direct; exit code from the result |
| `Read`, `Grep`, `Glob` | `commandExecution` with `commandActions` | good |
| `Edit`, `Write`, `MultiEdit` | `fileChange`, diffs built from the edits | good |
| `WebSearch`, `WebFetch` | `webSearch` (search, openPage) | direct |
| `mcp__server__tool` | `mcpToolCall` | direct |
| `Task` | `collabAgentToolCall` | partial |
| `TodoWrite` | `plan` | partial |
| anything else | `dynamicToolCall` | generic |

Claude's permission prompts map to the request kinds of step 2; its
session listing, which has no protocol equivalent of `thread/list`, is
the open question for the backend API of step 5.

## Not in this branch

- A Claude Code backend, or any second backend.
- Renaming the package.
- Generic functions, backend objects, or a facade module: the protocol
  functions are called directly until a second backend exists to shape
  the interface.
- Capability flags for Codex-only features.

## Found along the way

Bugs and oddities noticed while refactoring, to fix on `main`, never on
this branch (the snapshots record them as they are):

- A plan streamed in more than one `item/plan/delta` renders a new
  `* Plan:` header for each delta.
- A file change's kind prints as a raw alist, `((type . update)) path`,
  in the transcript's item details, since the schema sends it as an
  object; the session log's entry page reads it correctly ("edited").
- `codex-ide-mcp-bridge-get-current-context-describes-selected-window`
  fails now and then in full runs, finding `/tmp/` as the project root of
  a fresh temporary directory.  It failed on the step-0 code too, and
  the same code passes on rerun, and Codex's audit reproduced it with
  that test file alone; no test or production code creates a VC marker
  there, so its cause is outside the tested code.
