;;; codex-ide-protocol-payloads.el --- Convert Codex payloads for the UI -*- lexical-binding: t; -*-

;;; Commentary:

;; Converters from Codex's payloads to the plain data views read, so
;; views never read a Codex field.  (Items and threads are the exception:
;; codex-ide adopts their schemas as its own models; see codex-ide-items.el
;; and codex-ide-threads.el.)
;;
;; Token usage:  (:context-tokens N :total-tokens N :context-window N)
;;   The context is the last request's tokens, or the total's when Codex
;;   reports no last request.
;; Rate limits:  (:primary WINDOW :secondary WINDOW :plan-type STRING
;;               :reached-type STRING)
;;   WINDOW:     (:used-percent N :window-minutes N :resets-at SECONDS),
;;               or nil when Codex reports no such window.
;; Skills:       (:skills SKILLS :errors ERRORS), from a skills listing.
;;   SKILL:      (:name :enabled :short-description :description
;;               :display-name :default-prompt :path :scope :plugin-id
;;               :tools :cwd), :cwd being the directory skills were
;;               listed for, :tools a list of (:value :type :description
;;               :transport :command :url).
;;               Other backends may omit :path and supply :reference
;;               (an opaque value) and :argument-hint for completion.
;;   ERROR:      (:name :path :message :cwd :raw), :raw being Codex's
;;               error with the cwd added, for showing as raw data.
;; Plugins:      (:plugins PLUGINS :errors ERRORS), from a plugin listing.
;;   PLUGIN:     (:id :name :display-name :short-description
;;               :long-description :description :version :local-version
;;               :installed :enabled :available :remote-id :source-label
;;               :category :developer :website :marketplace :scope
;;               :built-in), :available being nil when an admin or install
;;               policy forbids it, :marketplace being (:name :path
;;               :display-name).  The last two are nil for Codex: where the
;;               plugin is installed, and whether it cannot be removed.
;;   ERROR:      (:path :message :text), :text being the message, or the
;;               error printed when it has none.
;; Plugin detail: (:summary PLUGIN :marketplace-name :description :skills
;;               :apps :agents :mcp-servers :hooks), the last five being
;;               lists of display strings; Codex has no :agents.
;; Collaboration modes: a list of presets, each (:name :mode :model
;;               :reasoning-effort), :mode being `plan', `default', or nil
;;               when Codex leaves it out.
;; Collaboration mode: the mode a payload reports, `plan' or `default'.
;; Plan reasoning effort: the configured effort for Plan turns, or nil.

;;; Code:

