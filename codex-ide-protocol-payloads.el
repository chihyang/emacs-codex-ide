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

(provide 'codex-ide-protocol-payloads)

;;; codex-ide-protocol-payloads.el ends here
