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

(ert-deftest codex-ide-session-list-space-shows-then-scrolls-details ()
  (let ((details (get-buffer-create " *codex-ide-test-details*"))
        shown scrolled)
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (with-temp-buffer
            (codex-ide-session-list-mode)
            (setq tabulated-list-format [("Name" 10 t)]
                  tabulated-list-entries
                  (list (list 'one (vector "one")) (list 'two (vector "two"))))
            (tabulated-list-init-header)
            (tabulated-list-print)
            (goto-char (point-min))
            (setq-local codex-ide-session-list-detail-function
                        (lambda ()
                          (interactive)
                          (push (tabulated-list-get-id) shown)
                          (pop-to-buffer details)))
            (let ((list-window (selected-window)))
              (cl-letf (((symbol-function 'scroll-up-command)
                         (lambda (&rest _) (push (current-buffer) scrolled))))
                ;; SPC shows the row's details and keeps point in the list ...
                (codex-ide-session-list-show-or-scroll-up)
                (should (equal shown '(one)))
                (should (eq (selected-window) list-window))
                (should (get-buffer-window details))
                ;; ... then scrolls them while they show that row.
                (codex-ide-session-list-show-or-scroll-up)
                (should (equal shown '(one)))
                (should (equal scrolled (list details)))
                ;; n and p update the visible details, as in the log.
                (should (eq (key-binding (kbd "n"))
                            #'codex-ide-session-list-next))
                (codex-ide-session-list-next)
                (should (equal shown '(two one)))
                (should (eq (selected-window) list-window))
                (codex-ide-session-list-previous)
                (should (equal shown '(one two one)))
                ;; Without a visible details window, n only moves.
                (delete-other-windows)
                (codex-ide-session-list-next)
                (should (equal (tabulated-list-get-id) 'two))
                (should (equal shown '(one two one)))))))
      (kill-buffer details))))

(ert-deftest codex-ide-session-list-put-mark-skips-rows-silently ()
  (with-temp-buffer
    (codex-ide-session-list-mode)
    (setq tabulated-list-format [("Name" 10 t)]
          tabulated-list-padding 2
          tabulated-list-entries
          (list (list 'one (vector "one")) (list 'two (vector "two"))))
    (tabulated-list-init-header)
    (tabulated-list-print)
    (goto-char (point-min))
    (codex-ide-session-list-put-mark nil ?K)
    (should (equal (tabulated-list-get-id) 'two))
    (goto-char (point-min))
    (should (eq (char-after) ?\s))
    (codex-ide-session-list-put-mark t ?K)
    (goto-char (point-min))
    (should (eq (char-after) ?K))))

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
