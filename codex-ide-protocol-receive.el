;;; codex-ide-protocol-receive.el --- Receive messages from Codex -*- lexical-binding: t; -*-

;;; Commentary:

;; Everything Codex's app server sends arrives here, one JSON line at a
;; time: responses complete pending requests; notifications become
;; session events (see codex-ide-protocol-events.el); server requests
;; become request kinds (see codex-ide-protocol-requests.el).
;;
;; The UI receives them through two functions it registers, so this layer
;; never calls UI code:
;;
;; - `codex-ide-protocol-receive-event-function', called with SESSION,
;;   EVENT, and DATA.  Besides the events of codex-ide-protocol-events.el,
;;   it receives `model-changed' (the session's model changed: an item
;;   reported a new one, DATA being the item's event data, or Codex
;;   answered a request for it, DATA being (:model MODEL)),
;;   `unparsed-output' (:text, a line that is not JSON), and
;;   `unsupported-request' (:method).
;; - `codex-ide-protocol-receive-request-function', called with SESSION,
;;   KIND, ID, and REQUEST, what its prompt shows.  ID identifies the
;;   request when answering it with codex-ide-protocol-requests.el.

;;; Code:

(require 'codex-ide-core)
(require 'codex-ide-log)
(require 'codex-ide-protocol)
(require 'codex-ide-protocol-events)
(require 'codex-ide-protocol-requests)
(require 'codex-ide-protocol-turn-config)

(defvar codex-ide--current-transcript-log-marker)

(defvar codex-ide-protocol-receive-event-function #'ignore
  "Function called with SESSION, EVENT, and DATA for each session event.")

(defvar codex-ide-protocol-receive-request-function #'ignore
  "Function called with SESSION, KIND, ID, and REQUEST for each server request.")

(defun codex-ide--log-incoming-json (session label line)
  "Log incoming JSON LINE for SESSION after LABEL with a bounded preview."
  (let ((limit 8192))
    (codex-ide-log-message
     session "%s%s"
     label
     (if (> (length line) limit)
         (format "%s... <%d chars omitted>"
                 (substring line 0 limit)
                 (- (length line) limit))
       line))))

(defun codex-ide--process-message-1 (session line)
  "Parse and dispatch JSON LINE for SESSION."
  (let ((message (ignore-errors
                   (json-parse-string line
                                      :object-type 'alist
                                      :array-type 'list
                                      :null-object nil
                                      :false-object :json-false))))
    (cond
     ((null message)
      (codex-ide--log-incoming-json session "Processing incoming line: " line)
      (codex-ide-log-message session "Received non-JSON output")
      (funcall codex-ide-protocol-receive-event-function
               session 'unparsed-output (list :text line)))
     ((alist-get 'method message)
      (if (alist-get 'id message)
          (progn
            (codex-ide--log-incoming-json
             session "Processing incoming line: " line)
            (codex-ide--handle-server-request session message))
        (let ((codex-ide--current-transcript-log-marker
               (codex-ide--log-incoming-json
                session "Processing incoming notification line: " line)))
          (codex-ide--handle-notification session message))))
     ((alist-get 'id message)
      (codex-ide--log-incoming-json session "Processing incoming line: " line)
      (codex-ide--handle-response session message)))))

(defun codex-ide--event-belongs-to-session-p (session notification-thread-id)
  "Return non-nil when an event naming NOTIFICATION-THREAD-ID may mutate SESSION.
Events that name no thread are treated as session-scoped, for backward
compatibility with older app-server payloads and global notifications."
  (let ((session-thread-id (codex-ide-session-thread-id session)))
    (or (null notification-thread-id)
        (and (null session-thread-id)
             (not (codex-ide--query-only-session-p session)))
        (equal notification-thread-id session-thread-id))))

(defun codex-ide--handle-notification (&optional session message)
  "Handle a notification MESSAGE for SESSION.
The notification is translated into a session event, which is passed
to `codex-ide-protocol-receive-event-function' when it concerns SESSION."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (let* ((method (alist-get 'method message))
         (event (codex-ide-protocol-events-translate
                 method (alist-get 'params message)))
         (data (cdr event)))
    (codex-ide-log-message session "Received notification %s" method)
    (if (and (not (plist-get data :any-thread))
             (not (codex-ide--event-belongs-to-session-p
                   session (plist-get data :thread-id))))
        (codex-ide-log-message
         session
         "Ignoring notification %s for thread %s (session thread %s)"
         method
         (plist-get data :thread-id)
         (codex-ide-session-thread-id session))
      (when (codex-ide-protocol-turn-config-record session (car event) data)
        (funcall codex-ide-protocol-receive-event-function
                 session 'model-changed data))
      (codex-ide-protocol-turn-config-check session (car event) data)
      (funcall codex-ide-protocol-receive-event-function
               session (car event) data))))

(defun codex-ide--handle-server-request (&optional session message)
  "Handle a server-initiated request MESSAGE for SESSION."
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (let ((id (alist-get 'id message))
        (method (alist-get 'method message))
        (params (alist-get 'params message)))
    (codex-ide-log-message session "Received server request %s (id=%s)" method id)
    (if-let* ((kind (codex-ide-protocol-requests-kind method)))
        (funcall codex-ide-protocol-receive-request-function
                 session kind id
                 (codex-ide-protocol-requests-receive session kind id params))
      (codex-ide-log-message session "Unsupported server request %s" method)
      (funcall codex-ide-protocol-receive-event-function
               session 'unsupported-request (list :method method))
      (codex-ide-protocol-requests-reject session id method))))

(provide 'codex-ide-protocol-receive)

;;; codex-ide-protocol-receive.el ends here
