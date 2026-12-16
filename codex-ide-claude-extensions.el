;;; codex-ide-claude-extensions.el --- Claude Code's skills and plugins -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Lists Claude Code's skills and plugins and changes them, as methods of the
;; operations in codex-ide-protocol.el.  None of them needs a running session:
;;
;; - Plugins are managed with `claude plugin', which answers in JSON.
;; - Skills are reported by a `claude' that is started for it and gets no
;;   prompt, so listing costs nothing.  It runs no hooks.
;; - Claude has no command to switch a skill on or off.  It reads that from
;;   `skillOverrides' in its settings, so codex-ide changes the user's
;;   settings file.  Running sessions notice by themselves.  Which other
;;   settings apply in a directory is Claude's to say, as its rules for
;;   finding them are intricate.
;;
;; Running sessions are told to reload their plugins after a change, those
;; with a running turn when it ends.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-claude-payloads)
(require 'codex-ide-claude-protocol)
(require 'codex-ide-claude-store)
(require 'codex-ide-core)
(require 'codex-ide-log)
(require 'codex-ide-protocol)

(defvar codex-ide-request-timeout)

;;;; Running `claude'

(defun codex-ide-claude-extensions--finish (process errors callback)
  "Call CALLBACK with the results of PROCESS, whose stderr is in ERRORS."
  (let ((output (process-buffer process)))
    (when-let* ((pipe (get-buffer-process errors)))
      (accept-process-output pipe 0.1))
    (let ((status (process-exit-status process))
          (text (with-current-buffer output (buffer-string)))
          (error-text (with-current-buffer errors (buffer-string))))
      (kill-buffer output)
      (when-let* ((pipe (get-buffer-process errors)))
        (delete-process pipe))
      (kill-buffer errors)
      (funcall callback status text error-text))))

