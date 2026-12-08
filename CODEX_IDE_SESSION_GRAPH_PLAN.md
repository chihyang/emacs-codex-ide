# Codex IDE Session Graph: Overview Plan

## Status

Implemented and tested (2026-12-07):

- The data model: `codex-ide-session-graph-model.el`, with
  `tests/codex-ide-session-graph-model-tests.el`. Every raw thread, turn, and
  item is kept, and `codex-ide-graph-to-thread-read` rebuilds the history;
  round-trip tests cover every field of the app-server schema snapshot in
  `tests/fixtures/app-server-thread-schema.json` (regenerate it with
  `bin/update-thread-schema-fixture.sh`).
- Phase 1, the read-only session log: `codex-ide-session-log.el`
  (`M-x codex-ide-session-log`, `C-c C-l` in a session buffer, `l` in the
  agents list), with `tests/codex-ide-session-log-tests.el`.

Decision 8 is implemented: transcript text carries `codex-ide-item-id`
(`codex-ide-item-id-property`), found with
`codex-ide--transcript-item-position`, so `RET` on an item line jumps to the
item; turn lines use the existing turn-start index.  `L`, `+`/`-`, `^`, and
`/` are later-phase keys. Actions and history editing come in later phases.

Forking (`f`, as in the agents list) is implemented ahead of Phase 3, and
combines the planned `b` and `e`: on a turn it forks just before that turn
(`thread/fork` with `lastTurnId` set to the previous turn, via
`codex-ide--fork-thread` `:last-turn-id`), opens the fork, and leaves the
turn's prompt in its input to edit and send.  Before the first turn it starts
a new session instead.  The fork point is not yet stored, and the source log
does not draw forks.

Describing entries is implemented (2026-12-07).  Through eldoc, the echo
area gives the line's type in its color and what sets the entry apart,
such as the base names of the files a change touched; only unusual status
(a failure, an entry still running) is named, and durations are left out.
`SPC` shows a detail page laid out like a Magit revision: the type over
aligned metadata fields (status, exit code, directory, the files a command
read or searched, start time, duration, id), then the content in foldable
sections, with full paths as links.  This covers the planned `i` (full node
detail).  The page's layout helpers live in `codex-ide-section.el`, shared
with the agent detail page.  `?` lists the log's commands in a transient
menu, as in every Codex buffer (`codex-ide-help.el`).

The log is drawn in ASCII rather than the sketch under "Visual grammar":
a turn's prompt starts with `>`, its items hang off `| ` with a type
character (`| $ make test`), and the last item ends the branch with
`` `- ``.

The design started in a Codex session on 2026-11-16/17 and was refined on
2026-12-06.

## Goal

Give one Codex session a magit-log-style overview. A long transcript becomes a
compact, navigable map of the whole conversation: what was asked, what Codex
did, which tools ran, what changed, and where the conversation branched.

The transcript buffer stays as it is. The graph is a separate buffer that acts
as the map and, in later phases, the place to act on any point in the session:
inspect, diff, branch, or rewind.

This is distinct from the cross-session forest considered first, which drew
parent/subagent families of many sessions; that remains possible later work.

## Principles

- Feel like `magit-log`: one line per entry, a graph column, real buffer text
  that isearch and occur can use, folding, `n`/`p`, and showing the entry at
  point in another window.
- Never leave the graph to act on an entry: actions apply to the node at point.
- Build on Codex's own record of turns and items, not on a separate trace.
- History is never changed in place. Edits and rewinds create branches; any
  destructive operation is explicit and confirmed.
- Stock Emacs only; no Magit dependency.

## Data available from Codex

A thread contains ordered turns; each turn contains ordered, heterogeneous
items: `userMessage`, `agentMessage`, `reasoning`, `plan`,
`commandExecution`, `mcpToolCall`, `dynamicToolCall`, `webSearch`,
`fileChange`, `collabAgentToolCall`, `imageView`, and others.

- Every stored item has a string `id`; older history without ids already gets
  deterministic fallback ids in `codex-ide-thread-history.el`.
- Live turns arrive as `turn/started`, `item/started`, deltas,
  `item/completed`, and `turn/completed` notifications, so the graph can grow
  while a turn runs.
- `thread/read` with `includeTurns` returns the whole history; the existing
  restore path supplements it with rollout details for tools and patches.
- `thread/turns/list` and `thread/items/list` page through turns and items,
  which allows magit-log-style incremental loading with `+`.
- Forks record only `forkedFromId` (which thread), not the turn or item where
  they branched. `thread/fork` accepts `lastTurnId`, so a fork point is known
  exactly when codex-ide creates the fork itself; otherwise it can be inferred
  from the longest common prefix of turn ids.
- Subagents link through `parentThreadId`.
- `thread/revert` replaces history with the prefix before a turn; it does not
  revert files.
- `thread/inject_items` appends raw Responses-API items to model-visible
  history; it is the likely basis for edited branches (untested).

## Graph model

The model is independent of presentation: no faces, glyphs, markers, or
collapse state.

```bnf
<graph> ::= { "nodes": { <node-id>: <node> },
              "edges": { <edge-id>: <edge> },
              "roots": <unique-node-id-set> }

