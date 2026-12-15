;;; codex-ide-claude-payloads.el --- Claude's payloads as plain plists -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Converts what Claude Code reports about usage, limits, and models into
;; the plists documented in codex-ide-protocol-payloads.el, which the UI
;; reads whichever backend they come from.  It depends on no other
;; codex-ide file.
;;
;; Models:  a list of (:name :display-name :description :efforts), :efforts
;;          being the effort levels the model accepts, or nil.

;;; Code:

(require 'cl-lib)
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

(provide 'codex-ide-claude-payloads)

;;; codex-ide-claude-payloads.el ends here
