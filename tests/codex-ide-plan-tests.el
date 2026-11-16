;;; codex-ide-plan-tests.el --- Tests for codex-ide plan mode -*- lexical-binding: t; -*-

;;; Commentary:

;; Focused tests for session-local collaboration mode state.

;;; Code:

(require 'ert)
(require 'codex-ide-config)
(require 'codex-ide-plan)
(require 'codex-ide-transcript)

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

(ert-deftest codex-ide-plan-collaboration-mode-follows-explicit-state ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (should-not
     (codex-ide-plan-collaboration-mode session "gpt-test" "high"))
    (codex-ide-plan-enable session)
    (should
     (equal
      (codex-ide-plan-collaboration-mode session "gpt-test" "high")
      '((mode . "plan")
        (settings
         (model . "gpt-test")
         (reasoning_effort . "high")
         (developer_instructions . :json-null)))))
    (codex-ide-plan-disable session)
    (should (equal (alist-get
                    'mode
                    (codex-ide-plan-collaboration-mode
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

(provide 'codex-ide-plan-tests)

;;; codex-ide-plan-tests.el ends here
