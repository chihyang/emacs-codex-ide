;;; codex-ide-protocol-turn-config-tests.el --- Tests for reported config bookkeeping -*- lexical-binding: t; -*-

;;; Commentary:

;; The bookkeeping run for each session event before the transcript
;; handles it.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'codex-ide-protocol-turn-config)
(require 'codex-ide-protocol-events)
(require 'codex-ide)

(defun codex-ide-protocol-turn-config-test--note (session method params)
  "Translate METHOD and PARAMS, record and check the event for SESSION.
Return what recording returned."
  (let ((event (codex-ide-protocol-events-translate method params)))
    (prog1 (codex-ide-protocol-turn-config-record session (car event) (cdr event))
      (codex-ide-protocol-turn-config-check session (car event) (cdr event)))))

(ert-deftest codex-ide-protocol-turn-config-remembers-thread-settings ()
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

(ert-deftest codex-ide-protocol-turn-config-reports-item-model-change ()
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

(ert-deftest codex-ide-protocol-turn-config-warns-on-mismatch-once ()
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

(ert-deftest codex-ide-protocol-turn-config-ignores-other-events ()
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

(ert-deftest codex-ide-protocol-turn-config-mismatch-is-the-last-message ()
  ;; The header refreshes before the config check, so when both report a
  ;; problem the echo area is left showing the config mismatch.
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (codex-ide-header-extra-summary-functions
         (list (lambda (_session) (error "Boom"))))
        (messages nil))
    (with-temp-buffer
      (let ((session (make-codex-ide-session :thread-id "t"
                                             :buffer (current-buffer))))
        (codex-ide--session-metadata-put
         session :submitted-turn-config '((model . "gpt-5")))
        (cl-letf (((symbol-function 'message)
                   (lambda (format &rest args)
                     (push (apply #'format format args) messages)))
                  ((symbol-function 'codex-ide-log-message) #'ignore)
                  ((symbol-function 'codex-ide--render-item-completion) #'ignore))
          (codex-ide--handle-notification
           session
           '((method . "item/completed")
             (params . ((threadId . "t")
                        (item . ((id . "i") (type . "agentMessage")
                                 (model . "gpt-4"))))))))))
    (should (string-match-p "Codex header summary failed" (cadr messages)))
    (should (string-match-p "Codex config mismatch" (car messages)))))

(ert-deftest codex-ide-reported-turn-config-reads-nested-containers ()
  ;; Keys come out in a fixed order; the payload itself wins over a
  ;; nested container, and containers are searched in order.
  (should (equal (codex-ide--reported-turn-config
                  '((personality . "terse")
                    (turn . ((model . "gpt-turn")
                             (personality . "chatty")
                             (reasoningEffort . "high")))
                    (config . ((settings . ((serviceTier . "priority")))))
                    (threadSettings . ((approvalPolicy . "never")
                                       (sandboxPolicy . ((type . "readOnly")))))
                    (item . ((approvalsReviewer . "user")))))
                 '((model . "gpt-turn")
                   (serviceTier . "priority")
                   (effort . "high")
                   (approvalPolicy . "never")
                   (approvalsReviewer . "user")
                   (sandboxPolicy . ((type . "readOnly")))
                   (personality . "terse"))))
  (should-not (codex-ide--reported-turn-config '((unrelated . 1))))
  (should-not (codex-ide--reported-turn-config nil)))

(ert-deftest codex-ide-extract-model-name-prefers-outer-containers ()
  (should (equal (codex-ide--extract-model-name
                  '((thread . ((modelName . "from-thread")))
                    (turn . ((model . "from-turn")))))
                 "from-thread"))
  ;; Empty names are skipped.
  (should (equal (codex-ide--extract-model-name
                  '((model . "") (item . ((model . "from-item")))))
                 "from-item"))
  ;; Without a config container, the payload's settings are read.
  (should (equal (codex-ide--extract-model-name
                  '((settings . ((model . "from-settings")))))
                 "from-settings"))
  (should (equal (codex-ide--extract-model-name
                  '((effectiveConfig . ((config . ((model . "deep")))))))
                 "deep"))
  (should-not (codex-ide--extract-model-name '((model . 3)))))

(provide 'codex-ide-protocol-turn-config-tests)

;;; codex-ide-protocol-turn-config-tests.el ends here
