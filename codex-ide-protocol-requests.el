;;; codex-ide-protocol-requests.el --- Codex server requests and their answers -*- lexical-binding: t; -*-

;;; Commentary:

;; Codex's app server asks the client for decisions through JSON-RPC
;; requests: approvals for commands, file changes, and permissions, MCP
;; elicitations, and questions for the user.  This module knows their
;; method names and how Codex expects each to be answered, so the
;; transcript works with request kinds and never builds JSON-RPC responses
;; itself.
;;
;; A request's kind is one of the symbols `command', `file-change',
;; `permissions', `elicitation', and `user-input'.  Its params, and the
;; values an answer carries, are still in Codex's shape.

;;; Code:

(require 'codex-ide-protocol)

(defconst codex-ide-protocol-requests--methods
  '(("elicitation/create" . elicitation)
    ("mcpServer/elicitation/request" . elicitation)
    ("item/tool/requestUserInput" . user-input)
    ("item/commandExecution/requestApproval" . command)
    ("item/fileChange/requestApproval" . file-change)
    ("item/permissions/requestApproval" . permissions))
  "Codex server request methods and the request kinds they ask for.")

(defun codex-ide-protocol-requests-kind (method)
  "Return the request kind Codex asks for with METHOD, or nil if unsupported."
  (cdr (assoc method codex-ide-protocol-requests--methods)))

(defun codex-ide-protocol-requests-result (kind value params)
  "Return the result answering a request of KIND with VALUE.
PARAMS are the request's params."
  (pcase kind
    ('elicitation value)
    ('user-input value)
    ('permissions
     (if (eq value 'decline)
         '((permissions . []))
       `((permissions . ,(or (alist-get 'permissions params) '()))
         (scope . ,(symbol-name value)))))
    (_
     `((decision . ,value)))))

(defun codex-ide-protocol-requests-answer (session id result)
  "Answer SESSION's request ID with RESULT."
  (codex-ide--jsonrpc-send-response session id result))

(defun codex-ide-protocol-requests-cancel (session id kind)
  "Answer SESSION's request ID of KIND as canceled by the user."
  (pcase kind
    ('permissions
     (codex-ide--jsonrpc-send-response session id '((permissions . []))))
    ('elicitation
     (codex-ide--jsonrpc-send-response session id '((action . "cancel"))))
    ('user-input
     (codex-ide--jsonrpc-send-error session id -32800 "Request canceled"))
    (_
     (codex-ide--jsonrpc-send-response session id '((decision . "cancel"))))))

(defun codex-ide-protocol-requests-fail (session id kind message)
  "Answer SESSION's request ID of KIND as failed with MESSAGE.
Approvals are declined or canceled; other requests get an error."
  (pcase kind
    ('permissions
     (codex-ide--jsonrpc-send-response session id '((permissions . []))))
    ((or 'elicitation 'user-input)
     (codex-ide--jsonrpc-send-error session id -32603 message))
    (_
     (codex-ide--jsonrpc-send-response session id '((decision . "cancel"))))))

(defun codex-ide-protocol-requests-reject (session id method)
  "Answer SESSION's request ID for unsupported METHOD with an error."
  (codex-ide--jsonrpc-send-error session id -32601
                                 (format "Unsupported method: %s" method)))

(provide 'codex-ide-protocol-requests)

;;; codex-ide-protocol-requests.el ends here
