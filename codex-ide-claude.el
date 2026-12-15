;;; codex-ide-claude.el --- Start Claude Code sessions -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; The commands for Claude Code: starting a session, which is then used like a
;; Codex one, with the same commands and keys, and managing Claude's skills and
;; plugins, in the same browsers as Codex's.

;;; Code:

(require 'codex-ide-claude-extensions)
(require 'codex-ide-claude-protocol)
(require 'codex-ide-claude-store)
(require 'codex-ide-delete-session-thread)
(require 'codex-ide-session)

(autoload 'codex-ide-plugins--open "codex-ide-plugins")
(autoload 'codex-ide-skills--open "codex-ide-skills")

(cl-defmethod codex-ide--prepare-backend ((_backend (eql claude)))
  "Ensure that Claude Code can be run."
  (unless (executable-find codex-ide-claude-cli-path)
    (user-error
     "Claude Code not found; install it, or set `codex-ide-claude-cli-path'"))
  (codex-ide--cleanup-dead-sessions)
  (codex-ide--ensure-active-buffer-tracking))

(cl-defmethod codex-ide--backend-available-p ((_backend (eql claude)))
  "Return non-nil when Claude Code is installed."
  (and (executable-find codex-ide-claude-cli-path) t))

(cl-defmethod codex-ide--backend-query-session ((_backend (eql claude))
                                                directory)
  "Return a session in DIRECTORY to ask about Claude's conversations.
They are read from files, so it has no process."
  (codex-ide--make-backend-session
   'claude
   :directory (codex-ide--normalize-directory
               (or directory (codex-ide--get-working-directory)))
   :query-only t))

(cl-defmethod codex-ide--backend-home ((_backend (eql claude)))
  "Return where Claude stores its conversations."
  (codex-ide-claude-store-directory))

(cl-defmethod codex-ide--archive-problem ((_backend (eql claude)))
  "Say that Claude cannot archive."
  "Claude sessions cannot be archived")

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

;;;###autoload
(defun codex-ide-claude-skills ()
  "Manage Claude Code's skills for the current project.
They are switched on and off for all projects."
  (interactive)
  (codex-ide--prepare-backend 'claude)
  (codex-ide-skills--open 'claude))

;;;###autoload
(defun codex-ide-claude-plugins ()
  "Browse Claude Code's plugins for the current project.
They are installed for all projects."
  (interactive)
  (codex-ide--prepare-backend 'claude)
  (codex-ide-plugins--open 'claude))

(provide 'codex-ide-claude)

;;; codex-ide-claude.el ends here
