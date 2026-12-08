;;; codex-ide-session-status.el --- Current session status for codex-ide -*- lexical-binding: t; -*-

;;; Commentary:

;; Format and display the current session's status in its transcript.

;;; Code:

(require 'subr-x)
(require 'codex-ide-config)
(require 'codex-ide-core)
(require 'codex-ide-header)
(require 'codex-ide-plan)
(require 'codex-ide-protocol)
(require 'codex-ide-websocket)

(declare-function codex-ide-transcript-append-status-block
                  "codex-ide-transcript" (buffer heading details))

(defun codex-ide-session-status--value (value)
  "Return VALUE as a displayable status string."
  (if (and value (not (equal value "")))
      (format "%s" value)
    "unknown"))

(defun codex-ide-session-status--token-lines (usage)
  "Return detailed token status lines from USAGE."
  (let* ((last (or (alist-get 'last usage) (alist-get 'total usage)))
         (total (alist-get 'total usage))
         (window (alist-get 'modelContextWindow usage))
         (context-tokens (alist-get 'totalTokens last))
         (total-tokens (alist-get 'totalTokens total)))
    (list
     (format "Context: %s"
             (if (and (numberp context-tokens) (numberp window))
                 (format "%s / %s tokens (%.1f%%)"
                         context-tokens window
                         (if (> window 0)
                             (* 100.0 (/ (float context-tokens) window))
                           0.0))
               "unavailable"))
     (format "Total tokens: %s"
             (codex-ide-session-status--value total-tokens)))))

(defun codex-ide-session-status--details (session)
  "Return display lines for SESSION's current status."
  (let* ((process (codex-ide-session-process session))
         (model (or (codex-ide-config-effective-value 'model session)
                    (codex-ide--server-model-name session)))
         (usage (codex-ide--session-metadata-get session :token-usage))
         (quota (codex-ide--format-rate-limit-summary
                 (codex-ide--session-metadata-get session :rate-limits))))
    (append
     (list
      (format "State: %s" (codex-ide-session-status--value
                           (codex-ide-session-status session)))
      (format "Process: %s" (if (process-live-p process) "running" "stopped"))
      (format "Directory: %s" (codex-ide-session-directory session))
      (format "Thread: %s" (codex-ide-session-status--value
                            (codex-ide-session-thread-id session)))
      (format "Turn: %s" (codex-ide-session-status--value
                          (codex-ide-session-current-turn-id session)))
      (format "Transport: %s"
              (cond ((null process) "unknown")
                    ((codex-ide-websocket-p process) "daemon")
                    (t "stdio")))
      (format "Model: %s" (codex-ide-session-status--value model))
      (format "Reasoning: %s"
              (codex-ide-config-effective-reasoning-effort session))
      (format "Collaboration mode: %s" (codex-ide-plan-mode session))
      (format "Fast mode: %s"
              (codex-ide-config-effective-value 'fast session))
      (format "Approval: %s"
              (codex-ide-config-effective-value 'approval-policy session))
      (format "Approvals reviewer: %s"
              (codex-ide-config-effective-value 'approvals-reviewer session))
      (format "Sandbox: %s"
              (codex-ide-config-effective-value 'sandbox-mode session)))
     (codex-ide-session-status--token-lines usage)
     (list (or quota "Quota: unavailable")))))

;;;###autoload
(defun codex-ide-show-session-status ()
  "Show detailed status for the current Codex session."
  (interactive)
  (let ((session (or (and (boundp 'codex-ide--session) codex-ide--session)
                     (codex-ide--get-default-session-for-current-buffer))))
    (unless session
      (user-error "No Codex session available"))
    (codex-ide-transcript-append-status-block
     (codex-ide-session-buffer session)
     "Session status"
     (codex-ide-session-status--details session))))

(provide 'codex-ide-session-status)

;;; codex-ide-session-status.el ends here
