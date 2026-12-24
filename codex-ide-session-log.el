;;; codex-ide-session-log.el --- Magit-log-style overview of one Codex session -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; A read-only, magit-log-style map of one Codex session.  Every line has
;; fixed-width columns: a short id, the graph, a one-character type (">"
;; prompt, "<" reply, "$" command, ...), the message truncated to fit the
;; window, and how long ago it happened.  Turns are listed in the order they happened, and
;; point starts on the newest.  Each turn shows its prompt and, hanging off
;; it in a tree, its items, ending with its final reply; collapsing it keeps
;; only the prompt and the reply:
;;
;;   * > prompt
;;   | | $ command
;;   | `-< reply
;;
;; The buffer is rendered from the session graph model built from
;; `thread/read', the same data that transcript replay uses; the rollout
;; supplement is parsed only when the app server leaves items out of a turn.  View state (folding, point) lives only in this buffer.  The
;; echo area describes the line at point.
;;
;; Keys: TAB folds a turn and S-TAB every turn, n/p and M-n/M-p move, RET
;; visits the entry in the transcript, SPC/DEL show it in another window and
;; scroll it, w copies it, d shows its changes as a diff, o opens a changed
;; file, f forks before the turn to redo it, g refreshes, and q quits.
;; `l a' draws the session's whole fork family as lanes, as `magit-log-all'
;; draws branches, and `l l' goes back to this session alone.  On the SPC
;; page, j visits the entry in the transcript, s shows the session's detail
;; page, and `l l'/`l a' return to the log, reusing it when it already shows
;; that view.

;;; Code:

