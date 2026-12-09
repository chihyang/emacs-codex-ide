;;; codex-ide-protocol-receive-tests.el --- Tests for receiving Codex messages -*- lexical-binding: t; -*-

;;; Commentary:

;; How incoming lines reach the UI's registered functions.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'codex-ide-protocol-receive)

(defmacro codex-ide-protocol-receive-test--calls (&rest body)
  "Run BODY with recording UI functions; return the calls, oldest first.
Each call is (event SESSION-EVENT DATA), (request KIND ID REQUEST), or
\(sent MESSAGE)."
  (declare (indent 0) (debug t))
  `(let ((calls nil)
         (codex-ide--session-metadata (make-hash-table :test 'eq)))
     (cl-letf (((symbol-function 'codex-ide-log-message) #'ignore)
               ((symbol-function 'codex-ide--jsonrpc-send)
                (lambda (_session message) (push (list 'sent message) calls))))
       (let ((codex-ide-protocol-receive-event-function
              (lambda (_session event data) (push (list 'event event data) calls)))
             (codex-ide-protocol-receive-request-function
              (lambda (_session kind id request)
                (push (list 'request kind id request) calls))))
         ,@body))
     (nreverse calls)))

(defun codex-ide-protocol-receive-test--line (message)
  "Return MESSAGE as a JSON line."
  (json-encode message))

(ert-deftest codex-ide-protocol-receive-routes-non-json-output ()
  (let ((session (make-codex-ide-session)))
    (should (equal (codex-ide-protocol-receive-test--calls
                     (codex-ide--process-message-1 session "plain text"))
                   '((event unparsed-output (:text "plain text")))))))

(ert-deftest codex-ide-protocol-receive-routes-requests-by-kind ()
  (let* ((session (make-codex-ide-session :thread-id "t"))
         (calls (codex-ide-protocol-receive-test--calls
                  (codex-ide--process-message-1
                   session
                   (codex-ide-protocol-receive-test--line
                    '((id . 7) (method . "item/commandExecution/requestApproval")
                      (params . ((threadId . "t") (command . "ls")))))))))
    (should (equal (length calls) 1))
    (should (equal (seq-take (car calls) 3) '(request command 7)))
    ;; The UI gets what the prompt shows, never the params.
    (should (equal (plist-get (nth 3 (car calls)) :command) "ls"))))

(ert-deftest codex-ide-protocol-receive-answers-requests-it-cannot-read ()
  ;; A request whose params cannot be read never reaches the UI, is
  ;; answered with an error, and is not kept awaiting an answer.
  (dolist (case '(("item/tool/requestUserInput" . ((threadId . "t")))
                  ("mcpServer/elicitation/request"
                   . ((threadId . "t") (mode . "form") (message . "Go")
                      (requestedSchema . ((type . "array")))))))
    (let* ((session (make-codex-ide-session :thread-id "t"))
           (calls (codex-ide-protocol-receive-test--calls
                    (codex-ide--process-message-1
                     session
                     (codex-ide-protocol-receive-test--line
                      `((id . 9) (method . ,(car case))
                        (params . ,(cdr case)))))
                    (should-error (codex-ide-protocol-requests-answer
                                   session 9 '(:action cancel))))))
      (should (= (length calls) 1))
      (should (eq (car (car calls)) 'sent))
      (let ((message (cadr (car calls))))
        (should (equal (alist-get 'id message) 9))
        (should (equal (alist-get 'code (alist-get 'error message))
                       -32603))))))

(ert-deftest codex-ide-protocol-receive-keeps-codex-terms-from-the-ui ()
  ;; The UI's event data has no method or raw params.
  (let* ((session (make-codex-ide-session :thread-id "t"))
         (calls (codex-ide-protocol-receive-test--calls
                  (codex-ide--process-message-1
                   session
                   (codex-ide-protocol-receive-test--line
                    '((method . "thread/deleted")
                      (params . ((threadId . "other")))))))))
    (should (equal (mapcar #'car calls) '(event)))
    (let ((data (nth 2 (car calls))))
      (should (equal (plist-get data :thread-id) "other"))
      (should (plist-get data :any-thread))
      (should-not (plist-member data :method))
      (should-not (plist-member data :params)))))

(ert-deftest codex-ide-protocol-receive-rejects-unsupported-requests-after-telling-the-ui ()
  (let* ((session (make-codex-ide-session :thread-id "t"))
         (calls (codex-ide-protocol-receive-test--calls
                  (codex-ide--process-message-1
                   session
                   (codex-ide-protocol-receive-test--line
                    '((id . 8) (method . "made/up") (params . nil)))))))
    (should (equal (car calls)
                   '(event unsupported-request (:name "made/up"))))
    (should (eq (car (nth 1 calls)) 'sent))
    (should (= (length calls) 2))))

(ert-deftest codex-ide-protocol-receive-filters-and-orders-notifications ()
  (let ((session (make-codex-ide-session :thread-id "t")))
    ;; Another thread's notification never reaches the UI.
    (should-not (codex-ide-protocol-receive-test--calls
                  (codex-ide--process-message-1
                   session
                   (codex-ide-protocol-receive-test--line
                    '((method . "turn/started")
                      (params . ((threadId . "other") (turn . ((id . "u"))))))))))
    ;; An item reporting a new model: model-changed comes first.
    (let ((calls (codex-ide-protocol-receive-test--calls
                   (codex-ide--process-message-1
                    session
                    (codex-ide-protocol-receive-test--line
                     '((method . "item/completed")
                       (params . ((threadId . "t")
                                  (item . ((id . "i") (type . "agentMessage")
                                           (model . "gpt-5")))))))))))
      (should (equal (mapcar #'cadr calls) '(model-changed item-completed))))))

(ert-deftest codex-ide-protocol-receive-non-json-output-reaches-the-transcript ()
  (require 'codex-ide)
  (with-temp-buffer
    (let ((session (make-codex-ide-session :buffer (current-buffer)))
          (codex-ide--session-metadata (make-hash-table :test 'eq)))
      (cl-letf (((symbol-function 'codex-ide-log-message) #'ignore))
        (codex-ide--process-message-1 session "plain text"))
      (goto-char (point-min))
      (should (search-forward "plain text\n" nil t))
      (should (eq (get-text-property (match-beginning 0) 'face) 'shadow)))))

(provide 'codex-ide-protocol-receive-tests)

;;; codex-ide-protocol-receive-tests.el ends here
