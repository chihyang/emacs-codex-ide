;;; codex-ide-protocol-events.el --- Codex notifications as session events -*- lexical-binding: t; -*-

;;; Commentary:

;; Translate notifications from Codex's app server into backend-neutral
;; session events, so the transcript reacts to events rather than to Codex's
;; method names.  Translation is pure: it reads a notification and returns
;; data, and never touches sessions or buffers.
;;
;; An event is (EVENT . DATA), where EVENT is a symbol and DATA a plist:
;;
;;   thread-started             :new-thread-id
;;   thread-deleted             (none)
;;   thread-name-updated        (none)
;;   thread-settings-updated    (none)
;;   thread-status-changed      :status, normalized, or nil when unknown
;;   token-usage-updated        :token-usage
;;   rate-limits-updated        :rate-limits
;;   skills-changed             (none)
;;   turn-started               :turn-id
;;   item-started               :item
;;   item-completed             :item
;;   message-delta              :item-id :delta
;;   command-output-delta       :item-id :delta
;;   file-change-output-delta   :item-id :delta
;;   plan-delta                 (none)
;;   reasoning-summary-delta    (none)
;;   turn-completed             (none)
;;   error                      (none)
;;   elicitation-completed      :elicitation-id
;;
;; EVENT is nil for a notification the client does not handle.  Every DATA
;; also has `:method', the notification's method, for diagnostics only;
;; `:thread-id', the thread the notification names, if any; `:any-thread',
;; non-nil when the event concerns threads other than the session's own; and
;; `:params', the raw notification params, for handlers that still read
;; Codex's own payloads.  Items, token usage, and rate limits are still in
;; Codex's shape.

;;; Code:

(require 'codex-ide-core)

(defconst codex-ide-protocol-events--methods
  '(("thread/started" . thread-started)
    ("thread/deleted" . thread-deleted)
    ("thread/name/updated" . thread-name-updated)
    ("thread/settings/updated" . thread-settings-updated)
    ("thread/status/changed" . thread-status-changed)
    ("thread/tokenUsage/updated" . token-usage-updated)
    ("account/rateLimits/updated" . rate-limits-updated)
    ("skills/changed" . skills-changed)
    ("turn/started" . turn-started)
    ("item/started" . item-started)
    ("item/agentMessage/delta" . message-delta)
    ("item/commandExecution/outputDelta" . command-output-delta)
    ("item/fileChange/outputDelta" . file-change-output-delta)
    ("item/plan/delta" . plan-delta)
    ("item/reasoning/summaryTextDelta" . reasoning-summary-delta)
    ("item/completed" . item-completed)
    ("turn/completed" . turn-completed)
    ("error" . error)
    ("notifications/elicitation/complete" . elicitation-completed)
    ("mcpServer/elicitation/complete" . elicitation-completed))
  "Codex notification methods and the session events they become.")

(defun codex-ide--notification-thread-id (params)
  "Return the thread identifier carried by notification PARAMS, if any."
  (or (alist-get 'threadId params)
      (when-let* ((thread (alist-get 'thread params)))
        (or (alist-get 'id thread)
            (alist-get 'threadId thread)))
      (when-let* ((turn (alist-get 'turn params)))
        (alist-get 'threadId turn))))

(defun codex-ide-protocol-events--fields (event params)
  "Return the event-specific fields of EVENT read from PARAMS."
  (pcase event
    ('thread-started
     (list :new-thread-id (alist-get 'id (alist-get 'thread params))))
    ('thread-status-changed
     (list :status
           (codex-ide--normalize-session-status
            (or (alist-get 'status params)
                (alist-get 'status (alist-get 'thread params))))))
    ('token-usage-updated
     (list :token-usage (alist-get 'tokenUsage params)))
    ('rate-limits-updated
     (list :rate-limits (alist-get 'rateLimits params)))
    ('turn-started
     (list :turn-id (or (alist-get 'id (alist-get 'turn params))
                        (alist-get 'turnId params))))
    ((or 'item-started 'item-completed)
     (list :item (alist-get 'item params)))
    ((or 'message-delta 'command-output-delta 'file-change-output-delta)
     (list :item-id (alist-get 'itemId params)
           :delta (or (alist-get 'delta params) "")))
    ('elicitation-completed
     (list :elicitation-id (alist-get 'elicitationId params)))))

(defun codex-ide-protocol-events-translate (method params)
  "Translate the Codex notification METHOD with PARAMS into a session event.
Return (EVENT . DATA) as described in the commentary of this file."
  (let ((event (cdr (assoc method codex-ide-protocol-events--methods))))
    (cons event
          (append
           (list :method method
                 :thread-id (codex-ide--notification-thread-id params)
                 :any-thread (memq event '(thread-deleted thread-name-updated))
                 :params params)
           (codex-ide-protocol-events--fields event params)))))

(provide 'codex-ide-protocol-events)

;;; codex-ide-protocol-events.el ends here
