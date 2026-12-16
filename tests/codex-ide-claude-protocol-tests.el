;;; codex-ide-claude-protocol-tests.el --- Tests for codex-ide-claude-protocol -*- lexical-binding: t; -*-

;;; Commentary:

;; Claude sessions, with a fake process in place of `claude'.

;;; Code:

(require 'ert)
(require 'codex-ide-test-fixtures)
(require 'codex-ide)

(defvar codex-ide-claude-test--silent nil
  "Control requests that the fake Claude leaves unanswered.")

(defun codex-ide-claude-test--receive (session message)
  "Make SESSION receive MESSAGE, or each of MESSAGE when it is a vector."
  (seq-doseq (one (if (vectorp message) message (vector message)))
    (codex-ide--process-message session (json-encode one))))

(defun codex-ide-claude-test--sent (session)
  "Return the messages sent to SESSION's Claude, oldest first."
  (mapcar (lambda (line)
            (json-parse-string line :object-type 'alist :array-type 'list
                               :null-object nil :false-object :json-false))
          (codex-ide-test-process-sent-strings
           (codex-ide-session-process session))))

(defun codex-ide-claude-test--sent-controls (session)
  "Return the control requests sent to SESSION's Claude, oldest first."
  (delq nil (mapcar (lambda (message) (alist-get 'request message))
                    (codex-ide-claude-test--sent session))))

(defun codex-ide-claude-test--answer (session request)
  "Answer the control REQUEST of SESSION as Claude does."
  (let ((params (alist-get 'request request)))
    (unless (member (alist-get 'subtype params) codex-ide-claude-test--silent)
      (codex-ide-claude-test--receive
       session
       `((type . "control_response")
         (response
          . ,(if (equal (alist-get 'model params) "no-such")
                 `((subtype . "error")
                   (request_id . ,(alist-get 'request_id request))
                   (error . "Model 'no-such' not found"))
               `((subtype . "success")
                 (request_id . ,(alist-get 'request_id request))
                 (response
                  . ,(pcase (alist-get 'subtype params)
                       ("initialize"
                        '((current_permission_mode . "default")
                          (commands . [((name . "example:review")
                                        (description . "Review files")
                                        (argumentHint . "<file>"))
                                       ((name . "context") (builtin . t))
                                       ((name . "model") (builtin . t))
                                       ((name . "clear") (builtin . t))])
                          (models . [((value . "default")
                                      (displayName . "Default"))
                                     ((value . "opus")
                                      (displayName . "Opus")
                                      (supportedEffortLevels
                                       . ["low" "high"]))])))
                       ("get_settings"
                        '((applied . ((model . "claude-opus")
                                      (effort . "high")))))))))))))))

(defmacro codex-ide-claude-test-with-session (session &rest body)
  "Run BODY in the buffer of SESSION, a new Claude session."
  (declare (indent 1) (debug (symbolp body)))
  `(let ((project-dir (codex-ide-test--make-temp-project))
         (codex-ide-request-timeout 0.1)
         (codex-ide-model "gpt-test")
         (codex-ide-claude-model nil)
         (codex-ide-claude-effort nil)
         (codex-ide-claude-permission-mode nil)
         (codex-ide-claude-cli-extra-flags "")
         (codex-ide-claude-test--silent nil))
     (codex-ide-test-with-fixture project-dir
       (codex-ide-test-with-fake-processes
         (let ((send (symbol-function 'process-send-string)))
           (cl-letf (((symbol-function 'executable-find)
                      (lambda (command &rest _) command))
                     ((symbol-function 'process-send-string)
                      (lambda (process string)
                        (funcall send process string)
                        (let ((message (json-parse-string
                                        string :object-type 'alist)))
                          (when (equal (alist-get 'type message)
                                       "control_request")
                            (codex-ide-claude-test--answer
                             (codex-ide-test--process-get
                              process 'codex-session)
                             message))))))
             (let ((,session (codex-ide-claude)))
               (with-current-buffer (codex-ide-session-buffer ,session)
                 ,@body))))))))

(defun codex-ide-claude-test--init (session)
  "Make SESSION's Claude start a turn."
  (codex-ide-claude-test--receive
   session `((type . "system") (subtype . "init")
             (session_id . ,(codex-ide-session-thread-id session))
             (permissionMode . "default")
             (model . "claude-opus"))))

