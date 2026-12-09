;;; codex-ide-protocol-turn-config.el --- Config Codex reports for a turn -*- lexical-binding: t; -*-

;;; Commentary:

;; Codex reports the config a thread or turn actually uses (model,
;; reasoning effort, collaboration mode, approval policy, sandbox, ...) in
;; several notifications, nested in different containers.
;; The backend bookkeeping for each session event runs before the
;; transcript handles it, in two phases: `codex-ide-protocol-turn-config-record'
;; remembers the reported model and effort and syncs plan mode, then
;; `codex-ide-protocol-turn-config-check' compares the report with the
;; config codex-ide submitted, warning once per distinct mismatch.  The
;; header line refreshes between them when the model changed, so a
;; mismatch warning is the last message shown.

;;; Code:

(require 'seq)
(require 'subr-x)
(require 'codex-ide-core)
(require 'codex-ide-log)
(require 'codex-ide-plan)
(require 'codex-ide-protocol)

(defun codex-ide--turn-config-snapshot (params)
  "Return the config-related subset of `turn/start` PARAMS."
  (delq nil
        (mapcar (lambda (key)
                  (when-let* ((value (alist-get key params)))
                    (cons key value)))
                '(approvalPolicy
                  approvalsReviewer
                  sandboxPolicy
                  model
                  serviceTier
                  effort
                  personality))))

(defun codex-ide--nested-reported-config-value (payload key)
  "Return KEY from PAYLOAD or one of app-server's nested config containers."
  (let* ((thread (and (listp payload) (alist-get 'thread payload)))
         (turn (and (listp payload) (alist-get 'turn payload)))
         (item (and (listp payload) (alist-get 'item payload)))
         (result (and (listp payload) (alist-get 'result payload)))
         (thread-settings (and (listp payload)
                               (alist-get 'threadSettings payload)))
         (root (and (listp payload)
                    (or (alist-get 'config payload)
                        (alist-get 'effectiveConfig payload))))
         (settings (and (listp root)
                        (or (alist-get 'settings root)
                            (alist-get 'config root)))))
    (seq-find
     (lambda (value)
       (not (null value)))
     (list (and (listp payload) (alist-get key payload))
           (and (listp thread) (alist-get key thread))
           (and (listp turn) (alist-get key turn))
           (and (listp item) (alist-get key item))
           (and (listp result) (alist-get key result))
           (and (listp thread-settings) (alist-get key thread-settings))
           (and (listp root) (alist-get key root))
           (and (listp settings) (alist-get key settings))))))

(defun codex-ide--reported-turn-config (payload)
  "Extract config settings reported by app-server PAYLOAD."
  (delq nil
        (list
         (when-let* ((model (codex-ide--extract-model-name payload)))
           (cons 'model model))
         (when-let* ((service-tier
                      (codex-ide--nested-reported-config-value
                       payload
                       'serviceTier)))
           (cons 'serviceTier service-tier))
         (when-let* ((effort (codex-ide--extract-reasoning-effort payload)))
           (cons 'effort effort))
         (when-let* ((approval-policy
                      (codex-ide--nested-reported-config-value
                       payload
                       'approvalPolicy)))
           (cons 'approvalPolicy approval-policy))
         (when-let* ((reviewer
                      (codex-ide--nested-reported-config-value
                       payload
                       'approvalsReviewer)))
           (cons 'approvalsReviewer reviewer))
         (when-let* ((sandbox-policy
                      (codex-ide--nested-reported-config-value
                       payload
                       'sandboxPolicy)))
           (cons 'sandboxPolicy sandbox-policy))
         (when-let* ((personality
                      (codex-ide--nested-reported-config-value
                       payload
                       'personality)))
           (cons 'personality personality)))))

(defun codex-ide--normalize-sandbox-policy-path (path)
  "Return a canonical string for sandbox policy PATH."
  (and (stringp path)
       (directory-file-name (expand-file-name path))))

(defun codex-ide--normalize-sandbox-policy-roots (roots session)
  "Return canonical ROOTS, omitting SESSION's implicit workspace root."
  (let* ((workspace-root
          (codex-ide--normalize-sandbox-policy-path
           (and session (codex-ide-session-directory session))))
         (root-list (cond
                     ((vectorp roots) (append roots nil))
                     ((listp roots) roots)
                     ((stringp roots) (list roots))))
         (normalized
          (delq nil
                (mapcar #'codex-ide--normalize-sandbox-policy-path
                        root-list))))
    (seq-filter
     (lambda (root)
       (not (equal root workspace-root)))
     normalized)))

(defun codex-ide--normalize-sandbox-policy-flag (policy key)
  "Return non-nil when POLICY has KEY set to a truthy JSON value."
  (let ((value (alist-get key policy)))
    (and value (not (eq value :json-false)))))

(defun codex-ide--normalize-sandbox-policy-for-comparison (policy session)
  "Return POLICY in a canonical form for config mismatch comparison.

App-server reports some sandbox defaults explicitly and treats the thread cwd
as an implicit workspace root.  Normalize those representation differences so
the mismatch warning only reflects meaningful behavior changes."
  (if (not (listp policy))
      policy
    (let* ((type (alist-get 'type policy))
           (roots (codex-ide--normalize-sandbox-policy-roots
                   (alist-get 'writableRoots policy)
                   session))
           (network-access
            (codex-ide--normalize-sandbox-policy-flag policy 'networkAccess))
           (exclude-tmpdir-env-var
            (codex-ide--normalize-sandbox-policy-flag
             policy
             'excludeTmpdirEnvVar))
           (exclude-slash-tmp
            (codex-ide--normalize-sandbox-policy-flag
             policy
             'excludeSlashTmp)))
      (delq nil
            `((type . ,type)
              ,@(when (equal type "workspaceWrite")
                  `((writableRoots . ,roots)))
              ,@(when network-access
                  '((networkAccess . t)))
              ,@(when exclude-tmpdir-env-var
                  '((excludeTmpdirEnvVar . t)))
              ,@(when exclude-slash-tmp
                  '((excludeSlashTmp . t))))))))

(defun codex-ide--normalize-turn-config-value (key value session)
  "Return config VALUE for KEY normalized for comparison in SESSION."
  (pcase key
    ('sandboxPolicy
     (codex-ide--normalize-sandbox-policy-for-comparison value session))
    (_ value)))

(defun codex-ide--turn-config-mismatches (submitted reported &optional session)
  "Return settings where REPORTED disagrees with SUBMITTED."
  (delq nil
        (mapcar
         (lambda (entry)
           (let* ((key (car entry))
                  (submitted-value (cdr entry))
                  (reported-value (alist-get key reported))
                  (normalized-submitted
                   (codex-ide--normalize-turn-config-value
                    key
                    submitted-value
                    session))
                  (normalized-reported
                   (codex-ide--normalize-turn-config-value
                    key
                    reported-value
                    session)))
             (when (and reported-value
                        (not (equal normalized-submitted normalized-reported)))
               (list key submitted-value reported-value))))
         submitted)))

(defun codex-ide--item-reports-turn-config-p (item)
  "Return non-nil when ITEM fields describe the parent turn config."
  (not (equal (alist-get 'type item) "collabAgentToolCall")))

(defun codex-ide--format-turn-config-mismatches (mismatches)
  "Return a compact user-facing string for config MISMATCHES."
  (string-join
   (mapcar
    (lambda (mismatch)
      (format "%s sent %S, app-server reported %S"
              (car mismatch)
              (cadr mismatch)
              (caddr mismatch)))
    mismatches)
   "; "))

(defun codex-ide--check-reported-turn-config (session source payload)
  "Surface mismatches between submitted turn config and reported PAYLOAD."
  (when-let* ((submitted (codex-ide--session-metadata-get
                          session
                          :submitted-turn-config)))
    (let* ((reported (codex-ide--reported-turn-config payload))
           (mismatches (codex-ide--turn-config-mismatches
                        submitted
                        reported
                        session))
           (previous (codex-ide--session-metadata-get
                      session
                      :submitted-turn-config-mismatch)))
      (when mismatches
        (unless (equal mismatches previous)
          (codex-ide--session-metadata-put
           session
           :submitted-turn-config-mismatch
           mismatches)
          (message
           "Codex config mismatch: %s"
           (codex-ide--format-turn-config-mismatches mismatches))
          (codex-ide-log-message
           session
           "Config mismatch after %s: submitted=%S reported=%S payload=%S mismatches=%S"
           source
           submitted
           reported
           payload
           mismatches))))))

(defun codex-ide--collaboration-mode-preset-for-turn (session)
  "Return SESSION's cached preset, loading app-server presets when needed."
  (when (codex-ide-plan-mode-selected-p session)
    (unless (codex-ide-plan-presets-loaded-p session)
      (condition-case err
          (codex-ide-plan-set-presets
           (codex-ide--list-collaboration-modes session)
           session)
        (error
         (codex-ide-log-message
          session
          "Could not load collaboration mode presets; using current settings: %s"
          (error-message-string err))
         (codex-ide-plan-set-presets nil session))))
    (codex-ide-plan-preset session (codex-ide-plan-mode session))))

(defun codex-ide--plan-reasoning-effort-override-for-turn (session)
  "Return SESSION's configured Plan reasoning effort override.
Read and cache the effective app-server config on the first Plan turn."
  (when (codex-ide-plan-mode-p session)
    (unless (codex-ide-plan-reasoning-effort-override-loaded-p session)
      (condition-case err
          (codex-ide-plan-set-reasoning-effort-override
           (codex-ide-protocol-payloads-plan-reasoning-effort
            (codex-ide--config-read session))
           session)
        (error
         (codex-ide-log-message
          session
          "Could not read Plan reasoning effort override; using preset: %s"
          (error-message-string err))
         (codex-ide-plan-set-reasoning-effort-override nil session))))
    (codex-ide-plan-reasoning-effort-override session)))

(defun codex-ide--collaboration-mode-param (session model reasoning-effort)
  "Build SESSION's `turn/start' collaboration mode from MODEL and REASONING-EFFORT.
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

(defun codex-ide--turn-start-params (session thread-id payload)
  "Build `turn/start` params for SESSION THREAD-ID using PAYLOAD."
  (let* ((preset (codex-ide--collaboration-mode-preset-for-turn session))
         (configured-model
          (codex-ide-config-effective-value 'model session))
         (server-model (codex-ide--server-model-name session))
         (server-model (unless (equal server-model "unknown") server-model))
         (model (or (codex-ide-plan-preset-model preset)
                    configured-model
                    server-model
                    (and (codex-ide-plan-mode-selected-p session)
                         (codex-ide--default-model-name session))))
         (reasoning-effort
          (or (codex-ide--plan-reasoning-effort-override-for-turn session)
              (codex-ide-plan-preset-reasoning-effort preset)
              (codex-ide-config-effective-reasoning-effort session)))
         (collaboration-mode
          (codex-ide--collaboration-mode-param
           session model reasoning-effort)))
    `((threadId . ,thread-id)
      ,@(when-let* ((approval-policy
                     (codex-ide-config-effective-value
                      'approval-policy session)))
          `((approvalPolicy . ,approval-policy)))
      ,@(when-let* ((reviewer
                     (codex-ide-config-effective-value
                      'approvals-reviewer session)))
          `((approvalsReviewer . ,reviewer)))
      ,@(when-let* ((sandbox-policy
                     (codex-ide--turn-start-sandbox-policy session)))
          `((sandboxPolicy . ,sandbox-policy)))
      ,@(when model
          `((model . ,model)))
      ,@(when-let* ((service-tier
                     (codex-ide--fast-service-tier session)))
          `((serviceTier . ,service-tier)))
      (effort . ,reasoning-effort)
      ,@(when collaboration-mode
          `((collaborationMode . ,collaboration-mode)))
      ,@(when-let* ((personality
                     (codex-ide-config-effective-value 'personality session)))
          `((personality . ,personality)))
      (input . ,(codex-ide--user-input-items (alist-get 'input payload))))))

(defun codex-ide--send-turn-start (session thread-id payload)
  "Send a `turn/start` request for SESSION THREAD-ID using PAYLOAD."
  (let ((params (codex-ide--turn-start-params session thread-id payload)))
    (codex-ide--session-metadata-put
     session
     :reasoning-effort
     (alist-get 'effort params))
    (codex-ide--session-metadata-put
     session
     :submitted-turn-config
     (codex-ide--turn-config-snapshot params))
    (codex-ide--session-metadata-put
     session
     :submitted-turn-config-mismatch
     nil)
    (codex-ide--request-sync
     session
     "turn/start"
     params)))

(defun codex-ide-protocol-turn-config-record (session event data)
  "Remember the config Codex reports with EVENT and DATA for SESSION.
EVENT and DATA are a session event, as `codex-ide-protocol-events.el'
describes.  Return non-nil when an item reported a new model name."
  (let ((params (plist-get data :params)))
    (pcase event
      ((or 'thread-started 'thread-settings-updated)
       (codex-ide--remember-reasoning-effort session params)
       (codex-ide--remember-model-name session params)
       (when (eq event 'thread-settings-updated)
         (codex-ide-plan-sync-from-server
          session (codex-ide-protocol-payloads-collaboration-mode params)))
       nil)
      ('turn-started
       (codex-ide--remember-reasoning-effort session params)
       (codex-ide--remember-or-request-model-name session params)
       nil)
      ((or 'item-started 'item-completed)
       (when-let* ((item (plist-get data :item))
                   ((codex-ide--item-reports-turn-config-p item)))
         (codex-ide--remember-or-request-model-name session item))))))

(defun codex-ide-protocol-turn-config-check (session event data)
  "Warn when the config reported with EVENT and DATA differs from SESSION's.
Run after `codex-ide-protocol-turn-config-record'."
  (let ((method (plist-get data :method)))
    (pcase event
      ((or 'thread-settings-updated 'turn-started)
       (codex-ide--check-reported-turn-config
        session method (plist-get data :params)))
      ((or 'item-started 'item-completed)
       (when-let* ((item (plist-get data :item))
                   ((codex-ide--item-reports-turn-config-p item)))
         (codex-ide--check-reported-turn-config session method item))))))

(provide 'codex-ide-protocol-turn-config)

;;; codex-ide-protocol-turn-config.el ends here
