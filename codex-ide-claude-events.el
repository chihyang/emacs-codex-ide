;;; codex-ide-claude-events.el --- Claude's messages as session events -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Translates the messages of Claude Code's streaming JSON output into the
;; session events of codex-ide-protocol-events.el, which the transcript
;; handles whichever backend they come from.
;;
;; Codex names turns and items in every notification; Claude does not, and
;; one of its messages can mean several events.  So translating needs a
;; state, made with `codex-ide-claude-events-make-state' for each session,
;; and `codex-ide-claude-events-translate' returns a list of events.  It
;; changes only that state, and never touches sessions or buffers.
;;
;; What Claude sends, in order, for one turn:
;;
;;   system init           the session's id and model; the turn starts
;;   stream_event          a reply as it is written, block by block
;;   assistant             each block again, whole, once it is written
;;   user                  the results of tools
;;   result                the turn is over
;;
;; An event's :item-id is the tool call's id, or MESSAGE-ID:INDEX for text
;; and thinking.  A turn's id is the uuid of the message that started it.
;;
;; Messages of a subagent, which name the tool call that started it, are
;; left out: the transcript shows the call and its final report.  Control
;; requests and responses are not handled here.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'codex-ide-claude-items)
(require 'codex-ide-claude-payloads)

(cl-defstruct (codex-ide-claude-events-state
               (:constructor codex-ide-claude-events--make-state)
               (:copier nil))
  "What translating a session's messages needs to remember."
  (thread-id nil :documentation "Claude's session id.")
  (turn-id nil :documentation "The running turn's id, or nil.")
  (model nil :documentation "The model Claude reports it uses.")
  (message-id nil :documentation "Id of the message being streamed.")
  (block nil :documentation "The streaming block: (:id :type :text).")
  (items nil :documentation "Alist of tool call ids to unfinished items.")
  (context-tokens nil :documentation "Tokens of the last request.")
  (total-tokens 0 :documentation "Tokens of all requests so far.")
  (context-window nil :documentation "The model's context window."))

(defun codex-ide-claude-events-make-state (&optional thread-id)
  "Return the state for translating a new session's messages.
THREAD-ID is the id of the session being resumed, if any."
  (codex-ide-claude-events--make-state :thread-id thread-id))

(defun codex-ide-claude-events--event (state event &rest data)
  "Return EVENT with DATA and STATE's thread id."
  (cons event
        (append (list :thread-id (codex-ide-claude-events-state-thread-id
                                  state))
                data)))

;;;; Turns

(defun codex-ide-claude-events--ensure-turn (state message)
  "Return the events that start a turn with MESSAGE unless STATE has one."
  (unless (codex-ide-claude-events-state-turn-id state)
    (let ((turn-id (or (alist-get 'uuid message)
                       (format "turn-%s" (float-time)))))
      (setf (codex-ide-claude-events-state-turn-id state) turn-id)
      (list (codex-ide-claude-events--event
             state 'turn-started :turn-id turn-id)))))

(defun codex-ide-claude-events--init (state message)
  "Translate the init MESSAGE, which Claude sends as every turn starts."
  (let ((thread-id (alist-get 'session_id message))
        events)
    (setf (codex-ide-claude-events-state-model state)
          (alist-get 'model message))
    (unless (equal thread-id (codex-ide-claude-events-state-thread-id state))
      (setf (codex-ide-claude-events-state-thread-id state) thread-id)
      (push (codex-ide-claude-events--event
             state 'thread-started :new-thread-id thread-id)
            events))
    (append events (codex-ide-claude-events--ensure-turn state message))))

(defun codex-ide-claude-events--token-usage (state)
  "Return the token usage event for STATE, or nil before it is known."
  (when-let* ((window (codex-ide-claude-events-state-context-window state))
              (tokens (codex-ide-claude-events-state-context-tokens state)))
    (list (codex-ide-claude-events--event
           state 'token-usage-updated
           :token-usage
           (list :context-tokens tokens
                 :total-tokens (codex-ide-claude-events-state-total-tokens
                                state)
                 :context-window window)))))

(defun codex-ide-claude-events--error (state message details status retry)
  "Return STATE's error event with MESSAGE, DETAILS, and HTTP STATUS.
RETRY is nil, or the delay in milliseconds before Claude tries again."
  (codex-ide-claude-events--event
   state 'error
   :error-info
   `((message . ,message)
     (details . ,details)
     (http-status . ,status)
     ,@(when retry `((retry-delay-ms . ,retry)))
     (will-retry . ,(and retry t))
     (turn-id . ,(codex-ide-claude-events-state-turn-id state)))))

(defun codex-ide-claude-events--outcome (result)
  "Return how the turn that RESULT reports ended."
  (cond
   ((string-prefix-p "aborted" (or (alist-get 'terminal_reason result) ""))
    'interrupted)
   ((codex-ide-claude-items-true-p (alist-get 'is_error result)) 'failed)
   (t 'completed)))

(defun codex-ide-claude-events--result-error (state result)
  "Return the events for the error RESULT reports, if it is one.
A turn the user interrupted also ends in an error, which is not shown."
  (when (and (codex-ide-claude-items-true-p (alist-get 'is_error result))
             (not (string-prefix-p
                   "aborted" (or (alist-get 'terminal_reason result) ""))))
    (list (codex-ide-claude-events--error
           state
           (or (alist-get 'result result)
               (and (alist-get 'errors result)
                    (string-join (alist-get 'errors result) "\n"))
               (format "Claude stopped: %s" (alist-get 'subtype result)))
           nil (alist-get 'api_error_status result) nil))))

(defun codex-ide-claude-events--result (state result)
  "Translate Claude's RESULT message, which ends the turn."
  (let ((started (codex-ide-claude-events--ensure-turn state result))
        (leftovers
         ;; Tools that never reported back, such as when interrupted.
         (mapcar (lambda (entry)
                   (codex-ide-claude-events--event
                    state 'item-completed
                    :item (cons '(status . "failed")
                                (assq-delete-all
                                 'status (copy-sequence (cdr entry))))))
                 (reverse (codex-ide-claude-events-state-items state)))))
    (when-let* ((window (codex-ide-claude-payloads-context-window
                         (alist-get 'modelUsage result)
                         (codex-ide-claude-events-state-model state))))
      (setf (codex-ide-claude-events-state-context-window state) window))
    (prog1 (append started leftovers
                   (codex-ide-claude-events--token-usage state)
                   (codex-ide-claude-events--result-error state result)
                   (list (codex-ide-claude-events--event
                          state 'turn-completed
                          :outcome (codex-ide-claude-events--outcome result))))
      (setf (codex-ide-claude-events-state-turn-id state) nil
            (codex-ide-claude-events-state-message-id state) nil
            (codex-ide-claude-events-state-block state) nil
            (codex-ide-claude-events-state-items state) nil))))

;;;; Text and thinking

(defun codex-ide-claude-events--block-item (block text)
  "Return the item of the text or thinking BLOCK, holding TEXT."
  (let ((id (plist-get block :id)))
    (if (equal (plist-get block :type) "thinking")
        `((id . ,id) (type . "reasoning")
          (summary . ,(unless (string-empty-p text) (list text))))
      `((id . ,id) (type . "agentMessage") (text . ,text)))))

(defun codex-ide-claude-events--block-start (state id type)
  "Start STATE's streaming block ID of TYPE and return its events."
  (let ((block (list :id id :type type :text "")))
    (setf (codex-ide-claude-events-state-block state) block)
    (list (codex-ide-claude-events--event
           state 'item-started
           :item (codex-ide-claude-events--block-item block "")))))

(defun codex-ide-claude-events--block-delta (state text)
  "Return the events adding TEXT to STATE's streaming block."
  (when-let* ((block (codex-ide-claude-events-state-block state))
              ((not (string-empty-p (or text "")))))
    (setf (codex-ide-claude-events-state-block state)
          (plist-put block :text (concat (plist-get block :text) text)))
    (list (if (equal (plist-get block :type) "thinking")
              (codex-ide-claude-events--event
               state 'reasoning-summary-delta
               :item-id (plist-get block :id) :delta text :summary-index 0)
            (codex-ide-claude-events--event
             state 'message-delta
             :item-id (plist-get block :id) :delta text)))))

(defun codex-ide-claude-events--block-complete (state message type text)
  "Return the events completing MESSAGE's block of TYPE, holding TEXT.
When it was not streamed, they also start it and show its text."
  (let* ((message-id (alist-get 'id (alist-get 'message message)))
         (block (codex-ide-claude-events-state-block state))
         (streamed (and block
                        (equal (plist-get block :type) type)
                        (equal message-id
                               (codex-ide-claude-events-state-message-id
                                state))))
         (started (unless streamed
                    (codex-ide-claude-events--block-start
                     state (or (alist-get 'uuid message) message-id) type)))
         (block (codex-ide-claude-events-state-block state))
         (shown (unless streamed
                  (codex-ide-claude-events--block-delta state text))))
    (setf (codex-ide-claude-events-state-block state) nil)
    (append started shown
            (list (codex-ide-claude-events--event
                   state 'item-completed
                   :item (codex-ide-claude-events--block-item block text))))))

(defun codex-ide-claude-events--stream (state event)
  "Translate the streaming EVENT."
  (pcase (alist-get 'type event)
    ("message_start"
     (setf (codex-ide-claude-events-state-message-id state)
           (alist-get 'id (alist-get 'message event)))
     nil)
    ("content_block_start"
     (let ((type (alist-get 'type (alist-get 'content_block event))))
       (setf (codex-ide-claude-events-state-block state) nil)
       ;; A tool call starts once its whole input is known.
       (when (member type '("text" "thinking"))
         (codex-ide-claude-events--block-start
          state
          (format "%s:%s" (codex-ide-claude-events-state-message-id state)
                  (alist-get 'index event))
          type))))
    ("content_block_delta"
     (let ((delta (alist-get 'delta event)))
       (pcase (alist-get 'type delta)
         ("text_delta"
          (codex-ide-claude-events--block-delta state (alist-get 'text delta)))
         ("thinking_delta"
          (codex-ide-claude-events--block-delta
           state (alist-get 'thinking delta))))))
    ("message_delta"
     (when-let* ((usage (alist-get 'usage event)))
       (let ((tokens (codex-ide-claude-payloads-request-tokens usage)))
         (setf (codex-ide-claude-events-state-context-tokens state) tokens)
         (cl-incf (codex-ide-claude-events-state-total-tokens state) tokens)
         (codex-ide-claude-events--token-usage state))))))

;;;; Whole messages

(defun codex-ide-claude-events--tool-use (state block)
  "Translate the tool_use BLOCK."
  (if (equal (alist-get 'name block) "ExitPlanMode")
      ;; The plan itself; the question whether to carry it out is a request.
      (when-let* ((plan (alist-get 'plan (alist-get 'input block))))
        ;; A plan is markdown and arrives whole, so it is shown as a reply.
        (let ((item `((id . ,(alist-get 'id block)) (type . "agentMessage")
                      (text . ,(string-trim plan)))))
          (list (codex-ide-claude-events--event state 'item-started :item item)
                (codex-ide-claude-events--event
                 state 'message-delta
                 :item-id (alist-get 'id item) :delta (alist-get 'text item))
                (codex-ide-claude-events--event
                 state 'item-completed :item item))))
    (when-let* ((item (codex-ide-claude-items-start block)))
      (push (cons (alist-get 'id item) item)
            (codex-ide-claude-events-state-items state))
      (list (codex-ide-claude-events--event state 'item-started :item item)))))

(defun codex-ide-claude-events--assistant (state message)
  "Translate the assistant MESSAGE."
  ;; A message with an error holds its text, which the result repeats.
  (unless (alist-get 'error message)
    (mapcan
     (lambda (block)
       (pcase (alist-get 'type block)
         ("tool_use" (codex-ide-claude-events--tool-use state block))
         ((and type (or "text" "thinking"))
          (codex-ide-claude-events--block-complete
           state message type (or (alist-get (intern type) block) "")))))
     (copy-sequence (alist-get 'content (alist-get 'message message))))))

(defun codex-ide-claude-events--tool-results (state message)
  "Translate the tool results in the user MESSAGE.
Other user messages repeat what codex-ide sent."
  (let ((content (alist-get 'content (alist-get 'message message))))
    (when (consp content)
      (mapcan
       (lambda (block)
         (let* ((id (alist-get 'tool_use_id block))
                (item (and id (cdr (assoc id (codex-ide-claude-events-state-items
                                              state))))))
           (when item
             (setf (alist-get id (codex-ide-claude-events-state-items state)
                              nil t #'equal)
                   nil)
             (list (codex-ide-claude-events--event
                    state 'item-completed
                    :item (codex-ide-claude-items-complete
                           item block
                           (cl-find id (alist-get 'tool_result_meta message)
                                    :key (lambda (meta) (alist-get 'id meta))
                                    :test #'equal)
                           (alist-get 'tool_use_result message)))))))
       (copy-sequence content)))))

(defun codex-ide-claude-events--denial-reason (message tool)
  "Return why TOOL was refused, from Claude Code's MESSAGE to Claude.
What follows the reason are instructions to Claude."
  (let ((reason (string-trim
                 (car (split-string (or message "")
                                    "\\(?:IMPORTANT:\\|If you have other tasks\\)")))))
    (if (string-empty-p reason)
        (format "%s was not allowed" (or tool "An action"))
      reason)))

(defun codex-ide-claude-events--system (state message)
  "Translate the system MESSAGE."
  (pcase (alist-get 'subtype message)
    ("init" (codex-ide-claude-events--init state message))
    ("status"
     ;; When the user asks to compact, this comes long before the init message.
     (when (equal (alist-get 'status message) "compacting")
       (codex-ide-claude-events--ensure-turn state message)))
    ("compact_boundary"
     (let ((item `((id . ,(alist-get 'uuid message))
                   (type . "contextCompaction"))))
       (list (codex-ide-claude-events--event state 'item-started :item item)
             (codex-ide-claude-events--event
              state 'item-completed :item item))))
    ("permission_denied"
     (list (codex-ide-claude-events--event
            state 'action-denied
            :text (codex-ide-claude-events--denial-reason
                   (alist-get 'message message)
                   (alist-get 'tool_name message)))))
    ("api_retry"
     (list (codex-ide-claude-events--error
            state
            (format "Claude's API failed (%s), attempt %s of %s"
                    (or (alist-get 'error message) "unknown")
                    (alist-get 'attempt message)
                    (alist-get 'max_retries message))
            nil
            (alist-get 'error_status message)
            (or (alist-get 'retry_delay_ms message) 0))))))

(defun codex-ide-claude-events-translate (state message)
  "Translate Claude's MESSAGE into a list of session events.
Each is (EVENT . DATA) as described in codex-ide-protocol-events.el.
STATE, from `codex-ide-claude-events-make-state', is updated."
  (unless (alist-get 'parent_tool_use_id message)
    (pcase (alist-get 'type message)
      ("system" (codex-ide-claude-events--system state message))
      ("result" (codex-ide-claude-events--result state message))
      ("rate_limit_event"
       (when-let* ((limits (codex-ide-claude-payloads-rate-limit-event
                            (alist-get 'rate_limit_info message))))
         (list (codex-ide-claude-events--event
                state 'rate-limits-updated :rate-limits limits))))
      ("user" (codex-ide-claude-events--tool-results state message))
      ((and type (or "stream_event" "assistant"))
       (let ((started (codex-ide-claude-events--ensure-turn state message)))
         (append started
                 (if (equal type "assistant")
                     (codex-ide-claude-events--assistant state message)
                   (codex-ide-claude-events--stream
                    state (alist-get 'event message)))))))))

(provide 'codex-ide-claude-events)

;;; codex-ide-claude-events.el ends here