(require 'cl-lib)
(require 'eldoc)
(require 'json)
(require 'pp)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-core)
(require 'codex-ide-context)
(require 'codex-ide-diff-data)
(require 'codex-ide-protocol)
(require 'codex-ide-section)
(require 'codex-ide-session)
(require 'codex-ide-session-graph-lanes)
(require 'codex-ide-session-graph-model)
(require 'codex-ide-thread-history)
(require 'codex-ide-transcript)
(require 'codex-ide-utils)
(require 'codex-ide-window)
(require 'diff-mode)
(require 'codex-ide-help)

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

(defface codex-ide-session-log-session
  '((((class color) (background light)) :foreground "SkyBlue4" :weight bold)
    (((class color) (background  dark)) :foreground "LightSkyBlue1" :weight bold)
    (t :weight bold))
  "Face for session names in the session log, like `magit-branch-local'."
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

(defvar-local codex-ide-session-log--all nil
  "Non-nil when the current log shows the session's whole fork family.")

(defvar-local codex-ide-session-log--family-loaded nil
  "Non-nil when the current log's graph holds the session's fork family.
The all view then switches back without reading again; `g' re-reads.")

(defvar-local codex-ide-session-log--thread-ids nil
  "Thread ids the current log draws as lanes when it shows them all.")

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
(define-key codex-ide-session-log-mode-map (kbd "C-c C-a") #'codex-ide-agents)

(defvar codex-ide-session-log-view-map (make-sparse-keymap)
  "Keymap of the session log's views, under `l' as in Magit.")

(define-key codex-ide-session-log-view-map (kbd "l") #'codex-ide-session-log-current)
(define-key codex-ide-session-log-view-map (kbd "a") #'codex-ide-session-log-all)
(define-key codex-ide-session-log-mode-map (kbd "l") codex-ide-session-log-view-map)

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

(define-derived-mode codex-ide-session-log-detail-mode codex-ide-section-mode
  "Codex-Log-Entry"
  "Major mode for the detail page of one session log entry.
Its sections fold like the log's, and RET visits the file or link at
point.

\\{codex-ide-session-log-detail-mode-map}"
  ;; Messages and output read as text, so long lines wrap.
  (setq-local truncate-lines nil
              word-wrap t))

;; Set at top level too, so reloading this file fixes a map made before the
;; page became a section buffer.
(set-keymap-parent codex-ide-session-log-detail-mode-map codex-ide-section-mode-map)
(define-key codex-ide-session-log-detail-mode-map (kbd "RET") #'codex-ide-session-log-detail-visit)
;; `j' jumps to the entry in the transcript; `o' would clash with the log's
;; "open changed file".
(define-key codex-ide-session-log-detail-mode-map (kbd "j") #'codex-ide-session-log-detail-visit-transcript)
(define-key codex-ide-session-log-detail-mode-map (kbd "s") #'codex-ide-session-log-detail-session)
(define-key codex-ide-session-log-detail-mode-map (kbd "l") codex-ide-session-log-view-map)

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

(defun codex-ide-session-log--raw-duration (raw)
  "Return how long Codex record RAW took, in milliseconds, or nil.
Records give it as durationMs, or only as start and completion times."
  (or (alist-get 'durationMs raw)
      (let ((start (alist-get 'startedAtMs raw))
            (end (alist-get 'completedAtMs raw)))
        (and (numberp start) (numberp end) (> end start) (- end start)))))

(defun codex-ide-session-log--status-text (status raw)
  "Return what STATUS and Codex record RAW's exit code say, or nil.
Only the unusual is worth saying: a completed entry and a zero exit code
say nothing, and a failing exit code says how the entry failed."
  (let ((exit-code (alist-get 'exitCode raw)))
    (cond
     ((and (numberp exit-code) (/= exit-code 0))
      (format (if (eq status 'failed) "failed with exit %d" "exit %d")
              exit-code))
     ((memq status '(nil completed)) nil)
     (t (symbol-name status)))))

(defun codex-ide-session-log--base-name (path)
  "Return the last component of PATH, a file or a directory."
  (file-name-nondirectory (directory-file-name path)))

(defun codex-ide-session-log--change-description (change name)
  "Return what file CHANGE did, as (VERB . FILE), or nil without a path.
NAME turns a path into the FILE shown, which for a move names both ends."
  (when-let* ((path (alist-get 'path change))
              ((stringp path)))
    (let* ((kind (alist-get 'kind change))
           (moved (and (listp kind) (alist-get 'move_path kind))))
      (cons (pcase (codex-ide-session-log--change-kind change)
              ("add" "added")
              ("delete" "deleted")
              ("update" (if moved "moved" "edited"))
              (other other))
            (concat (funcall name path)
                    (if (stringp moved)
                        (concat " to " (funcall name moved))
                      ""))))))

(defun codex-ide-session-log--change-facts (changes)
  "Describe file CHANGES by verb and base file name.
Return a list like (\"edited a.el, b.el\" \"added c.el\"), keeping the
order in which each verb first appears."
  (let (groups)
    (dolist (change changes)
      (when-let* ((description (codex-ide-session-log--change-description
                                change #'codex-ide-session-log--base-name))
                  (verb (car description)))
        (if-let* ((group (assoc verb groups)))
            (setcdr group (append (cdr group) (list (cdr description))))
          (setq groups (append groups (list (list verb (cdr description))))))))
    (mapcar (lambda (group)
              (concat (car group) " " (string-join (cdr group) ", ")))
            groups)))

(defun codex-ide-session-log--command-facts (raw &optional link)
  "Describe what command RAW did, from its parsed actions, for its detail page.
Reads, listings, and searches are named, such as \"reads src/a.el\";
other actions add nothing.  LINK, when non-nil, is called with each path,
relative to the command's directory, and returns the text shown for it,
such as a button."
  (let ((name (lambda (path) (if link (funcall link path) path))))
    (delq nil
          (mapcar
           (lambda (action)
             (let ((path (and (stringp (alist-get 'path action))
                              (alist-get 'path action))))
               (pcase (alist-get 'type action)
                 ("read" (concat "reads "
                                 (if path
                                     (funcall name path)
                                   (or (alist-get 'name action) "a file"))))
                 ("listFiles" (if path
                                  (concat "lists " (funcall name path))
                                "lists files"))
                 ("search" (concat "searches"
                                   (when-let* ((query (alist-get 'query action))
                                               ((stringp query)))
                                     (format " %S" query))
                                   (when path
                                     (concat " in " (funcall name path))))))))
           (alist-get 'commandActions raw)))))

(defun codex-ide-session-log--item-facts (node)
  "Return the details that tell item NODE apart, as a list of strings."
  (let ((raw (codex-ide-graph-node-raw node)))
    (pcase (codex-ide-graph-node-type node)
      ('file-change
       (codex-ide-session-log--change-facts (alist-get 'changes raw)))
      ('web-search
       (let ((queries (alist-get 'queries (alist-get 'action raw)))
             (results (length (alist-get 'results raw))))
         (delq nil
               (list (when (cdr queries)
                       (format "%d queries" (length queries)))
                     (when (> results 0)
                       (format "%d result%s" results
                               (if (= results 1) "" "s")))))))
      ((or 'image-view 'image-generation)
       (when-let* ((path (or (alist-get 'path raw) (alist-get 'savedPath raw)))
                   ((stringp path)))
         (list (codex-ide-session-log--base-name path))))
      ('mcp-tool-call
       ;; A failed call says why in its error, or else in its result.
       (when-let* (((equal (alist-get 'status raw) "failed"))
                   (reason
                    (or (alist-get 'message (alist-get 'error raw))
                        (seq-some (lambda (part) (alist-get 'text part))
                                  (alist-get 'content (alist-get 'result raw)))))
                   ((stringp reason)))
         (list (truncate-string-to-width
                (codex-ide-session-log--one-line reason) 80 nil nil "...")))))))

(defun codex-ide-session-log--join (facts)
  "Join the non-nil FACTS into one line, or return nil when there are none."
  (when-let* ((facts (delq nil facts)))
    (string-join facts " · ")))

(defun codex-ide-session-log--started (raw)
  "Return when Codex record RAW started, as a date and time, or nil.
Items give it in milliseconds and turns in seconds."
  (when-let* ((time (codex-ide--human-time-normalize
                     (or (alist-get 'startedAtMs raw)
                         (alist-get 'startedAt raw)))))
    (format-time-string "%Y-%m-%d %H:%M:%S" time)))

(defun codex-ide-session-log--common-fields (status raw)
  "Return the fields every entry has: STATUS and Codex record RAW's times and id.
See `codex-ide-session-log--item-fields' for the form."
  `(("Status" . ,(and status (symbol-name status)))
    ("Error" . ,(let ((error (alist-get 'error raw)))
                  (if (stringp error) error (alist-get 'message error))))
    ("Started" . ,(codex-ide-session-log--started raw))
    ("Duration" . ,(codex-ide-session-log--duration
                (codex-ide-session-log--raw-duration raw)))
    ("Id" . ,(alist-get 'id raw))))

(defun codex-ide-session-log--item-fields (node)
  "Return the metadata of item NODE, as a list of (LABEL . VALUE).
VALUE is a string, possibly of several lines, or nil when NODE has none.
The detail page shows these above NODE's content, and eldoc's doc buffer
shows them alone."
  (let* ((raw (codex-ide-graph-node-raw node))
         (directory codex-ide-session-log--directory)
         (cwd (and (stringp (alist-get 'cwd raw)) (alist-get 'cwd raw)))
         (link (lambda (path &optional line)
                 (let ((full (expand-file-name path directory)))
                   (codex-ide-session-log--file-button
                    (abbreviate-file-name full) full line)))))
    (append
     (pcase (codex-ide-graph-node-type node)
       ('file-change
        `(("Changes"
           . ,(codex-ide-session-log--join-lines
               (mapcar (lambda (change)
                         (when-let* ((description
                                      (codex-ide-session-log--change-description
                                       change
                                       (lambda (path)
                                         (funcall link path
                                                  (codex-ide-session-log--change-line
                                                   change))))))
                           (concat (car description) " " (cdr description))))
                       (alist-get 'changes raw))))))
       ('command
        `(("Command" . ,(codex-ide-session-log--command-text raw))
          ("Directory" . ,(and cwd (funcall link cwd)))
          ("Exit" . ,(when-let* ((code (alist-get 'exitCode raw))
                                 ((numberp code)))
                       (number-to-string code)))
          ("Actions" . ,(codex-ide-session-log--join-lines
                         (codex-ide-session-log--command-facts
                          raw
                          (lambda (path)
                            (funcall link (expand-file-name
                                           path (or cwd directory)))))))))
       ('mcp-tool-call
        `(("Tool" . ,(codex-ide-session-log--item-text node))))
       ('web-search
        `(("Queries" . ,(codex-ide-session-log--join-lines
                         (or (alist-get 'queries (alist-get 'action raw))
                             (list (alist-get 'query raw)))))
          ("Results" . ,(let ((count (length (alist-get 'results raw))))
                          (and (> count 0) (number-to-string count))))))
       ((or 'image-view 'image-generation)
        `(("Path" . ,(when-let* ((path (codex-ide-session-log--item-text node)))
                       (funcall link path))))))
     (codex-ide-session-log--common-fields
      (codex-ide-graph-node-property node :status) raw))))

(defun codex-ide-session-log--turn-fields (graph turn)
  "Return the metadata of TURN in GRAPH, as for `codex-ide-session-log--item-fields'."
  (cons (cons "Items" (codex-ide-session-log--item-count graph turn))
        (codex-ide-session-log--common-fields
         (codex-ide-graph-turn-status turn)
         (codex-ide-graph-turn-raw turn))))

(defun codex-ide-session-log--item-count (graph turn)
  "Return how many items TURN in GRAPH has besides its prompt, as \"3 items\"."
  (let ((count (length (seq-remove
                        (lambda (node)
                          (eq (codex-ide-graph-node-type node) 'user-message))
                        (codex-ide-session-log--turn-nodes graph turn)))))
    (format "%d item%s" count (if (= count 1) "" "s"))))

(defun codex-ide-session-log--join-lines (lines)
  "Join the non-empty strings among LINES with newlines, or return nil."
  (when-let* ((lines (seq-filter (lambda (line)
                                   (and (stringp line)
                                        (not (string-empty-p line))))
                                 lines)))
    (string-join lines "\n")))

(defun codex-ide-session-log--line-doc (thing face echo fields)
  "Return the documentation of a log line, as a plist for eldoc.
THING names the line in FACE, ECHO is the short text for the echo area
or nil when there is nothing to add to THING,
and FIELDS, as for `codex-ide-session-log--item-fields', make the :doc
text for `eldoc-doc-buffer'.  The plist also keeps THING as :name and
FIELDS as :fields, for the detail page."
  (let ((doc (codex-ide-section-fields-text fields)))
    (if echo
        (list :name thing :thing thing :face face :echo echo
              :fields fields :doc doc)
      ;; Eldoc would echo "THING: " with nothing after it, so echo THING
      ;; alone and head the doc buffer with it.
      (let ((name (propertize thing 'face face)))
        (list :name thing :face face :echo name
              :fields fields :doc (concat name "\n" doc))))))

(defun codex-ide-session-log--describe-item (node final)
  "Return the documentation of item NODE, as for `codex-ide-session-log--line-doc'.
FINAL non-nil means NODE is its turn's final reply.  The echo names an
unusual status and what sets NODE apart; when that is nothing, it is
NODE's content, as Flymake echoes a diagnostic's message."
  (let ((raw (codex-ide-graph-node-raw node)))
    (codex-ide-session-log--line-doc
     (if final "final reply" (codex-ide-session-log-type-label node))
     (codex-ide-session-log-type-face node)
     (codex-ide-session-log--join
      (cons (codex-ide-session-log--status-text
             (codex-ide-graph-node-property node :status) raw)
            (or (codex-ide-session-log--item-facts node)
                (when-let* ((text (codex-ide-session-log--one-line
                                   (codex-ide-session-log--item-text node))))
                  (list (truncate-string-to-width text 80 nil nil "..."))))))
     (codex-ide-session-log--item-fields node))))

(defun codex-ide-session-log--describe-turn (graph turn)
  "Return the documentation of TURN in GRAPH.
See `codex-ide-session-log--line-doc'."
  (codex-ide-session-log--line-doc
   "turn" 'codex-ide-session-log-prompt
   (codex-ide-session-log--join
    (list (codex-ide-session-log--status-text
           (codex-ide-graph-turn-status turn) (codex-ide-graph-turn-raw turn))
          (codex-ide-session-log--item-count graph turn)))
   (codex-ide-session-log--turn-fields graph turn)))

(defun codex-ide-session-log-describe-line (&optional position)
  "Return the documentation of the log line at POSITION, or nil.
The value is a plist, as `codex-ide-session-log--line-doc' returns: :name
is the line's type, shown in :face; :echo is a short line of what sets it
apart, such as the files a change touched; :fields and :doc are its full
metadata.  Eldoc shows \"thing: echo\" in the echo area and the doc in
`eldoc-doc-buffer'; `SPC' shows the fields above the entry's content."
  (save-excursion
    (when position (goto-char position))
    (when-let* ((graph codex-ide-session-log--graph)
                (turn (codex-ide-session-log--turn-at-point)))
      (if-let* ((node (codex-ide-session-log--node-at-point)))
          (codex-ide-session-log--describe-item
           node
           (eq node (codex-ide-session-log--reply-node graph turn)))
        (codex-ide-session-log--describe-turn graph turn)))))

(defun codex-ide-session-log--eldoc (callback &rest _)
  "Report the documentation of the log line at point to eldoc's CALLBACK."
  (when-let* ((doc (codex-ide-session-log-describe-line)))
    (funcall callback (plist-get doc :doc)
             :thing (plist-get doc :thing)
             :face (plist-get doc :face)
             :echo (plist-get doc :echo))
    t))

(defun codex-ide-session-log--help-echo (window _object position)
  "Return the keys that act on the log line at POSITION in WINDOW.
Like other Emacs lists, hovering names actions; eldoc describes the line."
  (with-current-buffer (window-buffer window)
    (substitute-command-keys
     (concat "\\<codex-ide-session-log-mode-map>"
             "\\[codex-ide-session-log-visit]: visit in transcript, "
             "\\[codex-ide-session-log-show-or-scroll-up]: show, "
             "\\[codex-ide-session-log-copy]: copy"
             (when (save-excursion
                     (goto-char position)
                     (codex-ide-session-log--file-change-at-point))
               (concat ", \\[codex-ide-session-log-diff]: diff, "
                       "\\[codex-ide-session-log-visit-file]: open file"))))))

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
and message together take WIDTH.  TIME follows, so times start in one
column."
  (let* ((message-width (max 1 (- width (string-width branch))))
         ;; Where times start, after the fold indicator turn lines have.
         (time-column (+ (codex-ide-session-log--indicator-width)
                         codex-ide-session-log--id-width 1
                         (string-width branch) 1 1 message-width 1)))
    (concat
     (propertize (string-pad (codex-ide-session-log-short-id id)
                             codex-ide-session-log--id-width)
                 'face 'codex-ide-session-log-id)
     " "
     (propertize branch 'face 'codex-ide-session-log-branch)
     (propertize type 'face (or type-face 'codex-ide-session-log-note))
     " "
     (truncate-string-to-width (or message "") message-width nil ?\s "...")
     ;; Fonts draw some characters narrower or wider than the columns
     ;; Emacs counts for them, so the time is placed by position, not by
     ;; padding alone.
     (propertize " " 'display `(space :align-to ,time-column))
     (propertize (or time "") 'face 'codex-ide-session-log-time))))

(defun codex-ide-session-log--turn-line (graph row width)
  "Return the heading line for the turn of ROW in GRAPH with message WIDTH.
ROW is a lane row, as `codex-ide-graph-lane-rows' returns; its `:lanes'
are drawn before the type, and its `:names', the sessions that end at the
turn, before the prompt."
  (let* ((turn (plist-get row :turn))
         (raw (codex-ide-graph-turn-raw turn))
         (prompt (codex-ide-session-log--prompt-node graph turn))
         (names (plist-get row :names)))
    (codex-ide-session-log-format-line
     :id (codex-ide-graph-turn-id turn)
     :type ">"
     :type-face (or (codex-ide-session-log--status-face
                     (codex-ide-graph-turn-status turn))
                    'codex-ide-session-log-prompt)
     :branch (or (plist-get row :lanes) "")
     :message (concat
               (when names
                 (concat "("
                         (mapconcat
                          (lambda (name)
                            (propertize name
                                        'face 'codex-ide-session-log-session))
                          names ", ")
                         ") "))
               (if prompt
                   (codex-ide-session-log-item-summary prompt)
                 "(no prompt)"))
     :time (codex-ide-session-log-age (or (alist-get 'startedAt raw)
                                          (alist-get 'completedAt raw)))
     :width width)))

(defun codex-ide-session-log--item-line (node row width last)
  "Return the line for item NODE of the turn of ROW with message WIDTH.
LAST non-nil means NODE ends its turn's branch.  The lanes of ROW pass
by on the left.  The line ends with when NODE started, shown as the
turn's time is."
  (concat
   (make-string (codex-ide-session-log--indicator-width) ?\s)
   (codex-ide-session-log-format-line
    :id (codex-ide-graph-node-property node :item-id)
    :type (codex-ide-session-log-type-character node)
    :type-face (codex-ide-session-log-type-face node)
    :message (codex-ide-session-log-item-summary node)
    :branch (concat (plist-get row :body) (if last "`-" "| "))
    :time (let ((raw (codex-ide-graph-node-raw node)))
            (codex-ide-session-log-age (or (alist-get 'startedAtMs raw)
                                           (alist-get 'startedAt raw))))
    :width width)))

(defun codex-ide-session-log--graph-line (text)
  "Return a line that only draws lanes with TEXT, under the graph column."
  (concat (make-string (+ (codex-ide-session-log--indicator-width)
                          codex-ide-session-log--id-width 1)
                       ?\s)
          (propertize text 'face 'codex-ide-session-log-branch)
          "\n"))

(defun codex-ide-session-log--line-properties (row &optional node-id)
  "Return text properties marking a line of the turn of ROW and NODE-ID."
  (append
   (list 'codex-ide-session-log-turn
         (codex-ide-graph-turn-id (plist-get row :turn))
         'codex-ide-session-log-thread (plist-get row :thread)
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

(defun codex-ide-session-log--insert-item (node row width last)
  "Insert item NODE of the turn of ROW as a line with message WIDTH.
LAST non-nil means NODE ends its turn's branch."
  (let* ((line-start (point))
         (item (codex-ide-section-insert
                'item (codex-ide-graph-node-id node)
                (codex-ide-session-log--item-line node row width last)
                #'ignore nil nil '(:interactive-heading nil))))
    ;; Items have no body to fold, so they get no fold indicator; tagging
    ;; the line still lets section navigation find them.
    (add-text-properties
     line-start (point)
     `(codex-ide-section ,item
                         rear-nonsticky (codex-ide-section)
                         ,@(codex-ide-session-log--line-properties
                            row (codex-ide-graph-node-id node))))))

(defun codex-ide-session-log--insert-turn (graph row width)
  "Insert the turn of lane ROW in GRAPH with message WIDTH.
The turn line shows the prompt and folds the turn's intermediate items; the
final reply follows on its own line, visible while the turn is collapsed."
  (let* ((turn (plist-get row :turn))
         (turn-id (codex-ide-graph-turn-id turn))
         (prompt (codex-ide-session-log--prompt-node graph turn))
         (reply (codex-ide-session-log--reply-node graph turn))
         (start (point)))
    (codex-ide-section-insert
     'turn turn-id
     (codex-ide-session-log--turn-line graph row width)
     (lambda (_section)
       (let ((items (seq-remove (lambda (node)
                                  (or (memq node (list prompt reply))
                                      (codex-ide-session-log--silent-p node)))
                                (codex-ide-session-log--turn-nodes graph turn))))
         (while items
           ;; Without a reply, the last item ends the branch.
           (codex-ide-session-log--insert-item
            (car items) row width (and (null (cdr items)) (null reply)))
           (setq items (cdr items)))))
     (not codex-ide-session-log-expand-turns))
    (when reply
      (codex-ide-session-log--insert-item reply row width t))
    ;; Item lines already carry their node; mark the turn line.
    (let ((pos start))
      (while (< pos (point))
        (let ((next (next-single-property-change
                     pos 'codex-ide-session-log-turn nil (point))))
          (unless (get-text-property pos 'codex-ide-session-log-turn)
            (add-text-properties
             pos next (codex-ide-session-log--line-properties row)))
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

(defun codex-ide-session-log-short-name (title &optional max-width)
  "Return a branch-style short name for a session titled TITLE.
The name is TITLE's first words, lowercased and joined with \"-\", as many
as fit in MAX-WIDTH, 20 by default.  A first word longer than that is cut."
  (let* ((max-width (or max-width 20))
         (words (split-string (downcase title) "[^[:alnum:]]+" t))
         (name (car words)))
    (dolist (word (cdr words))
      (when (and name
                 (<= (+ (string-width name) 1 (string-width word)) max-width))
        (setq name (concat name "-" word))))
    (truncate-string-to-width (or name "") max-width)))

(defun codex-ide-session-log--short-names (graph thread-ids)
  "Return a hash table of short names for THREAD-IDS in GRAPH.
Names that two sessions share get a few characters of their ids, which
are random at the end."
  (let ((names (make-hash-table :test #'equal))
        (counts (make-hash-table :test #'equal)))
    (dolist (thread-id thread-ids)
      (let* ((title (codex-ide-session-log--thread-title graph thread-id))
             (name (codex-ide-session-log-short-name title)))
        (when (or (equal title thread-id) (string-empty-p name))
          (setq name (codex-ide-session-log-short-id thread-id)))
        (puthash thread-id name names)
        (puthash name (1+ (gethash name counts 0)) counts)))
    (dolist (thread-id thread-ids)
      (let ((name (gethash thread-id names)))
        (when (> (gethash name counts) 1)
          (puthash thread-id
                   (format "%s-%s" name (substring thread-id
                                                   (max 0 (- (length thread-id)
                                                             4))))
                   names))))
    names))

(defun codex-ide-session-log--rows ()
  "Return the lane rows the current log draws, as `codex-ide-graph-lane-rows'.
The current view draws its thread's history as one lane."
  (let ((graph codex-ide-session-log--graph)
        (thread-id codex-ide-session-log--thread-id))
    (if (not codex-ide-session-log--all)
        (let ((turns (codex-ide-graph-thread-history graph thread-id)))
          (mapcar (lambda (turn)
                    (list :turn turn :thread thread-id :lanes "* "
                          ;; The lane ends at the last turn's `*'.
                          :body (if (eq turn (car (last turns))) "  " "| ")))
                  turns))
      (let* ((names (codex-ide-session-log--short-names
                     graph codex-ide-session-log--thread-ids))
             (rows (codex-ide-graph-lane-rows
                    graph codex-ide-session-log--thread-ids)))
        (mapcar (lambda (row)
                  (append
                   (when-let* ((ends (plist-get row :ends)))
                     (list :names (mapcar (lambda (thread-id)
                                            (gethash thread-id names))
                                          ends)))
                   row))
                rows)))))

(defun codex-ide-session-log--summary-line (graph thread-id rows)
  "Return the line under the title, for THREAD-ID in GRAPH drawn as ROWS."
  (let ((turns (seq-count (lambda (row) (plist-get row :turn)) rows))
        (sessions (length codex-ide-session-log--thread-ids)))
    (concat
     (format "%d turn%s · " turns (if (= turns 1) "" "s"))
     (if codex-ide-session-log--all
         (format "%d session%s · " sessions (if (= sessions 1) "" "s"))
       "")
     thread-id
     (if-let* ((source (codex-ide-graph-thread-forked-from
                        (codex-ide-graph-thread graph thread-id))))
         (format " · forked from %s" source)
       ""))))

(defun codex-ide-session-log--render ()
  "Render the current session log buffer from its graph."
  (let* ((inhibit-read-only t)
         (graph codex-ide-session-log--graph)
         (thread-id codex-ide-session-log--thread-id)
         (rows (codex-ide-session-log--rows))
         (width (codex-ide-session-log--message-width)))
    (erase-buffer)
    (codex-ide-section-reset)
    (setq codex-ide-session-log--rendered-width width)
    (insert (propertize (codex-ide-session-log--thread-title graph thread-id)
                        'face 'bold)
            "\n"
            (propertize (codex-ide-session-log--summary-line
                         graph thread-id rows)
                        'face 'codex-ide-session-log-time)
            "\n\n")
    (if rows
        (dolist (row rows)
          (if (plist-get row :turn)
              (codex-ide-session-log--insert-turn graph row width)
            (insert (codex-ide-session-log--graph-line
                     (plist-get row :graph)))))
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

(defun codex-ide-session-log--read-graph (session thread-id &optional graph)
  "Return a session graph for THREAD-ID read through SESSION.
With GRAPH, add the thread to it and return it."
  (codex-ide-graph-from-thread-read
   (codex-ide--thread-read-with-rollout-render-items
    (codex-ide--read-thread session thread-id t))
   graph))

(defun codex-ide-session-log--read-fork (session thread-id graph)
  "Add fork THREAD-ID to GRAPH, reading only its turns after its fork point.
The turns are read newest first through SESSION until one the source in
GRAPH already has, which is the fork point.  Return nil, adding nothing,
when THREAD-ID is no fork of a thread in GRAPH or the fork point is not
found."
  (let* ((thread (alist-get 'thread (codex-ide--read-thread
                                     session thread-id nil)))
         (source (alist-get 'forkedFromId thread))
         (source-ids (and source (codex-ide-graph-thread graph source)
                          (mapcar #'codex-ide-graph-turn-id
                                  (codex-ide-graph-thread-history
                                   graph source))))
         (shared (make-hash-table :test #'equal)))
    (dolist (id source-ids)
      (puthash id t shared))
    (when-let* ((source-ids)
                (turns (ignore-errors
                         (codex-ide--list-thread-turns
                          session thread-id
                          :until (lambda (turn)
                                   (gethash (alist-get 'id turn) shared)))))
                (point (alist-get 'id (car turns)))
                ((gethash point shared)))
      ;; The turns before the fork point are the source's; their ids are
      ;; enough to place the fork.
      (codex-ide-graph-add-thread
       graph thread
       :turns (append (mapcar (lambda (id) `((id . ,id)))
                              (seq-take-while (lambda (id)
                                                (not (equal id point)))
                                              source-ids))
                      turns)
       :fork-turn-id point))))

(defun codex-ide-session-log-fork-family (thread-id sources)
  "Return the fork family of THREAD-ID, each source before its forks.
SOURCES is a list of (THREAD-ID . SOURCE-ID).  The family is the session
THREAD-ID is forked from, recursively, and every fork of those sessions,
recursively."
  (let ((root thread-id)
        (seen (list thread-id))
        family queue source)
    (while (and (setq source (cdr (assoc root sources)))
                (not (member source seen)))
      (push source seen)
      (setq root source))
    (setq queue (list root))
    (while queue
      (let ((current (pop queue)))
        (unless (member current family)
          (push current family)
          (dolist (entry sources)
            (when (equal (cdr entry) current)
              (setq queue (append queue (list (car entry)))))))))
    (nreverse family)))

(defun codex-ide-session-log--read-family (session thread-id)
  "Return (GRAPH . THREAD-IDS) for the fork family of THREAD-ID.
Sessions that cannot be read, such as deleted sources, are left out;
THREAD-ID itself must be readable."
  (let ((graph (codex-ide-graph-create))
        thread-ids)
    (dolist (id (codex-ide-session-log-fork-family
                 thread-id (codex-ide--list-fork-sources session)))
      (condition-case err
          (progn
            (unless (codex-ide-session-log--read-fork session id graph)
              (codex-ide-session-log--read-graph session id graph))
            (push id thread-ids))
        (error (when (equal id thread-id)
                 (signal (car err) (cdr err))))))
    (cons graph (nreverse thread-ids))))

(defun codex-ide-session-log--load (session)
  "Read the current log's graph through SESSION for its view."
  (let ((thread-id codex-ide-session-log--thread-id))
    (if codex-ide-session-log--all
        (let ((family (codex-ide-session-log--read-family session thread-id)))
          (setq codex-ide-session-log--graph (car family)
                codex-ide-session-log--thread-ids (cdr family)
                codex-ide-session-log--family-loaded t))
      (setq codex-ide-session-log--graph
            (codex-ide-session-log--read-graph session thread-id)
            codex-ide-session-log--thread-ids (list thread-id)
            codex-ide-session-log--family-loaded nil))))

(defun codex-ide-session-log--request-session (thread-id directory)
  "Return a live session that can read THREAD-ID in DIRECTORY."
  (or (codex-ide--session-for-thread-id-any thread-id)
      (codex-ide--query-session-for-thread thread-id directory)))

(defun codex-ide-session-log--buffer-name (graph thread-id)
  "Return the log buffer name for THREAD-ID in GRAPH."
  (format "*codex-log[%s]*"
          (truncate-string-to-width
           (codex-ide-session-log--thread-title graph thread-id)
           40 nil nil "...")))

(defun codex-ide-session-log--revert (&rest _)
  "Re-read the thread and re-render the session log, keeping view state."
  (codex-ide-session-log--load
   (codex-ide-session-log--request-session
    codex-ide-session-log--thread-id
    codex-ide-session-log--directory))
  (codex-ide-session-log--rerender))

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
            codex-ide-session-log--graph graph
            codex-ide-session-log--all nil
            codex-ide-session-log--family-loaded nil
            codex-ide-session-log--thread-ids (list thread-id)))
    ;; Display first, so the message column fits the window it is shown in.
    (codex-ide-display-buffer buffer nil :select t)
    (with-current-buffer buffer
      (codex-ide-session-log--rerender)
      (when (bobp)
        (codex-ide-session-log--goto-newest-turn)))
    buffer))

(defun codex-ide-session-log--goto-newest-turn ()
  "Move point to the heading of the log's session's newest turn."
  (when-let* ((turn (car (last (codex-ide-graph-thread-history
                                codex-ide-session-log--graph
                                codex-ide-session-log--thread-id))))
              (section (seq-find (lambda (section)
                                   (equal (codex-ide-section-value section)
                                          (codex-ide-graph-turn-id turn)))
                                 (codex-ide-session-log--turn-sections))))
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
    (codex-ide-session-log-open (car target) (cdr target))))

(defun codex-ide-session-log-open (thread-id directory)
  "Show the log of THREAD-ID in DIRECTORY and return its buffer.
A log that is already open is shown as it is, without reading the session
again."
  (if-let* ((buffer (codex-ide-session-log--buffer-for-thread thread-id)))
      (progn
        (codex-ide-display-buffer buffer nil :select t)
        buffer)
    (codex-ide-session-log-show-thread thread-id directory)))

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

(defun codex-ide-session-log--goto-log ()
  "From a log entry's detail page, go to its log, on the entry's line.
Elsewhere, do nothing."
  (when (derived-mode-p 'codex-ide-session-log-detail-mode)
    (let ((position (codex-ide-session-log--call-at-entry #'point)))
      (pop-to-buffer (car codex-ide-session-log--source-buffer))
      (goto-char position))))

(defun codex-ide-session-log--show-view (all)
  "Show the current log's all view when ALL is non-nil, else its current view.
The log is only drawn again when it shows the other view; the fork family
is read only the first time it is shown."
  (codex-ide-session-log--goto-log)
  (unless (derived-mode-p 'codex-ide-session-log-mode)
    (user-error "Not in a session log"))
  (unless (eq (and all t) (and codex-ide-session-log--all t))
    (setq codex-ide-session-log--all all)
    ;; The family's graph holds this session's history too, so only showing
    ;; the family the first time needs reading.
    (if (and all (not codex-ide-session-log--family-loaded))
        (revert-buffer)
      (codex-ide-session-log--rerender))))

(defun codex-ide-session-log-current ()
  "Show only this session's history, as one line, like `magit-log-current'.
From a log entry's detail page, go to its log first."
  (interactive)
  (codex-ide-session-log--show-view nil))

(defun codex-ide-session-log-all ()
  "Show the session's whole fork family as lanes, like `magit-log-all'.
Each session's lane opens below the turn it was forked at and ends at its
last turn, where its short name is shown.  The family is read the first
time; \\<codex-ide-session-log-mode-map>\\[codex-ide-session-log-refresh] reads it again.  From a log entry's detail
page, go to its log first."
  (interactive)
  (codex-ide-session-log--show-view t))

(defun codex-ide-session-log--thread-at-point ()
  "Return the id of the session the line at point belongs to.
That is the session that owns the turn in the all view, and the log's
session elsewhere."
  (or (codex-ide-session-log--line-property 'codex-ide-session-log-thread)
      codex-ide-session-log--thread-id))

(defun codex-ide-session-log--thread-directory (thread-id)
  "Return the working directory of THREAD-ID in the current log."
  (or (when-let* ((thread (codex-ide-graph-thread codex-ide-session-log--graph
                                                  thread-id))
                  (cwd (alist-get 'cwd (codex-ide-graph-thread-raw thread))))
        (and (stringp cwd) (file-name-as-directory cwd)))
      codex-ide-session-log--directory))

(defun codex-ide-session-log--turns ()
  "Return the history of the session at point, in order."
  (codex-ide-graph-thread-history codex-ide-session-log--graph
                                  (codex-ide-session-log--thread-at-point)))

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
         (thread-id (codex-ide-session-log--thread-at-point))
         (session (codex-ide--show-or-resume-thread
                   thread-id
                   (codex-ide-session-log--thread-directory thread-id)))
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
         (thread-id (codex-ide-session-log--thread-at-point))
         (directory (codex-ide-session-log--thread-directory thread-id))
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
    (codex-ide-session-log--visit-path
     path (codex-ide-session-log--change-line change))))

(defun codex-ide-session-log--json-text (value)
  "Return VALUE, data Codex sent as JSON, as pretty-printed JSON text.
Strings are returned as they are."
  (cond ((null value) nil)
        ((stringp value) value)
        (t (let ((json-encoding-pretty-print t))
             (condition-case nil
                 (json-encode value)
               (error (pp-to-string value)))))))

(defun codex-ide-session-log--result-text (result)
  "Return the readable text of a tool RESULT: its text parts, or its data."
  (or (codex-ide-session-log--join-lines
       (mapcar (lambda (part) (alist-get 'text part))
               (alist-get 'content result)))
      (codex-ide-session-log--json-text result)))

(defun codex-ide-session-log--visit-path (path &optional line)
  "Visit PATH in another window, at LINE when it is non-nil."
  (unless (file-exists-p path)
    (user-error "%s no longer exists" (abbreviate-file-name path)))
  (pop-to-buffer (find-file-noselect path))
  (when line
    (goto-char (point-min))
    (forward-line (1- line))))

(define-button-type 'codex-ide-session-log-file
  'follow-link t
  'help-echo "mouse-2, RET: visit this file"
  'action (lambda (button)
            (codex-ide-session-log--visit-path
             (button-get button 'codex-ide-path)
             (button-get button 'codex-ide-line))))

(define-button-type 'codex-ide-session-log-url
  'follow-link t
  'help-echo "mouse-2, RET: open this link"
  'action (lambda (button) (browse-url (button-get button 'codex-ide-url))))

(defun codex-ide-session-log--file-button (text path &optional line)
  "Return TEXT as a button visiting PATH, at LINE when it is non-nil."
  (make-text-button (copy-sequence text) nil
                    :type 'codex-ide-session-log-file
                    'codex-ide-path path
                    'codex-ide-line line))

(defun codex-ide-session-log--diff-with-locations (diff path)
  "Return DIFF in diff faces, each line knowing the line of PATH it shows.
`codex-ide-session-log-detail-visit' uses that to visit the line.  A diff
without hunks, such as a whole added file, shows PATH from its first line."
  (let ((line 1))
    (mapconcat
     (lambda (text)
       (let ((here line)
             (face nil))
         (cond
          ((string-match "\\`@@ -[0-9,]+ \\+\\([0-9]+\\)" text)
           (setq line (string-to-number (match-string 1 text))
                 here line
                 face 'diff-hunk-header))
          ((string-match-p "\\`\\(\\+\\+\\+\\|---\\) " text)
           (setq face 'diff-file-header))
          ((string-prefix-p "-" text) (setq face 'diff-removed))
          (t
           (when (string-prefix-p "+" text) (setq face 'diff-added))
           (setq line (1+ line))))
         (propertize text
                     'face face
                     'codex-ide-session-log-location (cons path here))))
     (split-string (string-trim-right diff) "\n")
     "\n")))

(defun codex-ide-session-log--insert-change (change)
  "Insert file CHANGE as a foldable section: what was done to it, then its diff.
The heading and every diff line know their place in the file, so RET there
visits it."
  (when-let* ((path (alist-get 'path change))
              ((stringp path)))
    (let* ((full (expand-file-name path codex-ide-session-log--directory))
           (description (codex-ide-session-log--change-description
                         change (lambda (path)
                                  (abbreviate-file-name
                                   (expand-file-name
                                    path codex-ide-session-log--directory))))))
      (codex-ide-section-insert-page-section
       'file
       (propertize (concat (car description) " " (cdr description))
                   'codex-ide-session-log-location
                   (cons full (codex-ide-session-log--change-line change)))
       (lambda (_section)
         (insert (codex-ide-session-log--diff-with-locations
                  (or (alist-get 'diff change) "") full)
                 "\n"))))))

(defun codex-ide-session-log--insert-item-content (node)
  "Insert what item NODE says or does, as foldable sections.
The header already gives the metadata, so this is a message's text, a
command's output, each changed file with its diff, a tool call's arguments
and result, and so on."
  (let ((item (codex-ide-graph-node-raw node)))
    (pcase (codex-ide-graph-node-type node)
      ((or 'user-message 'assistant-message 'plan 'hook-prompt)
       (codex-ide-section-insert-text
        (codex-ide-session-log-type-label node)
        (codex-ide-session-log--message-text node)))
      ('reasoning
       (codex-ide-section-insert-text
        "Reasoning" (codex-ide-session-log--reasoning-text item)))
      ('command
       (codex-ide-section-insert-text
        "Output" (alist-get 'aggregatedOutput item)))
      ('file-change
       (mapc #'codex-ide-session-log--insert-change (alist-get 'changes item)))
      ((or 'mcp-tool-call 'dynamic-tool-call 'collab-tool-call
           'function-call-output 'agent-tool-call)
       (codex-ide-section-insert-text
        "Arguments"
        (codex-ide-session-log--json-text (alist-get 'arguments item)))
       (codex-ide-section-insert-text
        "Result"
        (codex-ide-session-log--result-text
         (or (alist-get 'result item) (alist-get 'output item)))))
      ('web-search
       (codex-ide-section-insert-text
        "Results"
        (mapconcat
         (lambda (result)
           (concat (or (alist-get 'title result) "untitled")
                   (when-let* ((url (alist-get 'url result))
                               ((stringp url)))
                     (concat "\n  " (make-text-button
                                     (copy-sequence url) nil
                                     :type 'codex-ide-session-log-url
                                     'codex-ide-url url)))))
         (alist-get 'results item)
         "\n")))
      ((or 'image-view 'image-generation 'compaction) nil)
      (_ (codex-ide-section-insert-text
          "Data" (pp-to-string item))))))

(defun codex-ide-session-log--insert-entry (doc node turn)
  "Insert the detail page of item NODE, or of TURN when NODE is nil.
Like a Magit revision buffer, DOC's type heads the page above its fields,
then come foldable sections: NODE's content, or one section per item of
TURN."
  (codex-ide-section-insert
   'header nil
   (propertize (codex-ide-section-title (plist-get doc :name))
               'face (list 'bold (plist-get doc :face)))
   (lambda (_section)
     (insert (codex-ide-section-fields-text
              (plist-get doc :fields) 'codex-ide-section-field-label)
             "\n")
     ;; As at the top of the session detail page.
     (insert-text-button
      "Visit in transcript"
      'follow-link t
      'help-echo "Go to this entry in the session transcript"
      'action (lambda (_button)
                (codex-ide-session-log-detail-visit-transcript)))
     (insert "  ")
     (insert-text-button
      "Session details"
      'follow-link t
      'help-echo "Show the details of this entry's session"
      'action (lambda (_button) (codex-ide-session-log-detail-session)))
     (insert "    "
             (propertize (substitute-command-keys
                          "\\<codex-ide-session-log-detail-mode-map>\\[codex-ide-help] commands")
                         'face 'shadow)
             "\n\n")))
  (if node
      (codex-ide-session-log--insert-item-content node)
    (dolist (item (codex-ide-session-log--turn-nodes
                   codex-ide-session-log--graph turn))
      (codex-ide-section-insert
       'item (codex-ide-graph-node-id item)
       (propertize (format "%s %s"
                           (codex-ide-session-log-type-character item)
                           (codex-ide-session-log-item-summary item))
                   'face
                   (list 'bold (codex-ide-session-log-type-face item)))
       (lambda (_section)
         (codex-ide-session-log--insert-item-content item))))))

(defun codex-ide-session-log-detail-visit ()
  "Visit the file or link at point on a detail page.
On a button, follow it; on a diff line, visit the line of the file it
shows; on a changed file's heading, visit its first change.  On any other
section heading, fold or unfold the section."
  (interactive)
  ;; The whole line shows one place, so its end counts too.
  (if-let* (((not (button-at (point))))
            (location (get-text-property (line-beginning-position)
                                         'codex-ide-session-log-location)))
      (codex-ide-session-log--visit-path (car location) (cdr location))
    (codex-ide-section-visit-or-toggle)))

(defun codex-ide-session-log--call-at-entry (function)
  "Call FUNCTION on the log line of the entry the detail page shows.
FUNCTION runs in the log buffer with point on that line, so it acts on
the entry as the log's own commands do."
  (pcase-let ((`(,log . ,key) codex-ide-session-log--source-buffer))
    (unless (buffer-live-p log)
      (user-error "The log of this entry is gone"))
    (with-current-buffer log
      (let ((position
             (or (text-property-any (point-min) (point-max)
                                    'codex-ide-session-log-node key)
                 ;; A turn's heading is the first line marked with it.
                 (text-property-any (point-min) (point-max)
                                    'codex-ide-session-log-turn key)
                 (user-error "This entry is no longer in its log"))))
        (save-excursion
          (goto-char position)
          (funcall function))))))

(defun codex-ide-session-log-detail-visit-transcript ()
  "Go to the entry this detail page shows in its session transcript.
As \\<codex-ide-session-log-mode-map>\\[codex-ide-session-log-visit] in the log: the item itself, or a turn's prompt
text, resuming the session first when it is not open."
  (interactive)
  (codex-ide-session-log--call-at-entry #'codex-ide-session-log-visit))

(declare-function codex-ide-agent-detail-show "codex-ide-agent-detail"
                  (thread query-directory))

(defun codex-ide-session-log-session-details ()
  "Show the details of the session the log line at point belongs to.
That is the page the agents list shows; in the fork graph, it describes
the session that owns the turn."
  (interactive)
  (let* ((thread-id (codex-ide-session-log--thread-at-point))
         (thread (codex-ide-graph-thread codex-ide-session-log--graph
                                         thread-id)))
    ;; Loaded here: the detail page loads the whole package.
    (require 'codex-ide-agent-detail)
    (codex-ide-agent-detail-show
     (or (and thread (codex-ide-graph-thread-raw thread))
         `((id . ,thread-id)))
     codex-ide-session-log--directory)))

(defun codex-ide-session-log-detail-session ()
  "Show the details of the session of the entry this detail page shows."
  (interactive)
  (codex-ide-session-log--call-at-entry
   #'codex-ide-session-log-session-details))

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
         (doc (or (codex-ide-session-log-describe-line)
                  (user-error "No entry at point")))
         (graph codex-ide-session-log--graph)
         (directory codex-ide-session-log--directory)
         (buffer (get-buffer-create codex-ide-session-log--detail-buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'codex-ide-session-log-detail-mode)
        (codex-ide-session-log-detail-mode))
      ;; The page resolves paths and items against its log's session.
      (setq codex-ide-session-log--graph graph
            codex-ide-session-log--directory directory)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (codex-ide-section-reset)
        (codex-ide-session-log--insert-entry doc node turn)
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

(define-obsolete-function-alias 'codex-ide-session-log-toggle-all-turns
  #'codex-ide-section-toggle-all "2026-12-07")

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
                   'codex-ide-section-toggle-all
                   'codex-ide-session-log-refresh)

;;; Command menu

(codex-ide-help-define
 'codex-ide-session-log-mode
 '(("Entry"
    (codex-ide-session-log-visit "visit in transcript")
    (codex-ide-session-log-show-or-scroll-up "show details")
    (codex-ide-session-log-show-or-scroll-down "scroll details back")
    (codex-ide-session-log-copy "copy")
    (codex-ide-session-log-diff "diff")
    (codex-ide-session-log-visit-file "open changed file"))
   ("Turn"
    (codex-ide-session-log-fork "fork before it")
    (codex-ide-session-log-toggle-turn "fold"))
   ("Move"
    (codex-ide-session-log-next "next entry")
    (codex-ide-session-log-previous "previous entry")
    (codex-ide-session-log-next-turn "next turn")
    (codex-ide-session-log-previous-turn "previous turn"))
   ("Session"
    (codex-ide-session-log-current "show this session")
    (codex-ide-session-log-all "show all forks")
    (codex-ide-session-log-refresh "refresh")
    (codex-ide-agents "agents list"))))

(define-key codex-ide-session-log-detail-mode-map (kbd "?") #'codex-ide-help)

(codex-ide-help-define
 'codex-ide-session-log-detail-mode
 '(("Page"
    (codex-ide-session-log-detail-visit "visit file or link, or fold"))
   ("Entry"
    (codex-ide-session-log-detail-visit-transcript "visit in transcript")
    (codex-ide-session-log-detail-session "session details"))
   ("Log"
    (codex-ide-session-log-current "show this session")
    (codex-ide-session-log-all "show all forks"))))

(provide 'codex-ide-session-log)

;;; codex-ide-session-log.el ends here
