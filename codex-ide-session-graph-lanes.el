;;; codex-ide-session-graph-lanes.el --- Lane layout of a session fork graph -*- lexical-binding: t; -*-

;;; Commentary:

;; Lay out the turns of several threads of a session graph as lanes, the
;; way `git log --graph' draws branches, with Magit's ASCII alphabet: `*' for
;; a turn, `|' for a lane, and `\' where a lane opens.  Unlike a Magit log,
;; time runs downward: the oldest turn comes first, and a fork's lane opens
;; just below its fork point.  A lane that ends just stops, leaving its
;; column empty; lanes never shift left, since a `/' read downward looks
;; like a merge, which sessions never do.
;;
;; The layout is pure: it reads the graph and returns rows, and never touches
;; buffers.  It depends only on `codex-ide-session-graph-model.el'.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-session-graph-model)

(defun codex-ide-graph-lanes--time (turn)
  "Return when TURN started, in seconds, or nil when it is not known."
  (let* ((raw (codex-ide-graph-turn-raw turn))
         (time (or (alist-get 'startedAt raw) (alist-get 'completedAt raw))))
    (when (numberp time)
      ;; App-server timestamps are in seconds or milliseconds.
      (if (> time 100000000000) (/ time 1000.0) time))))

(defun codex-ide-graph-lanes--earlier-p (left right)
  "Return non-nil when turn LEFT starts before turn RIGHT.
A turn without a time sorts after every turn with one."
  (let ((left-time (codex-ide-graph-lanes--time left))
        (right-time (codex-ide-graph-lanes--time right)))
    (and left-time (or (null right-time) (< left-time right-time)))))

(defun codex-ide-graph-lanes--lane (column)
  "Return how lane COLUMN passes by: `|' for a thread, blank when free."
  (if column "| " "  "))

(defun codex-ide-graph-lanes-prefix (columns &optional marked)
  "Return the lane prefix for COLUMNS, `*' on the MARKED thread's lane.
COLUMNS are thread ids, one lane each, or nil for a free column; every
other lane shows `|'."
  (mapconcat (lambda (column)
               (if (and column (equal column marked))
                   "* "
                 (codex-ide-graph-lanes--lane column)))
             columns ""))

(defun codex-ide-graph-lanes--open (columns index fork)
  "Open a lane for FORK right of lane INDEX among COLUMNS.
Return (COLUMNS . LINE), the new columns and the line that draws the
opening.  FORK takes the free column right of INDEX when there is one;
otherwise the lanes up to the nearest free column shift one place right,
drawn with `\\', and lanes past it stay put."
  (let* ((next (1+ index))
         (hole (seq-position (nthcdr next columns) nil))
         (hole (and hole (+ next hole)))
         (i -1)
         (line (mapconcat
                (lambda (column)
                  (setq i (1+ i))
                  (cond ((= i index) "|\\")
                        ((and (> i index) (not (eql hole next))
                              (or (null hole) (< i hole)))
                         " \\")
                        (t (codex-ide-graph-lanes--lane column))))
                columns "")))
    (cons (if (eql hole next)
              (append (seq-take columns next) (list fork)
                      (nthcdr (1+ next) columns))
            (append (seq-take columns next) (list fork)
                    (if hole
                        (append (seq-subseq columns next hole)
                                (nthcdr (1+ hole) columns))
                      (nthcdr next columns))))
          (string-trim-right line))))

(defun codex-ide-graph-lanes--trim (columns)
  "Return COLUMNS without free columns at the end."
  (let ((reversed (reverse columns)))
    (while (and reversed (null (car reversed)))
      (setq reversed (cdr reversed)))
    (nreverse reversed)))

