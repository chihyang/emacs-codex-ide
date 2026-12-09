;;; codex-ide-protocol-turn-config-tests.el --- Tests for reported config bookkeeping -*- lexical-binding: t; -*-

;;; Commentary:

;; The bookkeeping run for each session event before the transcript
;; handles it.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'codex-ide-protocol-turn-config)
(require 'codex-ide-protocol-events)
(require 'codex-ide-transcript)

(defun codex-ide-protocol-turn-config-test--note (session method params)
  "Translate METHOD and PARAMS, note the event for SESSION, return the result."
  (let ((event (codex-ide-protocol-events-translate method params)))
    (codex-ide-protocol-turn-config-note session (car event) (cdr event))))

(ert-deftest codex-ide-protocol-turn-config-note-remembers-thread-settings ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (cl-letf (((symbol-function 'codex-ide-plan-sync-from-server) #'ignore))
      (should-not
       (codex-ide-protocol-turn-config-test--note
        session "thread/settings/updated"
        '((threadId . "t") (model . "gpt-5") (reasoningEffort . "high")))))
    (should (equal (codex-ide--session-metadata-get session :model-name)
                   "gpt-5"))
    (should (equal (codex-ide--session-metadata-get session :reasoning-effort)
                   "high"))))

(ert-deftest codex-ide-protocol-turn-config-note-reports-item-model-change ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session))
        (requested 0))
    (cl-letf (((symbol-function 'codex-ide--request-server-model-name)
               (lambda (&rest _) (setq requested (1+ requested)))))
      ;; An item naming a model reports it and the model is remembered.
      (should (codex-ide-protocol-turn-config-test--note
               session "item/completed"
               '((threadId . "t")
                 (item . ((id . "i") (type . "agentMessage")
                          (model . "gpt-5"))))))
      (should (equal (codex-ide--session-metadata-get session :model-name)
                     "gpt-5"))
      ;; An item without one asks the server instead.
      (should-not (codex-ide-protocol-turn-config-test--note
                   session "item/started"
                   '((threadId . "t")
                     (item . ((id . "j") (type . "agentMessage"))))))
      (should (= requested 1))
      ;; A subagent call names the subagent's model, not the turn's.
      (should-not (codex-ide-protocol-turn-config-test--note
                   session "item/completed"
                   '((threadId . "t")
                     (item . ((id . "k") (type . "collabAgentToolCall")
                              (model . "other"))))))
      (should (= requested 1))
      (should (equal (codex-ide--session-metadata-get session :model-name)
                     "gpt-5")))))

(ert-deftest codex-ide-protocol-turn-config-note-warns-on-mismatch-once ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session))
        (messages nil))
    (codex-ide--session-metadata-put
     session :submitted-turn-config '((model . "gpt-5")))
    (cl-letf (((symbol-function 'message)
               (lambda (format &rest args)
                 (push (apply #'format format args) messages)))
              ((symbol-function 'codex-ide-log-message) #'ignore)
              ((symbol-function 'codex-ide--request-server-model-name) #'ignore))
      (dotimes (_ 2)
        (codex-ide-protocol-turn-config-test--note
         session "turn/started"
         '((threadId . "t") (turn . ((id . "u") (model . "gpt-4")))))))
    (should (= (length messages) 1))
    (should (string-match-p "Codex config mismatch" (car messages)))))

(ert-deftest codex-ide-protocol-turn-config-note-ignores-other-events ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (should-not (codex-ide-protocol-turn-config-test--note
                 session "item/agentMessage/delta"
                 '((threadId . "t") (itemId . "i") (delta . "x")
                   (model . "gpt-5"))))
    (should-not (codex-ide--session-metadata-get session :model-name))))

(ert-deftest codex-ide-protocol-turn-config-model-change-refreshes-header ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session :thread-id "t"))
        (refreshed 0))
    (cl-letf (((symbol-function 'codex-ide-log-message) #'ignore)
              ((symbol-function 'codex-ide--request-server-model-name) #'ignore)
              ((symbol-function 'codex-ide--render-item-completion) #'ignore)
              ((symbol-function 'codex-ide--update-header-line)
               (lambda (&rest _) (setq refreshed (1+ refreshed)))))
      (codex-ide--handle-notification
       session
       '((method . "item/completed")
         (params . ((threadId . "t")
                    (item . ((id . "i") (type . "agentMessage")))))))
      (should (= refreshed 0))
      (codex-ide--handle-notification
       session
       '((method . "item/completed")
         (params . ((threadId . "t")
                    (item . ((id . "i") (type . "agentMessage")
                             (model . "gpt-5"))))))))
    (should (= refreshed 1))))

(provide 'codex-ide-protocol-turn-config-tests)

;;; codex-ide-protocol-turn-config-tests.el ends here
