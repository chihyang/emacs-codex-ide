;;; codex-ide-compaction-tests.el --- Tests for Codex context compaction -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for `codex-ide-compaction'.

;;; Code:

(require 'ert)
(require 'codex-ide-compaction)

(ert-deftest codex-ide-compact-requests-current-thread-compaction ()
  (with-temp-buffer
    (let ((session
           (make-codex-ide-session
            :thread-id "thread-1"
            :process 'process))
          request
          message-text)
      (setq-local codex-ide--session session)
      (cl-letf (((symbol-function 'process-live-p) (lambda (_process) t))
                ((symbol-function 'codex-ide--start-thread-compaction)
                 (lambda (request-session thread-id)
                   (setq request (list request-session thread-id))))
                ((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (setq message-text (apply #'format format-string args)))))
        (should (eq (codex-ide-compact)
                    :codex-ide-slash-command-started-turn))
        (should (equal request (list session "thread-1")))
        (should (equal message-text "Codex context compaction started"))))))

(ert-deftest codex-ide-compact-requires-current-thread ()
  (with-temp-buffer
    (setq-local codex-ide--session
                (make-codex-ide-session :process 'process))
    (should-error (codex-ide-compact) :type 'user-error)))

(ert-deftest codex-ide-compact-rejects-active-turn ()
  (with-temp-buffer
    (setq-local codex-ide--session
                (make-codex-ide-session
                 :thread-id "thread-1"
                 :current-turn-id "turn-1"
                 :process 'process))
    (should-error (codex-ide-compact) :type 'user-error)))

(ert-deftest codex-ide-compact-requires-live-session-process ()
  (with-temp-buffer
    (setq-local codex-ide--session
                (make-codex-ide-session
                 :thread-id "thread-1"
                 :process nil))
    (should-error (codex-ide-compact) :type 'user-error)))

(provide 'codex-ide-compaction-tests)

;;; codex-ide-compaction-tests.el ends here