(defun codex-ide-claude-test--ask (session id command)
  "Make SESSION's Claude ask, as request ID, to run COMMAND."
  (codex-ide-claude-test--receive
   session `((type . "control_request") (request_id . ,id)
             (request . ((subtype . "can_use_tool") (tool_name . "Bash")
                         (tool_use_id . "t1")
                         (input . ((command . ,command))))))))

(ert-deftest codex-ide-claude-starts-a-session-of-its-own-backend ()
  (codex-ide-claude-test-with-session session
    (should (eq (codex-ide-session-backend session) 'claude))
    (should (codex-ide-session-p session))
    (should (string-prefix-p "*claude[" (buffer-name)))
    (should (codex-ide--session-buffer-p (current-buffer)))
    (should (equal (codex-ide-session-status session) "idle"))
    (let* ((spec (codex-ide-test--process-get
                  (codex-ide-session-process session) :make-process-spec))
           (command (plist-get spec :command)))
      (should (equal (car command) codex-ide-claude-cli-path))
      (should (eq (plist-get spec :filter) #'codex-ide--process-filter))
      ;; The conversation's id is ours, and nothing of Codex's is passed.
      (should (equal (cadr (member "--session-id" command))
                     (codex-ide-session-thread-id session)))
      (should-not (member "--model" command))
      (should-not (member "gpt-test" command)))))

(ert-deftest codex-ide-claude-submits-a-skill-after-emacs-context ()
  (codex-ide-claude-test-with-session session
    (let ((codex-ide-emacs-context-policy 'prompt))
      (cl-letf (((symbol-function 'codex-ide--context-payload-for-prompt)
                 (lambda () '((formatted . "[Emacs context]")
                              (summary . "context")))))
        (codex-ide--replace-current-input session "$example:review src.el")
        (codex-ide-submit)))
    (let* ((message (car (last (codex-ide-claude-test--sent session))))
           (content (alist-get 'content (alist-get 'message message))))
      (should (equal (alist-get 'type message) "user"))
      (should (equal (mapcar (lambda (block) (alist-get 'text block)) content)
                     '("[Emacs context]\n\n" "/example:review src.el"))))))

(ert-deftest codex-ide-claude-sends-a-command-after-images ()
  (codex-ide-claude-test-with-session session
    (cl-letf (((symbol-function 'codex-ide-claude--image-block)
               (lambda (_path) '((type . "image")))))
      (dolist (case '(("/context" "text" "image" "text")
                      ;; No command, so the order stays.
                      ("Hello" "text" "image")))
        (should (equal (mapcar (lambda (block) (alist-get 'type block))
                               (codex-ide-claude--input-blocks
                                `((:type text :text ,(concat "Context\n\n"
                                                             (car case))
                                         :prompt-start 9)
                                  (:type image :path "/tmp/a.png"))
                                session))
                       (cdr case)))))))

