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
  (should (equal (codex-ide-protocol-requests-result 'command "accept" nil)
                 '((decision . "accept"))))
  (should (equal (codex-ide-protocol-requests-result
                  'file-change "acceptForSession" nil)
                 '((decision . "acceptForSession"))))
  (should (equal (codex-ide-protocol-requests-result
                  'permissions 'decline '((permissions . ((network . t)))))
                 '((permissions . []))))
  (should (equal (codex-ide-protocol-requests-result
                  'permissions 'session '((permissions . ((network . t)))))
                 '((permissions . ((network . t))) (scope . "session"))))
  ;; Elicitation and question answers are already results.
  (should (equal (codex-ide-protocol-requests-result
                  'elicitation '((action . "accept")) nil)
                 '((action . "accept"))))
  (should (equal (codex-ide-protocol-requests-result
                  'user-input '((answers)) nil)
                 '((answers)))))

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
  (should (equal (codex-ide-protocol-requests-test--sent
                   (codex-ide-protocol-requests-answer
                    'session 9 '((decision . "accept")))
                   (codex-ide-protocol-requests-reject
                    'session 10 "item/unknown/request"))
                 '(((id . 9) (result . ((decision . "accept"))))
                   ((id . 10)
                    (error . ((code . -32601)
                              (message
                               . "Unsupported method: item/unknown/request"))))))))

(provide 'codex-ide-protocol-requests-tests)

;;; codex-ide-protocol-requests-tests.el ends here
