;;; codex-ide-protocol.el --- JSON-RPC and app-server helpers for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; This module owns codex-ide's protocol-facing interaction with `codex
;; app-server`.
;;
;; It is responsible for:
;;
;; - Sending and awaiting JSON-RPC requests.
;; - Tracking pending request callbacks.
;; - Building request parameter payloads for thread/config/model operations.
;; - Extracting normalized thread/model metadata from app-server payloads.
;; - Handling raw JSON-RPC response messages.
;;
;; It is not responsible for process lifecycle, transcript rendering, or UI
;; decisions about when to start or resume sessions.  Those concerns live in the
;; session and transcript controller modules.  This file stays focused on the
;; request/response protocol contract and helper transformations around it.
;;
;; Backend operations.  The UI asks the backend for things only through
;; these functions, one per operation; it never names a Codex method or
;; builds request params.  A second backend would be supported here, by
;; dispatching inside each function.
;;
;;   Session    `codex-ide--initialize-app-server'
;;   Threads    `codex-ide--start-thread', `codex-ide--resume-thread',
;;              `codex-ide--fork-thread', `codex-ide--read-thread',
;;              `codex-ide--list-threads', `codex-ide--list-fork-threads',
;;              `codex-ide--list-fork-sources', `codex-ide--set-thread-name',
;;              `codex-ide--set-thread-archived', `codex-ide--delete-thread',
;;              `codex-ide--unsubscribe-thread',
;;              `codex-ide--start-thread-compaction',
;;              `codex-ide--remember-thread-model'
;;   Turns      `codex-ide--send-turn-start' (in codex-ide-protocol-turn-config.el),
;;              `codex-ide--steer-turn', `codex-ide--interrupt-turn';
;;              the user input they send is codex-ide's own, described by
;;              `codex-ide--user-input-items'
;;   Settings   `codex-ide--config-read', `codex-ide--available-model-names',
;;              `codex-ide--reasoning-effort-options',
;;              `codex-ide--list-collaboration-modes',
;;              `codex-ide--read-rate-limits'
;;   Extensions `codex-ide--list-skills', `codex-ide--set-skill-enabled',
;;              `codex-ide--list-plugins', `codex-ide--read-plugin',
;;              `codex-ide--install-plugin', `codex-ide--uninstall-plugin',
;;              `codex-ide--set-plugin-enabled' (most with -async variants)
;;
;; Their results are codex-ide's models: threads as described in
;; codex-ide-threads.el, items as described in codex-ide-items.el.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-core)
(require 'codex-ide-config)
(require 'codex-ide-errors)
(require 'codex-ide-mcp-bridge)
(require 'codex-ide-mcp-elicitation)
(require 'codex-ide-plan)
(require 'codex-ide-protocol-payloads)
(require 'codex-ide-websocket)

(declare-function codex-ide-log-message "codex-ide-log" (session format-string &rest args))
(declare-function codex-ide--ensure-cli "codex-ide-session" ())
(declare-function codex-ide--cleanup-dead-sessions "codex-ide-core" ())
(declare-function codex-ide--ensure-active-buffer-tracking "codex-ide-core" ())
(declare-function codex-ide--query-session-for-thread-selection "codex-ide-session" (&optional directory))
(declare-function codex-ide--ensure-query-session-for-thread-selection "codex-ide-session" (&optional directory))
(declare-function codex-ide--update-header-line "codex-ide-header" (&optional session))

(defvar codex-ide-request-timeout)
(defvar codex-ide-model)
(defvar codex-ide--model-list-interaction-cache nil
  "Model entries cached for the duration of one combined picker interaction.")
(defvar codex-ide-fast)
(defvar codex-ide-approval-policy)
(defvar codex-ide-sandbox-mode)
(defvar codex-ide-approvals-reviewer)
(defvar codex-ide-personality)
(defvar codex-ide-thread-list-default-limit)

(defun codex-ide--next-request-id (&optional session)
  "Return the next request id for SESSION."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (setf (codex-ide-session-request-counter session)
        (1+ (or (codex-ide-session-request-counter session) 0))))

(defun codex-ide--jsonrpc-send (&optional session payload)
  "Send PAYLOAD to SESSION as newline-delimited JSON."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (let* ((process (codex-ide-session-process session))
         (encoded (json-encode payload)))
    (unless (process-live-p process)
      (error "Codex app-server process is not running"))
    (codex-ide-log-message
     session
     "Sending JSON-RPC payload: %s"
     encoded)
    (if (codex-ide-websocket-p process)
        (codex-ide-websocket-send-text process encoded)
      (process-send-string process (concat encoded "\n")))))

(defun codex-ide--jsonrpc-send-response (&optional session id result)
  "Send a JSON-RPC RESULT response with ID for SESSION."
  (codex-ide--jsonrpc-send session `((id . ,id) (result . ,result))))

(defun codex-ide--jsonrpc-send-error (&optional session id code message)
  "Send a JSON-RPC error response for SESSION."
  (codex-ide--jsonrpc-send
   session
   `((id . ,id)
     (error . ((code . ,code)
               (message . ,message))))))

(defun codex-ide--request-sync (&optional session method params)
  "Send METHOD with PARAMS to SESSION and wait for the response."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (let* ((id (codex-ide--next-request-id session))
         (done nil)
         (result nil)
         (err nil)
         (pending (codex-ide-session-pending-requests session))
         (deadline (+ (float-time) codex-ide-request-timeout)))
    (codex-ide-log-message session "Starting synchronous request %s (id=%s)" method id)
    (puthash id
             (lambda (response-result response-error)
               (setq result response-result
                     err response-error
                     done t))
             pending)
    (codex-ide--jsonrpc-send session `((jsonrpc . "2.0")
                                       (id . ,id)
                                       (method . ,method)
                                       (params . ,params)))
    (while (and (not done)
                (process-live-p (codex-ide-session-process session))
                (< (float-time) deadline))
      (accept-process-output (codex-ide-session-process session) 0.1))
    (remhash id pending)
    (cond
     (err
      (codex-ide-log-message session "Request %s (id=%s) failed: %S" method id err)
      (error "Codex app-server request %s failed: %s"
             method
             (or (alist-get 'message err)
                 (codex-ide--stringify-error-payload err))))
     ((and (not done)
           (codex-ide-websocket-error
            (codex-ide-session-process session)))
      (error "Codex daemon connection failed: %s"
             (codex-ide-websocket-error
              (codex-ide-session-process session))))
     ((not done)
      (codex-ide-log-message session "Request %s (id=%s) timed out" method id)
      (error "Timed out waiting for %s" method))
     (t
      (codex-ide-log-message session "Request %s (id=%s) completed" method id)
      result))))

