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

(cl-defgeneric codex-ide-permissions-apply (session level)
  "Give SESSION the permission LEVEL.
Return non-nil when a running turn goes on with the level it had."
  (codex-ide-config-apply-values (plist-get level :values)
                                 'this-session session)
  (and (codex-ide-session-current-turn-id session) t))

(defun codex-ide-permissions-label (session)
  "Return the name of SESSION's permission level."
  (or (plist-get (codex-ide-permissions-current session) :label)
      "Custom"))

(defun codex-ide-permissions--read (session)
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

(defun codex-ide-permissions-confirm-settings (changes scope session)
  "Let the user confirm the settings CHANGES if they are dangerous.
SCOPE and SESSION are as in `codex-ide-config-apply-values'.  Signal a
`user-error' when the user declines."
  (when-let* ((warning
               (seq-some
                (lambda (affected)
                  (codex-ide-permissions-settings-warning affected changes))
                (pcase scope
                  ('this-session (list session))
                  ('all-sessions (cons nil (codex-ide-config--live-sessions)))
                  (_ (list nil))))))
    (unless (yes-or-no-p (format "%s  Go on? " warning))
      (user-error "Settings unchanged"))))

;;;###autoload
(defun codex-ide-set-permissions (&optional level)
  "Choose what the agent of the current session may do without asking.
LEVEL is one of `codex-ide-permissions-levels'.  Only this session changes.
Ask for confirmation when the level comes with a warning."
  (interactive)
  (let* ((session (or (and (boundp 'codex-ide--session) codex-ide--session)
                      (codex-ide--get-default-session-for-current-buffer)
                      (user-error "No Codex session available")))
         (level (or level
                    (codex-ide-permissions--read session)
                    (user-error "No permission level chosen")))
         (label (plist-get level :label))
         (warning (plist-get level :warning)))
    (if (and warning
             (not (yes-or-no-p (format "%s  Use %s? " warning label))))
        (message "Permissions unchanged: %s"
                 (codex-ide-permissions-label session))
      (let ((later (codex-ide-permissions-apply session level)))
        (message "Permissions for this session%s: %s (%s)"
                 (if later ", from the next turn" "")
                 label
                 (plist-get level :description))))))

(provide 'codex-ide-permissions)

;;; codex-ide-permissions.el ends here
