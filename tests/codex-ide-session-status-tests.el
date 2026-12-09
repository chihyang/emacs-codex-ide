;;; codex-ide-session-status-tests.el --- Tests for session status -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'codex-ide)
(require 'codex-ide-session-status)
(require 'codex-ide-test-fixtures)

(ert-deftest codex-ide-session-status-shows-current-session-details ()
  (let ((project-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture project-dir
				 (let ((codex-ide-app-server-transport 'stdio))
				   (codex-ide-test-with-fake-processes
				    (let* ((session (codex-ide--create-process-session))
					   (buffer (codex-ide-session-buffer session))
					   (captured nil))
				      (setf (codex-ide-session-thread-id session) "thread-123"
					    (codex-ide-session-current-turn-id session) "turn-456")
				      (codex-ide--set-session-status session "running")
				      (codex-ide-config-set-session-value 'model "test-model" session)
				      (codex-ide--session-metadata-put
				       session :token-usage
				       (codex-ide-protocol-payloads-token-usage '((last . ((totalTokens . 250)))
					 (total . ((totalTokens . 1000)))
					 (modelContextWindow . 1000))))
				      (codex-ide--session-metadata-put
				       session :rate-limits
				       (codex-ide-protocol-payloads-rate-limits '((primary . ((usedPercent . 20)
						     (windowDurationMins . 300))))))
				      (cl-letf (((symbol-function 'codex-ide-transcript-append-status-block)
						 (lambda (target heading details)
						   (setq captured (list target heading details)))))
					(with-current-buffer buffer
					  (codex-ide-show-session-status)))
				      (should (eq (nth 0 captured) buffer))
				      (should (equal (nth 1 captured) "Session status"))
				      (let ((details (nth 2 captured)))
					(should (member "State: running" details))
					(should (member "Thread: thread-123" details))
					(should (member "Turn: turn-456" details))
					(should (member "Transport: stdio" details))
					(should (member "Model: test-model" details))
					(should (member "Collaboration mode: default" details))
					(should (member "Context: 250 / 1000 tokens (25.0%)" details))
					(should (member "Total tokens: 1000" details))
					(should (member "Quota: 20%/5h" details)))))))))

(ert-deftest codex-ide-session-status-shows-unavailable-usage ()
  (let ((session (make-instance 'codex-ide-session :directory default-directory)))
    (let ((details (codex-ide-session-status--details session)))
      (should (member "Context: unavailable" details))
      (should (member "Quota: unavailable" details)))))

(ert-deftest codex-ide-session-status-requires-current-session ()
  (let ((codex-ide--session nil)
        (codex-ide--sessions nil))
    (should-error (codex-ide-show-session-status) :type 'user-error)))

(provide 'codex-ide-session-status-tests)

;;; codex-ide-session-status-tests.el ends here
