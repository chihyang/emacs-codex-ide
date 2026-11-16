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

(defun codex-ide-plan--normalize-preset (preset)
  "Return a normalized collaboration mode PRESET, or nil when invalid."
  (when-let* ((name (and (listp preset) (alist-get 'name preset)))
              ((stringp name))
              ((not (string-empty-p name))))
    `((name . ,name)
      (mode . ,(codex-ide-plan--normalize-mode (alist-get 'mode preset)))
      (model . ,(let ((model (alist-get 'model preset)))
                  (and (stringp model)
                       (not (string-empty-p model))
                       model)))
      (reasoning_effort
       . ,(let ((effort (alist-get 'reasoning_effort preset)))
            (and (stringp effort)
                 (not (string-empty-p effort))
                 effort))))))

(defun codex-ide-plan-set-presets (presets &optional session)
  "Normalize and cache app-server collaboration mode PRESETS for SESSION."
  (setq session (codex-ide-plan--session session))
  (let ((normalized
         (delq nil
               (mapcar #'codex-ide-plan--normalize-preset
                       (cond
                        ((vectorp presets) (append presets nil))
                        ((proper-list-p presets) presets)
                        (t nil))))))
    (codex-ide--session-metadata-put
     session codex-ide-plan--presets-key normalized)
    (codex-ide--session-metadata-put
     session codex-ide-plan--presets-loaded-key t)
    normalized))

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
                    (eq (alist-get 'mode preset) mode))
                  presets)
        (seq-find (lambda (preset)
                    (and (null (alist-get 'mode preset))
                         (string-equal
                          (downcase (alist-get 'name preset))
                          (symbol-name mode))))
                  presets))))

(defun codex-ide-plan-preset-model (preset)
  "Return PRESET's model, or nil when it does not provide one."
  (and (listp preset) (alist-get 'model preset)))

(defun codex-ide-plan-preset-reasoning-effort (preset)
  "Return PRESET's reasoning effort, or nil when it does not provide one."
  (and (listp preset) (alist-get 'reasoning_effort preset)))

(defun codex-ide-plan-set-reasoning-effort-override (response &optional session)
  "Cache SESSION's Plan reasoning effort override from config/read RESPONSE.
Return the non-empty configured value, or nil when the override is unset or
invalid."
  (setq session (codex-ide-plan--session session))
  (let* ((config (and (listp response) (alist-get 'config response)))
         (value (and (listp config)
                     (alist-get 'plan_mode_reasoning_effort config)))
         (value (and (stringp value)
                     (not (string-empty-p value))
                     value)))
    (codex-ide--session-metadata-put
     session codex-ide-plan--reasoning-override-key value)
    (codex-ide--session-metadata-put
     session codex-ide-plan--reasoning-override-loaded-key t)
    value))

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

(defun codex-ide-plan--payload-mode (payload)
  "Return a supported collaboration mode reported by PAYLOAD."
  (let* ((thread-settings (and (listp payload)
                               (alist-get 'threadSettings payload)))
         (thread (and (listp payload) (alist-get 'thread payload)))
         (collaboration-mode
          (or (and (listp payload) (alist-get 'collaborationMode payload))
              (and (listp thread-settings)
                   (alist-get 'collaborationMode thread-settings))
              (and (listp thread)
                   (alist-get 'collaborationMode thread))))
         (mode (and (listp collaboration-mode)
                    (alist-get 'mode collaboration-mode))))
    (cond
     ((equal mode "plan") 'plan)
     ((equal mode "default") 'default)
     ((memq mode codex-ide-plan--modes) mode))))

(defun codex-ide-plan-sync-from-server (session payload &optional force)
  "Synchronize SESSION's collaboration mode from server PAYLOAD.
When FORCE is non-nil, adopt the reported mode even when a different local
selection is pending.  Return the resulting mode, or nil when PAYLOAD does not
report one."
  (when-let* ((reported-mode (codex-ide-plan--payload-mode payload)))
    (setq session (codex-ide-plan--session session))
    (let ((local-mode (codex-ide-plan-mode session))
          (pending (codex-ide--session-metadata-get
                    session codex-ide-plan--pending-key)))
      (if (and pending
               (not force)
               (not (eq reported-mode local-mode)))
          local-mode
        (codex-ide-plan--store-mode reported-mode session nil)))))

(defun codex-ide-plan-collaboration-mode (session model reasoning-effort)
  "Build SESSION's app-server collaboration mode using MODEL and REASONING-EFFORT.
Return nil until a mode has been explicitly selected for SESSION."
  (when (codex-ide-plan-mode-selected-p session)
    (unless (and (stringp model) (not (string-empty-p model)))
      (error "Cannot submit Codex collaboration mode without a model"))
    (unless (or (null reasoning-effort)
                (and (stringp reasoning-effort)
                     (not (string-empty-p reasoning-effort))))
      (error "Invalid Codex collaboration mode reasoning effort: %S"
             reasoning-effort))
    `((mode . ,(symbol-name (codex-ide-plan-mode session)))
      (settings
       (model . ,model)
       (reasoning_effort . ,(or reasoning-effort :json-null))
       (developer_instructions . :json-null)))))

(provide 'codex-ide-plan)

;;; codex-ide-plan.el ends here
