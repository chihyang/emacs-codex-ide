;;; codex-ide-protocol-turn-config.el --- Config Codex reports for a turn -*- lexical-binding: t; -*-

;;; Commentary:

;; Codex reports the config a thread or turn actually uses (model,
;; reasoning effort, collaboration mode, approval policy, sandbox, ...) in
;; several notifications, nested in different containers.
;; `codex-ide-protocol-turn-config-note' is the backend bookkeeping run for
;; each session event before the transcript handles it: it remembers the
;; reported model and effort, syncs plan mode, and compares the report
;; with the config codex-ide submitted, warning once per distinct
;; mismatch.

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

(defun codex-ide-protocol-turn-config-note (session event data)
  "Record the config Codex reports with EVENT and DATA for SESSION.
EVENT and DATA are a session event, as `codex-ide-protocol-events.el'
describes.  Return non-nil when an item reported a new model name."
  (let ((params (plist-get data :params))
        (method (plist-get data :method)))
    (pcase event
      ('thread-started
       (codex-ide--remember-reasoning-effort session params)
       (codex-ide--remember-model-name session params)
       nil)
      ('thread-settings-updated
       (codex-ide--remember-reasoning-effort session params)
       (codex-ide--remember-model-name session params)
       (codex-ide-plan-sync-from-server session params)
       (codex-ide--check-reported-turn-config session method params)
       nil)
      ('turn-started
       (codex-ide--remember-reasoning-effort session params)
       (codex-ide--remember-or-request-model-name session params)
       (codex-ide--check-reported-turn-config session method params)
       nil)
      ((or 'item-started 'item-completed)
       (when-let* ((item (plist-get data :item))
                   ((codex-ide--item-reports-turn-config-p item)))
         (prog1 (codex-ide--remember-or-request-model-name session item)
           (codex-ide--check-reported-turn-config session method item)))))))

(provide 'codex-ide-protocol-turn-config)

;;; codex-ide-protocol-turn-config.el ends here
