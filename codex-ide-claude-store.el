;;; codex-ide-claude-store.el --- Claude Code's stored sessions -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Reads the files Claude Code stores its sessions in, as threads of
;; codex-ide's model (see codex-ide-threads.el).  Claude has no command that
;; lists or reads sessions, so this module is the only one that knows:
;;
;;   projects/DIRECTORY/ID.jsonl  a session, one JSON record per line.  Each
;;                                message names the one before it, in
;;                                parentUuid, so that going back to an
;;                                earlier prompt makes a branch
;;   projects/DIRECTORY/ID/       what its tools stored
;;   sessions/PID.json            a running Claude, with its session's id
;;
;; under ~/.claude, or the directory CLAUDE_CONFIG_DIR names.  The format is
;; not documented, so anything unknown is skipped.  Seen with 2.1.75 to
;; 2.1.347.
;;
;; Listing reads only the start and end of each file, and only when it
;; changed: some are tens of megabytes.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'iso8601)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-claude-events)
(require 'codex-ide-claude-items)

(defconst codex-ide-claude-store--id-regexp
  (rx bos (= 8 hex) "-" (= 4 hex) "-" (= 4 hex) "-" (= 4 hex) "-" (= 12 hex)
      eos)
  "Regexp matching a session id, which is also its file's base name.")

(defconst codex-ide-claude-store--chunk 65536
  "Bytes first read from the start and the end of a file to list it.")

(defvar codex-ide-claude-store--cache (make-hash-table :test #'equal)
  "File names to (ATTRIBUTES START THREAD), as last read.
START is what the file's start says, which does not change.")

;;;; Files

(defun codex-ide-claude-store-directory ()
  "Return the directory of Claude's configuration and sessions."
  (file-name-as-directory
   (expand-file-name (or (getenv "CLAUDE_CONFIG_DIR") "~/.claude"))))

(defun codex-ide-claude-store--file (id)
  "Return the file holding session ID, or nil."
  (when (and (stringp id)
             (string-match-p codex-ide-claude-store--id-regexp id))
    (car (file-expand-wildcards
          (concat (codex-ide-claude-store-directory)
                  "projects/*/" id ".jsonl")))))

(defun codex-ide-claude-store--files ()
  "Return the files of all sessions."
  (seq-filter
   (lambda (file)
     (string-match-p codex-ide-claude-store--id-regexp (file-name-base file)))
   (file-expand-wildcards
    (concat (codex-ide-claude-store-directory) "projects/*/*.jsonl"))))

(defun codex-ide-claude-store--parse-line ()
  "Return the record on the current line, or nil when it is not one.
Move to the next line."
  (prog1 (ignore-errors
           (json-parse-buffer :object-type 'alist :array-type 'list
                              :null-object nil :false-object :json-false))
    (forward-line 1)))

(defun codex-ide-claude-store--read-chunk (file start end)
  "Return the records of FILE between the bytes START and END.
Records that are cut off are left out."
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8-unix))
      (insert-file-contents file nil start end))
    (goto-char (point-min))
    (when (> start 0)
      (forward-line 1))
    (let (records)
      (while (not (eobp))
        (when-let* ((record (codex-ide-claude-store--parse-line)))
          (push record records)))
      (nreverse records))))

;;;; Records

