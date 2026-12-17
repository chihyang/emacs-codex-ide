;;; codex-ide-claude-protocol.el --- Sessions backed by Claude Code -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Talks to Claude Code for sessions of class `codex-ide-claude-session'.
;; Each session has a `claude' process of its own, which reads and writes
;; JSON lines.  This module:
;;
;; - builds its command line, from options and the session's settings;
;; - sends prompts and control requests, such as setting the model;
;; - receives what Claude sends, and passes it to the UI as session events
;;   and requests, by the functions the UI registers in
;;   codex-ide-protocol-receive.el;
;; - implements, as methods, the operations of codex-ide-protocol.el that
;;   Claude supports.  The others signal an error for a Claude session (see
;;   `codex-ide--require-codex-backend').
;;
;; Claude Code logs in by itself; codex-ide never handles credentials.
;;
;; How messages translate is the work of codex-ide-claude-events.el and
;; codex-ide-claude-requests.el.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-claude-events)
(require 'codex-ide-claude-payloads)
(require 'codex-ide-claude-requests)
(require 'codex-ide-claude-store)
(require 'codex-ide-config)
(require 'codex-ide-core)
(require 'codex-ide-log)
(require 'codex-ide-permissions)
(require 'codex-ide-plan)
(require 'codex-ide-protocol)
(require 'codex-ide-protocol-receive)
(require 'codex-ide-protocol-requests)
(require 'codex-ide-protocol-skills)
(require 'codex-ide-protocol-turn-config)

(defvar codex-ide-request-timeout)

;;;###autoload
(defcustom codex-ide-claude-cli-path "claude"
  "Path to the Claude Code executable."
  :type 'string
  :group 'codex-ide)

;;;###autoload
(defcustom codex-ide-claude-model nil
  "Model for Claude sessions, such as \"opus\", or nil for Claude's default."
  :type '(choice (const :tag "Claude's default" nil) string)
  :group 'codex-ide)

;;;###autoload
(defcustom codex-ide-claude-effort nil
  "Effort level for Claude sessions, or nil for Claude's default."
  :type '(choice (const :tag "Claude's default" nil)
                 (const "low") (const "medium") (const "high")
                 (const "xhigh") (const "max"))
  :group 'codex-ide)

;;;###autoload
(defcustom codex-ide-claude-permission-mode nil
  "Permission mode Claude sessions start in.
It says what Claude may do without asking.  When nil, Claude Code's own
settings decide."
  :type '(choice (const :tag "Claude Code's settings" nil)
                 (const :tag "Ask" "manual")
                 (const :tag "Accept edits" "acceptEdits")
                 (const :tag "Plan" "plan")
                 (const :tag "Auto" "auto")
                 (const :tag "Deny instead of asking" "dontAsk"))
  :group 'codex-ide)

;;;###autoload
(defcustom codex-ide-claude-cli-extra-flags ""
  "Additional flags appended to the `claude' command."
  :type 'string
  :group 'codex-ide)

(defclass codex-ide-claude-session (codex-ide-session)
  ()
  "A session backed by Claude Code.")

(cl-defmethod codex-ide-session-backend ((_session codex-ide-claude-session))
  "Claude sessions are backed by `claude'."
  'claude)

(cl-defmethod codex-ide--make-backend-session ((_backend (eql claude))
                                               &rest initargs)
  "Return a Claude session made with INITARGS."
  (let ((session (apply #'make-instance 'codex-ide-claude-session initargs)))
    ;; Claude lets us choose the id, so it is known before the first prompt.
    (codex-ide--session-metadata-put
     session :claude-state
     (codex-ide-claude-events-make-state (codex-ide-claude--make-uuid)))
    session))

(defun codex-ide-claude--make-uuid ()
  "Return a new random (version 4) UUID."
  (let ((digits (lambda (count)
                  (mapconcat (lambda (_) (format "%x" (random 16)))
                             (number-sequence 1 count) ""))))
    (format "%s-%s-4%s-%x%s-%s"
            (funcall digits 8) (funcall digits 4) (funcall digits 3)
            (+ 8 (random 4)) (funcall digits 3) (funcall digits 12))))

(defun codex-ide-claude--state (session)
  "Return the state for translating SESSION's messages."
  (codex-ide--session-metadata-get session :claude-state))

(cl-defmethod codex-ide-session-supports-p
  ((_session codex-ide-claude-session) feature)
  "Return non-nil when FEATURE is one that Claude sessions have."
  (and (memq feature '(compact plugins manage-skills)) t))

;;;; Settings

(defconst codex-ide-claude--setting-variables
  '((model . codex-ide-claude-model)
    (reasoning-effort . codex-ide-claude-effort))
  "The settings of codex-ide-config.el that Claude has, and their defaults.")

(cl-defmethod codex-ide-config-session-variable
  ((_session codex-ide-claude-session) key)
  "Return the option with the default of KEY for Claude, or nil."
  (alist-get key codex-ide-claude--setting-variables))

(defun codex-ide-claude--setting (session key)
  "Return SESSION's value for the setting KEY, or nil for Claude's default."
  (let ((value (codex-ide-config-effective-value key session)))
    (and (stringp value) (not (string-empty-p value)) value)))

(defun codex-ide-claude--set-applied (session key value)
  "Remember that SESSION's Claude uses VALUE for KEY."
  (codex-ide--session-metadata-put
   session :claude-applied
   (plist-put (codex-ide--session-metadata-get session :claude-applied)
              key value)))

(defun codex-ide-claude--applied (session key)
  "Return the value SESSION's Claude uses for KEY."
  (plist-get (codex-ide--session-metadata-get session :claude-applied) key))

(defun codex-ide-claude--apply-settings (session)
  "Make SESSION's Claude use the settings chosen in codex-ide."
  (let ((model (codex-ide-claude--setting session 'model))
        (effort (codex-ide-claude--setting session 'reasoning-effort))
        (mode (codex-ide-claude--applied session 'permission-mode))
        (planning (codex-ide-plan-mode-p session)))
    (unless (equal model (codex-ide-claude--applied session 'model))
      (codex-ide-claude--control-sync
       session "set_model" `((model . ,(or model "default"))))
      (codex-ide-claude--set-applied session 'model model))
    (unless (equal effort (codex-ide-claude--applied session 'effort))
      (codex-ide-claude--control-sync
       session "apply_flag_settings"
       `((settings . ((effortLevel . ,effort)))))
      (codex-ide-claude--set-applied session 'effort effort))
    (unless (eq planning (equal mode "plan"))
      (codex-ide-claude--control-sync
       session "set_permission_mode"
       `((mode . ,(if planning
                      "plan"
                    (or (codex-ide-claude--applied session 'normal-mode)
                        "default"))))))))

;; Claude has one list of permission modes, and planning is one of them.  In
;; codex-ide they are two things: Plan mode, and a permission level, which is
;; the mode Claude has when it does not plan (`normal-mode').

(defconst codex-ide-claude--permission-levels
  '((:id "dontAsk"
     :label "Don't ask"
     :description "Refuses what you have not allowed already, without asking")
    (:id "default"
     :label "Ask"
     :description "Asks you before it edits files or runs most commands")
    (:id "acceptEdits"
     :label "Accept edits"
     :description "Edits the project's files without asking; asks for the rest")
    (:id "auto"
     :label "Auto"
     :description "Claude Code reviews each action and blocks risky ones"))
  "The permission levels of Claude sessions; their ids are Claude's modes.")

(defconst codex-ide-claude--bypass-level
  '(:id "bypassPermissions"
    :label "Full access"
    :description "No questions: can change anything you can"
    :warning "Claude will run any command without asking, also outside the \
project and on the network.")
  "The level that Claude only accepts when it was started with a flag for it.")

(cl-defmethod codex-ide-permissions-levels
  ((session codex-ide-claude-session))
  "Return the levels SESSION can have.
Full access is one only if SESSION has had it."
  (if (codex-ide-claude--applied session 'bypass-seen)
      (append codex-ide-claude--permission-levels
              (list codex-ide-claude--bypass-level))
    codex-ide-claude--permission-levels))

(cl-defmethod codex-ide-permissions-current
  ((session codex-ide-claude-session))
  "Return the level SESSION has, or will have when it stops planning."
  (let ((mode (or (codex-ide-claude--applied session 'mode-after-plan)
                  (codex-ide-claude--applied session 'normal-mode)
                  "default")))
    (seq-find (lambda (level) (equal (plist-get level :id) mode))
              (codex-ide-permissions-levels session))))

(cl-defmethod codex-ide-permissions-apply
  ((session codex-ide-claude-session) level scope)
  "Give LEVEL to the Claude sessions in SCOPE.
SESSION is the current one.  A running turn gets it at once."
  (let ((mode (plist-get level :id))
        (before (codex-ide-config--snapshot scope session)))
    ;; Claude can refuse it for one session after others have it.
    (unwind-protect
        (progn
          (dolist (target (pcase scope
                            ('this-session (list session))
                            ('all-sessions (codex-ide-config--live-sessions
                                            session))))
            (codex-ide-claude--set-permission-mode target mode))
          (unless (eq scope 'this-session)
            (setq codex-ide-claude-permission-mode
                  (if (equal mode "default") "manual" mode))))
      (let ((after (codex-ide-config--snapshot scope session)))
        (unless (equal (codex-ide-config--snapshot-state before)
                       (codex-ide-config--snapshot-state after))
          (codex-ide-config--push-history before after))))
    nil))

(cl-defmethod codex-ide-config-permissions-state
  ((session codex-ide-claude-session) &optional default)
  "Return SESSION's permission mode, or with DEFAULT that of new sessions."
  (if default
      (let ((mode codex-ide-claude-permission-mode))
        (list :value mode
              :label (cond
                      ((null mode) "Claude Code's settings")
                      ((plist-get (codex-ide-claude--permission-level
                                   (if (equal mode "manual") "default" mode))
                                  :label))
                      (t mode))))
    (let ((level (codex-ide-permissions-current session)))
      (and level
           (list :value (plist-get level :id)
                 :label (plist-get level :label)
                 :warning (plist-get level :warning))))))

(cl-defmethod codex-ide-config-restore-permissions
  ((session codex-ide-claude-session) state &optional default)
  "Give SESSION, or with DEFAULT new sessions, the permission mode in STATE."
  (let ((mode (plist-get state :value)))
    (if default
        (setq codex-ide-claude-permission-mode mode)
      (codex-ide-claude--set-permission-mode session mode))))

(defun codex-ide-claude--permission-level (mode)
  "Return the permission level that is Claude's MODE, or nil."
  (seq-find (lambda (level) (equal (plist-get level :id) mode))
            codex-ide-claude--permission-levels))

(defun codex-ide-claude--set-permission-mode (session mode)
  "Give SESSION's Claude the permission MODE, when it stops planning if it does."
  (if (equal (codex-ide-claude--applied session 'permission-mode) "plan")
      (progn
        (codex-ide-claude--set-applied session 'mode-after-plan mode)
        (codex-ide--run-session-event 'permissions-changed session))
    (codex-ide-claude--control-sync
     session "set_permission_mode" `((mode . ,mode)))
    (codex-ide-claude--note-permission-mode session mode)))

(defun codex-ide-claude--note-permission-mode (session mode)
  "Remember that SESSION's Claude is in permission MODE."
  (codex-ide-claude--set-applied session 'permission-mode mode)
  (when (equal mode "bypassPermissions")
    (codex-ide-claude--set-applied session 'bypass-seen t))
  (unless (equal mode "plan")
    (let ((chosen (codex-ide-claude--applied session 'mode-after-plan)))
      (codex-ide-claude--set-applied session 'mode-after-plan nil)
      (codex-ide-claude--set-applied session 'normal-mode mode)
      ;; Claude goes back to the mode it had before, but the user chose
      ;; another one meanwhile.
      (when (and chosen (not (equal chosen mode)))
        (codex-ide-claude--control-async
         session "set_permission_mode" `((mode . ,chosen))
         (lambda (_response error)
           (if error
               (codex-ide-log-message
                session "Could not set the permission mode: %S" error)
             (codex-ide-claude--note-permission-mode session chosen)))))))
  (codex-ide-plan-sync-from-server
   session (if (equal mode "plan") 'plan 'default))
  (codex-ide--run-session-event 'permissions-changed session))

;;;; The process

(defvar codex-ide-claude--forks (make-hash-table :test #'equal)
  "The ids of forks that are not stored yet, to (SOURCE . MESSAGE-ID).
SOURCE is the id of the session forked, and MESSAGE-ID that of the last
message the fork keeps, or nil when it keeps all.  Claude makes a fork when
it is started with the new id.")

(cl-defmethod codex-ide--set-resumed-thread
  ((session codex-ide-claude-session) thread-id)
  "Make SESSION start with the stored conversation THREAD-ID."
  (codex-ide--session-metadata-put session :claude-resume t)
  (setf (codex-ide-claude-events-state-thread-id
         (codex-ide-claude--state session))
        thread-id))

(defun codex-ide-claude--conversation-arguments (session)
  "Return the arguments that choose the conversation of SESSION."
  (let* ((id (codex-ide-claude-events-state-thread-id
              (codex-ide-claude--state session)))
         (fork (gethash id codex-ide-claude--forks)))
    (cond
     ((not (codex-ide--session-metadata-get session :claude-resume))
      (list "--session-id" id))
     ((and fork (not (codex-ide-claude-store-p id)))
      `("--resume" ,(car fork) "--fork-session" "--session-id" ,id
        ;; `claude --help' does not list this one.
        ,@(when (cdr fork)
            (list "--resume-session-at" (cdr fork)))))
     (t (list "--resume" id)))))

(cl-defmethod codex-ide--session-command ((session codex-ide-claude-session))
  "Return the command that runs Claude Code for SESSION."
  (let ((model (codex-ide-claude--setting session 'model))
        (effort (codex-ide-claude--setting session 'reasoning-effort)))
    (codex-ide-claude--set-applied session 'model model)
    (codex-ide-claude--set-applied session 'effort effort)
    (append
     (list codex-ide-claude-cli-path
           "-p"
           "--input-format" "stream-json"
           "--output-format" "stream-json"
           "--verbose"
           "--include-partial-messages"
           "--permission-prompt-tool" "stdio")
     (codex-ide-claude--conversation-arguments session)
     (and model (list "--model" model))
     (and effort (list "--effort" effort))
     (and codex-ide-claude-permission-mode
          (list "--permission-mode" codex-ide-claude-permission-mode))
     (unless (string-empty-p codex-ide-claude-cli-extra-flags)
       (split-string-shell-command codex-ide-claude-cli-extra-flags)))))

;;;; Sending

(defun codex-ide-claude--send (session message)
  "Send MESSAGE to SESSION's Claude as a JSON line."
  (let ((process (codex-ide-session-process session))
        (encoded (json-encode message)))
    (unless (process-live-p process)
      (error "Claude is not running"))
    (codex-ide--log-incoming-json session "Sending: " encoded)
    (process-send-string process (concat encoded "\n"))))

(defun codex-ide-claude--control-async (session subtype params callback)
  "Send SESSION's Claude the control request SUBTYPE with PARAMS.
CALLBACK is called with the response and an error, as for
`codex-ide--request-async'.  Return the request's id."
  (let ((id (format "emacs-%d" (codex-ide--next-request-id session)))
        (pending (codex-ide-session-pending-requests session)))
    (puthash id
             (lambda (response error)
               (remhash id pending)
               (funcall callback response error))
             pending)
    (codex-ide-claude--send
     session `((type . "control_request")
               (request_id . ,id)
               (request . ((subtype . ,subtype) ,@params))))
    id))

(defun codex-ide-claude--control-sync (session subtype &optional params)
  "Send SESSION's Claude the control request SUBTYPE with PARAMS.
Wait for its response and return it, or signal its error."
  (let* ((process (codex-ide-session-process session))
         (deadline (+ (float-time) codex-ide-request-timeout))
         done response failure
         (id (codex-ide-claude--control-async
              session subtype params
              (lambda (result error)
                (setq done t response result failure error)))))
    (while (and (not done)
                (process-live-p process)
                (< (float-time) deadline))
      (accept-process-output process 0.1))
    (remhash id (codex-ide-session-pending-requests session))
    (cond
     (failure (error "Claude: %s" (codex-ide--request-error-message failure)))
     (done response)
     ((process-live-p process)
      (error "Timed out waiting for Claude to answer %s" subtype))
     ;; The sentinel has shown why in the session's buffer.
     (t (error "Claude exited before answering %s" subtype)))))

(defconst codex-ide-claude--image-types
  '(("png" . "image/png") ("jpg" . "image/jpeg") ("jpeg" . "image/jpeg")
    ("gif" . "image/gif") ("webp" . "image/webp"))
  "Image file extensions and media types that Claude accepts.")

(defun codex-ide-claude--image-block (path)
  "Return the content block holding the image file PATH."
  (let ((type (cdr (assoc (downcase (or (file-name-extension path) ""))
                          codex-ide-claude--image-types))))
    (unless type
      (user-error "Claude does not accept this kind of image: %s" path))
    `((type . "image")
      (source . ((type . "base64")
                 (media_type . ,type)
                 (data . ,(with-temp-buffer
                            (set-buffer-multibyte nil)
                            (insert-file-contents-literally path)
                            (base64-encode-region (point-min) (point-max) t)
                            (buffer-string))))))))

;; Claude runs a command only when it is the last content block.  Before it, the
;; Emacs context and images are read as usual; after it, they stop the command
;; from running or end up in its arguments.

(defun codex-ide-claude--prompt-command (part session)
  "Return the command that the prompt in text PART is for SESSION, or nil.
Claude runs skills and its other commands alike, so `$' and `/' both do."
  (let ((prompt (string-trim-left
                 (substring (plist-get part :text)
                            (or (plist-get part :prompt-start) 0)))))
    (when (and (string-match "\\`[$/]\\([^[:space:]]+\\)" prompt)
               (codex-ide--backend-slash-command-p
                session (match-string 1 prompt)))
      (concat "/" (substring prompt 1)))))

(defun codex-ide-claude--input-blocks (input &optional session)
  "Return Claude's content blocks for codex-ide's user INPUT in SESSION.
INPUT is as `codex-ide--user-input-items' describes it."
  (let (blocks command)
    (dolist (part input)
      (pcase (plist-get part :type)
        ('text
         (let ((text (plist-get part :text)))
           (when-let* ((found (codex-ide-claude--prompt-command
                               part session)))
             (setq command found
                   text (substring text 0 (or (plist-get part :prompt-start)
                                              0))))
           (unless (and command (string-empty-p text))
             (push `((type . "text") (text . ,text)) blocks))))
        ('image
         (push (codex-ide-claude--image-block (plist-get part :path)) blocks))
        ('skill nil)
        (type (error "Claude does not accept input of type %s" type))))
    (when command
      (push `((type . "text") (text . ,command)) blocks))
    (vconcat (nreverse blocks))))

(defun codex-ide-claude--send-input (session input)
  "Send the user INPUT to SESSION's Claude."
  ;; Reading the images can fail, so do that before changing settings.
  (let ((blocks (codex-ide-claude--input-blocks input session)))
    (codex-ide-claude--apply-settings session)
    (codex-ide-claude--send
     session `((type . "user")
               (message . ((role . "user") (content . ,blocks)))))))

;;;; Receiving

(defun codex-ide-claude--handle-response (session response)
  "Call the callback waiting for SESSION's control RESPONSE."
  (when-let* ((callback (gethash (alist-get 'request_id response)
                                 (codex-ide-session-pending-requests
                                  session))))
    (if (equal (alist-get 'subtype response) "error")
        (funcall callback nil
                 `((message . ,(or (alist-get 'error response)
                                   "request failed"))))
      (funcall callback (alist-get 'response response) nil))))

(defun codex-ide-claude--handle-request (session id params)
  "Pass SESSION's control request ID with PARAMS to the UI."
  (if (not (equal (alist-get 'subtype params) "can_use_tool"))
      (progn
        (funcall codex-ide-protocol-receive-event-function
                 session 'unsupported-request
                 (list :name (alist-get 'subtype params)))
        (codex-ide-claude--respond-error session id "Not supported"))
    (let ((kind (codex-ide-claude-requests-kind params)))
      (condition-case err
          (let ((request (codex-ide-claude-requests-read params)))
            (puthash id (cons kind params)
                     (codex-ide-protocol-requests--pending session))
            (funcall codex-ide-protocol-receive-request-function
                     session kind id request))
        (error
         (codex-ide-log-message session "Could not show request %s: %s"
                                id (error-message-string err))
         (codex-ide-protocol-requests-fail
          session id kind (error-message-string err)))))))

(defun codex-ide-claude--ui-event (session event)
  "Finish EVENT for SESSION with what the session remembers."
  (when (eq (car event) 'rate-limits-updated)
    ;; These reports leave out the plan, which get_usage gives.
    (let ((limits (plist-get (cdr event) :rate-limits)))
      (unless (plist-get limits :plan-type)
        (plist-put limits :plan-type
                   (plist-get (codex-ide--session-metadata-get
                               session :rate-limits)
                              :plan-type)))))
  event)

(defun codex-ide-claude--note-model (session)
  "Make SESSION remember the model Claude reports, telling the UI if new."
  (when-let* ((model (codex-ide-claude-events-state-model
                      (codex-ide-claude--state session)))
              ((not (equal model (codex-ide--session-metadata-get
                                  session :model-name)))))
    (codex-ide--session-metadata-put session :model-name model)
    (funcall codex-ide-protocol-receive-event-function
             session 'model-changed (list :model model))))

(defun codex-ide-claude--handle-message (session message)
  "Handle MESSAGE, which is neither a control request nor a response."
  (let ((events (condition-case err
                    (codex-ide-claude-events-translate
                     (codex-ide-claude--state session) message)
                  (error
                   (codex-ide-log-message session "Could not read a message: %s"
                                          (error-message-string err))
                   nil))))
    (when (equal (alist-get 'type message) "system")
      (pcase (alist-get 'subtype message)
        ("commands_changed"
         (codex-ide-claude--note-commands session message))
        ("init"
         (when (assq 'skills message)
           (codex-ide--session-metadata-put
            session :claude-reported-skills (alist-get 'skills message))
           (codex-ide-claude--refresh-skills session))))
      (when-let* ((mode (alist-get 'permissionMode message)))
        (codex-ide-claude--note-permission-mode session mode))
      (codex-ide-claude--note-model session))
    ;; First, since the UI can answer the end of a turn with a queued prompt,
    ;; and then Claude is busy again.
    (when (equal (alist-get 'type message) "result")
      (codex-ide--session-metadata-put
       session :claude-turns-ended
       (1+ (codex-ide-claude--turns-ended session)))
      (when (codex-ide--session-metadata-get session :claude-plugins-changed)
        (codex-ide-claude--reload-plugins session)))
    (dolist (event events)
      (codex-ide-claude--ui-event session event)
      (funcall codex-ide-protocol-receive-event-function
               session (car event) (cdr event)))))

(cl-defmethod codex-ide--process-message-1
  ((session codex-ide-claude-session) line)
  "Parse and handle LINE from SESSION's Claude."
  (let ((message (ignore-errors
                   (json-parse-string line
                                      :object-type 'alist
                                      :array-type 'list
                                      :null-object nil
                                      :false-object :json-false))))
    (if (not (consp message))
        (progn
          (codex-ide--log-incoming-json session "Received non-JSON: " line)
          (funcall codex-ide-protocol-receive-event-function
                   session 'unparsed-output (list :text line)))
      (let ((type (alist-get 'type message)))
        (unless (and (equal type "stream_event")
                     (not (bound-and-true-p codex-ide-log-stream-deltas)))
          (codex-ide--log-incoming-json session "Received: " line))
        (pcase type
          ("control_response"
           (codex-ide-claude--handle-response
            session (alist-get 'response message)))
          ("control_request"
           (codex-ide-claude--handle-request
            session (alist-get 'request_id message)
            (alist-get 'request message)))
          ("control_cancel_request"
           ;; Claude no longer waits, such as after an interrupt.
           (codex-ide-protocol-requests--take
            session (alist-get 'request_id message)))
          (_ (codex-ide-claude--handle-message session message)))))))

;;;; Answering requests

(defun codex-ide-claude--respond (session id response)
  "Answer SESSION's control request ID with RESPONSE."
  (codex-ide-claude--send
   session `((type . "control_response")
             (response . ((subtype . "success") (request_id . ,id)
                          (response . ,response))))))

(defun codex-ide-claude--respond-error (session id message)
  "Answer SESSION's control request ID with the error MESSAGE."
  (codex-ide-claude--send
   session `((type . "control_response")
             (response . ((subtype . "error") (request_id . ,id)
                          (error . ,message))))))

(cl-defmethod codex-ide-protocol-requests-answer
  ((session codex-ide-claude-session) id value)
  "Answer SESSION's request ID with VALUE, unless Claude withdrew it."
  (let ((request (gethash id (codex-ide-protocol-requests--pending session))))
    (if (null request)
        (message "Claude no longer waits for this answer")
      ;; Build the response first: if that fails, the request can still be
      ;; answered.
      (let ((response (codex-ide-claude-requests-response (cdr request) value)))
        ;; An answer that sets a mode is newer than a choice made before it.
        (when (seq-some (lambda (update)
                          (equal (alist-get 'type update) "setMode"))
                        (alist-get 'updatedPermissions response))
          (codex-ide-claude--set-applied session 'mode-after-plan nil))
        (codex-ide-protocol-requests--take session id)
        (codex-ide-claude--respond session id response)))))

(cl-defmethod codex-ide-protocol-requests-answer-text
  ((_session codex-ide-claude-session) _id value)
  "Return how VALUE reads in the log."
  (if (symbolp value) (symbol-name value) (format "%S" value)))

(cl-defmethod codex-ide-protocol-requests-cancel
  ((session codex-ide-claude-session) id _kind)
  "Refuse SESSION's request ID and stop the turn."
  (when-let* ((request (codex-ide-protocol-requests--take session id)))
    (codex-ide-claude--respond
     session id (codex-ide-claude-requests-response (cdr request) 'cancel))))

(cl-defmethod codex-ide-protocol-requests-fail
  ((session codex-ide-claude-session) id _kind message)
  "Refuse SESSION's request ID, which failed with MESSAGE."
  (codex-ide-protocol-requests--take session id)
  (codex-ide-claude--respond
   session id `((behavior . "deny")
                (message . ,(format "Emacs could not ask the user: %s"
                                    message)))))

;;;; Stored conversations

(add-to-list 'codex-ide-backends 'claude t)

(cl-defmethod codex-ide--backend-thread-p ((_backend (eql claude)) thread-id)
  "Return non-nil when THREAD-ID is a conversation of Claude's."
  (or (gethash thread-id codex-ide-claude--forks)
      (codex-ide-claude-store-p thread-id)))

(cl-defmethod codex-ide--check-resumable ((_backend (eql claude)) thread-id)
  "Signal an error when another Claude has THREAD-ID open."
  (codex-ide-claude-store-check-closed thread-id))

(defun codex-ide-claude--own-status (thread)
  "Return THREAD without the status its Claude reports, if it is this Emacs's.
The session in this Emacs knows better."
  (if (codex-ide--session-for-thread-id-any (alist-get 'id thread))
      (seq-remove (lambda (field) (memq (car field) '(status external)))
                  thread)
    thread))

(cl-defmethod codex-ide--list-threads
  ((session codex-ide-claude-session) &key limit &allow-other-keys)
  "List the conversations started in SESSION's directory, at most LIMIT."
  (let ((threads (mapcar #'codex-ide-claude--own-status
                         (codex-ide-claude-store-threads
                          (codex-ide-session-directory session)))))
    (if limit (seq-take threads limit) threads)))

(cl-defmethod codex-ide--list-threads-across-directories
  ((_session codex-ide-claude-session) &key archived &allow-other-keys)
  "List all conversations; none is ever ARCHIVED."
  (unless archived
    (mapcar #'codex-ide-claude--own-status (codex-ide-claude-store-threads))))

(cl-defmethod codex-ide--list-child-threads
  ((_session codex-ide-claude-session) _parent &key &allow-other-keys)
  "Return nil: Claude's subagents are no conversations of their own."
  nil)

(cl-defmethod codex-ide--read-thread
  ((_session codex-ide-claude-session) thread-id &optional include-turns)
  "Read THREAD-ID, with INCLUDE-TURNS also its turns."
  (let* ((fork (and (not (codex-ide-claude-store-p thread-id))
                    (gethash thread-id codex-ide-claude--forks)))
         (source (car fork))
         (thread (codex-ide-claude--own-status
                  (codex-ide-claude-store-read (or source thread-id)
                                               include-turns (cdr fork)))))
    `((thread . ,(if source
                     `((id . ,thread-id) (forkedFromId . ,source) ,@thread)
                   thread)))))

(cl-defmethod codex-ide--list-thread-turns
  ((session codex-ide-claude-session) thread-id &key until &allow-other-keys)
  "Return THREAD-ID's turns, from the last for which UNTIL returns non-nil."
  (let ((turns (codex-ide--thread-read-turns
                (codex-ide--read-thread session thread-id t)))
        wanted)
    (catch 'done
      (dolist (turn (reverse turns))
        (push turn wanted)
        (when (and until (funcall until turn))
          (throw 'done nil))))
    wanted))

(cl-defmethod codex-ide--resume-thread
  ((_session codex-ide-claude-session) _thread-id)
  "Do nothing: Claude was started with the conversation."
  nil)

(cl-defmethod codex-ide--remember-thread-model
  ((session codex-ide-claude-session) _thread)
  "Ask which model SESSION uses; the stored conversation does not say."
  (codex-ide-claude--note-settings session))

(cl-defmethod codex-ide--set-thread-name
  ((_session codex-ide-claude-session) thread-id name)
  "Give THREAD-ID the title NAME."
  (if-let* ((open (codex-ide--session-for-thread-id-any thread-id)))
      (codex-ide-claude--control-sync open "rename_session" `((title . ,name)))
    (codex-ide-claude-store-rename thread-id name)))

(cl-defmethod codex-ide--delete-thread
  ((_session codex-ide-claude-session) thread-id)
  "Delete THREAD-ID."
  (when-let* ((open (codex-ide--session-for-thread-id-any thread-id))
              (process (codex-ide-session-process open)))
    ;; A Claude that is asked to exit writes to the file again.
    (when (process-live-p process)
      (kill-process process)
      (while (process-live-p process)
        (accept-process-output process 0.1))))
  (remhash thread-id codex-ide-claude--forks)
  (when (codex-ide-claude-store-p thread-id)
    (codex-ide-claude-store-delete thread-id)))

(cl-defmethod codex-ide--set-thread-archived
  ((_session codex-ide-claude-session) _thread-id _archived)
  "Signal an error: Claude cannot archive."
  (user-error "Claude sessions cannot be archived"))

(cl-defmethod codex-ide--fork-thread-id
  ((_session codex-ide-claude-session) thread-id &key directory last-turn-id)
  "Return the id of a new fork of THREAD-ID.
Claude makes the fork when a session resumes it.  With LAST-TURN-ID, it ends
with that turn.  It cannot be in another DIRECTORY."
  (when directory
    (user-error "Claude sessions can only be forked in their directory"))
  (unless (codex-ide-claude-store-p thread-id)
    (user-error "Nothing was said in this Claude session yet"))
  (let ((id (codex-ide-claude--make-uuid))
        (message-id
         (when last-turn-id
           (or (codex-ide-claude-store-turn-end thread-id last-turn-id)
               (user-error "Claude has not stored turn %s" last-turn-id)))))
    (puthash id (cons thread-id message-id) codex-ide-claude--forks)
    id))

;;;; Operations

(cl-defmethod codex-ide--login-guidance ((_session codex-ide-claude-session))
  "Say how to log in to Claude Code."
  "Run `claude` in a terminal, log in with /login, and retry.")

(defun codex-ide-claude--note-settings (session)
  "Ask which model and effort SESSION's Claude uses, for the header line."
  (codex-ide-claude--control-async
   session "get_settings" nil
   (lambda (response _error)
     (when-let* ((applied (alist-get 'applied response)))
       (codex-ide--session-metadata-put
        session :reasoning-effort (alist-get 'effort applied))
       (codex-ide--session-metadata-put
        session :model-name (alist-get 'model applied))
       (funcall codex-ide-protocol-receive-event-function
                session 'model-changed
                (list :model (alist-get 'model applied)))))))

(cl-defmethod codex-ide--initialize-app-server
  ((session codex-ide-claude-session))
  "Greet SESSION's Claude, and remember what it offers."
  (let ((response (codex-ide-claude--control-sync session "initialize")))
    (codex-ide--session-metadata-put
     session :claude-models (codex-ide-claude-payloads-models response))
    (codex-ide-claude--note-commands session response)
    (when-let* ((mode (alist-get 'current_permission_mode response)))
      (codex-ide-claude--note-permission-mode session mode))
    (codex-ide-claude--note-settings session)))

(cl-defmethod codex-ide--start-thread
  ((session codex-ide-claude-session) &optional _buffer)
  "Return the id of SESSION's conversation, which Claude starts by itself."
  (codex-ide-claude-events-state-thread-id (codex-ide-claude--state session)))

(cl-defmethod codex-ide--unsubscribe-thread
  ((_session codex-ide-claude-session) _thread-id)
  "Do nothing: a Claude session reports only its own conversation."
  nil)

(cl-defmethod codex-ide--send-turn-start
  ((session codex-ide-claude-session) _thread-id payload)
  "Send PAYLOAD's input to SESSION's Claude as a new turn."
  (codex-ide-claude--send-input session (alist-get 'input payload)))

(cl-defmethod codex-ide--steer-turn
  ((session codex-ide-claude-session) _thread-id _turn-id input)
  "Send INPUT to SESSION's Claude, which reads it during the turn."
  (codex-ide-claude--send-input session input))

(cl-defmethod codex-ide--interrupt-turn
  ((session codex-ide-claude-session) _turn-id)
  "Interrupt SESSION's running turn."
  (codex-ide-claude--control-sync session "interrupt"))

(cl-defmethod codex-ide--start-thread-compaction
  ((session codex-ide-claude-session) &optional _thread-id)
  "Compact SESSION's conversation."
  (codex-ide-claude--send-input session '((:type text :text "/compact"))))

(cl-defmethod codex-ide--read-rate-limits
  ((session codex-ide-claude-session) callback)
  "Read the limits of SESSION's account, then call CALLBACK."
  (codex-ide-claude--control-async
   session "get_usage" nil
   (lambda (response error)
     (funcall callback (codex-ide-claude-payloads-usage response) error))))

(defun codex-ide-claude--note-commands (session payload)
  "Replace SESSION's commands with the complete listing in PAYLOAD."
  (codex-ide--session-metadata-put
   session :claude-commands
   ;; These change conversation IDs.  Keep them off both command surfaces.
   (seq-remove (lambda (command)
                 (member (plist-get command :name) '("clear" "reset" "new")))
               (codex-ide-claude-payloads-commands
                (alist-get 'commands payload))))
  (codex-ide-claude--refresh-skills session))

(defun codex-ide-claude--turns-ended (session)
  "Return how many turns SESSION's Claude has ended."
  (or (codex-ide--session-metadata-get session :claude-turns-ended) 0))

(defun codex-ide-claude--reload-plugins (session)
  "Let SESSION's Claude load its plugins again.
It refuses while a turn runs.  Then try again whenever a turn ends, until it
has done so."
  (codex-ide--session-metadata-put session :claude-plugins-changed nil)
  (let ((turns (codex-ide-claude--turns-ended session)))
    (codex-ide-claude--control-async
     session "reload_plugins" '((refuse_if_busy . t))
     (lambda (response error)
       (cond
        ((not error)
         (when (assq 'commands response)
           (codex-ide-claude--note-commands session response)))
        (t
         (codex-ide-log-message session "Plugins were not reloaded: %s"
                                (codex-ide--request-error-message error))
         (if (= turns (codex-ide-claude--turns-ended session))
             (codex-ide--session-metadata-put
              session :claude-plugins-changed t)
           ;; The turn that was in the way has ended before this answer came.
           (codex-ide-claude--reload-plugins session))))))))

(defun codex-ide-claude--reload-plugins-everywhere ()
  "Let every running Claude load its plugins again."
  (dolist (session codex-ide--sessions)
    (when (and (codex-ide-claude-session-p session)
               (codex-ide-session-process session)
               (process-live-p (codex-ide-session-process session)))
      (codex-ide-claude--reload-plugins session))))

(defun codex-ide-claude--command-skill-p (session command)
  "Return whether COMMAND is a skill in SESSION."
  (or (not (plist-get command :builtin))
      (member (plist-get command :name)
              (codex-ide--session-metadata-get session :claude-reported-skills))))

(defun codex-ide-claude--refresh-skills (session)
  "Publish an event when the available skills in SESSION change."
  (let* ((commands (codex-ide--session-metadata-get session :claude-commands))
         (skills
          (mapcar (lambda (command)
                    (let ((name (plist-get command :name)))
                      (list :name name :enabled t :reference name
                            :description (plist-get command :description)
                            :argument-hint (plist-get command :argument-hint))))
                  (seq-filter (lambda (command)
                                (codex-ide-claude--command-skill-p session command))
                              commands))))
    (unless (equal skills (codex-ide--session-metadata-get session :claude-skills))
      (codex-ide--session-metadata-put session :claude-skills skills)
      (codex-ide--backend-skills-changed session)
      (funcall codex-ide-protocol-receive-event-function
               session 'skills-changed nil))))

(cl-defmethod codex-ide--list-skills-async
  ((session codex-ide-claude-session) _force-reload callback)
  "Call CALLBACK with the skills last reported by Claude."
  (funcall callback
           (list :skills (codex-ide--session-metadata-get session :claude-skills)
                 :errors nil)
           nil))

(cl-defmethod codex-ide--backend-slash-commands
  ((session codex-ide-claude-session))
  "Return Claude's native commands for SESSION."
  (seq-remove (lambda (command)
                (codex-ide-claude--command-skill-p session command))
              (codex-ide--session-metadata-get session :claude-commands)))

(cl-defmethod codex-ide--backend-slash-command-p
  ((session codex-ide-claude-session) name)
  "Return non-nil when SESSION's Claude reported NAME, as a skill or not.
It does not say which ones are skills before the first turn."
  (seq-some (lambda (command) (equal (plist-get command :name) name))
            (codex-ide--session-metadata-get session :claude-commands)))

(cl-defmethod codex-ide--backend-models ((session codex-ide-claude-session))
  "Return the models SESSION's Claude offers, as Codex's model entries."
  (let ((current (codex-ide--session-metadata-get session :reasoning-effort)))
    (mapcar
     (lambda (model)
       (let ((efforts (plist-get model :efforts)))
         `((model . ,(plist-get model :name))
           (isDefault . ,(if (equal (plist-get model :name) "default")
                             t :json-false))
           (supportedReasoningEfforts
            . ,(mapcar (lambda (effort) `((reasoningEffort . ,effort)))
                       efforts))
           ;; Claude does not report each model's default.
           (defaultReasoningEffort
            . ,(if (member current efforts) current (car efforts))))))
     (codex-ide--session-metadata-get session :claude-models))))

(provide 'codex-ide-claude-protocol)

;;; codex-ide-claude-protocol.el ends here
