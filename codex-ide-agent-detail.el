;;; codex-ide-agent-detail.el --- Inspect Codex agent sessions -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; A focused detail view for sessions selected from `codex-ide-agents'.  The
;; view reads current thread metadata and exposes parent, direct subagent,
;; fork source, and direct fork relationships as navigable buttons.  A
;; subagent's parent spawned it; a fork copies its source's history up to a
;; turn and goes its own way.

;;; Code:

(require 'button)
(require 'cl-lib)
(require 'subr-x)
(require 'codex-ide)
(require 'codex-ide-section)
(require 'codex-ide-session-list)
(require 'codex-ide-help)

(defvar-local codex-ide-agent-detail--query-directory nil
  "Directory used to host the detail view's query connection.")

(defvar-local codex-ide-agent-detail--thread-id nil
  "Thread id currently displayed in this detail buffer.")

(defvar-local codex-ide-agent-detail--thread nil
  "Current thread metadata displayed in this detail buffer.")

(defvar-local codex-ide-agent-detail--parent nil
  "Parent metadata for the current thread, when it has a parent.")

(defvar-local codex-ide-agent-detail--children nil
  "Direct child thread metadata for the current thread.")

(defvar-local codex-ide-agent-detail--fork-source nil
  "Metadata of the thread the current thread was forked from, if any.")

(defvar-local codex-ide-agent-detail--forks nil
  "Metadata of the threads forked directly from the current thread.")

(defvar-local codex-ide-agent-detail--seed-thread nil
  "List metadata used until the first detail read completes.")

(defvar codex-ide-agent-detail-mode-map (make-sparse-keymap)
  "Keymap for `codex-ide-agent-detail-mode'.")

;; At top level, so reloading fixes a map made when the page was not yet a
;; section buffer.
(set-keymap-parent codex-ide-agent-detail-mode-map codex-ide-section-mode-map)

