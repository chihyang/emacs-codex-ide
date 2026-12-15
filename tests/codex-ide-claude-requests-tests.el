;;; codex-ide-claude-requests-tests.el --- Tests for Claude's permission requests -*- lexical-binding: t; -*-

;;; Commentary:

;; Reading Claude's permission requests and answering them.

;;; Code:

(require 'ert)
(require 'json)
(require 'codex-ide-claude-requests)

(defun codex-ide-claude-requests-tests--params (tool input &rest suggestions)
  "Return the params of a request to use TOOL with INPUT and SUGGESTIONS."
  `((subtype . "can_use_tool") (tool_name . ,tool) (tool_use_id . "t1")
    (input . ,input) (permission_suggestions . ,suggestions)))

(defconst codex-ide-claude-requests-tests--rule
  '((type . "addRules") (behavior . "allow") (destination . "localSettings")
    (rules . (((toolName . "WebFetch") (ruleContent . "domain:example.com")))))
  "A rule as Claude suggests it.")

(defun codex-ide-claude-requests-tests--permissions (params value)
  "Return the permission updates made by answering PARAMS with VALUE."
  (let ((response (codex-ide-claude-requests-response params value)))
    (should (equal (alist-get 'behavior response) "allow"))
    (append (alist-get 'updatedPermissions response) nil)))

(ert-deftest codex-ide-claude-requests-command ()
  (let* ((params (append '((description . "Build it"))
                         (codex-ide-claude-requests-tests--params
                          "Bash" '((command . "make")))))
         (request (codex-ide-claude-requests-read params)))
    (should (eq (codex-ide-claude-requests-kind params) 'command))
    (should (equal (plist-get request :command) "make"))
    (should (equal (plist-get request :reason) "Build it"))
    (should-not (plist-get request :amendment))))

(ert-deftest codex-ide-claude-requests-other-tools-show-what-they-work-on ()
  (let ((command (lambda (tool input)
                   (plist-get (codex-ide-claude-requests-read
                               (codex-ide-claude-requests-tests--params
                                tool input))
                              :command))))
    (should (equal (funcall command "WebFetch"
                            '((url . "https://example.com") (prompt . "p")))
                   "WebFetch https://example.com"))
    (should (equal (funcall command "mcp__s__t" '((n . 1)))
                   "mcp__s__t {\"n\":1}"))
    (should (equal (funcall command "NoInput" nil) "NoInput"))))

(ert-deftest codex-ide-claude-requests-file-change-shows-its-diff ()
  (let* ((params (codex-ide-claude-requests-tests--params
                  "Edit" '((file_path . "/p/a") (old_string . "x")
                           (new_string . "y"))))
         (request (codex-ide-claude-requests-read params))
         (change (car (alist-get 'changes
                                 (car (plist-get request
                                                 :file-change-items))))))
    (should (eq (codex-ide-claude-requests-kind params) 'file-change))
    (should (equal (plist-get request :item-id) "t1"))
    (should (equal (alist-get 'diff change) "@@\n-x\n+y"))))

(ert-deftest codex-ide-claude-requests-accept-allows-only-this-call ()
  (should-not (codex-ide-claude-requests-tests--permissions
               (codex-ide-claude-requests-tests--params
                "WebFetch" '((url . "https://example.com"))
                codex-ide-claude-requests-tests--rule)
               'accept)))

(ert-deftest codex-ide-claude-requests-session-command-allows-only-itself ()
  (let* ((params (codex-ide-claude-requests-tests--params
                  "Bash" '((command . "touch a"))
                  '((type . "setMode") (mode . "acceptEdits")
                    (destination . "session"))
                  '((type . "addDirectories") (directories . ("/tmp"))
                    (destination . "session"))))
         (updates (codex-ide-claude-requests-tests--permissions
                   params 'accept-for-session)))
    (should (= (length updates) 1))
    (should (equal (alist-get 'destination (car updates)) "session"))
    (should (equal (append (alist-get 'rules (car updates)) nil)
                   '(((toolName . "Bash") (ruleContent . "touch a")))))))

(ert-deftest codex-ide-claude-requests-session-wildcard-is-not-a-rule ()
  ;; As a rule, this would allow removing anything.
  (should-not (codex-ide-claude-requests-tests--permissions
               (codex-ide-claude-requests-tests--params
                "Bash" '((command . "rm *")))
               'accept-for-session)))

(ert-deftest codex-ide-claude-requests-session-for-other-tools ()
  (let ((updates (codex-ide-claude-requests-tests--permissions
                  (codex-ide-claude-requests-tests--params
                   "WebFetch" '((url . "https://example.com"))
                   codex-ide-claude-requests-tests--rule)
                  'accept-for-session)))
    (should (equal (alist-get 'destination (car updates)) "session"))
    (should (equal (alist-get 'rules (car updates))
                   (alist-get 'rules codex-ide-claude-requests-tests--rule))))
  ;; The suggestion itself is not changed.
  (should (equal (alist-get 'destination codex-ide-claude-requests-tests--rule)
                 "localSettings"))
  (should (equal (append (alist-get
                          'rules
                          (car (codex-ide-claude-requests-tests--permissions
                                (codex-ide-claude-requests-tests--params
                                 "mcp__s__t" nil)
                                'accept-for-session)))
                         nil)
                 '(((toolName . "mcp__s__t"))))))

(ert-deftest codex-ide-claude-requests-session-edit-accepts-edits ()
  (should (equal (alist-get 'mode
                            (car (codex-ide-claude-requests-tests--permissions
                                  (codex-ide-claude-requests-tests--params
                                   "Write" '((file_path . "/p/a")))
                                  'accept-for-session)))
                 "acceptEdits")))

(ert-deftest codex-ide-claude-requests-amendment-grants-what-it-shows ()
  (let ((params (codex-ide-claude-requests-tests--params
                 "WebFetch" '((url . "https://example.com"))
                 codex-ide-claude-requests-tests--rule
                 '((type . "setMode") (mode . "acceptEdits")
                   (destination . "session")))))
    (should (equal (plist-get (codex-ide-claude-requests-read params)
                              :amendment)
                   '("WebFetch(domain:example.com)")))
    (should (equal (codex-ide-claude-requests-tests--permissions
                    params 'accept-with-amendment)
                   (list codex-ide-claude-requests-tests--rule)))))

(ert-deftest codex-ide-claude-requests-refusing ()
  (let* ((params (codex-ide-claude-requests-tests--params
                  "Bash" '((command . "x"))))
         (decline (codex-ide-claude-requests-response params 'decline))
         (cancel (codex-ide-claude-requests-response params 'cancel)))
    (should (equal (alist-get 'behavior decline) "deny"))
    (should-not (alist-get 'interrupt decline))
    (should (equal (alist-get 'behavior cancel) "deny"))
    (should (alist-get 'interrupt cancel))
    ;; An answer that is not known must never allow anything.
    (should-error (codex-ide-claude-requests-response params 'yes))
    (should-error (codex-ide-claude-requests-response params nil))))

(ert-deftest codex-ide-claude-requests-questions ()
  (let* ((params (codex-ide-claude-requests-tests--params
                  "AskUserQuestion"
                  '((questions
                     . (((question . "Which?") (header . "Pick")
                         (multiSelect . :json-false)
                         (options . (((label . "A") (description . "first"))
                                     ((label . "B"))))))))))
         (question (car (plist-get (codex-ide-claude-requests-read params)
                                   :questions)))
         (answer (lambda (value)
                   (let ((input (alist-get
                                 'updatedInput
                                 (codex-ide-claude-requests-response
                                  params
                                  (list (list (plist-get question :id)
                                              value))))))
                     ;; Claude wants its questions back, as it sent them.
                     (should (equal (alist-get 'questions input)
                                    (alist-get 'questions
                                               (alist-get 'input params))))
                     (json-encode (alist-get 'answers input))))))
    (should (eq (codex-ide-claude-requests-kind params) 'user-input))
    (should (plist-get question :otherp))
    (should (equal (plist-get (nth 1 (plist-get question :options))
                              :description)
                   ""))
    (should (equal (funcall answer "A") "{\"Which?\":\"A\"}"))
    (should (equal (funcall answer '(note . "Neither"))
                   "{\"Which?\":\"Neither\"}"))))

(ert-deftest codex-ide-claude-requests-plan ()
  (let* ((params (codex-ide-claude-requests-tests--params
                  "ExitPlanMode" '((plan . "Do it"))))
         (question (car (plist-get (codex-ide-claude-requests-read params)
                                   :questions)))
         (respond (lambda (value)
                    (codex-ide-claude-requests-response
                     params (list (list (plist-get question :id) value))))))
    ;; Every option offered has an answer of its own.
    (should (equal (mapcar (lambda (option)
                             (alist-get 'behavior
                                        (funcall respond
                                                 (plist-get option :label))))
                           (plist-get question :options))
                   '("allow" "allow" "deny")))
    (should-not (alist-get 'updatedPermissions (funcall respond "Yes")))
    (should (alist-get 'updatedPermissions
                       (funcall respond "Yes, accept edits")))
    (should (string-search "use sed"
                           (alist-get 'message
                                      (funcall respond '(note . "use sed")))))))

(provide 'codex-ide-claude-requests-tests)

;;; codex-ide-claude-requests-tests.el ends here
