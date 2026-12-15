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
;; `permissions', `elicitation', and `user-input'.  Its params never reach
;; the UI: `codex-ide-protocol-requests-receive' keeps them by request id
;; until the request is answered, and gives the UI what a prompt shows,
;; read by `codex-ide-protocol-requests-read' as a plist:
;;
;;   command       :command :reason :amendment (a command prefix to allow,
;;                 a list of strings, when Codex proposes one)
;;   file-change   :reason :item-id :file-change-items (file-change items,
;;                 in the item model, that may carry the proposed diff)
;;   permissions   :reason :permissions
;;   elicitation   :mode ("form" or "url") :message :url :summary :fields
;;                 (see `codex-ide-mcp-elicitation-field-specs')
;;                 :server-name (the MCP server asking)
;;   user-input    :questions (see `codex-ide-request-user-input-questions')
;;
;; The UI answers by request id with codex-ide's own values, which this
;; module turns into Codex's:
;;
;;   command, file-change   `accept', `accept-for-session',
;;                          `accept-with-amendment' (command only),
;;                          `decline', or `cancel'
;;   permissions            `turn', `session', or `decline'
;;   elicitation            (:action ACTION [:content ALIST]), ACTION one of
;;                          `accept', `decline', or `cancel'
;;   user-input             an alist of question id to a list of answers,
;;                          each a string (a chosen option) or (note . TEXT)

;;; Code:

(require 'cl-lib)
(require 'codex-ide-protocol)
(require 'codex-ide-mcp-elicitation)
(require 'codex-ide-request-user-input)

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

(defconst codex-ide-protocol-requests--pending-key :protocol-pending-requests
  "Session metadata key of the requests awaiting an answer.
Its value maps a request id to (KIND . PARAMS).")

(defun codex-ide-protocol-requests--pending (session)
  "Return SESSION's table of requests awaiting an answer."
  (or (codex-ide--session-metadata-get
       session codex-ide-protocol-requests--pending-key)
      (codex-ide--session-metadata-put
       session codex-ide-protocol-requests--pending-key
       (make-hash-table :test 'equal))))

(defun codex-ide-protocol-requests-receive (session kind id params)
  "Keep SESSION's request ID of KIND with PARAMS until it is answered.
Return what a prompt for it shows, as `codex-ide-protocol-requests-read'
does."
  ;; Read first: a request that cannot be read is not kept.
  (prog1 (codex-ide-protocol-requests-read kind params)
    (puthash id (cons kind params)
             (codex-ide-protocol-requests--pending session))))

(defun codex-ide-protocol-requests--take (session id)
  "Forget SESSION's request ID and return its (KIND . PARAMS), or nil."
  (let* ((pending (codex-ide-protocol-requests--pending session))
         (request (gethash id pending)))
    (remhash id pending)
    request))

(defun codex-ide-protocol-requests-read (kind params)
  "Return what a prompt for a request of KIND with PARAMS shows.
The plist is described in the commentary of this file."
  (pcase kind
    ('command
     (list :command (alist-get 'command params)
           :reason (alist-get 'reason params)
           :amendment (alist-get 'proposedExecpolicyAmendment params)))
    ('file-change
     (list :reason (alist-get 'reason params)
           :item-id (alist-get 'itemId params)
           :file-change-items (list params
                                    (alist-get 'item params)
                                    (alist-get 'fileChange params)
                                    (alist-get 'fileChangeItem params))))
    ('permissions
     (list :reason (alist-get 'reason params)
           :permissions (or (alist-get 'permissions params) '())))
    ('elicitation
     (let* ((request (codex-ide-mcp-elicitation-normalize-request params))
            (mode (or (alist-get 'mode request) "form"))
            (message (string-trim (or (alist-get 'message request) "")))
            (schema (alist-get 'requestedSchema request)))
       (list :mode mode
             :message message
             :url (alist-get 'url request)
             :summary (codex-ide-mcp-elicitation-format-request request)
             :fields (and schema
                          (codex-ide-mcp-elicitation-field-specs schema))
             :server-name (alist-get 'serverName params))))
    ('user-input
     (list :questions (codex-ide-request-user-input-questions params)))))

(defun codex-ide-protocol-requests--wire-value (kind value params)
  "Return Codex's form of the answer VALUE to a request of KIND.
PARAMS are the request's params."
  (pcase kind
    ('elicitation
     `((action . ,(symbol-name (plist-get value :action)))
       ,@(when (plist-member value :content)
           `((content . ,(plist-get value :content))))))
    ('user-input (codex-ide-request-user-input-response value))
    ('permissions value)
    (_
     (pcase value
       ('accept "accept")
       ('accept-for-session "acceptForSession")
       ('accept-with-amendment
        `((acceptWithExecpolicyAmendment
           . ((execpolicy_amendment
               . ,(alist-get 'proposedExecpolicyAmendment params))))))
       ('decline "decline")
       ('cancel "cancel")
       (_ (error "Unknown decision: %S" value))))))

(defun codex-ide-protocol-requests-result (kind value params)
  "Return the result answering a request of KIND with VALUE.
PARAMS are the request's params."
  (pcase kind
    ((or 'elicitation 'user-input)
     (codex-ide-protocol-requests--wire-value kind value params))
    ('permissions
     (if (eq value 'decline)
         '((permissions . []))
       `((permissions . ,(or (alist-get 'permissions params) '()))
         (scope . ,(symbol-name value)))))
    (_
     `((decision . ,(codex-ide-protocol-requests--wire-value
                     kind value params))))))

(cl-defgeneric codex-ide-protocol-requests-answer-text (session id value)
  "Return how answering SESSION's request ID with VALUE reads in the log.
It is the answer as sent, so the log shows what Codex received."
  (let ((wire (pcase-let ((`(,kind . ,params)
                           (gethash id (codex-ide-protocol-requests--pending
                                        session))))
                (codex-ide-protocol-requests--wire-value kind value params))))
    (cond
     ((stringp wire) wire)
     ((symbolp wire) (symbol-name wire))
     (t (format "%S" wire)))))

(cl-defgeneric codex-ide-protocol-requests-answer (session id value)
  "Answer SESSION's request ID with codex-ide's VALUE.
VALUE is one of the answers described in the commentary of this file."
  (pcase-let ((`(,kind . ,params)
               (or (codex-ide-protocol-requests--take session id)
                   (error "No Codex request %S awaits an answer" id))))
    (codex-ide--jsonrpc-send-response
     session id (codex-ide-protocol-requests-result kind value params))))

(cl-defgeneric codex-ide-protocol-requests-cancel (session id kind)
  "Answer SESSION's request ID of KIND as canceled by the user."
  (codex-ide-protocol-requests--take session id)
  (pcase kind
    ('permissions
     (codex-ide--jsonrpc-send-response session id '((permissions . []))))
    ('elicitation
     (codex-ide--jsonrpc-send-response session id '((action . "cancel"))))
    ('user-input
     (codex-ide--jsonrpc-send-error session id -32800 "Request canceled"))
    (_
     (codex-ide--jsonrpc-send-response session id '((decision . "cancel"))))))

(cl-defgeneric codex-ide-protocol-requests-fail (session id kind message)
  "Answer SESSION's request ID of KIND as failed with MESSAGE.
Approvals are declined or canceled; other requests get an error."
  (codex-ide-protocol-requests--take session id)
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
