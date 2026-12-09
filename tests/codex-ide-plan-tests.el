;;; codex-ide-plan-tests.el --- Tests for codex-ide plan mode -*- lexical-binding: t; -*-

;;; Commentary:

;; Focused tests for session-local collaboration mode state.

;;; Code:

(require 'ert)
(require 'codex-ide)

(ert-deftest codex-ide-plan-defaults-to-default-mode-per-session ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session-a (make-codex-ide-session))
        (session-b (make-codex-ide-session)))
    (should (eq (codex-ide-plan-mode session-a) 'default))
    (should-not (codex-ide-plan-mode-p session-a))
    (codex-ide-plan-enable session-a)
    (should (codex-ide-plan-mode-p session-a))
    (should-not (codex-ide-plan-mode-p session-b))))

(ert-deftest codex-ide-plan-set-mode-validates-and-emits-changes ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session))
        events)
    (let ((codex-ide-session-event-hook
           (list (lambda (event event-session payload)
                   (push (list event event-session payload) events)))))
      (should (eq (codex-ide-plan-enable session) 'plan))
      (should (eq (codex-ide-plan-enable session) 'plan)))
    (should (equal events
                   (list
                    (list 'collaboration-mode-changed
                          session
                          '(:old-mode default :mode plan)))))
    (should-error (codex-ide-plan-set-mode 'invalid session) :type 'error)))

(ert-deftest codex-ide-plan-toggle-and-reset-return-resulting-mode ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (should (eq (codex-ide-plan-toggle session) 'plan))
    (should (eq (codex-ide-plan-toggle session) 'default))
    (codex-ide-plan-enable session)
    (should (eq (codex-ide-plan-reset session) 'default))
    (should-not (codex-ide-plan-mode-selected-p session))
    (should-not (codex-ide-plan-mode-p session))))

(ert-deftest codex-ide-plan-normalizes-and-selects-server-presets ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (should-not (codex-ide-plan-presets-loaded-p session))
    (codex-ide-plan-set-presets
     (codex-ide-protocol-payloads-collaboration-modes
     [((name . "Plan")
       (mode . "plan")
       (model . "gpt-plan")
       (reasoning_effort . "high"))
      ((name . "DEFAULT")
       (mode . :json-null)
       (model . "gpt-default")
       (reasoning_effort . "medium"))
      ((name . ""))
      ((mode . "plan"))])
     session)
    (should (codex-ide-plan-presets-loaded-p session))
    (let ((plan (codex-ide-plan-preset session 'plan))
          (default (codex-ide-plan-preset session 'default)))
      (should (equal (codex-ide-plan-preset-model plan) "gpt-plan"))
      (should (equal (codex-ide-plan-preset-reasoning-effort plan) "high"))
      (should (equal (codex-ide-plan-preset-model default) "gpt-default"))
      (should (equal (plist-get default :mode) nil)))))

(ert-deftest codex-ide-plan-caches-reasoning-effort-override-from-config ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (should-not
     (codex-ide-plan-reasoning-effort-override-loaded-p session))
    (should
     (equal
      (codex-ide-plan-set-reasoning-effort-override
       (codex-ide-protocol-payloads-plan-reasoning-effort
        '((config . ((plan_mode_reasoning_effort . "none")))))
       session)
      "none"))
    (should (codex-ide-plan-reasoning-effort-override-loaded-p session))
    (should
     (equal (codex-ide-plan-reasoning-effort-override session) "none"))
    (should-not
     (codex-ide-plan-set-reasoning-effort-override
      (codex-ide-protocol-payloads-plan-reasoning-effort
       '((config . ((plan_mode_reasoning_effort . "")))))
      session))
    (should-not (codex-ide-plan-reasoning-effort-override session))))

(ert-deftest codex-ide-plan-collaboration-mode-follows-explicit-state ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (should-not
     (codex-ide--collaboration-mode-param session "gpt-test" "high"))
    (codex-ide-plan-enable session)
    (should
     (equal
      (codex-ide--collaboration-mode-param session "gpt-test" "high")
      '((mode . "plan")
        (settings
         (model . "gpt-test")
         (reasoning_effort . "high")
         (developer_instructions . :json-null)))))
    (codex-ide-plan-disable session)
    (should (equal (alist-get
                    'mode
                    (codex-ide--collaboration-mode-param
                     session "gpt-test" "high"))
                   "default"))))

(ert-deftest codex-ide-plan-turn-start-includes-selected-collaboration-mode ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (codex-ide-model "gpt-test")
        (codex-ide-reasoning-effort "high")
        (session (make-codex-ide-session)))
    (should-not
     (alist-get 'collaborationMode
                (codex-ide--turn-start-params session "thread-1" '((input . [])))))
    (codex-ide-plan-enable session)
    (codex-ide-plan-set-presets nil session)
    (codex-ide-plan-set-reasoning-effort-override nil session)
    (should
     (equal
      (alist-get 'collaborationMode
                 (codex-ide--turn-start-params
                  session "thread-1" '((input . []))))
      '((mode . "plan")
        (settings
         (model . "gpt-test")
         (reasoning_effort . "high")
         (developer_instructions . :json-null)))))
    (codex-ide-plan-disable session)
    (should (equal (alist-get
                    'mode
                    (alist-get 'collaborationMode
                               (codex-ide--turn-start-params
                                session "thread-1" '((input . [])))))
                   "default"))))

(ert-deftest codex-ide-plan-turn-start-resolves-server-default-model ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (codex-ide-model nil)
        (session (make-codex-ide-session)))
    (codex-ide-plan-enable session)
    (codex-ide-plan-set-presets nil session)
    (codex-ide-plan-set-reasoning-effort-override nil session)
    (cl-letf (((symbol-function 'codex-ide--default-model-name)
               (lambda (model-session)
                 (should (eq model-session session))
                 "server-default")))
      (should
       (equal
        (alist-get
         'model
         (alist-get
          'settings
          (alist-get 'collaborationMode
                     (codex-ide--turn-start-params
                      session "thread-1" '((input . []))))))
        "server-default")))))

(ert-deftest codex-ide-plan-turn-start-applies-plan-reasoning-override ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (codex-ide-model "configured-model")
        (codex-ide-reasoning-effort "low")
        (session (make-codex-ide-session))
        (list-calls 0)
        (config-calls 0))
    (cl-letf (((symbol-function 'codex-ide--list-collaboration-modes)
               (lambda (preset-session)
                 (should (eq preset-session session))
                 (cl-incf list-calls)
                 (codex-ide-protocol-payloads-collaboration-modes
                  '(((name . "Plan")
                     (mode . "plan")
                     (model . "plan-model")
                     (reasoning_effort . "xhigh"))
                    ((name . "Default")
                     (mode . "default")
                     (model . "default-model")
                     (reasoning_effort . "medium"))))))
              ((symbol-function 'codex-ide--config-read)
               (lambda (config-session)
                 (should (eq config-session session))
                 (cl-incf config-calls)
                 '((config
                    . ((plan_mode_reasoning_effort . "none")))))))
      (codex-ide-plan-enable session)
      (let* ((params (codex-ide--turn-start-params
                      session "thread-1" '((input . []))))
             (settings (alist-get 'settings
                                  (alist-get 'collaborationMode params))))
        (should (equal (alist-get 'model params) "plan-model"))
        (should (equal (alist-get 'effort params) "none"))
        (should (equal (alist-get 'model settings) "plan-model"))
        (should (equal (alist-get 'reasoning_effort settings) "none")))
      (codex-ide-plan-disable session)
      (let ((params (codex-ide--turn-start-params
                     session "thread-1" '((input . [])))))
        (should (equal (alist-get 'model params) "default-model"))
        (should (equal (alist-get 'effort params) "medium")))
      (should (= list-calls 1))
      (should (= config-calls 1)))))

(ert-deftest codex-ide-plan-turn-start-uses-preset-when-override-is-unset ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (codex-ide-model "configured-model")
        (codex-ide-reasoning-effort "low")
        (session (make-codex-ide-session)))
    (codex-ide-plan-enable session)
    (codex-ide-plan-set-presets
     '((:name "Plan" :mode plan :model "plan-model" :reasoning-effort "high"))
     session)
    (cl-letf (((symbol-function 'codex-ide--config-read)
               (lambda (_session) '((config . ())))))
      (let ((params (codex-ide--turn-start-params
                     session "thread-1" '((input . [])))))
        (should (equal (alist-get 'effort params) "high"))
        (should
         (equal
          (alist-get
           'reasoning_effort
           (alist-get 'settings (alist-get 'collaborationMode params)))
          "high"))))))

(ert-deftest codex-ide-plan-turn-start-falls-back-when-preset-list-fails ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (codex-ide-model "configured-model")
        (codex-ide-reasoning-effort "high")
        (session (make-codex-ide-session))
        (list-calls 0)
        (config-calls 0))
    (codex-ide-plan-enable session)
    (cl-letf (((symbol-function 'codex-ide--list-collaboration-modes)
               (lambda (_session)
                 (cl-incf list-calls)
                 (error "Unsupported method")))
              ((symbol-function 'codex-ide--config-read)
               (lambda (_session)
                 (cl-incf config-calls)
                 (error "Unsupported config field")))
              ((symbol-function 'codex-ide-log-message) #'ignore))
      (dotimes (_ 2)
        (let ((params (codex-ide--turn-start-params
                       session "thread-1" '((input . [])))))
          (should (equal (alist-get 'model params) "configured-model"))
          (should (equal (alist-get 'effort params) "high"))))
      (should (= list-calls 1))
      (should (= config-calls 1)))))

(ert-deftest codex-ide-plan-syncs-resume-and-settings-payloads ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (should
     (eq (codex-ide-plan-sync-from-server
          session
          (codex-ide-protocol-payloads-collaboration-mode
           '((collaborationMode . ((mode . "plan") (settings . ())))))
          t)
         'plan))
    (should (codex-ide-plan-mode-p session))
    (should
     (eq (codex-ide-plan-sync-from-server
          session
          (codex-ide-protocol-payloads-collaboration-mode
           '((threadSettings
              . ((collaborationMode
                  . ((mode . "default") (settings . ()))))))))
         'default))
    (should-not (codex-ide-plan-mode-p session))))

(ert-deftest codex-ide-plan-sync-preserves-pending-local-choice ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (codex-ide-plan-enable session)
    (should
     (eq (codex-ide-plan-sync-from-server
          session 'default)
         'plan))
    (should (codex-ide-plan-mode-p session))
    (should
     (eq (codex-ide-plan-sync-from-server
          session 'plan)
         'plan))
    (should-not
     (codex-ide--session-metadata-get
      session codex-ide-plan--pending-key))))

(ert-deftest codex-ide-plan-syncs-thread-settings-notification ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session :thread-id "thread-1")))
    (cl-letf (((symbol-function 'codex-ide-log-message) #'ignore)
              ((symbol-function 'codex-ide--update-header-line) #'ignore)
              ((symbol-function 'codex-ide--check-reported-turn-config) #'ignore))
      (codex-ide--handle-notification
       session
       '((method . "thread/settings/updated")
         (params
          . ((threadId . "thread-1")
             (threadSettings
              . ((collaborationMode
                  . ((mode . "plan") (settings . ()))))))))))
    (should (codex-ide-plan-mode-p session))))

(provide 'codex-ide-plan-tests)

;;; codex-ide-plan-tests.el ends here
