;;; codex-ide-protocol-events-tests.el --- Tests for notification translation -*- lexical-binding: t; -*-

;;; Commentary:

;; Translating Codex notifications into session events.  How the transcript
;; reacts to events is covered by the notification tests and the golden
;; snapshots.

;;; Code:

(require 'ert)
(require 'codex-ide-protocol-events)

(ert-deftest codex-ide-protocol-events-translate-item-delta ()
  (let ((event (codex-ide-protocol-events-translate
                "item/agentMessage/delta"
                '((threadId . "thr-1") (turnId . "turn-1")
                  (itemId . "a1") (delta . "Hello")))))
    (should (eq (car event) 'message-delta))
    (should (equal (plist-get (cdr event) :item-id) "a1"))
    (should (equal (plist-get (cdr event) :delta) "Hello"))
    (should (equal (plist-get (cdr event) :thread-id) "thr-1"))
    (should (equal (plist-get (cdr event) :method) "item/agentMessage/delta"))
    (should-not (plist-get (cdr event) :any-thread))))

(ert-deftest codex-ide-protocol-events-translate-missing-delta-is-empty ()
  (dolist (method '("item/agentMessage/delta"
                    "item/commandExecution/outputDelta"
                    "item/fileChange/outputDelta"))
    (should (equal (plist-get (cdr (codex-ide-protocol-events-translate
                                    method '((itemId . "x"))))
                              :delta)
                   ""))))

(ert-deftest codex-ide-protocol-events-translate-thread-and-turn-ids ()
  (let ((started (cdr (codex-ide-protocol-events-translate
                       "thread/started" '((thread . ((id . "thr-2"))))))))
    (should (equal (plist-get started :new-thread-id) "thr-2"))
    (should (equal (plist-get started :thread-id) "thr-2")))
  ;; A turn id may come in the turn object or, from older servers, alone.
  (should (equal (plist-get (cdr (codex-ide-protocol-events-translate
                                  "turn/started"
                                  '((turn . ((id . "turn-a"))))))
                            :turn-id)
                 "turn-a"))
  (should (equal (plist-get (cdr (codex-ide-protocol-events-translate
                                  "turn/started" '((turnId . "turn-b"))))
                            :turn-id)
                 "turn-b"))
  ;; A thread id nested in a turn object is still found.
  (should (equal (plist-get (cdr (codex-ide-protocol-events-translate
                                  "turn/completed"
                                  '((turn . ((threadId . "thr-3"))))))
                            :thread-id)
                 "thr-3")))

(ert-deftest codex-ide-protocol-events-translate-tells-how-a-turn-ended ()
  (dolist (case '(("completed" . completed) ("failed" . failed)
                  ("interrupted" . interrupted) (nil . completed)))
    (should (eq (plist-get (cdr (codex-ide-protocol-events-translate
                                 "turn/completed"
                                 `((turn . ((id . "t")
                                            (status . ,(car case)))))))
                           :outcome)
                (cdr case)))))

(ert-deftest codex-ide-protocol-events-translate-normalizes-status ()
  (should (equal (plist-get (cdr (codex-ide-protocol-events-translate
                                  "thread/status/changed"
                                  '((status . ((type . "active"))))))
                            :status)
                 "running"))
  (should (equal (plist-get (cdr (codex-ide-protocol-events-translate
                                  "thread/status/changed"
                                  '((thread . ((status . "idle"))))))
                            :status)
                 "idle")))

(ert-deftest codex-ide-protocol-events-translate-other-threads-events ()
  (dolist (method '("thread/deleted" "thread/name/updated"))
    (should (plist-get (cdr (codex-ide-protocol-events-translate
                             method '((threadId . "thr-other"))))
                       :any-thread))))

(ert-deftest codex-ide-protocol-events-translate-elicitation-completion ()
  (dolist (method '("notifications/elicitation/complete"
                    "mcpServer/elicitation/complete"))
    (let ((event (codex-ide-protocol-events-translate
                  method '((elicitationId . "el-1")))))
      (should (eq (car event) 'elicitation-completed))
      (should (equal (plist-get (cdr event) :elicitation-id) "el-1")))))

(ert-deftest codex-ide-protocol-events-translate-unknown-method ()
  (let ((event (codex-ide-protocol-events-translate
                "thread/unknown" '((threadId . "thr-1")))))
    (should-not (car event))
    ;; Unknown notifications still name their thread, for filtering.
    (should (equal (plist-get (cdr event) :thread-id) "thr-1"))))

(ert-deftest codex-ide-protocol-events-convert-delta-error-and-completion-params ()
  (let ((data (cdr (codex-ide-protocol-events-translate
                    "item/plan/delta" '((threadId . "t") (delta . "Step"))))))
    (should (equal (plist-get data :delta) "Step")))
  (let ((data (cdr (codex-ide-protocol-events-translate
                    "item/reasoning/summaryTextDelta"
                    '((threadId . "t") (itemId . "r") (text . "Hm"))))))
    (should (equal (plist-get data :item-id) "r"))
    (should (equal (plist-get data :delta) "Hm"))
    (should (equal (plist-get data :summary-index) 0)))
  (let ((info (plist-get (cdr (codex-ide-protocol-events-translate
                               "error"
                               '((threadId . "t")
                                 (error . ((message . "Boom")))
                                 (willRetry . t))))
                         :error-info)))
    (should (equal (alist-get 'message info) "Boom"))
    (should (alist-get 'will-retry info)))
  ;; A completion wrapped in `completion' is unwrapped for display only.
  (let ((data (cdr (codex-ide-protocol-events-translate
                    "mcpServer/elicitation/complete"
                    '((completion . ((elicitationId . "e"))))))))
    (should-not (plist-get data :elicitation-id))
    (should (equal (plist-get data :completed-elicitation-id) "e"))))

(provide 'codex-ide-protocol-events-tests)

;;; codex-ide-protocol-events-tests.el ends here
