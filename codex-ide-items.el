;;; codex-ide-items.el --- The item model shared by every view -*- lexical-binding: t; -*-

;;; Commentary:

;; An item is one thing that happened in a turn: a message, a reasoning
;; summary, a command, a file change, a tool call, and so on.  codex-ide's
;; item model is the item schema of Codex's app server (`ThreadItem'),
;; adopted as codex-ide's own: an alist with a `type' and the fields below,
;; read with `alist-get'.
;;
;; The model belongs to codex-ide, not to the backend that produced it.  A
;; backend delivers items in this model; when its own schema differs,
;; including a later Codex release renaming a field, the backend translates
;; into the model, and views never change for it.  (Restoring history
;; already does this for older Codex versions; see
;; `codex-ide--normalized-stored-render-item'.)
;;
;; The fields views rely on, besides `id', `type', and `status' (such as
;; "inProgress", "completed", "failed", or "declined"):
;;
;;   userMessage          content: list of ((type . "text") (text . T))
;;   agentMessage         text
;;   reasoning            summary: list of strings; content
;;   plan                 text
;;   commandExecution     command, cwd, aggregatedOutput, exitCode,
;;                        title (shown instead of the command, when it
;;                        is the agent's own tool and no shell command),
;;                        durationMs, commandActions: list of
;;                        ((type . "read"|"search"|"listFiles"|"unknown")
;;                         (command . C) (name . N) (path . P) (query . Q))
;;   fileChange           changes: list of ((path . P) (diff . D)
;;                         (kind . ((type . "add"|"delete"|"update")
;;                                  (move_path . P))))
;;   mcpToolCall          server, tool, arguments, result: ((content . PARTS))
;;                        (also read from output, content, or response),
;;                        durationMs
;;   dynamicToolCall      tool, arguments, success, contentItems
;;   webSearch            query, results, action: ((type . "search"|
;;                        "openPage"|"findInPage") (query . Q)
;;                        (queries . QS) (url . U) (pattern . P))
;;   collabAgentToolCall  tool, prompt, model, reasoningEffort,
;;                        senderThreadId, receiverThreadIds, agentsStates:
;;                        alist of thread id to ((status . S) (message . M))
;;   imageView            path
;;   imageGeneration      savedPath, revisedPrompt, generationId
;;   functionCallOutput   name, namespace, output
;;   subAgentActivity     agentPath, agentThreadId, kind, model
;;   hookPrompt           fragments: list of ((hookRunId . H) (text . T))
;;   sleep                durationMs
;;   contextCompaction, enteredReviewMode, exitedReviewMode: review
;;
;; Any item may also carry `error' (((message . M)), shown when it fails),
;; and `startedAtMs' and `completedAtMs', in milliseconds since the epoch.
;; Arrays are lists, as JSON is parsed with `:array-type' `list'.

;;; Code:

(require 'subr-x)

(defconst codex-ide-item-kinds
  '(("userMessage" . user-message)
    ("agentMessage" . assistant-message)
    ("assistantMessage" . assistant-message)
    ("reasoning" . reasoning)
    ("plan" . plan)
    ("commandExecution" . command)
    ("mcpToolCall" . mcp-tool-call)
    ("dynamicToolCall" . dynamic-tool-call)
    ("collabToolCall" . collab-tool-call)
    ("collabAgentToolCall" . agent-tool-call)
    ("webSearch" . web-search)
    ("fileChange" . file-change)
    ("imageView" . image-view)
    ("contextCompaction" . compaction)
    ("enteredReviewMode" . review-mode)
    ("exitedReviewMode" . review-mode)
    ("hookPrompt" . hook-prompt)
    ("functionCallOutput" . function-call-output)
    ("subAgentActivity" . subagent-activity)
    ("sleep" . sleep)
    ("imageGeneration" . image-generation))
  "Alist mapping item `type' strings to item kind symbols.")

(defun codex-ide-item--string (value)
  "Return VALUE as a string, or nil when VALUE is empty."
  (cond
   ((and (stringp value) (not (string-empty-p value))) value)
   ((and value (symbolp value)) (symbol-name value))
   (t nil)))

(defun codex-ide-item-kind (item)
  "Return the kind symbol of ITEM, such as `command' or `file-change'.
Items of unknown types are of kind `other'."
  (let ((raw-type (codex-ide-item--string (alist-get 'type item)))
        (role (codex-ide-item--string (alist-get 'role item))))
    (or (cdr (assoc raw-type codex-ide-item-kinds))
        (and (member raw-type '("user" nil))
             (equal (or role raw-type) "user")
             'user-message)
        (and (member raw-type '("assistant" nil))
             (equal (or role raw-type) "assistant")
             'assistant-message)
        'other)))

(provide 'codex-ide-items)

;;; codex-ide-items.el ends here
