;;; codex-ide-protocol-skills.el --- The skills each session can use -*- lexical-binding: t; -*-

;;; Commentary:

;; Keeps the list of skills that each session's agent can use, so that the UI
;; can offer them at once.  `codex-ide--backend-skills' returns the list, as
;; `codex-ide--backend-slash-commands' returns the agent's commands; when and
;; how the agent is asked for it is decided here.
;;
;; The list is requested in the background with `codex-ide--list-skills-async',
;; which each backend implements: when a session starts, when its agent or a
;; browser reports a change, and when it is read but missing or stale.  The
;; previous list stays in use until the new one arrives.

;;; Code:

(require 'seq)
(require 'codex-ide-core)
(require 'codex-ide-protocol)

(declare-function codex-ide-log-message "codex-ide-log" (session format-string &rest args))

;; Session metadata:
;;   :skills-list        the skills last received, as
;;                       `codex-ide-protocol-payloads-skills' converts them
;;   :skills-list-state  nil, `loading', `ready', `stale', or `error'
;;   :skills-list-token  identifies the latest request; older answers are dropped

(defun codex-ide--store-backend-skills (session listing)
  "Remember the skills of LISTING as those of SESSION.
LISTING is as `codex-ide-protocol-payloads-skills' returns it."
  (let ((skills (plist-get listing :skills))
        (errors (plist-get listing :errors)))
    (codex-ide--session-metadata-put session :skills-list skills)
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (codex-ide-log-message
     session
     "Skill completion cache refreshed: %d skills%s"
     (length skills)
     (if errors (format ", %d errors" (length errors)) ""))))

(defun codex-ide--refresh-backend-skills (session &optional force-reload)
  "Ask SESSION's agent for its skills in the background.
When FORCE-RELOAD is non-nil, the agent looks for them on disk again."
  (when (process-live-p (codex-ide-session-process session))
    (let ((token (list 'skills-list (float-time))))
      (codex-ide--session-metadata-put session :skills-list-token token)
      (codex-ide--session-metadata-put session :skills-list-state 'loading)
      (codex-ide-log-message
       session
       "Refreshing skill completion cache%s"
       (if force-reload " with forceReload" ""))
      (codex-ide--list-skills-async
       session
       force-reload
       (lambda (listing error)
         (when (eq (codex-ide--session-metadata-get session :skills-list-token)
                   token)
           (codex-ide--session-metadata-put session :skills-list-token nil)
           (if (not error)
               (codex-ide--store-backend-skills session listing)
             (codex-ide--session-metadata-put
              session :skills-list-state 'error)
             (codex-ide-log-message
              session
              "Skill completion cache refresh failed: %s"
              (or (codex-ide--request-error-message error)
                  (format "%S" error))))))))))

(defun codex-ide--backend-skills-changed (session)
  "Refresh the skills of SESSION, which have changed."
  (codex-ide-log-message
   session "Skills changed; refreshing skill completion cache")
  (codex-ide--session-metadata-put session :skills-list-state 'stale)
  (codex-ide--refresh-backend-skills session t))

(defun codex-ide--backend-skills-changed-everywhere ()
  "Refresh the skills of every running session that the user can prompt."
  (dolist (session codex-ide--sessions)
    (when (and (not (codex-ide-session-query-only session))
               (process-live-p (codex-ide-session-process session)))
      (codex-ide--backend-skills-changed session))))

(defun codex-ide--backend-skills (session &optional no-refresh)
  "Return the skills SESSION's agent can use, as far as it has told.
They are those switched on, as `codex-ide-protocol-payloads-skills' converts
them.  When the list is missing or stale, a new one is requested in the
background, unless NO-REFRESH is non-nil."
  (let ((state (codex-ide--session-metadata-get session :skills-list-state)))
    (when (and (not no-refresh) (memq state '(nil stale)))
      (codex-ide--refresh-backend-skills session (eq state 'stale))))
  (seq-filter (lambda (skill) (plist-get skill :enabled))
              (codex-ide--session-metadata-get session :skills-list)))

(provide 'codex-ide-protocol-skills)

;;; codex-ide-protocol-skills.el ends here
