;;; codex-ide-slash-command.el --- Slash command helpers for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; This module owns the prompt slash-command registry, completion, and
;; dispatch helpers.  It intentionally does not own transcript mutation or
;; session mode setup; callers pass prompt/session state in at the boundary.
;;
;; The registry is the same for every backend.  What a command needs is in
;; `codex-ide-slash-command--requirements', and the commands that need what
;; the session's backend does not have are not offered there.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-config)
(require 'codex-ide-core)
(require 'codex-ide-plan)

(autoload 'codex-ide-agents "codex-ide-agents" nil t)
(autoload 'codex-ide-compact "codex-ide-compaction" nil t)
(autoload 'codex-ide--fork-thread-id "codex-ide-protocol")
(autoload 'codex-ide--backend-slash-commands "codex-ide-protocol")
(autoload 'codex-ide--backend-slash-command-p "codex-ide-protocol")
(autoload 'codex-ide--show-or-resume-thread "codex-ide-session")
(autoload 'codex-ide-change-working-directory "codex-ide-session" nil t)
(autoload 'codex-ide-subagents "codex-ide-subagents" nil t)
(autoload 'codex-ide-session-buffer-list "codex-ide-session-buffer-list" nil t)
(autoload 'codex-ide-session-diff-open "codex-ide-diff-view" nil t)
(autoload 'codex-ide-loop-jump-or-create "codex-ide-loop" nil t)
(autoload 'codex-ide-sessions "codex-ide-agents" nil t)
(autoload 'codex-ide-skills "codex-ide-skills" nil t)
(autoload 'codex-ide-plugins "codex-ide-plugins" nil t)
(autoload 'codex-ide-show-session-status "codex-ide-session-status" nil t)
(autoload 'codex-ide-set-permissions "codex-ide-settings" nil t)
(autoload 'codex-ide-settings-change "codex-ide-settings")
(autoload 'codex-ide-settings-supported-p "codex-ide-settings")
(autoload 'codex-ide-agent-config-menu "codex-ide-transient" nil t)
(autoload 'codex-ide-submit "codex-ide-transcript" nil t)

(defgroup codex-ide-slash-command nil
  "Slash command support for Codex IDE prompts."
  :group 'codex-ide)

(defconst codex-ide-slash-command--loop-entry
  '("loop" codex-ide-loop-jump-or-create
    "Jump to or create this session's loop buffer.")
  "Default slash command entry for Codex loop buffers.")

(defconst codex-ide-slash-command--agents-entry
  '("agents" codex-ide-agents
    "Browse sessions across all working directories.")
  "Default slash command entry for the global agents browser.")

(defconst codex-ide-slash-command--compact-entry
  '("compact" codex-ide-compact
    "Compact the current session's conversation context.")
  "Default slash command entry for explicit context compaction.")

(defconst codex-ide-slash-command--cd-entry
  '("cd" codex-ide-change-working-directory
    "Change this session's working directory.")
  "Default slash command entry for changing the working directory.")

(defconst codex-ide-slash-command--fork-entry
  '("fork" codex-ide-slash-command-fork
    "Fork this session's complete history and open the new thread.")
  "Default slash command entry for forking the current session.")

(defconst codex-ide-slash-command--plan-entry
  '("plan" codex-ide-slash-command-toggle-plan
    "Toggle Plan mode for this session.")
  "Default slash command entry for Plan mode.")

(defconst codex-ide-slash-command--permissions-entry
  '("permissions" codex-ide-set-permissions
    "Choose what this session's agent may do without asking.")
  "Default slash command entry for the permission level.")

(defconst codex-ide-slash-command--settings-entry
  '("settings" codex-ide-agent-config-menu
    "Open the menu with all settings of this session's agent.")
  "Default slash command entry for the settings menu.")

(defconst codex-ide-slash-command--subagents-entry
  '("subagents" codex-ide-subagents
    "Switch among this session's subagents.")
  "Default slash command entry for switching among subagents.")

(defconst codex-ide-slash-command--status-entry
  '("status" codex-ide-show-session-status
    "Show detailed status for the current session.")
  "Default slash command entry for current-session status.")

(defconst codex-ide-slash-command--skills-entry
  '("skills" codex-ide-slash-command-skills
    "Browse and manage the skills of this session's agent.")
  "Default slash command entry for the skills browser.")

(defconst codex-ide-slash-command--plugins-entry
  '("plugins" codex-ide-slash-command-plugins
    "Browse and manage the plugins of this session's agent.")
  "Default slash command entry for the plugins browser.")

(defcustom codex-ide-slash-commands
  `(,codex-ide-slash-command--agents-entry
    ("buffers" codex-ide-session-buffer-list "List live session buffers.")
    ,codex-ide-slash-command--cd-entry
    ,codex-ide-slash-command--compact-entry
    ("diff" codex-ide-session-diff-open "Open the session diff view.")
    ("fast" codex-ide-slash-command-toggle-fast
     "Toggle fast mode for this session.")
    ,codex-ide-slash-command--fork-entry
    ,codex-ide-slash-command--loop-entry
    ("model" codex-ide-slash-command-set-model
     "Set the model and reasoning effort for this session.")
    ,codex-ide-slash-command--permissions-entry
    ,codex-ide-slash-command--plan-entry
    ,codex-ide-slash-command--plugins-entry
    ("reasoning" codex-ide-slash-command-set-reasoning-effort
     "Set the reasoning effort for this session.")
    ("sessions" codex-ide-sessions "List this directory's sessions.")
    ,codex-ide-slash-command--settings-entry
    ,codex-ide-slash-command--skills-entry
    ,codex-ide-slash-command--status-entry
    ,codex-ide-slash-command--subagents-entry)
  "Slash command registry.