(define-key codex-ide-agent-detail-mode-map (kbd "g")
            #'codex-ide-agent-detail-refresh)
(define-key codex-ide-agent-detail-mode-map (kbd "o")
            #'codex-ide-agent-detail-open-session)
;; As in the agents list.
(define-key codex-ide-agent-detail-mode-map (kbd "l")
            #'codex-ide-agent-detail-session-log)
(define-key codex-ide-agent-detail-mode-map (kbd "^")
            #'codex-ide-agent-detail-parent)

(define-derived-mode codex-ide-agent-detail-mode codex-ide-section-mode
  "Codex-Agent-Detail"
  "Mode for inspecting one Codex agent session and its relationships.
Like the session log's detail page, it has a heading, then sections that
fold with \\[codex-ide-section-toggle-at-point].

\\{codex-ide-agent-detail-mode-map}"
  (setq-local revert-buffer-function #'codex-ide-agent-detail-refresh
              truncate-lines nil
              word-wrap t))

(defun codex-ide-agent-detail--read-thread (session thread-id)
  "Read THREAD-ID metadata using query SESSION."
  (let ((thread
         (codex-ide--thread-read-response-thread
          (codex-ide--read-thread session thread-id nil))))
    (unless (and (listp thread)
                 (equal (alist-get 'id thread) thread-id))
      (error "Codex returned no metadata for thread %s" thread-id))
    thread))

(defun codex-ide-agent-detail--active-status-p (status)
  "Return non-nil when normalized STATUS represents active work."
  (member status '("running" "submitted" "starting" "interrupting" "approval")))

(defun codex-ide-agent-detail--session (thread)
  "Return this Emacs instance's live session for THREAD, if any."
  (when-let* ((thread-id (alist-get 'id thread)))
    (codex-ide--session-for-thread-id-any thread-id)))

(defun codex-ide-agent-detail--status (thread)
  "Return THREAD's normalized status, accounting for a live Emacs session."
  (let* ((session (codex-ide-agent-detail--session thread))
         (server-status
          (codex-ide--normalize-session-status (alist-get 'status thread)))
         (local-status
          (and session
               (codex-ide--normalize-session-status
                (codex-ide-session-status session))))
         (status
          (cond
           ((equal server-status "running")
            (if (codex-ide-agent-detail--active-status-p local-status)
                local-status
              server-status))
           (local-status local-status)
           (server-status server-status)
           (t "stored"))))
    (if (equal (downcase status) "notloaded") "stored" status)))

(defun codex-ide-agent-detail--title-lines (thread)
  "Return the non-blank lines of THREAD's name, or else of its first prompt.
The Emacs context sent ahead of the prompt is left out."
  (split-string (codex-ide--thread-choice-preview
                 (or (alist-get 'name thread)
                     (alist-get 'preview thread)
                     ""))
                "[\n\r]+" t "[ \t]+"))

(defun codex-ide-agent-detail--title (thread)
  "Return THREAD's complete title, one line per line of its text.
The page's heading shows it whole, with its own line breaks."
  (let ((title (string-join (codex-ide-agent-detail--title-lines thread) "\n")))
    (if (string-empty-p title) "Untitled" title)))

(defun codex-ide-agent-detail--one-line-title (thread)
  "Return THREAD's complete title on one line, its lines joined by spaces.
Links to related threads use it, one per line."
  (let ((title (string-join (codex-ide-agent-detail--title-lines thread) " ")))
    (if (string-empty-p title) "Untitled" title)))

(defun codex-ide-agent-detail--value-text (value)
  "Return a human-readable scalar representation of VALUE."
  (cond
   ((eq value t) "Yes")
   ((memq value '(nil :json-false)) (if value "No" ""))
   ((stringp value) value)
   ((symbolp value) (symbol-name value))
   ((numberp value) (number-to-string value))
   (t (format "%s" value))))

(defun codex-ide-agent-detail--source-label (source)
  "Return a compact display label for thread SOURCE."
  (cond
   ((or (stringp source) (symbolp source))
    (capitalize (codex-ide-agent-detail--value-text source)))
   ((and (listp source) (assq 'subAgent source)) "Subagent")
   ((listp source)
    (capitalize
     (codex-ide-agent-detail--value-text (caar source))))
   (t "")))

(defun codex-ide-agent-detail--field (label value &optional face)
  "Return field (LABEL . VALUE) for a detail section, VALUE shown in FACE."
  (let ((text (codex-ide-agent-detail--value-text value)))
    (cons label (unless (string-empty-p text)
                  (if face (propertize text 'face face) text)))))

(defun codex-ide-agent-detail--thread-button (thread)
  "Return THREAD's title as a button that shows THREAD in this buffer."
  (let ((thread-id (alist-get 'id thread)))
    (make-text-button
     (codex-ide-agent-detail--one-line-title thread) nil
     'follow-link t
     'help-echo (format "Inspect Codex thread %s" thread-id)
     'action (lambda (_button)
               (codex-ide-agent-detail--show-thread thread-id)))))

(defun codex-ide-agent-detail--overview-fields (thread)
  "Return the overview fields of THREAD."
  (let* ((session (codex-ide-agent-detail--session thread))
         (status (codex-ide-agent-detail--status thread))
         (git-info (and (listp (alist-get 'gitInfo thread))
                        (alist-get 'gitInfo thread)))
         (field #'codex-ide-agent-detail--field))
    (list
     (funcall field "Status" (codex-ide-renderer-status-label status)
              'codex-ide-session-list-status-face)
     (funcall field "Running In"
              (cond
               (session "Emacs")
               ((codex-ide-agent-detail--active-status-p status) "External")
               (t "")))
     (funcall field "Thread ID" (alist-get 'id thread)
              'codex-ide-session-list-id-face)
     (funcall field "Session ID" (alist-get 'sessionId thread)
              'codex-ide-session-list-id-face)
     (funcall field "Agent" (alist-get 'agentNickname thread))
     (funcall field "Role" (alist-get 'agentRole thread))
     (funcall field "Model" (alist-get 'model thread))
     (funcall field "Reasoning" (alist-get 'reasoningEffort thread))
     (funcall field "Provider" (alist-get 'modelProvider thread))
     (funcall field "Source"
              (codex-ide-agent-detail--source-label (alist-get 'source thread)))
     (funcall field "Originator" (alist-get 'originator thread))
     (funcall field "CLI Version" (alist-get 'cliVersion thread))
     ;; A field needs no padding to line up with other ages.
     (funcall field "Created"
              (string-trim-left (codex-ide--format-thread-updated-at
                                 (alist-get 'createdAt thread))))
     (funcall field "Updated"
              (string-trim-left (codex-ide--format-thread-updated-at
                                 (alist-get 'updatedAt thread))))
     (funcall field "Directory"
              (when-let* ((directory (alist-get 'cwd thread)))
                (abbreviate-file-name directory)))
     (funcall field "Git Branch" (alist-get 'branch git-info))
     (funcall field "Git Commit" (alist-get 'sha git-info))
     (funcall field "Git Repository" (alist-get 'repositoryUrl git-info)))))

(defun codex-ide-agent-detail--thread-line (thread &optional note)
  "Return THREAD's button, then NOTE and its status, dimmed, on one line."
  (concat
   (codex-ide-agent-detail--thread-button thread)
   (when note
     (propertize (format "  %s" note) 'face 'shadow))
   (propertize
    (format "  %s"
            (codex-ide-renderer-status-label
             (codex-ide-agent-detail--status thread)))
    'face 'codex-ide-session-list-status-face)))

(defun codex-ide-agent-detail--relationship-fields ()
  "Return the current thread's related threads, as fields.
They are its parent and direct subagents, and the thread it was forked
from and its direct forks.  Each related thread is a button that shows it
in this buffer."
  (let ((none (propertize "None" 'face 'shadow))
        (directory (alist-get 'cwd codex-ide-agent-detail--thread)))
    (cl-flet ((one (thread)
                (if thread (codex-ide-agent-detail--thread-button thread) none))
              (many (threads note)
                (if threads
                    (mapconcat (lambda (thread)
                                 (codex-ide-agent-detail--thread-line
                                  thread (funcall note thread)))
                               threads "\n")
                  none)))
      (list
       (cons "Parent" (one codex-ide-agent-detail--parent))
       (cons "Subagents"
             (many codex-ide-agent-detail--children
                   (lambda (child) (alist-get 'agentRole child))))
       (cons "Forked From" (one codex-ide-agent-detail--fork-source))
       ;; A fork made with /cd runs elsewhere, so its directory is shown.
       (cons "Forks"
             (many codex-ide-agent-detail--forks
                   (lambda (fork)
                     (when-let* ((cwd (alist-get 'cwd fork))
                                 ((not (equal cwd directory))))
                       (abbreviate-file-name cwd)))))))))

(defun codex-ide-agent-detail--render ()
  "Render the current agent detail state.
Like the session log's detail page: the title heads the page, then come
foldable Overview, Relationships, and Preview sections."
  (let* ((inhibit-read-only t)
         (thread codex-ide-agent-detail--thread)
         (title-face '(:height 1.3 :weight bold))
         ;; The title's first line heads the section and the rest opens its
         ;; body, so folding it leaves one line, ending in "…".
         (title (split-string (codex-ide-agent-detail--title thread) "\n")))
    (erase-buffer)
    (codex-ide-section-reset)
    (codex-ide-section-insert
     'header nil
     (propertize (car title) 'face title-face)
     (lambda (_section)
       (dolist (line (cdr title))
         (insert (propertize line 'face title-face) "\n"))
       (insert-text-button
        "Open session"
        'follow-link t
        'help-echo "Display or resume this Codex session"
        'action (lambda (_button) (codex-ide-agent-detail-open-session)))
       (insert "  ")
       (insert-text-button
        "Open log"
        'follow-link t
        'help-echo "Show this session's log"
        'action (lambda (_button) (codex-ide-agent-detail-session-log)))
       (insert "    "
               (propertize (substitute-command-keys
                            "\\<codex-ide-agent-detail-mode-map>\\[codex-ide-help] commands")
                           'face 'shadow)
               "\n\n"))
     nil nil '(:ellipsis t))
    (codex-ide-section-insert-fields
     "Overview" (codex-ide-agent-detail--overview-fields thread))
    (codex-ide-section-insert-fields
     "Relationships" (codex-ide-agent-detail--relationship-fields))
    ;; A named session's first prompt; without a name, the title already
    ;; shows the prompt in full.
    (when-let* ((name (alist-get 'name thread))
                ((stringp name))
                ((not (string-empty-p (string-trim name)))))
      (codex-ide-section-insert-text
       "Preview"
       (codex-ide--thread-choice-preview (alist-get 'preview thread))))
    (goto-char (point-min))))

(defun codex-ide-agent-detail--load ()
  "Load metadata and relationships for the current thread id."
  (unless codex-ide-agent-detail--query-directory
    (error "No query directory is associated with this detail buffer"))
  (let* ((session
          (codex-ide--query-session-for-thread
           codex-ide-agent-detail--thread-id
           codex-ide-agent-detail--query-directory))
         (thread
          (condition-case err
              (codex-ide-agent-detail--read-thread
               session codex-ide-agent-detail--thread-id)
            (error
             (if (and codex-ide-agent-detail--seed-thread
                      (equal (alist-get 'id codex-ide-agent-detail--seed-thread)
                             codex-ide-agent-detail--thread-id))
                 codex-ide-agent-detail--seed-thread
               (signal (car err) (cdr err))))))
         (parent-id (alist-get 'parentThreadId thread))
         (source-id (alist-get 'forkedFromId thread)))
    (setq codex-ide-agent-detail--thread thread
          codex-ide-agent-detail--parent
          (and (stringp parent-id)
               (not (string-empty-p parent-id))
               (codex-ide-agent-detail--read-thread session parent-id))
          codex-ide-agent-detail--children
          (codex-ide--list-child-threads session (alist-get 'id thread))
          ;; The source may be archived or deleted; the page still shows.
          codex-ide-agent-detail--fork-source
          (and (stringp source-id)
               (not (string-empty-p source-id))
               (ignore-errors
                 (codex-ide-agent-detail--read-thread session source-id)))
          codex-ide-agent-detail--forks
          (codex-ide--list-fork-threads session (alist-get 'id thread))
          codex-ide-agent-detail--seed-thread nil)
    (when-let* ((directory (alist-get 'cwd thread)))
      (setq default-directory (file-name-as-directory directory)))))

(defun codex-ide-agent-detail--show-thread (thread-id)
  "Display THREAD-ID in the current agent detail buffer."
  (unless (and (stringp thread-id) (not (string-empty-p thread-id)))
    (user-error "No related Codex thread to inspect"))
  (setq codex-ide-agent-detail--thread-id thread-id
        codex-ide-agent-detail--seed-thread nil)
  (codex-ide-agent-detail-refresh))

(defun codex-ide-agent-detail-refresh (&optional _ignore-auto _noconfirm)
  "Refresh the current Codex agent detail view."
  (interactive)
  (codex-ide-agent-detail--load)
  (codex-ide-agent-detail--render))

(defun codex-ide-agent-detail-parent ()
  "Navigate to the current thread's parent."
  (interactive)
  (unless codex-ide-agent-detail--parent
    (user-error "This Codex thread has no parent"))
  (codex-ide-agent-detail--show-thread
   (alist-get 'id codex-ide-agent-detail--parent)))

(defun codex-ide-agent-detail-open-session ()
  "Display or resume the Codex session described by this detail view."
  (interactive)
  (let ((thread-id (alist-get 'id codex-ide-agent-detail--thread))
        (directory (alist-get 'cwd codex-ide-agent-detail--thread)))
    (unless (and (stringp thread-id) (stringp directory))
      (user-error "This Codex session has no resumable thread or directory"))
    (codex-ide--prepare-backend (codex-ide--thread-backend thread-id))
    (codex-ide--show-or-resume-thread thread-id directory)))

(declare-function codex-ide-session-log-open "codex-ide-session-log"
                  (thread-id directory))

(defun codex-ide-agent-detail-session-log ()
  "Show the session log of the Codex session described by this detail view."
  (interactive)
  (let ((thread-id (alist-get 'id codex-ide-agent-detail--thread))
        (directory (alist-get 'cwd codex-ide-agent-detail--thread)))
    (unless (and (stringp thread-id) (stringp directory))
      (user-error "This Codex session has no thread or directory to log"))
    ;; Loaded here: the log pulls in the transcript code, which the detail
    ;; page does not otherwise need.
    (require 'codex-ide-session-log)
    (codex-ide-session-log-open thread-id directory)))

(defun codex-ide-agent-detail-show (thread query-directory)
  "Show detail for THREAD using a query connection in QUERY-DIRECTORY."
  (let ((thread-id (alist-get 'id thread)))
    (unless (and (stringp thread-id) (not (string-empty-p thread-id)))
      (user-error "This Codex session has no thread id"))
    (let ((buffer (get-buffer-create "*Codex Agent Details*")))
      (with-current-buffer buffer
        (codex-ide-agent-detail-mode)
        (setq-local codex-ide-agent-detail--query-directory query-directory
                    codex-ide-agent-detail--thread-id thread-id
                    codex-ide-agent-detail--seed-thread thread)
        (codex-ide-agent-detail-refresh))
      (pop-to-buffer buffer))))

;;; Command menu

(define-key codex-ide-agent-detail-mode-map (kbd "?") #'codex-ide-help)

(codex-ide-help-define
 'codex-ide-agent-detail-mode
 '(("Agent"
    (codex-ide-agent-detail-open-session "open session")
    (codex-ide-agent-detail-session-log "session log")
    (codex-ide-agent-detail-parent "parent agent")
    (codex-ide-agent-detail-refresh "refresh"))))

(provide 'codex-ide-agent-detail)

;;; codex-ide-agent-detail.el ends here