(defun codex-ide-claude-extensions--run (directory arguments input callback)
  "Run `claude' with ARGUMENTS in DIRECTORY, giving it INPUT.
CALLBACK is called with its exit status, its output, and its errors."
  (let* ((default-directory (file-name-as-directory directory))
         (errors (generate-new-buffer " *claude-errors*"))
         (process
          (make-process
           :name "claude-extensions"
           :buffer (generate-new-buffer " *claude-output*")
           :stderr errors
           :command (cons codex-ide-claude-cli-path arguments)
           :connection-type 'pipe
           :coding 'utf-8
           :noquery t
           :sentinel (lambda (process _event)
                       (unless (process-live-p process)
                         (codex-ide-claude-extensions--finish
                          process errors callback))))))
    (when-let* ((pipe (get-buffer-process errors)))
      (set-process-query-on-exit-flag pipe nil)
      (set-process-sentinel pipe #'ignore))
    (when input
      (process-send-string process input))
    ;; It must not wait for an answer that nobody can give.
    (process-send-eof process)
    process))

(defun codex-ide-claude-extensions--await (start)
  "Call START with a callback for a result and an error, and wait for them.
Return the result, or signal the error."
  (let* ((deadline (+ (float-time) codex-ide-request-timeout))
         done result failure)
    (funcall start (lambda (value error)
                     (setq done t result value failure error)))
    (while (and (not done) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (cond
     (failure (error "Claude: %s" (codex-ide--request-error-message failure)))
     (done result)
     (t (error "Timed out waiting for Claude")))))

(defun codex-ide-claude-extensions--parse (text &optional typed)
  "Return the JSON value in TEXT, or nil when it is none.
Arrays are lists and null is nil.  When TYPED is non-nil they are vectors and
:null instead, so that only an object is a list, and an empty one nil."
  (ignore-errors
    (json-parse-string text :object-type 'alist
                       :array-type (if typed 'array 'list)
                       :null-object (and typed :null)
                       :false-object :json-false)))

;;;; Plugins

(defun codex-ide-claude-extensions--plugin-command
    (session arguments callback)
  "Run `claude plugin' with ARGUMENTS in SESSION's directory.
CALLBACK is called with the JSON it prints, or its text when it is no JSON,
and an error."
  (codex-ide-claude-extensions--run
   (codex-ide-session-directory session) (cons "plugin" arguments) nil
   (lambda (status output errors)
     (let ((value (codex-ide-claude-extensions--parse output)))
       (if (eql status 0)
           (funcall callback (or value output) nil)
         (funcall callback nil
                  `((message
                     . ,(or (alist-get 'message value)
                            (seq-find (lambda (text)
                                        (not (string-empty-p text)))
                                      (mapcar #'string-trim
                                              (list errors output)))
                            (format "claude exited with status %s"
                                    status))))))))))

(defun codex-ide-claude-extensions--describe (plugin)
  "Return the installed PLUGIN with the description from its own files.
Claude does not list it."
  (let ((file (and (alist-get 'installPath plugin)
                   (expand-file-name ".claude-plugin/plugin.json"
                                     (alist-get 'installPath plugin)))))
    (if-let* (((and file (file-readable-p file)))
              (description
               (alist-get 'description
                          (codex-ide-claude-extensions--parse
                           (with-temp-buffer
                             (insert-file-contents file)
                             (buffer-string))))))
        (cons (cons 'description description) plugin)
      plugin)))

(defun codex-ide-claude-extensions--installed-here-p (plugin directory)
  "Return non-nil when the installed PLUGIN is installed for DIRECTORY.
Claude also lists those installed only for other projects."
  (let ((project (alist-get 'projectPath plugin)))
    (or (null project)
        (file-in-directory-p directory project))))

(defun codex-ide-claude-extensions--list (session available callback)
  "List SESSION's installed plugins, and with AVAILABLE all others.
CALLBACK is called with the converted listing and an error.  A plugin that is
installed in several scopes is listed once for each."
  (codex-ide-claude-extensions--plugin-command
   session `("list" "--json" ,@(and available '("--available")))
   (lambda (result error)
     (cond
      (error (funcall callback nil error))
      ((stringp result)
       (funcall callback nil
                '((message . "Claude did not answer with a plugin list"))))
      (t
       (let* ((plugins (mapcar #'codex-ide-claude-extensions--describe
                               (if available (alist-get 'installed result)
                                 result)))
              (here (seq-filter
                     (lambda (plugin)
                       (codex-ide-claude-extensions--installed-here-p
                        plugin (codex-ide-session-directory session)))
                     plugins)))
         (funcall callback
                  (codex-ide-claude-payloads-plugins
                   here
                   (and available
                        (append (seq-difference plugins here #'eq)
                                (alist-get 'available result))))
                  nil)))))))

(cl-defmethod codex-ide--list-plugins-async
  ((session codex-ide-claude-session) force-refetch callback)
  "List all plugins of SESSION's marketplaces, then call CALLBACK.
When FORCE-REFETCH is non-nil, update the marketplaces first."
  (if (not force-refetch)
      (codex-ide-claude-extensions--list session t callback)
    (codex-ide-claude-extensions--plugin-command
     session '("marketplace" "update")
     (lambda (_result error)
       (if error
           (funcall callback nil error)
         (codex-ide-claude-extensions--list session t callback))))))

(cl-defmethod codex-ide--list-plugins
  ((session codex-ide-claude-session) &optional force-refetch)
  "List all plugins of SESSION's marketplaces, updated with FORCE-REFETCH."
  (codex-ide-claude-extensions--await
   (lambda (callback)
     (codex-ide--list-plugins-async session force-refetch callback))))

(cl-defmethod codex-ide--installed-plugins-async
  ((session codex-ide-claude-session) callback)
  "List SESSION's installed plugins, then call CALLBACK."
  (codex-ide-claude-extensions--list session nil callback))

(cl-defmethod codex-ide--installed-plugins
  ((session codex-ide-claude-session))
  "List SESSION's installed plugins."
  (codex-ide-claude-extensions--await
   (lambda (callback) (codex-ide--installed-plugins-async session callback))))

(cl-defmethod codex-ide--read-plugin-async
  ((session codex-ide-claude-session) plugin _marketplace callback)
  "Read what PLUGIN contains, then call CALLBACK.
Claude only tells it for installed plugins."
  (if (not (plist-get plugin :installed))
      (funcall callback (codex-ide-claude-payloads-plugin-detail plugin nil)
               nil)
    (codex-ide-claude-extensions--plugin-command
     session (list "details" "--" (plist-get plugin :id))
     (lambda (result error)
       (funcall callback
                (and (not error)
                     (codex-ide-claude-payloads-plugin-detail
                      plugin (and (stringp result) result)))
                error)))))

(defun codex-ide-claude-extensions--change-plugin
    (session arguments id callback)
  "Run `claude plugin' with ARGUMENTS for the plugin ID, then call CALLBACK.
When that works, let the running sessions of Claude reload their plugins."
  (codex-ide-claude-extensions--plugin-command
   session (append arguments (list "--json" "--" id))
   (lambda (result error)
     (unless error
       (codex-ide-claude--reload-plugins-everywhere))
     (funcall callback result error))))

(cl-defmethod codex-ide--install-plugin-async
  ((session codex-ide-claude-session) plugin _marketplace callback)
  "Install PLUGIN for the user, then call CALLBACK.
A plugin that is installed by running a command of its marketplace is
refused, as Claude wants the user to see and accept that command."
  (codex-ide-claude-extensions--change-plugin
   session '("install" "--scope" "user") (plist-get plugin :id) callback))

(cl-defmethod codex-ide--uninstall-plugin-async
  ((session codex-ide-claude-session) plugin-id callback)
  "Uninstall PLUGIN-ID where it is installed, then call CALLBACK.
Refuse when that is in several scopes, since the user has not chosen one."
  ;; Claude assumes the user's scope unless told otherwise.
  (codex-ide--installed-plugins-async
   session
   (lambda (listing error)
     (let ((scopes (mapcar (lambda (plugin) (plist-get plugin :scope))
                           (seq-filter
                            (lambda (plugin)
                              (equal (plist-get plugin :id) plugin-id))
                            (plist-get listing :plugins)))))
       (cond
        (error (funcall callback nil error))
        ((cdr scopes)
         (funcall callback nil
                  `((message
                     . ,(format "%s is installed in several scopes (%s).  \
Choose one with: claude plugin uninstall --scope SCOPE %s"
                                plugin-id (string-join scopes ", ")
                                plugin-id)))))
        (t
         (codex-ide-claude-extensions--change-plugin
          session (list "uninstall" "--scope" (or (car scopes) "user"))
          plugin-id callback)))))))

(cl-defmethod codex-ide--set-plugin-enabled-async
  ((session codex-ide-claude-session) plugin-id enabled callback)
  "Enable PLUGIN-ID, or disable it unless ENABLED, then call CALLBACK."
  (codex-ide-claude-extensions--change-plugin
   session (list (if enabled "enable" "disable")) plugin-id callback))

;;;; Skills

(defun codex-ide-claude-extensions--user-settings-file ()
  "Return the name of the user's settings file for Claude."
  (expand-file-name "settings.json" (codex-ide-claude-store-directory)))

(defun codex-ide-claude-extensions--read-settings (file)
  "Return the settings in FILE, an alist that can be written again."
  (when (file-exists-p file)
    (with-temp-buffer
      (insert-file-contents file)
      (unless (string-blank-p (buffer-string))
        (condition-case nil
            (let ((settings (json-parse-buffer :object-type 'alist)))
              (unless (listp settings) (error "Not an object"))
              settings)
          (error (error "Claude's settings cannot be read: %s"
                        (abbreviate-file-name file))))))))

(defun codex-ide-claude-extensions--write-settings (file settings)
  "Write SETTINGS to FILE, which is never seen half written."
  (let* ((file (file-truename file))
         (modes (file-modes file)))
    (make-directory (file-name-directory file) t)
    (let ((new (make-temp-file (concat file ".")))
          (coding-system-for-write 'utf-8-unix))
      (with-temp-buffer
        (insert (decode-coding-string (json-serialize settings) 'utf-8))
        (json-pretty-print-buffer)
        (goto-char (point-max))
        (insert "\n")
        (write-region nil nil new nil 'silent))
      (when modes (set-file-modes new modes))
      (rename-file new file t))))

(defun codex-ide-claude-extensions--answers (output &optional typed)
  "Return the answers to control requests in OUTPUT, by their request's id.
TYPED is as for `codex-ide-claude-extensions--parse'."
  (delq nil
        (mapcar
         (lambda (line)
           (let* ((message (codex-ide-claude-extensions--parse line typed))
                  (response (and (consp message)
                                 (equal (alist-get 'type message)
                                        "control_response")
                                 (alist-get 'response message))))
             (and response
                  (equal (alist-get 'subtype response) "success")
                  (cons (alist-get 'request_id response)
                        (alist-get 'response response)))))
         (split-string output "\n" t))))

(defun codex-ide-claude-extensions--ask
    (directory subtypes &optional settings typed)
  "Start a `claude' in DIRECTORY and return its answers to SUBTYPES.
These are the names of control requests, and the answers are in the same
order.  SETTINGS is an alist of settings for this `claude' only.  TYPED is as
for `codex-ide-claude-extensions--parse'."
  (codex-ide-claude-extensions--await
   (lambda (callback)
     (codex-ide-claude-extensions--run
      directory
      (list "-p" "--input-format" "stream-json" "--output-format" "stream-json"
            "--verbose" "--no-session-persistence"
            "--settings" (json-encode `((disableAllHooks . t) ,@settings)))
      (mapconcat (lambda (subtype)
                   (concat (json-encode
                            `((type . "control_request") (request_id . ,subtype)
                              (request . ((subtype . ,subtype)))))
                           "\n"))
                 subtypes "")
      (lambda (status output errors)
        (let* ((answers (codex-ide-claude-extensions--answers output typed))
               (missing (seq-find (lambda (subtype)
                                    (not (assoc subtype answers)))
                                  subtypes)))
          (if missing
              (funcall callback nil
                       `((message
                          . ,(if (string-blank-p errors)
                                 (format "no answer to %s (status %s)"
                                         missing status)
                               (string-trim errors)))))
            (funcall callback
                     (mapcar (lambda (subtype) (cdr (assoc subtype answers)))
                             subtypes)
                     nil))))))))

(defun codex-ide-claude-extensions--settings-p (settings)
  "Return non-nil when SETTINGS, parsed as typed, can be Claude's settings."
  (and (listp settings)
       (listp (alist-get 'skillOverrides settings))))

(defun codex-ide-claude-extensions--source-p (source)
  "Return non-nil when SOURCE, parsed as typed, says whose settings it has."
  (and (consp source)
       (stringp (alist-get 'source source))
       (not (string-empty-p (alist-get 'source source)))
       (assq 'settings source)
       (codex-ide-claude-extensions--settings-p
        (alist-get 'settings source))))

(defun codex-ide-claude-extensions--settings (directory)
  "Return what Claude says about its settings in DIRECTORY.
Its `effective' are those that apply, and its `sources', a vector, where they
are from.  Signal an error when either is missing or is not understood: then
it is not known what goes before the user's settings."
  (let* ((reply (car (codex-ide-claude-extensions--ask
                      directory '("get_settings") nil 'typed)))
         (fields (and (listp reply) reply))
         (sources (alist-get 'sources fields)))
    (unless (and (assq 'effective fields)
                 (codex-ide-claude-extensions--settings-p
                  (alist-get 'effective fields)))
      (error "Claude did not report which settings apply"))
    (unless (and (vectorp sources)
                 (seq-every-p #'codex-ide-claude-extensions--source-p sources))
      (error "Claude did not report where its settings are from"))
    fields))

(cl-defmethod codex-ide--list-skills
  ((session codex-ide-claude-session) &optional _force-reload)
  "List the skills Claude has in SESSION's directory, also those switched off."
  (let* ((directory (codex-ide-session-directory session))
         (overrides (alist-get
                     'skillOverrides
                     (alist-get 'effective
                                (codex-ide-claude-extensions--settings
                                 directory)))))
    (pcase-let ((`(,start ,usage)
                 (codex-ide-claude-extensions--ask
                  directory '("initialize" "get_context_usage")
                  ;; It leaves out those that are off, so switch them on.
                  (when-let* ((off (seq-filter (lambda (entry)
                                                 (equal (cdr entry) "off"))
                                               overrides)))
                    `((skillOverrides
                       . ,(mapcar (lambda (entry) (cons (car entry) "on"))
                                  off)))))))
      (codex-ide-claude-payloads-skills
       (alist-get 'commands start)
       (alist-get 'skillFrontmatter (alist-get 'skills usage))
       overrides directory))))

(cl-defmethod codex-ide--set-skill-enabled
  ((session codex-ide-claude-session) names enabled)
  "Switch a skill on when ENABLED, or off, in the user's settings.
NAMES is the list of its names, its own first.  Refuse, changing nothing, when
settings that go before the user's mention any of them."
  (let* ((name (car names))
         (keys (mapcar #'intern names))
         (file (codex-ide-claude-extensions--user-settings-file)))
    (when (string-match-p ":" name)
      (user-error "%s belongs to a plugin; enable or disable the plugin" name))
    (seq-doseq (source (alist-get 'sources
                                  (codex-ide-claude-extensions--settings
                                   (codex-ide-session-directory session))))
      (when (and (not (equal (alist-get 'source source) "userSettings"))
                 (seq-intersection
                  keys
                  (mapcar #'car (alist-get 'skillOverrides
                                           (alist-get 'settings source)))))
        (user-error "Claude's %s decide about %s here"
                    (pcase (alist-get 'source source)
                      ("projectSettings" "project settings")
                      ("localSettings" "local project settings")
                      ("policySettings" "managed settings")
                      (other other))
                    name)))
    (let* ((settings (codex-ide-claude-extensions--read-settings file))
           (overrides
            (seq-remove (lambda (entry)
                          (and (memq (car entry) keys)
                               ;; Other values say how Claude may use a skill
                               ;; that is on.
                               (or (not enabled) (equal (cdr entry) "off"))))
                        (alist-get 'skillOverrides settings))))
      (unless enabled
        (setq overrides (append overrides (list (cons (car keys) "off")))))
      (cond
       ((null overrides)
        (setq settings (assq-delete-all 'skillOverrides settings)))
       ((assq 'skillOverrides settings)
        (setcdr (assq 'skillOverrides settings) overrides))
       (t
        (setq settings (append settings
                               (list (cons 'skillOverrides overrides))))))
      (codex-ide-claude-extensions--write-settings file settings))))

(provide 'codex-ide-claude-extensions)

;;; codex-ide-claude-extensions.el ends here
