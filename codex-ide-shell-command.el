;;; codex-ide-shell-command.el --- Local shell commands for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; This module recognizes leading-`!' session prompts, reads commands with the
;; stock Emacs shell-command minibuffer, and runs them synchronously.  It also
;; keeps each command with its output until the session's next prompt, which
;; tells the agent about them.  Transcript presentation remains in
;; `codex-ide-transcript'.

;;; Code:

(require 'shell)
(require 'subr-x)
(require 'codex-ide-core)

(defvar shell-command-history)

(defconst codex-ide-shell-command-open-tag "[Local shell commands]")
(defconst codex-ide-shell-command-close-tag "[/Local shell commands]")

(defconst codex-ide-shell-command--output-limit 10000
  "Maximum number of characters of one command's output to send.")

(defconst codex-ide-shell-command--pending-limit 10
  "Maximum number of commands to send with one prompt.")

(defun codex-ide-shell-command-prompt-p (prompt)
  "Return non-nil when PROMPT denotes a local shell command."
  (and (stringp prompt)
       (string-prefix-p "!" prompt)))

(defun codex-ide-shell-command-from-prompt (prompt)
  "Return the command portion of shell PROMPT.
Signal a user error when PROMPT contains no command."
  (unless (codex-ide-shell-command-prompt-p prompt)
    (user-error "Prompt is not a shell command"))
  (let ((command (string-trim (substring prompt 1))))
    (when (string-empty-p command)
      (user-error "Shell command is empty"))
    command))

(defun codex-ide-shell-command-read ()
  "Read and return a shell command using the stock Emacs minibuffer.
This preserves normal executable and file-name completion, including any
completion frontend configured by the user."
  (read-shell-command "Shell command: " nil 'shell-command-history))

(defun codex-ide-shell-command-execute (command directory)
  "Run shell COMMAND synchronously in DIRECTORY.

Return a plist with `:status', `:output', and, when applicable, `:exit-code',
`:signal', or `:error'.  A quit interrupts the child process using the normal
`call-process-shell-command' behavior and is represented by an `interrupted'
status so the caller can finish transcript bookkeeping before re-signaling it."
  (add-to-history 'shell-command-history command)
  (with-temp-buffer
    (let ((default-directory (file-name-as-directory
                              (expand-file-name directory)))
          status
          exit-code
          signal
          execution-error)
      (condition-case err
          (let ((result
                 (call-process-shell-command
                  command nil (list (current-buffer) t) t)))
            (if (integerp result)
                (setq status (if (zerop result) 'success 'failed)
                      exit-code result)
              (setq status 'failed
                    signal result)))
        (quit
         (setq status 'interrupted))
        (error
         (setq status 'error
               execution-error err)))
      (list :status status
            :output (buffer-string)
            :exit-code exit-code
            :signal signal
            :error execution-error))))

(defun codex-ide-shell-command-result-detail (result)
  "Return a short description of how the command with RESULT ended."
  (pcase (plist-get result :status)
    ('success "Success")
    ('interrupted "Interrupted")
    ('error (format "Failed: %s"
                    (error-message-string (plist-get result :error))))
    (_ (if-let* ((exit-code (plist-get result :exit-code)))
           (format "Failed with exit code %s" exit-code)
         (format "Failed: %s" (or (plist-get result :signal)
                                  "unknown process failure"))))))

;;;; Telling the agent

(defun codex-ide-shell-command-remember (session command directory result)
  "Keep COMMAND, run in DIRECTORY with RESULT, for SESSION's next prompt.
Only the latest commands are kept."
  (codex-ide--session-metadata-put
   session
   :pending-shell-commands
   (last (append (codex-ide--session-metadata-get
                  session :pending-shell-commands)
                 (list (list :command command
                             :directory directory
                             :result result)))
         codex-ide-shell-command--pending-limit)))

(defun codex-ide-shell-command-forget (session)
  "Forget the commands kept for SESSION's next prompt."
  (codex-ide--session-metadata-put session :pending-shell-commands nil))

(defun codex-ide-shell-command--shorten (output)
  "Return OUTPUT without its middle when it is too long.
The end is kept because errors are usually there."
  (let ((excess (- (length output) codex-ide-shell-command--output-limit))
        (half (/ codex-ide-shell-command--output-limit 2)))
    (if (<= excess 0)
        output
      (concat (substring output 0 half)
              (format "\n[... %d characters left out ...]\n" excess)
              (substring output (- half))))))

(defun codex-ide-shell-command--format (entry)
  "Return the description of the kept command ENTRY for the agent."
  (let* ((result (plist-get entry :result))
         (output (string-trim-right (or (plist-get result :output) ""))))
    (string-join
     (delq nil
           (list (format "In %s:" (plist-get entry :directory))
                 (concat "$ " (plist-get entry :command))
                 (unless (string-empty-p output)
                   (codex-ide-shell-command--shorten output))
                 (format "(%s)"
                         (codex-ide-shell-command-result-detail result))))
     "\n")))

(defun codex-ide-shell-command-pending-context (session)
  "Return what to tell the agent about the commands kept for SESSION, or nil.
The value is an alist of `formatted', the block to put before the prompt, and
`summary', a line that tells the user what is sent."
  (when-let* ((entries (codex-ide--session-metadata-get
                        session :pending-shell-commands)))
    `((formatted
       . ,(concat
           codex-ide-shell-command-open-tag "\n"
           "The user ran these commands since the previous prompt:\n\n"
           ;; The block ends at its first closing tag, so output must not
           ;; contain one.
           (string-replace
            codex-ide-shell-command-close-tag
            "[ /Local shell commands]"
            (mapconcat #'codex-ide-shell-command--format entries "\n\n"))
           "\n" codex-ide-shell-command-close-tag "\n"))
      (summary
       . ,(if (cdr entries)
              (format "Shell output: %d commands" (length entries))
            (format "Shell output: %s"
                    (truncate-string-to-width
                     (replace-regexp-in-string
                      "\n" " " (plist-get (car entries) :command))
                     40 nil nil "...")))))))

(provide 'codex-ide-shell-command)

;;; codex-ide-shell-command.el ends here
