;;; codex-ide-settings.el --- One way to change a session's settings -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; What the settings menu and the slash commands share: whether a session has
;; a setting, what its value is, and changing it.
;;
;; The UI has the whole set of settings, each with a fixed key in
;; `codex-ide-agent-config-menu'.  A backend only says which of them it has, so
;; a setting is on the same key everywhere and is left out where it means
;; nothing.  It says so with `codex-ide-config-session-variable', and with
;; `codex-ide-permissions-levels' for `permissions', the one setting that is
;; not in `codex-ide-config--descriptors'.  The choices are the backend's too.
;; What a backend has beyond the set is not shown.

;;; Code:

(require 'cl-lib)
(require 'codex-ide-core)
(require 'codex-ide-config)
(require 'codex-ide-permissions)

(defun codex-ide-settings-supported-p (key &optional session)
  "Return non-nil when SESSION's backend has the setting KEY.
A nil SESSION stands for future sessions."
  (and (if (eq key 'permissions)
           (codex-ide-permissions-levels session)
         (codex-ide-config-session-variable session key))
       t))

(defun codex-ide-settings-name (key)
  "Return the name of the setting KEY."
  (if (eq key 'permissions)
      "permissions"
    (codex-ide-config--label key)))

(defun codex-ide-settings-value (key &optional session)
  "Return SESSION's value of the setting KEY as a string to show."
  (if (eq key 'permissions)
      (codex-ide-permissions-label session)
    (let ((value (codex-ide-config-effective-value key session)))
      ;; The agent chooses when no value is set.
      (if value (codex-ide-config-format-value value) "default"))))

(cl-defun codex-ide-settings-change (key &key value (scope 'this-session)
                                         session)
  "Change the setting KEY to VALUE, and tell the user.
Read VALUE in the minibuffer when it is nil.  For `permissions' it is a level.
SCOPE is as in `codex-ide-config-apply'.  SESSION defaults to the one of the
current buffer.  A dangerous value has to be confirmed."
  (let ((session (or session (codex-ide--session-for-current-buffer))))
    (unless (codex-ide-settings-supported-p key session)
      (user-error "%s sessions have no %s setting"
                  (codex-ide--agent-name session)
                  (codex-ide-settings-name key)))
    (if (eq key 'permissions)
        (codex-ide-settings--change-permissions value scope session)
      (let* ((choice (or value (codex-ide-config-read-value key session)))
             ;; Empty input clears a setting that can be empty.
             (value (unless (equal choice "") choice)))
        (codex-ide-permissions-confirm-settings (list key value) scope session)
        (message "%s"
                 (codex-ide-config-format-apply-message
                  key value scope
                  (codex-ide-config-apply key value scope session)
                  session))))))

(defun codex-ide-settings--change-permissions (level scope session)
  "Give LEVEL, or one the user chooses, to the sessions in SCOPE.
SESSION is the current one, if any."
  (let ((level (or level
                   (codex-ide-permissions-read session)
                   (user-error "No permission level chosen"))))
    (codex-ide-permissions-confirm
     (plist-get level :warning)
     (format "Use %s?" (plist-get level :label)))
    (let ((later (codex-ide-permissions-apply session level scope)))
      (message "Permissions for %s%s: %s (%s)"
               (pcase scope
                 ('this-session "this session")
                 ('all-sessions "live and future sessions")
                 (_ "future sessions"))
               (if later ", from the next turn" "")
               (plist-get level :label)
               (plist-get level :description)))))

;;;###autoload
(defun codex-ide-set-permissions (&optional level)
  "Choose what the agent of the current session may do without asking.
LEVEL is one of `codex-ide-permissions-levels'.  Only this session changes."
  (interactive)
  (codex-ide-settings-change
   'permissions
   :value level
   :session (or (codex-ide--get-default-session-for-current-buffer)
                (user-error "No Codex session available"))))

(provide 'codex-ide-settings)

;;; codex-ide-settings.el ends here
