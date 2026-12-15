;;; codex-ide-permissions.el --- Permission levels of a session -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; A permission level is one named answer to "what may the agent do, and who
;; approves the rest?".  It is independent of Plan mode, which is about what
;; the agent is doing.
;;
;; Each backend has its own levels, through three generic functions:
;;
;;   codex-ide-permissions-levels    the levels a session can have
;;   codex-ide-permissions-current   the level it has now
;;   codex-ide-permissions-apply     change it
;;
;; A level is a plist of:
;;
;;   :id           a symbol, which only the backend interprets
;;   :label        its name
;;   :description  what it means for this backend; the same name need not
;;                 protect equally well with another one
;;   :warning      for a dangerous level, what can go wrong.  The user has to
;;                 confirm it.  Only the backend knows which levels need this
;;
;; The default implementation is Codex's, whose levels are combinations of the
;; approval policy, the approvals reviewer, and the sandbox mode.  Those can
;; still be set one by one; a combination that is no level has no name.  Commands
;; that change settings ask `codex-ide-permissions-confirm-settings' first, so
;; a dangerous level is confirmed however it is reached.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'codex-ide-core)
(require 'codex-ide-config)

(defconst codex-ide-permissions--codex-levels
  '((:id read-only
     :label "Read-only"
     :description "Reads files; asks you before anything else"
     :values (approval-policy "on-request"
              approvals-reviewer "user"
              sandbox-mode "read-only"))
    (:id ask
     :label "Ask"
     :description "Works in the project, sandboxed; asks you to go beyond"
     :values (approval-policy "on-request"
              approvals-reviewer "user"
              sandbox-mode "workspace-write"))
    ;; As `codex --approve-for-me'.
    (:id auto
     :label "Auto"
     :description "As Ask, but a reviewer agent answers instead of you"
     :values (approval-policy "on-request"
              approvals-reviewer "auto_review"
              sandbox-mode "workspace-write"))
    (:id full-access
     :label "Full access"
     :description "No sandbox and no questions: can change anything you can"
     :warning "Codex will run any command without asking, also outside the \
project and on the network."
     :values (approval-policy "never"
              sandbox-mode "danger-full-access")))
  "Codex's permission levels.
The :values of each are the settings it stands for, as in
`codex-ide-config-presets'.")

(cl-defgeneric codex-ide-permissions-levels (_session)
  "Return the permission levels SESSION can have, the strictest first."
  codex-ide-permissions--codex-levels)

(defun codex-ide-permissions--codex-level (session &optional changes)
  "Return the level of SESSION's settings after CHANGES, a plist of settings.
When SESSION is nil, use the settings of future sessions."
  (seq-find
   (lambda (level)
     (cl-loop for (key value) on (plist-get level :values) by #'cddr
              always (equal value
                            (cond
                             ((plist-member changes key)
                              (plist-get changes key))
                             (session
                              (codex-ide-config-effective-value key session))
                             (t (codex-ide-config--default-value key))))))
   codex-ide-permissions--codex-levels))

(cl-defgeneric codex-ide-permissions-current (session)
  "Return the permission level SESSION has, or nil when it has no name."
  (codex-ide-permissions--codex-level session))

(cl-defgeneric codex-ide-permissions-settings-warning (session changes)
  "Return the warning to confirm before SESSION gets the settings CHANGES.
CHANGES is a plist as in `codex-ide-config-presets'.  Return nil when they
are harmless or SESSION has such a level already.  A nil SESSION stands for
future sessions."
  (let ((level (codex-ide-permissions--codex-level session changes)))
    (unless (eq level (codex-ide-permissions--codex-level session))
      (plist-get level :warning))))

(cl-defgeneric codex-ide-permissions-apply (session level scope)
  "Give the permission LEVEL to the sessions in SCOPE.
SESSION is the current session, or nil.  SCOPE is as in
`codex-ide-config-apply'.  Return non-nil when SESSION has a running turn,
which goes on with the level it had."
  (codex-ide-config-apply-values (plist-get level :values) scope session)
  (and session
       (not (eq scope 'future-sessions))
       (codex-ide-session-current-turn-id session)
       t))

(defun codex-ide-permissions-label (session)
  "Return the name of SESSION's permission level.
A nil SESSION stands for future sessions."
  (or (plist-get (codex-ide-permissions-current session) :label)
      "Custom"))

(defun codex-ide-permissions-read (session)
  "Read one of SESSION's permission levels in the minibuffer."
  (let* ((levels (codex-ide-permissions-levels session))
         (labels (mapcar (lambda (level) (plist-get level :label)) levels))
         (width (apply #'max (mapcar #'string-width labels)))
         (find (lambda (label)
                 (seq-find (lambda (level)
                             (equal (plist-get level :label) label))
                           levels)))
         (annotate (lambda (label)
                     (concat (make-string (- (+ width 2) (string-width label))
                                          ?\s)
                             (plist-get (funcall find label) :description))))
         (current (codex-ide-permissions-label session)))
    (funcall find
             (completing-read
              (format-prompt "Permissions" current)
              (lambda (string predicate action)
                (if (eq action 'metadata)
                    `(metadata
                      (category . codex-permission-level)
                      (display-sort-function . identity)
                      (cycle-sort-function . identity)
                      (annotation-function . ,annotate))
                  (complete-with-action action labels string predicate)))
              nil t nil nil
              (and (member current labels) current)))))

(defun codex-ide-permissions-confirm (warning question)
  "Let the user confirm QUESTION when WARNING is non-nil.
Signal a `user-error' when the user declines."
  (unless (or (null warning)
              (yes-or-no-p (format "%s  %s " warning question)))
    (user-error "Settings unchanged")))

(defun codex-ide-permissions-confirm-settings (changes scope session)
  "Let the user confirm the settings CHANGES if they are dangerous.
SCOPE and SESSION are as in `codex-ide-config-apply-values'.  Signal a
`user-error' when the user declines."
  (codex-ide-permissions-confirm
   (seq-some
    (lambda (affected)
      (codex-ide-permissions-settings-warning affected changes))
    (pcase scope
      ('this-session (list session))
      ('all-sessions (cons nil (codex-ide-config--live-sessions session)))
      (_ (list nil))))
   "Go on?"))

(defun codex-ide-permissions-confirm-snapshot (snapshot)
  "Let the user confirm restoring SNAPSHOT if it gives a dangerous level.
SNAPSHOT is from `codex-ide-config-history'.  Signal a `user-error' when the
user declines."
  (let ((globals (and (plist-get snapshot :restore-globals)
                      (plist-get snapshot :globals))))
    (codex-ide-permissions-confirm
     (or (and globals (codex-ide-permissions-settings-warning nil globals))
         (seq-some
          (lambda (entry)
            (let ((session (plist-get entry :session))
                  (overrides (plist-get entry :overrides))
                  (values nil))
              (when (and (codex-ide-session-p session)
                         (buffer-live-p (codex-ide-session-buffer session)))
                ;; All of them, since settings without an override in
                ;; SNAPSHOT go back to the default.
                (dolist (key (codex-ide-config--keys))
                  (setq values
                        (plist-put
                         values key
                         (cond
                          ((plist-member overrides key)
                           (plist-get overrides key))
                          (globals (plist-get globals key))
                          (t (codex-ide-config--default-value key
                                                              session))))))
                (codex-ide-permissions-settings-warning session values))))
          (plist-get snapshot :sessions)))
     "Go on?")))

(provide 'codex-ide-permissions)

;;; codex-ide-permissions.el ends here
