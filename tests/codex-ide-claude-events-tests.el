;;; codex-ide-claude-events-tests.el --- Tests for Claude's messages as events -*- lexical-binding: t; -*-

;;; Commentary:

;; Claude's messages as session events.  The recordings in
;; fixtures/claude are real sessions of Claude Code 2.1.347, with ids, paths,
;; and fields that are not used taken out or replaced.

;;; Code:

(require 'ert)
(require 'json)
(require 'seq)
(require 'codex-ide-claude-events)

(defconst codex-ide-claude-events-tests--fixtures
  (expand-file-name "fixtures/claude/"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "Directory of the recorded sessions.")

(defun codex-ide-claude-events-tests--messages (name)
  "Return the messages of the recorded session NAME.
JSON is parsed as codex-ide-protocol-receive.el does."
  (with-temp-buffer
    (insert-file-contents
     (expand-file-name (concat name ".jsonl")
                       codex-ide-claude-events-tests--fixtures))
    (mapcar (lambda (line)
              (json-parse-string line :object-type 'alist :array-type 'list
                                 :null-object nil :false-object :json-false))
            (split-string (buffer-string) "\n" t))))

(defun codex-ide-claude-events-tests--translate (messages &optional state)
  "Return the events MESSAGES become, starting from STATE."
  (let ((state (or state (codex-ide-claude-events-make-state))))
    (seq-mapcat (lambda (message)
                  (codex-ide-claude-events-translate state message))
                messages)))

(defun codex-ide-claude-events-tests--of (event events)
  "Return the data of every EVENT in EVENTS."
  (mapcar #'cdr (seq-filter (lambda (each) (eq (car each) event)) events)))

(defun codex-ide-claude-events-tests--completed (type events)
  "Return the completed items of TYPE in EVENTS."
  (seq-filter (lambda (item) (equal (alist-get 'type item) type))
              (mapcar (lambda (data) (plist-get data :item))
                      (codex-ide-claude-events-tests--of
                       'item-completed events))))

(ert-deftest codex-ide-claude-events-turns-are-paired ()
  (let* ((events (codex-ide-claude-events-tests--translate
                  (codex-ide-claude-events-tests--messages "tools")))
         (turns (seq-filter (lambda (event)
                              (memq event '(turn-started turn-completed)))
                            (mapcar #'car events)))
         (ids (mapcar (lambda (data) (plist-get data :turn-id))
                      (codex-ide-claude-events-tests--of
                       'turn-started events))))
    (should (equal turns '(turn-started turn-completed
                           turn-started turn-completed)))
    (should (= (length (delete-dups ids)) 2))
    ;; The session starts once, although every turn reports it.
    (should (eq (caar events) 'thread-started))
    (should (= (length (codex-ide-claude-events-tests--of
                        'thread-started events))
               1))
    (should (seq-every-p (lambda (event)
                           (equal (plist-get (cdr event) :thread-id) "uuid-1"))
                         events))))

(ert-deftest codex-ide-claude-events-resumed-session-does-not-start ()
  (should-not (codex-ide-claude-events-tests--of
               'thread-started
               (codex-ide-claude-events-tests--translate
                (codex-ide-claude-events-tests--messages "plan")
                (codex-ide-claude-events-make-state "uuid-1")))))

(ert-deftest codex-ide-claude-events-items-start-and-complete-once ()
  (dolist (name '("tools" "plan"))
    (let* ((events (codex-ide-claude-events-tests--translate
                    (codex-ide-claude-events-tests--messages name)))
           (ids (lambda (event)
                  (mapcar (lambda (data)
                            (alist-get 'id (plist-get data :item)))
                          (codex-ide-claude-events-tests--of event events))))
           (started (funcall ids 'item-started)))
      (should (equal started (seq-uniq started)))
      (should (equal (sort (copy-sequence started) #'string<)
                     (sort (funcall ids 'item-completed) #'string<))))))

(ert-deftest codex-ide-claude-events-recorded-tools ()
  (let* ((events (codex-ide-claude-events-tests--translate
                  (codex-ide-claude-events-tests--messages "tools")))
         (commands (codex-ide-claude-events-tests--completed
                    "commandExecution" events)))
    (should (equal (mapcar (lambda (item)
                             (list (alist-get 'command item)
                                   (alist-get 'status item)))
                           commands)
                   '(("Read /project/notes.txt" "completed")
                     ("ls /nonexistent-dir" "failed")
                     ("touch declined.txt" "declined"))))
    (should (= (length (codex-ide-claude-events-tests--completed
                        "fileChange" events))
               2))
    ;; Only the call of the subagent shows, not the command it ran.
    (should (= (length (codex-ide-claude-events-tests--completed
                        "collabAgentToolCall" events))
               1))))

(ert-deftest codex-ide-claude-events-deltas-make-up-the-message ()
  (let ((events (codex-ide-claude-events-tests--translate
                 (codex-ide-claude-events-tests--messages "tools"))))
    (dolist (item (codex-ide-claude-events-tests--completed
                   "agentMessage" events))
      (should (equal (mapconcat
                      (lambda (data) (plist-get data :delta))
                      (seq-filter (lambda (data)
                                    (equal (plist-get data :item-id)
                                           (alist-get 'id item)))
                                  (codex-ide-claude-events-tests--of
                                   'message-delta events))
                      "")
                     (alist-get 'text item))))))

(ert-deftest codex-ide-claude-events-message-without-streaming-is-shown ()
  (let ((events (codex-ide-claude-events-tests--translate
                 '(((type . "assistant") (uuid . "u1")
                    (message . ((id . "m1")
                                (content . (((type . "text")
                                             (text . "Hello")))))))))))
    (should (equal (mapcar #'car events)
                   '(turn-started item-started message-delta item-completed)))
    (should (equal (plist-get (cdr (nth 2 events)) :delta) "Hello"))))

(ert-deftest codex-ide-claude-events-denials-say-why ()
  (cl-flet ((text (message)
              (plist-get (cdar (codex-ide-claude-events-translate
                                (codex-ide-claude-events-make-state "s")
                                `((type . "system")
                                  (subtype . "permission_denied")
                                  (tool_name . "Bash")
                                  (message . ,message))))
                         :text)))
    ;; The rest of the message is meant for Claude.
    (should (equal (text "Denied because of X. IMPORTANT: You *may* not.")
                   "Denied because of X."))
    (should (equal (text nil) "Bash was not allowed"))))

(ert-deftest codex-ide-claude-events-plan-is-shown ()
  (let* ((events (codex-ide-claude-events-tests--translate
                  (codex-ide-claude-events-tests--messages "plan")))
         (items (mapcar (lambda (data) (plist-get data :item))
                        (codex-ide-claude-events-tests--of
                         'item-completed events))))
    ;; Once, as a reply, and not also as the file Claude wrote it to.
    (should (= 1 (cl-count-if
                  (lambda (item)
                    (and (equal (alist-get 'type item) "agentMessage")
                         (string-prefix-p "## Context" (alist-get (quote text) item))))
                  items)))))

(ert-deftest codex-ide-claude-events-error-is-reported-once ()
  (let* ((events (codex-ide-claude-events-tests--translate
                  (codex-ide-claude-events-tests--messages "bad-model")))
         (errors (codex-ide-claude-events-tests--of 'error events))
         (info (plist-get (car errors) :error-info)))
    (should (= (length errors) 1))
    (should (equal (alist-get 'http-status info) 404))
    (should-not (alist-get 'will-retry info))
    (should-not (codex-ide-claude-events-tests--of 'message-delta events))
    (should (eq (caar (last events)) 'turn-completed))
    (should (eq (plist-get (cdar (last events)) :outcome) 'failed))))

(ert-deftest codex-ide-claude-events-interrupting-is-not-an-error ()
  (let ((events (codex-ide-claude-events-tests--translate
                 '(((type . "assistant") (uuid . "u1")
                    (message . ((content . (((type . "tool_use") (id . "t1")
                                             (name . "Bash")
                                             (input . ((command . "sleep 9")))))))))
                   ((type . "result") (subtype . "error_during_execution")
                    (is_error . t) (terminal_reason . "aborted_tools"))))))
    (should-not (codex-ide-claude-events-tests--of 'error events))
    ;; The tool that never reported back is not left running.
    (should (equal (alist-get 'status
                              (car (codex-ide-claude-events-tests--completed
                                    "commandExecution" events)))
                   "failed"))
    (should (eq (caar (last events)) 'turn-completed))
    (should (eq (plist-get (cdar (last events)) :outcome) 'interrupted))))

(ert-deftest codex-ide-claude-events-retry-will-retry ()
  (let ((info (plist-get
               (car (codex-ide-claude-events-tests--of
                     'error
                     (codex-ide-claude-events-tests--translate
                      '(((type . "system") (subtype . "api_retry")
                         (attempt . 1) (max_retries . 10)
                         (retry_delay_ms . 500) (error_status . 529)
                         (error . "overloaded"))))))
               :error-info)))
    (should (alist-get 'will-retry info))
    (should (equal (alist-get 'retry-delay-ms info) 500))
    (should (string-search "overloaded" (alist-get 'message info)))))

(ert-deftest codex-ide-claude-events-token-usage-follows-the-last-request ()
  (let* ((events (codex-ide-claude-events-tests--translate
                  (codex-ide-claude-events-tests--messages "tools")))
         (usages (mapcar (lambda (data) (plist-get data :token-usage))
                         (codex-ide-claude-events-tests--of
                          'token-usage-updated events)))
         (last-usage (car (last usages))))
    (should (equal (plist-get last-usage :context-window) 1000000))
    (should (< (plist-get last-usage :context-tokens)
               (plist-get last-usage :total-tokens)))
    (should (apply #'<= (mapcar (lambda (usage)
                                  (plist-get usage :total-tokens))
                                usages)))))

(ert-deftest codex-ide-claude-events-unknown-messages-are-ignored ()
  (should-not (codex-ide-claude-events-tests--translate
               '(((type . "something_new"))
                 ((type . "system") (subtype . "something_new"))
                 ((type . "user") (message . ((content . "hi"))))
                 ((type . "user")
                  (message . ((content . (((type . "tool_result")
                                           (tool_use_id . "unknown")))))))))))

(ert-deftest codex-ide-claude-events-compacting-starts-the-turn ()
  (let ((state (codex-ide-claude-events-make-state "s1")))
    (should-not (codex-ide-claude-events-translate
                 state '((type . "system") (subtype . "status"))))
    (should (equal (mapcar #'car (codex-ide-claude-events-translate
                                  state '((type . "system")
                                          (subtype . "status")
                                          (status . "compacting")
                                          (uuid . "u1"))))
                   '(turn-started)))
    ;; The init message that follows belongs to the same turn.
    (should-not (codex-ide-claude-events-translate
                 state '((type . "system") (subtype . "init")
                         (session_id . "s1"))))))

(provide 'codex-ide-claude-events-tests)

;;; codex-ide-claude-events-tests.el ends here
