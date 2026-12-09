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
;;   ERROR:      (:name :path :message :cwd :raw), :raw being Codex's
;;               error with the cwd added, for showing as raw data.

;;; Code:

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

(provide 'codex-ide-protocol-payloads)

;;; codex-ide-protocol-payloads.el ends here
