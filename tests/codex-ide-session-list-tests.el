;;; codex-ide-session-list-tests.el --- Tests for shared session lists -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'codex-ide-session-list)
(require 'codex-ide-agents)

(ert-deftest codex-ide-session-list-current-row-face-follows-hl-line ()
  (should (equal (get 'codex-ide-session-list-current-row-face
                      'face-defface-spec)
                 '((t :inherit hl-line :extend t))))
  (should (eq (face-attribute 'codex-ide-session-list-current-row-face
                              :inherit nil 'default)
              'hl-line))
  (should (eq (face-attribute 'codex-ide-session-list-current-row-face
                              :extend nil 'default)
              t)))

(ert-deftest codex-ide-session-list-highlight-face-stays-buffer-local ()
  (let ((hl-line-face 'highlight)
        (buffer-name " *codex-ide-session-list-face-test*")
        buffer)
    (unwind-protect
        (progn
          (setq buffer
                (codex-ide-session-list--setup
                 buffer-name
                 #'codex-ide-session-list-mode
                 [("Session" 20 t)]
                 (lambda () nil)
                 #'ignore))
          (should (eq hl-line-face 'highlight))
          (with-current-buffer buffer
            (should (local-variable-p 'hl-line-face))
            (should (eq hl-line-face
                        'codex-ide-session-list-current-row-face)))
          (with-temp-buffer
            (should (eq hl-line-face 'highlight))))
      (when (buffer-live-p buffer)
        (kill-buffer buffer)))))

(ert-deftest codex-ide-session-list-modes-turn-off-global-line-numbers ()
  (require 'codex-ide-plugins)
  (require 'codex-ide-skills)
  (let ((was-on global-display-line-numbers-mode))
    (unwind-protect
        (progn
          (global-display-line-numbers-mode 1)
          ;; Lists and the plugin and skill pages number nothing useful.
          (dolist (mode '(codex-ide-session-list-mode
                          codex-ide-agents-mode
                          codex-ide-plugins-detail-mode
                          codex-ide-skills-detail-mode))
            (with-temp-buffer
              (funcall mode)
              (should-not display-line-numbers-mode))))
      (global-display-line-numbers-mode (if was-on 1 -1)))))

(provide 'codex-ide-session-list-tests)

;;; codex-ide-session-list-tests.el ends here
