;;; codex-ide-header-tests.el --- Tests for session headers -*- lexical-binding: t; -*-

;;; Commentary:

;; Focused tests for persistent session header state.

;;; Code:

(require 'ert)
(require 'codex-ide)

(ert-deftest codex-ide-header-line-shows-default-collaboration-mode ()
  (let* ((codex-ide--session-metadata (make-hash-table :test 'eq))
         (buffer (generate-new-buffer " *codex-header-test*"))
         (session (make-codex-ide-session :buffer buffer)))
    (unwind-protect
        (cl-letf (((symbol-function 'codex-ide--get-active-buffer-context)
                   (lambda () nil))
                  ((symbol-function 'codex-ide--format-model-summary)
                   (lambda (&optional _session) nil)))
          (codex-ide--update-header-line session)
          (with-current-buffer buffer
            (should
             (equal (substring-no-properties header-line-format)
                    " Focus: none | Mode: Default | Permissions: Ask"))))
      (kill-buffer buffer))))

(ert-deftest codex-ide-header-line-refreshes-when-collaboration-mode-changes ()
  (let* ((codex-ide--session-metadata (make-hash-table :test 'eq))
         (buffer (generate-new-buffer " *codex-header-event-test*"))
         (session (make-codex-ide-session :buffer buffer)))
    (unwind-protect
        (cl-letf (((symbol-function 'codex-ide--get-active-buffer-context)
                   (lambda () nil))
                  ((symbol-function 'codex-ide--format-model-summary)
                   (lambda (&optional _session) nil)))
          (codex-ide--update-header-line session)
          (codex-ide-plan-enable session)
          (with-current-buffer buffer
            (should
             (equal (substring-no-properties header-line-format)
                    " Focus: none | Mode: Plan | Permissions: Ask"))))
      (kill-buffer buffer))))

(provide 'codex-ide-header-tests)

;;; codex-ide-header-tests.el ends here
