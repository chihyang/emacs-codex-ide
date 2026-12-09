;;; codex-ide-renderer-core-tests.el --- Tests for shared renderer primitives -*- lexical-binding: t; -*-

;;; Commentary:

;; Coverage for `codex-ide-renderer-core': link and button keymaps and
;; opening file links.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'subr-x)
(require 'codex-ide-test-fixtures)
(require 'codex-ide)

(ert-deftest codex-ide-renderer-core-link-keymap-binds-other-window-open-commands ()
  (should (eq (lookup-key codex-ide-renderer-link-keymap (kbd "M-<return>"))
              #'codex-ide-renderer-open-file-link-other-window))
  (should (eq (lookup-key codex-ide-renderer-link-keymap (kbd "C-M-j"))
              #'codex-ide-renderer-open-file-link-other-window)))

(ert-deftest codex-ide-renderer-core-button-keymaps-bind-codex-navigation ()
  (should (eq (lookup-key codex-ide-renderer-link-keymap (kbd "TAB"))
              #'codex-ide-renderer-button-nav-forward))
  (should (eq (lookup-key codex-ide-renderer-link-keymap (kbd "<backtab>"))
              #'codex-ide-renderer-button-nav-backward))
  (should (eq (lookup-key codex-ide-renderer-action-button-keymap (kbd "TAB"))
              #'codex-ide-renderer-button-nav-forward))
  (should (eq (lookup-key codex-ide-renderer-action-button-keymap (kbd "<backtab>"))
              #'codex-ide-renderer-button-nav-backward)))

(ert-deftest codex-ide-renderer-core-open-file-link-other-window-uses-other-window-opener ()
  (let ((path (make-temp-file "codex-ide-renderer-link-"))
        (opened-path nil)
        (target-buffer (generate-new-buffer " *codex-ide-renderer-link-target*")))
    (unwind-protect
        (with-temp-buffer
          (add-text-properties
           (progn (insert "link") (point-min))
           (point-max)
           `(codex-ide-path ,path
                            codex-ide-line 2
                            codex-ide-column 3))
          (goto-char (point-min))
          (cl-letf (((symbol-function 'find-file-other-window)
                     (lambda (file)
                       (setq opened-path file)
                       (with-current-buffer target-buffer
                         (erase-buffer)
                         (insert "alpha\nbeta\ngamma\n"))
                       (set-buffer target-buffer)
                       target-buffer)))
            (codex-ide-renderer-open-file-link-other-window nil)
            (should (equal opened-path path))
            (should (eq (current-buffer) target-buffer))
            (should (= (line-number-at-pos) 2))
            (should (= (current-column) 2))))
      (when (buffer-live-p target-buffer)
        (kill-buffer target-buffer))
      (ignore-errors
        (delete-file path)))))

(ert-deftest codex-ide-renderer-core-open-file-link-other-window-is-callable-interactively ()
  (let ((path (make-temp-file "codex-ide-renderer-link-"))
        (opened-path nil)
        (target-buffer (generate-new-buffer " *codex-ide-renderer-link-target*")))
    (unwind-protect
        (with-temp-buffer
          (add-text-properties
           (progn (insert "link") (point-min))
           (point-max)
           `(codex-ide-path ,path
                            codex-ide-line 2
                            codex-ide-column 3))
          (goto-char (point-min))
          (cl-letf (((symbol-function 'find-file-other-window)
                     (lambda (file)
                       (setq opened-path file)
                       (with-current-buffer target-buffer
                         (erase-buffer)
                         (insert "alpha\nbeta\ngamma\n"))
                       (set-buffer target-buffer)
                       target-buffer)))
            (call-interactively #'codex-ide-renderer-open-file-link-other-window)
            (should (equal opened-path path))
            (should (eq (current-buffer) target-buffer))
            (should (= (line-number-at-pos) 2))
            (should (= (current-column) 2))))
      (when (buffer-live-p target-buffer)
        (kill-buffer target-buffer))
      (ignore-errors
        (delete-file path)))))

(provide 'codex-ide-renderer-core-tests)

;;; codex-ide-renderer-core-tests.el ends here
