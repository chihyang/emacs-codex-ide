;;; codex-ide-protocol-requests-tests.el --- Tests for Codex request answers -*- lexical-binding: t; -*-

;;; Commentary:

;; Request kinds, results, and the exact JSON-RPC message each answer sends.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'codex-ide-protocol-requests)

(defmacro codex-ide-protocol-requests-test--sent (&rest body)
  "Run BODY and return the JSON-RPC messages it sends, oldest first."
  (declare (indent 0) (debug t))
  `(let ((sent nil))
     (cl-letf (((symbol-function 'codex-ide--jsonrpc-send)
                (lambda (_session message) (push message sent))))
       ,@body)
     (nreverse sent)))

(ert-deftest codex-ide-protocol-requests-kinds ()
  (should (eq (codex-ide-protocol-requests-kind
               "item/commandExecution/requestApproval")
              'command))
  (should (eq (codex-ide-protocol-requests-kind
               "item/fileChange/requestApproval")
              'file-change))
  (should (eq (codex-ide-protocol-requests-kind
               "item/permissions/requestApproval")
              'permissions))
  (should (eq (codex-ide-protocol-requests-kind "item/tool/requestUserInput")
              'user-input))
  (dolist (method '("elicitation/create" "mcpServer/elicitation/request"))
    (should (eq (codex-ide-protocol-requests-kind method) 'elicitation)))
  (should-not (codex-ide-protocol-requests-kind "item/unknown/request")))

(ert-deftest codex-ide-protocol-requests-results ()
  ;; codex-ide's answer values become Codex's.
  (should (equal (codex-ide-protocol-requests-result 'command 'accept nil)
                 '((decision . "accept"))))
  (should (equal (codex-ide-protocol-requests-result
                  'file-change 'accept-for-session nil)
                 '((decision . "acceptForSession"))))
  (should (equal (codex-ide-protocol-requests-result 'command 'decline nil)
                 '((decision . "decline"))))
  (should (equal (codex-ide-protocol-requests-result 'command 'cancel nil)
                 '((decision . "cancel"))))
  (should (equal (codex-ide-protocol-requests-result
                  'command 'accept-with-amendment
                  '((proposedExecpolicyAmendment . ("git" "status"))))
                 '((decision
                    . ((acceptWithExecpolicyAmendment
                        . ((execpolicy_amendment . ("git" "status")))))))))
  (should-error (codex-ide-protocol-requests-result 'command "accept" nil))
  (should (equal (codex-ide-protocol-requests-result
                  'permissions 'decline '((permissions . ((network . t)))))
                 '((permissions . []))))
  (should (equal (codex-ide-protocol-requests-result
                  'permissions 'session '((permissions . ((network . t)))))
                 '((permissions . ((network . t))) (scope . "session"))))
  (should (equal (codex-ide-protocol-requests-result
                  'elicitation '(:action accept) nil)
                 '((action . "accept"))))
  (should (equal (codex-ide-protocol-requests-result
                  'elicitation '(:action accept :content ((name . "x"))) nil)
                 '((action . "accept") (content . ((name . "x"))))))
  (should (equal (codex-ide-protocol-requests-result
                  'elicitation '(:action accept :content nil) nil)
                 '((action . "accept") (content))))
  (should (equal (codex-ide-protocol-requests-result
                  'user-input '(("q" "Core") ("r" (note . "why"))) nil)
                 '((answers . (("q" . ((answers . ["Core"])))
                               ("r" . ((answers . ["user_note: why"])))))))))

(ert-deftest codex-ide-protocol-requests-read-converts-params ()
  (should (equal (codex-ide-protocol-requests-read
                  'command '((command . "ls") (reason . "look")
                             (proposedExecpolicyAmendment . ("ls"))))
                 '(:command "ls" :reason "look" :amendment ("ls"))))
  (let ((request (codex-ide-protocol-requests-read
                  'file-change '((reason . "edit") (itemId . "f")
                                 (fileChange . ((changes)))))))
    (should (equal (plist-get request :item-id) "f"))
    (should (equal (nth 2 (plist-get request :file-change-items)) '((changes)))))
  (should (equal (codex-ide-protocol-requests-read
                  'permissions '((reason . "net")))
                 '(:reason "net" :permissions nil)))
  (let ((request (codex-ide-protocol-requests-read
                  'elicitation
                  '((serverName . "editor")
                    (request . ((mode . "url") (message . " Go ")
                                (url . "https://example.com")))))))
    (should (equal (plist-get request :server-name) "editor"))
    (should (equal (plist-get request :mode) "url"))
    (should (equal (plist-get request :message) "Go"))
    (should (equal (plist-get request :url) "https://example.com"))
    (should (equal (plist-get request :summary) "MCP elicitation (url): Go")))
  (let ((question (car (plist-get
                        (codex-ide-protocol-requests-read
                         'user-input
                         '((questions . (((id . "q") (header . "H")
                                          (question . "Which?")
                                          (options . (((label . "A")
                                                       (description . "a")))))))))
                        :questions))))
    (should (equal (plist-get question :options)
                   '((:label "A" :description "a"))))))

(ert-deftest codex-ide-protocol-requests-cancel-by-kind ()
  (should (equal (codex-ide-protocol-requests-test--sent
                   (dolist (kind '(command file-change permissions
                                           elicitation user-input))
                     (codex-ide-protocol-requests-cancel 'session 7 kind)))
                 '(((id . 7) (result . ((decision . "cancel"))))
                   ((id . 7) (result . ((decision . "cancel"))))
                   ((id . 7) (result . ((permissions . []))))
                   ((id . 7) (result . ((action . "cancel"))))
                   ((id . 7) (error . ((code . -32800)
                                       (message . "Request canceled"))))))))

(ert-deftest codex-ide-protocol-requests-fail-by-kind ()
  (should (equal (codex-ide-protocol-requests-test--sent
                   (dolist (kind '(command file-change permissions
                                           elicitation user-input))
                     (codex-ide-protocol-requests-fail 'session 8 kind "boom")))
                 '(((id . 8) (result . ((decision . "cancel"))))
                   ((id . 8) (result . ((decision . "cancel"))))
                   ((id . 8) (result . ((permissions . []))))
                   ((id . 8) (error . ((code . -32603) (message . "boom"))))
                   ((id . 8) (error . ((code . -32603) (message . "boom"))))))))

(ert-deftest codex-ide-protocol-requests-answer-and-reject ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    ;; Receiving keeps the params and gives the UI what the prompt shows.
    (should (equal (codex-ide-protocol-requests-receive
                    session 'command 9
                    '((command . "ls")
                      (proposedExecpolicyAmendment . ("ls"))))
                   '(:command "ls" :reason nil :amendment ("ls"))))
    (should (equal (codex-ide-protocol-requests-answer-text
                    session 9 'accept-for-session)
                   "acceptForSession"))
    ;; The answer is built from the kept params, which are then forgotten.
    (should (equal (codex-ide-protocol-requests-test--sent
                     (codex-ide-protocol-requests-answer
                      session 9 'accept-with-amendment)
                     (codex-ide-protocol-requests-reject
                      session 10 "item/unknown/request"))
                   '(((id . 9)
                      (result
                       . ((decision
                           . ((acceptWithExecpolicyAmendment
                               . ((execpolicy_amendment . ("ls")))))))))
                     ((id . 10)
                      (error . ((code . -32601)
                                (message
                                 . "Unsupported method: item/unknown/request")))))))
    (should-error (codex-ide-protocol-requests-answer session 9 'accept))
    ;; Canceling forgets a request too.
    (codex-ide-protocol-requests-receive session 'command 11 nil)
    (codex-ide-protocol-requests-test--sent
      (codex-ide-protocol-requests-cancel session 11 'command))
    (should-error (codex-ide-protocol-requests-answer session 11 'accept))))

(provide 'codex-ide-protocol-requests-tests)

;;; codex-ide-protocol-requests-tests.el ends here
