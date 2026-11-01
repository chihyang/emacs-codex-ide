;;; codex-ide-shell-command.el --- Local shell commands for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; This module recognizes leading-`!' session prompts, reads commands with the
;; stock Emacs shell-command minibuffer, and runs them synchronously.  Transcript
;; presentation remains in `codex-ide-transcript'.

;;; Code:

(require 'shell)
(require 'subr-x)
(require 'codex-ide-core)

(defvar shell-command-history)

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

(provide 'codex-ide-shell-command)

;;; codex-ide-shell-command.el ends here
