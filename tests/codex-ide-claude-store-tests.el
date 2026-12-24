;;; codex-ide-claude-store-tests.el --- Tests for codex-ide-claude-store -*- lexical-binding: t; -*-

;;; Commentary:

;; Claude's stored sessions, with files made here in place of the user's.

;;; Code:

(require 'ert)
(require 'codex-ide-test-fixtures)
(require 'codex-ide)
(require 'codex-ide-agents)

(defconst codex-ide-claude-store-test--one
  "11111111-1111-4111-8111-111111111111")
(defconst codex-ide-claude-store-test--two
  "22222222-2222-4222-8222-222222222222")

(defvar codex-ide-claude-store-test--project nil
  "Directory the sessions of the current test were started in.")

(defun codex-ide-claude-store-test--write (id &rest records)
  "Store RECORDS as the session ID and return its file."
  (let ((file (concat (codex-ide-claude-store-directory)
                      "projects/-project/" id ".jsonl"))
        (coding-system-for-write 'utf-8-unix))
    (make-directory (file-name-directory file) t)
    (write-region (mapconcat (lambda (record)
                               (if (stringp record)
                                   record
                                 (json-encode record)))
                             records "\n")
                  nil file nil 'silent)
    (write-region "\n" nil file t 'silent)
    file))

(defun codex-ide-claude-store-test--user (uuid parent content &rest fields)
  "Return the record UUID, after PARENT, of a user message with CONTENT.
FIELDS are added to it."
  `(,@fields
    (parentUuid . ,parent) (type . "user") (uuid . ,uuid)
    (message . ((role . "user") (content . ,content)))
    (cwd . ,codex-ide-claude-store-test--project)
    (timestamp . "2026-12-01T10:00:00.000Z")))

(defun codex-ide-claude-store-test--reply (uuid parent &rest blocks)
  "Return the record UUID, after PARENT, of a reply with content BLOCKS."
  `((parentUuid . ,parent) (type . "assistant") (uuid . ,uuid)
    (message . ((id . ,uuid) (content . ,(vconcat blocks))))
    (timestamp . "2026-12-01T10:00:05.000Z")))

(defun codex-ide-claude-store-test--text (text)
  "Return a content block holding TEXT."
  `((type . "text") (text . ,text)))

(defmacro codex-ide-claude-store-test-with-directory (&rest body)
  "Run BODY with a Claude directory of its own."
  (declare (indent 0) (debug t))
  `(let* ((root (codex-ide-test--make-temp-project))
          (process-environment
           (cons (concat "CLAUDE_CONFIG_DIR=" root) process-environment))
          (codex-ide-claude-store-test--project
           (codex-ide-test--make-temp-project))
          (codex-ide-claude-store--cache (make-hash-table :test #'equal))
          (codex-ide-claude--forks (make-hash-table :test #'equal))
          (delete-by-moving-to-trash nil))
     ,@body))

(defun codex-ide-claude-store-test--simple (id prompt)
  "Store a session ID with PROMPT and a reply."
  (codex-ide-claude-store-test--write
   id
   (codex-ide-claude-store-test--user "u1" nil prompt)
   (codex-ide-claude-store-test--reply
    "a1" "u1" (codex-ide-claude-store-test--text "Reply"))))

(defun codex-ide-claude-store-test--running (id &rest fields)
  "Register the session ID as open in this process, with FIELDS."
  (let ((file (concat (codex-ide-claude-store-directory)
                      "sessions/" (number-to-string (emacs-pid)) ".json")))
    (make-directory (file-name-directory file) t)
    (write-region (json-encode `((pid . ,(emacs-pid)) (sessionId . ,id)
                                 ,@fields))
                  nil file nil 'silent)))

(defun codex-ide-claude-store-test--shape (thread)
  "Return the turns of THREAD as (ID (TYPE . TEXT)...)."
  (mapcar (lambda (turn)
            (cons (alist-get 'id turn)
                  (mapcar (lambda (item)
                            (cons (alist-get 'type item)
                                  (or (alist-get 'command item)
                                      (codex-ide--thread-read--message-text
                                       item))))
                          (alist-get 'items turn))))
          (alist-get 'turns thread)))

(ert-deftest codex-ide-claude-store-lists-sessions ()
  (codex-ide-claude-store-test-with-directory
    (codex-ide-claude-store-test--write
     codex-ide-claude-store-test--one
     (codex-ide-claude-store-test--user "u1" nil "First prompt é")
     '((type . "ai-title") (aiTitle . "Generated")))
    (codex-ide-claude-store-test--write
     codex-ide-claude-store-test--two
     "not json"
     `((type . "derived-from")
       (sessions . [((id . ,codex-ide-claude-store-test--one)
                     (via . "fork"))]))
     (codex-ide-claude-store-test--user "u1" nil "Second")
     '((type . "custom-title") (customTitle . "Chosen"))
     '((type . "ai-title") (aiTitle . "Generated later"))
     '((type . "system") (timestamp . "2026-12-02T10:00:00.000Z")))
    ;; A file in which nothing was said is no session.
    (codex-ide-claude-store-test--write
     "33333333-3333-4333-8333-333333333333"
     '((type . "ai-title") (aiTitle . "Empty")))
    (let ((threads (codex-ide-claude-store-threads)))
      (should (equal (mapcar (lambda (thread) (alist-get 'name thread)) threads)
                     '("Chosen" "Generated")))
      (should (equal (alist-get 'preview (cadr threads)) "First prompt é"))
      (should (equal (alist-get 'forkedFromId (car threads))
                     codex-ide-claude-store-test--one))
      (should (equal (alist-get 'cwd (car threads))
                     codex-ide-claude-store-test--project)))
    (should (= 2 (length (codex-ide-claude-store-threads
                          codex-ide-claude-store-test--project))))
    (should-not (codex-ide-claude-store-threads root))))

(ert-deftest codex-ide-claude-store-listing-notices-changes ()
  (codex-ide-claude-store-test-with-directory
    (codex-ide-claude-store-test--simple codex-ide-claude-store-test--one "Hi")
    (should-not (alist-get 'name (car (codex-ide-claude-store-threads))))
    (codex-ide-claude-store-rename codex-ide-claude-store-test--one "Named")
    (should (equal (alist-get 'name (car (codex-ide-claude-store-threads)))
                   "Named"))))

(ert-deftest codex-ide-claude-store-finds-a-prompt-after-long-records ()
  (codex-ide-claude-store-test-with-directory
    (let ((codex-ide-claude-store--chunk 200))
      (codex-ide-claude-store-test--write
       codex-ide-claude-store-test--one
       `((type . "attachment") (text . ,(make-string 700 ?x)))
       (codex-ide-claude-store-test--user "u1" nil "Found")
       '((type . "ai-title") (aiTitle . "Title"))
       `((type . "other") (text . ,(make-string 700 ?x))))
      (let ((thread (car (codex-ide-claude-store-threads))))
        (should (equal (alist-get 'preview thread) "Found"))
        (should (equal (alist-get 'name thread) "Title"))))))

(ert-deftest codex-ide-claude-store-reads-turns ()
  (codex-ide-claude-store-test-with-directory
    (codex-ide-claude-store-test--write
     codex-ide-claude-store-test--one
     (codex-ide-claude-store-test--user "u1" nil "Run it")
     (codex-ide-claude-store-test--reply
      "a1" "u1" '((type . "tool_use") (id . "t1") (name . "Bash")
                  (input . ((command . "ls")))))
     (codex-ide-claude-store-test--user
      "r1" "a1" [((type . "tool_result") (tool_use_id . "t1")
                  (content . "file"))]
      '(toolUseResult . ((stdout . "file"))))
     '((parentUuid . "r1") (uuid . "q1") (type . "attachment")
       (attachment . ((type . "queued_command") (prompt . "Also this")
                      (origin . ((kind . "human"))))))
     (codex-ide-claude-store-test--reply
      "a2" "q1" (codex-ide-claude-store-test--text "Done"))
     ;; What Claude Code itself says as the user is not a prompt.
     (codex-ide-claude-store-test--user "m1" "a2" "Caveat" '(isMeta . t))
     (codex-ide-claude-store-test--user
      "c1" "m1" "<command-name>/review</command-name>
<command-args>this file</command-args>")
     (codex-ide-claude-store-test--reply
      "a3" "c1" '((type . "tool_use") (id . "t2") (name . "Bash")
                  (input . ((command . "never ended"))))))
    (let ((thread (codex-ide-claude-store-read
                   codex-ide-claude-store-test--one t)))
      (should (equal (codex-ide-claude-store-test--shape thread)
                     '(("u1" ("userMessage" . "Run it")
                        ("commandExecution" . "ls")
                        ("userMessage" . "Also this")
                        ("agentMessage" . "Done"))
                       ("c1" ("userMessage" . "/review this file")
                        ("commandExecution" . "never ended"))))))
    (should-not (assq 'turns (codex-ide-claude-store-read
                              codex-ide-claude-store-test--one)))))

(ert-deftest codex-ide-claude-store-reads-when-turns-and-items-happened ()
  (codex-ide-claude-store-test-with-directory
    (cl-flet ((at (seconds record)
                (cons `(timestamp
                        . ,(format "2026-12-01T10:%02d:%06.3fZ"
                                   (floor seconds 60)
                                   (- seconds (* 60 (floor seconds 60)))))
                      (assq-delete-all 'timestamp record)))
              (ms (seconds)
                (round (* 1000 (+ seconds
                                  (float-time (parse-iso8601-time-string
                                               "2026-12-01T10:00:00Z")))))))
      (codex-ide-claude-store-test--write
       codex-ide-claude-store-test--one
       (at 0 (codex-ide-claude-store-test--user "u1" nil "Run it"))
       (at 5 (codex-ide-claude-store-test--reply
              "a1" "u1" '((type . "tool_use") (id . "t1") (name . "Bash")
                          (input . ((command . "ls"))))))
       ;; Times keep their milliseconds.
       (at 9.25 (codex-ide-claude-store-test--user
                 "r1" "a1" [((type . "tool_result") (tool_use_id . "t1")
                             (content . "file"))]
                 '(toolUseResult . ((stdout . "file")))))
       (at 12 (codex-ide-claude-store-test--reply
               "a2" "r1" (codex-ide-claude-store-test--text "Done")))
       ;; A record without a time takes nothing from the turn's.
       (assq-delete-all 'timestamp
                        (codex-ide-claude-store-test--user
                         "m1" "a2" "Caveat" '(isMeta . t)))
       (at 60 (codex-ide-claude-store-test--user "u2" "m1" "Again"))
       (at 63 (codex-ide-claude-store-test--reply
               "a3" "u2" '((type . "tool_use") (id . "t2") (name . "Bash")
                           (input . ((command . "never ended")))))))
      (let* ((turns (alist-get 'turns (codex-ide-claude-store-read
                                       codex-ide-claude-store-test--one t)))
             (times (lambda (item)
                      (list (alist-get 'type item)
                            (alist-get 'startedAtMs item)
                            (alist-get 'completedAtMs item)))))
        (should (equal (mapcar (lambda (turn)
                                 (list (alist-get 'startedAt turn)
                                       (alist-get 'completedAt turn)
                                       (alist-get 'durationMs turn)))
                               turns)
                       (list (list (/ (ms 0) 1000) (/ (ms 12) 1000) 12000)
                             (list (/ (ms 60) 1000) (/ (ms 63) 1000) 3000))))
        (should (equal (mapcar times (alist-get 'items (car turns)))
                       `(("userMessage" ,(ms 0) ,(ms 0))
                         ("commandExecution" ,(ms 5) ,(ms 9.25))
                         ("agentMessage" ,(ms 12) ,(ms 12)))))
        ;; A tool that never ended stops when its turn did.
        (should (equal (mapcar times (alist-get 'items (cadr turns)))
                       `(("userMessage" ,(ms 60) ,(ms 60))
                         ("commandExecution" ,(ms 63) ,(ms 63)))))))))

(ert-deftest codex-ide-claude-store-leaves-out-abandoned-branches ()
  (codex-ide-claude-store-test-with-directory
    (codex-ide-claude-store-test--write
     codex-ide-claude-store-test--one
     (codex-ide-claude-store-test--user "u1" nil "Start")
     (codex-ide-claude-store-test--reply
      "a1" "u1" (codex-ide-claude-store-test--text "One"))
     (codex-ide-claude-store-test--user "u2" "a1" "Abandoned")
     (codex-ide-claude-store-test--reply
      "a2" "u2" (codex-ide-claude-store-test--text "Lost"))
     (codex-ide-claude-store-test--user "u3" "a1" "Instead")
     (codex-ide-claude-store-test--reply
      "a3" "u3" (codex-ide-claude-store-test--text "Two")))
    (should (equal (mapcar #'car
                           (codex-ide-claude-store-test--shape
                            (codex-ide-claude-store-read
                             codex-ide-claude-store-test--one t)))
                   '("u1" "u3")))))

(ert-deftest codex-ide-claude-store-keeps-turns-before-a-gap ()
  (codex-ide-claude-store-test-with-directory
    (codex-ide-claude-store-test--write
     codex-ide-claude-store-test--one
     (codex-ide-claude-store-test--user "u1" nil "Before")
     (codex-ide-claude-store-test--user "u2" "missing" "After")
     (codex-ide-claude-store-test--reply
      "a2" "u2" (codex-ide-claude-store-test--text "Two")))
    (should (equal (mapcar #'car
                           (codex-ide-claude-store-test--shape
                            (codex-ide-claude-store-read
                             codex-ide-claude-store-test--one t)))
                   '("u1" "u2")))))

(ert-deftest codex-ide-claude-store-open-sessions-are-not-changed ()
  (codex-ide-claude-store-test-with-directory
    (codex-ide-claude-store-test--simple codex-ide-claude-store-test--one "Hi")
    (codex-ide-claude-store-test--running
     codex-ide-claude-store-test--one '(status . "busy"))
    ;; This process is Emacs, so the file could be a killed Claude's.
    (should-not (alist-get 'external (car (codex-ide-claude-store-threads))))
    (cl-letf (((symbol-function 'codex-ide-claude-store--claude-process-p)
               #'always))
      (let ((thread (car (codex-ide-claude-store-threads))))
        (should (alist-get 'external thread))
        (should (equal (alist-get 'status thread) "running")))
      (should-error (codex-ide-claude-store-rename
                     codex-ide-claude-store-test--one "X")
                    :type 'user-error)
      (should-error (codex-ide-claude-store-delete
                     codex-ide-claude-store-test--one)
                    :type 'user-error)
      (let ((codex-ide-backends '(codex claude)))
        (should-error (codex-ide--show-or-resume-thread
                       codex-ide-claude-store-test--one
                       codex-ide-claude-store-test--project)
                      :type 'user-error)))
    (should (codex-ide-claude-store-p codex-ide-claude-store-test--one))
    (codex-ide-claude-store-delete codex-ide-claude-store-test--one)
    (should-not (codex-ide-claude-store-p codex-ide-claude-store-test--one))))

(ert-deftest codex-ide-claude-store-recognizes-claude-by-its-program ()
  (dolist (case '(("2.1.347" "/home/u/.local/share/claude/versions/2.1.347 -p" t)
                  ("claude" "claude --resume x" t)
                  ("node" "node /usr/bin/claude" t)
                  ("emacs" "emacs codex-ide-claude.el" nil)
                  ("node" "node server.js claude" nil)))
    (cl-letf (((symbol-function 'process-attributes)
               (lambda (_pid) `((comm . ,(car case)) (args . ,(cadr case))))))
      (should (eq (and (codex-ide-claude-store--claude-process-p 1) t)
                  (nth 2 case))))))

(ert-deftest codex-ide-claude-store-ids-cannot-name-other-files ()
  (codex-ide-claude-store-test-with-directory
    (should-not (codex-ide-claude-store-p "../../*"))
    (should-not (codex-ide-claude-store-p "*"))
    (should-not (codex-ide-claude-store-p nil))))

(ert-deftest codex-ide-claude-agents-lists-both-agents ()
  (codex-ide-claude-store-test-with-directory
    (codex-ide-claude-store-test--simple codex-ide-claude-store-test--one "Hi")
    (let ((codex-ide-backends '(codex claude))
          (codex-ide-agents-auto-refresh-interval nil)
          (default-directory
           (file-name-as-directory codex-ide-claude-store-test--project))
          buffer)
      (cl-letf* (((symbol-function 'codex-ide--backend-available-p) #'always)
                 ((symbol-function 'codex-ide--prepare-session-operations)
                  #'ignore)
                 ((symbol-function
                   'codex-ide--ensure-query-session-for-thread-selection)
                  (lambda (&rest _) (make-codex-ide-session)))
                 ((symbol-function 'codex-ide--list-all-thread-pages)
                  (lambda (_what _session &rest args)
                    (unless (plist-get args :archived)
                      (list `((id . "codex-1") (name . "Codex task")
                              (cwd . ,default-directory)
                              (updatedAt . 1)))))))
        (unwind-protect
            (progn
              (codex-ide-agents)
              (setq buffer (current-buffer))
              (should (equal (mapcar (lambda (entry)
                                       (list (caar entry)
                                             (substring-no-properties
                                              (aref (cadr entry) 4))))
                                     (codex-ide-agents--entries))
                             `((,codex-ide-claude-store-test--one "Claude")
                               ("codex-1" "Codex"))))
              (goto-char (point-min))
              (should (equal (car (tabulated-list-get-id))
                             codex-ide-claude-store-test--one))
              (should (string-match-p
                       "archived"
                       (codex-ide-agents--action-problem
                        'archive (codex-ide-agents--thread-at-point))))
              (codex-ide-agents-detail)
              (should (string-match-p "Hi" (buffer-string))))
          (when (buffer-live-p buffer) (kill-buffer buffer))
          (when (get-buffer "*Codex Agent Details*")
            (kill-buffer "*Codex Agent Details*")))))))

(ert-deftest codex-ide-claude-agents-lists-the-rest-when-one-fails ()
  (cl-letf (((symbol-function 'codex-ide-agents--backend-threads)
             (lambda (backend)
               (if (eq backend 'codex)
                   (user-error "Not logged in")
                 '(((id . "claude-1")))))))
    (should (equal (codex-ide-agents--all-threads '(codex claude))
                   '(((id . "claude-1")))))
    (should-error (codex-ide-agents--all-threads '(codex))
                  :type 'user-error)))

(ert-deftest codex-ide-claude-resume-command-arguments ()
  (codex-ide-claude-store-test-with-directory
    (let ((codex-ide-backends '(codex claude))
          (codex-ide-claude-cli-extra-flags "")
          (query (codex-ide--make-backend-session 'claude)))
      (codex-ide-claude-store-test--simple
       codex-ide-claude-store-test--one "Hi")
      (cl-flet ((arguments (id)
                  (let ((session (codex-ide--make-backend-session 'claude)))
                    (codex-ide--set-resumed-thread session id)
                    (codex-ide-claude--conversation-arguments session))))
        (should (equal (arguments codex-ide-claude-store-test--one)
                       (list "--resume" codex-ide-claude-store-test--one)))
        (let ((fork (codex-ide--fork-thread-id
                     query codex-ide-claude-store-test--one)))
          (should (eq (codex-ide--thread-backend fork) 'claude))
          (should (equal (arguments fork)
                         (list "--resume" codex-ide-claude-store-test--one
                               "--fork-session" "--session-id" fork)))
          ;; Until Claude made the fork, it reads as its source.
          (let ((thread (alist-get 'thread
                                   (codex-ide--read-thread query fork t))))
            (should (equal (alist-get 'id thread) fork))
            (should (= 1 (length (alist-get 'turns thread)))))
          (codex-ide-claude-store-test--simple fork "Hi")
          (should (equal (arguments fork) (list "--resume" fork))))
        (should-error (codex-ide--fork-thread-id
                       query codex-ide-claude-store-test--one
                       :directory "/elsewhere/")
                      :type 'user-error)))))

(defun codex-ide-claude-store-test--compacted ()
  "Store a session with a tool's turn, a turn, a compaction, and a turn."
  (codex-ide-claude-store-test--write
   codex-ide-claude-store-test--one
   (codex-ide-claude-store-test--user "u1" nil "List")
   (codex-ide-claude-store-test--reply
    "a1" "u1" '((type . "tool_use") (id . "t1") (name . "Bash")
                (input . ((command . "ls")))))
   (codex-ide-claude-store-test--user
    "r1" "a1" [((type . "tool_result") (tool_use_id . "t1")
                (content . "file"))])
   (codex-ide-claude-store-test--user
    "i1" "r1" "[Request interrupted by user for tool use]")
   (codex-ide-claude-store-test--user "x1" "i1" "Abandoned")
   (codex-ide-claude-store-test--user "u2" "i1" "Second")
   (codex-ide-claude-store-test--reply
    "a2" "u2" (codex-ide-claude-store-test--text "Two"))
   '((type . "system") (subtype . "compact_boundary") (uuid . "c1")
     (logicalParentUuid . "a2"))
   (codex-ide-claude-store-test--user "s1" "c1" "Summary"
                                      '(isCompactSummary . t))
   (codex-ide-claude-store-test--user "m1" "s1" "Caveat" '(isMeta . t))
   (codex-ide-claude-store-test--user
    "u3" "m1" "<command-name>/compact</command-name>")
   (codex-ide-claude-store-test--user
    "o3" "u3" "<local-command-stdout>Compacted</local-command-stdout>")
   (codex-ide-claude-store-test--user "u4" "o3" "Last")
   (codex-ide-claude-store-test--reply
    "a4" "u4" (codex-ide-claude-store-test--text "Four"))))

(ert-deftest codex-ide-claude-store-finds-the-end-of-a-turn ()
  (codex-ide-claude-store-test-with-directory
    (codex-ide-claude-store-test--compacted)
    (cl-flet ((end (turn) (codex-ide-claude-store-turn-end
                           codex-ide-claude-store-test--one turn)))
      ;; An interrupted turn ends with a message that is no prompt.
      (should (equal (end "u1") "i1"))
      ;; The summary of the compaction after it is not part of a turn.
      (should (equal (end "u2") "a2"))
      (should (equal (end "u3") "o3"))
      (should (equal (end "u4") "a4"))
      (should-not (end "x1"))
      (should-not (end "unknown")))
    (should-not (codex-ide-claude-store-turn-end
                 codex-ide-claude-store-test--two "u1"))))

(ert-deftest codex-ide-claude-forks-from-an-earlier-turn ()
  (codex-ide-claude-store-test-with-directory
    (codex-ide-claude-store-test--compacted)
    (let* ((codex-ide-backends '(codex claude))
           (query (codex-ide--make-backend-session 'claude))
           (session (codex-ide--make-backend-session 'claude))
           (fork (codex-ide--fork-thread-id
                  query codex-ide-claude-store-test--one :last-turn-id "u2"))
           (thread (alist-get 'thread (codex-ide--read-thread query fork t))))
      (codex-ide--set-resumed-thread session fork)
      (should (equal (codex-ide-claude--conversation-arguments session)
                     (list "--resume" codex-ide-claude-store-test--one
                           "--fork-session" "--session-id" fork
                           "--resume-session-at" "a2")))
      ;; Until Claude made the fork, it reads as the part it keeps.
      (should (equal (alist-get 'forkedFromId thread)
                     codex-ide-claude-store-test--one))
      (should (equal (mapcar #'car
                             (codex-ide-claude-store-test--shape thread))
                     '("u1" "u2")))
      (should-error (codex-ide--fork-thread-id
                     query codex-ide-claude-store-test--one
                     :last-turn-id "unknown")
                    :type 'user-error))))

(provide 'codex-ide-claude-store-tests)

;;; codex-ide-claude-store-tests.el ends here