(ert-deftest codex-ide-claude-refreshes-skills-on-command-changes ()
  (codex-ide-claude-test-with-session session
    (should (equal (codex-ide-mention--skill-names session) '("example:review")))
    (codex-ide-claude-test--receive
     session '((type . "system") (subtype . "commands_changed")
               (commands . [((name . "new:skill") (argumentHint . "<topic>"))
                            ((name . "usage") (builtin . t))])))
    (should (equal (codex-ide-mention--skill-names session) '("new:skill")))
    (should (equal (car (last (codex-ide-slash-command-names session))) "usage"))
    (should-not (member "context" (codex-ide-slash-command-names session)))))

(ert-deftest codex-ide-claude-submits-native-slash-commands ()
  (codex-ide-claude-test-with-session session
    (let ((names (codex-ide-slash-command-names session)))
      (should (equal (car (last names)) "context"))
      (should (= 1 (cl-count "model" names :test #'equal)))
      (should-not (member "clear" names))
      (should-not (member "example:review" names)))
    (should (eq (codex-ide-slash-command-entry-command
                 (codex-ide-slash-command-resolve-prompt "/model" session))
                'codex-ide-slash-command-set-model))
    (codex-ide--replace-current-input session "/context")
    (codex-ide-submit)
    (let* ((message (car (last (codex-ide-claude-test--sent session))))
           (content (alist-get 'content (alist-get 'message message))))
      (should (equal (alist-get 'type message) "user"))
      (should (equal (alist-get 'text (car content)) "/context")))))

(ert-deftest codex-ide-claude-runs-what-it-reported-after-either-sign ()
  (codex-ide-claude-test-with-session session
    (dolist (case '(("/example:review a.el" . "/example:review a.el")
                    ("$context" . "/context")
                    ("$unknown x" . "$unknown x")))
      (should-not (and (string-prefix-p "/" (car case))
                       (codex-ide-slash-command-resolve-prompt
                        (car case) session)))
      (should (equal (mapcar (lambda (block) (alist-get 'text block))
                             (codex-ide-claude--input-blocks
                              `((:type text :text ,(car case))) session))
                     (list (cdr case)))))
    (dolist (prompt '("/clear" "/unknown"))
      (should-error (codex-ide-slash-command-resolve-prompt prompt session)
                    :type 'user-error))
    ;; The picker still offers skills only with `$'.
    (should-not (member "example:review"
                        (codex-ide-slash-command-names session)))))

(ert-deftest codex-ide-codex-sessions-run-only-local-slash-commands ()
  (let ((session (make-codex-ide-session)))
    (should-not (codex-ide--backend-slash-command-p session "context"))
    (should (codex-ide-slash-command-resolve-prompt "/status" session))
    (should-error (codex-ide-slash-command-resolve-prompt "/context" session)
                  :type 'user-error)))

(ert-deftest codex-ide-claude-submits-slash-commands-with-arguments ()
  (codex-ide-claude-test-with-session session
    (codex-ide--replace-current-input session "/context all of it")
    (codex-ide-submit)
    (let* ((message (car (last (codex-ide-claude-test--sent session))))
           (content (alist-get 'content (alist-get 'message message))))
      (should (equal (alist-get 'text (car (last content)))
                     "/context all of it")))))

(ert-deftest codex-ide-claude-reloads-plugins-before-a-queued-prompt ()
  (codex-ide-claude-test-with-session session
    (let ((codex-ide-claude-test--silent '("reload_plugins"))
          (end '((type . "result") (subtype . "success"))))
      (cl-labels
          ((reload-p (message)
             (equal (alist-get 'subtype (alist-get 'request message))
                    "reload_plugins"))
           (requests ()
             (seq-filter #'reload-p (codex-ide-claude-test--sent session)))
           (answer (subtype)
             (codex-ide-claude-test--receive
              session `((type . "control_response")
                        (response . ((subtype . ,subtype)
                                     (request_id
                                      . ,(alist-get 'request_id
                                                    (car (last (requests)))))
                                     (error . "busy")))))))
        (codex-ide--replace-current-input session "First")
        (codex-ide-submit)
        (codex-ide-claude-test--init session)
        (codex-ide-claude--reload-plugins-everywhere)
        (answer "error")
        (codex-ide--replace-current-input session "Second")
        (codex-ide-queue)
        (codex-ide-claude-test--receive session end)
        ;; The queued prompt makes Claude busy, so the request goes first.
        (pcase-let ((`(,reload ,prompt)
                     (last (codex-ide-claude-test--sent session) 2)))
          (should (reload-p reload))
          (should (equal (alist-get 'type prompt) "user")))
        ;; Refused once more, it is tried again, and no more once it worked.
        (answer "error")
        (codex-ide-claude-test--receive session end)
        (should (= (length (requests)) 3))
        (answer "success")
        (codex-ide-claude-test--receive session end)
        (should (= (length (requests)) 3))
        ;; A refusal that arrives after the turn's end has no other to wait for.
        (codex-ide-claude--reload-plugins session)
        (codex-ide-claude-test--receive session end)
        (should (= (length (requests)) 4))
        (answer "error")
        (should (= (length (requests)) 5))
        (answer "error")
        (should (= (length (requests)) 5))))))

(ert-deftest codex-ide-claude-command-has-the-options ()
  (let ((codex-ide-claude-model "opus")
        (codex-ide-claude-effort "high")
        (codex-ide-claude-permission-mode "plan")
        (codex-ide-claude-cli-extra-flags "--name 'a b'"))
    (let ((command (codex-ide--session-command
                    (codex-ide--make-backend-session 'claude))))
      (should (equal (cadr (member "--model" command)) "opus"))
      (should (equal (cadr (member "--effort" command)) "high"))
      (should (equal (cadr (member "--permission-mode" command)) "plan"))
      (should (equal (last command 2) '("--name" "a b"))))))

(ert-deftest codex-ide-claude-session-ids-are-uuids ()
  (should (string-match-p
           (concat "\\`[0-9a-f]\\{8\\}-[0-9a-f]\\{4\\}-4[0-9a-f]\\{3\\}-"
                   "[89ab][0-9a-f]\\{3\\}-[0-9a-f]\\{12\\}\\'")
           (codex-ide-claude--make-uuid))))

(ert-deftest codex-ide-claude-missing-cli-is-reported ()
  (cl-letf (((symbol-function 'executable-find) #'ignore))
    (should-error (codex-ide-claude) :type 'user-error)))

(ert-deftest codex-ide-claude-sends-a-prompt-and-shows-the-reply ()
  (codex-ide-claude-test-with-session session
    (codex-ide--replace-current-input session "Hello")
    (codex-ide-submit)
    (let* ((message (car (last (codex-ide-claude-test--sent session))))
           (content (alist-get 'content (alist-get 'message message))))
      (should (equal (alist-get 'type message) "user"))
      (should (string-match-p "Hello" (alist-get 'text (car content)))))
    (codex-ide-claude-test--init session)
    (should (codex-ide-session-current-turn-id session))
    (codex-ide-claude-test--receive
     session
     [((type . "assistant")
       (message . ((id . "m1") (content . [((type . "text")
                                            (text . "Hi there"))]))))
      ((type . "result") (subtype . "success") (is_error . :json-false))])
    (should-not (codex-ide-session-current-turn-id session))
    (should (equal (codex-ide-session-status session) "idle"))
    (should (string-match-p "Hi there" (buffer-string)))))

(ert-deftest codex-ide-claude-images-are-sent-as-content ()
  (let* ((directory (codex-ide-test--make-temp-project))
         (path (expand-file-name "a.PNG" directory)))
    (let ((coding-system-for-write 'no-conversion))
      (write-region (unibyte-string 137 80 78 71) nil path nil 'silent))
    (let ((source (alist-get 'source
                             (aref (codex-ide-claude--input-blocks
                                    `((:type image :path ,path)))
                                   0))))
      (should (equal (alist-get 'media_type source) "image/png"))
      (should (equal (base64-decode-string (alist-get 'data source))
                     (unibyte-string 137 80 78 71))))
    (should-error (codex-ide-claude--input-blocks
                   '((:type image :path "a.svg")))
                  :type 'user-error)))

(ert-deftest codex-ide-claude-changed-settings-are-sent-once ()
  (codex-ide-claude-test-with-session session
    (cl-flet ((turn ()
                (let ((before (length (codex-ide-claude-test--sent-controls
                                       session))))
                  (codex-ide--send-turn-start
                   session "id" '((input . ((:type text :text "x")))))
                  (seq-drop (codex-ide-claude-test--sent-controls session)
                            before))))
      (should-not (turn))
      (codex-ide-config-apply-to-session 'model "opus" session)
      (codex-ide-config-apply-to-session 'reasoning-effort "low" session)
      (codex-ide-plan-enable session)
      (should (equal (turn)
                     '(((subtype . "set_model") (model . "opus"))
                       ((subtype . "apply_flag_settings")
                        (settings . ((effortLevel . "low"))))
                       ((subtype . "set_permission_mode") (mode . "plan")))))
      (codex-ide-claude-test--receive
       session '((type . "system") (subtype . "status")
                 (permissionMode . "plan")))
      (should-not (turn))
      ;; Leaving Plan mode returns to the mode before it.
      (codex-ide-plan-disable session)
      (should (equal (turn)
                     '(((subtype . "set_permission_mode")
                        (mode . "default"))))))))

(ert-deftest codex-ide-claude-does-not-send-a-prompt-with-a-bad-model ()
  (codex-ide-claude-test-with-session session
    (codex-ide-config-apply-to-session 'model "no-such" session)
    (should (string-match-p
             "not found"
             (cadr (should-error
                    (codex-ide--send-turn-start
                     session "id" '((input . ((:type text :text "x")))))))))
    (should-not (seq-some (lambda (message)
                            (equal (alist-get 'type message) "user"))
                          (codex-ide-claude-test--sent session)))))

(ert-deftest codex-ide-claude-control-requests-time-out ()
  (codex-ide-claude-test-with-session session
    (let ((codex-ide-claude-test--silent '("interrupt"))
          (pending (hash-table-count
                    (codex-ide-session-pending-requests session))))
      (should-error (codex-ide--interrupt-turn session "turn"))
      (should (= pending (hash-table-count
                          (codex-ide-session-pending-requests session)))))))

(ert-deftest codex-ide-claude-approvals-are-answered-once ()
  (codex-ide-claude-test-with-session session
    (codex-ide-claude-test--init session)
    ;; The transcript shows requests from a timer.
    (cl-letf (((symbol-function 'codex-ide--schedule-interactive-request)
               (lambda (_session body &rest _) (funcall body))))
      (codex-ide-claude-test--ask session "r1" "make test"))
    (should (string-match-p "make test" (buffer-string)))
    (codex-ide-protocol-requests-answer session "r1" 'accept)
    (let* ((message (car (last (codex-ide-claude-test--sent session))))
           (response (alist-get 'response message)))
      (should (equal (alist-get 'type message) "control_response"))
      (should (equal (alist-get 'request_id response) "r1"))
      (should (equal (alist-get 'behavior (alist-get 'response response))
                     "allow")))
    (let ((count (length (codex-ide-claude-test--sent session))))
      (codex-ide-protocol-requests-answer session "r1" 'decline)
      (should (= count (length (codex-ide-claude-test--sent session)))))))

(ert-deftest codex-ide-claude-withdrawn-requests-are-not-answered ()
  (codex-ide-claude-test-with-session session
    (codex-ide-claude-test--init session)
    (codex-ide-claude-test--ask session "r1" "make test")
    (codex-ide-claude-test--receive
     session '((type . "control_cancel_request") (request_id . "r1")))
    (let ((count (length (codex-ide-claude-test--sent session))))
      (codex-ide-protocol-requests-answer session "r1" 'accept)
      (should (= count (length (codex-ide-claude-test--sent session)))))))

(ert-deftest codex-ide-claude-requests-that-cannot-be-shown-are-refused ()
  (codex-ide-claude-test-with-session session
    (cl-letf (((symbol-function 'codex-ide-claude-requests-read)
               (lambda (_) (error "Broken"))))
      (codex-ide-claude-test--ask session "r1" "make test"))
    (should (equal (alist-get
                    'behavior
                    (alist-get 'response
                               (alist-get 'response
                                          (car (last
                                                (codex-ide-claude-test--sent
                                                 session))))))
                   "deny"))
    (codex-ide-claude-test--receive
     session '((type . "control_request") (request_id . "r2")
               (request . ((subtype . "new_thing")))))
    (should (equal (alist-get
                    'subtype
                    (alist-get 'response
                               (car (last (codex-ide-claude-test--sent
                                           session)))))
                   "error"))))

(ert-deftest codex-ide-claude-shows-its-own-settings ()
  (codex-ide-claude-test-with-session session
    (should (equal (codex-ide--server-model-name session) "claude-opus"))
    (should-not (codex-ide-config-effective-value 'model session))
    (should (equal (codex-ide-config-effective-reasoning-effort session)
                   "high"))
    (should (equal (codex-ide--available-model-names nil session)
                   '("default" "opus")))
    (should (equal (plist-get (codex-ide--reasoning-effort-options
                               "opus" session)
                              :choices)
                   '("low" "high")))
    (should-error (codex-ide-config-apply-to-session
                   'sandbox-mode "read-only" session)
                  :type 'user-error)
    ;; Settings for all Codex sessions leave it alone.
    (let ((codex-ide-model "gpt-test"))
      (codex-ide-config-apply-to-all-sessions 'model "gpt-other"))
    (should-not (codex-ide-config-effective-value 'model session))))

(ert-deftest codex-ide-claude-sessions-never-run-codex-requests ()
  (codex-ide-claude-test-with-session session
    (let ((count (length (codex-ide-claude-test--sent session))))
      (should-error (codex-ide--read-plugin session nil nil) :type 'user-error)
      (should-error (codex-ide--request-async session "x" nil #'ignore)
                    :type 'user-error)
      (should (= count (length (codex-ide-claude-test--sent session)))))
    (should-not (codex-ide--query-session-for-thread-selection
                 default-directory))
    (let ((codex (codex-ide--create-process-session)))
      (should (eq (codex-ide-session-backend codex) 'codex))
      (should (eq (codex-ide--query-session-for-thread-selection
                   default-directory)
                  codex)))))

(ert-deftest codex-ide-claude-reset-keeps-the-backend ()
  (codex-ide-claude-test-with-session session
    (let ((buffer (current-buffer))
          (new (codex-ide-reset-current-session)))
      (should (eq (codex-ide-session-backend new) 'claude))
      (should (eq (codex-ide-session-buffer new) buffer))
      (should-not (equal (codex-ide-session-thread-id new)
                         (codex-ide-session-thread-id session))))))

(defun codex-ide-claude-test--modes-sent (session)
  "Return the permission modes set in SESSION's Claude, oldest first."
  (cl-loop for request in (codex-ide-claude-test--sent-controls session)
           when (equal (alist-get 'subtype request) "set_permission_mode")
           collect (alist-get 'mode request)))

(defun codex-ide-claude-test--level (session id)
  "Return SESSION's permission level ID."
  (seq-find (lambda (level) (equal (plist-get level :id) id))
            (codex-ide-permissions-levels session)))

(defun codex-ide-claude-test--report-mode (session mode)
  "Make SESSION's Claude report that its permission mode is MODE."
  (codex-ide-claude-test--receive
   session `((type . "system") (subtype . "status")
             (permissionMode . ,mode))))

(ert-deftest codex-ide-claude-permissions-change-at-once ()
  (codex-ide-claude-test-with-session session
    (should (equal (codex-ide-permissions-label session) "Ask"))
    (codex-ide-set-permissions (codex-ide-claude-test--level session "auto"))
    (should (equal (codex-ide-claude-test--modes-sent session) '("auto")))
    (should (equal (codex-ide-permissions-label session) "Auto"))
    (should (string-match-p "Permissions: Auto"
                            (substring-no-properties header-line-format)))
    (should-not codex-ide-claude-permission-mode)
    ;; Claude can change it too, such as when an edit is accepted.
    (codex-ide-claude-test--report-mode session "acceptEdits")
    (should (string-match-p "Permissions: Accept edits"
                            (substring-no-properties header-line-format)))))

(ert-deftest codex-ide-claude-permissions-chosen-while-planning-come-later ()
  (codex-ide-claude-test-with-session session
    (codex-ide-claude-test--report-mode session "plan")
    (codex-ide-set-permissions (codex-ide-claude-test--level session "auto"))
    (should-not (codex-ide-claude-test--modes-sent session))
    (should (codex-ide-plan-mode-p session))
    (should (equal (codex-ide-permissions-label session) "Auto"))
    ;; Claude goes back to its mode from before.
    (codex-ide-claude-test--report-mode session "default")
    (should (equal (codex-ide-claude-test--modes-sent session) '("auto")))
    (should-not (codex-ide-plan-mode-p session))
    (should (equal (codex-ide-permissions-label session) "Auto"))
    (codex-ide-claude-test--report-mode session "auto")
    (should (= 1 (length (codex-ide-claude-test--modes-sent session))))))

(ert-deftest codex-ide-claude-full-access-is-a-level-only-once-seen ()
  (codex-ide-claude-test-with-session session
    (should-not (codex-ide-claude-test--level session "bypassPermissions"))
    (codex-ide-claude-test--report-mode session "bypassPermissions")
    (should (equal (codex-ide-permissions-label session) "Full access"))
    (should (plist-get (codex-ide-permissions-current session) :warning))))

(ert-deftest codex-ide-claude-settings-for-all-leave-codex-alone ()
  (codex-ide-claude-test-with-session session
    (let ((codex-ide-approval-policy "on-request")
          (codex-ide-config-history nil))
      (codex-ide-settings-change 'model :value "opus" :scope 'all-sessions)
      (should (equal codex-ide-claude-model "opus"))
      (should (equal (codex-ide-config-effective-value 'model session) "opus"))
      (codex-ide-settings-change 'reasoning-effort :value "low"
                                 :scope 'future-sessions)
      (should (equal codex-ide-claude-effort "low"))
      (should (equal codex-ide-model "gpt-test"))
      (codex-ide-settings-change
       'permissions :value (codex-ide-claude-test--level session "default")
       :scope 'future-sessions)
      (should (equal codex-ide-claude-permission-mode "manual"))
      (should (equal codex-ide-approval-policy "on-request"))
      ;; Undoing restores Claude's defaults, not Codex's.
      (codex-ide-config-restore-last)
      (should-not codex-ide-claude-permission-mode)
      (codex-ide-config-restore-last)
      (should-not codex-ide-claude-effort)
      (codex-ide-config-restore-last)
      (should-not codex-ide-claude-model)
      (should (equal codex-ide-model "gpt-test")))))

(ert-deftest codex-ide-claude-permission-changes-can-be-undone ()
  (codex-ide-claude-test-with-session session
    (let ((codex-ide-config-history nil))
      (codex-ide-set-permissions (codex-ide-claude-test--level session "auto"))
      (should (string-match-p
               "this session  permissions=Auto (was Ask)"
               (codex-ide-config-format-history-entry
                (car codex-ide-config-history))))
      ;; Choosing the level it has changes nothing.
      (codex-ide-set-permissions (codex-ide-claude-test--level session "auto"))
      (should (= 1 (length codex-ide-config-history)))
      (codex-ide-config-restore-last)
      (should-not codex-ide-config-history)
      (should (equal (codex-ide-permissions-label session) "Ask"))
      (should (equal (car (last (codex-ide-claude-test--modes-sent session)))
                     "default"))
      ;; New sessions' permissions too.
      (codex-ide-settings-change
       'permissions :value (codex-ide-claude-test--level session "auto")
       :scope 'all-sessions)
      (should (equal codex-ide-claude-permission-mode "auto"))
      (codex-ide-config-restore-last)
      (should-not codex-ide-claude-permission-mode)
      (should (equal (codex-ide-permissions-label session) "Ask")))))

(ert-deftest codex-ide-claude-menu-records-permission-changes ()
  (codex-ide-claude-test-with-session session
    (let ((codex-ide-config-history nil)
          (codex-ide-config--history-group nil))
      (codex-ide-config-begin-history-group session)
      (codex-ide-set-permissions (codex-ide-claude-test--level session "auto"))
      (codex-ide-settings-change 'model :value "opus")
      (codex-ide-config-commit-history-group)
      (should (= 1 (length codex-ide-config-history)))
      (should (string-match-p
               "model=opus; permissions=Auto (was Ask)"
               (codex-ide-config-format-history-entry
                (car codex-ide-config-history))))
      (codex-ide-config-restore-last)
      (should (equal (codex-ide-permissions-label session) "Ask"))
      (should-not (codex-ide-config-effective-value 'model session)))))

(ert-deftest codex-ide-claude-undoing-a-setting-leaves-permissions-alone ()
  (codex-ide-claude-test-with-session session
    (let ((codex-ide-config-history nil))
      (codex-ide-claude-test--report-mode session "auto")
      (codex-ide-settings-change 'model :value "opus")
      (codex-ide-claude-test--report-mode session "default")
      (codex-ide-config-restore-last)
      (should-not (codex-ide-config-effective-value 'model session))
      (should (equal (codex-ide-permissions-label session) "Ask")))))

(ert-deftest codex-ide-claude-restoring-full-access-is-confirmed ()
  (codex-ide-claude-test-with-session session
    (let ((codex-ide-config-history nil))
      (codex-ide-claude-test--report-mode session "bypassPermissions")
      (codex-ide-set-permissions
       (codex-ide-claude-test--level session "default"))
      (cl-letf (((symbol-function 'yes-or-no-p) #'ignore))
        (should-error (codex-ide-config-restore-last) :type 'user-error))
      (should (equal (codex-ide-permissions-label session) "Ask"))
      ;; It can still be undone.
      (should (= 1 (length codex-ide-config-history))))))

(ert-deftest codex-ide-claude-settings-history-is-its-own ()
  (codex-ide-claude-test-with-session session
    (let ((codex-ide-config-history nil)
          (codex-ide-config-history-limit 2)
          (codex (codex-ide--create-process-session))
          (message-of (lambda (command)
                        (error-message-string
                         (should-error (funcall command)
                                       :type 'user-error)))))
      (codex-ide-config-apply 'model "gpt-other" 'this-session codex)
      (dolist (command '(codex-ide-config-restore-last
                         codex-ide-config-read-history-entry))
        (should (string-match-p "No Claude settings changes"
                                (funcall message-of command))))
      (should (= 1 (length codex-ide-config-history)))
      ;; Many changes of one agent do not push out the other's.
      (dolist (model '("opus" "sonnet" "haiku"))
        (codex-ide-config-apply 'model model 'this-session session))
      (should (= 3 (length codex-ide-config-history)))
      (let ((offered nil))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt candidates &rest _)
                     (setq offered (mapcar #'car candidates))
                     (car offered))))
          (codex-ide-config-read-history-entry)
          (should (= 2 (length offered)))
          (should-not (string-match-p "gpt" (string-join offered)))
          (with-current-buffer (codex-ide-session-buffer codex)
            (codex-ide-config-read-history-entry)
            (should (= 1 (length offered)))
            (codex-ide-config-restore-last)
            (should (string-match-p
                     "No Codex settings changes"
                     (funcall message-of 'codex-ide-config-restore-last))))))
      (should (equal (codex-ide-config-effective-value 'model codex)
                     "gpt-test"))
      (should (equal (codex-ide-config-effective-value 'model session)
                     "haiku")))))

(ert-deftest codex-ide-claude-has-only-its-own-settings ()
  (codex-ide-claude-test-with-session session
    (should (equal (seq-filter
                    (lambda (key) (codex-ide-settings-supported-p key session))
                    (cons 'permissions (codex-ide-config--keys)))
                   '(permissions model reasoning-effort)))
    (let ((message (cadr (should-error
                          (codex-ide-settings-change 'fast :value "on")
                          :type 'user-error))))
      (should (string-match-p "Claude sessions have no fast" message)))))

(ert-deftest codex-ide-claude-offers-the-slash-commands-it-supports ()
  (codex-ide-claude-test-with-session session
    (should (equal (seq-difference (codex-ide-slash-command-names)
                                   (codex-ide-slash-command-names session))
                   '("fast" "subagents")))
    (should (string-match-p
             "Claude sessions have no .*/subagents"
             (cadr (should-error
                    (codex-ide-slash-command-resolve-prompt "/subagents" session)
                    :type 'user-error))))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (prompt &rest _)
                 (should (equal prompt "Claude command: /"))
                 "model")))
      (codex-ide-slash-command-read session))))

(ert-deftest codex-ide-claude-messages-name-claude ()
  (codex-ide-claude-test-with-session session
    (codex-ide-claude-test--init session)
    (codex-ide--handle-session-event
     session 'error
     '(:error-info ((message . "Unauthorized") (http-status . 401))))
    (should (string-match-p "Claude authentication failed" (buffer-string)))
    (should (string-match-p "/login" (buffer-string)))
    (should-not (string-match-p "codex login" (buffer-string)))))

(ert-deftest codex-ide-claude-unreadable-messages-are-skipped ()
  (codex-ide-claude-test-with-session session
    (cl-letf (((symbol-function 'codex-ide-claude-events-translate)
               (lambda (&rest _) (error "Unknown form"))))
      (codex-ide-claude-test--receive session '((type . "new"))))
    (codex-ide-claude-test--init session)
    (should (codex-ide-session-current-turn-id session))))

(provide 'codex-ide-claude-protocol-tests)

;;; codex-ide-claude-protocol-tests.el ends here