(defun codex-ide-claude-store--message-p (record)
  "Return non-nil when RECORD is a message of the session itself."
  (and (member (alist-get 'type record) '("user" "assistant"))
       (not (codex-ide-claude-items-true-p (alist-get 'isSidechain record)))))

(defun codex-ide-claude-store--clean-prompt (text)
  "Return the prompt TEXT as the user wrote it, or nil when they did not."
  (save-match-data
    (let ((text (string-trim
                 (replace-regexp-in-string
                  "<system-reminder>\\(?:.\\|\n\\)*?</system-reminder>" ""
                  text t t))))
      (cond
       ((string-empty-p text) nil)
       ;; A slash command is stored as tags.
       ((string-match "<command-name>\\([^<]*\\)</command-name>" text)
        (let ((name (match-string 1 text)))
          (string-trim
           (concat name " "
                   (and (string-match
                         "<command-args>\\([^<]*\\)</command-args>" text)
                        (match-string 1 text))))))
       ((string-match-p (rx bos (or "<local-command-" "<task-notification>"
                                    "[Request interrupted by user"))
                        text)
        nil)
       (t text)))))

(defun codex-ide-claude-store--prompt (record)
  "Return the text the user sent with RECORD, or nil when it is no prompt."
  (cond
   ((and (equal (alist-get 'type record) "user")
         (codex-ide-claude-store--message-p record)
         (not (assq 'toolUseResult record))
         (not (seq-some
               (lambda (field)
                 (codex-ide-claude-items-true-p (alist-get field record)))
               '(isMeta isCompactSummary))))
    (let ((content (alist-get 'content (alist-get 'message record))))
      (unless (and (consp content)
                   (seq-some (lambda (block)
                               (equal (alist-get 'type block) "tool_result"))
                             content))
        (or (codex-ide-claude-store--clean-prompt
             (codex-ide-claude-items-content-text content))
            (and (consp content)
                 (seq-some (lambda (block)
                             (equal (alist-get 'type block) "image"))
                           content)
                 "[Image]")))))))

(defun codex-ide-claude-store--steering (record)
  "Return the text the user sent during a turn with RECORD, or nil."
  (when-let* (((equal (alist-get 'type record) "attachment"))
              (attachment (alist-get 'attachment record))
              ((equal (alist-get 'type attachment) "queued_command"))
              ((member (alist-get 'kind (alist-get 'origin attachment))
                       '(nil "human"))))
    (codex-ide-claude-store--clean-prompt
     (codex-ide-claude-items-content-text (alist-get 'prompt attachment)))))

;;;; Listing

(defun codex-ide-claude-store--start (file size)
  "Return what the start of FILE, of SIZE bytes, says about its session.
Return nil when it has no message yet."
  (let ((limit codex-ide-claude-store--chunk)
        cwd created branch entrypoint version source preview message done)
    ;; The first prompt can come after long records of what Claude was told.
    (while (not done)
      (dolist (record (codex-ide-claude-store--read-chunk
                       file 0 (min limit size)))
        (setq cwd (or cwd (alist-get 'cwd record))
              created (or created (alist-get 'timestamp record))
              branch (or branch (alist-get 'gitBranch record))
              entrypoint (or entrypoint (alist-get 'entrypoint record))
              version (or version (alist-get 'version record))
              message (or message
                          (codex-ide-claude-store--message-p record))
              preview (or preview (codex-ide-claude-store--prompt record))
              source (or source
                         (when (equal (alist-get 'type record) "derived-from")
                           (alist-get
                            'id
                            (seq-find (lambda (session)
                                        (equal (alist-get 'via session)
                                               "fork"))
                                      (alist-get 'sessions record)))))))
      (setq done (or (and cwd preview) (>= limit size)
                     (>= limit (* 16 codex-ide-claude-store--chunk)))
            limit (* limit 4)))
    (when message
      `((cwd . ,cwd) (createdAt . ,created) (preview . ,preview)
        (source . ,entrypoint) (cliVersion . ,version)
        (forkedFromId . ,source)
        (gitInfo . ((branch . ,branch)))))))

(defun codex-ide-claude-store--end (file size)
  "Return (TITLE . UPDATED) from the end of FILE, of SIZE bytes.
TITLE is the user's, else Claude's own, or nil.  UPDATED is when its last
record with a time was written."
  (let ((limit codex-ide-claude-store--chunk)
        custom generated updated done)
    (while (not done)
      (setq custom nil generated nil updated nil)
      (dolist (record (codex-ide-claude-store--read-chunk
                       file (max 0 (- size limit)) size))
        (setq custom (or (alist-get 'customTitle record) custom)
              generated (or (alist-get 'aiTitle record) generated)
              updated (or (alist-get 'timestamp record) updated)))
      (setq done (or (and updated (or custom generated)) (>= limit size)
                     (>= limit (* 16 codex-ide-claude-store--chunk)))
            limit (* limit 4)))
    (cons (or custom generated) updated)))

(defun codex-ide-claude-store--listed-thread (file)
  "Return the thread stored in FILE, without its turns, or nil.
It is nil when nothing was said in it."
  (when-let* ((attributes (file-attributes file))
              (size (file-attribute-size attributes))
              (key (cons size (file-attribute-modification-time attributes))))
    (let ((cached (gethash file codex-ide-claude-store--cache)))
      (if (equal key (car cached))
          (nth 2 cached)
        (let* ((start (or (nth 1 cached)
                          (codex-ide-claude-store--start file size)))
               (end (and start (codex-ide-claude-store--end file size)))
               (id (file-name-base file))
               (thread
                (when start
                  `((id . ,id)
                    (sessionId . ,id)
                    (name . ,(car end))
                    (updatedAt
                     . ,(or (cdr end)
                            (float-time
                             (file-attribute-modification-time attributes))))
                    (modelProvider . "anthropic")
                    ,@start))))
          (puthash file (list key start thread) codex-ide-claude-store--cache)
          thread)))))

;;;; Running sessions

(defun codex-ide-claude-store--claude-process-p (pid)
  "Return non-nil when process PID runs Claude.
The files of processes that were killed stay, and their ids are reused.
Only the program counts: an editor may have a file about Claude open."
  (when-let* ((attributes (process-attributes pid)))
    (or
     ;; An installed Claude is a program named after its version.
     (string-match-p "\\`\\(?:claude\\|[0-9]+\\.[0-9.]+\\)"
                     (or (alist-get 'comm attributes) ""))
     (string-match-p "\\`\\(?:[^ ]*\\(?:node\\|bun\\) \\)?[^ ]*claude"
                     (or (alist-get 'args attributes) "")))))

(defun codex-ide-claude-store-running ()
  "Return a hash table of the ids of running sessions to their records.
A record is an alist with at least pid and, when known, status."
  (let ((running (make-hash-table :test #'equal)))
    (dolist (file (file-expand-wildcards
                   (concat (codex-ide-claude-store-directory)
                           "sessions/*.json")))
      (when-let* ((record (car (ignore-errors
                                 (codex-ide-claude-store--read-chunk
                                  file 0 codex-ide-claude-store--chunk))))
                  (id (alist-get 'sessionId record))
                  (pid (alist-get 'pid record))
                  ((codex-ide-claude-store--claude-process-p pid)))
        (puthash id record running)))
    running))

(defun codex-ide-claude-store--with-status (thread running)
  "Return THREAD with its status from RUNNING sessions."
  (if-let* ((record (gethash (alist-get 'id thread) running)))
      `((status . ,(if (equal (alist-get 'status record) "busy")
                       "running"
                     "idle"))
        (external . t)
        ,@thread)
    thread))

(defun codex-ide-claude-store-threads (&optional directory)
  "Return all stored sessions as threads without turns, newest first.
With DIRECTORY, return only those started there."
  (let ((running (codex-ide-claude-store-running))
        (directory (and directory
                        (directory-file-name (file-truename directory)))))
    (sort
     (delq nil
           (mapcar
            (lambda (file)
              (when-let* ((thread (codex-ide-claude-store--listed-thread file))
                          (cwd (alist-get 'cwd thread))
                          ((or (null directory)
                               (equal directory
                                      (directory-file-name
                                       (file-truename cwd))))))
                (codex-ide-claude-store--with-status thread running)))
            (codex-ide-claude-store--files)))
     (lambda (left right)
       (string> (format "%s" (alist-get 'updatedAt left))
                (format "%s" (alist-get 'updatedAt right)))))))

;;;; Reading

(defun codex-ide-claude-store--records (file)
  "Return the records of FILE that have a place in its conversation."
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8-unix)
          (gc-cons-threshold (max gc-cons-threshold (* 256 1024 1024)))
          records)
      (insert-file-contents file)
      (goto-char (point-min))
      (while (not (eobp))
        ;; Most of a file is records of requests, which are long; they start
        ;; with their type, and are skipped without parsing them.
        (if (looking-at-p
             "{\"type\":\"\\(?:api-\\|data-flow\\|file-history\\|queue-\\)")
            (forward-line 1)
          (when-let* ((record (codex-ide-claude-store--parse-line))
                      ((alist-get 'uuid record)))
            (push record records))))
      (nreverse records))))

(defun codex-ide-claude-store--chain (records)
  "Return a hash table of the ids on the branch of RECORDS in use.
That is the one its last message is on.  Where the branch cannot be
followed further, earlier records are taken to belong to it."
  (let ((by-id (make-hash-table :test #'equal))
        (chain (make-hash-table :test #'equal))
        (index 0)
        (id (alist-get 'uuid (seq-find #'codex-ide-claude-store--message-p
                                       (reverse records)))))
    (dolist (record records)
      (puthash (alist-get 'uuid record) (cons index record) by-id)
      (setq index (1+ index)))
    (while id
      (let* ((entry (gethash id by-id))
             (record (cdr entry))
             (parent (or (alist-get 'parentUuid record)
                         (alist-get 'logicalParentUuid record))))
        (puthash id t chain)
        (cond
         ((or (null parent) (gethash parent chain)) (setq id nil))
         ((gethash parent by-id) (setq id parent))
         (t
          (dolist (earlier (seq-take records (car entry)))
            (puthash (alist-get 'uuid earlier) t chain))
          (setq id nil)))))
    chain))

(defun codex-ide-claude-store--message (record)
  "Return RECORD as the message Claude sent when it happened."
  (if-let* ((details (alist-get 'toolUseResult record)))
      (let ((content (alist-get 'content (alist-get 'message record))))
        `((tool_use_result . ,details)
          ,@(when (alist-get 'toolDenialKind record)
              `((tool_result_meta
                 . ,(mapcar
                     (lambda (block)
                       `((id . ,(alist-get 'tool_use_id block))
                         (permission_decision . ((decision . "reject")))))
                     content))))
          ,@record))
    record))

(defun codex-ide-claude-store--time (record)
  "Return when RECORD was written, in milliseconds since the epoch, or nil."
  (when-let* ((timestamp (alist-get 'timestamp record))
              ((stringp timestamp))
              ;; With FORM t, the fraction of a second is kept.
              (time (ignore-errors
                      (encode-time (iso8601-parse timestamp t)))))
    (round (* 1000 (float-time time)))))

(defun codex-ide-claude-store--timed (item started completed)
  "Return ITEM with STARTED and COMPLETED, in milliseconds, as its times."
  `(,@(and started `((startedAtMs . ,started)))
    ,@(and completed `((completedAtMs . ,completed)))
    ,@item))

(defun codex-ide-claude-store--event-items (events time starts)
  "Return the items EVENTS completed, with their times.
TIME is when the record EVENTS came from was written, in milliseconds, or
nil.  STARTS is a hash table of when each item began; items EVENTS begin are
added to it, and an item began when it was completed unless it is there."
  (let (items)
    (dolist (event events)
      (when-let* ((item (plist-get (cdr event) :item)))
        (let ((id (alist-get 'id item)))
          (pcase (car event)
            ('item-started
             (when (and id time (not (gethash id starts)))
               (puthash id time starts)))
            ('item-completed
             (push (codex-ide-claude-store--timed
                    item (or (and id (gethash id starts)) time) time)
                   items))))))
    (nreverse items)))

(defun codex-ide-claude-store--user-item (record text)
  "Return the item of the TEXT the user sent with RECORD."
  (let ((time (codex-ide-claude-store--time record)))
    (codex-ide-claude-store--timed
     `((id . ,(alist-get 'uuid record)) (type . "userMessage")
       (content . (((type . "text") (text . ,text)))))
     time time)))

(defun codex-ide-claude-store--turn-times (started ended)
  "Return the times of a turn from STARTED to ENDED, in milliseconds.
They are given as Codex gives a turn's: in seconds, and its duration."
  `(,@(and started `((startedAt . ,(/ started 1000))))
    ,@(and ended `((completedAt . ,(/ ended 1000))))
    ,@(and started ended (>= ended started)
           `((durationMs . ,(- ended started))))))

(defun codex-ide-claude-store--turns (records)
  "Return the turns RECORDS hold, oldest first.
A turn starts with a prompt and has the prompt's id.  Turns and items have
the times their records were written."
  (let ((chain (codex-ide-claude-store--chain records))
        (state (codex-ide-claude-events-make-state))
        (starts (make-hash-table :test #'equal))
        turns id items skipping started ended)
    (cl-flet ((add (new) (setq items (append (reverse new) items)))
              (finish ()
                (setq items
                      (append (reverse
                               (codex-ide-claude-store--event-items
                                (codex-ide-claude-events-translate
                                 state '((type . "result")))
                                ended starts))
                              items))
                (when items
                  (push `((id . ,id) (status . "completed")
                          ,@(codex-ide-claude-store--turn-times started ended)
                          (itemsView . "full") (items . ,(nreverse items)))
                        turns))
                (setq items nil started nil ended nil)))
      (dolist (record records)
        (let ((uuid (alist-get 'uuid record))
              (time (codex-ide-claude-store--time record)))
          (if-let* ((prompt (codex-ide-claude-store--prompt record)))
              (progn
                (setq skipping (not (gethash uuid chain)))
                (unless skipping
                  (finish)
                  (setq id uuid started time ended time)
                  (add (list (codex-ide-claude-store--user-item
                              record prompt)))))
            (unless (or skipping
                        (codex-ide-claude-items-true-p
                         (alist-get 'isSidechain record)))
              (setq id (or id uuid)
                    started (or started time)
                    ended (or time ended))
              (if-let* ((steering (codex-ide-claude-store--steering record)))
                  (add (list (codex-ide-claude-store--user-item
                              record steering)))
                ;; A record in an unknown form must not hide the others.
                (add (ignore-errors
                       (codex-ide-claude-store--event-items
                        (codex-ide-claude-events-translate
                         state
                         (codex-ide-claude-store--message record))
                        time starts))))))))
      (finish))
    (nreverse turns)))

(defun codex-ide-claude-store--records-through (records message-id)
  "Return RECORDS up to and with the one whose id is MESSAGE-ID."
  (if-let* ((index (seq-position records message-id
                                 (lambda (record id)
                                   (equal (alist-get 'uuid record) id)))))
      (seq-take records (1+ index))
    (error "Claude has no stored message %s" message-id)))

(defun codex-ide-claude-store-turn-end (id turn-id)
  "Return the id of the last message of turn TURN-ID in the session ID.
Return nil when the session has no such turn."
  (when-let* ((file (codex-ide-claude-store--file id)))
    (let* ((records (codex-ide-claude-store--records file))
           (chain (codex-ide-claude-store--chain records))
           end)
      (catch 'done
        (dolist (record records)
          (let ((uuid (alist-get 'uuid record)))
            (when (gethash uuid chain)
              (cond
               ((equal uuid turn-id) (setq end uuid))
               ((null end))
               ((codex-ide-claude-store--prompt record) (throw 'done nil))
               ;; The summary of a compaction comes before the prompt that
               ;; asked for it, but is no part of the turn before.
               ((and (codex-ide-claude-store--message-p record)
                     (not (codex-ide-claude-items-true-p
                           (alist-get 'isCompactSummary record)))
                     (not (codex-ide-claude-items-true-p
                           (alist-get 'isMeta record))))
                (setq end uuid)))))))
      end)))

(defun codex-ide-claude-store-read (id &optional include-turns message-id)
  "Return the session ID as a thread, with INCLUDE-TURNS also its turns.
With MESSAGE-ID, leave out what comes after that message.  Signal an error
when the session is not stored."
  (let* ((file (or (codex-ide-claude-store--file id)
                   (error "Claude has no stored session %s" id)))
         (thread (or (codex-ide-claude-store--listed-thread file)
                     (error "Nothing was said in Claude's session %s" id)))
         (thread (codex-ide-claude-store--with-status
                  thread (codex-ide-claude-store-running))))
    (if include-turns
        (append thread
                (let ((records (codex-ide-claude-store--records file)))
                  `((turns . ,(codex-ide-claude-store--turns
                               (if message-id
                                   (codex-ide-claude-store--records-through
                                    records message-id)
                                 records))))))
      thread)))

(defun codex-ide-claude-store-p (id)
  "Return non-nil when Claude stores a session ID."
  (and (codex-ide-claude-store--file id) t))

;;;; Changing

(defun codex-ide-claude-store-check-closed (id)
  "Signal an error when a running Claude has the session ID open.
Claude does not guard against two processes writing to one session."
  (when-let* ((record (gethash id (codex-ide-claude-store-running))))
    (user-error
     "This session is open in another Claude (process %s%s); close it there, \
or fork it"
     (alist-get 'pid record)
     (if (equal (alist-get 'kind record) "bg") ", in the background" ""))))

(defun codex-ide-claude-store-rename (id name)
  "Give the session ID, which must not be open, the title NAME."
  (codex-ide-claude-store-check-closed id)
  (let ((file (or (codex-ide-claude-store--file id)
                  (error "Claude has no stored session %s" id)))
        (coding-system-for-write 'utf-8-unix))
    (write-region
     (mapconcat (lambda (record) (concat (json-encode record) "\n"))
                ;; The two records Claude's own renaming writes.
                `(((type . "custom-title") (customTitle . ,name)
                   (sessionId . ,id))
                  ((type . "agent-name") (agentName . ,name)
                   (sessionId . ,id)))
                "")
     nil file t 'silent)))

(defun codex-ide-claude-store-delete (id)
  "Delete the session ID, which must not be open.
It goes to the trash when `delete-by-moving-to-trash' is non-nil."
  (codex-ide-claude-store-check-closed id)
  (let* ((file (or (codex-ide-claude-store--file id)
                   (error "Claude has no stored session %s" id)))
         (directory (file-name-sans-extension file)))
    (delete-file file t)
    (when (file-directory-p directory)
      (delete-directory directory t t))
    (remhash file codex-ide-claude-store--cache)))

(provide 'codex-ide-claude-store)

;;; codex-ide-claude-store.el ends here
