;;; codex-ide-permissions-tests.el --- Tests for codex-ide-permissions -*- lexical-binding: t; -*-

;;; Commentary:

;; Choosing a session's permission level.

;;; Code:

(require 'ert)
(require 'codex-ide)
(require 'codex-ide-test-fixtures)

(defmacro codex-ide-permissions-test--with-session (&rest body)
  "Run BODY in the buffer of a `session' with the settings of Ask."
  (declare (indent 0) (debug t))
  `(codex-ide-test-with-fixture temporary-file-directory
     (with-temp-buffer
       (let ((session (make-codex-ide-session :buffer (current-buffer)
                                              :directory default-directory
                                              :status "idle"))
             (codex-ide-approval-policy "on-request")
             (codex-ide-approvals-reviewer "user")
             (codex-ide-sandbox-mode "workspace-write")
             (codex-ide-config-history nil))
         (setq-local codex-ide--session session)
         ,@body))))

(defun codex-ide-permissions-test--level (session id)
  "Return SESSION's permission level ID."
  (seq-find (lambda (level) (eq (plist-get level :id) id))
            (codex-ide-permissions-levels session)))

(ert-deftest codex-ide-permissions-levels-are-recognized-when-applied ()
  (codex-ide-permissions-test--with-session
    (should (equal (codex-ide-permissions-label session) "Ask"))
    ;; In both directions, so that no level leaves settings of another.
    (dolist (level (append (codex-ide-permissions-levels session)
                           (reverse (codex-ide-permissions-levels session))))
      (codex-ide-permissions-apply session level 'this-session)
      (should (eq (codex-ide-permissions-current session) level)))
    ;; Other sessions keep theirs.
    (should (equal codex-ide-sandbox-mode "workspace-write"))))

(ert-deftest codex-ide-permissions-are-sent-with-the-next-turn ()
  (codex-ide-permissions-test--with-session
    (codex-ide-permissions-apply
     session (codex-ide-permissions-test--level session 'auto) 'this-session)
    (should (equal (codex-ide-config-effective-value 'approvals-reviewer
                                                     session)
                   "auto_review"))
    (codex-ide-permissions-apply
     session (codex-ide-permissions-test--level session 'full-access) 'this-session)
    (should (equal (alist-get 'type
                              (codex-ide--turn-start-sandbox-policy session))
                   "dangerFullAccess"))))

(ert-deftest codex-ide-permissions-other-combinations-are-custom ()
  (codex-ide-permissions-test--with-session
    (codex-ide-config-apply 'approval-policy "untrusted" 'this-session session)
    (should-not (codex-ide-permissions-current session))
    (should (equal (codex-ide-permissions-label session) "Custom"))))

(ert-deftest codex-ide-permissions-change-is-one-history-entry ()
  (codex-ide-permissions-test--with-session
    (codex-ide-permissions-apply
     session (codex-ide-permissions-test--level session 'full-access) 'this-session)
    (should (= (length codex-ide-config-history) 1))
    (codex-ide-config-restore-last)
    (should (equal (codex-ide-permissions-label session) "Ask"))))

(ert-deftest codex-ide-set-permissions-reads-a-described-level ()
  (codex-ide-permissions-test--with-session
    (let (default said)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt table &rest args)
                   (setq default (nth 4 args))
                   (should (equal (all-completions "" table)
                                  '("Read-only" "Ask" "Auto" "Full access")))
                   (let ((annotate (alist-get 'annotation-function
                                              (cdr (funcall table "" nil
                                                            'metadata)))))
                     (should (string-match-p "reviewer"
                                             (funcall annotate "Auto"))))
                   "Auto"))
                ((symbol-function 'message)
                 (lambda (format &rest args)
                   (setq said (apply #'format format args)))))
        (call-interactively #'codex-ide-set-permissions)
        (should (equal default "Ask"))
        (should (string-prefix-p "Permissions for this session: Auto" said))
        (should (string-match-p "Permissions: Auto"
                                (substring-no-properties header-line-format)))
        (setf (codex-ide-session-current-turn-id session) "turn-1")
        (call-interactively #'codex-ide-set-permissions)
        (should (string-match-p "from the next turn" said))))))

(ert-deftest codex-ide-set-permissions-confirms-levels-with-a-warning ()
  (codex-ide-permissions-test--with-session
    (let (asked answer)
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (prompt) (push prompt asked) answer)))
        ;; Whatever the level is: only its warning counts.
        (let ((level (append '(:warning "It bites.")
                             (codex-ide-permissions-test--level
                              session 'auto))))
          (should-error (codex-ide-set-permissions level) :type 'user-error)
          (should (string-match-p "It bites\\..*Auto" (car asked)))
          (should (equal (codex-ide-permissions-label session) "Ask"))
          (setq answer t)
          (codex-ide-set-permissions level)
          (should (equal (codex-ide-permissions-label session) "Auto")))
        (setq asked nil)
        (codex-ide-set-permissions
         (codex-ide-permissions-test--level session 'read-only))
        (should-not asked)
        (codex-ide-set-permissions
         (codex-ide-permissions-test--level session 'full-access))
        (should asked)))))

(ert-deftest codex-ide-permissions-dangerous-settings-are-confirmed ()
  (codex-ide-permissions-test--with-session
    (let ((asked 0) answer
          (codex-ide--sessions (list session))
          (danger (assoc "Danger" codex-ide-config-presets)))
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (_prompt) (cl-incf asked) answer)))
        (dolist (codex-ide-agent-config-menu-scope
                 '(this-session all-sessions future-sessions))
          (setq asked 0 answer nil)
          (should-error (codex-ide--config-menu-apply-preset danger)
                        :type 'user-error)
          (should (= asked 1))
          (should (equal codex-ide-sandbox-mode "workspace-write"))
          (should (equal (codex-ide-permissions-label session) "Ask")))
        (setq asked 0 answer t)
        (let ((codex-ide-agent-config-menu-scope 'this-session))
          ;; One by one: only the step that makes it dangerous is confirmed.
          (codex-ide-settings-change 'approval-policy :value "never")
          (should (= asked 0))
          (codex-ide-settings-change 'sandbox-mode :value "danger-full-access")
          (should (= asked 1))
          (should (equal (codex-ide-permissions-label session) "Full access"))
          ;; Other changes to a session that is there already are not.
          (codex-ide-settings-change 'fast :value "on")
          (should (= asked 1)))))))

;; Undoing goes back to Full access in three ways: as the session's own
;; setting, as the default it follows, and as the default of new sessions.
(ert-deftest codex-ide-permissions-restoring-full-access-is-confirmed ()
  (dolist (way '(own default new))
    (codex-ide-permissions-test--with-session
      (let* ((asked 0) answer
             (codex-ide--sessions (list session))
             (full (codex-ide-permissions-test--level session 'full-access))
             (ask (codex-ide-permissions-test--level session 'ask))
             (scope (if (eq way 'new) 'future-sessions 'this-session)))
        (pcase way
          ('own (codex-ide-permissions-apply session full 'this-session))
          (_ (codex-ide-permissions-apply session full 'future-sessions)))
        (codex-ide-permissions-apply session ask scope)
        (cl-letf (((symbol-function 'yes-or-no-p)
                   (lambda (_prompt) (cl-incf asked) answer)))
          (should-error (codex-ide-config-restore-last) :type 'user-error)
          (should (= asked 1))
          (should (equal (codex-ide-permissions-label
                          (unless (eq way 'new) session))
                         "Ask"))
          (should (= (length codex-ide-config-history) 2))
          (should-error (codex-ide-config-restore-history-entry
                         (car codex-ide-config-history))
                        :type 'user-error)
          (setq answer t)
          (codex-ide-config-restore-last)
          (should (equal (codex-ide-permissions-label
                          (unless (eq way 'new) session))
                         "Full access"))
          ;; Going back to a harmless level is not asked about.
          (setq asked 0)
          (codex-ide-config-restore-last)
          (should (= asked 0))
          (should (equal (codex-ide-permissions-label session) "Ask"))
          (should-not codex-ide-config-history))))))

(provide 'codex-ide-permissions-tests)

;;; codex-ide-permissions-tests.el ends here
