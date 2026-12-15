;;; codex-ide-claude.el --- Start Claude Code sessions -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; The command that starts a session backed by Claude Code.  The session is
;; then used like a Codex one, with the same commands and keys.

;;; Code:

(require 'codex-ide-claude-protocol)
(require 'codex-ide-session)

(cl-defmethod codex-ide--prepare-backend ((_backend (eql claude)))
  "Ensure that Claude Code can be run."
  (unless (executable-find codex-ide-claude-cli-path)
    (user-error
     "Claude Code not found; install it, or set `codex-ide-claude-cli-path'"))
  (codex-ide--cleanup-dead-sessions)
  (codex-ide--ensure-active-buffer-tracking))

;;;###autoload
(defun codex-ide-claude (&optional choose-directory)
  "Start Claude Code in the current buffer's directory.
With prefix argument CHOOSE-DIRECTORY, prompt for the working directory."
  (interactive "P")
  (let ((default-directory
         (if choose-directory
             (file-name-as-directory
              (read-directory-name
               "Claude working directory: " default-directory nil t))
           default-directory)))
    (codex-ide--start-session 'new 'claude)))

(provide 'codex-ide-claude)

;;; codex-ide-claude.el ends here
