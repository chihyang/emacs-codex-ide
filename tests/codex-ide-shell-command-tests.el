;;; codex-ide-shell-command-tests.el --- Tests for local shell commands -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for `codex-ide-shell-command'.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'codex-ide)
(require 'codex-ide-shell-command)
(require 'codex-ide-test-fixtures)

(ert-deftest codex-ide-shell-command-parses-leading-bang-prompt ()
  (should (codex-ide-shell-command-prompt-p "!pwd"))
  (should-not (codex-ide-shell-command-prompt-p "explain !pwd"))
  (should (equal (codex-ide-shell-command-from-prompt "!  pwd  ") "pwd"))
  (should-error (codex-ide-shell-command-from-prompt "!   ")
                :type 'user-error))

(ert-deftest codex-ide-shell-command-executes-in-session-directory ()
  (let* ((directory (make-temp-file "codex-ide-shell-" t))
         (result (codex-ide-shell-command-execute
                  "printf '%s' \"$PWD\"; printf error >&2; exit 7"
                  directory)))
    (should (eq (plist-get result :status) 'failed))
    (should (= (plist-get result :exit-code) 7))
    (should (equal (plist-get result :output)
                   (concat directory "error")))))

(ert-deftest codex-ide-shell-command-captures-normal-quit-as-interruption ()
  (cl-letf (((symbol-function 'call-process-shell-command)
             (lambda (&rest _args)
               (signal 'quit nil))))
    (let ((result (codex-ide-shell-command-execute
                   "long-running-command"
                   temporary-file-directory)))
      (should (eq (plist-get result :status) 'interrupted)))))

(ert-deftest codex-ide-shell-command-read-uses-stock-shell-minibuffer ()
  (let (arguments)
    (cl-letf (((symbol-function 'read-shell-command)
               (lambda (&rest args)
                 (setq arguments args)
                 "printf hello")))
      (should (equal (codex-ide-shell-command-read) "printf hello")))
    (should (equal arguments
                   '("Shell command: " nil shell-command-history)))))

(ert-deftest codex-ide-session-bang-reads-and-submits-shell-command ()
  (codex-ide-test-with-fixture temporary-file-directory
    (with-temp-buffer
      (let ((session (make-codex-ide-session
                      :buffer (current-buffer)
                      :directory default-directory
                      :status "idle"))
            submitted)
        (codex-ide-session-mode)
        (setq-local codex-ide--session session)
        (codex-ide--insert-input-prompt session nil)
        (cl-letf (((symbol-function 'codex-ide-shell-command-read)
                   (lambda () "printf hello"))
                  ((symbol-function 'codex-ide-submit)
                   (lambda ()
                     (interactive)
                     (setq submitted (codex-ide--current-input session)))))
          (codex-ide-session-mode-read-shell-command-or-insert-bang))
        (should (equal submitted "! printf hello"))))))

(ert-deftest codex-ide-submit-leading-bang-runs-local-shell-command ()
  (codex-ide-test-with-fixture temporary-file-directory
    (with-temp-buffer
      (let ((session (make-codex-ide-session
                      :buffer (current-buffer)
                      :directory default-directory
                      :thread-id "thread-1"
                      :status "idle"))
            execution)
        (codex-ide-session-mode)
        (setq-local codex-ide--session session)
        (codex-ide--insert-input-prompt session "!printf hello")
        (cl-letf (((symbol-function 'codex-ide-shell-command-execute)
                   (lambda (command directory)
                     (setq execution (list command directory))
                     '(:status success :output "hello" :exit-code 0)))
                  ((symbol-function 'codex-ide--send-turn-start)
                   (lambda (&rest _args)
                     (ert-fail "Local shell command started a Codex turn"))))
          (codex-ide--submit-prompt-to-session session))
        (should (equal execution (list "printf hello" default-directory)))
        (should (equal (codex-ide--project-persisted-get
                        :prompt-history session)
                       '("! printf hello")))
        (should (string-match-p (regexp-quote "> ! printf hello")
                                (buffer-string)))
        (goto-char (point-min))
        (re-search-forward (regexp-quote "> ! printf hello"))
        (should (eq (get-text-property (- (point) (length "! printf hello"))
                                       'face)
                    'codex-ide-shell-command-prefix-face))
        (should (string-match-p (regexp-quote "* Running shell-command")
                                (buffer-string)))
        (should (string-match-p (regexp-quote "  $ printf hello")
                                (buffer-string)))
        (should (string-match-p "hello\n  └ Success" (buffer-string)))
        (should (codex-ide--input-prompt-active-p session))
        (should (string-empty-p (codex-ide--current-input session)))))))

(ert-deftest codex-ide-submit-interrupted-shell-command-restores-prompt ()
  (codex-ide-test-with-fixture temporary-file-directory
    (with-temp-buffer
      (let ((session (make-codex-ide-session
                      :buffer (current-buffer)
                      :directory default-directory
                      :thread-id "thread-1"
                      :status "idle"))
            interrupted)
        (codex-ide-session-mode)
        (setq-local codex-ide--session session)
        (codex-ide--insert-input-prompt session "!sleep 10")
        (cl-letf (((symbol-function 'codex-ide-shell-command-execute)
                   (lambda (&rest _args)
                     '(:status interrupted :output "partial\n"))))
          (condition-case nil
              (codex-ide--submit-prompt-to-session session)
            (quit (setq interrupted t))))
        (should interrupted)
        (should (string-match-p "partial\n  └ Interrupted"
                                (buffer-string)))
        (should (codex-ide--input-prompt-active-p session))
        (should (string-empty-p (codex-ide--current-input session)))))))

(defun codex-ide-shell-command-tests--text (payload)
  "Return the text of the prompt in PAYLOAD."
  (plist-get (car (alist-get 'input payload)) :text))

(defmacro codex-ide-shell-command-tests--with-session (&rest body)
  "Run BODY in the buffer of an idle `session' with a prompt."
  (declare (indent 0) (debug t))
  `(codex-ide-test-with-fixture temporary-file-directory
     (with-temp-buffer
       (let ((session (make-codex-ide-session
                       :buffer (current-buffer)
                       :directory default-directory
                       :thread-id "thread-1"
                       :status "idle"))
             (codex-ide-session-baseline-prompt nil))
         (codex-ide-session-mode)
         (setq-local codex-ide--session session)
         (codex-ide--insert-input-prompt session nil)
         ,@body))))

(ert-deftest codex-ide-shell-command-output-goes-with-the-next-prompt ()
  (codex-ide-shell-command-tests--with-session
    (let (sent fail)
      (cl-letf (((symbol-function 'codex-ide--send-turn-start)
                 (lambda (_session _thread-id payload)
                   (when fail
                     (error "Not sent"))
                   (push (codex-ide-shell-command-tests--text payload) sent)))
                ((symbol-function 'redisplay) #'ignore))
        (codex-ide--submit-prompt-to-session session "!echo one; exit 3")
        (codex-ide--submit-prompt-to-session session "!echo two")
        (should-not sent)
        ;; A prompt that could not be sent does not lose the output.
        (setq fail t)
        (should-error (codex-ide--submit-prompt-to-session session "Why?"))
        (setq fail nil)
        (codex-ide--submit-prompt-to-session session "Why?")
        (should (string-match-p
                 "\\$ echo one; exit 3\none\n(Failed with exit code 3)"
                 (car sent)))
        (should (string-match-p "\\$ echo two\ntwo\n(Success)" (car sent)))
        (should (string-match-p "Shell output: 2 commands" (buffer-string)))
        (should (equal (string-trim
                        (codex-ide--strip-emacs-context-prefix (car sent)))
                       "Why?"))
        (codex-ide--finish-turn session)
        (codex-ide--submit-prompt-to-session session "And now?")
        (should (= (length sent) 2))
        (should-not (string-match-p "echo" (car sent)))))))

(ert-deftest codex-ide-shell-command-output-goes-with-steering-and-queued ()
  (codex-ide-shell-command-tests--with-session
    (let (steered)
      (setf (codex-ide-session-current-turn-id session) "turn-1"
            (codex-ide-session-status session) "running")
      (cl-letf (((symbol-function 'codex-ide--steer-turn)
                 (lambda (_session _thread-id _turn-id input)
                   (setq steered (plist-get (car input) :text))))
                ((symbol-function 'codex-ide--session-for-current-project)
                 (lambda (&rest _) session)))
        (codex-ide--submit-prompt-to-session session "!echo one")
        (codex-ide--steer-prompt "Look")
        (should (string-match-p "\\$ echo one" steered))
        (codex-ide--submit-prompt-to-session session "!echo two")
        (codex-ide--queue-prompt "Later")
        (let ((text (codex-ide-shell-command-tests--text
                     (plist-get (car (codex-ide--queued-prompts session))
                                :payload))))
          (should (string-match-p "\\$ echo two" text))
          (should-not (string-match-p "echo one" text)))
        (should-not (codex-ide-shell-command-pending-context session))))))

(ert-deftest codex-ide-shell-command-output-waits-when-context-is-suppressed ()
  (codex-ide-shell-command-tests--with-session
    (codex-ide-shell-command-remember
     session "ls" "/tmp/" '(:status success :output "file\n"))
    (let ((payload (codex-ide--compose-turn-payload
                    "Loop" :suppress-context t)))
      (should (equal (codex-ide-shell-command-tests--text payload) "Loop"))
      (codex-ide--note-context-sent session payload))
    (should (codex-ide-shell-command-pending-context session))))

(ert-deftest codex-ide-shell-command-output-is-shortened-and-cannot-end-block ()
  (codex-ide-shell-command-tests--with-session
    (codex-ide-shell-command-remember
     session "cat" "/tmp/"
     (list :status 'success
           :output (concat "first " codex-ide-shell-command-close-tag
                           (make-string
                            (* 2 codex-ide-shell-command--output-limit) ?x)
                           " last")))
    (let ((text (alist-get 'formatted
                           (codex-ide-shell-command-pending-context session))))
      (should (string-match-p "first " text))
      (should (string-match-p " last\n" text))
      (should (string-match-p "characters left out" text))
      (should (< (length text)
                 (+ 500 codex-ide-shell-command--output-limit)))
      (should (equal (codex-ide--strip-emacs-context-prefix
                      (concat text "\nPrompt"))
                     "Prompt")))))

(provide 'codex-ide-shell-command-tests)

;;; codex-ide-shell-command-tests.el ends here
