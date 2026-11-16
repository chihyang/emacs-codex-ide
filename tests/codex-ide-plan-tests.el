;;; codex-ide-plan-tests.el --- Tests for codex-ide plan mode -*- lexical-binding: t; -*-

;;; Commentary:

;; Focused tests for session-local collaboration mode state.

;;; Code:

(require 'ert)
(require 'codex-ide-plan)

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
    (should-not (codex-ide-plan-mode-p session))))

(provide 'codex-ide-plan-tests)

;;; codex-ide-plan-tests.el ends here