(require 'seq)
(require 'subr-x)

(defun codex-ide-protocol-payloads-token-usage (token-usage)
  "Convert Codex's TOKEN-USAGE, or return nil when there is none."
  (when token-usage
    (let ((total (alist-get 'total token-usage)))
      (list :context-tokens
            (alist-get 'totalTokens (or (alist-get 'last token-usage) total))
            :total-tokens (alist-get 'totalTokens total)
            :context-window (alist-get 'modelContextWindow token-usage)))))

(defun codex-ide-protocol-payloads--rate-limit-window (window)
  "Convert Codex's rate limit WINDOW, or return nil when there is none."
  (when window
    (list :used-percent (alist-get 'usedPercent window)
          :window-minutes (alist-get 'windowDurationMins window)
          :resets-at (alist-get 'resetsAt window))))

(defun codex-ide-protocol-payloads-rate-limits (rate-limits)
  "Convert Codex's RATE-LIMITS, or return nil when there are none."
  (when rate-limits
    (list :primary (codex-ide-protocol-payloads--rate-limit-window
                    (alist-get 'primary rate-limits))
          :secondary (codex-ide-protocol-payloads--rate-limit-window
                      (alist-get 'secondary rate-limits))
          :plan-type (alist-get 'planType rate-limits)
          :reached-type (alist-get 'rateLimitReachedType rate-limits))))

(defun codex-ide-protocol-payloads--list (value)
  "Return the JSON array VALUE as a list."
  (cond
   ((vectorp value) (append value nil))
   ((proper-list-p value) value)
   (t nil)))

(defun codex-ide-protocol-payloads--skill-tool (tool)
  "Convert Codex's skill dependency TOOL."
  (list :value (alist-get 'value tool)
        :type (alist-get 'type tool)
        :description (alist-get 'description tool)
        :transport (alist-get 'transport tool)
        :command (alist-get 'command tool)
        :url (alist-get 'url tool)))

(defun codex-ide-protocol-payloads-skill (skill cwd)
  "Convert Codex's SKILL, listed for CWD."
  (let ((interface (alist-get 'interface skill))
        (dependencies (alist-get 'dependencies skill)))
    (list :name (alist-get 'name skill)
          :enabled (not (memq (alist-get 'enabled skill) '(nil :json-false)))
          :short-description (or (and (listp interface)
                                      (alist-get 'shortDescription interface))
                                 (alist-get 'shortDescription skill))
          :description (alist-get 'description skill)
          :display-name (and (listp interface)
                             (alist-get 'displayName interface))
          :default-prompt (and (listp interface)
                               (alist-get 'defaultPrompt interface))
          :path (alist-get 'path skill)
          :scope (alist-get 'scope skill)
          :plugin-id (alist-get 'pluginId skill)
          :tools (and dependencies
                      (mapcar #'codex-ide-protocol-payloads--skill-tool
                              (codex-ide-protocol-payloads--list
                               (alist-get 'tools dependencies))))
          :cwd cwd)))

(defun codex-ide-protocol-payloads--skill-error (error cwd)
  "Convert Codex's skill discovery ERROR, found listing CWD."
  (list :name (alist-get 'name error)
        :path (alist-get 'path error)
        :message (alist-get 'message error)
        :cwd cwd
        :raw (append (copy-tree error) `((codex-ide-cwd . ,cwd)))))

(defun codex-ide-protocol-payloads-skills (response)
  "Convert Codex's skills listing RESPONSE.
Skills without a name are left out."
  (let (skills errors)
    (dolist (entry (codex-ide-protocol-payloads--list
                    (alist-get 'data response)))
      (let ((cwd (alist-get 'cwd entry)))
        (dolist (skill (codex-ide-protocol-payloads--list
                        (alist-get 'skills entry)))
          (when (and (stringp (alist-get 'name skill))
                     (not (string-empty-p (alist-get 'name skill))))
            (push (codex-ide-protocol-payloads-skill skill cwd) skills)))
        (dolist (error (codex-ide-protocol-payloads--list
                        (alist-get 'errors entry)))
          (push (codex-ide-protocol-payloads--skill-error error cwd)
                errors))))
    (list :skills (nreverse skills) :errors (nreverse errors))))

(defun codex-ide-protocol-payloads--true-p (value)
  "Return non-nil when JSON VALUE represents true."
  (not (memq value '(nil :json-false))))

(defun codex-ide-protocol-payloads--source-label (source)
  "Return a readable label for a plugin SOURCE object, such as \"remote\".
Fields other than the source type, such as a path or URL, follow it."
  ;; Every plugin in a catalog of tens of thousands gets a label, so this
  ;; avoids generic sequence functions and formats only non-strings.
  (if-let* (((listp source))
            (type (alist-get 'type source)))
      (let ((parts nil))
        (dolist (field source)
          (unless (eq (car field) 'type)
            (let ((value (cdr field)))
              (push (if (stringp value) value (format "%s" value)) parts))))
        (mapconcat #'identity
                   (cons (if (stringp type) type (format "%s" type))
                         (nreverse parts))
                   " "))
    source))

(defun codex-ide-protocol-payloads--marketplace (marketplace)
  "Convert Codex's plugin MARKETPLACE metadata."
  (let ((interface (alist-get 'interface marketplace)))
    (list :name (alist-get 'name marketplace)
          :path (alist-get 'path marketplace)
          :display-name (or (and (listp interface)
                                 (alist-get 'displayName interface))
                            (alist-get 'name marketplace)
                            ""))))

(defun codex-ide-protocol-payloads-plugin (plugin &optional marketplace)
  "Convert Codex's PLUGIN, listed in Codex's MARKETPLACE when known."
  (codex-ide-protocol-payloads--plugin
   plugin (and marketplace
               (codex-ide-protocol-payloads--marketplace marketplace))))

(defun codex-ide-protocol-payloads--plugin (plugin marketplace)
  "Convert Codex's PLUGIN, listed in the converted MARKETPLACE.
Plugins of one marketplace share its converted MARKETPLACE, which only
reads the marketplace's own fields: copying a marketplace copies all its
plugins, and a catalog lists tens of thousands of them."
  (let ((interface (let ((value (alist-get 'interface plugin)))
                     (and (listp value) value))))
    (list :id (alist-get 'id plugin)
          :name (alist-get 'name plugin)
          :display-name (alist-get 'displayName interface)
          :short-description (alist-get 'shortDescription interface)
          :long-description (alist-get 'longDescription interface)
          :description (alist-get 'description plugin)
          :version (alist-get 'version plugin)
          :local-version (alist-get 'localVersion plugin)
          :installed (codex-ide-protocol-payloads--true-p
                      (alist-get 'installed plugin))
          :enabled (codex-ide-protocol-payloads--true-p
                    (alist-get 'enabled plugin))
          :available (and (not (equal (alist-get 'availability plugin)
                                      "DISABLED_BY_ADMIN"))
                          (not (equal (alist-get 'installPolicy plugin)
                                      "NOT_AVAILABLE")))
          :remote-id (alist-get 'remotePluginId plugin)
          :source-label (codex-ide-protocol-payloads--source-label
                         (alist-get 'source plugin))
          :category (alist-get 'category interface)
          :developer (alist-get 'developerName interface)
          :website (alist-get 'websiteUrl interface)
          :marketplace marketplace)))

(defun codex-ide-protocol-payloads-plugins (response)
  "Convert Codex's plugin listing RESPONSE."
  (let (plugins errors)
    (dolist (marketplace (codex-ide-protocol-payloads--list
                          (alist-get 'marketplaces response)))
      (let ((converted (codex-ide-protocol-payloads--marketplace marketplace)))
        (dolist (plugin (codex-ide-protocol-payloads--list
                         (alist-get 'plugins marketplace)))
          (push (codex-ide-protocol-payloads--plugin plugin converted)
                plugins))))
    (dolist (error (codex-ide-protocol-payloads--list
                    (alist-get 'marketplaceLoadErrors response)))
      (push (list :path (alist-get 'marketplacePath error)
                  :message (alist-get 'message error)
                  :text (or (alist-get 'message error) (format "%S" error)))
            errors))
    (list :plugins (nreverse plugins) :errors (nreverse errors))))

(defun codex-ide-protocol-payloads--names (values key)
  "Return display strings for VALUES, naming structured ones by KEY."
  (mapcar (lambda (item)
            (format "%s" (if (listp item)
                             (or (alist-get key item) item)
                           item)))
          (codex-ide-protocol-payloads--list values)))

(defun codex-ide-protocol-payloads-plugin-detail (response)
  "Convert Codex's plugin detail RESPONSE, or return nil without one."
  (when-let* ((detail (and response
                           (or (alist-get 'plugin response) response))))
    (list :summary (when-let* ((summary (alist-get 'summary detail)))
                     (codex-ide-protocol-payloads-plugin summary))
          :marketplace-name (alist-get 'marketplaceName detail)
          :description (alist-get 'description detail)
          :skills (codex-ide-protocol-payloads--names
                   (alist-get 'skills detail) 'name)
          :apps (codex-ide-protocol-payloads--names
                 (alist-get 'apps detail) 'name)
          :mcp-servers (codex-ide-protocol-payloads--names
                        (alist-get 'mcpServers detail) 'name)
          :hooks (codex-ide-protocol-payloads--names
                  (alist-get 'hooks detail) 'key))))

(defun codex-ide-protocol-payloads--nonempty-string (value)
  "Return VALUE when it is a non-empty string, else nil."
  (and (stringp value) (not (string-empty-p value)) value))

(defun codex-ide-protocol-payloads--mode (mode)
  "Return Codex's collaboration MODE name as `plan' or `default', or nil."
  (pcase (and (stringp mode) (downcase mode))
    ("plan" 'plan)
    ("default" 'default)))

(defun codex-ide-protocol-payloads-collaboration-modes (presets)
  "Convert Codex's collaboration mode PRESETS, leaving out unnamed ones."
  (delq nil
        (mapcar
         (lambda (preset)
           (when-let* (((listp preset))
                       (name (codex-ide-protocol-payloads--nonempty-string
                              (alist-get 'name preset))))
             (list :name name
                   :mode (codex-ide-protocol-payloads--mode
                          (alist-get 'mode preset))
                   :model (codex-ide-protocol-payloads--nonempty-string
                           (alist-get 'model preset))
                   :reasoning-effort
                   (codex-ide-protocol-payloads--nonempty-string
                    (alist-get 'reasoning_effort preset)))))
         (codex-ide-protocol-payloads--list presets))))

(defun codex-ide-protocol-payloads-collaboration-mode (payload)
  "Return the collaboration mode PAYLOAD reports, or nil.
PAYLOAD may carry it directly, in its thread settings, or in its thread."
  (let* ((field (lambda (alist key) (and (listp alist) (alist-get key alist))))
         (collaboration-mode
          (or (funcall field payload 'collaborationMode)
              (funcall field (funcall field payload 'threadSettings)
                       'collaborationMode)
              (funcall field (funcall field payload 'thread)
                       'collaborationMode))))
    (codex-ide-protocol-payloads--mode
     (funcall field collaboration-mode 'mode))))

(defun codex-ide-protocol-payloads-plan-reasoning-effort (config)
  "Return the Plan reasoning effort in Codex's CONFIG response, or nil."
  (let ((config (and (listp config) (alist-get 'config config))))
    (codex-ide-protocol-payloads--nonempty-string
     (and (listp config) (alist-get 'plan_mode_reasoning_effort config)))))

(provide 'codex-ide-protocol-payloads)

;;; codex-ide-protocol-payloads.el ends here