Each entry is a list of the form (NAME COMMAND DESCRIPTION), where NAME is the
slash command name without its leading slash, COMMAND is an interactive command
symbol, and DESCRIPTION is shown in completion annotations."
  :type '(repeat (list (string :tag "Slash command name")
                       (function :tag "Interactive command")
                       (string :tag "Description")))
  :group 'codex-ide-slash-command)

(defun codex-ide-slash-command--ensure-core-entries ()
  "Ensure newer core commands are present after reloading older defaults."
  (when (and (assoc "buffers" codex-ide-slash-commands)
             (assoc "diff" codex-ide-slash-commands)
             (assoc "sessions" codex-ide-slash-commands))
    (unless (assoc "loop" codex-ide-slash-commands)
      (setq codex-ide-slash-commands
            (append codex-ide-slash-commands
                    (list codex-ide-slash-command--loop-entry))))
    (unless (assoc "agents" codex-ide-slash-commands)
      (setq codex-ide-slash-commands
            (append codex-ide-slash-commands
                    (list codex-ide-slash-command--agents-entry))))
    (unless (assoc "compact" codex-ide-slash-commands)
      (setq codex-ide-slash-commands
            (append codex-ide-slash-commands
                    (list codex-ide-slash-command--compact-entry))))
    (unless (assoc "cd" codex-ide-slash-commands)
      (setq codex-ide-slash-commands
            (append codex-ide-slash-commands
                    (list codex-ide-slash-command--cd-entry))))
    (unless (assoc "fork" codex-ide-slash-commands)
      (setq codex-ide-slash-commands
            (append codex-ide-slash-commands
                    (list codex-ide-slash-command--fork-entry))))
    (unless (assoc "plan" codex-ide-slash-commands)
      (setq codex-ide-slash-commands
            (append codex-ide-slash-commands
                    (list codex-ide-slash-command--plan-entry))))
    (unless (assoc "permissions" codex-ide-slash-commands)
      (setq codex-ide-slash-commands
            (append codex-ide-slash-commands
                    (list codex-ide-slash-command--permissions-entry))))
    (unless (assoc "settings" codex-ide-slash-commands)
      (setq codex-ide-slash-commands
            (append codex-ide-slash-commands
                    (list codex-ide-slash-command--settings-entry))))
    (unless (assoc "status" codex-ide-slash-commands)
      (setq codex-ide-slash-commands
            (append codex-ide-slash-commands
                    (list codex-ide-slash-command--status-entry))))
    (unless (assoc "skills" codex-ide-slash-commands)
      (setq codex-ide-slash-commands
            (append codex-ide-slash-commands
                    (list codex-ide-slash-command--skills-entry))))
    (unless (assoc "plugins" codex-ide-slash-commands)
      (setq codex-ide-slash-commands
            (append codex-ide-slash-commands
                    (list codex-ide-slash-command--plugins-entry))))
    (unless (assoc "subagents" codex-ide-slash-commands)
      (setq codex-ide-slash-commands
            (append codex-ide-slash-commands
                    (list codex-ide-slash-command--subagents-entry))))))

