;;; codex-ide-session-log-tests.el --- Tests for the session log buffer -*- lexical-binding: t; -*-

;;; Commentary:

;; Session log rendering, folding, navigation, entry display, transcript
;; visits, and refresh.  Protocol access is stubbed; no app-server runs.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'codex-ide)
(require 'codex-ide-agents)
(require 'codex-ide-test-fixtures)

(defun codex-ide-session-log-test--thread-read ()
  "Return a stored thread with two turns."
  '((thread
     (id . "t1")
     (name . "Fix the refresh race")
     (turns
      ((id . "turn-1")
       (status . "completed")
       (startedAt . 1700000000)
       (durationMs . 41000)
       (items
        ((id . "u1") (type . "userMessage")
         (content ((type . "text") (text . "Fix the refresh race"))))
        ((id . "c1") (type . "commandExecution") (status . "completed")
         (command . "make test") (aggregatedOutput . "all passed\n"))
        ((id . "f1") (type . "fileChange") (status . "completed")
         (changes ((path . "a.el") (kind (type . "update"))
                   (diff . "@@ -1 +1 @@\n-old\n+new\n"))))
        ((id . "a1") (type . "agentMessage")
         (text . "Fixed the race.\nAdded a test."))))
      ((id . "turn-2")
       (status . "failed")
       (items
        ((id . "u2") (type . "userMessage") (text . "Run the full suite"))
        ((id . "c2") (type . "commandExecution") (status . "failed")
         (command . "make all"))))))))

(defun codex-ide-session-log-test--graph ()
  "Return the session graph for the test thread."
  (codex-ide-graph-from-thread-read (codex-ide-session-log-test--thread-read)))

