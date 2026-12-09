;;; codex-ide-plan.el --- Plan mode state for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; Session-local state for Codex collaboration modes.  Protocol payloads,
;; slash commands, and transcript presentation are intentionally owned by
;; their respective modules.

;;; Code:

(require 'seq)
(require 'subr-x)
(require 'codex-ide-core)

(defconst codex-ide-plan--modes '(default plan)
  "Collaboration modes supported by Codex app-server.")

(defconst codex-ide-plan--metadata-key :collaboration-mode
  "Session metadata key used to store the collaboration mode.")

(defconst codex-ide-plan--pending-key :collaboration-mode-pending
  "Session metadata key marking a locally selected, unconfirmed mode.")

(defconst codex-ide-plan--presets-key :collaboration-mode-presets
  "Session metadata key used to cache collaboration mode presets.")

(defconst codex-ide-plan--presets-loaded-key :collaboration-mode-presets-loaded
  "Session metadata key recording that collaboration mode presets were loaded.")

(defconst codex-ide-plan--reasoning-override-key
  :plan-mode-reasoning-effort
  "Session metadata key used to cache the Plan reasoning effort override.")

(defconst codex-ide-plan--reasoning-override-loaded-key
  :plan-mode-reasoning-effort-loaded
  "Session metadata key recording that the Plan reasoning override was read.")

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

(defun codex-ide-plan-mode-selected-p (&optional session)
  "Return non-nil when SESSION has explicitly selected a collaboration mode."
  (memq (codex-ide--session-metadata-get
         (codex-ide-plan--session session)
         codex-ide-plan--metadata-key)
        codex-ide-plan--modes))

(defun codex-ide-plan-mode-p (&optional session)
  "Return non-nil when SESSION uses Plan mode."
  (eq (codex-ide-plan-mode session) 'plan))

(defun codex-ide-plan--normalize-mode (mode)
  "Return MODE as a supported collaboration mode symbol, or nil."
  (let ((symbol (and (stringp mode) (intern-soft (downcase mode)))))
    (cond
     ((memq mode codex-ide-plan--modes) mode)
     ((memq symbol codex-ide-plan--modes) symbol))))

(defun codex-ide-plan-set-presets (presets &optional session)
  "Cache collaboration mode PRESETS for SESSION and return them.
PRESETS are as `codex-ide--list-collaboration-modes' returns them."
  (setq session (codex-ide-plan--session session))
  (codex-ide--session-metadata-put
   session codex-ide-plan--presets-key presets)
  (codex-ide--session-metadata-put
   session codex-ide-plan--presets-loaded-key t)
  presets)

(defun codex-ide-plan-presets-loaded-p (&optional session)
  "Return non-nil when collaboration mode presets were loaded for SESSION."
  (eq (codex-ide--session-metadata-get
       (codex-ide-plan--session session)
       codex-ide-plan--presets-loaded-key)
      t))

(defun codex-ide-plan-presets (&optional session)
  "Return cached collaboration mode presets for SESSION."
  (codex-ide--session-metadata-get
   (codex-ide-plan--session session)
   codex-ide-plan--presets-key))

(defun codex-ide-plan-preset (&optional session mode)
  "Return SESSION's preset for collaboration MODE.
Prefer the protocol's explicit mode field.  For compatibility with app-server
versions that omit it, fall back to a case-insensitive preset name match."
  (setq session (codex-ide-plan--session session)
        mode (or (codex-ide-plan--normalize-mode mode)
                 (codex-ide-plan-mode session)))
  (let ((presets (codex-ide-plan-presets session)))
    (or (seq-find (lambda (preset)
                    (eq (plist-get preset :mode) mode))
                  presets)
        (seq-find (lambda (preset)
                    (and (null (plist-get preset :mode))
                         (string-equal
                          (downcase (plist-get preset :name))
                          (symbol-name mode))))
                  presets))))

(defun codex-ide-plan-preset-model (preset)
  "Return PRESET's model, or nil when it does not provide one."
  (plist-get preset :model))

(defun codex-ide-plan-preset-reasoning-effort (preset)
  "Return PRESET's reasoning effort, or nil when it does not provide one."
  (plist-get preset :reasoning-effort))

(defun codex-ide-plan-set-reasoning-effort-override (value &optional session)
  "Cache VALUE as SESSION's Plan reasoning effort override and return it.
VALUE is nil when the override is unset."
  (setq session (codex-ide-plan--session session))
  (codex-ide--session-metadata-put
   session codex-ide-plan--reasoning-override-key value)
  (codex-ide--session-metadata-put
   session codex-ide-plan--reasoning-override-loaded-key t)
  value)

(defun codex-ide-plan-reasoning-effort-override-loaded-p (&optional session)
  "Return non-nil when SESSION's Plan reasoning override was read."
  (eq (codex-ide--session-metadata-get
       (codex-ide-plan--session session)
       codex-ide-plan--reasoning-override-loaded-key)
      t))

(defun codex-ide-plan-reasoning-effort-override (&optional session)
  "Return SESSION's cached Plan reasoning effort override, or nil."
  (codex-ide--session-metadata-get
   (codex-ide-plan--session session)
   codex-ide-plan--reasoning-override-key))

(defun codex-ide-plan--store-mode (mode session pending)
  "Store collaboration MODE for SESSION with PENDING state."
  (unless (memq mode codex-ide-plan--modes)
    (error "Invalid Codex collaboration mode: %S" mode))
  (setq session (codex-ide-plan--session session))
  (let ((old-mode (codex-ide-plan-mode session)))
    (codex-ide--session-metadata-put
     session codex-ide-plan--metadata-key mode)
    (codex-ide--session-metadata-put
     session codex-ide-plan--pending-key pending)
    (unless (eq old-mode mode)
      (codex-ide--run-session-event
       'collaboration-mode-changed
       session
       :old-mode old-mode
       :mode mode)))
  mode)

(defun codex-ide-plan-set-mode (mode &optional session)
  "Select SESSION's collaboration MODE locally and return MODE."
  (codex-ide-plan--store-mode mode session t))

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
  "Clear SESSION's explicit collaboration mode and return `default'."
  (setq session (codex-ide-plan--session session))
  (let ((old-mode (codex-ide-plan-mode session)))
    (codex-ide--session-metadata-put
     session codex-ide-plan--metadata-key nil)
    (codex-ide--session-metadata-put
     session codex-ide-plan--pending-key nil)
    (unless (eq old-mode 'default)
      (codex-ide--run-session-event
       'collaboration-mode-changed
       session
       :old-mode old-mode
       :mode 'default)))
  'default)

(defun codex-ide-plan-sync-from-server (session reported-mode &optional force)
  "Synchronize SESSION's collaboration mode with the REPORTED-MODE.
When FORCE is non-nil, adopt the reported mode even when a different local
selection is pending.  Return the resulting mode, or nil when REPORTED-MODE
is nil because the server reported none."
  (when reported-mode
    (setq session (codex-ide-plan--session session))
    (let ((local-mode (codex-ide-plan-mode session))
          (pending (codex-ide--session-metadata-get
                    session codex-ide-plan--pending-key)))
      (if (and pending
               (not force)
               (not (eq reported-mode local-mode)))
          local-mode
        (codex-ide-plan--store-mode reported-mode session nil)))))

(provide 'codex-ide-plan)

;;; codex-ide-plan.el ends here
