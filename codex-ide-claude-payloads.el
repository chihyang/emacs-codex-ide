;;; codex-ide-claude-payloads.el --- Claude's payloads as plain plists -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Converts what Claude Code reports about usage, limits, models, skills, and
;; plugins into the plists documented in codex-ide-protocol-payloads.el, which
;; the UI reads whichever backend they come from.  It depends on no other
;; codex-ide file.
;;
;; Models:  a list of (:name :display-name :description :efforts), :efforts
;;          being the effort levels the model accepts, or nil.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defun codex-ide-claude-payloads-request-tokens (usage)
  "Return the tokens of one request with Claude's USAGE.
That is its whole prompt, cached or not, and its reply: how full the
context is after it."
  (apply #'+ (mapcar (lambda (key) (or (alist-get key usage) 0))
                     '(input_tokens cache_creation_input_tokens
                       cache_read_input_tokens output_tokens))))

(defun codex-ide-claude-payloads-context-window (model-usage model)
  "Return the context window of MODEL in a result's MODEL-USAGE, or nil.
MODEL-USAGE has an entry for every model the session used."
  (and model
       (alist-get 'contextWindow (alist-get (intern model) model-usage))))

(defconst codex-ide-claude-payloads--windows
  '((five_hour . 300) (seven_day . 10080))
  "Claude's rate limit windows and their lengths in minutes.")

(defun codex-ide-claude-payloads--rate-limits (window plan reached)
  "Return rate limits for PLAN, REACHED being the limit that was hit.
WINDOW is called with a window's name and returns (PERCENT . RESETS-AT),
or nil when Claude reports no such window."
  (cl-flet ((convert (entry)
              (when-let* ((value (funcall window (car entry))))
                (list :used-percent (car value)
                      :window-minutes (cdr entry)
                      :resets-at (cdr value)))))
    (list :primary (convert (nth 0 codex-ide-claude-payloads--windows))
          :secondary (convert (nth 1 codex-ide-claude-payloads--windows))
          :plan-type plan
          :reached-type reached)))

(defun codex-ide-claude-payloads-rate-limit-event (info)
  "Convert the INFO of Claude's rate_limit_event, or return nil.
Claude reports here how much of a window is used as a fraction."
  (when-let* ((windows (alist-get 'unifiedWindows info)))
    (codex-ide-claude-payloads--rate-limits
     (lambda (name)
       (when-let* ((window (alist-get name windows))
                   (used (alist-get 'utilization window)))
         (cons (* 100 used) (alist-get 'resetsAt window))))
     nil
     (and (equal (alist-get 'status info) "rejected")
          (alist-get 'rateLimitType info)))))

(defun codex-ide-claude-payloads-usage (response)
  "Convert Claude's RESPONSE to get_usage into rate limits, or return nil.
Claude reports here how much of a window is used as a percentage."
  (when-let* ((limits (alist-get 'rate_limits response)))
    (codex-ide-claude-payloads--rate-limits
     (lambda (name)
       (when-let* ((window (alist-get name limits))
                   (used (alist-get 'utilization window)))
         (cons used
               (when-let* ((resets-at (alist-get 'resets_at window)))
                 (floor (float-time (date-to-time resets-at)))))))
     (alist-get 'subscription_type response)
     nil)))

(defun codex-ide-claude-payloads-models (response)
  "Convert the models in Claude's RESPONSE to initialize."
  (mapcar (lambda (model)
            (list :name (alist-get 'value model)
                  :display-name (alist-get 'displayName model)
                  :description (alist-get 'description model)
                  :efforts (alist-get 'supportedEffortLevels model)))
          (alist-get 'models response)))

(defun codex-ide-claude-payloads-commands (commands)
  "Convert Claude's COMMANDS into plain command records."
  (delq nil
        (mapcar
         (lambda (command)
           (let ((name (alist-get 'name command))
                 (hint (alist-get 'argumentHint command)))
             (when (and (stringp name)
                        (string-match-p
                         "\\`[[:alnum:]_-]+\\(?::[[:alnum:]_-]+\\)*\\'" name))
               (list :name name
                     :description (alist-get 'description command)
                     :argument-hint (and (stringp hint)
                                          (not (string-empty-p hint))
                                          hint)
                     :builtin (eq (alist-get 'builtin command) t)))))
         commands)))

;;;; Skills and plugins, as codex-ide-protocol-payloads.el documents them

(defconst codex-ide-claude-payloads--skill-scopes
  '(("userSettings" . "user") ("projectSettings" . "project")
    ("localSettings" . "project") ("plugin" . "plugin")
    ("syncedSkills" . "synced") ("built-in" . "system"))
  "Where Claude has skills from, and codex-ide's names of these scopes.")

(defun codex-ide-claude-payloads--skill-description (command)
  "Return COMMAND's description without what Claude adds to say its origin."
  (when-let* ((text (alist-get 'description command)))
    (string-remove-suffix
     (or (alist-get 'descriptionEnding command) "")
     (if (string-match "\\`\\([^:]+\\):" (alist-get 'name command))
         (string-remove-prefix
          (format "(%s) " (match-string 1 (alist-get 'name command))) text)
       text))))

(defun codex-ide-claude-payloads--command-scope (command)
  "Return the scope of the skill COMMAND, of which Claude reports no details."
  (let ((ending (or (alist-get 'descriptionEnding command) "")))
    (cond ((string-match-p ":" (alist-get 'name command)) "plugin")
          ((string-match-p "project" ending) "project")
          ((string-match-p "user" ending) "user")
          ((string-match-p "sync" ending) "synced"))))

(defun codex-ide-claude-payloads--skill-on-p (names overrides)
  "Return non-nil when OVERRIDES leave the skill with NAMES switched on.
NAMES starts with its own.  Claude heeds the others first."
  (not (equal (cdr (seq-some (lambda (name) (assq (intern name) overrides))
                             (append (cdr names) (list (car names)))))
              "off")))

(defun codex-ide-claude-payloads-skills
    (commands details overrides directory)
  "Return the listing of the skills Claude has in DIRECTORY.
COMMANDS are all those it reports, and DETAILS the `skillFrontmatter' of its
context usage, which leaves out skills that only the user can run.  OVERRIDES
are the `skillOverrides' that apply, an alist of names, as symbols, and values.
A skill's :reference is the list of its names, since a skill that is synced
has a second one, such as \"anthropic-skills:pdf\", that settings can use."
  (let ((by-name (make-hash-table :test #'equal))
        (listed (make-hash-table :test #'equal))
        (plugins (make-hash-table :test #'equal))
        skills)
    (cl-flet ((add (name command scope path plugin)
                (puthash name t listed)
                (push (list :name name
                            :reference (cons name (alist-get 'aliases command))
                            ;; Claude ignores overrides for plugins' skills.
                            :enabled (or (equal scope "plugin")
                                         (codex-ide-claude-payloads--skill-on-p
                                          (cons name
                                                (alist-get 'aliases command))
                                          overrides))
                            :description
                            (and command
                                 (codex-ide-claude-payloads--skill-description
                                  command))
                            :argument-hint
                            (let ((hint (alist-get 'argumentHint command)))
                              (and (stringp hint) (not (string-empty-p hint))
                                   hint))
                            :path path :scope scope :plugin-id plugin
                            :cwd directory)
                      skills)))
      (dolist (command commands)
        (puthash (alist-get 'name command) command by-name))
      (dolist (detail details)
        (let ((name (alist-get 'name detail))
              (source (alist-get 'source detail)))
          (when-let* ((plugin (alist-get 'pluginName detail)))
            (puthash plugin (alist-get 'pluginId detail) plugins))
          (add name (gethash name by-name)
               (or (cdr (assoc source
                               codex-ide-claude-payloads--skill-scopes))
                   source)
               (alist-get 'path detail) (alist-get 'pluginId detail))))
      (dolist (command commands)
        (let ((name (alist-get 'name command)))
          (unless (or (gethash name listed)
                      (eq (alist-get 'builtin command) t))
            (add name command
                 (codex-ide-claude-payloads--command-scope command) nil
                 (gethash (car (split-string name ":")) plugins))))))
    (list :skills (nreverse skills) :errors nil)))

(defun codex-ide-claude-payloads--plugin-source (source)
  "Return where a plugin with Claude's SOURCE comes from, to show the user."
  (if (stringp source)
      source
    (or (alist-get 'url source) (alist-get 'repo source)
        (alist-get 'package source) (alist-get 'path source))))

(defun codex-ide-claude-payloads--plugin (plugin installed)
  "Convert Claude's PLUGIN, which is INSTALLED or only available."
  (let* ((id (or (alist-get 'id plugin) (alist-get 'pluginId plugin)))
         (at (string-match "@[^@]*\\'" id))
         (market (if at (substring id (1+ at)) ""))
         (version (alist-get 'version plugin))
         (version (and (not (equal version "unknown")) version)))
    (list :id id
          :name (substring id 0 at)
          :display-name (alist-get 'displayName plugin)
          :description (or (alist-get 'description plugin)
                           (alist-get 'summary plugin))
          :version version
          :local-version (and installed version)
          :installed installed
          :enabled (and installed (eq (alist-get 'enabled plugin) t))
          :available t
          :source-label (codex-ide-claude-payloads--plugin-source
                         (alist-get 'source plugin))
          :category (alist-get 'category plugin)
          :marketplace (list :name market :display-name market)
          :scope (alist-get 'scope plugin)
          :built-in (equal market "builtin"))))

(defun codex-ide-claude-payloads-plugins (installed available)
  "Return the listing of Claude's INSTALLED and AVAILABLE plugins."
  (list :plugins
        (nconc (mapcar (lambda (plugin)
                         (codex-ide-claude-payloads--plugin plugin t))
                       installed)
               (mapcar (lambda (plugin)
                         (codex-ide-claude-payloads--plugin plugin nil))
                       available))
        :errors nil))

(defun codex-ide-claude-payloads-plugin-detail (plugin text)
  "Return the detail of PLUGIN, a converted one.
TEXT is what `claude plugin details' prints, or nil.  Claude prints it for
people only, so what is not understood is left out."
  (cl-flet ((names (label)
              (when (and text
                         (string-match
                          (format "^ +%s ([0-9]+) +\\(.*\\)$"
                                  (regexp-quote label))
                          text))
                (split-string
                 ;; A note can follow the names.
                 (replace-regexp-in-string "  (.*" "" (match-string 1 text))
                 ", *" t " +"))))
    (list :summary plugin
          :marketplace-name (plist-get (plist-get plugin :marketplace) :name)
          :description (and text
                            (string-match "^ +Description: \\(.*\\)$" text)
                            (match-string 1 text))
          :skills (names "Skills")
          :agents (names "Agents")
          :mcp-servers (names "MCP servers")
          :hooks (names "Hooks"))))

(provide 'codex-ide-claude-payloads)

;;; codex-ide-claude-payloads.el ends here