(defun codex-ide-graph-lane-rows (graph thread-ids)
  "Return the rows that draw THREAD-IDS of GRAPH as lanes, oldest first.
Each thread's own turns run down one lane.  A fork's lane opens just below
the turn it was forked at and ends at its last turn.  When a thread's last
turn is a fork point, its lane passes to the first fork from it, as git
continues a branch in a straight line.  A thread whose fork point is not
among THREAD-IDS gets a lane from the start, as do threads that are not
forks.  A fork without turns of its own gets no lane; like two git
branches on one commit, it ends at its fork point.

A row is a plist.  A turn row has `:turn', the turn record, `:thread', the
id of the thread that owns it, `:lanes', its lane prefix with `*' on its
own lane, `:body', the prefix for lines under the turn, with `|' on every
lane that goes on below the turn, `:last', non-nil on the thread's last turn, and `:ends', the ids of
the threads whose history ends at the turn, its owner first.  A line that
only draws lanes opening or shifting has `:graph', its text."
  (let* ((remaining (make-hash-table :test #'equal))
         (forks-at (make-hash-table :test #'equal))
         (empty-at (make-hash-table :test #'equal))
         (owned (make-hash-table :test #'equal))
         columns rows candidates)
    (dolist (thread-id thread-ids)
      (dolist (turn (codex-ide-graph-thread-turns
                     (codex-ide-graph-thread graph thread-id)))
        (puthash (codex-ide-graph-turn-id turn) t owned)))
    (dolist (thread-id thread-ids)
      (let* ((thread (codex-ide-graph-thread graph thread-id))
             (turns (codex-ide-graph-thread-turns thread))
             (point (car (codex-ide-graph-thread-fork-point thread))))
        (cond
         ((and turns point (gethash point owned))
          (puthash thread-id turns remaining)
          (puthash point (append (gethash point forks-at) (list thread-id))
                   forks-at))
         (turns
          (puthash thread-id turns remaining)
          (setq columns (append columns (list thread-id))))
         ((and point (gethash point owned))
          (puthash point (append (gethash point empty-at) (list thread-id))
                   empty-at)))))
    ;; Forks from one turn open in the order their first turns started.
    (maphash (lambda (point forks)
               (puthash point
                        (sort forks
                              (lambda (left right)
                                (codex-ide-graph-lanes--earlier-p
                                 (car (gethash left remaining))
                                 (car (gethash right remaining)))))
                        forks-at))
             forks-at)
    (while (setq candidates (seq-filter (lambda (column)
                                          (and column
                                               (gethash column remaining)))
                                        columns))
      (let* ((thread-id
              (seq-reduce (lambda (best column)
                            (if (codex-ide-graph-lanes--earlier-p
                                 (car (gethash column remaining))
                                 (car (gethash best remaining)))
                                column
                              best))
                          (cdr candidates) (car candidates)))
             (turns (gethash thread-id remaining))
             (turn (car turns))
             (last (null (cdr turns)))
             (forks (gethash (codex-ide-graph-turn-id turn) forks-at))
             (index (seq-position columns thread-id)))
        (push (list :turn turn
                    :thread thread-id
                    :lanes (codex-ide-graph-lanes-prefix columns thread-id)
                    ;; A lane ends at its last turn's `*', unless a fork
                    ;; carries it on.
                    :body (codex-ide-graph-lanes-prefix
                           (if (and last (not forks))
                               (append (seq-take columns index) (list nil)
                                       (nthcdr (1+ index) columns))
                             columns))
                    :last last
                    :ends (append (when last (list thread-id))
                                  (gethash (codex-ide-graph-turn-id turn)
                                           empty-at)))
              rows)
        (if (cdr turns)
            (puthash thread-id (cdr turns) remaining)
          (remhash thread-id remaining)
          (setf (nth index columns) (and forks (pop forks)))
          (setq columns (codex-ide-graph-lanes--trim columns)))
        ;; Open the later forks first, so the earliest ends up next to its
        ;; source.
        (dolist (fork (reverse forks))
          (let ((opened (codex-ide-graph-lanes--open columns index fork)))
            (setq columns (car opened))
            (push (list :graph (cdr opened)) rows)))))
    (nreverse rows)))

(provide 'codex-ide-session-graph-lanes)

;;; codex-ide-session-graph-lanes.el ends here
