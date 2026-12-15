;;; codex-ide-settings-tests.el --- Tests for codex-ide-settings -*- lexical-binding: t; -*-

;;; Commentary:

;; Changing settings, and leaving out those a backend does not have.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'codex-ide)
(require 'codex-ide-transient)
(require 'codex-ide-test-fixtures)

(defclass codex-ide-settings-test-session (codex-ide-session) ()
  "A session of a backend that has only a model and one permission level.")

(cl-defmethod codex-ide-config-session-variable
  ((_session codex-ide-settings-test-session) key)
  "Return the variable of KEY when it is the model."
  (and (eq key 'model) 'codex-ide-model))

(cl-defmethod codex-ide-permissions-levels
  ((_session codex-ide-settings-test-session))
  "Return the only level."
  '((:id only :label "Only" :description "The only one")))

(defmacro codex-ide-settings-test--with-session (class &rest body)
  "Run BODY in the buffer of a `session' of CLASS."
  (declare (indent 1) (debug t))
  `(codex-ide-test-with-fixture temporary-file-directory
     (with-temp-buffer
       (let ((session (make-instance ,class
                                     :buffer (current-buffer)
                                     :directory default-directory
                                     :status "idle"))
             (inhibit-message t))
         (setq-local codex-ide--session session)
         (cl-letf (((symbol-function 'codex-ide--session-for-current-buffer)
                    (lambda (&rest _) session))
                   ;; Accept the class of the other backend too.
                   ((symbol-function 'codex-ide-session-p)
                    (lambda (object) (cl-typep object 'codex-ide-session))))
           ,@body)))))

(defconst codex-ide-settings-test--commands
  '((codex-ide--set-model . model)
    (codex-ide--set-fast . fast)
    (codex-ide--set-reasoning-effort . reasoning-effort)
    (codex-ide--set-personality . personality)
    (codex-ide--set-permissions . permissions)
    (codex-ide--set-approval-policy . approval-policy)
    (codex-ide--set-approvals-reviewer . approvals-reviewer)
    (codex-ide--set-sandbox-mode . sandbox-mode))
  "The commands of the settings menu and their settings.")

(defun codex-ide-settings-test--shown ()
  "Return the settings that the menu shows now."
  (cl-loop for (command . key) in codex-ide-settings-test--commands
           when (funcall (oref (transient-suffix-object command) if))
           collect key))

(ert-deftest codex-ide-settings-menu-has-every-config-setting ()
  (let ((keys (mapcar #'cdr codex-ide-settings-test--commands)))
    (dolist (key (codex-ide-config--keys))
      (should (memq key keys)))))

(ert-deftest codex-ide-settings-menu-shows-what-the-backend-has ()
  (codex-ide-settings-test--with-session 'codex-ide-session
    (should (equal (codex-ide-settings-test--shown)
                   (mapcar #'cdr codex-ide-settings-test--commands))))
  (codex-ide-settings-test--with-session 'codex-ide-settings-test-session
    (should (equal (codex-ide-settings-test--shown) '(model permissions)))))

(ert-deftest codex-ide-settings-presets-need-all-their-settings ()
  (let ((codex-ide-config-presets '(("One" . (model "m"))
                                    ("Two" . (model "m" fast "on")))))
    (codex-ide-settings-test--with-session 'codex-ide-session
      (should (equal (mapcar #'car (codex-ide-config-available-presets session))
                     '("One" "Two"))))
    (codex-ide-settings-test--with-session 'codex-ide-settings-test-session
      (should (equal (mapcar #'car (codex-ide-config-available-presets session))
                     '("One")))
      (should (= 1 (length (codex-ide--config-menu-preset-suffix-specs)))))))

(ert-deftest codex-ide-settings-change-refuses-what-the-backend-lacks ()
  (codex-ide-settings-test--with-session 'codex-ide-settings-test-session
    (should-error (codex-ide-settings-change 'fast :value "on")
                  :type 'user-error)
    (should-not (codex-ide-config-effective-value 'fast session))
    (codex-ide-settings-change 'model :value "some-model")
    (should (equal (codex-ide-settings-value 'model session) "some-model"))))

(ert-deftest codex-ide-settings-change-clears-the-model-with-empty-input ()
  (codex-ide-settings-test--with-session 'codex-ide-session
    (let ((codex-ide-model "gpt-5.4"))
      (codex-ide-settings-change 'model :value "")
      (should-not (codex-ide-config-effective-value 'model session))
      (should (equal (codex-ide-settings-value 'model session) "default"))
      (should (equal codex-ide-model "gpt-5.4")))))

(ert-deftest codex-ide-settings-permissions-have-scopes ()
  (codex-ide-settings-test--with-session 'codex-ide-session
    (let* ((codex-ide-approval-policy "on-request")
           (codex-ide-approvals-reviewer "user")
           (codex-ide-sandbox-mode "workspace-write")
           (auto (seq-find (lambda (level) (eq (plist-get level :id) 'auto))
                           (codex-ide-permissions-levels session))))
      (codex-ide-settings-change 'permissions :value auto)
      (should (equal (codex-ide-settings-value 'permissions session) "Auto"))
      (should (equal codex-ide-approvals-reviewer "user"))
      (codex-ide-settings-change 'permissions :value auto
                                 :scope 'future-sessions)
      (should (equal codex-ide-approvals-reviewer "auto_review"))
      (should (equal (codex-ide-permissions-label nil) "Auto")))))

(provide 'codex-ide-settings-tests)

;;; codex-ide-settings-tests.el ends here