(defun codex-ide--request-async (session method params callback)
  "Send METHOD with PARAMS to SESSION and invoke CALLBACK on response."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (let* ((id (codex-ide--next-request-id session))
         (pending (codex-ide-session-pending-requests session)))
    (codex-ide-log-message session "Starting asynchronous request %s (id=%s)" method id)
    (puthash id
             (lambda (response-result response-error)
               (remhash id pending)
               (funcall callback response-result response-error))
             pending)
    (codex-ide--jsonrpc-send session `((jsonrpc . "2.0")
                                       (id . ,id)
                                       (method . ,method)
                                       (params . ,params)))
    id))

(defun codex-ide--thread-config (&optional session)
  "Build app-server config overrides for thread start/resume in SESSION."
  (append
   (when-let* ((effort
                (codex-ide-config-effective-reasoning-effort session)))
     `((model_reasoning_effort . ,effort)))
   (codex-ide-mcp-bridge-thread-config)))

(defun codex-ide--thread-start-params (&optional session)
  "Build `thread/start` params for SESSION's current working directory."
  (let ((working-dir (codex-ide--get-working-directory))
        (config (codex-ide--thread-config session)))
    (delq nil
          `((cwd . ,working-dir)
            (approvalPolicy . ,(codex-ide-config-effective-value
                                'approval-policy
                                session))
            (approvalsReviewer . ,(codex-ide-config-effective-value
                                   'approvals-reviewer
                                   session))
            (sandbox . ,(codex-ide-config-effective-value 'sandbox-mode session))
            (personality . ,(codex-ide-config-effective-value 'personality session))
            ,@(when config
                `((config . ,config)))
            ,@(when-let* ((model (codex-ide-config-effective-value 'model session)))
                `((model . ,model)))
            ,@(when-let* ((service-tier
                           (codex-ide--fast-service-tier session)))
                `((serviceTier . ,service-tier)))))))

(defun codex-ide--turn-start-sandbox-policy (&optional session)
  "Build a `sandboxPolicy` object for `turn/start` from SESSION settings."
  (when-let* ((mode (codex-ide-config-effective-value 'sandbox-mode session)))
    (pcase mode
      ("read-only"
       '((type . "readOnly")))
      ("workspace-write"
       `((type . "workspaceWrite")
         (writableRoots . [,(codex-ide--get-working-directory)])))
      ;; `danger-full-access` remains the local UI spelling while app-server
      ;; expects the camelCase sandbox policy type on turn-scoped overrides.
      ("danger-full-access"
       '((type . "dangerFullAccess")))
      (_
       (error "Unsupported Codex sandbox mode: %S" mode)))))

(defun codex-ide--thread-resume-params (thread-id &optional session)
  "Build `thread/resume` params for THREAD-ID in SESSION's current working directory."
  (let ((working-dir (codex-ide--get-working-directory))
        (config (codex-ide--thread-config session)))
    (delq nil
          `((threadId . ,thread-id)
            (cwd . ,working-dir)
            (approvalPolicy . ,(codex-ide-config-effective-value
                                'approval-policy
                                session))
            (approvalsReviewer . ,(codex-ide-config-effective-value
                                   'approvals-reviewer
                                   session))
            (sandbox . ,(codex-ide-config-effective-value 'sandbox-mode session))
            (personality . ,(codex-ide-config-effective-value 'personality session))
            ,@(when config
                `((config . ,config)))
            ,@(when-let* ((model (codex-ide-config-effective-value 'model session)))
                `((model . ,model)))
            ,@(when-let* ((service-tier
                           (codex-ide--fast-service-tier session)))
                `((serviceTier . ,service-tier)))))))

(defun codex-ide--thread-read-params (thread-id &optional include-turns)
  "Build `thread/read` params for THREAD-ID."
  (delq nil
        `((threadId . ,thread-id)
          ,@(when include-turns
              '((includeTurns . t))))))

(defun codex-ide--set-thread-name (&optional session thread-id name)
  "Set THREAD-ID's explicit NAME using SESSION.
NAME must be a non-empty string."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (unless (and (stringp thread-id)
               (not (string-empty-p thread-id)))
    (error "Invalid thread id: %S" thread-id))
  (unless (and (stringp name)
               (not (string-empty-p name)))
    (error "Invalid thread name: %S" name))
  (codex-ide--request-sync
   session
   "thread/name/set"
   `((threadId . ,thread-id)
     (name . ,name))))

(defun codex-ide--delete-thread (&optional session thread-id)
  "Permanently delete THREAD-ID through the app server using SESSION."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (unless (and (stringp thread-id)
               (not (string-empty-p thread-id)))
    (error "Invalid thread id: %S" thread-id))
  (codex-ide--request-sync
   session
   "thread/delete"
   `((threadId . ,thread-id))))

(cl-defun codex-ide--fork-thread (session thread-id &key directory last-turn-id)
  "Fork THREAD-ID's stored history through SESSION.
When DIRECTORY is non-nil, use it as the forked thread's working directory.
When LAST-TURN-ID is non-nil, fork through the end of that turn and leave out
the turns after it; the turn must not be in progress."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (unless (and (stringp thread-id)
               (not (string-empty-p thread-id)))
    (error "Invalid thread id: %S" thread-id))
  (codex-ide--request-sync
   session
   "thread/fork"
   `((threadId . ,thread-id)
     ,@(when directory
         `((cwd . ,directory)))
     ,@(when last-turn-id
         `((lastTurnId . ,last-turn-id)))
     (excludeTurns . t))))

(cl-defun codex-ide--fork-thread-id (session thread-id &key directory last-turn-id)
  "Fork THREAD-ID through SESSION and return the new thread id.
DIRECTORY and LAST-TURN-ID are as in `codex-ide--fork-thread'."
  (let ((forked-id
         (codex-ide--extract-thread-id
          (codex-ide--fork-thread session thread-id
                                  :directory directory
                                  :last-turn-id last-turn-id))))
    (unless (and (stringp forked-id)
                 (not (string-empty-p forked-id)))
      (error "App server returned no forked thread id"))
    forked-id))

(defun codex-ide--set-thread-archived (&optional session thread-id archived)
  "Set THREAD-ID's archive state through SESSION.
When ARCHIVED is non-nil, archive it; otherwise unarchive it."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (unless (and (stringp thread-id)
               (not (string-empty-p thread-id)))
    (error "Invalid thread id: %S" thread-id))
  (codex-ide--request-sync
   session
   (if archived "thread/archive" "thread/unarchive")
   `((threadId . ,thread-id))))

(defun codex-ide--skills-list-params (&optional session force-reload)
  "Build `skills/list` params for SESSION.
When FORCE-RELOAD is non-nil, ask app-server to bypass its skills cache."
  (let ((directory (and session (codex-ide-session-directory session))))
    (delq nil
          `(,@(when directory
                `((cwds . ,(vector directory))))
            ,@(when force-reload
                '((forceReload . t)))))))

(defun codex-ide--thread-read-unstarted-p (response)
  "Return non-nil when `thread/read' RESPONSE is a thread with no message yet.
Codex gives such a thread an empty preview, its first user message."
  (let ((preview (alist-get 'preview
                            (codex-ide--thread-read-response-thread response))))
    (or (null preview)
        (and (stringp preview) (string-empty-p preview)))))

(defun codex-ide--read-thread (&optional session thread-id include-turns)
  "Read stored metadata for THREAD-ID using SESSION.
With INCLUDE-TURNS, include the thread's turns.  Codex cannot list the
turns of a thread nobody has sent a message to yet, so when that request
fails for such a thread, return its metadata, which has no turns."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (unless (and (stringp thread-id)
               (not (string-empty-p thread-id)))
    (error "Invalid thread id: %S" thread-id))
  (cl-flet ((request (include-turns)
              (codex-ide--request-sync
               session
               "thread/read"
               (codex-ide--thread-read-params thread-id include-turns))))
    (if (not include-turns)
        (request nil)
      (condition-case err
          (request t)
        (error
         (let ((response (ignore-errors (request nil))))
           (if (and response (codex-ide--thread-read-unstarted-p response))
               response
             (signal (car err) (cdr err)))))))))

(defun codex-ide--thread-read-response-thread (response)
  "Return thread metadata from a `thread/read' RESPONSE."
  (or (alist-get 'thread response) response))

(defun codex-ide--start-thread-compaction (&optional session thread-id)
  "Start first-class context compaction for THREAD-ID using SESSION."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (unless (and (stringp thread-id)
               (not (string-empty-p thread-id)))
    (error "Invalid thread id: %S" thread-id))
  (codex-ide--request-sync
   session
   "thread/compact/start"
   `((threadId . ,thread-id))))

(defun codex-ide--request-error-message (error)
  "Return the message of a failed request's ERROR, or nil without one.
ERROR is what an asynchronous request's callback receives."
  (and (listp error) (alist-get 'message error)))

(defun codex-ide--initialize-app-server (session)
  "Send the `initialize' handshake for SESSION."
  (codex-ide--request-sync
   session
   "initialize"
   `((clientInfo . ((name . "emacs")
                    (version . "0.2.0")))
     (capabilities . ((experimentalApi . t)
                      ,@(codex-ide-mcp-elicitation-capabilities))))))

(defun codex-ide--start-thread (session &optional buffer)
  "Start a new thread for SESSION and return its id.
The thread's settings are read in BUFFER, SESSION's buffer by default.
SESSION forgets its model, then remembers the model and reasoning effort
Codex reports for the thread."
  (codex-ide--clear-session-model-name session)
  (let ((result (codex-ide--request-sync
                 session
                 "thread/start"
                 (with-current-buffer (or buffer
                                          (codex-ide-session-buffer session))
                   (codex-ide--thread-start-params session)))))
    (codex-ide--remember-reasoning-effort session result)
    (codex-ide--remember-model-name session result)
    (codex-ide--extract-thread-id result)))

(defun codex-ide--resume-thread (session thread-id)
  "Resume THREAD-ID in SESSION.
SESSION remembers the model, reasoning effort, and collaboration mode
Codex reports for the thread, adopting the mode even when another one
was chosen locally."
  (let ((result (codex-ide--request-sync
                 session
                 "thread/resume"
                 (with-current-buffer (codex-ide-session-buffer session)
                   (codex-ide--thread-resume-params thread-id session)))))
    (codex-ide--remember-reasoning-effort session result)
    (codex-ide--remember-model-name session result)
    (codex-ide-plan-sync-from-server
     session (codex-ide-protocol-payloads-collaboration-mode result) t)
    nil))

(defun codex-ide--remember-thread-model (session thread)
  "Make SESSION forget its model, then remember THREAD's.
THREAD is as `codex-ide--read-thread' returns it, or nil."
  (codex-ide--clear-session-model-name session)
  (codex-ide--remember-model-name session thread))

(defun codex-ide--unsubscribe-thread (session thread-id)
  "Stop SESSION receiving notifications for THREAD-ID."
  (codex-ide--request-sync
   session "thread/unsubscribe" `((threadId . ,thread-id))))

(defun codex-ide--user-input-items (input)
  "Return Codex's input items for codex-ide's user INPUT.
INPUT is a list of plists, each one of:

  (:type text :text STRING)
  (:type image :path FILE [:detail DETAIL]), FILE an absolute file name
  (:type skill :name NAME :path FILE), FILE the skill's SKILL.md"
  (vconcat
   (mapcar
    (lambda (part)
      (pcase (plist-get part :type)
        ('text `((type . "text") (text . ,(plist-get part :text))))
        ('image `((type . "localImage")
                  (path . ,(plist-get part :path))
                  ,@(when-let* ((detail (plist-get part :detail)))
                      `((detail . ,detail)))))
        ('skill `((type . "skill")
                  (name . ,(plist-get part :name))
                  (path . ,(plist-get part :path))))
        (type (error "Unknown user input type: %S" type))))
    input)))

(defun codex-ide--steer-turn (session thread-id turn-id input)
  "Add user INPUT to the running turn TURN-ID of THREAD-ID in SESSION.
INPUT is as `codex-ide--user-input-items' describes it."
  (codex-ide--request-sync
   session
   "turn/steer"
   `((threadId . ,thread-id)
     (expectedTurnId . ,turn-id)
     (input . ,(codex-ide--user-input-items input)))))

(defun codex-ide--interrupt-turn (session turn-id)
  "Interrupt the running turn TURN-ID of SESSION's thread."
  (codex-ide--request-sync
   session
   "turn/interrupt"
   `((threadId . ,(codex-ide-session-thread-id session))
     (turnId . ,turn-id))))

(defun codex-ide--read-rate-limits (session callback)
  "Read SESSION's account rate limits, then call CALLBACK.
CALLBACK receives the rate limits, converted as in
codex-ide-protocol-payloads.el, and an error, as for
`codex-ide--request-async'."
  (codex-ide--request-async
   session "account/rateLimits/read" nil
   (lambda (result error)
     (funcall callback
              (codex-ide-protocol-payloads-rate-limits
               (alist-get 'rateLimits result))
              error))))

(defun codex-ide--list-skills (&optional session force-reload)
  "List available skills using SESSION.
When FORCE-RELOAD is non-nil, ask app-server to re-scan skills from disk."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (codex-ide-protocol-payloads-skills
   (codex-ide--request-sync
    session
    "skills/list"
    (codex-ide--skills-list-params session force-reload))))

(defun codex-ide--set-skill-enabled (session path enabled)
  "Set the skill at PATH to ENABLED through SESSION."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (unless (and (stringp path) (not (string-empty-p path)))
    (error "Invalid skill path: %S" path))
  (codex-ide--request-sync
   session
   "skills/config/write"
   `((path . ,path)
     (enabled . ,(if enabled t :json-false)))))

(defun codex-ide--plugin-list-params (session &optional force-refetch)
  "Build `plugin/list' params for SESSION.
When FORCE-REFETCH is non-nil, refresh remote marketplace catalogs."
  (let ((directory (and session (codex-ide-session-directory session))))
    (delq nil
          `(,@(when directory
                `((cwds . ,(vector directory))))
            ,@(when force-refetch
                '((forceRefetch . t)))))))

(defun codex-ide--converting-callback (converter callback)
  "Return a request callback that calls CALLBACK with its result converted.
CONVERTER converts a successful result; CALLBACK receives that and the
error, as request callbacks do."
  (lambda (result error)
    (funcall callback (and (not error) (funcall converter result)) error)))

(defun codex-ide--list-plugins (&optional session force-refetch)
  "List available plugins using SESSION.
When FORCE-REFETCH is non-nil, refresh remote marketplace catalogs.  The
listing is as `codex-ide-protocol-payloads-plugins' returns it."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (codex-ide-protocol-payloads-plugins
   (codex-ide--request-sync
    session "plugin/list"
    (codex-ide--plugin-list-params session force-refetch))))

(defun codex-ide--list-plugins-async (session force-refetch callback)
  "List available plugins for SESSION asynchronously.
When FORCE-REFETCH is non-nil, refresh remote marketplace catalogs.
CALLBACK is called with the listing, as `codex-ide--list-plugins' returns
it, and an error."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (codex-ide--request-async
   session
   "plugin/list"
   (codex-ide--plugin-list-params session force-refetch)
   (codex-ide--converting-callback
    #'codex-ide-protocol-payloads-plugins callback)))

(defun codex-ide--installed-plugins-params (session)
  "Build `plugin/installed' params for SESSION."
  (let ((directory (and session (codex-ide-session-directory session))))
    (if directory
        `((cwds . [,directory]))
      (make-hash-table))))

(defun codex-ide--installed-plugins (&optional session)
  "List installed plugins for SESSION and wait for the response.
The listing is as `codex-ide-protocol-payloads-plugins' returns it."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (codex-ide-protocol-payloads-plugins
   (codex-ide--request-sync
    session "plugin/installed"
    (codex-ide--installed-plugins-params session))))

(defun codex-ide--installed-plugins-async (session callback)
  "List installed plugins for SESSION asynchronously via CALLBACK.
CALLBACK is called with the listing, as `codex-ide--installed-plugins'
returns it, and an error.  The response is small, so this is a cheap way to
learn installed and enabled state without the full catalog."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (codex-ide--request-async
   session "plugin/installed"
   (codex-ide--installed-plugins-params session)
   (codex-ide--converting-callback
    #'codex-ide-protocol-payloads-plugins callback)))

(defun codex-ide--plugin-location-params (plugin marketplace)
  "Build location params for PLUGIN in MARKETPLACE.
Both are as `codex-ide-protocol-payloads-plugins' lists them."
  (let ((path (plist-get marketplace :path))
        (remote-id (plist-get plugin :remote-id)))
    (if path
        `((pluginName . ,(plist-get plugin :name))
          (marketplacePath . ,path))
      `((pluginName . ,(or remote-id (plist-get plugin :name)))
        (remoteMarketplaceName . ,(plist-get marketplace :name))))))

(defun codex-ide--read-plugin (session plugin marketplace)
  "Read details for PLUGIN in MARKETPLACE using SESSION.
The detail is as `codex-ide-protocol-payloads-plugin-detail' returns it."
  (codex-ide-protocol-payloads-plugin-detail
   (codex-ide--request-sync
    session "plugin/read"
    (codex-ide--plugin-location-params plugin marketplace))))

(defun codex-ide--read-plugin-async (session plugin marketplace callback)
  "Read details for PLUGIN in MARKETPLACE asynchronously via CALLBACK.
CALLBACK receives the detail, as `codex-ide--read-plugin' returns it, and
an error."
  (codex-ide--request-async
   session "plugin/read"
   (codex-ide--plugin-location-params plugin marketplace)
   (codex-ide--converting-callback
    #'codex-ide-protocol-payloads-plugin-detail callback)))

(defun codex-ide--install-plugin (session plugin marketplace)
  "Install PLUGIN from MARKETPLACE using SESSION."
  (codex-ide--request-sync
   session "plugin/install"
   (codex-ide--plugin-location-params plugin marketplace)))

(defun codex-ide--install-plugin-async (session plugin marketplace callback)
  "Install PLUGIN from MARKETPLACE asynchronously via CALLBACK."
  (codex-ide--request-async
   session "plugin/install"
   (codex-ide--plugin-location-params plugin marketplace)
   callback))

(defun codex-ide--uninstall-plugin (session plugin-id)
  "Uninstall PLUGIN-ID using SESSION."
  (unless (and (stringp plugin-id) (not (string-empty-p plugin-id)))
    (error "Invalid plugin id: %S" plugin-id))
  (codex-ide--request-sync
   session "plugin/uninstall" `((pluginId . ,plugin-id))))

(defun codex-ide--uninstall-plugin-async (session plugin-id callback)
  "Uninstall PLUGIN-ID asynchronously via CALLBACK."
  (unless (and (stringp plugin-id) (not (string-empty-p plugin-id)))
    (error "Invalid plugin id: %S" plugin-id))
  (codex-ide--request-async
   session "plugin/uninstall" `((pluginId . ,plugin-id)) callback))

(defun codex-ide--set-plugin-enabled (session plugin-id enabled)
  "Set PLUGIN-ID to ENABLED in the user configuration using SESSION."
  (unless (and (stringp plugin-id) (not (string-empty-p plugin-id)))
    (error "Invalid plugin id: %S" plugin-id))
  (let ((response
         (codex-ide--request-sync
          session "config/value/write"
          `((keyPath . ,(format "plugins.%s.enabled" plugin-id))
            (value . ,(if enabled t :json-false))
            (mergeStrategy . "replace")))))
    (unless (equal (alist-get 'status response) "ok")
      (error "Plugin setting was overridden: %S"
             (alist-get 'overriddenMetadata response)))
    response))

(defun codex-ide--set-plugin-enabled-async
    (session plugin-id enabled callback)
  "Set PLUGIN-ID to ENABLED asynchronously via CALLBACK."
  (unless (and (stringp plugin-id) (not (string-empty-p plugin-id)))
    (error "Invalid plugin id: %S" plugin-id))
  (codex-ide--request-async
   session "config/value/write"
   `((keyPath . ,(format "plugins.%s.enabled" plugin-id))
     (value . ,(if enabled t :json-false))
     (mergeStrategy . "replace"))
   (lambda (result error)
     (if (or error (equal (alist-get 'status result) "ok"))
         (funcall callback result error)
       (funcall callback nil
                `((message . ,(format
                               "Plugin setting was overridden: %S"
                               (alist-get 'overriddenMetadata result)))))))))

(defun codex-ide--list-collaboration-modes (&optional session)
  "Return collaboration mode presets advertised for SESSION.
They are as `codex-ide-protocol-payloads-collaboration-modes' returns them."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (let* ((response
          (codex-ide--request-sync
           session "collaborationMode/list" (make-hash-table)))
         (data (alist-get 'data response)))
    (unless (or (vectorp data) (proper-list-p data))
      (error "App server returned invalid collaboration mode presets"))
    (codex-ide-protocol-payloads-collaboration-modes data)))

(defun codex-ide--list-skills-async (session force-reload callback)
  "List available skills for SESSION asynchronously.
When FORCE-RELOAD is non-nil, ask app-server to re-scan skills from disk.
CALLBACK is called with the skills, converted as in
codex-ide-protocol-payloads.el, and an error."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (codex-ide--request-async
   session
   "skills/list"
   (codex-ide--skills-list-params session force-reload)
   (codex-ide--converting-callback
    #'codex-ide-protocol-payloads-skills callback)))

(defun codex-ide--extract-thread-id (result)
  "Extract the thread id from RESULT."
  (alist-get 'id (alist-get 'thread result)))

(defun codex-ide--extract-reasoning-effort (payload)
  "Extract a reasoning effort string from PAYLOAD, if present."
  (let ((thread-settings (and (listp payload)
                              (alist-get 'threadSettings payload))))
    (or (alist-get 'reasoningEffort payload)
        (alist-get 'reasoningEffort (alist-get 'thread payload))
        (alist-get 'reasoningEffort (alist-get 'turn payload))
        (and (listp thread-settings)
             (alist-get 'effort thread-settings)))))

(defun codex-ide--remember-reasoning-effort (session payload)
  "Persist reasoning effort from PAYLOAD into SESSION metadata."
  (when-let* ((effort (codex-ide--extract-reasoning-effort payload)))
    (codex-ide--session-metadata-put session :reasoning-effort effort)))

(defun codex-ide--extract-model-name (payload)
  "Extract a model string from PAYLOAD, if present."
  (let* ((thread (and (listp payload) (alist-get 'thread payload)))
         (turn (and (listp payload) (alist-get 'turn payload)))
         (item (and (listp payload) (alist-get 'item payload)))
         (result (and (listp payload) (alist-get 'result payload)))
         (thread-settings (and (listp payload) (alist-get 'threadSettings payload)))
         (root (or (and (listp payload)
                        (or (alist-get 'config payload)
                            (alist-get 'effectiveConfig payload)))
                   payload))
         (settings (and (listp root)
                        (or (codex-ide--alist-get-safe 'settings root)
                            (codex-ide--alist-get-safe 'config root)))))
    (seq-find
     (lambda (value)
       (and (stringp value)
            (not (string-empty-p value))))
     (list (and (listp payload) (alist-get 'model payload))
           (and (listp payload) (alist-get 'modelName payload))
           (and (listp thread) (alist-get 'model thread))
           (and (listp thread) (alist-get 'modelName thread))
           (and (listp turn) (alist-get 'model turn))
           (and (listp turn) (alist-get 'modelName turn))
           (and (listp item) (alist-get 'model item))
           (and (listp item) (alist-get 'modelName item))
           (and (listp result) (alist-get 'model result))
           (and (listp result) (alist-get 'modelName result))
           (and (listp thread-settings) (alist-get 'model thread-settings))
           (and (listp thread-settings) (alist-get 'modelName thread-settings))
           (and (listp root) (codex-ide--alist-get-safe 'model root))
           (and (listp settings) (codex-ide--alist-get-safe 'model settings))))))

(defun codex-ide--set-session-model-name (session model)
  "Store MODEL as SESSION's effective model."
  (codex-ide--session-metadata-put
   session
   :model-name
   (and (stringp model)
        (not (string-empty-p model))
        model)))

(defun codex-ide--clear-session-model-name (session)
  "Clear SESSION's remembered model state."
  (codex-ide--session-metadata-put session :model-name nil)
  (codex-ide--session-metadata-put session :model-name-requested nil))

(defun codex-ide--remember-model-name (session payload)
  "Persist model information from PAYLOAD into SESSION metadata."
  (when-let* ((model (codex-ide--extract-model-name payload)))
    (codex-ide--set-session-model-name session model)
    t))

(defun codex-ide--remember-or-request-model-name (session payload)
  "Persist model from PAYLOAD, or request it if SESSION does not know it."
  (or (codex-ide--remember-model-name session payload)
      (progn
        (codex-ide--request-server-model-name session)
        nil)))

(defun codex-ide--thread-read-turns (thread-read)
  "Return turn history from THREAD-READ."
  (or (alist-get 'turns thread-read)
      (alist-get 'turns (alist-get 'thread thread-read))
      []))

(defun codex-ide--thread-read-items (turn)
  "Return ordered transcript items for TURN."
  (or (alist-get 'items turn)
      (alist-get 'messages turn)
      []))

(defun codex-ide--thread-read--message-text (message)
  "Extract readable text from a MESSAGE-like alist."
  (let ((text (or (alist-get 'text message)
                  (alist-get 'message message)
                  (alist-get 'prompt message)
                  (alist-get 'summary message)
                  (alist-get 'content message))))
    (cond
     ((stringp text) text)
     ((vectorp text)
      (string-join
       (delq nil
             (mapcar #'codex-ide--thread-read--message-text
                     (append text nil)))
       "\n"))
     ((listp text)
      (string-join
       (delq nil
             (mapcar #'codex-ide--thread-read--message-text text))
       "\n"))
     (t nil))))

(defun codex-ide--thread-read--item-kind (item)
  "Return a normalized kind symbol for thread ITEM."
  (let ((type (alist-get 'type item)))
    (cond
     ((member type '("userMessage" userMessage "user" user)) 'user)
     ((member type '("agentMessage" agentMessage
                     "assistantMessage" assistantMessage
                     "assistant" assistant)) 'assistant)
     ((member (alist-get 'role item) '("user" user)) 'user)
     ((member (alist-get 'role item) '("assistant" assistant)) 'assistant)
     ((member (alist-get 'source item) '("user" user)) 'user)
     ((member (alist-get 'source item) '("assistant" assistant)) 'assistant)
     ((member (alist-get 'author item) '("user" user)) 'user)
     ((member (alist-get 'author item) '("assistant" assistant)) 'assistant)
     (t nil))))

(cl-defun codex-ide--list-threads-page
    (&optional session &key cwd parent-thread-id limit sort-key cursor archived)
  "Return one page of threads using SESSION.
CWD filters the result to an exact working directory when non-nil.  Omitting
CWD requests threads across all directories.  PARENT-THREAD-ID restricts the
result to direct children of that thread.  LIMIT controls the page size,
SORT-KEY defaults to `updated_at', and CURSOR continues a previous page.
When ARCHIVED is non-nil, request archived threads."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (let* ((limit (or limit codex-ide-thread-list-default-limit))
         (sort-key (or sort-key "updated_at"))
         (params
          (delq nil
                `(,(when cwd `(cwd . ,cwd))
                  ,(when parent-thread-id
                     `(parentThreadId . ,parent-thread-id))
                  (limit . ,limit)
                  (sortKey . ,sort-key)
                  ,(when archived '(archived . t))
                  ,(when cursor `(cursor . ,cursor))))))
    (codex-ide--request-sync session "thread/list" params)))

(cl-defun codex-ide--list-threads (&optional session &key limit sort-key)
  "List threads for the current working directory using SESSION.

When LIMIT is nil, use `codex-ide-thread-list-default-limit'.  When
SORT-KEY is nil, sort by `updated_at'."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (let* ((result
          (codex-ide--list-threads-page
           session
           :cwd (codex-ide-session-directory session)
           :limit limit
           :sort-key sort-key))
         (data (alist-get 'data result)))
    (append data nil)))

(cl-defun codex-ide--list-threads-across-directories
    (&optional session &key limit sort-key archived)
  "List all threads across directories using SESSION.

LIMIT is the page size and defaults to `codex-ide-thread-list-default-limit'.
SORT-KEY defaults to `updated_at'.  Follow every server pagination cursor.
When ARCHIVED is non-nil, list archived threads instead of active threads."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (let ((cursor nil)
        (threads nil)
        (seen-cursors (make-hash-table :test #'equal))
        page
        next-cursor)
    (while
        (progn
          (setq page
                (codex-ide--list-threads-page
                 session
                 :limit limit
                 :sort-key sort-key
                 :archived archived
                 :cursor cursor))
          (setq threads
                (nconc threads (append (alist-get 'data page) nil)))
          (setq next-cursor (alist-get 'nextCursor page))
          (when (and next-cursor (gethash next-cursor seen-cursors))
            (error "Codex thread listing returned a repeated pagination cursor"))
          (when next-cursor
            (puthash next-cursor t seen-cursors))
          (setq cursor next-cursor))
      cursor)
    threads))

(cl-defun codex-ide--list-thread-turns (session thread-id &key until limit)
  "Return THREAD-ID's turns with their full items, oldest first, using SESSION.
Turns are read newest first with `thread/turns/list'.  When UNTIL is
non-nil, reading stops at the first turn, counting back from the newest,
for which UNTIL returns non-nil; that turn is the oldest one returned.
The first page has LIMIT turns, 4 by default, and each next page twice as
many, up to 64: a fork read until its fork point usually stops early."
  (let ((limit (or limit 4))
        (cursor nil)
        (turns nil)
        (seen-cursors (make-hash-table :test #'equal))
        (done nil))
    (while (not done)
      (let* ((page (codex-ide--request-sync
                    session "thread/turns/list"
                    (delq nil
                          `((threadId . ,thread-id)
                            (sortDirection . "desc")
                            (itemsView . "full")
                            (limit . ,limit)
                            ,(when cursor `(cursor . ,cursor))))))
             (data (append (alist-get 'data page) nil)))
        (while (and data (not done))
          (let ((turn (pop data)))
            (push turn turns)
            (when (and until (funcall until turn))
              (setq done t))))
        (setq cursor (alist-get 'nextCursor page)
              limit (min 64 (* 2 limit)))
        (cond
         ((or done (null cursor)) (setq done t))
         ((gethash cursor seen-cursors)
          (error "Codex turn listing returned a repeated pagination cursor"))
         (t (puthash cursor t seen-cursors)))))
    turns))

(defvar codex-ide--fork-source-cache (make-hash-table :test #'equal)
  "Hash table of thread ids to the id they were forked from, or `none'.
A thread's source never changes, so it is read once per Emacs session.")

(defun codex-ide--thread-fork-source (session thread)
  "Return the id listed THREAD was forked from, read through SESSION, or nil.
`thread/list' sends `forkedFromId' as null even for forks, so a thread is
read without its turns, once: the answer is cached."
  (let* ((thread-id (alist-get 'id thread))
         (cached (gethash thread-id codex-ide--fork-source-cache)))
    (cond
     (cached (and (stringp cached) cached))
     ((alist-get 'forkedFromId thread))
     (t
      (when-let* ((read (ignore-errors
                          (codex-ide--thread-read-response-thread
                           (codex-ide--read-thread session thread-id nil)))))
        ;; A failed read is not cached, so it is tried again next time.
        (let ((source (alist-get 'forkedFromId read)))
          (puthash thread-id (or source 'none) codex-ide--fork-source-cache)
          source))))))

(defun codex-ide--list-fork-sources (session &optional threads)
  "Return (THREAD-ID . SOURCE-ID) for every fork among THREADS.
THREADS defaults to every thread SESSION lists, in every directory: a
fork can run in another directory than its source."
  (delq nil
        (mapcar (lambda (thread)
                  (when-let* ((source (codex-ide--thread-fork-source
                                       session thread)))
                    (cons (alist-get 'id thread) source)))
                (or threads
                    (codex-ide--list-threads-across-directories session)))))

(defun codex-ide--list-fork-threads (session thread-id)
  "Return the listed threads forked directly from THREAD-ID, using SESSION."
  (let ((threads (codex-ide--list-threads-across-directories session)))
    (seq-filter (lambda (thread)
                  (equal (codex-ide--thread-fork-source session thread)
                         thread-id))
                threads)))

(cl-defun codex-ide--list-child-threads
    (&optional session parent-thread-id &key limit sort-key)
  "List every direct child of PARENT-THREAD-ID using SESSION.

LIMIT is the page size and defaults to `codex-ide-thread-list-default-limit'.
SORT-KEY defaults to `updated_at'.  Follow every server pagination cursor."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (unless (and (stringp parent-thread-id)
               (not (string-empty-p parent-thread-id)))
    (error "Invalid parent thread id: %S" parent-thread-id))
  (let ((cursor nil)
        (threads nil)
        (seen-cursors (make-hash-table :test #'equal))
        page
        next-cursor)
    (while
        (progn
          (setq page
                (codex-ide--list-threads-page
                 session
                 :parent-thread-id parent-thread-id
                 :limit limit
                 :sort-key sort-key
                 :cursor cursor))
          (setq threads
                (nconc threads (append (alist-get 'data page) nil)))
          (setq next-cursor (alist-get 'nextCursor page))
          (when (and next-cursor (gethash next-cursor seen-cursors))
            (error "Codex child thread listing returned a repeated pagination cursor"))
          (when next-cursor
            (puthash next-cursor t seen-cursors))
          (setq cursor next-cursor))
      cursor)
    threads))

(defun codex-ide--list-models (&optional session)
  "List available models using SESSION."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (let ((cursor nil)
        (models nil)
        (page nil))
    (while
        (progn
          (setq page
                (codex-ide--request-sync
                 session
                 "model/list"
                 (delq nil
                       `((limit . 100)
                         ,@(when cursor
                             `((cursor . ,cursor)))))))
          (setq models (nconc models (append (alist-get 'data page) nil))
                cursor (alist-get 'nextCursor page))
          cursor))
    models))

(defun codex-ide--config-read-params (&optional session)
  "Build `config/read` params for SESSION."
  (let ((directory (and session (codex-ide-session-directory session))))
    `((includeLayers . :json-false)
      ,@(when directory
          `((cwd . ,directory))))))

(defun codex-ide--config-read (&optional session)
  "Read the effective app-server configuration using SESSION."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (codex-ide--request-sync
   session
   "config/read"
   (codex-ide--config-read-params session)))

(defun codex-ide--default-model-name (&optional session)
  "Return the server-recommended default model name using SESSION."
  (when-let* ((models (codex-ide--list-models session))
              (default-model (seq-find
                              (lambda (model)
                                (not (memq (alist-get 'isDefault model)
                                           '(nil :json-false))))
                              models))
              (name (or (alist-get 'model default-model)
                        (alist-get 'id default-model))))
    (and (stringp name)
         (not (string-empty-p name))
         name)))

(defun codex-ide--server-model-name (&optional session)
  "Return the cached session model name for SESSION, if known."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (let ((cached (codex-ide--session-metadata-get session :model-name)))
    (cond
     ((eq cached :unknown) "unknown")
     ((stringp cached) cached)
     (t nil))))

(defun codex-ide--session-model-needs-refresh-p (session)
  "Return non-nil when SESSION should retry fetching its server model."
  (not (stringp (codex-ide--session-metadata-get session :model-name))))

(defun codex-ide--handle-server-model-name-resolved (session model)
  "Store MODEL for SESSION and refresh the header line."
  (codex-ide--session-metadata-put session :model-name (or model :unknown))
  (codex-ide-log-message
   session
   "Server model resolved as %s"
   (or model "unknown"))
  (when (buffer-live-p (codex-ide-session-buffer session))
    (codex-ide--update-header-line session)))

(defun codex-ide--request-server-model-name (&optional session)
  "Request SESSION's server-derived model name without blocking."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (let ((token (list 'model-name-request)))
    (when (and session
               (codex-ide--session-model-needs-refresh-p session)
               (not (consp (codex-ide--session-metadata-get
                            session
                            :model-name-requested)))
               (process-live-p (codex-ide-session-process session)))
      (codex-ide--session-metadata-put session :model-name-requested token)
      (codex-ide--request-async
       session
       "config/read"
       (codex-ide--config-read-params session)
       (lambda (result error)
         (when (eq (codex-ide--session-metadata-get
                    session
                    :model-name-requested)
                   token)
           (codex-ide--session-metadata-put session :model-name-requested nil)
           (when (codex-ide--session-model-needs-refresh-p session)
             (let ((model (and (not error)
                               (codex-ide--extract-model-name result))))
               (codex-ide--handle-server-model-name-resolved session model)))))))))

(defun codex-ide--ensure-server-model-name (&optional session)
  "Request SESSION's server-derived model name once, without blocking."
  (codex-ide--request-server-model-name session))

(defun codex-ide--available-models (&optional session)
  "Return visible model entries for SESSION's workspace, or nil on failure."
  (let* ((working-dir
          (condition-case nil
              (or (and session (codex-ide-session-directory session))
                  (codex-ide--get-working-directory))
            (error nil)))
         (cache codex-ide--model-list-interaction-cache)
         (missing (make-symbol "missing"))
         (cached (if (hash-table-p cache)
                     (gethash working-dir cache missing)
                   missing)))
    (cond
     ((null working-dir)
      nil)
     ((not (eq cached missing))
      cached)
     (t
      (let ((models
             (condition-case nil
                 (progn
                   (unless (codex-ide--ensure-cli)
                     (error "Codex CLI not available"))
                   (codex-ide--cleanup-dead-sessions)
                   (codex-ide--ensure-active-buffer-tracking)
                   (let ((query-session
                          (or (codex-ide--query-session-for-thread-selection
                               working-dir)
                              (codex-ide--ensure-query-session-for-thread-selection
                               working-dir))))
                     (codex-ide--list-models query-session)))
               (error nil))))
        (when (hash-table-p cache)
          (puthash working-dir models cache))
        models)))))

(defun codex-ide--model-entry-name (entry)
  "Return the model name from app-server model ENTRY."
  (when (proper-list-p entry)
    (let ((name (or (alist-get 'model entry)
                    (alist-get 'id entry))))
      (and (stringp name)
           (not (string-empty-p name))
           name))))

(defun codex-ide--available-model-names (&optional _context session)
  "Return visible model names for SESSION's workspace, or nil on failure."
  (delete-dups
   (delq nil
         (mapcar #'codex-ide--model-entry-name
                 (codex-ide--available-models session)))))

(defun codex-ide--model-entry (models model &optional session)
  "Return MODEL's entry from MODELS, or the effective default for SESSION."
  (let* ((explicit-default-p
          (or (and (stringp model) (string-empty-p model))
	      (and (null model)
                   session
                   (codex-ide-config--session-value-bound-p 'model session)
                   (null (codex-ide-config-session-value 'model session)))))
         (configured-model
          (and (not explicit-default-p)
	       (codex-ide-config-effective-value 'model session)))
         (server-model
          (and (not explicit-default-p)
	       session
	       (codex-ide--server-model-name session)))
         (server-model
          (and (stringp server-model)
	       (not (string-empty-p server-model))
	       (not (equal server-model "unknown"))
	       server-model))
         (model (and (not explicit-default-p)
                     (or model configured-model server-model))))
    (if (and (stringp model) (not (string-empty-p model)))
        (seq-find (lambda (entry)
                    (equal (codex-ide--model-entry-name entry) model))
                  models)
      (seq-find (lambda (entry)
                  (and (codex-ide--model-entry-name entry)
                       (eq (alist-get 'isDefault entry) t)))
                models))))

(defun codex-ide--reasoning-effort-name (entry)
  "Return the reasoning effort name from metadata ENTRY, or nil if invalid."
  (when (proper-list-p entry)
    (let ((name (alist-get 'reasoningEffort entry)))
      (and (stringp name)
           (not (string-empty-p name))
           name))))

(defun codex-ide--reasoning-effort-options (&optional model session)
  "Return reasoning effort choices and default for MODEL in SESSION.
Return nil when app-server does not provide usable model metadata."
  (when-let* ((models (codex-ide--available-models session))
	      (entry (codex-ide--model-entry models model session))
	      (efforts (alist-get 'supportedReasoningEfforts entry))
	      ((or (proper-list-p efforts) (vectorp efforts)))
	      ((> (length efforts) 0))
	      ((seq-every-p #'codex-ide--reasoning-effort-name efforts))
	      (choices
	       (delete-dups
                (mapcar #'codex-ide--reasoning-effort-name
                        (append efforts nil))))
	      (default (alist-get 'defaultReasoningEffort entry))
	      ((and (stringp default)
                    (not (string-empty-p default))
                    (member default choices))))
    (list :choices choices :default default)))

(defun codex-ide--fast-service-tier (&optional session)
  "Return the app-server service tier implied by SESSION's Fast setting."
  (when (equal (codex-ide-config-effective-value 'fast session) "on")
    "priority"))

(defun codex-ide--bounded-error-summary (err &optional limit)
  "Return a printed summary of ERR no longer than LIMIT characters.
Nested and long error data are abbreviated so large protocol payloads are
never printed in full."
  (let* ((limit (or limit 500))
         (printed (let ((print-length 8)
                        (print-level 3)
                        (print-escape-newlines t))
                    (prin1-to-string err))))
    (if (> (length printed) limit)
        (concat (substring printed 0 limit) "...")
      printed)))

(defun codex-ide--handle-response (&optional session message)
  "Handle a JSON-RPC response MESSAGE for SESSION."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (let* ((id (alist-get 'id message))
         (pending (gethash id (codex-ide-session-pending-requests session))))
    (codex-ide-log-message
     session
     "Received response for id=%s%s"
     id
     (if (alist-get 'error message) " with error" ""))
    (when pending
      ;; Callback errors would otherwise escape the process filter, where Emacs
      ;; prints the complete error data.  For large responses, that data can be
      ;; tens of megabytes, so report only a bounded summary.
      (condition-case-unless-debug err
      (funcall pending
	       (alist-get 'result message)
                   (alist-get 'error message))
        (error
         (let ((summary (codex-ide--bounded-error-summary err)))
           (codex-ide-log-message
            session "Response callback for id=%s failed: %s" id summary)
           (message "Codex response handler failed: %s" summary)))))))

(provide 'codex-ide-protocol)

;;; codex-ide-protocol.el ends here
