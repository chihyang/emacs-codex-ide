;;; codex-ide-session-graph-model.el --- Session graph data model for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; This module owns the data model behind the session graph: a directed graph
;; of conversation items with a turn layer on top of it.  It is pure: it never
;; touches buffers and it depends only on `codex-ide-core.el'.
;;
;; - Nodes are Codex thread items.  A node id is "THREAD-ID/ITEM-ID".
;; - Edges are `next' (conversation order), `fork' (a forked thread continues
;;   from its fork point), and `spawn' (a subagent thread starts from the item
;;   that spawned it).
;; - Turns are records, not nodes.  Each turn lists the ids of its item nodes
;;   in order, and each thread lists the turns it owns.
;; - A forked thread owns only the turns after its fork point; the shared
;;   prefix belongs to the source thread.
;; - Adjacency changes only through `codex-ide-graph-add-node',
;;   `codex-ide-graph-connect', `codex-ide-graph-disconnect', and
;;   `codex-ide-graph-update-node', which keep both neighbor lists, the edge
;;   table, and the root list consistent.
;;
;; The graph keeps every raw thread, turn, and item it is given, so
;; `codex-ide-graph-to-thread-read' can rebuild the history it was built from.
;;
;; View state such as folding and selection does not belong here.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-core)

(cl-defstruct (codex-ide-graph
               (:constructor codex-ide-graph--make)
               (:copier nil))
  "A session graph."
  (nodes (make-hash-table :test #'equal))
  (edges (make-hash-table :test #'equal))
  (threads (make-hash-table :test #'equal))
  ;; Node ids without incoming edges, in insertion order.
  (roots nil))

(cl-defstruct (codex-ide-graph-thread
               (:constructor codex-ide-graph-thread--make)
               (:copier nil))
  "A thread in a session graph."
  id
  name
  ;; Source thread id when this thread is a fork.
  forked-from
  ;; (TURN-ID . SOURCE), where SOURCE is `recorded' or `inferred'.
  fork-point
  ;; Parent thread id when this thread is a subagent.
  parent
  ;; Number of leading turns of this thread's history that are shared with
  ;; the fork source and owned by it.
  (shared-turn-count 0)
  ;; Ordered list of turn records owned by this thread.
  turns
  ;; Raw thread alist with its turns removed; see `codex-ide-graph--hollow'.
  raw)

(cl-defstruct (codex-ide-graph-turn
               (:constructor codex-ide-graph-turn--make)
               (:copier nil))
  "A turn owned by a thread in a session graph."
  id
  thread-id
  ;; One of `running', `completed', `failed', `interrupted', or nil.
  status
  ;; Ordered node ids of this turn's items.
  nodes
  ;; Raw turn alist with its items removed; see `codex-ide-graph--hollow'.
  raw)

(cl-defstruct (codex-ide-graph-node
               (:constructor codex-ide-graph-node--make)
               (:copier nil))
  "An item node in a session graph."
  id
  type
  ;; Plist: :thread-id :turn-id :item-id :raw-type :status.
  properties
  ;; The original item alist.
  raw
  ;; Ordered unique node ids.
  incoming
  outgoing)

(cl-defstruct (codex-ide-graph-edge
               (:constructor codex-ide-graph-edge--make)
               (:copier nil))
  "An edge in a session graph."
  id
  from
  to
  ;; One of `next', `fork', or `spawn'.
  type
  properties)

(defconst codex-ide-graph-item-types
  '(("userMessage" . user-message)
    ("agentMessage" . assistant-message)
    ("assistantMessage" . assistant-message)
    ("reasoning" . reasoning)
    ("plan" . plan)
    ("commandExecution" . command)
    ("mcpToolCall" . mcp-tool-call)
    ("dynamicToolCall" . dynamic-tool-call)
    ("collabToolCall" . collab-tool-call)
    ("collabAgentToolCall" . agent-tool-call)
    ("webSearch" . web-search)
    ("fileChange" . file-change)
    ("imageView" . image-view)
    ("contextCompaction" . compaction)
    ("enteredReviewMode" . review-mode)
    ("exitedReviewMode" . review-mode)
    ("hookPrompt" . hook-prompt)
    ("functionCallOutput" . function-call-output)
    ("subAgentActivity" . subagent-activity)
    ("sleep" . sleep)
    ("imageGeneration" . image-generation))
  "Alist mapping raw Codex item types to graph node types.")

(defconst codex-ide-graph-statuses
  '(("inProgress" . running)
    ("in_progress" . running)
    ("running" . running)
    ("completed" . completed)
    ("failed" . failed)
    ("interrupted" . interrupted)
    ("declined" . declined))
  "Alist mapping raw Codex status strings to graph status symbols.")

(defun codex-ide-graph-create ()
  "Return a new empty session graph."
  (codex-ide-graph--make))

;;; Identifiers and classification

(defun codex-ide-graph-node-id (thread-id item-id)
  "Return the node id for ITEM-ID in THREAD-ID."
  (format "%s/%s" thread-id item-id))

(defun codex-ide-graph--string (value)
  "Return VALUE as a string, or nil when VALUE is empty."
  (cond
   ((and (stringp value) (not (string-empty-p value))) value)
   ((and value (symbolp value)) (symbol-name value))
   (t nil)))

(defun codex-ide-graph-item-type (item)
  "Return the graph node type symbol for raw ITEM.
Unknown item types map to `other'."
  (let ((raw-type (codex-ide-graph--string (alist-get 'type item)))
        (role (codex-ide-graph--string (alist-get 'role item))))
    (or (cdr (assoc raw-type codex-ide-graph-item-types))
        (and (member raw-type '("user" nil))
             (equal (or role raw-type) "user")
             'user-message)
        (and (member raw-type '("assistant" nil))
             (equal (or role raw-type) "assistant")
             'assistant-message)
        'other)))

(defun codex-ide-graph-status (value)
  "Return the graph status symbol for raw status VALUE, or nil."
  (when-let* ((string (codex-ide-graph--string value)))
    (cdr (assoc string codex-ide-graph-statuses))))

(defun codex-ide-graph--vector-list (value)
  "Return VALUE as a list when it is a vector or list."
  (cond
   ((vectorp value) (append value nil))
   ((listp value) value)))

(defun codex-ide-graph--hollow (alist key)
  "Return a copy of ALIST whose KEY entry has no value.
The entry keeps its position, so `codex-ide-graph--fill' can restore ALIST
exactly.  An ALIST without KEY is copied unchanged."
  (mapcar (lambda (entry)
            (if (eq (car-safe entry) key) (list key) entry))
          alist))

(defun codex-ide-graph--fill (alist key value)
  "Return a copy of hollow ALIST with KEY set to VALUE.
When ALIST has no KEY entry, VALUE is added at the end."
  (if (assq key alist)
      (mapcar (lambda (entry)
                (if (eq (car-safe entry) key) (cons key value) entry))
              alist)
    (append alist (list (cons key value)))))

;;; Lookup

(defun codex-ide-graph-node (graph node-id)
  "Return the node with NODE-ID in GRAPH, or nil."
  (gethash node-id (codex-ide-graph-nodes graph)))

(defun codex-ide-graph-edge (graph edge-id)
  "Return the edge with EDGE-ID in GRAPH, or nil."
  (gethash edge-id (codex-ide-graph-edges graph)))

(defun codex-ide-graph-thread (graph thread-id)
  "Return the thread record for THREAD-ID in GRAPH, or nil."
  (gethash thread-id (codex-ide-graph-threads graph)))

(defun codex-ide-graph-turn (graph thread-id turn-id)
  "Return the turn record TURN-ID of THREAD-ID in GRAPH, or nil."
  (when-let* ((thread (codex-ide-graph-thread graph thread-id)))
    (seq-find (lambda (turn) (equal (codex-ide-graph-turn-id turn) turn-id))
              (codex-ide-graph-thread-turns thread))))

(defun codex-ide-graph-node-property (node property)
  "Return PROPERTY of NODE."
  (plist-get (codex-ide-graph-node-properties node) property))

(defun codex-ide-graph-edge-id (from to)
  "Return the edge id for the edge from node FROM to node TO."
  (format "%s -> %s" from to))

(defun codex-ide-graph-edge-between (graph from to)
  "Return the edge from node FROM to node TO in GRAPH, or nil."
  (codex-ide-graph-edge graph (codex-ide-graph-edge-id from to)))

(defun codex-ide-graph-thread-node-ids (graph thread-id)
  "Return the ordered node ids owned by THREAD-ID in GRAPH."
  (when-let* ((thread (codex-ide-graph-thread graph thread-id)))
    (mapcan (lambda (turn) (copy-sequence (codex-ide-graph-turn-nodes turn)))
            (codex-ide-graph-thread-turns thread))))

(defun codex-ide-graph-thread-last-node-id (graph thread-id)
  "Return the last node id owned by THREAD-ID in GRAPH, or nil."
  ;; Called for every appended item, so it copies nothing: copying every
  ;; node id made building a large session's graph quadratic.
  (when-let* ((thread (codex-ide-graph-thread graph thread-id)))
    (let ((ids nil))
      (dolist (turn (codex-ide-graph-thread-turns thread))
        (when (codex-ide-graph-turn-nodes turn)
          (setq ids (codex-ide-graph-turn-nodes turn))))
      (car (last ids)))))

(defun codex-ide-graph-turn-last-node-id (graph thread-id turn-id)
  "Return the last node id of turn TURN-ID in THREAD-ID's history in GRAPH.
The history of a fork includes the turns it shares with its source.  When
the turn has no items, return the last node of an earlier turn.  Return
nil when the turn is not in the history."
  (when (codex-ide-graph-thread graph thread-id)
    (let ((last-id nil))
      (catch 'done
        (dolist (turn (codex-ide-graph-thread-history graph thread-id))
          (when-let* ((ids (codex-ide-graph-turn-nodes turn)))
            (setq last-id (car (last ids))))
          (when (equal (codex-ide-graph-turn-id turn) turn-id)
            (throw 'done last-id)))
        nil))))

;;; Adjacency

(defun codex-ide-graph--add-unique (list value &optional front)
  "Return LIST with VALUE added once, at the end or FRONT."
  (cond
   ((member value list) list)
   (front (cons value list))
   (t (append list (list value)))))

(defun codex-ide-graph-add-node (graph node)
  "Add NODE to GRAPH and return it.
Signal an error when a node with the same id exists."
  (let ((id (codex-ide-graph-node-id node)))
    (when (codex-ide-graph-node graph id)
      (error "Duplicate session graph node: %s" id))
    (setf (codex-ide-graph-node-incoming node) nil
          (codex-ide-graph-node-outgoing node) nil)
    (puthash id node (codex-ide-graph-nodes graph))
    (setf (codex-ide-graph-roots graph)
          (codex-ide-graph--add-unique (codex-ide-graph-roots graph) id))
    node))

(cl-defun codex-ide-graph-connect (graph from to &key (type 'next) properties)
  "Connect node FROM to node TO in GRAPH with an edge of TYPE.
Return the edge.  Connecting nodes that are already connected returns the
existing edge unchanged.  A `next' edge is listed first among FROM's
outgoing neighbors, so the main continuation precedes forks and spawns."
  (let ((from-node (or (codex-ide-graph-node graph from)
                       (error "Unknown session graph node: %s" from)))
        (to-node (or (codex-ide-graph-node graph to)
                     (error "Unknown session graph node: %s" to)))
        (id (codex-ide-graph-edge-id from to)))
    (when (equal from to)
      (error "Cannot connect session graph node to itself: %s" from))
    (or (codex-ide-graph-edge graph id)
        (let ((edge (codex-ide-graph-edge--make
                     :id id :from from :to to :type type
                     :properties properties)))
          (puthash id edge (codex-ide-graph-edges graph))
          (setf (codex-ide-graph-node-outgoing from-node)
                (codex-ide-graph--add-unique
                 (codex-ide-graph-node-outgoing from-node) to (eq type 'next))
                (codex-ide-graph-node-incoming to-node)
                (codex-ide-graph--add-unique
                 (codex-ide-graph-node-incoming to-node) from)
                (codex-ide-graph-roots graph)
                (delete to (codex-ide-graph-roots graph)))
          edge))))

(defun codex-ide-graph-disconnect (graph from to)
  "Remove the edge from node FROM to node TO in GRAPH.
Return the removed edge, or nil when there was none."
  (when-let* ((id (codex-ide-graph-edge-id from to))
              (edge (codex-ide-graph-edge graph id)))
    (remhash id (codex-ide-graph-edges graph))
    (when-let* ((from-node (codex-ide-graph-node graph from)))
      (setf (codex-ide-graph-node-outgoing from-node)
            (delete to (codex-ide-graph-node-outgoing from-node))))
    (when-let* ((to-node (codex-ide-graph-node graph to)))
      (setf (codex-ide-graph-node-incoming to-node)
            (delete from (codex-ide-graph-node-incoming to-node)))
      (unless (codex-ide-graph-node-incoming to-node)
        (setf (codex-ide-graph-roots graph)
              (codex-ide-graph--add-unique (codex-ide-graph-roots graph) to))))
    edge))

(cl-defun codex-ide-graph-update-node (graph node-id &key raw properties)
  "Update node NODE-ID in GRAPH and return it.
RAW, when non-nil, replaces the raw item and refreshes the properties
derived from it.  PROPERTIES is a plist merged into the node properties."
  (let ((node (or (codex-ide-graph-node graph node-id)
                  (error "Unknown session graph node: %s" node-id))))
    (when raw
      (setf (codex-ide-graph-node-raw node) raw
            (codex-ide-graph-node-type node) (codex-ide-graph-item-type raw))
      (setf (codex-ide-graph-node-properties node)
            (plist-put (plist-put (codex-ide-graph-node-properties node)
                                  :raw-type
                                  (codex-ide-graph--string
                                   (alist-get 'type raw)))
                       :status
                       (codex-ide-graph-status (alist-get 'status raw)))))
    (cl-loop for (key value) on properties by #'cddr
             do (setf (codex-ide-graph-node-properties node)
                      (plist-put (codex-ide-graph-node-properties node)
                                 key value)))
    node))

;;; Threads and turns

(defun codex-ide-graph--make-item-node (graph thread-id turn-id index item)
  "Return a new unattached node for ITEM at INDEX of TURN-ID in THREAD-ID.
ITEM without an id, or with an id already used in GRAPH, gets the fallback
item id."
  (let* ((own-id (codex-ide-graph--string (alist-get 'id item)))
         (item-id (if (and own-id
                           (not (codex-ide-graph-node
                                 graph
                                 (codex-ide-graph-node-id thread-id own-id))))
                      own-id
                    (codex-ide-stored-item-fallback-id turn-id index))))
    (codex-ide-graph-node--make
     :id (codex-ide-graph-node-id thread-id item-id)
     :type (codex-ide-graph-item-type item)
     :properties (list :thread-id thread-id
                       :turn-id turn-id
                       :item-id item-id
                       :raw-type (codex-ide-graph--string (alist-get 'type item))
                       :status (codex-ide-graph-status (alist-get 'status item)))
     :raw item)))

(defun codex-ide-graph--attachment-node-id (graph thread)
  "Return the node id that the next node of THREAD in GRAPH follows.
Return (NODE-ID . EDGE-TYPE), or nil when the node starts a root."
  (let ((thread-id (codex-ide-graph-thread-id thread)))
    (if-let* ((last-id (codex-ide-graph-thread-last-node-id graph thread-id)))
        (cons last-id 'next)
      (or (when-let* ((source (codex-ide-graph-thread-forked-from thread))
                      (point (car (codex-ide-graph-thread-fork-point thread)))
                      (id (codex-ide-graph-turn-last-node-id
                           graph source point)))
            (cons id 'fork))
          (when-let* ((parent (codex-ide-graph-thread-parent thread))
                      (id (codex-ide-graph-spawning-node-id
                           graph parent thread-id)))
            (cons id 'spawn))))))

(defun codex-ide-graph-spawning-node-id (graph parent-id thread-id)
  "Return the node in PARENT-ID that spawned THREAD-ID in GRAPH, or nil."
  (seq-find
   (lambda (node-id)
     (let ((node (codex-ide-graph-node graph node-id)))
       (and (eq (codex-ide-graph-node-type node) 'agent-tool-call)
            (member thread-id
                    (codex-ide-graph--vector-list
                     (alist-get 'receiverThreadIds
                                (codex-ide-graph-node-raw node)))))))
   (codex-ide-graph-thread-node-ids graph parent-id)))

(defun codex-ide-graph--require-thread (graph thread-id)
  "Return thread THREAD-ID in GRAPH or signal an error."
  (or (codex-ide-graph-thread graph thread-id)
      (error "Unknown session graph thread: %s" thread-id)))

(defun codex-ide-graph--make-turn (graph thread-id turn &optional default-id)
  "Return a new turn record for raw TURN in THREAD-ID of GRAPH.
DEFAULT-ID is used when TURN has no id.  Signal an error when the turn id
is missing or already used in the thread."
  (let ((id (or (codex-ide-graph--string (alist-get 'id turn)) default-id)))
    (unless id
      (error "Session graph turn needs an id"))
    (when (codex-ide-graph-turn graph thread-id id)
      (error "Duplicate session graph turn: %s" id))
    (codex-ide-graph-turn--make
     :id id
     :thread-id thread-id
     :status (codex-ide-graph-status (alist-get 'status turn))
     :raw (codex-ide-graph--hollow turn 'items))))

(defun codex-ide-graph-append-item (graph thread-id turn-id item)
  "Append raw ITEM to turn TURN-ID of THREAD-ID in GRAPH.
The turn must be the last turn of the thread.  Return the new node."
  (let* ((thread (codex-ide-graph--require-thread graph thread-id))
         ;; Only the last turn takes items, so look there first: a large
         ;; session appends thousands of items, and searching every turn
         ;; for each made building its graph quadratic.
         (turn (car (last (codex-ide-graph-thread-turns thread))))
         (_ (unless (and turn (equal (codex-ide-graph-turn-id turn) turn-id))
              (if (codex-ide-graph-turn graph thread-id turn-id)
                  (error
                   "Session graph items can only be appended to the last turn")
                (error "Unknown session graph turn: %s" turn-id))))
         (attachment (if-let* ((ids (codex-ide-graph-turn-nodes turn)))
                         (cons (car (last ids)) 'next)
                       (codex-ide-graph--attachment-node-id graph thread)))
         (node (codex-ide-graph-add-node
                graph
                (codex-ide-graph--make-item-node
                 graph thread-id turn-id
                 (length (codex-ide-graph-turn-nodes turn))
                 item))))
    (setf (codex-ide-graph-turn-nodes turn)
          (append (codex-ide-graph-turn-nodes turn)
                  (list (codex-ide-graph-node-id node))))
    (when attachment
      (codex-ide-graph-connect graph (car attachment)
                               (codex-ide-graph-node-id node)
                               :type (cdr attachment)))
    node))

(defun codex-ide-graph-append-turn (graph thread-id turn)
  "Append raw TURN, with its items, to THREAD-ID in GRAPH.
Return the new turn record."
  (let* ((thread (codex-ide-graph--require-thread graph thread-id))
         (record (codex-ide-graph--make-turn
                  graph thread-id turn
                  (format "turn-%d"
                          (length (codex-ide-graph-thread-turns thread))))))
    (setf (codex-ide-graph-thread-turns thread)
          (append (codex-ide-graph-thread-turns thread) (list record)))
    (dolist (item (codex-ide-graph--vector-list (alist-get 'items turn)))
      (codex-ide-graph-append-item graph thread-id
                                   (codex-ide-graph-turn-id record) item))
    record))

(defun codex-ide-graph-prepend-turns (graph thread-id turns)
  "Prepend older raw TURNS, oldest first, to THREAD-ID in GRAPH.
The newest prepended node is joined by a `next' edge to the thread's
previous first node.  Return the new turn records."
  (let* ((thread (codex-ide-graph--require-thread graph thread-id))
         (old-first (car (codex-ide-graph-thread-node-ids graph thread-id)))
         (root-position (and old-first
                             (seq-position (codex-ide-graph-roots graph)
                                           old-first)))
         (records nil)
         (previous nil))
    (dolist (turn turns)
      (let ((record (codex-ide-graph--make-turn graph thread-id turn))
            (index 0))
        (dolist (item (codex-ide-graph--vector-list (alist-get 'items turn)))
          (let ((node (codex-ide-graph-add-node
                       graph
                       (codex-ide-graph--make-item-node
                        graph thread-id (codex-ide-graph-turn-id record)
                        index item))))
            (setq index (1+ index))
            (push (codex-ide-graph-node-id node)
                  (codex-ide-graph-turn-nodes record))
            (when previous
              (codex-ide-graph-connect graph previous
                                       (codex-ide-graph-node-id node)))
            (setq previous (codex-ide-graph-node-id node))))
        (setf (codex-ide-graph-turn-nodes record)
              (nreverse (codex-ide-graph-turn-nodes record)))
        (push record records)))
    (setq records (nreverse records))
    (setf (codex-ide-graph-thread-turns thread)
          (append records (codex-ide-graph-thread-turns thread)))
    (when (and previous old-first)
      (codex-ide-graph-connect graph previous old-first))
    ;; When the old first node was a root, the new first node takes its
    ;; place in the root list.
    (when-let* ((root-position)
                (new-first (car (codex-ide-graph-thread-node-ids
                                 graph thread-id)))
                ((not (equal new-first old-first))))
      (let ((roots (delete new-first (codex-ide-graph-roots graph))))
        (setf (codex-ide-graph-roots graph)
              (append (seq-take roots root-position)
                      (list new-first)
                      (seq-drop roots root-position)))))
    records))

(defun codex-ide-graph--common-turn-prefix (source-turn-ids turn-ids)
  "Return the length of the common prefix of SOURCE-TURN-IDS and TURN-IDS."
  (let ((count 0))
    (while (and source-turn-ids turn-ids
                (equal (car source-turn-ids) (car turn-ids)))
      (setq count (1+ count)
            source-turn-ids (cdr source-turn-ids)
            turn-ids (cdr turn-ids)))
    count))

(defun codex-ide-graph--fork-split (graph source-id turns fork-turn-id)
  "Return (FORK-POINT . OWNED-TURNS) for fork TURNS of SOURCE-ID in GRAPH.
FORK-TURN-ID is the recorded fork point, or nil to infer one from the
longest common prefix of turn ids."
  (let* ((source-turn-ids
          (mapcar #'codex-ide-graph-turn-id
                  (codex-ide-graph-thread-history graph source-id)))
         (turn-ids (mapcar (lambda (turn)
                             (codex-ide-graph--string (alist-get 'id turn)))
                           turns)))
    (if fork-turn-id
        (let ((shared (seq-position source-turn-ids fork-turn-id)))
          (unless shared
            (error "Unknown session graph fork point: %s" fork-turn-id))
          (cons (cons fork-turn-id 'recorded)
                (nthcdr (if (equal (nth shared turn-ids) fork-turn-id)
                            (1+ shared)
                          0)
                        turns)))
      (let ((shared (codex-ide-graph--common-turn-prefix
                     source-turn-ids turn-ids)))
        (if (zerop shared)
            (cons nil turns)
          (cons (cons (nth (1- shared) source-turn-ids) 'inferred)
                (nthcdr shared turns)))))))

(cl-defun codex-ide-graph-add-thread (graph thread &key turns fork-turn-id)
  "Add raw THREAD and its TURNS to GRAPH and return the thread record.
TURNS defaults to THREAD's own turns.  When THREAD is a fork of a thread
already in GRAPH, only the turns after the fork point are added, and the
first of them is joined to the fork point by a `fork' edge.  FORK-TURN-ID
is the recorded fork point; without it the point is inferred.  When THREAD
is a subagent whose parent is in GRAPH, its first node is joined to the
spawning item by a `spawn' edge."
  (let* ((thread-id (or (codex-ide-graph--string (alist-get 'id thread))
                        (error "Session graph thread needs an id")))
         (turns (codex-ide-graph--vector-list
                 (or turns (alist-get 'turns thread))))
         (source-id (codex-ide-graph--string (alist-get 'forkedFromId thread)))
         (split (if (and source-id (codex-ide-graph-thread graph source-id))
                    (codex-ide-graph--fork-split
                     graph source-id turns fork-turn-id)
                  (cons nil turns)))
         (record (codex-ide-graph-thread--make
                  :id thread-id
                  :name (codex-ide-graph--string (alist-get 'name thread))
                  :forked-from source-id
                  :fork-point (car split)
                  :parent (codex-ide-graph--string
                           (alist-get 'parentThreadId thread))
                  :shared-turn-count (- (length turns) (length (cdr split)))
                  :raw (codex-ide-graph--hollow thread 'turns))))
    (when (codex-ide-graph-thread graph thread-id)
      (error "Duplicate session graph thread: %s" thread-id))
    (puthash thread-id record (codex-ide-graph-threads graph))
    (dolist (turn (cdr split))
      (codex-ide-graph-append-turn graph thread-id turn))
    record))

;;; Reconstruction

(defun codex-ide-graph-turn-to-raw (graph turn)
  "Return the raw turn alist that turn record TURN in GRAPH came from."
  (codex-ide-graph--fill
   (codex-ide-graph-turn-raw turn)
   'items
   (mapcar (lambda (node-id)
             (codex-ide-graph-node-raw (codex-ide-graph-node graph node-id)))
           (codex-ide-graph-turn-nodes turn))))

(defun codex-ide-graph-thread-history (graph thread-id)
  "Return the full ordered turn records of THREAD-ID in GRAPH.
For a fork, this starts with the turns shared with its source, which the
source owns."
  (let ((thread (codex-ide-graph--require-thread graph thread-id)))
    (append
     (when (> (codex-ide-graph-thread-shared-turn-count thread) 0)
       (seq-take (codex-ide-graph-thread-history
                  graph (codex-ide-graph-thread-forked-from thread))
                 (codex-ide-graph-thread-shared-turn-count thread)))
     (codex-ide-graph-thread-turns thread))))

(defun codex-ide-graph-to-thread-read (graph thread-id)
  "Return a `thread/read' response for THREAD-ID rebuilt from GRAPH.
Arrays are lists, as in parsed app-server messages."
  (let ((thread (codex-ide-graph--require-thread graph thread-id)))
    `((thread
       . ,(codex-ide-graph--fill
           (codex-ide-graph-thread-raw thread)
           'turns
           (mapcar (lambda (turn) (codex-ide-graph-turn-to-raw graph turn))
                   (codex-ide-graph-thread-history graph thread-id)))))))

(defun codex-ide-graph-from-thread-read (thread-read &optional graph)
  "Return GRAPH with the thread from THREAD-READ added.
THREAD-READ is a `thread/read' response, possibly already merged with
rollout details.  GRAPH defaults to a new graph."
  (let* ((graph (or graph (codex-ide-graph-create)))
         (thread (or (alist-get 'thread thread-read) thread-read))
         (turns (or (alist-get 'turns thread-read)
                    (alist-get 'turns thread))))
    (codex-ide-graph-add-thread graph thread :turns turns)
    graph))

(provide 'codex-ide-session-graph-model)

;;; codex-ide-session-graph-model.el ends here