<node>  ::= { "id": <node-id>,
              "type": <node-type>,
              "properties": <property-map>,
              "neighbors": { "incoming": <unique-node-id-set>,
                             "outgoing": <unique-node-id-set> } }

<edge>  ::= { "id": <edge-id>, "from": <node-id>, "to": <node-id>,
              "type": "next" | "fork" | "spawn",
              "properties": <property-map> }

<node-id>          ::= <thread-id> "/" <item-id>
<fallback-node-id> ::= <thread-id> "/restored-" <turn-id> "-item-" <item-index>
                       ; also used when an item id repeats; the transcript
                       ; names id-less items the same way
                       ; (`codex-ide-stored-item-fallback-id')
```

- Neighbors are unique node ids, never embedded nodes.
- Connecting or disconnecting nodes updates the edge registry and both
  adjacency sets together, so adjacency is always reciprocal.
- Node properties keep the source thread, turn, item id, raw item type,
  status, and content needed for summaries and display.
- View state (selection, folded turns) is kept separately.

## Data structures (decided and implemented, 2026-12-07)

Status: the decisions below were accepted and implemented in
`codex-ide-session-graph-model.el`. Differences from the first proposal:
turn records have no `index` slot (position in the thread's list is the
index, which stays correct when older turns are prepended), and thread and
turn records keep their raw alist (without turns or items) in a `raw` slot.

### Constraints from the existing code and protocol

- Codex history is thread → turns → items, and codex-ide already normalizes
  it: `codex-ide--thread-read-turns`, `codex-ide--thread-read-items`, and the
  rollout merge in `codex-ide-thread-history.el`.
- The protocol operations later phases need are turn-level: forking through
  `lastTurnId`, reverting through `beforeTurnId`, and paging through
  `thread/turns/list`.
- The transcript records no turn or item ids in its text today, so jumping
  from a graph node to the transcript needs them added.

### Records

One pure module, `codex-ide-session-graph-model.el`, that touches no buffers
and depends on no other `codex-ide-*.el` file:

```elisp
(cl-defstruct codex-ide-graph
  nodes        ; hash: node-id -> node
  edges        ; hash: edge-id -> edge
  threads      ; hash: thread-id -> thread
  roots)       ; ordered list of node-ids

(cl-defstruct codex-ide-graph-thread
  id name
  forked-from  ; thread-id or nil
  fork-point   ; (TURN-ID . SOURCE) where SOURCE is recorded or inferred
  parent       ; parent thread-id for subagents
  turns        ; ordered list of turn records owned by this thread
  raw)         ; raw thread alist without its turns

(cl-defstruct codex-ide-graph-turn
  id thread-id
  status       ; running / completed / failed / interrupted
  nodes        ; ordered node-ids of this turn's items
  raw)         ; raw turn alist without its items

(cl-defstruct codex-ide-graph-node
  id           ; "THREAD-ID/ITEM-ID"
  type         ; user-message, assistant-message, command, file-change, ...
  properties   ; plist: :status :summary :turn-id :item-id :raw-type ...
  raw          ; the original item alist, so nothing is lost
  incoming     ; ordered unique node-ids
  outgoing)    ; ordered unique node-ids

(cl-defstruct codex-ide-graph-edge
  id from to
  type         ; next / fork / spawn
  properties)
```

The entry point is one pure function that takes a `thread/read` response
(after the existing normalization and rollout merge) and returns a graph.

### API

- Build: `codex-ide-graph-from-thread-read`, `codex-ide-graph-add-thread`
  (`:fork-turn-id` for a recorded fork point).
- Grow: `codex-ide-graph-append-turn`, `codex-ide-graph-append-item` (live
  items, last turn only), `codex-ide-graph-prepend-turns` (older pages).
- Adjacency: `codex-ide-graph-add-node`, `-connect`, `-disconnect`,
  `-update-node`.
- Lookup: `codex-ide-graph-node`, `-thread`, `-turn`, `-edge-between`,
  `-thread-node-ids`, `-turn-last-node-id`, `-spawning-node-id`,
  `-node-property`.

`fork` edges start at the last node of the fork-point turn; `spawn` edges
start at the `collabAgentToolCall` item whose `receiverThreadIds` names the
subagent. A fork or subagent whose source or parent is not in the graph
becomes a root. A fork with no new turns yet gets its `fork` edge when its
first turn is appended.

### Decisions

1. **Turns are first-class records, not graph nodes.** The node/edge graph
   stays the abstract model above, and turns are a grouping layer over it.
   Folding, per-turn summaries, fork points, and rewinds are all turn-level;
   making turns nodes would mix containment edges into conversation edges.
   This is the most consequential decision: if turns become nodes instead,
   the model changes substantially.
2. **Shared history belongs to the original thread only.** A fork copies its
   source's turns, so the same items would otherwise appear under two thread
   prefixes. A forked thread holds only the turns after its fork point, and
   one `fork` edge links the source's last shared node to the fork's first new
   node. Node ids stay `THREAD-ID/ITEM-ID`.
3. **Adjacency changes only through graph functions**
   (`codex-ide-graph-add-node`, `-connect`, `-disconnect`, `-update-node`),
   which keep both neighbor lists and the edge table consistent. Neighbor
   lists are ordered (main continuation first, then forks by time) and
   uniqueness is enforced on insert.
4. **Structural fields are struct slots; content is a property list plus the
   raw item.** Slots give fast typed access, the property list holds what
   summaries display, and the raw item keeps everything for showing a node
   and for future editing.
5. **Unknown item types become type `other`**, keeping their raw type, so the
   graph never drops anything Codex sends.
6. **The model grows at both ends:** appending for live turns and prepending
   for loading older turns with `+`, each joined by a `next` edge at the
   boundary.
7. **View state stays out of the model.** Folded turns, the selected node,
   filters, and margin settings are buffer-local in the graph buffer. Each
   rendered line carries its node id as a text property, as plugin-list rows
   carry their ids.
8. **The transcript gets `codex-ide-item-id` and `codex-ide-turn-id` text
   properties** on rendered items. This is the only change outside the new
   modules and is what lets `RET` jump from a node to the transcript without
   heuristic position matching.

## Visual grammar

A vertical chronological spine, like Magit's graph column:

```text
  ● 14:02  Fix the refresh race in agents list        ⚙3 ✎2  41s ✓
  │ ○      Fixed the race; added regression test
  ● 14:10  Also keep point on the renamed row          ⚙1 ✎1  12s ✓
  ├─● 14:15  [fork: timer approach] Use a timer…       ⚙2      8s ✗
  ● 14:20  Run the full suite                          ⚙1     2m ◇
```

- `●` user prompt, `○` Codex message, `◆` completed tool activity, `◇` running
  activity, `×` failed or declined activity.
- Tools stay on the spine; branches are reserved for forks and subagents.
- Each turn is collapsed by default to its prompt and a one-line reply summary
  with counts (commands, changed files), duration, and status. `TAB` expands
  it into individual items.
- Annotations play the role of refs: current turn, fork names, Plan mode,
  compaction, pending approval.
- An optional margin, toggled with `L`, shows time, duration, tokens, and
  model.
- Summaries are truncated for display but keep their full text, so buffer
  search still finds it.

## Interaction overview

| Key | Action |
| --- | --- |
| `n` / `p` | Next or previous node |
| `M-n` / `M-p` | Next or previous prompt |
| `TAB` | Expand or collapse a turn |
| `RET` | Jump to the node in the transcript |
| `SPC` / `DEL` | Show the node (full reply, command output, turn diff) in another window and scroll it |
| `+` / `-` | Load older turns, or fewer |
| `^` | Go to the branch point or parent session |
| `/` | Filter: prompts only, failures, file changes, text, or a file |
| `L` | Toggle the margin |
| `g` / `q` | Refresh / quit |

Moving with `n`/`p` updates the "show" window when it is visible, as Magit
updates its revision buffer.

Later-phase actions on the node at point:

| Key | Action | Based on |
| --- | --- | --- |
| `d` | Diff of this file change, or of the whole turn (done) | stored diffs in a `diff-mode` buffer, so closed sessions work |
| `D` or region | Combined diff across a range of turns | existing diff data |
| `f` | Fork before this turn, with its prompt left to edit (done) | `thread/fork` with `lastTurnId` |
| `V` | Undo this turn's file changes, with confirmation | reversed turn diff |
| `w` | Copy the content of the entry at point (done) | |
| `y` | Reuse this prompt in the current session | |
| `o` | Visit the file of a file change, at its first change (done) | the `@` picker, limited to the change's files |
| `!` | Rerun a command after confirmation | |
| `a` / `k` | Approve or decline a pending approval | existing approval flow |
| `i` | Full node detail (done, as the `SPC` page) | the session log's detail page |

## Phases

1. **Read and display (first milestone).** Build the graph model from
   `thread/read` (with the existing rollout supplement), render the collapsed
   spine, and support folding, `n`/`p`/`M-n`/`M-p`, `RET` into the transcript,
   `SPC`/`DEL` showing in another window, and `g`/`q`. Open it from a session
   buffer and from the agents list.
2. **Live and large sessions.** Update the graph from live notifications while
   a turn runs, and load history incrementally with `+`/`-` through
   `thread/turns/list` and `thread/items/list`.
3. **Actions at point.** Turn diffs, branching with a recorded fork point,
   edit-and-resend, copy, visit, approvals, and node detail.
4. **Power features.** Range diffs, undoing a turn's file changes, filters,
   the margin, forks drawn as branches, and entering subagent graphs.
5. **History editing (exploratory).** Edit the text of any node, including
   tool results, and branch from the edited history: reword prompts, steer
   Codex messages, change or trim tool output, redact secrets, and drop
   noise. Edited nodes are marked, and the original can be compared with the
   edit. Reasoning is encrypted and cannot be edited.

## Open questions

- Phase 1: what the one-line reply summary should contain.  (Settled for
  per-entry facts: the line shows the content, the echo area what sets the
  entry apart and any unusual status, and the `SPC` page everything else,
  including duration; tokens are not shown yet.)
- Whether `RET` positions can come from existing transcript markers or need
  item-id text properties in the transcript.
- Where codex-ide stores its own branch records (fork points, edits), since
  Codex keeps neither.
- Phase 5, to settle with a small experiment on throwaway threads: which item
  types `thread/inject_items` accepts, whether injected items appear in
  `thread/read`, and what starts the model again after an injected tool
  result.
- After edits or rewinds, the conversation and the working tree can disagree.
  Options: warn, pair diverging branches with git worktrees through Magit, or
  snapshot files (likely out of scope).
- Tool calls and their results must stay paired, and an edit point before a
  compaction must branch before that compaction.

## Testing

- Pure model tests: graph construction from stored turns, fallback ids,
  reciprocal adjacency, fork-point inference, and malformed data.
- Rendering tests: line format, connectors, folding, and navigation.
- Integration with existing modules is tested with stubbed protocol responses;
  no live app-server is used in automated tests.
