;;; codex-ide-session-tests.el --- Tests for codex-ide-session -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for Codex session and process lifecycle behavior.

;;; Code:

(require 'ert)
(require 'codex-ide-test-fixtures)
(require 'codex-ide)

(ert-deftest codex-ide-close-session-kills-buffer-and-clears-local-state ()
  (let ((project-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
        (let* ((session (codex-ide--create-process-session))
               (buffer (codex-ide-session-buffer session))
               (process (codex-ide-session-process session)))
          (setf (codex-ide-session-thread-id session) "thread-close")
          (should (buffer-live-p buffer))
          (should (memq session codex-ide--sessions))
          (should (codex-ide--close-session session))
          (should-not (buffer-live-p buffer))
          (should-not (process-live-p process))
          (should-not (memq session codex-ide--sessions)))))))

(defun codex-ide-session-test--thread-read (thread-id)
  "Return a minimal replayable `thread/read` response for THREAD-ID."
  `((thread . ((id . ,thread-id)))
    (turns . (((id . "stored-turn")
               (items . (((type . "userMessage")
                          (content . (((type . "text")
                                       (text . "Stored prompt")))))
                         ((type . "agentMessage")
                          (id . "stored-response")
                          (text . "Stored response")))))))))

(ert-deftest codex-ide-app-server-daemon-command-uses-proxy ()
  (let ((codex-ide-cli-path "/tmp/codex")
        (codex-ide-app-server-transport 'daemon)
        (codex-ide-cli-extra-flags "--enable feature-name"))
    (should (equal (codex-ide--app-server-command)
                   '("/tmp/codex" "app-server" "proxy"
                     "--enable" "feature-name")))))

(ert-deftest codex-ide-ensure-app-server-daemon-starts-idempotently ()
  (let ((codex-ide-cli-path "/tmp/codex")
        command)
    (cl-letf (((symbol-function 'call-process)
               (lambda (program _infile _destination _display &rest args)
                 (setq command (cons program args))
                 (insert "daemon ready")
                 0)))
      (should (codex-ide--ensure-app-server-daemon))
      (should (equal command
                     '("/tmp/codex" "app-server" "daemon" "start"))))))

(ert-deftest codex-ide-ensure-app-server-daemon-reports-startup-failure ()
  (cl-letf (((symbol-function 'call-process)
             (lambda (&rest _)
               (insert "daemon unavailable")
               7)))
    (let ((err (should-error (codex-ide--ensure-app-server-daemon)
                             :type 'user-error)))
      (should (string-match-p
               "Unable to start shared Codex daemon: daemon unavailable"
               (error-message-string err))))))

(ert-deftest codex-ide-daemon-session-configures-websocket-transport ()
  (let ((project-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture project-dir
      (let ((codex-ide-app-server-transport 'daemon))
        (codex-ide-test-with-fake-processes
          (let (daemon-started)
            (cl-letf (((symbol-function 'codex-ide--ensure-app-server-daemon)
                       (lambda ()
                         (setq daemon-started t))))
              (let* ((session (codex-ide--create-process-session))
                     (process (codex-ide-session-process session))
                     (make-spec
                      (plist-get (codex-ide-test-process-plist process)
                                 :make-process-spec)))
                (should daemon-started)
                (should (equal (plist-get make-spec :command)
                               (list codex-ide-cli-path "app-server" "proxy")))
                (should (eq (plist-get make-spec :coding) 'binary))
                (should (eq (plist-get make-spec :filter)
                            #'codex-ide-websocket-process-filter))
                (should (eq (process-get process 'codex-ide-websocket-state)
                            'handshake))))))))))

(ert-deftest codex-ide-process-filter-joins-large-line-once ()
  "Many chunks for one JSON line must trigger one full-line assembly."
  (let ((project-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
        (let* ((session (codex-ide--create-process-session))
               (process (codex-ide-session-process session))
               (join-function (symbol-function 'codex-ide--join-process-line))
               (join-count 0)
               received)
          (cl-letf (((symbol-function 'codex-ide--join-process-line)
                     (lambda (fragments partial piece)
                       (setq join-count (1+ join-count))
                       (funcall join-function fragments partial piece)))
                    ((symbol-function 'codex-ide--process-message)
                     (lambda (_session line) (setq received line))))
            (dotimes (_ 512)
              (codex-ide--process-filter process "abcdefgh"))
            (should (zerop join-count))
            (codex-ide--process-filter process "\n")
            (should (= join-count 1))
            (should (= (length received) (* 512 8)))))))))

(ert-deftest codex-ide-incoming-json-log-preview-is-bounded ()
  (let (logged)
    (cl-letf (((symbol-function 'codex-ide-log-message)
               (lambda (_session format-string &rest args)
                 (setq logged (apply #'format format-string args)))))
      (codex-ide--log-incoming-json 'session "Incoming: "
                                    (make-string 20000 ?x)))
    (should (< (length logged) 8300))
    (should (string-match-p "11808 chars omitted" logged))))

(ert-deftest codex-ide-ensure-query-session-retires-stale-query-session ()
  (let ((project-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
        (cl-letf (((symbol-function 'codex-ide--request-sync)
                   (lambda (_session method _params)
                     (pcase method
                       ("initialize" '((ok . t)))
                       (_ (ert-fail (format "Unexpected method %s" method)))))))
          (let ((query-session
                 (codex-ide--ensure-query-session-for-thread-selection project-dir))
                (session nil))
            (let ((default-directory project-dir))
              (setq session (codex-ide--create-process-session)))
            (should (eq (codex-ide--ensure-query-session-for-thread-selection
                         project-dir)
                        session))
            (should-not (memq query-session codex-ide--sessions))
            (should-not (process-live-p
                         (codex-ide-session-process query-session)))
            (should-not (process-live-p
                         (codex-ide-session-stderr-process query-session)))))))))

(ert-deftest codex-ide-show-or-resume-thread-retires-query-only-session ()
  (let ((project-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
        (cl-letf (((symbol-function 'codex-ide--request-sync)
                   (lambda (_session method _params)
                     (pcase method
                       ("initialize" '((ok . t)))
                       ("thread/read"
                        (codex-ide-session-test--thread-read "stored-thread"))
                       ("thread/resume" '((thread . ((id . "stored-thread")))))
                       (_ (ert-fail (format "Unexpected method %s" method))))))
                  ((symbol-function 'codex-ide-display-buffer)
                   (lambda (_buffer &optional _action) (selected-window))))
          (let ((query-session
                 (codex-ide--ensure-query-session-for-thread-selection project-dir)))
            (let ((session
                   (codex-ide--show-or-resume-thread "stored-thread" project-dir)))
              (should-not (eq session query-session))
              (should (equal codex-ide--sessions (list session)))
              (should (codex-ide--input-prompt-active-p session))
              (should-not (process-live-p
                           (codex-ide-session-process query-session)))
              (should-not (process-live-p
                           (codex-ide-session-stderr-process query-session))))))))))

(ert-deftest codex-ide-resumed-session-restores-persisted-plan-mode ()
  (let ((project-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
        (cl-letf (((symbol-function 'codex-ide--request-sync)
                   (lambda (_session method _params)
                     (pcase method
                       ("initialize" '((ok . t)))
                       ("thread/read"
                        (codex-ide-session-test--thread-read "stored-plan"))
                       ("thread/resume"
                        '((thread . ((id . "stored-plan")))
                          (collaborationMode
                           . ((mode . "plan")
                              (settings . ((model . "gpt-test")))))))
                       (_ (ert-fail (format "Unexpected method %s" method))))))
                  ((symbol-function 'codex-ide-display-buffer)
                   (lambda (_buffer &optional _action) (selected-window))))
          (let ((session
                 (codex-ide--show-or-resume-thread
                  "stored-plan" project-dir)))
            (should (codex-ide-plan-mode-p session))
            (with-current-buffer (codex-ide-session-buffer session)
              (should (eq (codex-ide-slash-command-toggle-plan) 'default)))
            (should-not (codex-ide-plan-mode-p session))))))))

(ert-deftest codex-ide-show-or-resume-thread-keeps-prompt-on-restore-error ()
  (let ((project-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
        (cl-letf (((symbol-function 'codex-ide--request-sync)
                   (lambda (_session method _params)
                     (pcase method
                       ("initialize" '((ok . t)))
                       ("thread/read"
                        (codex-ide-session-test--thread-read "stored-thread"))
                       ("thread/resume" '((thread . ((id . "stored-thread")))))
                       (_ (ert-fail (format "Unexpected method %s" method))))))
                  ((symbol-function 'codex-ide--restore-thread-read-transcript)
                   (lambda (&rest _)
                     (signal 'wrong-type-argument
                             '(number-or-marker-p nil))))
                  ((symbol-function 'codex-ide-display-buffer)
                   (lambda (_buffer &optional _action) (selected-window))))
          (should-error
           (codex-ide--show-or-resume-thread "stored-thread" project-dir)
           :type 'wrong-type-argument)
          (let ((session (car codex-ide--sessions)))
            (should session)
            (should (codex-ide--input-prompt-active-p session))))))))

(ert-deftest codex-ide-show-or-resume-thread-prefers-buffer-across-directories ()
  (let* ((root-dir (codex-ide-test--make-temp-project))
         (buffer-dir (expand-file-name "buffer-dir" root-dir))
         (recorded-dir (expand-file-name "recorded-dir" root-dir)))
    (make-directory buffer-dir t)
    (make-directory recorded-dir t)
    (codex-ide-test-with-fixture root-dir
      (codex-ide-test-with-fake-processes
        (let (session shown)
          (let ((default-directory buffer-dir))
            (setq session (codex-ide--create-process-session)))
          (setf (codex-ide-session-thread-id session) "shared-thread"
                (codex-ide-session-status session) "idle")
          (cl-letf (((symbol-function 'codex-ide--show-session-buffer)
                     (lambda (candidate &rest _)
                       (setq shown candidate)
                       candidate))
                    ((symbol-function 'codex-ide--create-process-session)
                     (lambda (&rest _)
                       (ert-fail "Must not create another session")))
                    ((symbol-function 'codex-ide--resume-thread-into-session)
                     (lambda (&rest _)
                       (ert-fail "Must not resume an already open thread")))
                    ((symbol-function 'codex-ide--schedule-usage-refresh)
                     #'ignore))
            (should
             (eq (codex-ide--show-or-resume-thread
                  "shared-thread" recorded-dir)
                 session))
            (should (eq shown session))))))))

(ert-deftest codex-ide-change-working-directory-forks-and-updates-buffer ()
  (let* ((source-dir (codex-ide-test--make-temp-project))
         (destination-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture source-dir
      (codex-ide-test-with-fake-processes
        (let* ((session (codex-ide--create-process-session))
               (buffer (codex-ide-session-buffer session))
               fork-arguments
               unsubscribed)
          (setf (codex-ide-session-thread-id session) "source-thread"
                (codex-ide-session-status session) "idle")
          (cl-letf (((symbol-function 'codex-ide--fork-thread-id)
                     (lambda (fork-session thread-id &rest keys)
                       (setq fork-arguments
                             (list fork-session thread-id
                                   (plist-get keys :directory)))
                       "moved-thread"))
                    ((symbol-function 'codex-ide--read-thread)
                     (lambda (_session thread-id include-turns)
                       (should (equal thread-id "moved-thread"))
                       (should include-turns)
                       (codex-ide-session-test--thread-read thread-id)))
                    ((symbol-function 'codex-ide--request-sync)
                     (lambda (_session method params)
                       (should (equal method "thread/unsubscribe"))
                       (setq unsubscribed (alist-get 'threadId params))))
                    ((symbol-function 'codex-ide-mention-refresh-skill-cache)
                     #'ignore)
                    ((symbol-function 'codex-ide--update-header-line)
                     #'ignore))
            (with-current-buffer buffer
              (should (eq (codex-ide-change-working-directory destination-dir)
                          session))))
          (should (equal fork-arguments
                         (list session "source-thread"
                               (directory-file-name destination-dir))))
          (should (equal unsubscribed "source-thread"))
          (should (equal (codex-ide-session-thread-id session) "moved-thread"))
          (should (equal (codex-ide-session-directory session)
                         (directory-file-name destination-dir)))
          (with-current-buffer buffer
            (should (equal default-directory
                           (file-name-as-directory
                            (directory-file-name destination-dir))))
            (should (equal (buffer-name)
                           (codex-ide--session-buffer-name
                            (directory-file-name destination-dir))))
            (should (string-match-p
                     (regexp-quote
                      (format "Project: %s"
                              (abbreviate-file-name
                               (directory-file-name destination-dir))))
                     (buffer-string)))))))))

(ert-deftest codex-ide-change-working-directory-requires-idle-session ()
  (let* ((directory (codex-ide-test--make-temp-project))
         (session (make-codex-ide-session
                   :directory directory
                   :buffer (current-buffer)
                   :thread-id "thread-1"
                   :current-turn-id "turn-1"
                   :status "running")))
    (cl-letf (((symbol-function 'codex-ide--session-for-current-buffer)
               (lambda () session)))
      (should-error
       (codex-ide-change-working-directory directory)
       :type 'user-error))))

(ert-deftest codex-ide-process-message-defers-gc-only-for-large-lines ()
  (let ((gc-cons-threshold 800000)
        thresholds)
    (cl-letf (((symbol-function 'codex-ide--process-message-1)
               (lambda (_session _line) (push gc-cons-threshold thresholds))))
      (codex-ide--process-message 'session "{}")
      (codex-ide--process-message
       'session (make-string (1+ codex-ide--large-payload-chars) ?x)))
    (should (equal (nreverse thresholds)
                   (list 800000 codex-ide--deferred-gc-threshold)))
    (should (= gc-cons-threshold 800000))))

(provide 'codex-ide-session-tests)

;;; codex-ide-session-tests.el ends here
