;;; codex-ide-plan.el --- Plan mode state for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; Session-local state for Codex collaboration modes.  Protocol payloads,
;; slash commands, and transcript presentation are intentionally owned by
;; their respective modules.

;;; Code:

(require 'codex-ide-core)

(defconst codex-ide-plan--modes '(default plan)
  "Collaboration modes supported by Codex app-server.")

(defconst codex-ide-plan--metadata-key :collaboration-mode
  "Session metadata key used to store the collaboration mode.")

(defun codex-ide-plan--session (&optional session)
  "Return SESSION or the session associated with the current buffer."
  (setq session (or session
                    (codex-ide--get-default-session-for-current-buffer)))
  (unless (codex-ide-session-p session)
    (error "No Codex session available"))
  session)

(defun codex-ide-plan-mode (&optional session)
  "Return SESSION's collaboration mode.
The default mode is `default'."
  (or (codex-ide--session-metadata-get
       (codex-ide-plan--session session)
       codex-ide-plan--metadata-key)
      'default))

(defun codex-ide-plan-mode-p (&optional session)
  "Return non-nil when SESSION uses Plan mode."
  (eq (codex-ide-plan-mode session) 'plan))

(defun codex-ide-plan-set-mode (mode &optional session)
  "Set SESSION's collaboration MODE and return MODE."
  (unless (memq mode codex-ide-plan--modes)
    (error "Invalid Codex collaboration mode: %S" mode))
  (setq session (codex-ide-plan--session session))
  (let ((old-mode (codex-ide-plan-mode session)))
    (codex-ide--session-metadata-put
     session codex-ide-plan--metadata-key mode)
    (unless (eq old-mode mode)
      (codex-ide--run-session-event
       'collaboration-mode-changed
       session
       :old-mode old-mode
       :mode mode)))
  mode)

(defun codex-ide-plan-enable (&optional session)
  "Enable Plan mode for SESSION."
  (codex-ide-plan-set-mode 'plan session))

(defun codex-ide-plan-disable (&optional session)
  "Use Default mode for SESSION."
  (codex-ide-plan-set-mode 'default session))

(defun codex-ide-plan-toggle (&optional session)
  "Toggle Plan mode for SESSION and return the new mode."
  (setq session (codex-ide-plan--session session))
  (codex-ide-plan-set-mode
   (if (codex-ide-plan-mode-p session) 'default 'plan)
   session))

(defun codex-ide-plan-reset (&optional session)
  "Reset SESSION to Default mode."
  (codex-ide-plan-disable session))

(provide 'codex-ide-plan)

;;; codex-ide-plan.el ends here
