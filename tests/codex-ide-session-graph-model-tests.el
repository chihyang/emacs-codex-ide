;;; codex-ide-session-graph-model-tests.el --- Tests for the session graph model -*- lexical-binding: t; -*-

;;; Commentary:

;; Pure session graph model coverage: construction from stored turns,
;; fallback ids, reciprocal adjacency, forks, subagents, and growth at both
;; ends.

;;; Code:

(require 'ert)
(require 'seq)
(require 'json)
(require 'codex-ide-session-graph-model)

(defconst codex-ide-session-graph-model-test--schema-file
  (expand-file-name "fixtures/app-server-thread-schema.json"
                    (file-name-directory
                     (or load-file-name buffer-file-name)))
  "Snapshot of the app-server Thread, Turn, and ThreadItem fields.
Regenerate it with bin/update-thread-schema-fixture.sh.")

(defun codex-ide-session-graph-model-test--schema ()
  "Return the parsed schema snapshot."
  (with-temp-buffer
    (insert-file-contents codex-ide-session-graph-model-test--schema-file)
    (json-parse-buffer :object-type 'alist :array-type 'list)))

(defun codex-ide-session-graph-model-test--full-alist (fields prefix &rest overrides)
  "Return an alist with every one of FIELDS set.
Values are strings built from PREFIX and the field name, except OVERRIDES,
a plist of field symbols and values."
  (mapcar (lambda (field)
            (let ((key (intern field)))
              (cons key
                    (if (plist-member overrides key)
                        (plist-get overrides key)
                      (format "%s-%s" prefix field)))))
          fields))

(defun codex-ide-session-graph-model-test--full-thread-read (schema)
  "Return a `thread/read' response that sets every field in SCHEMA.
It has two turns.  Together they hold one item of every ThreadItem type."
  (let* ((item-types (alist-get 'items schema))
         (half (/ (length item-types) 2))
         (make-items
          (lambda (types)
            (mapcar
             (lambda (entry)
               (let ((type (symbol-name (car entry))))
                 (apply #'codex-ide-session-graph-model-test--full-alist
                        (cdr entry) type
                        `(type ,type id ,(concat "item-" type)
                               status "completed"))))
             types)))
         (make-turn
          (lambda (id items)
            (codex-ide-session-graph-model-test--full-alist
             (alist-get 'turn schema) id
             'id id 'status "completed" 'items items))))
    `((thread
       . ,(codex-ide-session-graph-model-test--full-alist
           (alist-get 'thread schema) "thread"
           'id "t1" 'forkedFromId nil 'parentThreadId nil
           'turns
           (list (funcall make-turn "turn-1"
                          (funcall make-items (seq-take item-types half)))
                 (funcall make-turn "turn-2"
                          (funcall make-items (seq-drop item-types half)))))))))

(defun codex-ide-session-graph-model-test--item (id type &rest fields)
  "Return a raw item alist with ID, TYPE, and FIELDS."
  (append (and id `((id . ,id)))
          `((type . ,type))
          fields))

(defun codex-ide-session-graph-model-test--turn (id &rest items)
  "Return a raw turn alist with ID and ITEMS."
  `((id . ,id) (status . "completed") (items . ,(vconcat items))))

(defun codex-ide-session-graph-model-test--simple-turn (id)
  "Return a raw turn ID with a prompt and a reply."
  (codex-ide-session-graph-model-test--turn
   id
   (codex-ide-session-graph-model-test--item
    (concat id "-u") "userMessage" '(text . "ask"))
   (codex-ide-session-graph-model-test--item
    (concat id "-a") "agentMessage" '(text . "answer"))))

(defun codex-ide-session-graph-model-test--assert-consistent (graph)
  "Assert that adjacency, edges, and roots in GRAPH agree."
  (let ((edge-count 0))
    (maphash
     (lambda (id edge)
       (setq edge-count (1+ edge-count))
       (should (equal id (codex-ide-graph-make-edge-id
                          (codex-ide-graph-edge-from edge)
                          (codex-ide-graph-edge-to edge))))
       (should (member (codex-ide-graph-edge-to edge)
                       (codex-ide-graph-node-outgoing
                        (codex-ide-graph-node
                         graph (codex-ide-graph-edge-from edge)))))
       (should (member (codex-ide-graph-edge-from edge)
                       (codex-ide-graph-node-incoming
                        (codex-ide-graph-node
                         graph (codex-ide-graph-edge-to edge))))))
     (codex-ide-graph-edges graph))
    (let ((neighbor-count 0)
          (roots nil))
      (maphash
       (lambda (id node)
         (let ((incoming (codex-ide-graph-node-incoming node))
               (outgoing (codex-ide-graph-node-outgoing node)))
           (should (equal incoming (seq-uniq incoming)))
           (should (equal outgoing (seq-uniq outgoing)))
           (setq neighbor-count (+ neighbor-count (length outgoing)))
           (dolist (to outgoing)
             (should (codex-ide-graph-edge-between graph id to)))
           (unless incoming
             (push id roots))))
       (codex-ide-graph-nodes graph))
      (should (= neighbor-count edge-count))
      (should (equal (sort (copy-sequence roots) #'string<)
                     (sort (copy-sequence (codex-ide-graph-roots graph))
                           #'string<))))))

;; A function with an accessor's name replaces it, or is replaced by it,
;; depending on the Emacs version and on how the file was compiled.
(ert-deftest codex-ide-graph-node-id-is-the-accessor ()
  (should (equal (codex-ide-graph-make-node-id "t" "i") "t/i"))
  ;; `funcall' of a variable, since a direct call may be inlined.
  (let ((accessor (intern "codex-ide-graph-node-id")))
    (should (equal (funcall accessor (codex-ide-graph-node--make :id "t/i"))
                   "t/i"))))

(ert-deftest codex-ide-session-graph-model-builds-from-thread-read ()
  (let* ((thread-read
          `((thread
             (id . "t1")
             (name . "Fix race")
             (turns
              . [,(codex-ide-session-graph-model-test--turn
                   "turn-a"
                   (codex-ide-session-graph-model-test--item
                    "u1" "userMessage" '(text . "fix it"))
                   (codex-ide-session-graph-model-test--item
                    "c1" "commandExecution" '(status . "completed"))
                   (codex-ide-session-graph-model-test--item
                    "a1" "agentMessage" '(text . "done")))
                 ,(codex-ide-session-graph-model-test--turn
                   "turn-b"
                   (codex-ide-session-graph-model-test--item
                    "u2" "userMessage" '(text . "again")))]))))
         (graph (codex-ide-graph-from-thread-read thread-read))
         (thread (codex-ide-graph-thread graph "t1")))
    (codex-ide-session-graph-model-test--assert-consistent graph)
    (should (equal (codex-ide-graph-thread-name thread) "Fix race"))
    (should (equal (mapcar #'codex-ide-graph-turn-id
                           (codex-ide-graph-thread-turns thread))
                   '("turn-a" "turn-b")))
    (should (equal (codex-ide-graph-thread-node-ids graph "t1")
                   '("t1/u1" "t1/c1" "t1/a1" "t1/u2")))
    (should (equal (codex-ide-graph-roots graph) '("t1/u1")))
    (should (equal (codex-ide-graph-node-outgoing
                    (codex-ide-graph-node graph "t1/a1"))
                   '("t1/u2")))
    (should (eq (codex-ide-graph-edge-type
                 (codex-ide-graph-edge-between graph "t1/a1" "t1/u2"))
                'next))
    (let ((command (codex-ide-graph-node graph "t1/c1")))
      (should (eq (codex-ide-graph-node-type command) 'command))
      (should (eq (codex-ide-graph-node-property command :status) 'completed))
      (should (equal (codex-ide-graph-node-property command :turn-id)
                     "turn-a"))
      (should (equal (codex-ide-graph-node-property command :raw-type)
                     "commandExecution")))
    (should (eq (codex-ide-graph-turn-status
                 (codex-ide-graph-turn graph "t1" "turn-a"))
                'completed))
    ;; Records keep their raw alist but not a second copy of their children.
    (should-not (alist-get 'items (codex-ide-graph-turn-raw
                                   (codex-ide-graph-turn graph "t1" "turn-a"))))
    (should-not (alist-get 'turns (codex-ide-graph-thread-raw thread)))))

(ert-deftest codex-ide-session-graph-model-accepts-top-level-turns ()
  (let ((graph (codex-ide-graph-from-thread-read
                `((thread (id . "t1"))
                  (turns . [,(codex-ide-session-graph-model-test--simple-turn
                              "x")])))))
    (should (equal (codex-ide-graph-thread-node-ids graph "t1")
                   '("t1/x-u" "t1/x-a")))))

(ert-deftest codex-ide-session-graph-model-classifies-item-types ()
  (should (eq (codex-ide-graph-item-type '((type . "fileChange")))
              'file-change))
  (should (eq (codex-ide-graph-item-type '((role . "user")))
              'user-message))
  (should (eq (codex-ide-graph-item-type '((type . "assistant")))
              'assistant-message))
  (should (eq (codex-ide-graph-item-type '((type . "somethingNew")))
              'other))
  (should (eq (codex-ide-graph-item-type nil) 'other)))

(ert-deftest codex-ide-session-graph-model-keeps-unknown-items ()
  (let* ((graph (codex-ide-graph-create))
         (_ (codex-ide-graph-add-thread
             graph
             `((id . "t1")
               (turns
                . [,(codex-ide-session-graph-model-test--turn
                     "x"
                     (codex-ide-session-graph-model-test--item
                      "n1" "brandNewThing" '(payload . 42)))]))))
         (node (codex-ide-graph-node graph "t1/n1")))
    (should (eq (codex-ide-graph-node-type node) 'other))
    (should (equal (codex-ide-graph-node-property node :raw-type)
                   "brandNewThing"))
    (should (equal (alist-get 'payload (codex-ide-graph-node-raw node)) 42))))

(ert-deftest codex-ide-session-graph-model-uses-fallback-ids ()
  (let* ((graph (codex-ide-graph-create))
         (_ (codex-ide-graph-add-thread
             graph
             `((id . "t1")
               (turns
                . [,(codex-ide-session-graph-model-test--turn
                     "x"
                     (codex-ide-session-graph-model-test--item
                      nil "userMessage")
                     (codex-ide-session-graph-model-test--item
                      "dup" "agentMessage")
                     (codex-ide-session-graph-model-test--item
                      "dup" "agentMessage"))
                   ((items . [((type . "userMessage"))]))])))))
    (should (equal (codex-ide-graph-thread-node-ids graph "t1")
                   '("t1/restored-x-item-0" "t1/dup" "t1/restored-x-item-2"
                     "t1/restored-turn-1-item-0")))
    (should (equal (codex-ide-graph-node-property
                    (codex-ide-graph-node graph "t1/restored-x-item-0")
                    :item-id)
                   "restored-x-item-0"))
    ;; Fallback ids name items the same way as the restored transcript.
    (should (equal (codex-ide-graph-node-property
                    (codex-ide-graph-node graph "t1/restored-x-item-0")
                    :item-id)
                   (codex-ide-stored-item-fallback-id "x" 0)))
    ;; The raw item is kept as given, without the fallback id.
    (should-not (alist-get 'id (codex-ide-graph-node-raw
                                (codex-ide-graph-node
                                 graph "t1/restored-x-item-0"))))
    (codex-ide-session-graph-model-test--assert-consistent graph)))

(ert-deftest codex-ide-session-graph-model-skips-empty-turns-in-chain ()
  (let ((graph (codex-ide-graph-create)))
    (codex-ide-graph-add-thread
     graph
     `((id . "t1")
       (turns . [,(codex-ide-session-graph-model-test--simple-turn "a")
                 ((id . "empty") (items . []))
                 ,(codex-ide-session-graph-model-test--simple-turn "b")])))
    (should (codex-ide-graph-edge-between graph "t1/a-a" "t1/b-u"))
    (should (null (codex-ide-graph-turn-nodes
                   (codex-ide-graph-turn graph "t1" "empty"))))
    (should (equal (codex-ide-graph-turn-last-node-id graph "t1" "empty")
                   "t1/a-a"))
    (codex-ide-session-graph-model-test--assert-consistent graph)))

(ert-deftest codex-ide-session-graph-model-adjacency-is-reciprocal ()
  (let ((graph (codex-ide-graph-create)))
    (dolist (id '("a" "b" "c"))
      (codex-ide-graph-add-node graph (codex-ide-graph-node--make :id id)))
    (should (equal (codex-ide-graph-roots graph) '("a" "b" "c")))
    (let ((edge (codex-ide-graph-connect graph "a" "b")))
      (should (eq (codex-ide-graph-connect graph "a" "b") edge)))
    (codex-ide-graph-connect graph "a" "c" :type 'fork)
    (should (equal (codex-ide-graph-roots graph) '("a")))
    (codex-ide-session-graph-model-test--assert-consistent graph)
    (should (equal (codex-ide-graph-node-outgoing
                    (codex-ide-graph-node graph "a"))
                   '("b" "c")))
    (should (codex-ide-graph-disconnect graph "a" "b"))
    (should-not (codex-ide-graph-disconnect graph "a" "b"))
    (should (equal (codex-ide-graph-node-incoming
                    (codex-ide-graph-node graph "b"))
                   nil))
    (should (member "b" (codex-ide-graph-roots graph)))
    (codex-ide-session-graph-model-test--assert-consistent graph)))

(ert-deftest codex-ide-session-graph-model-next-edges-come-first ()
  (let ((graph (codex-ide-graph-create)))
    (dolist (id '("a" "fork" "next"))
      (codex-ide-graph-add-node graph (codex-ide-graph-node--make :id id)))
    (codex-ide-graph-connect graph "a" "fork" :type 'fork)
    (codex-ide-graph-connect graph "a" "next")
    (should (equal (codex-ide-graph-node-outgoing
                    (codex-ide-graph-node graph "a"))
                   '("next" "fork")))))

(ert-deftest codex-ide-session-graph-model-rejects-invalid-changes ()
  (let ((graph (codex-ide-graph-create)))
    (codex-ide-graph-add-node graph (codex-ide-graph-node--make :id "a"))
    (should-error (codex-ide-graph-add-node
                   graph (codex-ide-graph-node--make :id "a")))
    (should-error (codex-ide-graph-connect graph "a" "missing"))
    (should-error (codex-ide-graph-connect graph "a" "a"))
    (should-error (codex-ide-graph-update-node graph "missing"))
    (should-error (codex-ide-graph-add-thread graph '((name . "no id"))))
    (codex-ide-graph-add-thread graph '((id . "t1")))
    (should-error (codex-ide-graph-add-thread graph '((id . "t1"))))
    (should-error (codex-ide-graph-append-item graph "t1" "missing" nil))))

(ert-deftest codex-ide-session-graph-model-updates-nodes ()
  (let ((graph (codex-ide-graph-create)))
    (codex-ide-graph-add-thread graph '((id . "t1")))
    (codex-ide-graph-append-turn graph "t1" '((id . "x") (status . "inProgress")))
    (codex-ide-graph-append-item
     graph "t1" "x" '((id . "c1") (type . "commandExecution")
                      (status . "inProgress")))
    (should (eq (codex-ide-graph-node-property
                 (codex-ide-graph-node graph "t1/c1") :status)
                'running))
    (codex-ide-graph-update-node
     graph "t1/c1"
     :raw '((id . "c1") (type . "commandExecution") (status . "failed"))
     :properties '(:note "retry"))
    (let ((node (codex-ide-graph-node graph "t1/c1")))
      (should (eq (codex-ide-graph-node-property node :status) 'failed))
      (should (equal (codex-ide-graph-node-property node :note) "retry"))
      (should (equal (codex-ide-graph-node-property node :turn-id) "x")))))

(ert-deftest codex-ide-session-graph-model-appends-live-items ()
  (let ((graph (codex-ide-graph-create)))
    (codex-ide-graph-add-thread
     graph
     `((id . "t1")
       (turns . [,(codex-ide-session-graph-model-test--simple-turn "a")])))
    (codex-ide-graph-append-turn graph "t1" '((id . "b")))
    (codex-ide-graph-append-item graph "t1" "b"
                                 '((id . "b-u") (type . "userMessage")))
    (should (codex-ide-graph-edge-between graph "t1/a-a" "t1/b-u"))
    (should-error (codex-ide-graph-append-item
                   graph "t1" "a" '((id . "late") (type . "agentMessage"))))
    (should-error (codex-ide-graph-append-turn graph "t1" '((id . "b"))))
    (should-not (codex-ide-graph-node graph "t1/late"))
    (codex-ide-session-graph-model-test--assert-consistent graph)))

(ert-deftest codex-ide-session-graph-model-prepends-older-turns ()
  (let ((graph (codex-ide-graph-create)))
    (codex-ide-graph-add-thread
     graph
     `((id . "t0")
       (turns . [,(codex-ide-session-graph-model-test--simple-turn "z")])))
    (codex-ide-graph-add-thread
     graph
     `((id . "t1")
       (turns . [,(codex-ide-session-graph-model-test--simple-turn "c")])))
    (codex-ide-graph-prepend-turns
     graph "t1"
     (list (codex-ide-session-graph-model-test--simple-turn "a")
           (codex-ide-session-graph-model-test--simple-turn "b")))
    (should (equal (mapcar #'codex-ide-graph-turn-id
                           (codex-ide-graph-thread-turns
                            (codex-ide-graph-thread graph "t1")))
                   '("a" "b" "c")))
    (should (equal (codex-ide-graph-thread-node-ids graph "t1")
                   '("t1/a-u" "t1/a-a" "t1/b-u" "t1/b-a"
                     "t1/c-u" "t1/c-a")))
    (should (codex-ide-graph-edge-between graph "t1/b-a" "t1/c-u"))
    (should (equal (codex-ide-graph-roots graph) '("t0/z-u" "t1/a-u")))
    (should-error (codex-ide-graph-prepend-turns
                   graph "t1"
                   (list (codex-ide-session-graph-model-test--simple-turn
                          "a"))))
    (codex-ide-session-graph-model-test--assert-consistent graph)))

(ert-deftest codex-ide-session-graph-model-appends-items-to-last-turn ()
  (let ((graph (codex-ide-graph-create)))
    (codex-ide-graph-add-thread
     graph
     `((id . "t")
       (turns . [,(codex-ide-session-graph-model-test--simple-turn "a")
                 ((id . "b") (items . []))])))
    ;; The first item after an empty turn follows the last earlier node.
    (codex-ide-graph-append-item graph "t" "b" '((id . "x") (type . "plan")))
    (codex-ide-graph-append-item graph "t" "b" '((id . "y") (type . "plan")))
    (should (codex-ide-graph-edge-between graph "t/a-a" "t/x"))
    (should (codex-ide-graph-edge-between graph "t/x" "t/y"))
    (should (equal (codex-ide-graph-thread-last-node-id graph "t") "t/y"))
    (should-error (codex-ide-graph-append-item
                   graph "t" "a" '((id . "z") (type . "plan"))))
    (should-error (codex-ide-graph-append-item
                   graph "t" "nope" '((id . "z") (type . "plan"))))
    (should-not (codex-ide-graph-node graph "t/z"))
    (codex-ide-session-graph-model-test--assert-consistent graph)))

(ert-deftest codex-ide-session-graph-model-infers-fork-point ()
  (let ((graph (codex-ide-graph-create)))
    (codex-ide-graph-add-thread
     graph
     `((id . "src")
       (turns . [,(codex-ide-session-graph-model-test--simple-turn "a")
                 ,(codex-ide-session-graph-model-test--simple-turn "b")
                 ,(codex-ide-session-graph-model-test--simple-turn "c")])))
    (let ((fork (codex-ide-graph-add-thread
                 graph
                 `((id . "fork")
                   (forkedFromId . "src")
                   (turns
                    . [,(codex-ide-session-graph-model-test--simple-turn "a")
                       ,(codex-ide-session-graph-model-test--simple-turn "b")
                       ,(codex-ide-session-graph-model-test--simple-turn
                         "d")])))))
      (should (equal (codex-ide-graph-thread-fork-point fork)
                     '("b" . inferred)))
      (should (equal (codex-ide-graph-thread-node-ids graph "fork")
                     '("fork/d-u" "fork/d-a")))
      (should (eq (codex-ide-graph-edge-type
                   (codex-ide-graph-edge-between graph "src/b-a" "fork/d-u"))
                  'fork))
      (should (equal (codex-ide-graph-node-outgoing
                      (codex-ide-graph-node graph "src/b-a"))
                     '("src/c-u" "fork/d-u")))
      (should (equal (codex-ide-graph-roots graph) '("src/a-u")))
      (codex-ide-session-graph-model-test--assert-consistent graph))))

(ert-deftest codex-ide-session-graph-model-uses-recorded-fork-point ()
  (let ((graph (codex-ide-graph-create)))
    (codex-ide-graph-add-thread
     graph
     `((id . "src")
       (turns . [,(codex-ide-session-graph-model-test--simple-turn "a")
                 ,(codex-ide-session-graph-model-test--simple-turn "b")])))
    ;; Fork turns with renamed ids: the recorded point still applies, and
    ;; turns are kept when the fork does not repeat the shared prefix.
    (let ((fork (codex-ide-graph-add-thread
                 graph
                 `((id . "fork")
                   (forkedFromId . "src")
                   (turns
                    . [,(codex-ide-session-graph-model-test--simple-turn
                         "new")]))
                 :fork-turn-id "a")))
      (should (equal (codex-ide-graph-thread-fork-point fork)
                     '("a" . recorded)))
      (should (codex-ide-graph-edge-between graph "src/a-a" "fork/new-u")))
    (should-error (codex-ide-graph-add-thread
                   graph '((id . "bad") (forkedFromId . "src"))
                   :fork-turn-id "missing"))))

(ert-deftest codex-ide-session-graph-model-fork-without-new-turns ()
  (let ((graph (codex-ide-graph-create)))
    (codex-ide-graph-add-thread
     graph
     `((id . "src")
       (turns . [,(codex-ide-session-graph-model-test--simple-turn "a")])))
    (codex-ide-graph-add-thread
     graph
     `((id . "fork")
       (forkedFromId . "src")
       (turns . [,(codex-ide-session-graph-model-test--simple-turn "a")])))
    (should-not (codex-ide-graph-thread-node-ids graph "fork"))
    (codex-ide-graph-append-turn
     graph "fork" (codex-ide-session-graph-model-test--simple-turn "b"))
    (should (eq (codex-ide-graph-edge-type
                 (codex-ide-graph-edge-between graph "src/a-a" "fork/b-u"))
                'fork))
    (codex-ide-session-graph-model-test--assert-consistent graph)))

(ert-deftest codex-ide-session-graph-model-unknown-fork-source-is-a-root ()
  (let* ((graph (codex-ide-graph-from-thread-read
                 `((thread
                    (id . "fork")
                    (forkedFromId . "elsewhere")
                    (turns
                     . [,(codex-ide-session-graph-model-test--simple-turn
                          "a")])))))
         (thread (codex-ide-graph-thread graph "fork")))
    (should (equal (codex-ide-graph-thread-forked-from thread) "elsewhere"))
    (should-not (codex-ide-graph-thread-fork-point thread))
    (should (equal (codex-ide-graph-roots graph) '("fork/a-u")))))

(ert-deftest codex-ide-session-graph-model-links-subagents ()
  (let ((graph (codex-ide-graph-create)))
    (codex-ide-graph-add-thread
     graph
     `((id . "parent")
       (turns
        . [,(codex-ide-session-graph-model-test--turn
             "a"
             (codex-ide-session-graph-model-test--item
              "u" "userMessage")
             (codex-ide-session-graph-model-test--item
              "spawn" "collabAgentToolCall"
              '(receiverThreadIds . ["child"]))
             (codex-ide-session-graph-model-test--item
              "r" "agentMessage"))])))
    (let ((child (codex-ide-graph-add-thread
                  graph
                  `((id . "child")
                    (parentThreadId . "parent")
                    (turns
                     . [,(codex-ide-session-graph-model-test--simple-turn
                          "k")])))))
      (should (equal (codex-ide-graph-thread-parent child) "parent")))
    (should (eq (codex-ide-graph-edge-type
                 (codex-ide-graph-edge-between graph "parent/spawn"
                                               "child/k-u"))
                'spawn))
    (should (equal (codex-ide-graph-node-outgoing
                    (codex-ide-graph-node graph "parent/spawn"))
                   '("parent/r" "child/k-u")))
    (should (equal (codex-ide-graph-roots graph) '("parent/u")))
    (codex-ide-session-graph-model-test--assert-consistent graph)))

(ert-deftest codex-ide-session-graph-model-classifies-every-schema-item-type ()
  ;; A failure here means the app-server protocol has an item type the model
  ;; does not know yet: add it to `codex-ide-item-kinds'.
  (let ((unknown nil))
    (dolist (entry (alist-get 'items (codex-ide-session-graph-model-test--schema)))
      (let ((type (symbol-name (car entry))))
        (when (eq (codex-ide-graph-item-type `((type . ,type))) 'other)
          (push type unknown))))
    (should-not unknown)))

(ert-deftest codex-ide-session-graph-model-schema-names-fields-the-model-reads ()
  ;; The model reads these protocol fields by name; a rename in the protocol
  ;; must fail here rather than silently produce an empty graph.
  (let ((schema (codex-ide-session-graph-model-test--schema)))
    (dolist (field '("id" "name" "forkedFromId" "parentThreadId" "turns"))
      (should (member field (alist-get 'thread schema))))
    (dolist (field '("id" "status" "items"))
      (should (member field (alist-get 'turn schema))))
    (dolist (entry (alist-get 'items schema))
      (should (member "id" (cdr entry)))
      (should (member "type" (cdr entry))))
    (should (member "receiverThreadIds"
                    (alist-get 'collabAgentToolCall
                               (alist-get 'items schema))))))

(ert-deftest codex-ide-session-graph-model-round-trips-every-schema-field ()
  (let* ((thread-read (codex-ide-session-graph-model-test--full-thread-read
                       (codex-ide-session-graph-model-test--schema)))
         (graph (codex-ide-graph-from-thread-read thread-read)))
    (should (equal (codex-ide-graph-to-thread-read graph "t1") thread-read))
    (codex-ide-session-graph-model-test--assert-consistent graph)))

(ert-deftest codex-ide-session-graph-model-round-trips-rewritten-ids ()
  ;; Missing ids, repeated ids, a turn without an id, and an empty turn all
  ;; make the model invent ids; the rebuilt history must still match.
  (let* ((thread-read
          `((thread
             (id . "t1")
             (name . "edge cases")
             (turns
              ((id . "x")
               (items ((type . "userMessage") (text . "no id"))
                      ((id . "dup") (type . "agentMessage"))
                      ((id . "dup") (type . "agentMessage"))))
              ((id . "empty") (items))
              ((items ((type . "userMessage"))))))))
         (graph (codex-ide-graph-from-thread-read thread-read)))
    (should (equal (codex-ide-graph-to-thread-read graph "t1") thread-read))))

(ert-deftest codex-ide-session-graph-model-round-trips-prepended-turns ()
  (let* ((turns (mapcar (lambda (id)
                          `((id . ,id)
                            (status . "completed")
                            (items ((id . ,(concat id "-u"))
                                    (type . "userMessage")))))
                        '("a" "b" "c")))
         (graph (codex-ide-graph-from-thread-read
                 `((thread (id . "t1") (turns . ,(last turns)))))))
    (codex-ide-graph-prepend-turns graph "t1" (butlast turns))
    (should (equal (codex-ide-graph-to-thread-read graph "t1")
                   `((thread (id . "t1") (turns . ,turns)))))))

(ert-deftest codex-ide-session-graph-model-round-trips-forks ()
  (let* ((turn (lambda (id)
                 `((id . ,id)
                   (items ((id . ,(concat id "-u")) (type . "userMessage"))))))
         (source `((thread (id . "src") (forkedFromId)
                           (turns . ,(mapcar turn '("a" "b" "c"))))))
         (fork `((thread (id . "fork") (forkedFromId . "src")
                         (turns . ,(mapcar turn '("a" "b" "d"))))))
         (nested `((thread (id . "nested") (forkedFromId . "fork")
                           (turns . ,(mapcar turn '("a" "b" "d" "e"))))))
         (graph (codex-ide-graph-from-thread-read source)))
    (codex-ide-graph-from-thread-read fork graph)
    (codex-ide-graph-from-thread-read nested graph)
    ;; Each thread owns only its new turns ...
    (should (equal (codex-ide-graph-thread-node-ids graph "fork")
                   '("fork/d-u")))
    (should (equal (codex-ide-graph-thread-node-ids graph "nested")
                   '("nested/e-u")))
    (should (codex-ide-graph-edge-between graph "fork/d-u" "nested/e-u"))
    ;; A fork point inside the shared prefix attaches to the owner's node.
    (codex-ide-graph-from-thread-read
     `((thread (id . "early") (forkedFromId . "fork")
               (turns . ,(mapcar turn '("a" "x")))))
     graph)
    (should (equal (codex-ide-graph-thread-fork-point
                    (codex-ide-graph-thread graph "early"))
                   '("a" . inferred)))
    (should (codex-ide-graph-edge-between graph "src/a-u" "early/x-u"))
    (codex-ide-session-graph-model-test--assert-consistent graph)
    ;; ... yet every thread's full history is rebuilt exactly.
    (should (equal (codex-ide-graph-to-thread-read graph "src") source))
    (should (equal (codex-ide-graph-to-thread-read graph "fork") fork))
    (should (equal (codex-ide-graph-to-thread-read graph "nested") nested))))

(provide 'codex-ide-session-graph-model-tests)

;;; codex-ide-session-graph-model-tests.el ends here
