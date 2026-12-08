;;; codex-ide-session-graph-lanes-tests.el --- Tests for fork graph lanes -*- lexical-binding: t; -*-

;;; Commentary:

;; Lane layout of a session fork graph: lanes opening below fork points,
;; passing to a fork at a source's last turn, and stopping without shifting.

;;; Code:

(require 'ert)
(require 'codex-ide-session-graph-lanes)

(defun codex-ide-session-graph-lanes-test--turn (id time)
  "Return a raw turn ID without items that started at TIME."
  `((id . ,id) (status . "completed") (startedAt . ,time) (items . [])))

(defun codex-ide-session-graph-lanes-test--graph (&rest threads)
  "Return a graph of THREADS, each (ID SOURCE-ID (TURN-ID TIME)...).
Sources must come before their forks.  A fork lists its shared turns too."
  (let ((graph (codex-ide-graph-create)))
    (dolist (thread threads)
      (codex-ide-graph-add-thread
       graph
       `((id . ,(nth 0 thread))
         ,@(when (nth 1 thread) `((forkedFromId . ,(nth 1 thread))))
         (turns . ,(vconcat
                    (mapcar (lambda (turn)
                              (apply #'codex-ide-session-graph-lanes-test--turn
                                     turn))
                            (nthcdr 2 thread)))))))
    graph))

(defun codex-ide-session-graph-lanes-test--draw (graph thread-ids)
  "Return the lane rows of THREAD-IDS in GRAPH as lines of text."
  (mapcar (lambda (row)
            (or (plist-get row :graph)
                (format "%s%s %s%s"
                        (plist-get row :lanes)
                        (codex-ide-graph-turn-id (plist-get row :turn))
                        (plist-get row :thread)
                        (if (plist-get row :last) " (last)" ""))))
          (codex-ide-graph-lane-rows graph thread-ids)))

(ert-deftest codex-ide-session-graph-lanes-open-below-fork-point ()
  (let ((graph (codex-ide-session-graph-lanes-test--graph
                '("src" nil ("a" 1) ("b" 2) ("c" 4) ("f" 7))
                '("fork" "src" ("a" 1) ("b" 2) ("d" 3) ("e" 5)))))
    (should (equal (codex-ide-session-graph-lanes-test--draw
                    graph '("src" "fork"))
                   '("* a src"
                     "* b src"
                     "|\\"
                     "| * d fork"
                     "* | c src"
                     "| * e fork (last)"
                     "* f src (last)")))))

(ert-deftest codex-ide-session-graph-lanes-pass-to-fork-at-last-turn ()
  ;; A fork of a session's last turn continues its lane, as git continues a
  ;; branch in a straight line.
  (let ((graph (codex-ide-session-graph-lanes-test--graph
                '("src" nil ("a" 1) ("b" 2))
                '("fork" "src" ("a" 1) ("b" 2) ("c" 3)))))
    (should (equal (codex-ide-session-graph-lanes-test--draw
                    graph '("src" "fork"))
                   '("* a src"
                     "* b src (last)"
                     "* c fork (last)")))))

(ert-deftest codex-ide-session-graph-lanes-stop-without-shifting ()
  ;; Lanes that end leave their columns empty: a `/' would read as a merge.
  (let ((graph (codex-ide-session-graph-lanes-test--graph
                '("src" nil ("a" 1) ("b" 2) ("c" 9))
                '("f1" "src" ("a" 1) ("b" 2) ("d" 3) ("e" 6))
                '("f2" "src" ("a" 1) ("b" 2) ("x" 4) ("y" 5))
                '("f3" "src" ("a" 1) ("z" 7)))))
    (should (equal (codex-ide-session-graph-lanes-test--draw
                    graph '("src" "f1" "f2" "f3"))
                   '("* a src"
                     "|\\"
                     "* | b src"
                     ;; Forks of one turn open earliest-first, left to right.
                     "|\\ \\"
                     "|\\ \\ \\"
                     "| * | | d f1"
                     "| | * | x f2"
                     "| | * | y f2 (last)"
                     "| *   | e f1 (last)"
                     "|     * z f3 (last)"
                     "* c src (last)")))))

(ert-deftest codex-ide-session-graph-lanes-outlive-their-source ()
  (let ((graph (codex-ide-session-graph-lanes-test--graph
                '("root" nil ("a" 1) ("b" 2) ("c" 3))
                '("fork" "root" ("a" 1) ("b" 2) ("d" 4)))))
    (should (equal (codex-ide-session-graph-lanes-test--draw
                    graph '("root" "fork"))
                   '("* a root"
                     "* b root"
                     "|\\"
                     "* | c root (last)"
                     "  * d fork (last)")))))

(ert-deftest codex-ide-session-graph-lanes-reuse-free-columns ()
  ;; f1's column is free again when f2 opens, so g stays put.
  (let ((graph (codex-ide-session-graph-lanes-test--graph
                '("src" nil ("a" 1) ("b" 4) ("c" 6))
                '("f1" "src" ("a" 1) ("x" 2))
                '("g" "src" ("a" 1) ("y" 3) ("w" 7))
                '("f2" "src" ("a" 1) ("b" 4) ("z" 5)))))
    (should (equal (codex-ide-session-graph-lanes-test--draw
                    graph '("src" "f1" "g" "f2"))
                   '("* a src"
                     "|\\"
                     "|\\ \\"
                     "| * | x f1 (last)"
                     "|   * y g"
                     "*   | b src"
                     "|\\  |"
                     "| * | z f2 (last)"
                     "*   | c src (last)"
                     "    * w g (last)")))))

(ert-deftest codex-ide-session-graph-lanes-give-unlisted-sources-forks-a-lane ()
  ;; A fork whose fork point is not drawn gets a lane from the start.
  (let ((graph (codex-ide-session-graph-lanes-test--graph
                '("src" nil ("a" 1) ("b" 3))
                '("fork" "src" ("a" 1) ("c" 2)))))
    (should (equal (codex-ide-session-graph-lanes-test--draw graph '("fork"))
                   '("* c fork (last)")))
    (should (equal (codex-ide-session-graph-lanes-test--draw
                    graph '("src" "fork"))
                   '("* a src"
                     "|\\"
                     "| * c fork (last)"
                     "* b src (last)")))))

(ert-deftest codex-ide-session-graph-lanes-end-empty-forks-at-fork-point ()
  ;; A fork without turns of its own ends at its fork point, after the
  ;; turn's owner when the owner ends there too.
  (let* ((graph (codex-ide-session-graph-lanes-test--graph
                 '("src" nil ("a" 1) ("b" 2))
                 '("empty" "src" ("a" 1))
                 '("tip" "src" ("a" 1) ("b" 2))))
         (rows (codex-ide-graph-lane-rows graph '("src" "empty" "tip"))))
    (should (equal (codex-ide-session-graph-lanes-test--draw
                    graph '("src" "empty" "tip"))
                   '("* a src" "* b src (last)")))
    (should (equal (mapcar (lambda (row) (plist-get row :ends)) rows)
                   '(("empty") ("src" "tip"))))))

(ert-deftest codex-ide-session-graph-lanes-mark-body-lanes ()
  (let* ((graph (codex-ide-session-graph-lanes-test--graph
                 '("src" nil ("a" 1) ("b" 3) ("d" 4))
                 '("fork" "src" ("a" 1) ("c" 2))
                 '("tip" "src" ("a" 1) ("b" 3) ("d" 4) ("e" 5))))
         (rows (seq-filter (lambda (row) (plist-get row :turn))
                           (codex-ide-graph-lane-rows
                            graph '("src" "fork" "tip"))))
         (body (lambda (turn-id)
                 (plist-get (seq-find (lambda (row)
                                        (equal (codex-ide-graph-turn-id
                                                (plist-get row :turn))
                                               turn-id))
                                      rows)
                            :body))))
    (should (equal (plist-get (nth 1 rows) :lanes) "| * "))
    (should (equal (plist-get (nth 1 rows) :thread) "fork"))
    ;; A lane passes by under a turn; a fork's lane opens after it...
    (should (equal (funcall body "a") "| "))
    ;; ...but a lane ends at its last turn's `*'...
    (should (equal (funcall body "c") "|   "))
    (should (equal (funcall body "e") "  "))
    ;; ...unless a fork carries it on.
    (should (equal (funcall body "d") "| "))))

(provide 'codex-ide-session-graph-lanes-tests)

;;; codex-ide-session-graph-lanes-tests.el ends here
