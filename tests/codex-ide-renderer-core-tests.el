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

(ert-deftest codex-ide-renderer-core-parse-web-link-target ()
  (should (equal (codex-ide-renderer-parse-web-link-target
                  "https://example.com/a?b=1")
                 "https://example.com/a?b=1"))
  (should (equal (codex-ide-renderer-parse-web-link-target
                  "<http://example.com>")
                 "http://example.com"))
  (should (equal (codex-ide-renderer-parse-web-link-target "mailto:a@b.org")
                 "mailto:a@b.org"))
  (should-not (codex-ide-renderer-parse-web-link-target "README.md"))
  (should-not (codex-ide-renderer-parse-web-link-target "/tmp/foo.el"))
  (should-not (codex-ide-renderer-parse-web-link-target "javascript:alert(1)")))

(ert-deftest codex-ide-renderer-core-link-properties-tell-file-from-web ()
  (should (equal (plist-get (codex-ide-renderer-link-properties "/tmp/foo.el:3")
                            'codex-ide-path)
                 "/tmp/foo.el"))
  (should (equal (plist-get (codex-ide-renderer-link-properties "https://x.org")
                            'codex-ide-url)
                 "https://x.org"))
  (should-not (codex-ide-renderer-link-properties "README.md")))

(ert-deftest codex-ide-renderer-core-web-link-browses-clicked-button ()
  ;; A click passes the button, which need not be at point.
  (let ((browsed nil))
    (with-temp-buffer
      (insert "before ")
      (let ((start (point)))
        (insert "docs")
        (codex-ide-renderer-make-link-button
         start (point) "https://example.com/docs"
         (codex-ide-renderer-link-properties "https://example.com/docs")))
      (goto-char (point-min))
      (cl-letf (((symbol-function 'browse-url)
                 (lambda (url &rest _) (setq browsed url))))
        (push-button 9)
        (should (equal browsed "https://example.com/docs"))))))

(ert-deftest codex-ide-renderer-core-w-copies-link-targets-only-on-links ()
  (should (eq (lookup-key codex-ide-renderer-link-keymap (kbd "w"))
              #'codex-ide-renderer-copy-link-target))
  (with-temp-buffer
    (insert "See ")
    (insert (codex-ide-renderer-link-label-string "`foo.el`" "/tmp/foo.el#L3C2"))
    (insert " here.")
    (let ((kill-ring nil))
      (goto-char (point-min))
      (search-forward "foo")
      ;; The target as the reply wrote it.
      (codex-ide-renderer-copy-link-target)
      (should (equal (car kill-ring) "/tmp/foo.el#L3C2"))
      (goto-char (point-max))
      (should-error (codex-ide-renderer-copy-link-target) :type 'user-error)
      ;; Text after a link does not take its keymap.
      (should-not (get-text-property (- (point-max) 2) 'keymap)))))

(ert-deftest codex-ide-renderer-core-label-links-copy-as-source-when-whole ()
  (let ((link (codex-ide-renderer-link-label-string
               "`foo.el`" "/tmp/foo.el#L3C2")))
    (should (equal (substring-no-properties link) "foo.el"))
    (should (get-text-property 0 (quote button) link))
    (should (equal (codex-ide-renderer-link-source-string (concat "a " link " b"))
                   "a [`foo.el`](/tmp/foo.el#L3C2) b"))
    (should (equal (substring-no-properties
                    (codex-ide-renderer-link-source-string (substring link 0 3)))
                   "foo"))
    (should-not (codex-ide-renderer-link-label-string "x" "not a target"))))

(provide 'codex-ide-renderer-core-tests)

;;; codex-ide-renderer-core-tests.el ends here
