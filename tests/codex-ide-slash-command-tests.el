;;; codex-ide-slash-command-tests.el --- Tests for codex-ide slash commands -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for `codex-ide-slash-command'.

;;; Code:

(require 'ert)
(require 'codex-ide)
(require 'codex-ide-slash-command)
(require 'codex-ide-test-fixtures)

(defvar codex-ide-slash-command-test--called nil)

(defun codex-ide-slash-command-test--command ()
  "Record that a test slash command was invoked."
  (interactive)
  (setq codex-ide-slash-command-test--called t))

(ert-deftest codex-ide-slash-command-default-registry-contains-session-commands ()
  (should (equal (codex-ide-slash-command-names)
                 '("agents" "buffers" "cd" "compact" "diff" "fast" "fork" "loop"
                   "model" "permissions" "plan" "plugins" "reasoning" "sessions" "settings" "skills"
                   "status"
                   "subagents")))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "agents"))
              'codex-ide-agents))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "compact"))
              'codex-ide-compact))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "cd"))
              'codex-ide-change-working-directory))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "loop"))
              'codex-ide-loop-jump-or-create))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "model"))
              'codex-ide-slash-command-set-model))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "reasoning"))
              'codex-ide-slash-command-set-reasoning-effort))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "fast"))
              'codex-ide-slash-command-toggle-fast))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "fork"))
              'codex-ide-slash-command-fork))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "plan"))
              'codex-ide-slash-command-toggle-plan))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "plugins"))
              'codex-ide-slash-command-plugins))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "sessions"))
              'codex-ide-sessions))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "skills"))
              'codex-ide-slash-command-skills))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "status"))
              'codex-ide-show-session-status))
  (should (eq (codex-ide-slash-command-entry-command
               (codex-ide-slash-command-lookup "subagents"))
              'codex-ide-subagents))
  (should-not (codex-ide-slash-command-lookup "menu"))
  (should-not (codex-ide-slash-command-lookup "config"))
  (should-not (codex-ide-slash-command-lookup "reset"))
  (should-not (codex-ide-slash-command-lookup "stop")))

(ert-deftest codex-ide-slash-command-dispatches-known-command ()
  (let ((codex-ide-slash-commands
         '(("test" codex-ide-slash-command-test--command "Test command.")))
        (codex-ide-slash-command-test--called nil))
    (should (codex-ide-slash-command-dispatch-prompt "/test"))
    (should codex-ide-slash-command-test--called)))

(ert-deftest codex-ide-slash-command-loop-dispatches-loop-command ()
  (let (called)
    (cl-letf (((symbol-function 'codex-ide-loop-jump-or-create)
               (lambda ()
                 (interactive)
                 (setq called t))))
      (should (codex-ide-slash-command-dispatch-prompt "/loop"))
      (should called))))

(ert-deftest codex-ide-slash-command-agents-dispatches-global-browser ()
  (let (called)
    (cl-letf (((symbol-function 'codex-ide-agents)
               (lambda ()
                 (interactive)
                 (setq called t))))
      (should (codex-ide-slash-command-dispatch-prompt "/agents"))
      (should called))))

(ert-deftest codex-ide-slash-command-compact-dispatches-compaction ()
  (let (called)
    (cl-letf (((symbol-function 'codex-ide-compact)
               (lambda ()
                 (interactive)
                 (setq called t))))
      (should (codex-ide-slash-command-dispatch-prompt "/compact"))
      (should called))))

(ert-deftest codex-ide-slash-command-cd-dispatches-directory-change ()
  (let (called)
    (cl-letf (((symbol-function 'codex-ide-change-working-directory)
               (lambda ()
                 (interactive)
                 (setq called t))))
      (should (codex-ide-slash-command-dispatch-prompt "/cd"))
      (should called))))

(ert-deftest codex-ide-slash-command-fork-forks-and-opens-current-session ()
  (let* ((directory (codex-ide-test--make-temp-project))
         (session (make-codex-ide-session
                   :directory directory
                   :thread-id "source-thread"))
         forked opened prompt)
    (cl-letf (((symbol-function 'codex-ide-slash-command--current-session)
               (lambda () session))
              ((symbol-function 'yes-or-no-p)
               (lambda (text) (setq prompt text) t))
              ((symbol-function 'codex-ide--fork-thread-id)
               (lambda (fork-session thread-id)
                 (setq forked (list fork-session thread-id))
                 "forked-thread"))
              ((symbol-function 'codex-ide--show-or-resume-thread)
               (lambda (thread-id thread-directory)
                 (setq opened (cons thread-id thread-directory)))))
      (should (equal (codex-ide-slash-command-fork) "forked-thread")))
    (should (equal forked (list session "source-thread")))
    (should (equal opened
                   (cons "forked-thread"
                         (file-name-as-directory directory))))
    (should (string-match-p "Fork Codex session source-thread" prompt))))

(ert-deftest codex-ide-slash-command-fork-requires-current-thread ()
  (let ((session (make-codex-ide-session :directory default-directory)))
    (cl-letf (((symbol-function 'codex-ide-slash-command--current-session)
               (lambda () session)))
      (should-error (codex-ide-slash-command-fork) :type 'user-error))))

(ert-deftest codex-ide-slash-command-plan-toggles-current-session ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (cl-letf (((symbol-function 'codex-ide-slash-command--current-session)
               (lambda () session)))
      (should (eq (codex-ide-slash-command-toggle-plan) 'plan))
      (should (codex-ide-plan-mode-p session))
      (should (eq (codex-ide-slash-command-toggle-plan) 'default))
      (should-not (codex-ide-plan-mode-p session)))))

(ert-deftest codex-ide-slash-command-subagents-dispatches-switcher ()
  (let (called)
    (cl-letf (((symbol-function 'codex-ide-subagents)
               (lambda ()
                 (interactive)
                 (setq called t))))
      (should (codex-ide-slash-command-dispatch-prompt "/subagents"))
      (should called))))

(ert-deftest codex-ide-slash-command-status-displays-current-session ()
  (let (called)
    (cl-letf (((symbol-function 'codex-ide-show-session-status)
               (lambda ()
                 (interactive)
                 (setq called t))))
      (should (codex-ide-slash-command-dispatch-prompt "/status"))
      (should called))))

(ert-deftest codex-ide-slash-command-reload-adds-new-core-commands-to-older-default ()
  (let ((codex-ide-slash-commands
         '(("buffers" codex-ide-session-buffer-list "List buffers.")
           ("diff" codex-ide-session-diff-open "Open diff.")
           ("sessions" codex-ide-status "Manage sessions."))))
    (codex-ide-slash-command--ensure-core-entries)
    (should (codex-ide-slash-command-lookup "permissions"))
    (should (codex-ide-slash-command-lookup "settings"))
    (should (eq (codex-ide-slash-command-entry-command
                 (codex-ide-slash-command-lookup "status"))
                'codex-ide-show-session-status))
    (should (eq (codex-ide-slash-command-entry-command
                 (codex-ide-slash-command-lookup "fork"))
                'codex-ide-slash-command-fork))
    (should (eq (codex-ide-slash-command-entry-command
                 (codex-ide-slash-command-lookup "cd"))
                'codex-ide-change-working-directory))
    (should (eq (codex-ide-slash-command-entry-command
                 (codex-ide-slash-command-lookup "plan"))
                'codex-ide-slash-command-toggle-plan))))

(ert-deftest codex-ide-slash-command-rejects-unknown-command ()
  (let ((codex-ide-slash-commands
         '(("test" codex-ide-slash-command-test--command "Test command."))))
    (should-error (codex-ide-slash-command-dispatch-prompt "/missing")
                  :type 'user-error)))

(ert-deftest codex-ide-slash-command-offers-only-what-the-session-has ()
  (let ((session (make-codex-ide-session))
        (all (codex-ide-slash-command-names))
        offered)
    (should (equal (codex-ide-slash-command-names session) all))
    (cl-letf (((symbol-function 'codex-ide-session-supports-p)
               (lambda (_session feature) (not (eq feature 'plugins))))
              ((symbol-function 'codex-ide-settings-supported-p)
               (lambda (key &optional _session) (not (eq key 'fast))))
              ((symbol-function 'completing-read)
               (lambda (_prompt table &rest _)
                 (setq offered (all-completions "" table))
                 "model")))
      (codex-ide-slash-command-read session)
      (should (equal (seq-difference all offered) '("fast" "plugins")))
      ;; They cannot be typed either, and are not taken for a prompt.
      (dolist (prompt '("/fast" "/plugins"))
        (should (string-match-p
                 (concat "no ." prompt ". command")
                 (cadr (should-error
                        (codex-ide-slash-command-resolve-prompt prompt session)
                        :type 'user-error)))))
      (should (codex-ide-slash-command-resolve-prompt "/model" session)))))

(ert-deftest codex-ide-slash-command-rejects-extra-arguments ()
  (let ((codex-ide-slash-commands
         '(("test" codex-ide-slash-command-test--command "Test command."))))
    (should-error (codex-ide-slash-command-dispatch-prompt "/test later")
                  :type 'user-error)))

(ert-deftest codex-ide-slash-command-ignores-normal-prompt-text ()
  (let ((codex-ide-slash-command-test--called nil))
    (should-not (codex-ide-slash-command-dispatch-prompt "explain /test"))
    (should-not codex-ide-slash-command-test--called)))

(ert-deftest codex-ide-slash-command-exact-p-requires-known-command-without-args ()
  (let ((codex-ide-slash-commands
         '(("test" codex-ide-slash-command-test--command "Test command."))))
    (should (codex-ide-slash-command-exact-p "/test"))
    (should (codex-ide-slash-command-exact-p " /test "))
    (should-not (codex-ide-slash-command-exact-p "/missing"))
    (should-not (codex-ide-slash-command-exact-p "/test later"))
    (should-not (codex-ide-slash-command-exact-p "explain /test"))))

(ert-deftest codex-ide-slash-command-reads-native-annotated-completion ()
  (let ((codex-ide-slash-commands
         '(("menu" ignore "Open menu.")
           ("model" ignore "Set model.")))
        candidates annotation category)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _)
                 (setq candidates (all-completions "" collection))
                 (let ((metadata (completion-metadata "" collection nil)))
                   (setq category
                         (completion-metadata-get metadata 'category))
                   (setq annotation
                         (funcall (completion-metadata-get
                                   metadata 'annotation-function)
                                  "model")))
                 "model")))
      (let ((entry (codex-ide-slash-command-read)))
        (should (equal candidates '("menu" "model")))
        (should (eq category 'codex-slash-command))
        (should (equal annotation "  Set model."))
        (should (equal (codex-ide-slash-command--entry-name entry)
                       "model"))))))









(ert-deftest codex-ide-submit-renders-slash-command-event-without-sending-prompt ()
  (codex-ide-test-with-fixture temporary-file-directory
    (with-temp-buffer
      (let ((codex-ide-slash-commands
             '(("test" codex-ide-slash-command-test--command "Test command.")))
            (session (make-codex-ide-session
                      :buffer (current-buffer)
                      :directory default-directory
                      :thread-id "thread-1"
                      :status "idle"))
            (codex-ide-slash-command-test--called nil)
            active-during-command
            sent)
        (codex-ide-session-mode)
        (setq-local codex-ide--session session)
        (codex-ide--insert-input-prompt session "/test")
        (cl-letf (((symbol-function 'codex-ide--session-for-current-project)
                   (lambda () session))
                  ((symbol-function 'codex-ide--send-turn-start)
                   (lambda (&rest _)
                     (setq sent t)))
                  ((symbol-function 'codex-ide-slash-command-test--command)
                   (lambda ()
                     (interactive)
                     (setq codex-ide-slash-command-test--called t
                           active-during-command
                           (codex-ide--input-prompt-active-p session))
                     (message "command message"))))
          (codex-ide--submit-prompt))
        (should codex-ide-slash-command-test--called)
        (should-not active-during-command)
        (should-not sent)
        (should (equal (codex-ide--project-persisted-get
                        :prompt-history session)
                       '("/test")))
        (should (string-match-p
                 (regexp-quote "> /test")
                 (buffer-string)))
        (should (string-match-p
                 (regexp-quote "* Running slash-command")
                 (buffer-string)))
        (should (string-match-p
                 (regexp-quote
                  (concat "> /test\n\n\n"
                          "* Running slash-command\n"
                          "  └ codex-ide-slash-command-test--command\n"
                          "  └ command message\n"
                          "  └ Success\n\n\n> "))
                 (buffer-string)))
        (should-not (string-match-p
                     (regexp-quote "Submitted command:")
                     (buffer-string)))
        (should (codex-ide--input-prompt-active-p session))
        (should (string-empty-p (codex-ide--current-input session)))))))

(ert-deftest codex-ide-submit-turn-starting-slash-command-has-no-idle-prompt ()
  (codex-ide-test-with-fixture temporary-file-directory
    (with-temp-buffer
      (let ((codex-ide-slash-commands
             '(("test" codex-ide-slash-command-test--command "Test command.")))
            (session (make-codex-ide-session
                      :buffer (current-buffer)
                      :directory default-directory
                      :thread-id "thread-1"
                      :status "idle")))
        (codex-ide-session-mode)
        (setq-local codex-ide--session session)
        (codex-ide--insert-input-prompt session "/test")
        (cl-letf (((symbol-function 'codex-ide--session-for-current-project)
                   (lambda () session))
                  ((symbol-function 'codex-ide-slash-command-test--command)
                   (lambda ()
                     (interactive)
                     :codex-ide-slash-command-started-turn)))
          (codex-ide--submit-prompt))
        (should (codex-ide-session-output-prefix-inserted session))
        (should (codex-ide--input-prompt-active-p session))
        (should (equal (codex-ide--input-placeholder-text session)
                       "Working..."))
        (should (= (how-many "^> " (point-min) (point-max)) 2))
        (should (string-match-p
                 (regexp-quote "* Running slash-command")
                 (buffer-string)))
        (should (string-match-p
                 (regexp-quote "  └ Success")
                 (buffer-string)))))))

(ert-deftest codex-ide-submit-slash-command-preserves-pending-local-images ()
  (let* ((project-dir (codex-ide-test--make-temp-project))
         (image-path (codex-ide-test--make-project-file
                      project-dir
                      "screenshot.png"
                      "fake-png")))
    (codex-ide-test-with-fixture project-dir
      (with-temp-buffer
        (let ((codex-ide-slash-commands
               '(("test" codex-ide-slash-command-test--command "Test command.")))
              (session (make-codex-ide-session
                        :buffer (current-buffer)
                        :directory default-directory
                        :thread-id "thread-1"
                        :status "idle"))
              (codex-ide-slash-command-test--called nil)
              sent)
          (codex-ide-session-mode)
          (setq-local codex-ide--session session)
          (codex-ide--insert-input-prompt session "/test")
          (codex-ide--add-pending-local-image session image-path)
          (cl-letf (((symbol-function 'codex-ide--session-for-current-project)
                     (lambda () session))
                    ((symbol-function 'codex-ide--send-turn-start)
                     (lambda (&rest _)
                       (setq sent t))))
            (codex-ide--submit-prompt))
          (should codex-ide-slash-command-test--called)
          (should-not sent)
          (should (equal (codex-ide--pending-local-images session)
                         (list image-path))))))))

(ert-deftest codex-ide-submit-running-slash-command-does-not-queue-pending-local-images ()
  (let* ((project-dir (codex-ide-test--make-temp-project))
         (image-path (codex-ide-test--make-project-file
                      project-dir
                      "screenshot.png"
                      "fake-png"))
         (codex-ide-running-submit-action 'queue))
    (codex-ide-test-with-fixture project-dir
      (with-temp-buffer
        (let ((codex-ide-slash-commands
               '(("test" codex-ide-slash-command-test--command "Test command.")))
              (session (make-codex-ide-session
                        :buffer (current-buffer)
                        :directory default-directory
                        :thread-id "thread-1"
                        :current-turn-id "turn-1"
                        :status "running"))
              (codex-ide-slash-command-test--called nil))
          (codex-ide-session-mode)
          (setq-local codex-ide--session session)
          (codex-ide--insert-input-prompt session "/test")
          (codex-ide--add-pending-local-image session image-path)
          (cl-letf (((symbol-function 'codex-ide--session-for-current-project)
                     (lambda () session)))
            (codex-ide--submit-prompt))
          (should codex-ide-slash-command-test--called)
          (should-not (codex-ide--queued-prompts session))
          (should (equal (codex-ide--pending-local-images session)
                         (list image-path))))))))

(ert-deftest codex-ide-submit-restores-prompt-when-slash-command-quits ()
  (codex-ide-test-with-fixture temporary-file-directory
    (with-temp-buffer
      (let ((codex-ide-slash-commands
             '(("test" codex-ide-slash-command-test--command "Test command.")))
            (session (make-codex-ide-session
                      :buffer (current-buffer)
                      :directory default-directory
                      :thread-id "thread-1"
                      :status "idle"))
            quit-seen
            sent)
        (codex-ide-session-mode)
        (setq-local codex-ide--session session)
        (codex-ide--insert-input-prompt session "/test")
        (cl-letf (((symbol-function 'codex-ide--session-for-current-project)
                   (lambda () session))
                  ((symbol-function 'codex-ide--send-turn-start)
                   (lambda (&rest _)
                     (setq sent t)))
                  ((symbol-function 'codex-ide-slash-command-test--command)
                   (lambda ()
                     (interactive)
                     (signal 'quit nil))))
          (condition-case nil
              (codex-ide--submit-prompt)
            (quit
             (setq quit-seen t))))
        (should quit-seen)
        (should-not sent)
        (should (string-match-p
                 (regexp-quote "* Running slash-command")
                 (buffer-string)))
        (should (string-match-p
                 (regexp-quote "  └ Interrupted")
                 (buffer-string)))
        (should (codex-ide--input-prompt-active-p session))
        (should (string-empty-p (codex-ide--current-input session)))))))

(ert-deftest codex-ide-submit-renders-slash-command-failure ()
  (codex-ide-test-with-fixture temporary-file-directory
    (with-temp-buffer
      (let ((codex-ide-slash-commands
             '(("test" codex-ide-slash-command-test--command "Test command.")))
            (session (make-codex-ide-session
                      :buffer (current-buffer)
                      :directory default-directory
                      :thread-id "thread-1"
                      :status "idle"))
            error-seen)
        (codex-ide-session-mode)
        (setq-local codex-ide--session session)
        (codex-ide--insert-input-prompt session "/test")
        (cl-letf (((symbol-function 'codex-ide--session-for-current-project)
                   (lambda () session))
                  ((symbol-function 'codex-ide-slash-command-test--command)
                   (lambda ()
                     (interactive)
                     (user-error "Nope"))))
          (condition-case nil
              (codex-ide--submit-prompt)
            (error
             (setq error-seen t))))
        (should error-seen)
        (should (string-match-p
                 (regexp-quote "  └ Failed: Nope")
                 (buffer-string)))
        (should (codex-ide--input-prompt-active-p session))
        (should (equal (codex-ide--current-input session) "/test"))))))

(ert-deftest codex-ide-slash-command-set-model-targets-current-session ()
  (with-temp-buffer
    (let ((session (make-codex-ide-session :buffer (current-buffer)))
          (codex-ide-model "gpt-5.4")
          (codex-ide-reasoning-effort "medium")
          (reads nil)
          message-text)
      (setq-local codex-ide--session session)
      (cl-letf (((symbol-function 'codex-ide-config-read-value)
                 (lambda (key &optional captured-session context)
                   (should (eq captured-session session))
                   (push (list key context) reads)
                   (pcase key
                     ('model "gpt-5.4-mini")
                     ('reasoning-effort "high"))))
                ((symbol-function 'codex-ide-config-read-scope)
                 (lambda (&rest _)
                   (error "Slash /model should not prompt for scope")))
                ((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (setq message-text (apply #'format format-string args)))))
        (codex-ide-slash-command-set-model))
      (should (equal (nreverse reads)
                     '((model nil)
                       (reasoning-effort "gpt-5.4-mini"))))
      (should (equal codex-ide-model "gpt-5.4"))
      (should (equal codex-ide-reasoning-effort "medium"))
      (should (equal (codex-ide-config-effective-value 'model session)
                     "gpt-5.4-mini"))
      (should (equal (codex-ide-config-effective-value 'reasoning-effort session)
                     "high"))
      (should (equal message-text
                     "Codex model set to gpt-5.4-mini; reasoning effort set to high for this session.")))))

(ert-deftest codex-ide-slash-command-set-reasoning-targets-current-session ()
  (with-temp-buffer
    (let ((session (make-codex-ide-session :buffer (current-buffer)))
          (codex-ide-reasoning-effort "medium"))
      (setq-local codex-ide--session session)
      (cl-letf (((symbol-function 'message)
                 (lambda (&rest _) nil)))
        (codex-ide-slash-command-set-reasoning-effort "high"))
      (should (equal codex-ide-reasoning-effort "medium"))
      (should (equal (codex-ide-config-effective-value 'reasoning-effort session)
                     "high")))))

(ert-deftest codex-ide-slash-command-toggle-fast-targets-current-session ()
  (with-temp-buffer
    (let ((session (make-codex-ide-session :buffer (current-buffer)))
          (codex-ide-fast "off"))
      (setq-local codex-ide--session session)
      (cl-letf (((symbol-function 'message)
                 (lambda (&rest _) nil)))
        (codex-ide-slash-command-toggle-fast)
        (should (equal codex-ide-fast "off"))
        (should (equal (codex-ide-config-effective-value 'fast session) "on"))
        (codex-ide-slash-command-toggle-fast))
      (should (equal codex-ide-fast "off"))
      (should (equal (codex-ide-config-effective-value 'fast session) "off")))))

(provide 'codex-ide-slash-command-tests)

;;; codex-ide-slash-command-tests.el ends here
