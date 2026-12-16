;;; codex-ide-session.el --- Session and process lifecycle for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; This module owns lifecycle management for live Codex app-server sessions.
;;
;; It is the place where codex-ide decides how to:
;;
;; - Detect and launch the Codex CLI.
;; - Create, initialize, tear down, and clean up session objects and their
;;   backing processes.
;; - Parse process output into JSON messages and dispatch them to protocol or
;;   transcript handlers.
;; - Start new sessions, continue stored threads, resume selected threads, stop
;;   sessions, reset the current session, and interrupt running turns.
;; - Show the session buffer in a window after lifecycle transitions.
;;
;; This file deliberately does not own transcript mutation details or prompt UI
;; state transitions.  It delegates those to `codex-ide-transcript.el`.  It
;; also delegates JSON-RPC request semantics to `codex-ide-protocol.el`.  The
;; goal is a clear controller boundary: this file decides *which session/process
;; operation should happen now*, while transcript and protocol modules handle
;; their narrower concerns.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-context)
(require 'codex-ide-core)
(require 'codex-ide-errors)
(require 'codex-ide-header)
(require 'codex-ide-log)
(require 'codex-ide-mcp-bridge)
(require 'codex-ide-mcp-elicitation)
(require 'codex-ide-plan)
(require 'codex-ide-protocol)
(require 'codex-ide-protocol-receive)
(require 'codex-ide-protocol-skills)
(require 'codex-ide-renderer)
(require 'codex-ide-session-mode)
(require 'codex-ide-threads)
(require 'codex-ide-transcript)
(require 'codex-ide-usage)
(require 'codex-ide-websocket)
(require 'codex-ide-window)

(defvar codex-ide-app-server-transport)
(defvar codex-ide-cli-path)
(defvar codex-ide-buffer-name-prefix)
(defvar codex-ide-cli-extra-flags)
(defvar codex-ide-new-session-split)
(defvar codex-ide-display-buffer-pop-up-action)
(defvar codex-ide--display-buffer-other-window-pop-up-action)
(defvar codex-ide-select-window-on-open)
(defvar codex-ide--cli-available nil
  "Whether the Codex CLI has been detected successfully.")

(declare-function codex-ide-delete-session-thread "codex-ide-delete-session-thread"
                  (thread-id &optional skip-confirmation))

(defconst codex-ide--deferred-usage-refresh-delay 0.5
  "Seconds to wait before refreshing account usage after showing a session.")

(defun codex-ide--elapsed-ms (start-time)
  "Return elapsed milliseconds since START-TIME."
  (* 1000.0 (- (float-time) start-time)))

(defun codex-ide--schedule-usage-refresh (session)
  "Schedule a noncritical account usage refresh for SESSION."
  (when (and session
             (process-live-p (codex-ide-session-process session)))
    (when-let* ((timer (codex-ide--session-metadata-get
                        session
                        :deferred-usage-refresh-timer)))
      (when (timerp timer)
        (cancel-timer timer)))
    (codex-ide-log-message
     session
     "Scheduling account rate limits refresh in %.1fs"
     codex-ide--deferred-usage-refresh-delay)
    (codex-ide--session-metadata-put
     session
     :deferred-usage-refresh-timer
     (run-at-time
      codex-ide--deferred-usage-refresh-delay
      nil
      (lambda (refresh-session)
        (when refresh-session
          (codex-ide--session-metadata-put
           refresh-session
           :deferred-usage-refresh-timer
           nil)
          (codex-ide-usage-refresh-rate-limits refresh-session)))
      session))))

(defun codex-ide--detect-cli ()
  "Detect whether the Codex CLI is available."
  (setq codex-ide--cli-available
        (condition-case nil
            (eq (call-process codex-ide-cli-path nil nil nil "--version") 0)
          (error nil))))

(defun codex-ide--ensure-cli ()
  "Ensure the Codex CLI is available."
  (unless codex-ide--cli-available
    (codex-ide--detect-cli))
  codex-ide--cli-available)

(defun codex-ide--app-server-command ()
  "Build the `codex app-server` command list."
  (append (pcase codex-ide-app-server-transport
            ('daemon
             (list codex-ide-cli-path "app-server" "proxy"))
            (_
             (list codex-ide-cli-path "app-server" "--listen" "stdio://")))
          (unless (eq codex-ide-app-server-transport 'daemon)
            (codex-ide-mcp-bridge-mcp-config-args))
          (when (not (string-empty-p codex-ide-cli-extra-flags))
            (split-string-shell-command codex-ide-cli-extra-flags))))

(defun codex-ide--ensure-app-server-daemon ()
  "Start the shared Codex app-server daemon when it is not already running."
  (with-temp-buffer
    (let ((exit-status
           (condition-case err
               (call-process codex-ide-cli-path nil (list t t) nil
                             "app-server" "daemon" "start")
             (error
              (user-error "Unable to start shared Codex daemon: %s"
                          (error-message-string err))))))
      (unless (and (integerp exit-status) (zerop exit-status))
        (let ((detail (string-trim (buffer-string))))
          (user-error "Unable to start shared Codex daemon%s"
                      (if (string-empty-p detail)
                          (format " (exit %s)" exit-status)
                        (format ": %s" detail)))))))
  t)

(defun codex-ide--environment-variable-value (name environment)
  "Return NAME's value in ENVIRONMENT, or nil when unset."
  (let ((prefix (concat name "=")))
    (when-let* ((entry (cl-find-if
			(lambda (value)
                          (string-prefix-p prefix value))
			environment)))
      (substring entry (length prefix)))))

(defun codex-ide--set-environment-variable (environment name value)
  "Return ENVIRONMENT with NAME set to VALUE."
  (let ((prefix (concat name "=")))
    (cons (concat prefix value)
          (cl-remove-if
           (lambda (entry)
             (string-prefix-p prefix entry))
           environment))))

(defun codex-ide--app-server-process-environment (&optional environment)
  "Return ENVIRONMENT adjusted for color-capable app-server tools."
  (let ((env (copy-sequence (or environment process-environment))))
    (unless (codex-ide--environment-variable-value "NO_COLOR" env)
      (let ((term (codex-ide--environment-variable-value "TERM" env)))
        (when (or (null term)
                  (string-empty-p term)
                  (string= term "dumb"))
          (setq env (codex-ide--set-environment-variable
                     env
                     "TERM"
                     "xterm-256color"))))
      (unless (codex-ide--environment-variable-value "COLORTERM" env)
        (setq env (codex-ide--set-environment-variable
                   env
                   "COLORTERM"
                   "truecolor")))
      (unless (codex-ide--environment-variable-value "CLICOLOR" env)
        (setq env (codex-ide--set-environment-variable
                   env
                   "CLICOLOR"
                   "1"))))
    env))

(defun codex-ide--cleanup-session (&optional session)
  "Drop internal state for SESSION's working directory."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (let ((directory (and session (codex-ide-session-directory session)))
        (stderr-process (and session (codex-ide-session-stderr-process session))))
    (when session
      (codex-ide-log-message session "Cleaning up session state"))
    (when session
      (codex-ide--delete-session-local-image-temp-files session))
    (when (process-live-p stderr-process)
      (delete-process stderr-process))
    (when session
      (codex-ide--cancel-live-usage-refresh session))
    (when session
      (codex-ide-usage-clear-transcript-notification session))
    (when session
      (setf (codex-ide-session-stderr-process session) nil))
    (when session
      (remhash session codex-ide--session-metadata))
    (setq codex-ide--sessions (delq session codex-ide--sessions))
    (remhash directory codex-ide--active-buffer-contexts)
    (remhash directory codex-ide--active-buffer-objects)
    (codex-ide--maybe-disable-active-buffer-tracking)))

(defun codex-ide--teardown-session (session &optional kill-log-buffer)
  "Stop SESSION and clear its internal state.
When KILL-LOG-BUFFER is non-nil, also kill SESSION's log buffer."
  (when session
    (let ((process (codex-ide-session-process session))
          (stderr-process (codex-ide-session-stderr-process session))
          (directory (codex-ide-session-directory session))
          (buffer (codex-ide-session-buffer session))
          (thread-id (codex-ide-session-thread-id session))
          (status (codex-ide-session-status session)))
      (when (process-live-p process)
        (codex-ide-log-message session "Stopping process during session teardown")
        (delete-process process))
      (when (process-live-p stderr-process)
        (delete-process stderr-process))
      (codex-ide--run-session-event
       'destroyed
       session
       :directory directory
       :buffer buffer
       :thread-id thread-id
       :status status)
      (codex-ide--cleanup-session session)
      (when kill-log-buffer
        (codex-ide--kill-log-buffer session)))))

(defun codex-ide--handle-session-buffer-killed ()
  "Clean up the owning Codex session when its session buffer is killed."
  (when (and (boundp 'codex-ide--session)
             (codex-ide-session-p codex-ide--session)
             (eq (current-buffer) (codex-ide-session-buffer codex-ide--session)))
    (codex-ide--teardown-session codex-ide--session t)))

(defun codex-ide--close-session (session)
  "Close SESSION's Emacs buffer and clear its local lifecycle state.
This does not delete or archive the app-server thread, so it remains available
for a later resume."
  (unless (codex-ide-session-p session)
    (user-error "No live Codex session to close"))
  (let ((buffer (codex-ide-session-buffer session)))
    (unless (buffer-live-p buffer)
      (user-error "Codex session buffer is no longer live"))
    (let ((kill-buffer-query-functions nil))
      (unless (kill-buffer buffer)
        (user-error "Could not close Codex session buffer %s"
                    (buffer-name buffer))))
    ;; Normal session buffers run `codex-ide--handle-session-buffer-killed'.
    ;; Keep the helper defensive for sessions created by callers that omitted
    ;; the standard buffer-local hook.
    (when (memq session codex-ide--sessions)
      (codex-ide--teardown-session session t))
    t))

(defun codex-ide--cleanup-all-sessions ()
  "Terminate all active Codex sessions."
  (dolist (session codex-ide--sessions)
    (codex-ide--delete-session-local-image-temp-files session)
    (when (process-live-p (codex-ide-session-process session))
      (delete-process (codex-ide-session-process session)))))

(add-hook 'kill-emacs-hook #'codex-ide--cleanup-all-sessions)

(defun codex-ide--initialize-session (&optional session)
  "Initialize SESSION with the app-server."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (unless session
    (error "No Codex session available"))
  (codex-ide-log-message session "Initializing app-server session")
  (codex-ide--initialize-app-server session)
  (codex-ide--set-session-status session "idle" 'initialized)
  (unless (codex-ide--query-only-session-p session)
    (codex-ide--refresh-backend-skills session))
  (codex-ide-log-message session "Initialization complete")
  (codex-ide--update-header-line session))

(defun codex-ide--initialize-session-buffer (session buffer working-dir)
  "Prepare BUFFER as SESSION's transcript buffer for WORKING-DIR."
  (with-current-buffer buffer
    (codex-ide-session-mode)
    (setq-local default-directory (file-name-as-directory working-dir))
    (hack-dir-local-variables-non-file-buffer)
    (setq-local codex-ide--session session)
    (add-hook 'kill-buffer-hook #'codex-ide--handle-session-buffer-killed nil t)
    (let ((inhibit-read-only t))
      (mapc #'delete-overlay
            (append (car (overlay-lists))
                    (cdr (overlay-lists))))
      (erase-buffer)
      (codex-ide-renderer-insert-session-header working-dir))))

(cl-defgeneric codex-ide--session-command (_session)
  "Return the command that runs SESSION's backend, as a list."
  (codex-ide--app-server-command))

(cl-defgeneric codex-ide--prepare-backend (_backend)
  "Ensure the prerequisites for starting a session of BACKEND."
  (codex-ide--prepare-session-operations))

(cl-defgeneric codex-ide--backend-available-p (_backend)
  "Return non-nil when the program of BACKEND is installed."
  (and (executable-find codex-ide-cli-path) t))

(defun codex-ide--available-backends ()
  "Return the backends whose program is installed, or Codex when none is."
  (or (seq-filter #'codex-ide--backend-available-p codex-ide-backends)
      (list 'codex)))

(cl-defgeneric codex-ide--backend-query-session (_backend directory)
  "Return a session to ask BACKEND about threads, starting one if needed.
DIRECTORY is where it runs."
  (codex-ide--prepare-session-operations)
  (codex-ide--ensure-query-session-for-thread-selection directory))

(defun codex-ide--query-session-for-thread (thread-id directory)
  "Return a session in DIRECTORY to ask its backend about THREAD-ID."
  (codex-ide--backend-query-session (codex-ide--thread-backend thread-id)
                                    directory))

(cl-defgeneric codex-ide--check-resumable (_backend _thread-id)
  "Signal an error when BACKEND cannot resume THREAD-ID now."
  nil)

(cl-defgeneric codex-ide--set-resumed-thread (_session _thread-id)
  "Tell SESSION, before it is started, that it will resume THREAD-ID.
Codex is told later, by `codex-ide--resume-thread'."
  nil)

(cl-defun codex-ide--create-process-session-internal
    (&key reuse-buffer reuse-name-suffix query-only (backend 'codex) resume)
  "Create a new session for the current working directory.
BACKEND is the symbol of the backend that runs it, and RESUME the id of the
thread it will resume, if any.
When QUERY-ONLY is non-nil, create a headless session used only for
protocol requests such as thread listing."
  (let ((working-dir (codex-ide--get-working-directory))
        (codex-ide-buffer-name-prefix
         (if (eq backend 'codex)
             codex-ide-buffer-name-prefix
           (symbol-name backend))))
    (let* ((process-environment
            (codex-ide--app-server-process-environment process-environment))
           (name-suffix (cond
                         (query-only 0)
                         (reuse-buffer reuse-name-suffix)
                         (t (codex-ide--next-session-name-suffix working-dir))))
           (buffer (unless query-only
                     (or reuse-buffer
                         (get-buffer-create
                          (codex-ide--session-buffer-name working-dir name-suffix)))))
           (process-label
            (if name-suffix
                (format "%s<%d>"
                        (file-name-nondirectory (directory-file-name working-dir))
                        name-suffix)
              (file-name-nondirectory (directory-file-name working-dir))))
           (process-connection-type nil)
           (session (codex-ide--make-backend-session
                     backend
                     :directory working-dir
                     :name-suffix name-suffix
                     :buffer buffer
                     :query-only query-only
                     :created-at (codex-ide--timestamp-now)
                     :request-counter 0
                     :pending-requests (make-hash-table :test 'equal)
                     :item-states (make-hash-table :test 'equal)
                     :prompt-history-index nil
                     :prompt-history-draft nil
                     :partial-line ""
                     :status "starting"))
           (stderr-process nil)
           (process nil)
           (command nil)
           (daemon-transport (and (eq backend 'codex)
                                  (eq codex-ide-app-server-transport
                                      'daemon))))
      (when resume
        (codex-ide--set-resumed-thread session resume))
      (condition-case err
          (progn
            (when daemon-transport
              (codex-ide--ensure-app-server-daemon))
            (setq command (codex-ide--session-command session))
            (setq stderr-process
                  (make-pipe-process
                   :name (format "codex-ide-stderr[%s]" process-label)
                   :buffer nil
                   :coding 'utf-8-unix
                   :noquery t
                   :filter #'codex-ide--stderr-filter))
            (codex-ide--discard-process-buffer stderr-process)
            (setq process
                  (make-process
                   :name (format "codex-ide[%s]" process-label)
                   :buffer nil
                   :command command
                   :coding (if daemon-transport 'binary 'utf-8-unix)
                   :filter (if daemon-transport
                               #'codex-ide-websocket-process-filter
                             #'codex-ide--process-filter)
                   :sentinel #'codex-ide--process-sentinel
                   :stderr stderr-process))
            (setf (codex-ide-session-process session) process)
            (setf (codex-ide-session-stderr-process session) stderr-process)
            (process-put process 'codex-session session)
            (process-put stderr-process 'codex-session session)
            (when daemon-transport
              (codex-ide-websocket-configure
               process
               (lambda (source message)
                 (when-let* ((source-session
                              (process-get source 'codex-session)))
                   (codex-ide-log-message
                    source-session
                    "Received WebSocket message (%d chars)"
                    (length message))
                   (codex-ide--process-message source-session message)))))
            (when buffer
              (codex-ide--initialize-session-buffer session buffer working-dir))
            (set-process-query-on-exit-flag process nil)
            (set-process-query-on-exit-flag stderr-process nil)
            (codex-ide--set-session session)
            (codex-ide-log-message
             session
             (if buffer
                 "Created session buffer %s"
               "Created query-only session")
             (and buffer (buffer-name buffer)))
            (codex-ide-log-message
             session
             "Starting process: %s"
             (string-join command " "))
            (codex-ide--run-session-event
             'created
             session
             :directory working-dir
             :buffer buffer
             :status (codex-ide-session-status session))
            session)
        (error
         (when (process-live-p stderr-process)
           (delete-process stderr-process))
         (signal 'user-error
                 (list
                  (codex-ide--format-session-error-message
                   (codex-ide--classify-error-of-session
                    session
                    (error-message-string err)
                    (or command (codex-ide--session-command session)))
                   (codex-ide--extract-error-text
                    (error-message-string err)
                    (or command (codex-ide--session-command session)))
                   (format "%s startup failed"
                           (codex-ide--backend-name backend))))))))))

(defun codex-ide--create-process-session
    (&optional reuse-buffer reuse-name-suffix backend resume)
  "Create a new session for the current working directory.
BACKEND is the symbol of the backend that runs it, `codex' by default.
RESUME is the id of the thread it will resume, if any."
  (codex-ide--create-process-session-internal
   :resume resume
   :backend (or backend 'codex)
   :reuse-buffer reuse-buffer
   :reuse-name-suffix reuse-name-suffix))

(defun codex-ide--create-query-session ()
  "Create a new query-only session for the current working directory."
  (codex-ide--create-process-session-internal :query-only t))

(cl-defun codex-ide--show-session-buffer
    (session &key newly-created (select codex-ide-select-window-on-open))
  "Display SESSION's buffer and return SESSION."
  (unless (buffer-live-p (codex-ide-session-buffer session))
    (user-error "Session has no transcript buffer"))
  (if newly-created
      (codex-ide--display-new-session-buffer (codex-ide-session-buffer session))
    (let* ((buffer (codex-ide-session-buffer session))
           (already-visible-p (get-buffer-window buffer 0))
           (action (if (or select already-visible-p)
                       codex-ide-display-buffer-pop-up-action
                     codex-ide--display-buffer-other-window-pop-up-action)))
      (let ((codex-ide-select-window-on-open select))
        (codex-ide-display-buffer buffer action))))
  (codex-ide--ensure-input-prompt session)
  session)

(defun codex-ide--query-only-session-for-directory (&optional directory)
  "Return the live query-only session for DIRECTORY, if any."
  (let ((directory (codex-ide--normalize-directory
                    (or directory (codex-ide--get-working-directory)))))
    (seq-find
     (lambda (session)
       (and (codex-ide--live-session-p session)
            (codex-ide--query-only-session-p session)
            (equal (codex-ide-session-directory session) directory)))
     codex-ide--sessions)))

(defun codex-ide--retire-query-session-for-directory (directory)
  "Stop the query-only session for DIRECTORY, if one is live."
  (when-let* ((session (codex-ide--query-only-session-for-directory directory)))
    (codex-ide--teardown-session session t)))

(defun codex-ide--last-active-codex-session-for-directory (directory)
  "Return the most recently active live session of Codex in DIRECTORY."
  (let ((session (codex-ide--last-active-session-for-directory directory)))
    (if (or (null session) (codex-ide--codex-session-p session))
        session
      (codex-ide--most-recent-session
       (seq-filter
        (lambda (candidate)
          (and (codex-ide--codex-session-p candidate)
               (not (codex-ide--query-only-session-p candidate))))
        (codex-ide--sessions-for-directory
         (or directory (codex-ide--get-working-directory)) t))))))

(defun codex-ide--query-session-for-thread-selection (&optional directory)
  "Return a live session suitable for thread selection in DIRECTORY.
It is one of Codex's, whose stored threads are selected from."
  (or (let ((session (codex-ide--session-for-current-buffer)))
        (when (and session
                   (codex-ide--codex-session-p session)
                   (equal (codex-ide-session-directory session)
                          (codex-ide--normalize-directory
                           (or directory (codex-ide--get-working-directory))))
                   (codex-ide--live-session-p session)
                   (not (codex-ide--query-only-session-p session)))
          session))
      (codex-ide--last-active-codex-session-for-directory directory)
      (codex-ide--query-only-session-for-directory directory)))

(defun codex-ide--prepare-session-operations ()
  "Ensure Codex prerequisites needed for session-backed operations."
  (unless (codex-ide--ensure-cli)
    (user-error "Codex CLI not available. Install it and ensure it is on PATH"))
  (codex-ide--cleanup-dead-sessions)
  (codex-ide--ensure-active-buffer-tracking)
  (codex-ide-mcp-bridge-prompt-to-enable)
  (codex-ide-mcp-bridge-ensure-server))

(defun codex-ide--ensure-query-session-for-thread-selection (&optional directory)
  "Return a live query session for DIRECTORY, creating one when needed."
  (let* ((directory (codex-ide--normalize-directory
                     (or directory (codex-ide--get-working-directory))))
         (session (codex-ide--query-session-for-thread-selection directory)))
    (unless session
      (let ((default-directory directory))
        (setq session (codex-ide--create-query-session)))
      (codex-ide-log-message session "Initializing background query session")
      (codex-ide--initialize-session session))
    (unless (codex-ide--query-only-session-p session)
      (codex-ide--retire-query-session-for-directory directory))
    session))

(defun codex-ide--query-session-for-directory (directory)
  "Return a live session to ask Codex about DIRECTORY, starting one if needed.
Return nil when the Codex CLI is not available."
  (when (codex-ide--ensure-cli)
    (codex-ide--cleanup-dead-sessions)
    (codex-ide--ensure-active-buffer-tracking)
    (or (codex-ide--query-session-for-thread-selection directory)
        (codex-ide--ensure-query-session-for-thread-selection directory))))

(setq codex-ide-protocol-query-session-function
      #'codex-ide--query-session-for-directory)

(defun codex-ide--reusable-idle-session-for-directory (&optional directory)
  "Return an idle live session without a thread in DIRECTORY, if any."
  (let ((directory (codex-ide--normalize-directory
                    (or directory (codex-ide--get-working-directory)))))
    (seq-find
     (lambda (session)
       (and (codex-ide--live-session-p session)
            (codex-ide--codex-session-p session)
            (not (codex-ide--query-only-session-p session))
            (equal (codex-ide-session-directory session) directory)
            (not (codex-ide-session-thread-id session))
            (string= (codex-ide-session-status session) "idle")))
     (codex-ide--sessions-for-directory directory t))))

(defun codex-ide--show-or-resume-thread (thread-id &optional directory)
  "Show THREAD-ID in DIRECTORY, resuming it into a session when needed."
  (let* ((directory (codex-ide--normalize-directory
                     (or directory (codex-ide--get-working-directory))))
         (backend (codex-ide--thread-backend thread-id))
         (session (or (codex-ide--session-for-thread-id-any thread-id)
                      (and (eq backend 'codex)
                           (codex-ide--reusable-idle-session-for-directory
                            directory)))))
    (prog1
        (if session
            (progn
              (unless (codex-ide-session-thread-id session)
                (codex-ide--reset-session-buffer session)
                (codex-ide--resume-thread-into-session session thread-id "Resumed")
                (codex-ide--update-header-line session))
              (codex-ide--show-session-buffer session)
              (unless (codex-ide--session-metadata-get session :rate-limits)
                (codex-ide--schedule-usage-refresh session))
              session)
          (codex-ide--check-resumable backend thread-id)
          (let ((default-directory directory))
            (setq session (codex-ide--create-process-session
                           nil nil backend thread-id)))
          (codex-ide--initialize-session session)
          (codex-ide--resume-thread-into-session session thread-id "Resumed")
          (codex-ide--update-header-line session)
          (codex-ide--show-session-buffer session :newly-created t)
          (codex-ide--schedule-usage-refresh session)
          session)
      (codex-ide--retire-query-session-for-directory directory))))

(defun codex-ide--resume-thread-into-session (session thread-id action)
  "Attach SESSION to THREAD-ID and optionally replay prior transcript."
  (unless session
    (error "No Codex session available"))
  (unless (and (stringp thread-id)
               (not (string-empty-p thread-id)))
    (error "Invalid thread id: %S" thread-id))
  (let* ((resume-start (float-time))
         (read-start (float-time))
         (thread-read
          (condition-case err
              (codex-ide--read-thread session thread-id t)
            (error
             (codex-ide-log-message
              session
              "Unable to read stored thread %s before %s after %.0fms: %s"
              thread-id
              (downcase action)
              (codex-ide--elapsed-ms read-start)
              (error-message-string err))
             nil))))
    (codex-ide-log-message
     session
     "Resume thread/read completed in %.0fms"
     (codex-ide--elapsed-ms read-start))
    (codex-ide--remember-thread-model session thread-read)
    (let ((thread-resume-start (float-time)))
      (codex-ide--resume-thread session thread-id)
      (codex-ide-log-message
       session
       "Resume thread/resume completed in %.0fms"
       (codex-ide--elapsed-ms thread-resume-start)))
    (setf (codex-ide-session-thread-id session) thread-id)
    (codex-ide--mark-session-thread-attached session)
    (codex-ide--run-session-event
     'thread-attached
     session
     :thread-id thread-id
     :action action)
    (codex-ide--session-metadata-put session :session-context-sent t)
    (codex-ide-shell-command-forget session)
    (codex-ide-log-message session "%s thread %s" action thread-id)
    (unwind-protect
        (when thread-read
          (let ((restore-start (float-time)))
            (codex-ide--restore-thread-read-transcript session thread-read)
            (codex-ide-log-message
             session
             "Resume transcript restore completed in %.0fms"
             (codex-ide--elapsed-ms restore-start))))
      ;; Resumed agent-list sessions do not pass through
      ;; `codex-ide--start-session', which normally installs the initial
      ;; editable prompt.  A replayed transcript has output in it, so
      ;; `codex-ide--ensure-input-prompt' would decline to add one; insert it
      ;; explicitly after replay, including when replay fails.  `unwind-protect'
      ;; preserves the original error and its backtrace.
      (when (and (equal (codex-ide-session-status session) "idle")
                 (not (codex-ide--input-prompt-active-p session)))
        (codex-ide--insert-input-prompt session)))
    (codex-ide-log-message
     session
     "Resume thread setup completed in %.0fms"
     (codex-ide--elapsed-ms resume-start)))
  session)

(cl-defun codex-ide--switch-session-working-directory
    (session &key directory thread-id thread-read)
  "Attach SESSION to THREAD-ID in DIRECTORY and replay THREAD-READ.
Update the owning Emacs buffer so its name and `default-directory' follow the
new Codex working directory."
  (let* ((buffer (codex-ide-session-buffer session))
         (name-suffix (codex-ide--next-session-name-suffix directory))
         (buffer-name (codex-ide--session-buffer-name directory name-suffix)))
    (setf (codex-ide-session-directory session) directory
          (codex-ide-session-name-suffix session) name-suffix
          (codex-ide-session-thread-id session) thread-id)
    (codex-ide--mark-session-thread-attached session)
    (codex-ide--reset-session-buffer session)
    (with-current-buffer buffer
      (setq-local default-directory (file-name-as-directory directory))
      (hack-dir-local-variables-non-file-buffer)
      (unless (equal (buffer-name buffer) buffer-name)
        (rename-buffer buffer-name)))
    (when (codex-ide--thread-read-turns thread-read)
      (codex-ide--restore-thread-read-transcript session thread-read))
    (unless (codex-ide--input-prompt-active-p session)
      (codex-ide--insert-input-prompt session))
    (codex-ide--session-metadata-put session :session-context-sent t)
    (codex-ide--remember-thread-model session thread-read)
    (codex-ide--update-header-line session)
    (codex-ide--refresh-backend-skills session)
    session))

;;;###autoload
(defun codex-ide-change-working-directory (&optional directory)
  "Change the current Codex session's working directory to DIRECTORY.
Interactively, prompt for DIRECTORY.  Like Codex CLI's `/cd', preserve the
conversation by forking it into the destination directory.  The session's
Emacs buffer follows the change, including its `default-directory', project
header, and generated buffer name."
  (interactive)
  (let* ((session (or (codex-ide--session-for-current-buffer)
                      (codex-ide--get-default-session-for-current-buffer)
                      (user-error "No Codex session available")))
         (source-directory (codex-ide-session-directory session))
         (source-thread-id (codex-ide-session-thread-id session))
         (directory
          (codex-ide--normalize-directory
           (or directory
               (read-directory-name
                "Change Codex working directory: "
                (file-name-as-directory source-directory)
                nil t)))))
    (unless (buffer-live-p (codex-ide-session-buffer session))
      (user-error "Current Codex session buffer is no longer live"))
    (unless (and (stringp source-thread-id)
                 (not (string-empty-p source-thread-id)))
      (user-error "Current Codex session has no thread to move"))
    (unless (and (equal (codex-ide-session-status session) "idle")
                 (not (codex-ide-session-current-turn-id session))
                 (not (codex-ide--queued-prompt-p session)))
      (user-error
       "Changing directories requires an idle session without queued input"))
    (unless (file-accessible-directory-p directory)
      (user-error "Codex working directory is unavailable: %s"
                  (abbreviate-file-name directory)))
    (if (equal source-directory directory)
        (progn
          (message "Codex is already using %s"
                   (abbreviate-file-name directory))
          session)
      (let* ((forked-id
              (codex-ide--fork-thread-id session source-thread-id
                                        :directory directory))
             (thread-read (codex-ide--read-thread session forked-id t)))
        (codex-ide--switch-session-working-directory
         session
         :directory directory
         :thread-id forked-id
         :thread-read thread-read)
        (ignore-errors
          (codex-ide--unsubscribe-thread session source-thread-id))
        (codex-ide--run-session-event
         'thread-attached
         session
         :thread-id forked-id
         :previous-thread-id source-thread-id
         :directory directory
         :previous-directory source-directory
         :action "Changed directory")
        (message "Codex working directory changed to %s"
                 (abbreviate-file-name directory))
        session))))

(defun codex-ide--session-for-current-project ()
  "Return the active session for the current buffer or project."
  (let ((session (codex-ide--get-default-session-for-current-buffer)))
    (unless (and session (process-live-p (codex-ide-session-process session)))
      (user-error "No Codex session for this buffer or project"))
    session))

(defun codex-ide--ensure-session-for-current-project ()
  "Return the active session for the current buffer or project."
  (or (let ((session (codex-ide--get-default-session-for-current-buffer)))
        (when (and session (process-live-p (codex-ide-session-process session)))
          session))
      (when (y-or-n-p "No Codex session for this workspace. Start one? ")
        (codex-ide--start-session 'new))
      (codex-ide--session-for-current-project)))

(defun codex-ide--start-session (&optional mode backend)
  "Start a session for the current project.
MODE is `new', `continue', or `resume'.  BACKEND is the symbol of the
backend that runs a new session, `codex' by default."
  (codex-ide--prepare-backend (or backend 'codex))
  (let* ((working-dir (codex-ide--get-working-directory))
         (mode (or mode 'new))
         (query-session nil)
         (session nil)
         (created-session nil)
         (reused-session nil)
         (thread nil)
         (thread-id nil)
         (omit-thread-id (and (eq mode 'resume)
                              (when-let* ((current-session
                                           (codex-ide--session-for-current-buffer)))
                                (codex-ide-session-thread-id current-session)))))
    (condition-case err
        (progn
          (unless (eq mode 'new)
            (setq query-session (codex-ide--query-session-for-thread-selection working-dir))
            (unless query-session
              (setq query-session (codex-ide--ensure-query-session-for-thread-selection
                                   working-dir))
              (codex-ide-log-message query-session "Starting session in mode %s" mode))
            (setq thread
                  (pcase mode
                    ('continue
                     (or (codex-ide--latest-thread query-session)
                         (user-error "No Codex threads found for %s"
                                     (abbreviate-file-name working-dir))))
                    ('resume
                     (codex-ide--pick-thread query-session omit-thread-id))))
            (setq thread-id (alist-get 'id thread))
            (when-let* ((existing-session
                         (codex-ide--session-for-thread-id-any thread-id)))
              (setq reused-session existing-session)))
          (if reused-session
              (progn
                (message "Showing Codex session for thread %s" thread-id)
                (codex-ide--show-session-buffer reused-session)
                (unless (codex-ide--session-metadata-get reused-session :rate-limits)
                  (codex-ide--schedule-usage-refresh reused-session)))
            (setq session (or created-session
                              (codex-ide--create-process-session
                               nil nil backend))
                  created-session session)
            (codex-ide-log-message session "Starting session in mode %s" mode)
            (codex-ide--initialize-session session)
            (pcase mode
              ('new
               (setf (codex-ide-session-thread-id session)
                     (codex-ide--start-thread session))
               (codex-ide--mark-session-thread-attached session)
               (codex-ide--session-metadata-put session :session-context-sent nil)
               (codex-ide-log-message
                session
                "Started new thread %s"
                (codex-ide-session-thread-id session)))
              ((or 'continue 'resume)
               (codex-ide--resume-thread-into-session
                session
                thread-id
                (if (eq mode 'continue) "Continued" "Resumed"))))
            (codex-ide--set-session-status session "idle" 'started)
            (codex-ide--update-header-line session)
            (codex-ide--show-session-buffer session :newly-created created-session)
            (codex-ide--schedule-usage-refresh session)
            (codex-ide--track-active-buffer)
            (unless (codex-ide-session-output-prefix-inserted session)
              (codex-ide--ensure-input-prompt session))
            (message "%s started in %s"
                     (codex-ide--backend-name (or backend 'codex))
                     (file-name-nondirectory (directory-file-name working-dir)))
            session))
      (error
       (when created-session
         (let* ((stderr-tail (codex-ide--session-metadata-get created-session :stderr-tail))
                (classification
                 (codex-ide--render-session-error
                  created-session
                  (list (error-message-string err) stderr-tail)
                  (format "%s startup failed"
                          (codex-ide--agent-name created-session)))))
           (when (process-live-p (codex-ide-session-process created-session))
             (delete-process (codex-ide-session-process created-session)))
           (codex-ide--show-session-buffer created-session)
           (codex-ide--cleanup-session created-session)
           (signal 'user-error
                   (list (codex-ide--format-session-error-message
                          classification
                          (codex-ide--extract-error-text
                           (error-message-string err)
                           stderr-tail)
                          (format "%s startup failed"
                          (codex-ide--agent-name created-session)))))))
       (signal (car err) (cdr err)))
      (quit
       (when created-session
         (codex-ide-log-message created-session "Session startup aborted")
         (when (process-live-p (codex-ide-session-process created-session))
           (delete-process (codex-ide-session-process created-session)))
         (when (buffer-live-p (codex-ide-session-buffer created-session))
           (kill-buffer (codex-ide-session-buffer created-session)))
         (codex-ide--cleanup-session created-session))
       (signal 'quit nil)))))

(defun codex-ide--process-message (&optional session line)
  "Process a single JSON LINE for SESSION.
Garbage collection is deferred while a large LINE is parsed and handled."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (codex-ide--with-deferred-gc
      (> (length line) codex-ide--large-payload-chars)
    (codex-ide--process-message-1 session line)))

(defun codex-ide--join-process-line (fragments partial piece)
  "Join reversed FRAGMENTS, PARTIAL, and final PIECE into one line."
  (apply #'concat
         (nreverse
          (cons piece
                (if (string-empty-p partial)
                    fragments
                  (cons partial fragments))))))

(defun codex-ide--process-filter (process chunk)
  "Handle app-server PROCESS output CHUNK."
  (when-let* ((session (process-get process 'codex-session)))
    (codex-ide-log-message session "Received process chunk (%d chars)" (length chunk))
    ;; JSON-RPC responses may be several megabytes but are still one line.
    ;; Keep prior fragments as a reversed list so each process chunk is scanned
    ;; once and the complete line is joined only when its newline arrives.
    (let ((fragments
           (or (codex-ide--session-metadata-get
                session :process-line-fragments)
               nil))
          (partial (or (codex-ide-session-partial-line session) ""))
          (start 0)
          newline)
      (while (setq newline (string-match "\n" chunk start))
        (let ((piece (substring chunk start newline)))
          (when (or fragments
                    (not (string-empty-p partial))
                    (not (string-empty-p piece)))
            (let ((line (codex-ide--join-process-line
                         fragments partial piece)))
        (unless (string-empty-p line)
                (codex-ide--process-message session line)))))
        (setq fragments nil
              partial ""
              start (1+ newline)))
      (let ((remainder (substring chunk start)))
        (when (not (string-empty-p partial))
          (push partial fragments))
        (setf (codex-ide-session-partial-line session) remainder)
        (codex-ide--session-metadata-put
         session :process-line-fragments fragments)))))

(defun codex-ide--process-sentinel (process event)
  "Handle app-server PROCESS EVENT."
  (when-let* ((session (process-get process 'codex-session)))
    (let ((buffer (codex-ide-session-buffer session)))
      (codex-ide-log-message session "Process event: %s" (string-trim event))
      (if (process-live-p process)
          (progn
            (codex-ide--set-session-status
             session
             (string-trim event)
             'process-event)
            (codex-ide--update-header-line session)
            (codex-ide-transcript-append-to-buffer
             buffer
             (format "\n[%s process %s]\n"
                     (codex-ide--agent-name session) (string-trim event))
             'shadow))
        ;; What it said last, usually why it exited, may still be unread.
        (when-let* ((stderr (codex-ide-session-stderr-process session))
                    ((process-live-p stderr)))
          (accept-process-output stderr 0.1))
        (let ((classification
               (codex-ide--render-session-error
                session
                (list (string-trim event)
                      (codex-ide--session-metadata-get session :stderr-tail))
                (format "%s process exited"
                        (codex-ide--agent-name session)))))
          (codex-ide--recover-from-session-error session classification)))
      (unless (process-live-p process)
        (codex-ide-log-message session "Process exited")
        (codex-ide--cleanup-session session)))))

;;;###autoload
(defun codex-ide (&optional choose-directory)
  "Start Codex in the current buffer's directory.
With prefix argument CHOOSE-DIRECTORY, prompt for the working directory."
  (interactive "P")
  (let ((default-directory
         (if choose-directory
             (file-name-as-directory
              (read-directory-name
               "Codex working directory: " default-directory nil t))
           default-directory)))
    (codex-ide--start-session 'new)))

;;;###autoload
(defun codex-ide-continue ()
  "Resume the most recent Codex session for the current directory."
  (interactive)
  (codex-ide--start-session 'continue))

;;;###autoload
(defun codex-ide-show-cli-info ()
  "Report Codex CLI availability and version."
  (interactive)
  (codex-ide--detect-cli)
  (if codex-ide--cli-available
      (let* ((version
              (with-temp-buffer
                (call-process codex-ide-cli-path nil t nil "--version")
                (string-trim (buffer-string))))
             (bridge-status (codex-ide-mcp-bridge-status))
             (bridge-enabled (alist-get 'enabled bridge-status))
             (bridge-ready (alist-get 'ready bridge-status))
             (bridge-script (alist-get 'scriptPath bridge-status))
             (bridge-server-running (alist-get 'serverRunning bridge-status))
             (bridge-summary
              (cond
               ((not bridge-enabled)
                "disabled")
               (bridge-ready
                (format "enabled; script=%s; server=%s"
                        (abbreviate-file-name bridge-script)
                        (if bridge-server-running "running" "stopped")))
               (t
                (format "enabled but not ready; script=%s"
                        (abbreviate-file-name bridge-script))))))
        (message "Codex CLI version: %s | Emacs bridge: %s"
                 version
                 bridge-summary))
    (message "Codex CLI is not installed or not on PATH")))

;;;###autoload
(defun codex-ide-stop ()
  "Stop the Codex session associated with the current session buffer."
  (interactive)
  (let* ((session (and (derived-mode-p 'codex-ide-session-mode)
                       (codex-ide--session-for-current-buffer)))
         (working-dir (and session (codex-ide-session-directory session)))
         (buffer (and session (codex-ide-session-buffer session))))
    (unless session
      (user-error "Codex stop is only available in a Codex session buffer"))
    (cond
     ((and session (process-live-p (codex-ide-session-process session)))
      (when (codex-ide-session-thread-id session)
        (codex-ide-log-message
         session
         "Unsubscribing thread %s before stop"
         (codex-ide-session-thread-id session))
        (ignore-errors
          (codex-ide--unsubscribe-thread
           session (codex-ide-session-thread-id session))))
      (codex-ide-log-message session "Stopping process")
      (delete-process (codex-ide-session-process session))
      (when (buffer-live-p buffer)
        (let ((kill-buffer-query-functions nil))
          (kill-buffer buffer)))
      (codex-ide--cleanup-session session)
      (message "Stopped %s in %s"
               (codex-ide--agent-name session)
               (file-name-nondirectory (directory-file-name working-dir))))
     ((buffer-live-p buffer)
      (when session
        (codex-ide-log-message session "Removing stale session buffer"))
      (let ((kill-buffer-query-functions nil))
        (kill-buffer buffer))
      (codex-ide--cleanup-session session)
      (message "Removed stale Codex buffer in %s"
               (file-name-nondirectory (directory-file-name working-dir))))
     (t
      (message "No Codex session is running in this buffer")))))

;;;###autoload
(defun codex-ide-reset-current-session ()
  "Stop the current Codex session and start a new one in the same buffer."
  (interactive)
  (let* ((session (and (derived-mode-p 'codex-ide-session-mode)
                       (codex-ide--session-for-current-buffer)))
         (working-dir (and session (codex-ide-session-directory session)))
         (buffer (and session (codex-ide-session-buffer session)))
         (name-suffix (and session (codex-ide-session-name-suffix session)))
         (backend (and session (codex-ide-session-backend session)))
         (new-session nil))
    (unless session
      (user-error "Codex reset is only available in a Codex session buffer"))
    (unless (buffer-live-p buffer)
      (user-error "Current Codex session buffer is no longer live"))
    (codex-ide--prepare-backend backend)
    (when (and (process-live-p (codex-ide-session-process session))
               (codex-ide-session-thread-id session))
      (codex-ide-log-message
       session
       "Unsubscribing thread %s before reset"
       (codex-ide-session-thread-id session))
      (ignore-errors
        (codex-ide--unsubscribe-thread
         session (codex-ide-session-thread-id session))))
    (codex-ide-log-message session "Resetting current session")
    (codex-ide--teardown-session session)
    (let ((default-directory (file-name-as-directory working-dir)))
      (setq new-session
            (codex-ide--create-process-session buffer name-suffix backend)))
    (condition-case err
        (progn
          (codex-ide--initialize-session new-session)
          (setf (codex-ide-session-thread-id new-session)
                (codex-ide--start-thread new-session buffer))
          (codex-ide--mark-session-thread-attached new-session)
          (codex-ide--session-metadata-put new-session :session-context-sent nil)
          (codex-ide-log-message
           new-session
           "Started new thread %s after reset"
           (codex-ide-session-thread-id new-session))
          (codex-ide--set-session-status new-session "idle" 'reset)
          (codex-ide--update-header-line new-session)
          (codex-ide--run-session-event 'reset new-session)
          (codex-ide--show-session-buffer new-session)
          (codex-ide--schedule-usage-refresh new-session)
          (codex-ide--track-active-buffer)
          (message "Reset %s in %s"
                   (codex-ide--backend-name backend)
                   (file-name-nondirectory (directory-file-name working-dir)))
          new-session)
      (error
       (when new-session
         (let* ((stderr-tail (codex-ide--session-metadata-get new-session :stderr-tail))
                (classification
                 (codex-ide--render-session-error
                  new-session
                  (list (error-message-string err) stderr-tail)
                  (format "%s reset failed"
                          (codex-ide--agent-name new-session)))))
           (when (process-live-p (codex-ide-session-process new-session))
             (delete-process (codex-ide-session-process new-session)))
           (codex-ide--show-session-buffer new-session)
           (codex-ide--cleanup-session new-session)
           (signal 'user-error
                   (list (codex-ide--format-session-error-message
                          classification
                          (codex-ide--extract-error-text
                           (error-message-string err)
                           stderr-tail)
                          (format "%s reset failed"
                          (codex-ide--agent-name new-session)))))))
       (signal (car err) (cdr err))))))

;;;###autoload
(defun codex-ide-switch-to-buffer ()
  "Show the Codex buffer for the current project."
  (interactive)
  (let* ((session (codex-ide--ensure-session-for-current-project))
         (window (codex-ide-display-buffer
                  (codex-ide-session-buffer session)
                  codex-ide-display-buffer-pop-up-action)))
    (codex-ide--ensure-input-prompt session)
    session))

;;;###autoload
(defun codex-ide-interrupt ()
  "Interrupt the active Codex turn for the current project."
  (interactive)
  (let ((session (codex-ide--session-for-current-project)))
    (if-let* ((turn-id (codex-ide-session-current-turn-id session)))
        (progn
          (codex-ide-log-message session "Sending interrupt for turn %s" turn-id)
          (setf (codex-ide-session-interrupt-requested session) t)
          (codex-ide--set-session-status session "interrupting" 'interrupt-requested)
          (codex-ide--update-header-line session)
          (condition-case err
              (codex-ide--interrupt-turn session turn-id)
            (error
             (setf (codex-ide-session-interrupt-requested session) nil)
             (codex-ide--set-session-status session "running" 'interrupt-failed)
             (codex-ide--update-header-line session)
             (signal (car err) (cdr err))))
          (message "Sent interrupt to %s" (codex-ide--agent-name session)))
      (user-error "No active Codex turn to interrupt"))))

(provide 'codex-ide-session)

;;; codex-ide-session.el ends here
