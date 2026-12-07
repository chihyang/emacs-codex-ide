;;; codex-ide-session-log.el --- Magit-log-style overview of one Codex session -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; A read-only, magit-log-style map of one Codex session.  Every line has
;; fixed-width columns: a short id, a one-character type (">" prompt, "<"
;; reply, "$" command, ...), the message truncated to fit the window, and how
;; long ago it happened.  Turns are listed in the order they happened, and
;; point starts on the newest.  Each turn shows its prompt and, hanging off
;; it in a tree, its items, ending with its final reply; collapsing it keeps
;; only the prompt and the reply:
;;
;;   > prompt
;;   |-$ command
;;   `-< reply
;;
;; The buffer is rendered from the session graph model built from
;; `thread/read' plus the rollout supplement, the same data that transcript
;; replay uses.  View state (folding, point) lives only in this buffer.  The
;; echo area describes the line at point.
;;
;; Keys: TAB folds a turn and S-TAB every turn, n/p and M-n/M-p move, RET
;; visits the entry in the transcript, SPC/DEL show it in another window and
;; scroll it, w copies it, d shows its changes as a diff, o opens a changed
;; file, f forks before the turn to redo it, g refreshes, and q quits.

;;; Code:

(require 'cl-lib)
(require 'eldoc)
(require 'pp)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-core)
(require 'codex-ide-context)
(require 'codex-ide-diff-data)
(require 'codex-ide-protocol)
(require 'codex-ide-section)
(require 'codex-ide-session)
(require 'codex-ide-session-graph-model)
(require 'codex-ide-thread-history)
(require 'codex-ide-transcript)
(require 'codex-ide-utils)
(require 'codex-ide-window)
(require 'diff-mode)

;; The agents list opens logs, so it is loaded on demand rather than required.
(autoload 'codex-ide-agents "codex-ide-agents" nil t)

(defgroup codex-ide-session-log nil
  "Magit-log-style overview of one Codex session."
  :group 'codex-ide)

;; Column faces follow `magit-log': the id like `magit-hash', the tree like
;; `magit-log-graph', the time like `magit-log-date', and the message in the
;; default face.  Type characters are colored like magit's ref labels.

(defface codex-ide-session-log-id
  '((((class color) (background light)) :foreground "grey60")
    (((class color) (background  dark)) :foreground "grey40")
    (t :inherit shadow))
  "Face for the short id column of the session log, like `magit-hash'."
  :group 'codex-ide-session-log)

(defface codex-ide-session-log-branch
  '((((class color) (background light)) :foreground "grey30")
    (((class color) (background  dark)) :foreground "grey80")
    (t :inherit shadow))
  "Face for the tree connectors, like `magit-log-graph'."
  :group 'codex-ide-session-log)

(defface codex-ide-session-log-time
  '((((class color) (background light))
     :foreground "grey30" :slant normal :weight normal)
    (((class color) (background  dark))
     :foreground "grey80" :slant normal :weight normal)
    (t :inherit shadow))
  "Face for times and other metadata, like `magit-log-date'."
  :group 'codex-ide-session-log)

(defface codex-ide-session-log-prompt
  '((((class color) (background light)) :foreground "SkyBlue4")
    (((class color) (background  dark)) :foreground "LightSkyBlue1")
    (t :weight bold))
  "Face for the prompt type, like `magit-branch-local'."
  :group 'codex-ide-session-log)

(defface codex-ide-session-log-reply
  '((((class color) (background light)) :foreground "DarkOliveGreen4")
    (((class color) (background  dark)) :foreground "DarkSeaGreen2")
    (t :weight bold))
  "Face for the reply type, like `magit-branch-remote'."
  :group 'codex-ide-session-log)

(defface codex-ide-session-log-tool
  '((((class color) (background light)) :foreground "Goldenrod4")
    (((class color) (background  dark)) :foreground "LightGoldenrod2")
    (t :weight bold))
  "Face for command and tool call types, like `magit-tag'."
  :group 'codex-ide-session-log)

(defface codex-ide-session-log-file-change
  '((((class color) (background light)) :foreground "#22aa22")
    (((class color) (background  dark)) :foreground "#448844")
    (t :weight bold))
  "Face for the file change type, like `magit-diffstat-added'."
  :group 'codex-ide-session-log)

(defface codex-ide-session-log-note
  '((t :inherit codex-ide-session-log-branch))
  "Face for reasoning, plan, and other minor types."
  :group 'codex-ide-session-log)

(defface codex-ide-session-log-failure
  '((t :inherit error))
  "Face for the type column of failed entries in the session log."
  :group 'codex-ide-session-log)

(defface codex-ide-session-log-running
  '((t :inherit warning))
  "Face for the type column of running entries in the session log."
  :group 'codex-ide-session-log)

(defcustom codex-ide-session-log-expand-turns t
  "Whether session log turns start expanded, listing every item.
When nil, turns start collapsed to their prompt and final reply; `TAB'
expands one either way."
  :type 'boolean
  :group 'codex-ide-session-log)

(defconst codex-ide-session-log--id-width 7
  "Width of the short id column.")

(defconst codex-ide-session-log--time-width 10
  "Width of the time column.")

(defvar-local codex-ide-session-log--thread-id nil
  "Thread id shown in the current session log buffer.")

(defvar-local codex-ide-session-log--directory nil
  "Working directory of the thread shown in the current session log.")

(defvar-local codex-ide-session-log--graph nil
  "Session graph rendered in the current session log buffer.")

(defvar-local codex-ide-session-log--rendered-width nil
  "Message column width the current session log was rendered with.")

(defvar-local codex-ide-session-log--source-buffer nil
  "Log buffer whose entry the current detail buffer shows.")

(defconst codex-ide-session-log--detail-buffer-name "*Codex Log Entry*"
  "Name of the buffer that shows the session log entry at point.")

;;; Mode

(defvar codex-ide-session-log-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map codex-ide-section-mode-map)
    map)
  "Keymap for `codex-ide-session-log-mode'.")

(define-key codex-ide-session-log-mode-map (kbd "RET") #'codex-ide-session-log-visit)
(define-key codex-ide-session-log-mode-map (kbd "SPC") #'codex-ide-session-log-show-or-scroll-up)
(define-key codex-ide-session-log-mode-map (kbd "DEL") #'codex-ide-session-log-show-or-scroll-down)
(define-key codex-ide-session-log-mode-map (kbd "S-SPC") #'codex-ide-session-log-show-or-scroll-down)
(define-key codex-ide-session-log-mode-map (kbd "n") #'codex-ide-session-log-next)
(define-key codex-ide-session-log-mode-map (kbd "p") #'codex-ide-session-log-previous)
(define-key codex-ide-session-log-mode-map (kbd "M-n") #'codex-ide-session-log-next-turn)
(define-key codex-ide-session-log-mode-map (kbd "M-p") #'codex-ide-session-log-previous-turn)
(define-key codex-ide-session-log-mode-map (kbd "g") #'codex-ide-session-log-refresh)
(define-key codex-ide-session-log-mode-map (kbd "f") #'codex-ide-session-log-fork)
(define-key codex-ide-session-log-mode-map (kbd "w") #'codex-ide-session-log-copy)
(define-key codex-ide-session-log-mode-map (kbd "d") #'codex-ide-session-log-diff)
(define-key codex-ide-session-log-mode-map (kbd "o") #'codex-ide-session-log-visit-file)
(define-key codex-ide-session-log-mode-map (kbd "TAB") #'codex-ide-session-log-toggle-turn)
;; S-TAB folds the whole buffer, as in Magit, Org, and outline-mode.
(define-key codex-ide-session-log-mode-map (kbd "<backtab>") #'codex-ide-session-log-toggle-all-turns)
(define-key codex-ide-session-log-mode-map (kbd "<S-tab>") #'codex-ide-session-log-toggle-all-turns)
(define-key codex-ide-session-log-mode-map (kbd "C-c C-a") #'codex-ide-agents)

(define-derived-mode codex-ide-session-log-mode codex-ide-section-mode
  "Codex-Log"
  "Major mode for the magit-log-style overview of one Codex session.

\\{codex-ide-session-log-mode-map}"
  (setq-local revert-buffer-function #'codex-ide-session-log--revert)
  ;; Describe the line at point in the echo area, so the type column is
  ;; learned by moving around.
  (add-hook 'eldoc-documentation-functions #'codex-ide-session-log--eldoc nil t)
  (eldoc-mode 1)
  (add-hook 'window-size-change-functions
            #'codex-ide-session-log--handle-window-size-change nil t))

(define-derived-mode codex-ide-session-log-detail-mode special-mode
  "Codex-Log-Entry"
  "Major mode for showing one session log entry.")

;;; Summaries

(defun codex-ide-session-log--line-property (property)
  "Return PROPERTY of the log line at point."
  (get-text-property (line-beginning-position) property))

(defun codex-ide-session-log--one-line (text)
  "Return TEXT collapsed onto one line, or nil when it is empty."
  (when (stringp text)
    (let ((line (string-trim (replace-regexp-in-string "[ \t\n\r]+" " " text))))
      (unless (string-empty-p line)
        line))))

(defun codex-ide-session-log--change-kind (change)
  "Return the kind of file CHANGE as a string."
  (let ((kind (alist-get 'kind change)))
    (cond
     ((stringp kind) kind)
     ((listp kind) (or (alist-get 'type kind) "change"))
     (t "change"))))

(defun codex-ide-session-log--reasoning-text (item)
  "Return the readable text of reasoning ITEM, or nil.
Its summary and content are lists of strings or of text parts."
  (let ((parts (or (alist-get 'summary item) (alist-get 'content item))))
    (when (stringp parts)
      (setq parts (list parts)))
    (let ((text (mapconcat
                 (lambda (part)
                   (cond
                    ((stringp part) part)
                    ((listp part)
                     (or (codex-ide--thread-read--message-text part) ""))
                    (t "")))
                 (and (listp parts) parts)
                 "\n")))
      (unless (string-empty-p (string-trim text))
        text))))

(defun codex-ide-session-log--command-text (item)
  "Return the command of command ITEM as the transcript shows it.
Shell wrappers such as \"/bin/bash -lc ...\" are removed."
  (let ((command (alist-get 'command item)))
    (or (codex-ide--display-command-string command)
        (if (listp command)
            (mapconcat (lambda (part) (format "%s" part)) command " ")
          (format "%s" command)))))

(defun codex-ide-session-log--message-text (node)
  "Return the text of message NODE as the transcript shows it.
Prompts lose the Emacs context block that codex-ide sends ahead of them."
  (let ((text (codex-ide--thread-read--message-text
               (codex-ide-graph-node-raw node))))
    (if (and (stringp text)
             (eq (codex-ide-graph-node-type node) 'user-message))
        (string-trim (codex-ide--strip-emacs-context-prefix text))
      text)))

(defun codex-ide-session-log--item-text (node)
  "Return the content of graph NODE as text, or nil when it has none.
This is what the log line summarizes and what `w' copies: a message's
text, a command, the changed paths (one per line), a search query, and so
on."
  (let ((item (codex-ide-graph-node-raw node)))
    (pcase (codex-ide-graph-node-type node)
      ((or 'user-message 'assistant-message 'plan 'hook-prompt)
       (codex-ide-session-log--message-text node))
      ('reasoning (codex-ide-session-log--reasoning-text item))
      ('command (codex-ide-session-log--command-text item))
      ('file-change
       (string-join (delq nil (mapcar (lambda (change)
                                        (alist-get 'path change))
                                      (alist-get 'changes item)))
                    "\n"))
      ('mcp-tool-call
       (format "%s.%s"
               (or (alist-get 'server item) "mcp")
               (or (alist-get 'tool item) "tool")))
      ((or 'dynamic-tool-call 'collab-tool-call 'function-call-output)
       (or (alist-get 'tool item) (alist-get 'name item)))
      ('agent-tool-call
       (string-join (cons (or (alist-get 'tool item) "agent")
                          (alist-get 'receiverThreadIds item))
                    " "))
      ('web-search (alist-get 'query item))
      ((or 'image-view 'image-generation)
       (or (alist-get 'path item) (alist-get 'savedPath item)))
      (_ nil))))

(defun codex-ide-session-log-item-summary (node)
  "Return a one-line summary of graph NODE.
The type column already says what kind of entry NODE is, so the summary
holds only its content."
  (or (codex-ide-session-log--one-line (codex-ide-session-log--item-text node))
      (and (eq (codex-ide-graph-node-type node) 'compaction)
           "context compacted")
      (format "%s" (or (codex-ide-graph-node-property node :raw-type)
                       (codex-ide-graph-node-type node)))))

(defconst codex-ide-session-log-types
  '((user-message ">" codex-ide-session-log-prompt "prompt")
    (hook-prompt ">" codex-ide-session-log-prompt "hook prompt")
    (assistant-message "<" codex-ide-session-log-reply "Codex message")
    (reasoning "~" codex-ide-session-log-note "reasoning")
    (plan "=" codex-ide-session-log-note "plan update")
    (command "$" codex-ide-session-log-tool "shell command")
    (file-change "+" codex-ide-session-log-file-change "file change")
    (mcp-tool-call "@" codex-ide-session-log-tool "MCP tool call")
    (dynamic-tool-call "@" codex-ide-session-log-tool "tool call")
    (collab-tool-call "@" codex-ide-session-log-tool "tool call")
    (function-call-output "@" codex-ide-session-log-tool "tool output")
    (agent-tool-call "&" codex-ide-session-log-tool "sub-agent call")
    (subagent-activity "&" codex-ide-session-log-tool "sub-agent activity")
    (web-search "?" codex-ide-session-log-tool "web search")
    (image-view "#" codex-ide-session-log-tool "image view")
    (image-generation "#" codex-ide-session-log-tool "image generation")
    (compaction "^" codex-ide-session-log-note "context compaction"))
  "Alist mapping graph node types to their type character, face, and label.
The label names the type in the echo area.  Other types use \".\" in
`codex-ide-session-log-note'.")

(defun codex-ide-session-log-type-character (node)
  "Return the type column character for NODE."
  (or (cadr (assq (codex-ide-graph-node-type node)
                  codex-ide-session-log-types))
      "."))

(defun codex-ide-session-log-type-label (node)
  "Return the plain-language name of NODE's type."
  (or (nth 3 (assq (codex-ide-graph-node-type node)
                   codex-ide-session-log-types))
      "other item"))

(defun codex-ide-session-log-type-face (node)
  "Return the face of NODE's type character.
Failed and running entries use the failure and running faces."
  (or (codex-ide-session-log--status-face
       (codex-ide-graph-node-property node :status))
      (nth 2 (assq (codex-ide-graph-node-type node)
                   codex-ide-session-log-types))
      'codex-ide-session-log-note))

(defun codex-ide-session-log-short-id (id)
  "Return ID shortened to its last seven letters and digits.
Codex ids are UUIDv7 values or prefixed ones such as \"call_...\", whose
leading characters are shared timestamps or prefixes, so the tail is what
tells them apart."
  (let ((alnum (replace-regexp-in-string "[^[:alnum:]]" "" (or id ""))))
    (substring alnum (max 0 (- (length alnum)
                               codex-ide-session-log--id-width)))))

(defun codex-ide-session-log-age (timestamp &optional now)
  "Return how long ago TIMESTAMP was, as \"3 days\", or nil.
TIMESTAMP is in seconds or milliseconds since the epoch.  NOW defaults to
the current time."
  (when (numberp timestamp)
    (let* ((seconds (float-time (codex-ide--human-time-normalize timestamp)))
           (age (max 0 (- (or now (float-time)) seconds)))
           (unit (seq-find (lambda (unit) (>= age (cdr unit)))
                           '(("year" . 31536000) ("month" . 2592000)
                             ("week" . 604800) ("day" . 86400)
                             ("hour" . 3600) ("minute" . 60)
                             ("second" . 0))))
           (count (if (zerop (cdr unit))
                      (floor age)
                    (floor age (cdr unit)))))
      (format "%d %s%s" count (car unit) (if (= count 1) "" "s")))))

(defun codex-ide-session-log--turn-nodes (graph turn)
  "Return the nodes of TURN in GRAPH."
  (mapcar (lambda (id) (codex-ide-graph-node graph id))
          (codex-ide-graph-turn-nodes turn)))

(defun codex-ide-session-log--prompt-node (graph turn)
  "Return the node of TURN in GRAPH that holds its prompt, or nil."
  (seq-find (lambda (node)
              (eq (codex-ide-graph-node-type node) 'user-message))
            (codex-ide-session-log--turn-nodes graph turn)))

(defun codex-ide-session-log--reply-node (graph turn)
  "Return the node of TURN in GRAPH that holds its final reply, or nil."
  (seq-find (lambda (node)
              (eq (codex-ide-graph-node-type node) 'assistant-message))
            (reverse (codex-ide-session-log--turn-nodes graph turn))))

(defun codex-ide-session-log--status-face (status)
  "Return the face that marks STATUS in the type column, or nil."
  (pcase status
    ((or 'failed 'declined 'interrupted) 'codex-ide-session-log-failure)
    ('running 'codex-ide-session-log-running)))

;;; Describing lines

(defun codex-ide-session-log--duration (ms)
  "Return duration MS, in milliseconds, as a short string, or nil."
  (when (and (numberp ms) (>= ms 0))
    (let ((seconds (/ ms 1000.0)))
      (cond
       ((< seconds 60) (format "%.1fs" seconds))
       ((< seconds 3600) (format "%dm %ds" (floor seconds 60)
                                 (mod (floor seconds) 60)))
       (t (format "%dh %dm" (floor seconds 3600)
                  (mod (floor seconds 60) 60)))))))

(defun codex-ide-session-log--describe (heading status raw &rest facts)
  "Join HEADING, STATUS, FACTS, and RAW's duration into a description.
STATUS is a graph status symbol and RAW the Codex record; nil FACTS are
left out."
  (string-join
   (delq nil
         `(,heading
           ,(and status (symbol-name status))
           ,@facts
           ,(when-let* ((duration (codex-ide-session-log--duration
                                   (alist-get 'durationMs raw))))
              (concat "took " duration))))
   " · "))

(defun codex-ide-session-log--describe-item (node final)
  "Return the echo-area description of item NODE.
FINAL non-nil means NODE is its turn's final reply."
  (let* ((raw (codex-ide-graph-node-raw node))
         (exit-code (alist-get 'exitCode raw))
         (changes (alist-get 'changes raw)))
    (codex-ide-session-log--describe
     (format "%s %s (%s)"
             (codex-ide-session-log-type-character node)
             (if final "final reply" (codex-ide-session-log-type-label node))
             (or (alist-get 'type raw) "unknown type"))
     (codex-ide-graph-node-property node :status)
     raw
     (when (numberp exit-code) (format "exit %d" exit-code))
     (when (and (listp changes) changes)
       (format "%d file%s" (length changes) (if (cdr changes) "s" ""))))))

(defun codex-ide-session-log--describe-turn (graph turn)
  "Return the echo-area description of TURN in GRAPH."
  (let ((count (length (seq-remove
                        (lambda (node)
                          (eq (codex-ide-graph-node-type node) 'user-message))
                        (codex-ide-session-log--turn-nodes graph turn)))))
    (codex-ide-session-log--describe
     "> prompt (turn)"
     (codex-ide-graph-turn-status turn)
     (codex-ide-graph-turn-raw turn)
     (format "%d item%s" count (if (= count 1) "" "s")))))

(defun codex-ide-session-log-describe-line (&optional position)
  "Return a description of the log line at POSITION, or nil.
It names the line's type character, the Codex item type behind it, and its
status, so the type column can be read without a legend."
  (save-excursion
    (when position (goto-char position))
    (when-let* ((graph codex-ide-session-log--graph)
                (turn (codex-ide-session-log--turn-at-point)))
      (if-let* ((node (codex-ide-session-log--node-at-point)))
          (codex-ide-session-log--describe-item
           node
           (eq node (codex-ide-session-log--reply-node graph turn)))
        (codex-ide-session-log--describe-turn graph turn)))))

(defun codex-ide-session-log--eldoc (&rest _)
  "Return the description of the log line at point for eldoc."
  (codex-ide-session-log-describe-line))

(defun codex-ide-session-log--help-echo (window _object position)
  "Return the description of the log line at POSITION in WINDOW."
  (with-current-buffer (window-buffer window)
    (codex-ide-session-log-describe-line position)))

;;; Rendering

(defun codex-ide-session-log--indicator-width ()
  "Return the width the section fold indicator takes on a heading."
  (if (display-graphic-p) 0 2))

(defun codex-ide-session-log--window-width ()
  "Return the width of the window showing the current buffer."
  (if-let* ((window (get-buffer-window (current-buffer) t)))
      (window-max-chars-per-line window)
    (frame-width)))

(defun codex-ide-session-log--message-width ()
  "Return the width of the message column for the current window."
  (max 20 (- (codex-ide-session-log--window-width)
             (codex-ide-session-log--indicator-width)
             codex-ide-session-log--id-width 1
             1 1
             1 codex-ide-session-log--time-width
             1)))

(cl-defun codex-ide-session-log-format-line
    (&key id type type-face message time (branch "") (width 60))
  "Return one log line with fixed-width columns.
ID is shown shortened.  TYPE is the one-character type in TYPE-FACE,
preceded by BRANCH, the tree connector that hangs the line off its turn.
MESSAGE follows the type and is truncated with \"...\" so that the branch
and message together take WIDTH.  TIME is right-aligned."
  (let ((message-width (max 1 (- width (string-width branch)))))
    (concat
     (propertize (string-pad (codex-ide-session-log-short-id id)
                             codex-ide-session-log--id-width)
                 'face 'codex-ide-session-log-id)
     " "
     (propertize branch 'face 'codex-ide-session-log-branch)
     (propertize type 'face (or type-face 'codex-ide-session-log-note))
     " "
     (string-pad (truncate-string-to-width (or message "")
                                           message-width nil nil "...")
                 message-width)
     " "
     (propertize (string-pad (or time "") codex-ide-session-log--time-width
                             nil t)
                 'face 'codex-ide-session-log-time))))

(defun codex-ide-session-log--turn-line (graph turn width)
  "Return the heading line for TURN in GRAPH with message WIDTH."
  (let ((raw (codex-ide-graph-turn-raw turn))
        (prompt (codex-ide-session-log--prompt-node graph turn)))
    (codex-ide-session-log-format-line
     :id (codex-ide-graph-turn-id turn)
     :type ">"
     :type-face (or (codex-ide-session-log--status-face
                     (codex-ide-graph-turn-status turn))
                    'codex-ide-session-log-prompt)
     :message (if prompt
                  (codex-ide-session-log-item-summary prompt)
                "(no prompt)")
     :time (codex-ide-session-log-age (or (alist-get 'startedAt raw)
                                          (alist-get 'completedAt raw)))
     :width width)))

(defun codex-ide-session-log--item-line (node width last)
  "Return the line for item NODE with message WIDTH.
LAST non-nil means NODE ends its turn's branch."
  (concat
   (make-string (codex-ide-session-log--indicator-width) ?\s)
   (codex-ide-session-log-format-line
    :id (codex-ide-graph-node-property node :item-id)
    :type (codex-ide-session-log-type-character node)
    :type-face (codex-ide-session-log-type-face node)
    :message (codex-ide-session-log-item-summary node)
    :branch (if last "`-" "|-")
    :width width)))

(defun codex-ide-session-log--line-properties (turn-id &optional node-id)
  "Return text properties marking a line of TURN-ID and NODE-ID."
  (append
   (list 'codex-ide-session-log-turn turn-id
         'codex-ide-session-log-node node-id)
   ;; Turn headings keep the section's own `help-echo'; eldoc still
   ;; describes them in the echo area.
   (when node-id
     (list 'help-echo #'codex-ide-session-log--help-echo))))

(defun codex-ide-session-log--silent-p (node)
  "Return non-nil when NODE has nothing readable to list.
Reasoning is usually stored encrypted with an empty summary; such items stay
in the graph and in the turn's detail view but get no log line."
  (and (eq (codex-ide-graph-node-type node) 'reasoning)
       (not (codex-ide-session-log--reasoning-text
             (codex-ide-graph-node-raw node)))))

(defun codex-ide-session-log--insert-item (node turn-id width last)
  "Insert item NODE of TURN-ID as a line with message WIDTH.
LAST non-nil means NODE ends its turn's branch."
  (let* ((line-start (point))
         (item (codex-ide-section-insert
                'item (codex-ide-graph-node-id node)
                (codex-ide-session-log--item-line node width last)
                #'ignore nil nil '(:interactive-heading nil))))
    ;; Items have no body to fold, so they get no fold indicator; tagging
    ;; the line still lets section navigation find them.
    (add-text-properties
     line-start (point)
     `(codex-ide-section ,item
                         rear-nonsticky (codex-ide-section)
                         ,@(codex-ide-session-log--line-properties
                            turn-id (codex-ide-graph-node-id node))))))

(defun codex-ide-session-log--insert-turn (graph turn width)
  "Insert TURN of GRAPH with message WIDTH.
The turn line shows the prompt and folds the turn's intermediate items; the
final reply follows on its own line, visible while the turn is collapsed."
  (let* ((turn-id (codex-ide-graph-turn-id turn))
         (prompt (codex-ide-session-log--prompt-node graph turn))
         (reply (codex-ide-session-log--reply-node graph turn))
         (start (point)))
    (codex-ide-section-insert
     'turn turn-id
     (codex-ide-session-log--turn-line graph turn width)
     (lambda (_section)
       (let ((items (seq-remove (lambda (node)
                                  (or (memq node (list prompt reply))
                                      (codex-ide-session-log--silent-p node)))
                                (codex-ide-session-log--turn-nodes graph turn))))
         (while items
           ;; Without a reply, the last item ends the branch.
           (codex-ide-session-log--insert-item
            (car items) turn-id width (and (null (cdr items)) (null reply)))
           (setq items (cdr items)))))
     (not codex-ide-session-log-expand-turns))
    (when reply
      (codex-ide-session-log--insert-item reply turn-id width t))
    ;; Item lines already carry their node; mark the turn line.
    (let ((pos start))
      (while (< pos (point))
        (let ((next (next-single-property-change
                     pos 'codex-ide-session-log-turn nil (point))))
          (unless (get-text-property pos 'codex-ide-session-log-turn)
            (add-text-properties
             pos next (codex-ide-session-log--line-properties turn-id)))
          (setq pos next))))))

(defun codex-ide-session-log--thread-title (graph thread-id)
  "Return a one-line display title for THREAD-ID in GRAPH."
  (let ((thread (codex-ide-graph-thread graph thread-id)))
    (or (codex-ide-session-log--one-line (codex-ide-graph-thread-name thread))
        (when-let* ((preview (alist-get 'preview
                                        (codex-ide-graph-thread-raw thread))))
          (codex-ide-session-log--one-line
           (codex-ide--strip-emacs-context-prefix preview)))
        thread-id)))

(defun codex-ide-session-log--render ()
  "Render the current session log buffer from its graph."
  (let* ((inhibit-read-only t)
         (graph codex-ide-session-log--graph)
         (thread-id codex-ide-session-log--thread-id)
         (thread (codex-ide-graph-thread graph thread-id))
         (turns (codex-ide-graph-thread-history graph thread-id))
         (width (codex-ide-session-log--message-width)))
    (erase-buffer)
    (codex-ide-section-reset)
    (setq codex-ide-session-log--rendered-width width)
    (insert (propertize (codex-ide-session-log--thread-title graph thread-id)
                        'face 'bold)
            "\n"
            (propertize
             (format "%d turn%s · %s%s"
                     (length turns)
                     (if (= (length turns) 1) "" "s")
                     thread-id
                     (if-let* ((source (codex-ide-graph-thread-forked-from
                                        thread)))
                         (format " · forked from %s" source)
                       ""))
             'face 'codex-ide-session-log-time)
            "\n\n")
    (if turns
        (dolist (turn turns)
          (codex-ide-session-log--insert-turn graph turn width))
      (insert (propertize "No stored turns yet.\n"
                          'face 'codex-ide-session-log-time)))))

(defun codex-ide-session-log--rerender ()
  "Render the current session log again, keeping folding and point."
  (codex-ide-section-preserve-view-state
   #'codex-ide-session-log--section-identity
   #'codex-ide-session-log--render))

(defun codex-ide-session-log--handle-window-size-change (window)
  "Re-render the log in WINDOW when its message column width changed."
  (with-current-buffer (window-buffer window)
    (when (and (derived-mode-p 'codex-ide-session-log-mode)
               codex-ide-session-log--graph
               (not (eql (codex-ide-session-log--message-width)
                         codex-ide-session-log--rendered-width)))
      (codex-ide-session-log--rerender))))

(defun codex-ide-session-log--section-identity (section)
  "Return a stable identity for SECTION across refreshes."
  (cons (codex-ide-section-type section) (codex-ide-section-value section)))

;;; Loading

(defun codex-ide-session-log--read-graph (session thread-id)
  "Return a session graph for THREAD-ID read through SESSION."
  (codex-ide-graph-from-thread-read
   (codex-ide--thread-read-with-rollout-render-items
    (codex-ide--read-thread session thread-id t))))

(defun codex-ide-session-log--request-session (thread-id directory)
  "Return a live session that can read THREAD-ID in DIRECTORY."
  (or (codex-ide--session-for-thread-id-any thread-id)
      (progn
        (codex-ide--prepare-session-operations)
        (codex-ide--ensure-query-session-for-thread-selection directory))))

(defun codex-ide-session-log--buffer-name (graph thread-id)
  "Return the log buffer name for THREAD-ID in GRAPH."
  (format "*codex-log[%s]*"
          (truncate-string-to-width
           (codex-ide-session-log--thread-title graph thread-id)
           40 nil nil "...")))

(defun codex-ide-session-log--revert (&rest _)
  "Re-read the thread and re-render the session log, keeping view state."
  (let ((session (codex-ide-session-log--request-session
                  codex-ide-session-log--thread-id
                  codex-ide-session-log--directory)))
    (setq codex-ide-session-log--graph
          (codex-ide-session-log--read-graph
           session codex-ide-session-log--thread-id))
    (codex-ide-session-log--rerender)))

(defun codex-ide-session-log--buffer-for-thread (thread-id)
  "Return the live session log buffer for THREAD-ID, or nil."
  (seq-find (lambda (buffer)
              (and (eq (buffer-local-value 'major-mode buffer)
                       'codex-ide-session-log-mode)
                   (equal (buffer-local-value 'codex-ide-session-log--thread-id
                                              buffer)
                          thread-id)))
            (buffer-list)))

(defun codex-ide-session-log-show-thread (thread-id directory &optional graph)
  "Show the session log for THREAD-ID in DIRECTORY and return its buffer.
GRAPH is the session graph to show; it is read from Codex when nil.  The
thread's log buffer is reused when it exists and re-rendered from GRAPH."
  (let* ((directory (file-name-as-directory (expand-file-name directory)))
         (graph (or graph
                    (codex-ide-session-log--read-graph
                     (codex-ide-session-log--request-session thread-id directory)
                     thread-id)))
         ;; Threads can share a title, so buffers are matched by thread id.
         (buffer (or (codex-ide-session-log--buffer-for-thread thread-id)
                     (generate-new-buffer
                      (codex-ide-session-log--buffer-name graph thread-id)))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'codex-ide-session-log-mode)
        (codex-ide-session-log-mode))
      (setq default-directory directory
            codex-ide-session-log--thread-id thread-id
            codex-ide-session-log--directory directory
            codex-ide-session-log--graph graph))
    ;; Display first, so the message column fits the window it is shown in.
    (codex-ide-display-buffer buffer nil :select t)
    (with-current-buffer buffer
      (codex-ide-session-log--rerender)
      (when (bobp)
        (codex-ide-session-log--goto-newest-turn)))
    buffer))

(defun codex-ide-session-log--goto-newest-turn ()
  "Move point to the heading of the newest turn, which is listed last."
  (when-let* ((section (car (last (codex-ide-session-log--turn-sections)))))
    (goto-char (codex-ide-section-heading-start section))))

(defun codex-ide-session-log--target ()
  "Return (THREAD-ID . DIRECTORY) for the session log command."
  (cond
   ((derived-mode-p 'codex-ide-agents-mode)
    (let ((row-id (tabulated-list-get-id)))
      (unless (and (stringp (car-safe row-id)) (stringp (cdr-safe row-id)))
        (user-error "No Codex session at point"))
      row-id))
   ((derived-mode-p 'codex-ide-session-log-mode)
    (cons codex-ide-session-log--thread-id codex-ide-session-log--directory))
   (t
    (let ((session (codex-ide--session-for-buffer (current-buffer))))
      (unless (and session (codex-ide-session-thread-id session))
        (user-error "This buffer has no Codex session with a thread"))
      (cons (codex-ide-session-thread-id session)
            (codex-ide-session-directory session))))))

;;;###autoload
(defun codex-ide-session-log ()
  "Show a magit-log-style overview of the Codex session at point.
In a session buffer, show that session; in the agents list, show the
session on the current row.  A log that is already open is shown as it is,
without reading the session again; \\<codex-ide-session-log-mode-map>\\[codex-ide-session-log-refresh] in the log refreshes it."
  (interactive)
  (let ((target (codex-ide-session-log--target)))
    (if-let* ((buffer (codex-ide-session-log--buffer-for-thread (car target))))
        (progn
          (codex-ide-display-buffer buffer nil :select t)
          buffer)
      (codex-ide-session-log-show-thread (car target) (cdr target)))))

;;; Commands

(defun codex-ide-session-log-refresh ()
  "Re-read the session and refresh the log."
  (interactive)
  (revert-buffer))

(defun codex-ide-session-log--node-at-point ()
  "Return the graph node at point, or nil."
  (when-let* ((id (codex-ide-session-log--line-property
                   'codex-ide-session-log-node)))
    (codex-ide-graph-node codex-ide-session-log--graph id)))

(defun codex-ide-session-log--turns ()
  "Return the turns the current log shows, in order."
  (codex-ide-graph-thread-history codex-ide-session-log--graph
                                  codex-ide-session-log--thread-id))

(defun codex-ide-session-log--turn-at-point ()
  "Return the turn record at point, or nil."
  (when-let* ((id (codex-ide-session-log--line-property
                   'codex-ide-session-log-turn)))
    (seq-find (lambda (turn) (equal (codex-ide-graph-turn-id turn) id))
              (codex-ide-session-log--turns))))

(defun codex-ide-session-log--transcript-position (session turn-id)
  "Return the transcript marker where TURN-ID starts in SESSION, or nil."
  (when-let* ((entry (seq-find
                      (lambda (entry) (equal (plist-get entry :turn-id) turn-id))
                      (codex-ide--turn-start-index session)))
              (marker (plist-get entry :marker)))
    (and (marker-buffer marker) marker)))

(defun codex-ide-session-log-visit ()
  "Visit the entry at point in the session transcript.
On an item line, go to that item; on a turn line, or when the item is not
in the transcript, go to the turn's prompt text, just after its \"> \".
Resume the session first when it is not open."
  (interactive)
  (let* ((turn (or (codex-ide-session-log--turn-at-point)
                   (user-error "No turn at point")))
         (turn-id (codex-ide-graph-turn-id turn))
         (node (codex-ide-session-log--node-at-point))
         (session (codex-ide--show-or-resume-thread
                   codex-ide-session-log--thread-id
                   codex-ide-session-log--directory))
         (buffer (codex-ide-session-buffer session))
         (item-position
          (and node
               (codex-ide--transcript-item-position
                buffer (codex-ide-graph-node-property node :item-id))))
         (turn-position (codex-ide-session-log--transcript-position
                         session turn-id))
         (position (or item-position
                       (and turn-position
                            (with-current-buffer buffer
                              (codex-ide--transcript-prompt-text-position
                               turn-position))))))
    (pop-to-buffer buffer)
    (cond
     ((null position)
      (message "Turn %s is not in the transcript (older than the restored turns)"
               turn-id))
     (t
      (goto-char position)
      (recenter 0)
      (when (and node (not item-position))
        (message "This item is not in the transcript; showing its turn"))))))

(defun codex-ide-session-log--previous (element list)
  "Return the element before ELEMENT in LIST, or nil."
  (cadr (memq element (reverse list))))

(defun codex-ide-session-log--seed-prompt (session text)
  "Put TEXT in SESSION's prompt for editing, with point at its end."
  (codex-ide--ensure-input-prompt session)
  (codex-ide--replace-current-input session (or text ""))
  (let ((buffer (codex-ide-session-buffer session)))
    (with-current-buffer buffer
      (goto-char (codex-ide--input-end-position session))
      (dolist (window (get-buffer-window-list buffer nil t))
        (set-window-point window (point))))))

(defun codex-ide-session-log-fork ()
  "Fork the session just before the turn at point, to redo that turn.
On a turn line or any of its item lines, the new session keeps every turn
before that turn, and its prompt holds the turn's prompt, ready to edit and
send.  Before the first turn there is nothing to keep, so a new session
starts instead."
  (interactive)
  (let* ((turn (or (codex-ide-session-log--turn-at-point)
                   (user-error "No turn at point")))
         (previous (codex-ide-session-log--previous
                    turn (codex-ide-session-log--turns)))
         (thread-id codex-ide-session-log--thread-id)
         (directory codex-ide-session-log--directory)
         (prompt (codex-ide-session-log--prompt-node
                  codex-ide-session-log--graph turn))
         (text (and prompt (codex-ide-session-log--message-text prompt))))
    (when (y-or-n-p
           (format "Fork before turn \"%s\" to edit its prompt? "
                   (truncate-string-to-width
                    (or (codex-ide-session-log--one-line text)
                        (codex-ide-graph-turn-id turn))
                    40 nil nil "...")))
      (let ((session
             (if previous
                 (codex-ide--show-or-resume-thread
                  (codex-ide--fork-thread-id
                   (codex-ide-session-log--request-session thread-id directory)
                   thread-id
                   :last-turn-id (codex-ide-graph-turn-id previous))
                  directory)
               (let ((default-directory directory))
                 (codex-ide--start-session 'new)))))
        (codex-ide-session-log--seed-prompt session text)
        (message (if previous
                     "Forked %s before this turn; edit the prompt and send it"
                   "Started a new session for %s; edit the prompt and send it")
                 (codex-ide-session-log-short-id thread-id))
        session))))

(defun codex-ide-session-log-copy (&optional id)
  "Copy the entry at point to the kill ring, doing what you mean.
With an active region, copy the region.  On a turn line, copy its prompt;
on an item line, copy the item's content: a message's text, a command, the
changed paths, a search query, and so on.  With prefix argument ID, copy
the entry's full Codex id instead."
  (interactive "P")
  (if (use-region-p)
      (call-interactively #'kill-ring-save)
    (let* ((node (codex-ide-session-log--node-at-point))
           (turn (or (codex-ide-session-log--turn-at-point)
                     (user-error "No entry at point")))
           (entry (or node (codex-ide-session-log--prompt-node
                            codex-ide-session-log--graph turn)))
           (text (cond
                  (id (if node
                          (codex-ide-graph-node-property node :item-id)
                        (codex-ide-graph-turn-id turn)))
                  (entry (codex-ide-session-log--item-text entry)))))
      (when (or (null text) (string-empty-p (string-trim text)))
        (user-error "Nothing to copy here"))
      (kill-new text)
      (message "Copied %s"
               (truncate-string-to-width
                (or (codex-ide-session-log--one-line text) text)
                60 nil nil "...")))))

(defconst codex-ide-session-log--diff-buffer-name "*Codex Log Diff*"
  "Name of the buffer that shows the changes of a session log entry.")

(defun codex-ide-session-log--file-change-at-point ()
  "Return the file change node at point, or nil."
  (when-let* ((node (codex-ide-session-log--node-at-point)))
    (and (eq (codex-ide-graph-node-type node) 'file-change) node)))

(defun codex-ide-session-log-diff ()
  "Show the changes of the entry at point in a `diff-mode' buffer.
On a file change line, show that change; on a turn's line, show every
change the turn made.  The diff comes from the stored session, so the
session need not be open, and the diff buffer's commands work as usual:
\\<diff-mode-shared-map>\\[diff-goto-source] visits the changed line and \\[quit-window] closes it."
  (interactive)
  (let* ((turn (codex-ide-session-log--turn-at-point))
         (change (codex-ide-session-log--file-change-at-point))
         (_ (unless (and turn (or change
                                  (not (codex-ide-session-log--node-at-point))))
              (user-error "Not on a turn or a file change")))
         (text (if change
                   (codex-ide--file-change-diff-text
                    (codex-ide-graph-node-raw change))
                 (codex-ide--combine-diff-texts
                  (codex-ide--turn-file-change-diff-texts
                   (codex-ide-graph-turn-to-raw
                    codex-ide-session-log--graph turn)))))
         (directory codex-ide-session-log--directory)
         (buffer (get-buffer-create codex-ide-session-log--diff-buffer-name)))
    (when (or (null text) (string-empty-p (string-trim text)))
      (user-error (if change
                      "This change has no stored diff"
                    "This turn changed no files")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert text "\n"))
      ;; Read-only before `diff-mode', which then turns on its read-only
      ;; keys, such as q to quit and n/p to move between hunks.
      (setq buffer-read-only t)
      (diff-mode)
      ;; File names in the diff are relative to the session's directory.
      (setq default-directory directory)
      (set-buffer-modified-p nil)
      (goto-char (point-min)))
    (codex-ide-display-buffer
     buffer codex-ide--display-buffer-other-window-pop-up-action :select t)))

(defun codex-ide-session-log--change-line (change)
  "Return the first changed line of file CHANGE, from its diff, or nil."
  (let ((diff (alist-get 'diff change)))
    (when (and (stringp diff)
               (string-match "^@@ -[0-9,]+ \\+\\([0-9]+\\)" diff))
      (string-to-number (match-string 1 diff)))))

(defun codex-ide-session-log-visit-file ()
  "Open the file that the change at point touched, at its first change.
When the change touched several files, choose one with the picker that `@'
mentions use, limited to those files."
  (interactive)
  (let* ((node (or (codex-ide-session-log--file-change-at-point)
                   (user-error "Not on a file change")))
         (directory codex-ide-session-log--directory)
         (changes (seq-filter (lambda (change)
                                (stringp (alist-get 'path change)))
                              (alist-get 'changes
                                         (codex-ide-graph-node-raw node))))
         (path-of (lambda (change)
                    (expand-file-name (alist-get 'path change) directory)))
         (change
          (if (cdr changes)
              (codex-ide-read-entry
               "Visit changed file: " changes
               :name (lambda (change)
                       (file-relative-name (funcall path-of change) directory))
               :annotation
               (lambda (change)
                 (format "  [%s%s]"
                         (codex-ide-session-log--change-kind change)
                         (if (file-exists-p (funcall path-of change))
                             ""
                           ", missing"))))
            (or (car changes) (user-error "This change names no file"))))
         (path (and change (funcall path-of change))))
    (unless path
      (user-error "No file chosen"))
    (unless (file-exists-p path)
      (user-error "%s no longer exists" (abbreviate-file-name path)))
    (pop-to-buffer (find-file-noselect path))
    (when-let* ((line (codex-ide-session-log--change-line change)))
      (goto-char (point-min))
      (forward-line (1- line)))))

(defun codex-ide-session-log--detail-text (node)
  "Return the full text shown for item NODE."
  (let ((item (codex-ide-graph-node-raw node)))
    (pcase (codex-ide-graph-node-type node)
      ((or 'user-message 'assistant-message 'plan 'hook-prompt)
       (codex-ide-session-log--message-text node))
      ('reasoning (codex-ide-session-log--reasoning-text item))
      ('command
       (concat "$ " (codex-ide-session-log--command-text item) "\n"
               (if-let* ((cwd (alist-get 'cwd item))) (format "in %s\n" cwd) "")
               (if-let* ((code (alist-get 'exitCode item)))
                   (format "exit %s\n" code)
                 "")
               "\n"
               (or (alist-get 'aggregatedOutput item) "")))
      ('file-change
       (mapconcat
        (lambda (change)
          (concat (format "%s %s\n"
                          (codex-ide-session-log--change-kind change)
                          (or (alist-get 'path change) "unknown"))
                  (or (alist-get 'diff change) "")))
        (alist-get 'changes item)
        "\n"))
      (_ (pp-to-string item)))))

(defun codex-ide-session-log--turn-detail-text (turn)
  "Return the full text shown for TURN: every item, in order."
  (mapconcat
   (lambda (node)
     (concat (propertize (format "%s %s"
                                 (codex-ide-session-log-type-character node)
                                 (codex-ide-session-log-item-summary node))
                         'face 'bold)
             "\n\n"
             (or (codex-ide-session-log--detail-text node) "")
             "\n"))
   (codex-ide-session-log--turn-nodes codex-ide-session-log--graph turn)
   "\n"))

(defun codex-ide-session-log--entry-key ()
  "Return the key of the entry at point: a node id or a turn id."
  (or (codex-ide-session-log--line-property 'codex-ide-session-log-node)
      (codex-ide-session-log--line-property 'codex-ide-session-log-turn)))

(defun codex-ide-session-log--show-entry ()
  "Show the entry at point in the detail buffer and return its window."
  (let* ((log-buffer (current-buffer))
         (node (codex-ide-session-log--node-at-point))
         (turn (codex-ide-session-log--turn-at-point))
         (key (codex-ide-session-log--entry-key))
         (text (cond
                (node (codex-ide-session-log--detail-text node))
                (turn (codex-ide-session-log--turn-detail-text turn))
                (t (user-error "No entry at point"))))
         (buffer (get-buffer-create codex-ide-session-log--detail-buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'codex-ide-session-log-detail-mode)
        (codex-ide-session-log-detail-mode))
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (or text ""))
        (goto-char (point-min)))
      (setq codex-ide-session-log--source-buffer (cons log-buffer key)))
    (codex-ide-display-buffer
     buffer codex-ide--display-buffer-other-window-pop-up-action :select nil)))

(defun codex-ide-session-log--shown-window ()
  "Return the detail window when it shows the entry at point, else nil."
  (when-let* ((buffer (get-buffer codex-ide-session-log--detail-buffer-name))
              (window (get-buffer-window buffer)))
    (when (equal (buffer-local-value 'codex-ide-session-log--source-buffer
                                     buffer)
                 (cons (current-buffer) (codex-ide-session-log--entry-key)))
      window)))

(defun codex-ide-session-log--show-or-scroll (scroll)
  "Show the entry at point, or SCROLL its window when already shown."
  (if-let* ((window (codex-ide-session-log--shown-window)))
      (with-selected-window window
        (condition-case nil
            (funcall scroll)
          ((beginning-of-buffer end-of-buffer) (ding))))
    (codex-ide-session-log--show-entry)))

(defun codex-ide-session-log-show-or-scroll-up ()
  "Show the entry at point in another window, or scroll it up."
  (interactive)
  (codex-ide-session-log--show-or-scroll #'scroll-up))

(defun codex-ide-session-log-show-or-scroll-down ()
  "Show the entry at point in another window, or scroll it down."
  (interactive)
  (codex-ide-session-log--show-or-scroll #'scroll-down))

(defun codex-ide-session-log--follow ()
  "Update the detail window, when visible, to the entry at point."
  (when (and (get-buffer-window codex-ide-session-log--detail-buffer-name)
             (codex-ide-session-log--entry-key)
             (not (codex-ide-session-log--shown-window)))
    (codex-ide-session-log--show-entry)))

(defun codex-ide-session-log--before-first-turn-p ()
  "Return non-nil when point is above the first turn."
  (let ((first (car codex-ide-section--root-sections)))
    (and first (< (point) (codex-ide-section-heading-start first)))))

(defun codex-ide-session-log-next ()
  "Move to the next entry, updating the detail window when visible."
  (interactive)
  (if (codex-ide-session-log--before-first-turn-p)
      (goto-char (codex-ide-section-heading-start
                  (car codex-ide-section--root-sections)))
    (codex-ide-section-forward))
  (codex-ide-session-log--follow))

(defun codex-ide-session-log-previous ()
  "Move to the previous entry, updating the detail window when visible."
  (interactive)
  (unless (codex-ide-session-log--before-first-turn-p)
    (codex-ide-section-backward))
  (codex-ide-session-log--follow))

(defun codex-ide-session-log--turn-sections ()
  "Return the turn sections of the current log, in order."
  (seq-filter (lambda (section) (eq (codex-ide-section-type section) 'turn))
              codex-ide-section--root-sections))

(defun codex-ide-session-log--turn-section-at-point ()
  "Return the turn section of the line at point, or nil."
  (when-let* ((turn-id (codex-ide-session-log--line-property
                        'codex-ide-session-log-turn)))
    (seq-find (lambda (section)
                (equal (codex-ide-section-value section) turn-id))
              (codex-ide-session-log--turn-sections))))

(defun codex-ide-session-log-toggle-turn ()
  "Expand or collapse the turn at point, from any of its lines."
  (interactive)
  (let ((section (or (codex-ide-session-log--turn-section-at-point)
                     (user-error "No turn at point"))))
    (goto-char (codex-ide-section-heading-start section))
    (codex-ide-section-toggle section)))

(defun codex-ide-session-log-toggle-all-turns ()
  "Collapse every turn, or expand them all when all are collapsed.
Collapsed turns still show their prompt and final reply.  When the line at
point gets hidden, point moves to its turn."
  (interactive)
  (let ((turns (or (codex-ide-session-log--turn-sections)
                   (user-error "No turns")))
        (current (codex-ide-session-log--turn-section-at-point)))
    (mapc (if (seq-every-p #'codex-ide-section-hidden turns)
              #'codex-ide-section-show
            #'codex-ide-section-hide)
          turns)
    (when (and current (invisible-p (point)))
      (goto-char (codex-ide-section-heading-start current)))))

(defun codex-ide-session-log-next-turn ()
  "Move to the next turn, updating the detail window when visible."
  (interactive)
  (let* ((turns (codex-ide-session-log--turn-sections))
         (current (codex-ide-session-log--turn-section-at-point))
         (next (if current
                   (cadr (memq current turns))
                 (seq-find (lambda (section)
                             (> (codex-ide-section-heading-start section)
                                (point)))
                           turns))))
    (unless next
      (user-error "No next turn"))
    (goto-char (codex-ide-section-heading-start next)))
  (codex-ide-session-log--follow))

(defun codex-ide-session-log-previous-turn ()
  "Move to the start of this turn, or to the previous turn when already there.
Update the detail window when visible."
  (interactive)
  (let* ((turns (codex-ide-session-log--turn-sections))
         (current (codex-ide-session-log--turn-section-at-point))
         (target (cond
                  ((null current) nil)
                  ((< (codex-ide-section-heading-start current)
                      (line-beginning-position))
                   current)
                  (t (codex-ide-session-log--previous current turns)))))
    (unless target
      (user-error "No previous turn"))
    (goto-char (codex-ide-section-heading-start target)))
  (codex-ide-session-log--follow))

;; Eldoc describes the line after these commands too, not only after the
;; motion commands it knows by name.
(eldoc-add-command 'codex-ide-session-log-next
                   'codex-ide-session-log-previous
                   'codex-ide-session-log-next-turn
                   'codex-ide-session-log-previous-turn
                   'codex-ide-session-log-toggle-turn
                   'codex-ide-session-log-toggle-all-turns
                   'codex-ide-session-log-refresh)

(provide 'codex-ide-session-log)

;;; codex-ide-session-log.el ends here
