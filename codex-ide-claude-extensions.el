;;; codex-ide-claude-extensions.el --- Claude Code's skills -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Lists Claude Code's skills and switches them on and off, as methods of the
;; operations in codex-ide-protocol.el.  They need no running session:
;;
;; - Skills are reported by a `claude' that is started for it and gets no
;;   prompt, so listing costs nothing.  It runs no hooks.
;; - Claude has no command to switch a skill on or off.  It reads that from
;;   `skillOverrides' in its settings, so codex-ide changes the user's
;;   settings file.  Running sessions notice by themselves.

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

(defun codex-ide-claude-extensions--parse (text)
  "Return the JSON value in TEXT, or nil when it is none."
  (ignore-errors
    (json-parse-string text :object-type 'alist :array-type 'list
                       :null-object nil :false-object :json-false)))

;;;; Skills

(defun codex-ide-claude-extensions--settings-files (directory)
  "Return Claude's settings files for DIRECTORY, the strongest last.
The first is the user's."
  (list (expand-file-name "settings.json" (codex-ide-claude-store-directory))
        (expand-file-name ".claude/settings.json" directory)
        (expand-file-name ".claude/settings.local.json" directory)))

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

(defun codex-ide-claude-extensions--skills-off (directory)
  "Return the names of the skills that settings switch off in DIRECTORY."
  (let (values)
    (dolist (file (codex-ide-claude-extensions--settings-files directory))
      (pcase-dolist (`(,name . ,value)
                     (alist-get 'skillOverrides
                                (codex-ide-claude-extensions--read-settings
                                 file)))
        (setf (alist-get name values) value)))
    (delq nil (mapcar (lambda (entry)
                        (and (equal (cdr entry) "off")
                             (symbol-name (car entry))))
                      values))))

(defun codex-ide-claude-extensions--skill-query (off)
  "Return the arguments and input with which `claude' reports its skills.
It leaves out those that are OFF, so they are switched on for this query."
  (cons
   (list "-p" "--input-format" "stream-json" "--output-format" "stream-json"
         "--verbose" "--no-session-persistence"
         "--settings"
         (json-encode
          `((disableAllHooks . t)
            ,@(and off
                   `((skillOverrides
                      . ,(mapcar (lambda (name) (cons name "on")) off)))))))
   (mapconcat (lambda (subtype)
                (concat (json-encode
                         `((type . "control_request") (request_id . ,subtype)
                           (request . ((subtype . ,subtype)))))
                        "\n"))
              '("initialize" "get_context_usage") "")))

(defun codex-ide-claude-extensions--skill-answers (output)
  "Return the answers in OUTPUT of a skill query, by their request's name."
  (delq nil
        (mapcar
         (lambda (line)
           (let* ((message (codex-ide-claude-extensions--parse line))
                  (response (and (consp message)
                                 (equal (alist-get 'type message)
                                        "control_response")
                                 (alist-get 'response message))))
             (and response
                  (equal (alist-get 'subtype response) "success")
                  (cons (alist-get 'request_id response)
                        (alist-get 'response response)))))
         (split-string output "\n" t))))

(cl-defmethod codex-ide--list-skills
  ((session codex-ide-claude-session) &optional _force-reload)
  "List the skills Claude has in SESSION's directory, also those switched off."
  (let* ((directory (codex-ide-session-directory session))
         (off (codex-ide-claude-extensions--skills-off directory))
         (query (codex-ide-claude-extensions--skill-query off)))
    (codex-ide-claude-extensions--await
     (lambda (callback)
       (codex-ide-claude-extensions--run
        directory (car query) (cdr query)
        (lambda (status output errors)
          (let* ((answers (codex-ide-claude-extensions--skill-answers output))
                 (start (cdr (assoc "initialize" answers)))
                 (usage (cdr (assoc "get_context_usage" answers))))
            (if (and start usage)
                (funcall callback
                         (codex-ide-claude-payloads-skills
                          (alist-get 'commands start)
                          (alist-get 'skillFrontmatter
                                     (alist-get 'skills usage))
                          off directory)
                         nil)
              (funcall callback nil
                       `((message
                          . ,(if (string-blank-p errors)
                                 (format "no list of skills (status %s)"
                                         status)
                               (string-trim errors)))))))))))))

(cl-defmethod codex-ide--set-skill-enabled
  ((session codex-ide-claude-session) name enabled)
  "Switch the skill NAME on when ENABLED, or off, in the user's settings."
  (when (string-match-p ":" name)
    (user-error "%s belongs to a plugin; enable or disable the plugin" name))
  (let* ((directory (codex-ide-session-directory session))
         (file (car (codex-ide-claude-extensions--settings-files directory)))
         (settings (codex-ide-claude-extensions--read-settings file))
         (key (intern name))
         (overrides (copy-sequence (alist-get 'skillOverrides settings))))
    ;; Other values say how Claude may use a skill that is on.
    (when (or (not enabled) (equal (alist-get key overrides) "off"))
      (setq overrides (assq-delete-all key overrides)))
    (unless enabled
      (setq overrides (append overrides (list (cons key "off")))))
    (cond
     ((null overrides)
      (setq settings (assq-delete-all 'skillOverrides settings)))
     ((assq 'skillOverrides settings)
      (setcdr (assq 'skillOverrides settings) overrides))
     (t
      (setq settings (append settings
                             (list (cons 'skillOverrides overrides))))))
    (codex-ide-claude-extensions--write-settings file settings)
    (unless (eq (not enabled)
                (and (member name
                             (codex-ide-claude-extensions--skills-off
                              directory))
                     t))
      (error "The settings of this project decide about %s" name))))

(provide 'codex-ide-claude-extensions)

;;; codex-ide-claude-extensions.el ends here