(defmacro codex-ide-session-log-test--with-log (&rest body)
  "Run BODY in a session log buffer showing the test thread."
  (declare (indent 0) (debug t))
  `(let ((buffer nil)
         ;; Most tests exercise folding, so turns start collapsed here.
         (codex-ide-session-log-expand-turns nil))
     (unwind-protect
         (save-window-excursion
           (setq buffer (codex-ide-session-log-show-thread
                         "t1" default-directory
                         (codex-ide-session-log-test--graph)))
           (with-current-buffer buffer
             ,@body))
       (when (buffer-live-p buffer)
         (kill-buffer buffer))
       (when-let* ((detail (get-buffer
                            codex-ide-session-log--detail-buffer-name)))
         (kill-buffer detail)))))

(defun codex-ide-session-log-test--goto (text)
  "Move point to the start of the line containing TEXT."
  (goto-char (point-min))
  (search-forward text)
  (beginning-of-line))

(defun codex-ide-session-log-test--line-visible-p (text)
  "Return non-nil when the line containing TEXT is visible."
  (save-excursion
    (codex-ide-session-log-test--goto text)
    (not (invisible-p (point)))))

(ert-deftest codex-ide-session-log-summarizes-items ()
  (let ((graph (codex-ide-graph-create)))
    (codex-ide-graph-add-thread
     graph
     '((id . "t")
       (turns
        ((id . "x")
         (items
          ((id . "c") (type . "commandExecution") (command "git" "status"))
          ((id . "f") (type . "fileChange")
           (changes ((path . "a.el")) ((path . "b.el"))))
          ((id . "m") (type . "mcpToolCall") (server . "emacs") (tool . "eval"))
          ((id . "n") (type . "somethingNew")))))))
    (cl-flet ((summary (id)
                (codex-ide-session-log-item-summary
                 (codex-ide-graph-node graph (concat "t/" id)))))
      (should (equal (summary "c") "git status"))
      (should (equal (summary "f") "a.el b.el"))
      (should (equal (summary "m") "emacs.eval"))
      (should (equal (summary "n") "somethingNew"))
      (should (equal (codex-ide-session-log-type-character
                      (codex-ide-graph-node graph "t/c"))
                     "$"))
      (should (equal (codex-ide-session-log-type-character
                      (codex-ide-graph-node graph "t/n"))
                     ".")))))

(ert-deftest codex-ide-session-log-strips-emacs-context-from-prompts ()
  (let* ((prompt (concat codex-ide--prompt-context-open-tag "\n"
                         "Buffer: foo.el\nPoint: 42\n"
                         codex-ide--prompt-context-close-tag "\n\n"
                         "Rename the helper"))
         (graph (codex-ide-graph-from-thread-read
                 `((thread (id . "t")
                           (turns ((id . "x")
                                   (items ((id . "u")
                                           (type . "userMessage")
                                           (text . ,prompt)))))))))
         (node (codex-ide-graph-node graph "t/u")))
    (should (equal (codex-ide-session-log-item-summary node)
                   "Rename the helper"))
    (should (equal (codex-ide-session-log--detail-text node)
                   "Rename the helper"))
    ;; The model keeps the prompt exactly as Codex stored it.
    (should (equal (alist-get 'text (codex-ide-graph-node-raw node)) prompt))))

(ert-deftest codex-ide-session-log-cleans-real-thread-text ()
  (let* ((context (concat codex-ide--session-context-open-tag "\nYou are in Emacs.\n"
                          codex-ide--session-context-close-tag "\n"))
         (graph (codex-ide-graph-from-thread-read
                 `((thread
                    (id . "t")
                    (preview . ,(concat context "Plan the work"))
                    (turns
                     ((id . "x")
                      (items
                       ((id . "u") (type . "userMessage") (text . "go"))
                       ((id . "r1") (type . "reasoning") (summary) (content))
                       ((id . "r2") (type . "reasoning")
                        (summary "Checking the tests"))
                       ((id . "c") (type . "commandExecution")
                        (command . "/bin/bash -lc \"rg -n foo\""))
                       ((id . "a") (type . "agentMessage") (text . "Done.")))))))))
         (buffer (save-window-excursion
                   (codex-ide-session-log-show-thread
                    "t" default-directory graph))))
    (unwind-protect
        (with-current-buffer buffer
          (goto-char (point-min))
          ;; The header drops the Emacs context block from the preview.
          (should (looking-at "Plan the work$"))
          ;; Shell wrappers are removed, as in the transcript.
          (should (search-forward "|-$ rg -n foo" nil t))
          ;; Reasoning with a summary is listed; empty reasoning is not.
          (should (save-excursion (goto-char (point-min))
                                  (search-forward "|-~ Checking the tests" nil t)))
          (should-not (text-property-any (point-min) (point-max)
                                         'codex-ide-session-log-node "t/r1"))
          ;; The graph still has it.
          (should (codex-ide-graph-node graph "t/r1")))
      (kill-buffer buffer))))

(ert-deftest codex-ide-session-log-describes-line-at-point ()
  (progn
    (codex-ide-session-log-test--with-log
      ;; Eldoc and the mouse show the same description.
      (should eldoc-mode)
      (should (memq #'codex-ide-session-log--eldoc
                    eldoc-documentation-functions))
      (cl-flet ((describe (text)
                  (codex-ide-session-log-test--goto text)
                  (codex-ide-session-log-describe-line)))
        (should (equal (describe "> Fix the refresh race")
                       "> prompt (turn) · completed · 3 items · took 41.0s"))
        (should (equal (describe "|-$ make test")
                       "$ shell command (commandExecution) · completed"))
        (should (equal (describe "|-+ ")
                       "+ file change (fileChange) · completed · 1 file"))
        (should (equal (describe "`-< Fixed the race")
                       "< final reply (agentMessage)"))
        (should (equal (describe "`-$ make all")
                       "$ shell command (commandExecution) · failed"))
        (codex-ide-session-log-test--goto "|-$ make test")
        (let ((help (get-text-property (point) 'help-echo)))
          (should (functionp help))
          (should (equal (funcall help (selected-window) nil (point))
                         (codex-ide-session-log-describe-line))))
        ;; The header has no description.
        (goto-char (point-min))
        (should-not (codex-ide-session-log-describe-line))))))

(ert-deftest codex-ide-session-log-forks-before-turn ()
  (let (forked opened started seeded prompt (answer t))
    (cl-letf (((symbol-function 'y-or-n-p)
               (lambda (text) (setq prompt text) answer))
              ((symbol-function 'codex-ide-session-log--request-session)
               (lambda (thread-id _directory)
                 (should (equal thread-id "t1"))
                 'query-session))
              ((symbol-function 'codex-ide--fork-thread-id)
               (lambda (session thread-id &rest keys)
                 (setq forked (list session thread-id
                                    (plist-get keys :last-turn-id)))
                 "forked-thread"))
              ((symbol-function 'codex-ide--show-or-resume-thread)
               (lambda (thread-id directory)
                 (setq opened (list thread-id directory))
                 'forked-session))
              ((symbol-function 'codex-ide--start-session)
               (lambda (mode)
                 (setq started (list mode default-directory))
                 'new-session))
              ((symbol-function 'codex-ide-session-log--seed-prompt)
               (lambda (session text) (setq seeded (list session text)))))
      (codex-ide-session-log-test--with-log
        ;; From an item line of the second turn, the fork keeps the first
        ;; turn, and the second turn's prompt waits in the input.
        (codex-ide-session-log-test--goto "`-$ make all")
        (should (eq (codex-ide-session-log-fork) 'forked-session))
        (should (string-match-p "Fork before turn \"Run the full suite\""
                                prompt))
        (should (equal forked '(query-session "t1" "turn-1")))
        (should (equal opened (list "forked-thread" default-directory)))
        (should (equal seeded '(forked-session "Run the full suite")))
        ;; Before the first turn there is nothing to keep: a new session
        ;; starts in the same directory with the prompt seeded.
        (setq forked nil)
        (codex-ide-session-log-test--goto "> Fix the refresh race")
        (should (eq (codex-ide-session-log-fork) 'new-session))
        (should-not forked)
        (should (equal started (list 'new default-directory)))
        (should (equal seeded '(new-session "Fix the refresh race")))
        ;; Declining does nothing.
        (setq seeded nil answer nil)
        (should-not (codex-ide-session-log-fork))
        (should-not seeded)
        (should (eq (key-binding (kbd "f")) #'codex-ide-session-log-fork))))))

(ert-deftest codex-ide-session-log-seeds-prompt-for-editing ()
  (let ((project-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture
     project-dir
     (codex-ide-test-with-fake-processes
      (let ((session (codex-ide--create-process-session)))
        (setf (codex-ide-session-status session) "idle")
        (codex-ide-session-log--seed-prompt session "Run the full suite")
        (should (equal (codex-ide--current-input session) "Run the full suite"))
        (with-current-buffer (codex-ide-session-buffer session)
          (should (= (point) (codex-ide--input-end-position session)))))))))

(ert-deftest codex-ide-session-log-copies-entry-at-point ()
  (let ((kill-ring nil))
    (codex-ide-session-log-test--with-log
      (cl-flet ((copy-at (text &optional id)
                  (codex-ide-session-log-test--goto text)
                  (codex-ide-session-log-copy id)
                  (current-kill 0)))
        ;; A turn line copies its prompt; items copy their content in full.
        (should (equal (copy-at "> Fix the refresh race") "Fix the refresh race"))
        (should (equal (copy-at "|-$ make test") "make test"))
        (should (equal (copy-at "|-+ a.el") "a.el"))
        (should (equal (copy-at "`-< Fixed the race")
                       "Fixed the race.\nAdded a test."))
        ;; A prefix argument copies the full Codex id.
        (should (equal (copy-at "|-$ make test" '(4)) "c1"))
        (should (equal (copy-at "> Run the full suite" '(4)) "turn-2"))
        ;; An active region is copied as is.
        (let ((transient-mark-mode t))
          (codex-ide-session-log-test--goto "> Run the full suite")
          (set-mark (point))
          (forward-char 7)
          (activate-mark)
          (codex-ide-session-log-copy)
          (should (equal (current-kill 0)
                         (buffer-substring-no-properties (mark) (point))))
          (deactivate-mark))
        ;; Entries without content and the header have nothing to copy.
        (cl-letf (((symbol-function 'codex-ide-session-log--item-text)
                   (lambda (_node) nil)))
          (codex-ide-session-log-test--goto "|-$ make test")
          (should-error (codex-ide-session-log-copy) :type 'user-error))
        (goto-char (point-min))
        (should-error (codex-ide-session-log-copy) :type 'user-error)
        (should (eq (key-binding (kbd "w")) #'codex-ide-session-log-copy))))))

(ert-deftest codex-ide-session-log-formats-durations ()
  (should (equal (codex-ide-session-log--duration 2300) "2.3s"))
  (should (equal (codex-ide-session-log--duration 77000) "1m 17s"))
  (should (equal (codex-ide-session-log--duration 3780000) "1h 3m"))
  (should-not (codex-ide-session-log--duration nil)))

(ert-deftest codex-ide-session-log-reply-is-the-last-codex-message ()
  (let* ((with-reply
          '((id . "x")
            (items
             ((id . "u") (type . "userMessage") (text . "go"))
             ((id . "m1") (type . "agentMessage") (text . "Looking."))
             ((id . "c") (type . "commandExecution") (command . "ls"))
             ((id . "m2") (type . "agentMessage") (text . "Done.")))))
         (without-reply
          '((id . "y")
            (items ((id . "u2") (type . "userMessage")))))
         (graph (codex-ide-graph-from-thread-read
                 `((thread (id . "t")
                           (turns ,with-reply ,without-reply)))))
         (turns (codex-ide-graph-thread-history graph "t")))
    (should (equal (codex-ide-graph-node-id
                    (codex-ide-session-log--reply-node graph (car turns)))
                   "t/m2"))
    (should-not (codex-ide-session-log--reply-node graph (cadr turns)))))

(ert-deftest codex-ide-session-log-shortens-ids-to-their-tail ()
  ;; UUIDv7 ids share their leading timestamp, so the tail is kept.
  (should (equal (codex-ide-session-log-short-id
                  "01a23811-fe17-7be2-9077-772f2aae5277")
                 "aae5277"))
  (should (equal (codex-ide-session-log-short-id
                  "call_04b2009e9fb34d568f5ffba066f5f30b")
                 "6f5f30b"))
  (should (equal (codex-ide-session-log-short-id "c1") "c1"))
  (should (equal (codex-ide-session-log-short-id nil) "")))

(ert-deftest codex-ide-session-log-formats-ages ()
  (let ((now 1700000000))
    (should (equal (codex-ide-session-log-age now now) "0 seconds"))
    (should (equal (codex-ide-session-log-age (- now 1) now) "1 second"))
    (should (equal (codex-ide-session-log-age (- now 125) now) "2 minutes"))
    (should (equal (codex-ide-session-log-age (- now (* 3 86400)) now)
                   "3 days"))
    (should (equal (codex-ide-session-log-age (- now (* 400 86400)) now)
                   "1 year"))
    ;; Milliseconds are accepted too.
    (should (equal (codex-ide-session-log-age (* 1000 (- now 3600)) now)
                   "1 hour"))
    (should-not (codex-ide-session-log-age nil now))))

(ert-deftest codex-ide-session-log-formats-fixed-columns ()
  (let ((short (codex-ide-session-log-format-line
                :id "abc" :type ">" :message "hi" :time "3 days" :width 20))
        (long (codex-ide-session-log-format-line
               :id "0123456789" :type "$" :message (make-string 50 ?x)
               :time "59 minutes" :branch "|-" :width 20)))
    (should (= (string-width short) (string-width long)))
    (should (= (string-width short) (+ 7 1 1 1 20 1 10)))
    (should (string-prefix-p "abc     > hi" short))
    (should (string-suffix-p "    3 days" short))
    (should (string-prefix-p "3456789 |-$ xxx" long))
    (should (string-match-p "x\\.\\.\\. 59 minutes\\'" long))))

(ert-deftest codex-ide-session-log-renders-collapsed-turns ()
  (codex-ide-session-log-test--with-log
    (should (derived-mode-p 'codex-ide-session-log-mode))
    (should buffer-read-only)
    (goto-char (point-min))
    (should (looking-at "Fix the refresh race"))
    (should (search-forward "2 turns" nil t))
    ;; A turn is one line: short id, ">", its prompt, and its age.
    (codex-ide-session-log-test--goto "> Fix the refresh race")
    (should (looking-at "turn1   > Fix the refresh race +[0-9]+ years?$"))
    (should (eq (get-text-property (+ (point) 8) 'face)
                'codex-ide-session-log-prompt))
    (codex-ide-session-log-test--goto "> Run the full suite")
    (should (looking-at "turn2   > Run the full suite +$"))
    ;; A failed turn marks its type column.
    (should (eq (get-text-property (+ (point) 8) 'face)
                'codex-ide-session-log-failure))
    ;; Every line has the same width.
    (should (= (- (line-end-position) (line-beginning-position))
               (save-excursion
                 (codex-ide-session-log-test--goto "> Fix the refresh race")
                 (- (line-end-position) (line-beginning-position)))))
    ;; Turns are in the order they happened; each final reply stays
    ;; visible under its prompt.
    (should (codex-ide-session-log-test--line-visible-p
             "`-< Fixed the race. Added a test."))
    (should (< (save-excursion
                 (codex-ide-session-log-test--goto "> Fix the refresh race")
                 (point))
               (save-excursion
                 (codex-ide-session-log-test--goto "`-< Fixed the race")
                 (point))
               (save-excursion
                 (codex-ide-session-log-test--goto "> Run the full suite")
                 (point))))
    ;; The items in between are hidden until the turn is expanded, but
    ;; searchable.
    (should-not (codex-ide-session-log-test--line-visible-p "|-$ make test"))
    (should-not (codex-ide-session-log-test--line-visible-p "|-+ a.el"))
    ;; Each line appears once: the reply is not repeated among the items.
    (goto-char (point-min))
    (should (= (how-many "Fixed the race") 1))))

(ert-deftest codex-ide-session-log-nests-items-under-their-turn ()
  (codex-ide-session-log-test--with-log
    (codex-ide-session-log-test--goto "> Fix the refresh race")
    (let ((turn-type (save-excursion (search-forward ">") (current-column))))
      (codex-ide-session-log-test--goto "`-< Fixed the race")
      ;; The reply's type sits one level (two columns) right of the turn's.
      ;; Turn lines also show a fold indicator as an overlay, which item
      ;; lines match with spaces in the text.
      (should (= (save-excursion (search-forward "<") (current-column))
                 (+ turn-type 2 (codex-ide-session-log--indicator-width))))
      ;; Nesting does not change the displayed line width.
      (should (= (- (line-end-position) (line-beginning-position))
                 (+ (codex-ide-session-log--indicator-width)
                    (save-excursion
                      (codex-ide-session-log-test--goto
                       "> Fix the refresh race")
                      (- (line-end-position) (line-beginning-position)))))))))

(ert-deftest codex-ide-session-log-draws-turn-branches ()
  (codex-ide-session-log-test--with-log
    (codex-ide-session-log-test--goto "> Fix the refresh race")
    (codex-ide-section-toggle-at-point)
    (codex-ide-session-log-test--goto "> Run the full suite")
    (codex-ide-section-toggle-at-point)
    (let ((lines (seq-filter
                  (lambda (line) (string-match-p "[|`]-" line))
                  (split-string (buffer-substring-no-properties
                                 (point-min) (point-max))
                                "\n"))))
      ;; Items branch with "|-"; the reply, or the last item of a turn
      ;; without one, ends the branch with "`-".
      (should (equal (mapcar (lambda (line)
                               (and (string-match "\\([|`]-.\\) \\(\\S-+\\)"
                                                  line)
                                    (concat (match-string 1 line) " "
                                            (match-string 2 line))))
                             lines)
                     '("|-$ make" "|-+ a.el" "`-< Fixed" "`-$ make"))))))

(ert-deftest codex-ide-session-log-faces-columns-like-magit-log ()
  (codex-ide-session-log-test--with-log
    (codex-ide-session-log-test--goto "> Fix the refresh race")
    (codex-ide-section-toggle-at-point)
    (cl-flet ((face-at (line text)
                (save-excursion
                  (codex-ide-session-log-test--goto line)
                  (search-forward text (line-end-position))
                  (get-text-property (match-beginning 0) 'face))))
      (should (eq (face-at "> Fix the refresh race" "turn1")
                  'codex-ide-session-log-id))
      (should (eq (face-at "> Fix the refresh race" ">")
                  'codex-ide-session-log-prompt))
      ;; The message is left in the default face, like magit's.
      (should-not (face-at "> Fix the refresh race" "Fix the refresh"))
      (should (eq (face-at "> Fix the refresh race" "years")
                  'codex-ide-session-log-time))
      (should (eq (face-at "|-$ make test" "|-")
                  'codex-ide-session-log-branch))
      (should (eq (face-at "|-$ make test" "$")
                  'codex-ide-session-log-tool))
      (should (eq (face-at "|-+ a.el" "+")
                  'codex-ide-session-log-file-change))
      (should (eq (face-at "`-< Fixed the race" "<")
                  'codex-ide-session-log-reply))
      ;; Status wins over type: a failed command shows the failure face.
      (codex-ide-session-log-test--goto "> Run the full suite")
      (codex-ide-section-toggle-at-point)
      (should (eq (face-at "`-$ make all" "$")
                  'codex-ide-session-log-failure)))))

(ert-deftest codex-ide-session-log-marks-lines-with-ids ()
  (codex-ide-session-log-test--with-log
    (codex-ide-session-log-test--goto "|-$ make test")
    (should (equal (get-text-property (point) 'codex-ide-session-log-node)
                   "t1/c1"))
    (should (equal (get-text-property (point) 'codex-ide-session-log-turn)
                   "turn-1"))
    (codex-ide-session-log-test--goto "`-< Fixed the race")
    (should (equal (get-text-property (point) 'codex-ide-session-log-node)
                   "t1/a1"))
    (should (equal (get-text-property (point) 'codex-ide-session-log-turn)
                   "turn-1"))
    (codex-ide-session-log-test--goto "> Fix the refresh race")
    (should (equal (get-text-property (point) 'codex-ide-session-log-turn)
                   "turn-1"))
    (should-not (get-text-property (point) 'codex-ide-session-log-node))
    ;; The prompt is the turn line, not a separate item line.
    (should-not (text-property-any (point-min) (point-max)
                                   'codex-ide-session-log-node "t1/u1"))))

(ert-deftest codex-ide-session-log-expands-turns-by-default ()
  (let ((buffer (save-window-excursion
                  (codex-ide-session-log-show-thread
                   "t1" default-directory
                   (codex-ide-session-log-test--graph)))))
    (unwind-protect
        (with-current-buffer buffer
          (should (codex-ide-session-log-test--line-visible-p "|-$ make test"))
          (should (codex-ide-session-log-test--line-visible-p "`-$ make all"))
          (codex-ide-session-log-test--goto "> Fix the refresh race")
          (codex-ide-session-log-toggle-turn)
          (should-not (codex-ide-session-log-test--line-visible-p
                       "|-$ make test")))
      (kill-buffer buffer))))

(ert-deftest codex-ide-session-log-starts-on-newest-turn ()
  (codex-ide-session-log-test--with-log
    (should (looking-at "turn2   > Run the full suite"))
    (should (equal (codex-ide-section-value
                    (car (last codex-ide-section--root-sections)))
                   "turn-2"))))

(ert-deftest codex-ide-session-log-folds-and-navigates ()
  ;; Buffer order: turn-1 and its reply, then turn-2 (no reply).
  (codex-ide-session-log-test--with-log
    (goto-char (point-min))
    (codex-ide-session-log-next)
    (should (looking-at "turn1   > Fix the refresh race"))
    ;; Collapsed: n visits the prompt, then the reply, skipping the items.
    (codex-ide-session-log-next)
    (should (looking-at " *a1 +`-< Fixed the race"))
    (codex-ide-session-log-next)
    (should (looking-at "turn2   > Run the full suite"))
    (codex-ide-session-log-previous)
    (should (looking-at " *a1 +`-< Fixed the race"))
    ;; TAB on the reply line expands its turn.
    (codex-ide-session-log-toggle-turn)
    (should (looking-at "turn1   > Fix the refresh race"))
    (should (codex-ide-session-log-test--line-visible-p "|-$ make test"))
    ;; Expanded: n visits every item in order, ending at the reply.
    (codex-ide-session-log-next)
    (should (looking-at " *c1 +|-\\$ make test"))
    (codex-ide-session-log-next)
    (should (looking-at " *f1 +|-\\+ a.el"))
    (codex-ide-session-log-next)
    (should (looking-at " *a1 +`-< Fixed the race"))
    ;; TAB on an item collapses its turn.
    (codex-ide-session-log-test--goto "|-$ make test")
    (codex-ide-session-log-toggle-turn)
    (should-not (codex-ide-session-log-test--line-visible-p "|-$ make test"))
    ;; M-n and M-p move between turns from any line of a turn.
    (codex-ide-session-log-test--goto "`-< Fixed the race")
    (codex-ide-session-log-next-turn)
    (should (looking-at "turn2   > Run the full suite"))
    (should-error (codex-ide-session-log-next-turn) :type 'user-error)
    (codex-ide-session-log-previous-turn)
    (should (looking-at "turn1   > Fix the refresh race"))
    (codex-ide-session-log-test--goto "`-< Fixed the race")
    (codex-ide-session-log-previous-turn)
    (should (looking-at "turn1   > Fix the refresh race"))
    (should-error (codex-ide-session-log-previous-turn) :type 'user-error)
    ;; From the header, M-n goes to the first turn.
    (goto-char (point-min))
    (codex-ide-session-log-next-turn)
    (should (looking-at "turn1   > Fix the refresh race"))))

(ert-deftest codex-ide-session-log-shows-entries ()
  (codex-ide-session-log-test--with-log
    (codex-ide-session-log-test--goto "> Fix the refresh race")
    (codex-ide-section-toggle-at-point)
    (codex-ide-session-log-test--goto "|-$ make test")
    (codex-ide-session-log-show-or-scroll-up)
    (let ((detail (get-buffer codex-ide-session-log--detail-buffer-name)))
      (should (get-buffer-window detail))
      (with-current-buffer detail
        (should (derived-mode-p 'codex-ide-session-log-detail-mode))
        (should (string-match-p "\\`\\$ make test\n" (buffer-string)))
        (should (string-match-p "all passed" (buffer-string))))
      ;; A second SPC scrolls the shown entry instead of re-rendering it.
      (should (codex-ide-session-log--shown-window))
      ;; Moving with n follows point in the visible detail window.
      (codex-ide-session-log-next)
      (with-current-buffer detail
        (should (string-match-p "update a.el\n@@" (buffer-string))))
      ;; On a turn heading, the whole turn is shown.
      (codex-ide-session-log-test--goto "> Fix the refresh race")
      (codex-ide-session-log-show-or-scroll-up)
      (with-current-buffer detail
        (should (string-match-p "Fix the refresh race" (buffer-string)))
        (should (string-match-p "make test" (buffer-string)))
        (should (string-match-p "Added a test" (buffer-string)))))))

(ert-deftest codex-ide-session-log-fits-message-to-window ()
  (let ((width 80))
    (cl-letf (((symbol-function 'codex-ide-session-log--window-width)
               (lambda () width)))
      (codex-ide-session-log-test--with-log
        (cl-letf (((symbol-function 'codex-ide-session-log--window-width)
                   (lambda () width)))
          (codex-ide-session-log-test--goto "> Fix the refresh race")
          (let ((before (- (line-end-position) (line-beginning-position))))
            (should (< before 80))
            ;; A narrower window re-renders with a shorter message column.
            (setq width 60)
            (codex-ide-session-log--handle-window-size-change
             (or (get-buffer-window (current-buffer))
                 (progn (switch-to-buffer (current-buffer))
                        (selected-window))))
            (codex-ide-session-log-test--goto "> Fix the refresh race")
            (should (= (- (line-end-position) (line-beginning-position))
                       (- before 20)))))))))

(ert-deftest codex-ide-session-log-visits-turn-in-transcript ()
  (let ((transcript (generate-new-buffer " *codex-log-test-transcript*"))
        (session 'fake-session)
        (resumed nil))
    (unwind-protect
        (progn
          (with-current-buffer transcript
            (insert "header\n" "turn one\n" "\n")
            (codex-ide-renderer-insert-prompt-prefix)
            (insert "turn two\n"
                    ;; Transcript text tagged with its item id, as the
                    ;; transcript renders it.
                    (propertize "\n* Ran make all\n" 'codex-ide-item-id "c2")))
          (let ((index (list (list :turn-id "turn-2"
                                   :marker (with-current-buffer transcript
                                             (save-excursion
                                               (goto-char (point-min))
                                               (forward-line 2)
                                               (point-marker)))))))
            (cl-letf (((symbol-function 'codex-ide--show-or-resume-thread)
                       (lambda (thread-id directory)
                         (setq resumed (list thread-id directory))
                         session))
                      ((symbol-function 'codex-ide--turn-start-index)
                       (lambda (_session) index))
                      ((symbol-function 'codex-ide-session-buffer)
                       (lambda (_session) transcript)))
              (codex-ide-session-log-test--with-log
                (codex-ide-session-log-test--goto "> Run the full suite")
                (codex-ide-session-log-visit)
                (should (equal (car resumed) "t1"))
                (should (eq (current-buffer) transcript))
                ;; A turn line goes to the prompt text, after its "> ".
                (should (looking-at "turn two"))
                (should (looking-back "> " (- (point) 2)))
                ;; An item line goes to the item itself.
                (with-current-buffer (get-buffer "*codex-log[Fix the refresh race]*")
                  (codex-ide-session-log-test--goto "`-$ make all")
                  (codex-ide-session-log-visit))
                (should (looking-at "\\* Ran make all"))
                ;; An item missing from the transcript falls back to its turn.
                (with-current-buffer (get-buffer "*codex-log[Fix the refresh race]*")
                  (codex-ide-session-log-test--goto "`-$ make all")
                  (cl-letf (((symbol-function 'codex-ide--transcript-item-position)
                             (lambda (&rest _) nil)))
                    (codex-ide-session-log-visit)))
                (should (looking-at "turn two"))
                ;; A turn missing from the transcript only reports it.
                (with-current-buffer (get-buffer "*codex-log[Fix the refresh race]*")
                  (codex-ide-session-log-test--goto "> Fix the refresh race")
                  (codex-ide-session-log-visit))
                (should (eq (current-buffer) transcript))))))
      (kill-buffer transcript))))

(ert-deftest codex-ide-session-log-refresh-keeps-folding ()
  (let ((reads 0))
    (cl-letf (((symbol-function 'codex-ide-session-log--request-session)
               (lambda (&rest _) 'fake-session))
              ((symbol-function 'codex-ide-session-log--read-graph)
               (lambda (_session _thread-id)
                 (setq reads (1+ reads))
                 (codex-ide-session-log-test--graph))))
      (codex-ide-session-log-test--with-log
        (codex-ide-session-log-test--goto "> Fix the refresh race")
        (codex-ide-section-toggle-at-point)
        (codex-ide-session-log-test--goto "|-$ make test")
        (codex-ide-session-log-refresh)
        (should (= reads 1))
        (should (codex-ide-session-log-test--line-visible-p "|-$ make test"))
        (should-not (codex-ide-session-log-test--line-visible-p "`-$ make all"))
        (should (looking-at " *c1 +|-\\$ make test"))))))

(ert-deftest codex-ide-session-log-renders-empty-thread ()
  (let ((buffer (codex-ide-session-log-show-thread
                 "t9" default-directory
                 (codex-ide-graph-from-thread-read '((thread (id . "t9")))))))
    (unwind-protect
        (with-current-buffer buffer
          (should (string-match-p "0 turns" (buffer-string)))
          (should (string-match-p "No stored turns yet" (buffer-string))))
      (kill-buffer buffer))))

(ert-deftest codex-ide-session-log-command-needs-a-session ()
  (with-temp-buffer
    (should-error (codex-ide-session-log) :type 'user-error)))

(ert-deftest codex-ide-session-log-command-uses-buffer-session ()
  (let ((shown nil))
    (cl-letf (((symbol-function 'codex-ide--session-for-buffer)
               (lambda (_buffer) 'fake-session))
              ((symbol-function 'codex-ide-session-thread-id)
               (lambda (_session) "t1"))
              ((symbol-function 'codex-ide-session-directory)
               (lambda (_session) "/tmp/project/"))
              ((symbol-function 'codex-ide-session-log-show-thread)
               (lambda (thread-id directory) (setq shown (list thread-id directory)))))
      (with-temp-buffer
        (codex-ide-session-log))
      (should (equal shown '("t1" "/tmp/project/"))))))

(ert-deftest codex-ide-session-log-command-reuses-open-log ()
  (codex-ide-session-log-test--with-log
    (let ((log (current-buffer)))
      (cl-letf (((symbol-function 'codex-ide-session-log--target)
                 (lambda () (cons "t1" default-directory)))
                ((symbol-function 'codex-ide-session-log--read-graph)
                 (lambda (&rest _) (error "Should not read the session")))
                ((symbol-function 'codex-ide-session-log--rerender)
                 (lambda () (error "Should not re-render"))))
        (with-temp-buffer
          (should (eq (save-window-excursion (codex-ide-session-log)) log)))))))

(ert-deftest codex-ide-session-log-gives-each-thread-its-buffer ()
  ;; Two threads with the same title get separate log buffers.
  (let* ((other (codex-ide-graph-from-thread-read
                 '((thread (id . "t2") (name . "Fix the refresh race")
                           (turns ((id . "x") (items)))))))
         second)
    (codex-ide-session-log-test--with-log
      (unwind-protect
          (progn
            (setq second (save-window-excursion
                           (codex-ide-session-log-show-thread
                            "t2" default-directory other)))
            (should-not (eq second (current-buffer)))
            (should (equal codex-ide-session-log--thread-id "t1"))
            (should (eq (codex-ide-session-log--buffer-for-thread "t2") second)))
        (when (buffer-live-p second)
          (kill-buffer second))))))

(ert-deftest codex-ide-session-log-is-bound-in-session-and-agents ()
  (should (eq (lookup-key codex-ide-session-mode-map (kbd "C-c C-l"))
              #'codex-ide-session-log))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "l"))
              #'codex-ide-session-log))
  ;; From the log, the agents list is one key away, as in a session buffer.
  (should (eq (lookup-key codex-ide-session-log-mode-map (kbd "C-c C-a"))
              #'codex-ide-agents)))

(ert-deftest codex-ide-session-log-toggles-all-turns ()
  (codex-ide-session-log-test--with-log
    ;; The test log starts collapsed, so the first toggle expands every turn.
    (codex-ide-session-log-test--goto "> Run the full suite")
    (codex-ide-session-log-toggle-all-turns)
    (should (codex-ide-session-log-test--line-visible-p "|-$ make test"))
    (should (codex-ide-session-log-test--line-visible-p "`-$ make all"))
    ;; From an item line, it collapses every turn and moves point to the
    ;; item's turn; final replies stay visible.
    (codex-ide-session-log-test--goto "|-$ make test")
    (codex-ide-session-log-toggle-all-turns)
    (should-not (codex-ide-session-log-test--line-visible-p "|-$ make test"))
    (should-not (codex-ide-session-log-test--line-visible-p "`-$ make all"))
    (should (codex-ide-session-log-test--line-visible-p "`-< Fixed the race"))
    (let ((turn (codex-ide-session-log--turn-section-at-point)))
      (should (equal (codex-ide-section-value turn) "turn-1"))
      (should (= (point) (codex-ide-section-heading-start turn))))
    (dolist (key '("<backtab>" "<S-tab>"))
      (should (eq (key-binding (kbd key))
                  #'codex-ide-session-log-toggle-all-turns)))))

(ert-deftest codex-ide-session-log-shows-diffs ()
  (codex-ide-session-log-test--with-log
    (let ((directory default-directory))
      (unwind-protect
          (cl-flet ((diff-at (text)
                      (codex-ide-session-log-test--goto text)
                      (save-window-excursion
                        (with-current-buffer (window-buffer
                                              (codex-ide-session-log-diff))
                          (should (derived-mode-p 'diff-mode))
                          (should buffer-read-only)
                          ;; diff-mode's read-only keys are on.
                          (should (eq (key-binding (kbd "q")) #'quit-window))
                          (should (equal default-directory directory))
                          (buffer-string)))))
            ;; A file change line shows that change; a turn line shows every
            ;; change of the turn.
            (should (string-match-p "^\\+new$" (diff-at "|-+ a.el")))
            (should (string-match-p "^-old$" (diff-at "> Fix the refresh race")))
            ;; Other item lines have no diff of their own.
            (dolist (line '("|-$ make test" "`-< Fixed the race"))
              (codex-ide-session-log-test--goto line)
              (should-error (codex-ide-session-log-diff) :type 'user-error))
            ;; A turn without file changes has nothing to show.
            (codex-ide-session-log-test--goto "> Run the full suite")
            (should-error (codex-ide-session-log-diff) :type 'user-error)
            (should (eq (key-binding (kbd "d")) #'codex-ide-session-log-diff)))
        (when-let* ((diff (get-buffer codex-ide-session-log--diff-buffer-name)))
          (kill-buffer diff))))))

(ert-deftest codex-ide-session-log-visits-changed-files ()
  (let* ((root (file-name-as-directory (make-temp-file "codex-log-files-" t)))
         (a (expand-file-name "a.el" root))
         (b (expand-file-name "src/b.el" root))
         (graph (codex-ide-graph-from-thread-read
                 `((thread
                    (id . "t3")
                    (turns
                     ((id . "x")
                      (items
                       ((id . "u") (type . "userMessage") (text . "edit"))
                       ((id . "one") (type . "fileChange")
                        (changes ((path . ,a) (kind (type . "update"))
                                  (diff . "@@ -3,1 +3,1 @@\n-c\n+C\n"))))
                       ((id . "two") (type . "fileChange")
                        (changes ((path . ,a) (kind (type . "update"))
                                  (diff . "@@ -1 +1 @@\n-a\n+A\n"))
                                 ((path . ,b) (kind (type . "add"))
                                  (diff . "@@ -0,0 +1,2 @@\n+x\n+y\n")))))))))))
         (log nil) visited candidates annotations)
    (make-directory (file-name-directory b) t)
    (with-temp-file a (insert "a\nb\nC\nd\n"))
    (with-temp-file b (insert "x\ny\n"))
    (unwind-protect
        (save-window-excursion
          (setq log (codex-ide-session-log-show-thread "t3" root graph))
          (with-current-buffer log
            ;; One file: open it at the first changed line.
            (codex-ide-session-log-test--goto (concat "|-+ " a))
            (codex-ide-session-log-visit-file)
            (setq visited (list buffer-file-name (line-number-at-pos)))
            (should (equal visited (list a 3)))
            (kill-buffer (current-buffer))
            ;; Several files: pick one with the @ picker, limited to them.
            (with-current-buffer log
              ;; The line lists both paths, truncated to the window.
              (codex-ide-session-log-test--goto (concat "`-+ " a))
              (cl-letf (((symbol-function 'completing-read)
                         (lambda (_prompt collection &rest _)
                           (setq candidates collection
                                 annotations
                                 (mapcar (plist-get completion-extra-properties
                                                    :annotation-function)
                                         collection))
                           "src/b.el")))
                (codex-ide-session-log-visit-file))
              (should (equal candidates '("a.el" "src/b.el")))
              (should (equal annotations '("  [update]" "  [add]")))
              (should (equal buffer-file-name b))
              (should (= (line-number-at-pos) 1))
              (kill-buffer (current-buffer)))
            ;; A file that no longer exists is reported, not created.
            (delete-file a)
            (with-current-buffer log
              (codex-ide-session-log-test--goto (concat "|-+ " a))
              (should-error (codex-ide-session-log-visit-file) :type 'user-error)
              (should-not (get-file-buffer a))
              ;; Only file change lines have files to open.
              (codex-ide-session-log-test--goto "> edit")
              (should-error (codex-ide-session-log-visit-file) :type 'user-error)
              (should (eq (key-binding (kbd "o"))
                          #'codex-ide-session-log-visit-file)))))
      (when (buffer-live-p log)
        (kill-buffer log))
      (delete-directory root t))))

(provide 'codex-ide-session-log-tests)

;;; codex-ide-session-log-tests.el ends here
