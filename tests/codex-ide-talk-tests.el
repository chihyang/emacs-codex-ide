;;; codex-ide-talk-tests.el --- Tests for agents talking -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for `codex-ide-talk'.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'codex-ide)
(require 'codex-ide-talk)
(require 'codex-ide-test-fixtures)

(defvar codex-ide-talk-test--sent nil
  "Prompts submitted, as (SESSION . TEXT), the latest first.")

(defun codex-ide-talk-test--session (backend thread-id)
  "Return an idle session of BACKEND with THREAD-ID and a prompt."
  (let ((session (codex-ide--create-process-session nil nil backend)))
    (setf (codex-ide-session-thread-id session) thread-id)
    (codex-ide--set-session-status session "idle" 'started)
    (codex-ide--insert-input-prompt session)
    session))

(defmacro codex-ide-talk-test-with-sessions (a b &rest body)
  "Run BODY with A, a Claude session, and B, a Codex session."
  (declare (indent 2) (debug (symbolp symbolp body)))
  `(let ((project-dir (codex-ide-test--make-temp-project))
         (codex-ide-talk--links nil)
         (codex-ide-talk-test--sent nil))
     (codex-ide-test-with-fixture project-dir
       (codex-ide-test-with-fake-processes
        (cl-letf (((symbol-function 'codex-ide--send-turn-start)
                   (lambda (session _thread-id payload)
                     (push (cons session
                                 (mapconcat (lambda (part)
                                              (or (plist-get part :text) ""))
                                            (alist-get 'input payload) ""))
                           codex-ide-talk-test--sent)))
                  ((symbol-function 'message) #'ignore))
          (let ((,a (codex-ide-talk-test--session 'claude "thread-a"))
                (,b (codex-ide-talk-test--session 'codex "thread-b")))
            (unwind-protect (progn ,@body)
              (mapc #'codex-ide-talk--end codex-ide-talk--links))))))))

(defun codex-ide-talk-test--start (session turn-id)
  "Start TURN-ID in SESSION."
  (codex-ide--handle-session-event
   session 'turn-started (list :turn-id turn-id)))

(defun codex-ide-talk-test--say (session text)
  "Let SESSION's agent say TEXT."
  (codex-ide--handle-session-event
   session 'item-completed
   (list :item `((id . ,text) (type . "agentMessage") (text . ,text)))))

(defun codex-ide-talk-test--finish (session &optional outcome)
  "Complete the turn of SESSION with OUTCOME, by default successfully."
  (codex-ide--handle-session-event
   session 'turn-completed (list :outcome (or outcome 'completed))))

(defun codex-ide-talk-test--turn (session turn-id &rest texts)
  "Run TURN-ID in SESSION, where its agent says TEXTS."
  (codex-ide-talk-test--start session turn-id)
  (dolist (text texts) (codex-ide-talk-test--say session text))
  (codex-ide-talk-test--finish session))

(defun codex-ide-talk-test--deliver ()
  "Run the deliveries that are due."
  (dolist (link codex-ide-talk--links)
    (when-let* ((timer (codex-ide-talk--link-timer link)))
      (cancel-timer timer)
      (codex-ide-talk--deliver link))))

(defun codex-ide-talk-test--send (session instruction)
  "Send SESSION's last answer with INSTRUCTION."
  (with-current-buffer (codex-ide-session-buffer session)
    (codex-ide-talk-send instruction)))

(defun codex-ide-talk-test--answer (session turn-id text)
  "Deliver what is due to SESSION and let its agent answer TEXT in TURN-ID.
Return the prompt it got."
  (codex-ide-talk-test--deliver)
  (should (eq (caar codex-ide-talk-test--sent) session))
  (codex-ide-talk-test--turn session turn-id text)
  (cdar codex-ide-talk-test--sent))

(defun codex-ide-talk-test--idle-p (session)
  "Return non-nil when no loop of SESSION is under way."
  (not (codex-ide-talk--link-message (codex-ide-talk--link session))))

(ert-deftest codex-ide-talk-loops-until-no-problem-is-left ()
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    ;; An answer that asks for no review starts nothing.
    (codex-ide-talk-test--turn a "a0" "It is in foo.el.")
    (codex-ide-talk-test--deliver)
    (should-not codex-ide-talk-test--sent)
    (codex-ide-talk-test--turn a "a1" "Working on it."
                               "Fixed the bug.\n\nREVIEW REQUESTED\n")
    (let ((text (codex-ide-talk-test--answer b "b1" "One finding.")))
      (should (string-match-p "Work to review from Claude, another agent" text))
      (should (string-match-p "Don't change any files" text))
      (should (string-match-p "Fixed the bug\\." text))
      (should-not (string-match-p "Working on it\\|REVIEW REQUESTED" text)))
    (let ((text (codex-ide-talk-test--answer a "a2" "Fixed that too.")))
      (should (string-match-p "Review from Codex, another agent" text))
      (should (string-match-p "One finding\\." text)))
    (let ((text (codex-ide-talk-test--answer
                 b "b2" "All good.\n\nNO PROBLEMS LEFT\n")))
      (should (string-match-p "Answer to your review" text))
      (should (string-match-p "Fixed that too\\." text)))
    (codex-ide-talk-test--deliver)
    (should (= (length codex-ide-talk-test--sent) 3))
    (should (codex-ide-talk-test--idle-p a))
    (with-current-buffer (codex-ide-session-buffer a)
      (should (string-match-p "found no more problems (round 2)"
                              (buffer-string))))
    ;; The next work is reviewed too, and also that of the other session.
    (codex-ide-talk-test--turn b "b3" "Did more.\nREVIEW REQUESTED")
    (codex-ide-talk-test--answer a "a3" "NO PROBLEMS LEFT")
    (should (codex-ide-talk-test--idle-p a))))

(ert-deftest codex-ide-talk-heeds-only-lines-that-are-exact ()
  (dolist (line '("> REVIEW REQUESTED" "`REVIEW REQUESTED`"
                  "- REVIEW REQUESTED" "    REVIEW REQUESTED"
                  "No REVIEW REQUESTED" "REVIEW REQUESTED\nor not"))
    (should-not (codex-ide-talk--last-line-p (concat "It ends with\n" line)
                                             "REVIEW REQUESTED")))
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    (codex-ide-talk-test--turn a "a1" "The line is\n\n> REVIEW REQUESTED")
    (should (codex-ide-talk-test--idle-p a))
    (codex-ide-talk-test--turn a "a2" "Done.\nREVIEW REQUESTED")
    ;; A finding that quotes the line is still a finding.
    (codex-ide-talk-test--answer b "b1" "Do not match\n\n> NO PROBLEMS LEFT")
    (codex-ide-talk-test--deliver)
    (should (eq (caar codex-ide-talk-test--sent) a))))

(ert-deftest codex-ide-talk-fixes-stay-within-the-users-task ()
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    (codex-ide-talk-test--turn a "a1" "Done.\nREVIEW REQUESTED")
    (codex-ide-talk-test--answer b "b1" "A finding.")
    (should (string-match-p "limit they set still hold"
                            (codex-ide-talk-test--answer a "a2" "Fixed.")))))

(ert-deftest codex-ide-talk-keeps-requests-made-during-a-loop ()
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    (codex-ide-talk-test--start a "a1")
    (codex-ide-talk-test--send a "Look at the tests.")
    ;; B is done first, so its work is reviewed first.
    (codex-ide-talk-test--turn b "b1" "B's work.\nREVIEW REQUESTED")
    (codex-ide-talk-test--say a "A's work.")
    (codex-ide-talk-test--finish a)
    (should (string-match-p "B's work" (codex-ide-talk-test--answer
                                        a "a2" "NO PROBLEMS LEFT")))
    (let ((text (codex-ide-talk-test--answer b "b2" "NO PROBLEMS LEFT")))
      (should (string-match-p "A's work" text))
      (should (string-match-p "Look at the tests" text)))
    (should (codex-ide-talk-test--idle-p a))
    ;; An agent's own request waits as well, but not past an interrupt.
    (dolist (outcome '(completed interrupted))
      (setq codex-ide-talk-test--sent nil)
      (codex-ide-talk-test--turn a "a3" "First.\nREVIEW REQUESTED")
      (codex-ide-talk-test--deliver)
      (codex-ide-talk-test--turn a "a4" "Second.\nREVIEW REQUESTED")
      (codex-ide-talk-test--start b "b3")
      (codex-ide-talk-test--say b "NO PROBLEMS LEFT")
      (codex-ide-talk-test--finish b outcome)
      (if (eq outcome 'interrupted)
          (should (codex-ide-talk-test--idle-p a))
        (should (string-match-p "Second" (codex-ide-talk-test--answer
                                          b "b4" "NO PROBLEMS LEFT")))))))

(ert-deftest codex-ide-talk-keeps-a-captured-answer ()
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    (codex-ide-talk-test--start a "a1")
    (codex-ide-talk-test--send a "Look at the tests.")
    (codex-ide-talk-test--start b "b0")
    (codex-ide-talk-test--say b "B's work.\nREVIEW REQUESTED")
    (codex-ide-talk-test--finish b)
    (codex-ide-talk-test--say a "A's work.")
    (codex-ide-talk-test--finish a)
    ;; A question, and more work, before A gets to review B's work.
    (codex-ide-talk-test--turn a "a2" "It is in foo.el.")
    (codex-ide-talk-test--turn a "a3" "More work.\nREVIEW REQUESTED")
    (codex-ide-talk-test--answer a "a4" "NO PROBLEMS LEFT")
    (let ((text (codex-ide-talk-test--answer b "b1" "NO PROBLEMS LEFT")))
      (should (string-match-p "A's work" text))
      (should (string-match-p "Look at the tests" text)))
    (let ((text (codex-ide-talk-test--answer b "b2" "NO PROBLEMS LEFT")))
      (should (string-match-p "More work" text))
      (should-not (string-match-p "Look at the tests" text)))
    (should (codex-ide-talk-test--idle-p a))
    (should (= (length codex-ide-talk-test--sent) 3))))

(ert-deftest codex-ide-talk-pause-holds-other-reviews ()
  ;; The limit pauses after A's fix whatever it says.
  (dolist (case '((nil . "Which one?\n\nNEEDS USER") (1 . "Fixed.")))
    (codex-ide-talk-test-with-sessions a b
      (let ((codex-ide-talk-max-rounds (car case)))
        (codex-ide-talk a b)
        (codex-ide-talk-test--turn a "a1" "First.\nREVIEW REQUESTED")
        (codex-ide-talk-test--deliver)
        (codex-ide-talk-test--turn a "a2" "Second.\nREVIEW REQUESTED")
        (codex-ide-talk-test--turn b "b1" "A finding.")
        (codex-ide-talk-test--answer a "a3" (cdr case))
        (codex-ide-talk-test--deliver)
        (should (= (length codex-ide-talk-test--sent) 2))
        (should (string-match-p "paused" (codex-ide-talk--header-summary a)))
        ;; Neither the other agent nor an interrupted turn is the user's answer.
        (codex-ide-talk-test--turn b "b2" "Other.\nREVIEW REQUESTED")
        (codex-ide-talk-test--start a "a4")
        (codex-ide-talk-test--finish a 'interrupted)
        (codex-ide-talk-test--deliver)
        (should (= (length codex-ide-talk-test--sent) 2))
        (codex-ide-talk-test--turn a "a5" "Thanks.")
        (should (string-match-p "Second" (codex-ide-talk-test--answer
                                          b "b3" "NO PROBLEMS LEFT")))))))

(ert-deftest codex-ide-talk-queued-prompts-do-not-end-a-pause ()
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    (codex-ide-talk-test--turn a "a1" "First.\nREVIEW REQUESTED")
    (codex-ide-talk-test--deliver)
    (codex-ide-talk-test--turn a "a2" "Second.\nREVIEW REQUESTED")
    (codex-ide-talk-test--turn b "b1" "A finding.")
    (codex-ide-talk-test--deliver)
    (codex-ide-talk-test--start a "a3")
    (with-current-buffer (codex-ide-session-buffer a)
      (codex-ide--queue-prompt "Queued one")
      (codex-ide--queue-prompt "Queued two"))
    (codex-ide-talk-test--say a "Which one?\nNEEDS USER")
    ;; The transcript submits each queued prompt when the turn before it ends.
    (codex-ide-talk-test--finish a)
    (should (string-match-p "Queued one" (cdar codex-ide-talk-test--sent)))
    (codex-ide-talk-test--turn a "a4" "Did one.")
    (should (string-match-p "Queued two" (cdar codex-ide-talk-test--sent)))
    (codex-ide-talk-test--turn a "a5" "Did two.")
    (codex-ide-talk-test--deliver)
    (should (codex-ide-talk--link-paused (codex-ide-talk--link a)))
    (should (= (length codex-ide-talk-test--sent) 4))
    ;; Now the user answers.
    (codex-ide-talk-test--turn a "a6" "Thanks.")
    (should (string-match-p "Second" (codex-ide-talk-test--answer
                                      b "b2" "NO PROBLEMS LEFT")))))

(ert-deftest codex-ide-talk-send-ends-a-pause ()
  (codex-ide-talk-test-with-sessions a b
    (let ((codex-ide-talk-max-rounds 1))
      (codex-ide-talk a b)
      (codex-ide-talk-test--turn a "a1" "Done.\nREVIEW REQUESTED")
      (codex-ide-talk-test--answer b "b1" "A finding.")
      (codex-ide-talk-test--answer a "a2" "Fixed.")
      (codex-ide-talk-test--send a "Go on.")
      (should-not (codex-ide-talk--link-paused (codex-ide-talk--link a)))
      (should (string-match-p "Go on" (codex-ide-talk-test--answer
                                       b "b2" "NO PROBLEMS LEFT"))))))

(ert-deftest codex-ide-talk-pauses-when-the-worker-needs-the-user ()
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    (codex-ide-talk-test--turn a "a1" "Done.\nREVIEW REQUESTED")
    (codex-ide-talk-test--answer b "b1" "A finding.")
    (codex-ide-talk-test--answer a "a2" "Which one?\n\nNEEDS USER")
    (should (codex-ide-talk-test--idle-p a))
    ;; It goes on when the user has answered.
    (codex-ide-talk-test--turn a "a3" "Did that.\nREVIEW REQUESTED")
    (codex-ide-talk-test--answer b "b2" "NO PROBLEMS LEFT")
    (should (codex-ide-talk-test--idle-p a))))

(ert-deftest codex-ide-talk-can-limit-the-rounds ()
  (codex-ide-talk-test-with-sessions a b
    (let ((codex-ide-talk-max-rounds 10))
      (codex-ide-talk a b)
      (codex-ide-talk-test--turn a "a1" "Done.\nREVIEW REQUESTED")
      (dotimes (round codex-ide-talk-max-rounds)
        (codex-ide-talk-test--answer b (format "review-%d" round) "A finding.")
        (codex-ide-talk-test--answer a (format "fix-%d" round) "Fixed."))
      (codex-ide-talk-test--deliver)
      (should (= (length codex-ide-talk-test--sent)
                 (* 2 codex-ide-talk-max-rounds)))
      (should (codex-ide-talk-test--idle-p a))
      (should (codex-ide-talk--link-paused (codex-ide-talk--link a))))))

(ert-deftest codex-ide-talk-waits-for-a-busy-agent ()
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    (codex-ide-talk-test--start b "b1")
    (codex-ide-talk-test--turn a "a1" "Done.\nREVIEW REQUESTED")
    (codex-ide-talk-test--deliver)
    (should-not codex-ide-talk-test--sent)
    ;; The turn that was running is not the review.
    (codex-ide-talk-test--say b "Unrelated.")
    (codex-ide-talk-test--finish b)
    (codex-ide-talk-test--deliver)
    (should (equal (mapcar #'car codex-ide-talk-test--sent) (list b)))
    ;; Meanwhile the user talks to A, so the review waits as well.
    (codex-ide-talk-test--start a "a2")
    (codex-ide-talk-test--turn b "b2" "A finding.")
    (codex-ide-talk-test--deliver)
    (should (= (length codex-ide-talk-test--sent) 1))
    (codex-ide-talk-test--finish a)
    (should (string-match-p "A finding"
                            (codex-ide-talk-test--answer a "a3" "Fixed.")))))

(ert-deftest codex-ide-talk-send-while-working-waits-for-the-answer ()
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    (codex-ide-talk-test--turn a "a1" "Old answer.")
    ;; Submitted, though its turn has not started.
    (setf (codex-ide-session-output-prefix-inserted a) t)
    (codex-ide-talk-test--send a "Look at the tests.")
    (codex-ide-talk-test--deliver)
    (should-not codex-ide-talk-test--sent)
    (codex-ide-talk-test--turn a "a2" "New answer.")
    (let ((text (codex-ide-talk-test--answer b "b1" "A finding.")))
      (should (string-match-p "New answer" text))
      (should (string-match-p "Look at the tests" text))
      (should-not (string-match-p "Old answer" text)))))

(ert-deftest codex-ide-talk-tells-the-agents-with-the-users-prompts ()
  (codex-ide-talk-test-with-sessions a b
    (with-current-buffer (codex-ide-session-buffer a)
      (cl-flet ((sent (&rest args)
                  (plist-get (car (apply #'codex-ide--compose-turn-input
                                         "Fix the bug" args))
                             :text)))
        (should-not (string-match-p "REVIEW REQUESTED" (sent)))
        (codex-ide-talk a b)
        (should (string-match-p "Codex, another agent, reviews your work"
                                (sent)))
        (should (equal (codex-ide--strip-emacs-context-prefix (sent))
                       "Fix the bug"))
        (should (equal (sent :suppress-context t) "Fix the bug"))))))

(ert-deftest codex-ide-talk-keeps-the-draft-and-its-images ()
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    (codex-ide-talk-test--turn a "a1" "Done.")
    (with-current-buffer (codex-ide-session-buffer b)
      (codex-ide--replace-current-input b "my own draft")
      (codex-ide--session-metadata-put b :pending-local-images '("/tmp/x.png"))
      (goto-char (+ (codex-ide-session-input-start-marker b) 2))
      (codex-ide-talk-test--send a "Review this.")
      (codex-ide-talk-test--deliver)
      (should (equal (mapcar #'car codex-ide-talk-test--sent) (list b)))
      (should-not (string-match-p "my own draft"
                                  (cdar codex-ide-talk-test--sent)))
      (should (equal (codex-ide--current-input b) "my own draft"))
      (should (= (point) (+ (codex-ide-session-input-start-marker b) 2)))
      (should (equal (codex-ide--pending-local-images b) '("/tmp/x.png"))))))

(ert-deftest codex-ide-talk-stops-when-a-turn-does-not-succeed ()
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    ;; Codex can report a failure with the end of the turn alone.
    (dolist (outcome '(failed interrupted))
      (setq codex-ide-talk-test--sent nil)
      (codex-ide-talk-test--turn a "a1" "Done.\nREVIEW REQUESTED")
      (codex-ide-talk-test--deliver)
      (codex-ide-talk-test--start b "b1")
      (codex-ide-talk-test--say b "Looking at the code.")
      (codex-ide-talk-test--finish b outcome)
      (codex-ide-talk-test--deliver)
      (should (= (length codex-ide-talk-test--sent) 1))
      (should (codex-ide-talk-test--idle-p a)))
    ;; Nor is work reviewed that was not finished.
    (codex-ide-talk-test--start a "a2")
    (codex-ide-talk-test--say a "Half.\nREVIEW REQUESTED")
    (setf (codex-ide-session-interrupt-requested a) t)
    (codex-ide-talk-test--finish a)
    (should (codex-ide-talk-test--idle-p a))))

(ert-deftest codex-ide-talk-failed-submission-ends-the-round ()
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    (codex-ide-talk-test--turn a "a1" "Done.")
    (codex-ide-talk-test--send a "Review this.")
    (cl-letf (((symbol-function 'codex-ide--send-turn-start)
               (lambda (&rest _) (error "No connection"))))
      (codex-ide-talk-test--deliver))
    (should-not (codex-ide-talk--link-message (codex-ide-talk--link a)))))

(ert-deftest codex-ide-talk-refuses-to-send-when-it-cannot ()
  (codex-ide-talk-test-with-sessions a b
    (should-error (codex-ide-talk-test--send a "x") :type 'user-error)
    (codex-ide-talk a b)
    ;; The turn said nothing.
    (codex-ide-talk-test--turn a "a1")
    (should-error (codex-ide-talk-test--send a "x") :type 'user-error)
    (codex-ide-talk-test--turn a "a2" "Done.")
    (codex-ide-talk-test--send a "x")
    (should-error (codex-ide-talk-test--send a "x") :type 'user-error)))

(ert-deftest codex-ide-talk-ends-with-the-command-or-a-session ()
  (codex-ide-talk-test-with-sessions a b
    (codex-ide-talk a b)
    (codex-ide-talk-test--turn a "a1" "Done.")
    (codex-ide-talk-test--send a "Review this.")
    (with-current-buffer (codex-ide-session-buffer b)
      (codex-ide-talk-stop))
    (codex-ide-talk-test--deliver)
    (should-not codex-ide-talk-test--sent)
    (should-not (codex-ide-talk--partner a))
    (codex-ide-talk a b)
    (codex-ide--run-session-event 'destroyed b)
    (should-not (codex-ide-talk--partner a))))

(ert-deftest codex-ide-talk-asks-before-replacing-a-talk ()
  (codex-ide-talk-test-with-sessions a b
    (let ((c (codex-ide-talk-test--session 'codex "thread-c"))
          (answer nil))
      (codex-ide-talk a b)
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) answer)))
        (should-error (codex-ide-talk a c) :type 'user-error)
        (should (eq (codex-ide-talk--partner a) b))
        (setq answer t)
        (codex-ide-talk a c)
        (should (eq (codex-ide-talk--partner a) c))
        (should-not (codex-ide-talk--partner b))))
    (should-error (codex-ide-talk a a) :type 'user-error)))

(ert-deftest codex-ide-talk-offers-sessions-then-new-ones ()
  (codex-ide-talk-test-with-sessions a b
    (cl-letf (((symbol-function 'codex-ide--available-backends)
               (lambda () '(codex claude))))
      (should (equal (mapcar #'cdr (codex-ide-talk--candidates
                                    (codex-ide-session-directory a) a))
                     (list b 'codex 'claude)))
      (let (started)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (&rest _) "New Claude session"))
                  ((symbol-function 'codex-ide--start-session)
                   (lambda (mode backend)
                     (setq started (list mode backend default-directory))
                     b)))
          (should (eq (codex-ide-talk--read-session "Talk to" "/tmp/x" a) b))
          (should (equal started '(new claude "/tmp/x/"))))))))

(ert-deftest codex-ide-talk-header-names-the-partner ()
  (codex-ide-talk-test-with-sessions a b
    (should-not (codex-ide-talk--header-summary a))
    (codex-ide-talk a b)
    (codex-ide-talk-test--turn a "a1" "Done.")
    (codex-ide-talk-test--send a "Review this.")
    (codex-ide-talk-test--deliver)
    (should (string-match-p "round 1, being reviewed"
                            (codex-ide-talk--header-summary a)))
    (should (string-match-p "reviewing" (codex-ide-talk--header-summary b)))
    (with-current-buffer (codex-ide-session-buffer a)
      (should (string-search (buffer-name (codex-ide-session-buffer b))
                             (format "%s" header-line-format))))))

(ert-deftest codex-ide-last-agent-message-reads-the-stored-thread ()
  (codex-ide-talk-test-with-sessions a b
    (cl-letf (((symbol-function 'codex-ide--read-thread)
               (lambda (&rest _)
                 '((thread
                    (turns . [((items . [((type . "agentMessage")
                                          (text . "Old."))]))
                              ((items . [((type . "agentMessage")
                                          (text . "First."))
                                         ((type . "agentMessage")
                                          (text . "Last."))]))]))))))
      (should (equal (codex-ide-transcript-last-agent-message a) "Last."))
      (codex-ide-talk-test--turn a "a1" "Newer.")
      (should (equal (codex-ide-transcript-last-agent-message a) "Newer."))
      (codex-ide-talk-test--start a "a2")
      (should-not (codex-ide-transcript-last-agent-message a)))))

(provide 'codex-ide-talk-tests)

;;; codex-ide-talk-tests.el ends here
