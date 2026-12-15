;;; codex-ide-claude-items.el --- Claude's tools as codex-ide items -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Translates Claude Code's tool calls into codex-ide's item model
;; (codex-ide-items.el), so views show them without knowing Claude.  It is
;; pure: it maps data to data, and never touches sessions or buffers.
;;
;; A tool call reaches us twice.  Claude first asks for it with a
;; `tool_use' block, which `codex-ide-claude-items-start' turns into an item
;; in progress, and then reports a `tool_result', with which
;; `codex-ide-claude-items-complete' finishes that item.
;;
;;   Bash                  commandExecution
;;   Read, Grep, Glob      commandExecution, with commandActions; its
;;                         command is a readable form of the call, as no
;;                         shell command was run
;;   Edit, Write           fileChange
;;   WebSearch, WebFetch   webSearch
;;   mcp__SERVER__TOOL     mcpToolCall
;;   Agent, Task           collabAgentToolCall, as a `spawnAgent'
;;   anything else         dynamicToolCall
;;
;; Tools the user sees in another form have no item (see
;; `codex-ide-claude-items--hidden-tools').

;;; Code:

(require 'seq)
(require 'subr-x)

(defconst codex-ide-claude-items--hidden-tools
  '("AskUserQuestion" "ExitPlanMode" "ToolSearch")
  "Claude tools that become no item.
The first two are shown as questions (codex-ide-claude-requests.el), and
ToolSearch only loads the definitions of Claude's own tools.")

(defun codex-ide-claude-items-true-p (value)
  "Return non-nil when JSON VALUE represents true."
  (not (memq value '(nil :json-false))))

(defun codex-ide-claude-items-content-text (content)
  "Return the text of message or tool result CONTENT.
CONTENT is a string or a list of content blocks."
  (if (stringp content)
      content
    (string-join
     (delq nil (mapcar (lambda (block)
                         (and (equal (alist-get 'type block) "text")
                              (alist-get 'text block)))
                       content))
     "\n")))

;;;; Diffs

(defun codex-ide-claude-items--prefixed-lines (prefix text)
  "Return the lines of TEXT, each with PREFIX before it."
  (unless (string-empty-p (or text ""))
    (mapcar (lambda (line) (concat prefix line))
            (split-string (string-remove-suffix "\n" text) "\n"))))

(defun codex-ide-claude-items--new-file-diff (text)
  "Return the diff that adds a file containing TEXT."
  (let ((lines (codex-ide-claude-items--prefixed-lines "+" text)))
    (string-join (cons (format "@@ -0,0 +1,%d @@" (length lines)) lines)
                 "\n")))

(defun codex-ide-claude-items--edit-diff (old new)
  "Return a diff replacing OLD text by NEW.
Where they are in the file is not known, so the hunk has no line numbers."
  (string-join
   (append '("@@")
           (codex-ide-claude-items--prefixed-lines "-" old)
           (codex-ide-claude-items--prefixed-lines "+" new))
   "\n"))

(defun codex-ide-claude-items--patch-diff (patch)
  "Return the diff text of Claude's structured PATCH, a list of hunks."
  (mapconcat
   (lambda (hunk)
     (string-join
      (cons (format "@@ -%s,%s +%s,%s @@"
                    (alist-get 'oldStart hunk) (alist-get 'oldLines hunk)
                    (alist-get 'newStart hunk) (alist-get 'newLines hunk))
            (alist-get 'lines hunk))
      "\n"))
   patch "\n"))

(defun codex-ide-claude-items--change (path kind diff)
  "Return a file change of PATH, of KIND (\"add\" or \"update\"), with DIFF."
  `((path . ,path) (kind . ((type . ,kind))) (diff . ,diff)))

(defun codex-ide-claude-items--requested-change (tool input)
  "Return the file change TOOL asks for with INPUT."
  (let ((path (alist-get 'file_path input)))
    (if (equal tool "Write")
        ;; Whether the file exists is known only from the result.
        (codex-ide-claude-items--change
         path "add" (codex-ide-claude-items--new-file-diff
                     (alist-get 'content input)))
      (codex-ide-claude-items--change
       path "update" (codex-ide-claude-items--edit-diff
                      (alist-get 'old_string input)
                      (alist-get 'new_string input))))))

(defun codex-ide-claude-items--made-change (details)
  "Return the file change the result DETAILS report, or nil."
  (when-let* ((path (alist-get 'filePath details)))
    (if (equal (alist-get 'type details) "create")
        (codex-ide-claude-items--change
         path "add" (codex-ide-claude-items--new-file-diff
                     (alist-get 'content details)))
      (when-let* ((patch (alist-get 'structuredPatch details)))
        (codex-ide-claude-items--change
         path "update" (codex-ide-claude-items--patch-diff patch))))))

;;;; Starting items

(defun codex-ide-claude-items--number (value)
  "Return the number VALUE stands for, or nil.
Claude sometimes writes numbers as strings."
  (cond ((numberp value) value)
        ((and (stringp value) (string-match-p "\\`[0-9]+\\'" value))
         (string-to-number value))))

(defun codex-ide-claude-items--plan-file-p (tool input)
  "Return non-nil when TOOL called with INPUT writes Claude's plan file.
Claude writes its plan there before it shows the plan."
  (and (member tool '("Edit" "Write"))
       (string-prefix-p
        (expand-file-name "plans/" (or (getenv "CLAUDE_CONFIG_DIR")
                                       "~/.claude"))
        (or (alist-get 'file_path input) ""))))

(defun codex-ide-claude-items--look-fields (tool input)
  "Return the command fields of TOOL, which looks at files, with INPUT."
  (let* ((path (or (alist-get 'file_path input) (alist-get 'path input)))
         (pattern (alist-get 'pattern input))
         (offset (codex-ide-claude-items--number (alist-get 'offset input)))
         (limit (codex-ide-claude-items--number (alist-get 'limit input)))
         (shown-path (if path (abbreviate-file-name path) "the project"))
         (command
          (string-join
           (delq nil
                 (list tool pattern
                       (and path (if pattern (concat "in " path) path))
                       (and (or offset limit)
                            (if limit
                                (format "(lines %d to %d)"
                                        (or offset 1)
                                        (+ (or offset 1) limit -1))
                              (format "(from line %d)" offset)))))
           " ")))
    `((command . ,command)
      (title . ,(pcase tool
                  ("Read"
                   (concat "Read " shown-path
                           (cond (limit (format " (lines %d to %d)"
                                                (or offset 1)
                                                (+ (or offset 1) limit -1)))
                                 (offset (format " (from line %d)" offset)))))
                  ("Grep" (format "Searched %s for %S" shown-path pattern))
                  (_ (format "Listed %s in %s" pattern shown-path))))
      (commandActions
       . (((type . ,(pcase tool
                      ("Read" "read") ("Grep" "search") (_ "listFiles")))
           (command . ,command)
           (name . ,(and path (file-name-nondirectory
                               (directory-file-name path))))
           (path . ,path)
           (query . ,pattern)))))))

(defun codex-ide-claude-items-mcp-name (tool)
  "Return (SERVER . NAME) when TOOL names an MCP tool, else nil."
  (save-match-data
    (when (string-match (rx bos "mcp__" (group (+? anychar)) "__"
                            (group (+ anychar)) eos)
                        tool)
      (cons (match-string 1 tool) (match-string 2 tool)))))

(defun codex-ide-claude-items--fields (tool input)
  "Return the item type and fields of a call to TOOL with INPUT."
  (pcase tool
    ("Bash"
     `((type . "commandExecution") (command . ,(alist-get 'command input))))
    ((or "Read" "Grep" "Glob")
     `((type . "commandExecution")
       ,@(codex-ide-claude-items--look-fields tool input)))
    ((or "Edit" "Write")
     `((type . "fileChange")
       (changes . (,(codex-ide-claude-items--requested-change tool input)))))
    ("WebSearch"
     (let ((query (alist-get 'query input)))
       `((type . "webSearch") (query . ,query)
         (action . ((type . "search") (query . ,query))))))
    ("WebFetch"
     `((type . "webSearch")
       (action . ((type . "openPage") (url . ,(alist-get 'url input))))))
    ((or "Agent" "Task")
     `((type . "collabAgentToolCall") (tool . "spawnAgent")
       (prompt . ,(alist-get 'prompt input))
       (model . ,(alist-get 'model input))))
    (_
     (if-let* ((name (codex-ide-claude-items-mcp-name tool)))
         `((type . "mcpToolCall") (server . ,(car name)) (tool . ,(cdr name))
           (arguments . ,input))
       `((type . "dynamicToolCall") (tool . ,tool) (arguments . ,input))))))

(defun codex-ide-claude-items-start (block)
  "Return the item started by Claude's tool_use BLOCK.
Return nil for a tool that is not shown as an item."
  (let ((tool (alist-get 'name block)))
    (unless (or (member tool codex-ide-claude-items--hidden-tools)
                (codex-ide-claude-items--plan-file-p
                 tool (alist-get 'input block)))
      `((id . ,(alist-get 'id block))
        (status . "inProgress")
        ,@(codex-ide-claude-items--fields tool (alist-get 'input block))))))

;;;; Completing items

(defun codex-ide-claude-items--status (block meta)
  "Return the status of the call whose tool_result is BLOCK with META."
  (cond
   ((equal (alist-get 'decision (alist-get 'permission_decision meta))
           "reject")
    "declined")
   ((codex-ide-claude-items-true-p (alist-get 'is_error block)) "failed")
   (t "completed")))

(defun codex-ide-claude-items--command-result (text status)
  "Return the fields of a command that printed TEXT and ended with STATUS.
Claude puts a failed command's exit code on the first line of its output."
  (save-match-data
    (cond
     ((equal status "declined") nil)
     ((and (equal status "failed")
           (string-match (rx bos "Exit code " (group (+ digit)) (or "\n" eos))
                         text))
      `((exitCode . ,(string-to-number (match-string 1 text)))
        (aggregatedOutput . ,(substring text (match-end 0)))))
     ((equal status "completed")
      `((exitCode . 0) (aggregatedOutput . ,text)))
     (t `((aggregatedOutput . ,text))))))

(defun codex-ide-claude-items--agent-result (text status details)
  "Return the fields of an agent call that ended with STATUS.
DETAILS is its structured result.  Its own report is preferred to TEXT,
which wraps the report in instructions to Claude."
  (let ((agent (or (alist-get 'agentId details) "agent")))
    `((receiverThreadIds . (,agent))
      (agentsStates
       . ((,agent . ((status . ,status)
                     (message
                      . ,(if-let* ((report (alist-get 'content details)))
                             (codex-ide-claude-items-content-text report)
                           text)))))))))

(defun codex-ide-claude-items--result-fields (item text status content details)
  "Return the fields that ITEM's result adds to it.
TEXT, STATUS, CONTENT and DETAILS describe the result."
  (pcase (alist-get 'type item)
    ("commandExecution"
     (codex-ide-claude-items--command-result text status))
    ("fileChange"
     (when-let* (((equal status "completed"))
                 (change (codex-ide-claude-items--made-change details)))
       `((changes . (,change)))))
    ("webSearch"
     `((results . ,(seq-mapcat
                    (lambda (result)
                      (and (consp result) (alist-get 'content result)))
                    (alist-get 'results details)))))
    ("mcpToolCall"
     `((result . ((content . ,(if (stringp content)
                                  `(((type . "text") (text . ,content)))
                                content))))))
    ("collabAgentToolCall"
     (codex-ide-claude-items--agent-result text status details))
    ("dynamicToolCall"
     `((success . ,(if (equal status "completed") t :json-false))
       (contentItems . (((type . "inputText") (text . ,text))))))))

(defun codex-ide-claude-items-complete (item block &optional meta details)
  "Return ITEM completed by Claude's tool_result BLOCK.
META is the result's entry in the message's `tool_result_meta', and
DETAILS its `tool_use_result'."
  (let* ((content (alist-get 'content block))
         (text (codex-ide-claude-items-content-text content))
         (status (codex-ide-claude-items--status block meta))
         ;; Failures report their details as a string.
         (details (and (consp details) details))
         (fields `((status . ,status)
                   ,@(codex-ide-claude-items--result-fields
                      item text status content details)
                   ,@(and (equal status "failed")
                          (not (equal (alist-get 'type item)
                                      "commandExecution"))
                          `((error . ((message . ,text))))))))
    (append fields
            (seq-remove (lambda (field) (assq (car field) fields)) item))))

(provide 'codex-ide-claude-items)

;;; codex-ide-claude-items.el ends here