(codex-ide-slash-command--ensure-core-entries)

(defun codex-ide-slash-command--current-session ()
  "Return the current Codex session for a slash command."
  (or (and (boundp 'codex-ide--session) codex-ide--session)
      (codex-ide--get-default-session-for-current-buffer)
      (user-error "No Codex session available")))

;;;###autoload
(defun codex-ide-slash-command-set-model (&optional model reasoning-effort)
  "Set the Codex model and reasoning effort for the current session."
  (interactive)
  (let ((session (codex-ide-slash-command--current-session)))
    (codex-ide-set-model-and-reasoning-effort
     model
     reasoning-effort
     'this-session
     session)))

;;;###autoload
(defun codex-ide-slash-command-set-reasoning-effort (&optional value)
  "Set the reasoning effort for the current session."
  (interactive)
  (codex-ide-settings-change
   'reasoning-effort
   :value value
   :session (codex-ide-slash-command--current-session)))

;;;###autoload
(defun codex-ide-slash-command-toggle-fast ()
  "Toggle fast mode for the current session."
  (interactive)
  (let* ((session (codex-ide-slash-command--current-session))
         (value (if (equal (codex-ide-config-effective-value 'fast session)
                           "on")
                    "off"
                  "on")))
    (codex-ide-settings-change 'fast :value value :session session)))

;;;###autoload
(defun codex-ide-slash-command-toggle-plan ()
  "Toggle Plan mode for the current session."
  (interactive)
  (let* ((session (codex-ide-slash-command--current-session))
         (mode (codex-ide-plan-toggle session)))
    (message "%s Plan mode %s for this session"
             (codex-ide--agent-name session)
             (if (eq mode 'plan) "enabled" "disabled"))
    mode))

;;;###autoload
(defun codex-ide-slash-command-fork ()
  "Confirm, fork, and open the current Codex session."
  (interactive)
  (let* ((session (codex-ide-slash-command--current-session))
         (thread-id (codex-ide-session-thread-id session))
         (recorded-directory (codex-ide-session-directory session))
         (agent (codex-ide--agent-name session)))
    (unless (and (stringp thread-id) (not (string-empty-p thread-id)))
      (user-error "Current %s session has no thread to fork" agent))
    (unless (and (stringp recorded-directory)
                 (not (string-empty-p recorded-directory)))
      (user-error "Cannot fork this %s session; it has no working directory"
                  agent))
    (let ((directory (file-name-as-directory
                      (expand-file-name recorded-directory))))
      (unless (file-accessible-directory-p directory)
        (user-error "Cannot fork this %s session; directory is unavailable: %s"
                    agent
                    (abbreviate-file-name directory)))
      (if (yes-or-no-p (format "Fork %s session %s? " agent thread-id))
          (let ((forked-id (codex-ide--fork-thread-id session thread-id)))
            (codex-ide--show-or-resume-thread forked-id directory)
            (message "Forked %s session %s as %s"
                     agent thread-id forked-id)
            forked-id)
        (message "Fork canceled")
        nil))))

(defun codex-ide-slash-command-skills ()
  "Manage the skills of the current session's agent."
  (interactive)
  (codex-ide-skills (codex-ide--session-for-current-buffer)))

(defun codex-ide-slash-command-plugins ()
  "Browse the plugins of the current session's agent."
  (interactive)
  (codex-ide-plugins (codex-ide--session-for-current-buffer)))

(defun codex-ide-slash-command--entry-name (entry)
  "Return slash command ENTRY's name."
  (nth 0 entry))

(defun codex-ide-slash-command--entry-command (entry)
  "Return slash command ENTRY's command symbol."
  (nth 1 entry))

(defun codex-ide-slash-command--entry-description (entry)
  "Return slash command ENTRY's description."
  (nth 2 entry))

(defun codex-ide-slash-command-entry-argument-hint (entry)
  "Return the hint for the arguments of slash command ENTRY, or nil."
  (nth 3 entry))

(defconst codex-ide-slash-command--requirements
  '((codex-ide-compact . (:feature compact))
    (codex-ide-plugins . (:feature plugins))
    (codex-ide-skills . (:feature manage-skills))
    (codex-ide-slash-command-plugins . (:feature plugins))
    (codex-ide-slash-command-skills . (:feature manage-skills))
    (codex-ide-subagents . (:feature subagents))
    (codex-ide-set-permissions . (:setting permissions))
    (codex-ide-slash-command-set-model . (:setting model))
    (codex-ide-slash-command-set-reasoning-effort
     . (:setting reasoning-effort))
    (codex-ide-slash-command-toggle-fast . (:setting fast)))
  "What the commands of slash commands need from a session's backend.
Each element is (COMMAND . NEED), where NEED is (:feature FEATURE), as in
`codex-ide-session-supports-p', or (:setting KEY), as in
`codex-ide-settings-supported-p'.  Other commands need nothing.")

(defun codex-ide-slash-command-supported-p (entry &optional session)
  "Return non-nil when SESSION's backend has what ENTRY's command needs."
  (pcase (alist-get (codex-ide-slash-command--entry-command entry)
                    codex-ide-slash-command--requirements)
    (`(:feature ,feature) (codex-ide-session-supports-p session feature))
    (`(:setting ,key) (codex-ide-settings-supported-p key session))
    (_ t)))

(defun codex-ide-slash-command--backend-entries (session)
  "Return SESSION's native commands that do not collide with local names.
Each is (NAME nil DESCRIPTION HINT): the agent runs it, not an Emacs command,
and HINT describes its arguments, or is nil."
  (delq nil
        (mapcar (lambda (command)
                  (let ((name (plist-get command :name)))
                    (unless (codex-ide-slash-command-lookup name)
                      (list name nil (plist-get command :description)
                            (plist-get command :argument-hint)))))
                (codex-ide--backend-slash-commands session))))

(defun codex-ide-slash-command-names (&optional session)
  "Return the names of the slash commands that SESSION's backend supports."
  (mapcar #'codex-ide-slash-command--entry-name
          (append (seq-filter (lambda (entry)
                                (codex-ide-slash-command-supported-p
                                 entry session))
                              codex-ide-slash-commands)
                  (codex-ide-slash-command--backend-entries session))))

(defun codex-ide-slash-command-lookup (name)
  "Return the slash command entry for NAME, or nil."
  (cl-find name codex-ide-slash-commands
           :key #'codex-ide-slash-command--entry-name
           :test #'string=))

(defun codex-ide-slash-command-read (&optional session)
  "Read a slash command for SESSION with native minibuffer completion."
  (let* ((backend-entries (codex-ide-slash-command--backend-entries session))
         (names (codex-ide-slash-command-names session))
         (table
          (lambda (string predicate action)
            (if (eq action 'metadata)
                `(metadata
                  (category . codex-slash-command)
                  ,@(when backend-entries '((display-sort-function . identity)))
                  (annotation-function
                   . ,(lambda (name)
                        (when-let* ((entry
                                    (or (codex-ide-slash-command-lookup name)
                                        (assoc name backend-entries)))
                                   (details
                                    (delq nil
                                          (list
                                           (codex-ide-slash-command-entry-argument-hint
                                            entry)
                                           (codex-ide-slash-command--entry-description
                                            entry)))))
                          (concat "  " (string-join details "  "))))))
              (complete-with-action action names string predicate))))
         (name (completing-read
                (format "%s command: /"
                        (if session (codex-ide--agent-name session) "Codex"))
                table nil t)))
    (or (codex-ide-slash-command-lookup name)
        (assoc name backend-entries))))

(defun codex-ide-slash-command--parse (prompt)
  "Parse PROMPT as a slash command.
Return nil when PROMPT does not begin with a slash after trimming outer
whitespace.  Otherwise return a plist with :name, :display, and :extra."
  (let ((text (string-trim prompt)))
    (when (string-prefix-p "/" text)
      (if (string-match "\\`/\\([^[:space:]]*\\)" text)
          (let ((name (match-string 1 text))
                (extra (string-trim (substring text (match-end 0)))))
            (list :name name
                  :display (concat "/" name)
                  :extra extra))
        (list :name ""
              :display "/"
              :extra "")))))

(defun codex-ide-slash-command-prompt-p (prompt)
  "Return non-nil when PROMPT begins with a slash command marker."
  (and (codex-ide-slash-command--parse prompt) t))

(defun codex-ide-slash-command-exact-p (prompt)
  "Return non-nil when PROMPT is exactly a registered slash command."
  (when-let* ((parsed (codex-ide-slash-command--parse prompt)))
    (let ((name (plist-get parsed :name))
          (extra (plist-get parsed :extra)))
      (and (not (string-empty-p name))
           (string-empty-p extra)
           (codex-ide-slash-command-lookup name)))))

(defun codex-ide-slash-command-resolve-prompt (prompt &optional session)
  "Return the local command entry for slash command PROMPT in SESSION.
Native commands pass through as user input.  Signal a user error for
unrecognized slash commands, those SESSION's backend does not support, or
unsupported arguments."
  (when-let* ((parsed (codex-ide-slash-command--parse prompt)))
    (let* ((name (plist-get parsed :name))
           (display (plist-get parsed :display))
           (extra (plist-get parsed :extra))
           (entry (and (not (string-empty-p name))
                       (codex-ide-slash-command-lookup name))))
      (unless entry
        (unless (codex-ide--backend-slash-command-p session name)
          (user-error "Unrecognized command '%s'" display)))
      (when entry
        (unless (codex-ide-slash-command-supported-p entry session)
          (user-error "%s sessions have no '%s' command"
                      (codex-ide--agent-name session) display))
        (unless (string-empty-p extra)
          (user-error "Slash command '%s' does not accept arguments" display)))
      entry)))

(defun codex-ide-slash-command-entry-command (entry)
  "Return slash command ENTRY's interactive command symbol."
  (codex-ide-slash-command--entry-command entry))

(defun codex-ide-slash-command-execute-entry (entry)
  "Execute slash command ENTRY interactively."
  (let* ((name (codex-ide-slash-command--entry-name entry))
         (command (codex-ide-slash-command--entry-command entry)))
    (unless (commandp command)
      (user-error "Slash command '/%s' is not currently available" name))
    (call-interactively command)))

(defun codex-ide-slash-command-dispatch-prompt (prompt)
  "Dispatch PROMPT as a slash command when applicable.
Return non-nil when PROMPT was a slash command.  Signal a user error for
unrecognized slash commands or unsupported arguments."
  (when-let* ((entry (codex-ide-slash-command-resolve-prompt prompt)))
    (codex-ide-slash-command-execute-entry entry)
    t))

(provide 'codex-ide-slash-command)

;;; codex-ide-slash-command.el ends here
