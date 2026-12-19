;;; codex-ide-talk.el --- Let two agents talk to each other -*- lexical-binding: t; -*-

;;; Commentary:

;; `codex-ide-talk' links two sessions, of any agents, so that each reviews the
;; other's work.  When one of them, the worker, finishes something, a loop runs
;; by itself:
;;
;;   1. The worker's answer goes to the other, the reviewer.
;;   2. The reviewer's findings go back to the worker, which fixes them.
;;   3. Its answer goes to the reviewer again.
;;
;; The loop ends when the reviewer finds no more problems, when the worker needs
;; the user, or when a turn is interrupted or fails.  `codex-ide-talk-stop' ends
;; the link, and with it any loop.
;;
;; An agent starts a loop by ending its answer with a line that asks for a
;; review; a note sent with the user's prompts tells it so.  The user starts one
;; with `codex-ide-talk-send'.
;;
;; Messages say that they come from an agent, and each agent keeps its own
;; permissions.  A message is an ordinary prompt of the session that receives
;; it.  It waits until that session is idle and has no prompts queued.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-context)
(require 'codex-ide-core)
(require 'codex-ide-header)
(require 'codex-ide-session)
(require 'codex-ide-transcript)

(defgroup codex-ide-talk nil
  "Let two agents talk to each other."
  :group 'codex-ide)

;;;###autoload
(defcustom codex-ide-talk-instruction
  "Review this work. Don't change any files."
  "What the reviewer is asked to do with the other agent's work."
  :type 'string
  :group 'codex-ide-talk)

;;;###autoload
(defcustom codex-ide-talk-reply-instruction
  "Fix the findings you agree with, and nothing else. For the others, say why \
you don't."
  "What an agent is asked to do with the reviewer's findings."
  :type 'string
  :group 'codex-ide-talk)

;;;###autoload
(defcustom codex-ide-talk-max-rounds 10
  "Maximum reviews per loop, or nil for no limit.
If the final review has findings, the worker gets one last turn to address
them, then the loop waits for the user."
  :type '(choice (const :tag "No limit" nil) natnum)
  :group 'codex-ide-talk)

(defconst codex-ide-talk--request-line "REVIEW REQUESTED"
  "Last line of an answer that asks for a review.")

(defconst codex-ide-talk--clean-line "NO PROBLEMS LEFT"
  "Last line of a review that found nothing to fix.")

(defconst codex-ide-talk--user-line "NEEDS USER"
  "Last line of an answer that the loop must not go on from.")

(defvar codex-ide-talk--instruction-history nil
  "Instructions given to `codex-ide-talk-send'.")

(cl-defstruct codex-ide-talk--link
  "Two sessions that review each other's work."
  sessions
  ;; The message under way, or nil: a plist of
  ;;   :from :to   sessions
  ;;   :kind       `review', to the reviewer, or `fix', back to the worker
  ;;   :round      the number of this review, from 1
  ;;   :instruction  what the reviewer is asked to do
  ;;   :answer     what FROM said
  ;;   :sent       non-nil once it was submitted
  ;;   :turn-id    the turn it started, once known
  message
  ;; Reviews to start when no other is under way, the next one first: a list of
  ;; (SESSION :instruction I :answer A).  A, what to review, is missing while
  ;; the turn of SESSION that the user wants reviewed runs.
  requests
  timer
  ;; (SESSION . QUEUED) while SESSION waits for the user, or nil.  No review
  ;; starts until it has finished a turn for a prompt sent since, or the user
  ;; asks for a review.  QUEUED are its prompts that were queued before.
  paused)

(defvar codex-ide-talk--links nil
  "The links between sessions.  A session is in one at most.")

(defun codex-ide-talk--link (session)
  "Return the link that SESSION is in, or nil."
  (seq-find (lambda (link) (memq session (codex-ide-talk--link-sessions link)))
            codex-ide-talk--links))

(defun codex-ide-talk--partner (session)
  "Return the session that SESSION talks to, or nil."
  (when-let* ((link (codex-ide-talk--link session)))
    (car (remq session (codex-ide-talk--link-sessions link)))))

(defun codex-ide-talk--live-p (session)
  "Return non-nil when SESSION can be talked to."
  (and (not (codex-ide-session-query-only session))
       (buffer-live-p (codex-ide-session-buffer session))
       (process-live-p (codex-ide-session-process session))))

(defun codex-ide-talk--name (session)
  "Return the name of SESSION to show the user."
  (let ((buffer (codex-ide-session-buffer session)))
    (if (buffer-live-p buffer)
        (buffer-name buffer)
      (codex-ide--agent-name session))))

(defun codex-ide-talk--update-headers (link)
  "Show the state of LINK in the headers of its sessions."
  (dolist (session (codex-ide-talk--link-sessions link))
    (when (buffer-live-p (codex-ide-session-buffer session))
      (codex-ide--update-header-line session))))

(defun codex-ide-talk--set-message (link message)
  "Make MESSAGE the one under way in LINK; nil ends the loop."
  (setf (codex-ide-talk--link-message link) message)
  (codex-ide-talk--update-headers link))

;;; Choosing sessions

(defun codex-ide-talk--candidates (directory exclude)
  "Return the sessions to choose from, as an alist of names and sessions.
Those of DIRECTORY come first, then the most recently used.  EXCLUDE is left
out.  The last ones start a new session; their values are backends."
  (let* ((buffers (buffer-list))
         (sessions
          (sort (seq-filter (lambda (session)
                              (and (not (eq session exclude))
                                   (codex-ide-talk--live-p session)))
                            codex-ide--sessions)
                (lambda (a b)
                  (let ((here-a (equal (codex-ide-session-directory a) directory))
                        (here-b (equal (codex-ide-session-directory b) directory)))
                    (if (eq here-a here-b)
                        (< (or (seq-position
                                buffers (codex-ide-session-buffer a) #'eq) 0)
                           (or (seq-position
                                buffers (codex-ide-session-buffer b) #'eq) 0))
                      here-a))))))
    (append (mapcar (lambda (session)
                      (cons (codex-ide-talk--name session) session))
                    sessions)
            (mapcar (lambda (backend)
                      (cons (format "New %s session"
                                    (codex-ide--backend-name backend))
                            backend))
                    (codex-ide--available-backends)))))

(defun codex-ide-talk--read-session (prompt directory &optional exclude default)
  "Read a session with PROMPT, or start one in DIRECTORY, and return it.
EXCLUDE is not offered.  DEFAULT is a session, by default the first offered."
  (let* ((candidates (codex-ide-talk--candidates directory exclude))
         (table
          (lambda (string predicate action)
            (if (eq action 'metadata)
                `(metadata
                  (category . codex-session)
                  (display-sort-function . identity)
                  (annotation-function
                   . ,(lambda (name)
                        (let ((session (cdr (assoc name candidates))))
                          (when (codex-ide-session-p session)
                            (format "  %s  %s"
                                    (codex-ide--agent-name session)
                                    (abbreviate-file-name
                                     (codex-ide-session-directory
                                      session))))))))
              (complete-with-action action candidates string predicate))))
         (default-name (car (or (rassq default candidates) (car candidates))))
         (choice (cdr (assoc (completing-read
                              (format-prompt prompt default-name)
                              table nil t nil nil default-name)
                             candidates))))
    (if (codex-ide-session-p choice)
        choice
      (let ((default-directory (file-name-as-directory directory)))
        (codex-ide--start-session 'new choice)))))

;;;###autoload
(defun codex-ide-talk (a b)
  "Let the agents of sessions A and B review each other's work.
When one finishes something, the other reviews it and the first fixes what is
found, until no problem is left.  `codex-ide-talk-send' starts this for the
last answer, and `codex-ide-talk-stop' ends it.
Interactively, choose both, existing sessions or new ones; the current session
is the default for the first."
  (interactive
   (let* ((current (codex-ide--session-for-current-buffer))
          (a (codex-ide-talk--read-session
              "First session"
              (if current
                  (codex-ide-session-directory current)
                (codex-ide--get-working-directory))
              nil current)))
     (list a (codex-ide-talk--read-session
              (format "%s talks to" (codex-ide-talk--name a))
              (codex-ide-session-directory a) a))))
  (when (eq a b)
    (user-error "A session cannot talk to itself"))
  (let ((old (delq nil (delete-dups (list (codex-ide-talk--link a)
                                          (codex-ide-talk--link b))))))
    (unless (or (and (null (cdr old))
                     (eq (codex-ide-talk--partner a) b))
                (and (or (null old)
                         (y-or-n-p "One of them already talks to another session; end that? "))
                     (or (equal (codex-ide-session-directory a)
                                (codex-ide-session-directory b))
                         (y-or-n-p "They work in different directories, so one may not see the other's changes; continue? "))))
      (user-error "Nothing changed"))
    (if (eq (codex-ide-talk--partner a) b)
        (message "%s and %s already talk to each other"
                 (codex-ide-talk--name a) (codex-ide-talk--name b))
      (mapc #'codex-ide-talk--end old)
      (let ((link (make-codex-ide-talk--link :sessions (list a b))))
        (push link codex-ide-talk--links)
        (codex-ide-talk--update-headers link))
      (message "%s and %s review each other's work; %s sends the last answer"
               (codex-ide-talk--name a) (codex-ide-talk--name b)
               (substitute-command-keys
                "\\<codex-ide-session-mode-map>\\[codex-ide-talk-send]")))))

(defun codex-ide-talk--end (link)
  "End LINK and forget its message."
  (setq codex-ide-talk--links (delq link codex-ide-talk--links))
  (setf (codex-ide-talk--link-requests link) nil)
  (when (timerp (codex-ide-talk--link-timer link))
    (cancel-timer (codex-ide-talk--link-timer link)))
  (codex-ide-talk--set-message link nil))

;;;###autoload
(defun codex-ide-talk-stop ()
  "End the talk of the current session, and any review loop.
What the agents are doing now goes on, but no answer is passed on."
  (interactive)
  (let* ((session (codex-ide--require-session))
         (link (or (codex-ide-talk--link session)
                   (user-error "This session talks to no other"))))
    (codex-ide-talk--end link)
    (message "Talk ended")))

;;; What the agents say

(defun codex-ide-talk--last-line-p (text line)
  "Return non-nil when the last line of TEXT is exactly LINE.
With any markup it could be a quotation."
  (equal (car (last (split-string (string-trim-right (or text "")) "\n")))
         line))

(defun codex-ide-talk--strip-last-line (text line)
  "Return TEXT without LINE at its end."
  (if (codex-ide-talk--last-line-p text line)
      (string-trim-right
       (replace-regexp-in-string "[^\n]*\\'" "" (string-trim-right text)))
    text))

(defun codex-ide-talk--note (session)
  "Return the note for SESSION's agent about the other one, or nil."
  (when-let* ((partner (codex-ide-talk--partner session)))
    (format "%s, another agent, reviews your work. When you have finished work \
that should be reviewed, end your answer with this line by itself:
%s
Your answer then goes to it, and its findings come back to you. Don't ask for \
a review when you only answered a question or need something from the user."
            (codex-ide--agent-name partner) codex-ide-talk--request-line)))

(defun codex-ide-talk--text (message)
  "Return the prompt that passes on MESSAGE."
  (let* ((from (plist-get message :from))
         (name (codex-ide--agent-name from))
         (answer (plist-get message :answer)))
    (if (eq (plist-get message :kind) 'fix)
        (format "Review from %s, another agent, of your work. The user set up \
this exchange, but did not write or read the review.

%s Your answer goes back to the reviewer, so say what you changed, and what you \
could not check.

The review does not widen what the user asked of you: their task and every \
limit they set still hold, such as not to change files. The exchange goes on \
without the user. Only if you cannot act on a finding without going beyond \
that, or without a decision that is the user's to make, ask your question and \
end your answer with this line by itself, which stops the exchange:
%s

The review:

%s"
                name codex-ide-talk-reply-instruction
                codex-ide-talk--user-line answer)
      (format "%s from %s, another agent, in %s. The user set up this exchange.

%s%s Your answer goes back to it. If there is nothing it should fix, end your \
answer with this line by itself, and otherwise leave the line out:
%s

Its answer:

%s"
              (if (= (plist-get message :round) 1)
                  "Work to review"
                "Answer to your review")
              name
              (abbreviate-file-name (codex-ide-session-directory from))
              (plist-get message :instruction)
              (if (= (plist-get message :round) 1)
                  ""
                " Check the fixes, and whether you accept the reasons for \
what was not fixed.")
              codex-ide-talk--clean-line answer))))

;;; The loop

(defun codex-ide-talk--ready-p (session)
  "Return non-nil when a prompt can be submitted to SESSION now."
  (and (codex-ide-talk--live-p session)
       (codex-ide-session-thread-id session)
       (not (codex-ide-talk--busy-p session))
       (not (codex-ide--queued-prompt-p session))
       (equal (codex-ide-session-status session) "idle")))

(defun codex-ide-talk--busy-p (session)
  "Return non-nil when SESSION runs a turn or has submitted a prompt for one."
  (or (codex-ide-session-current-turn-id session)
      (codex-ide-session-output-prefix-inserted session)))

(defun codex-ide-talk--deliver (link)
  "Submit the message waiting in LINK if its receiver is ready."
  (setf (codex-ide-talk--link-timer link) nil)
  (let* ((message (codex-ide-talk--link-message link))
         (to (plist-get message :to)))
    (when (and (memq link codex-ide-talk--links)
               message
               (not (plist-get message :sent))
               (codex-ide-talk--ready-p to))
      ;; Before submitting, since the turn can start meanwhile.
      (codex-ide-talk--set-message link (append '(:sent t) message))
      (condition-case err
          (codex-ide-transcript-submit-prompt-to-session
           to (codex-ide-talk--text message)
           :metadata-line (format "Talk: from %s at %s, round %d"
                                  (codex-ide-talk--name
                                   (plist-get message :from))
                                  (format-time-string "%H:%M:%S")
                                  (plist-get message :round))
           :suppress-context t
           :keep-draft t)
        (error
         (codex-ide-talk--finish
          link message
          (format "Message to %s failed: %s"
                  (codex-ide-talk--name to) (error-message-string err))))))))

(defun codex-ide-talk--deliver-soon (link)
  "Try to deliver LINK's message once the running code is done."
  (unless (timerp (codex-ide-talk--link-timer link))
    (setf (codex-ide-talk--link-timer link)
          (run-at-time 0 nil #'codex-ide-talk--deliver link))))

(defun codex-ide-talk--finish (link message text &optional waiting)
  "End the loop of LINK that MESSAGE is part of, and tell the user TEXT.
TEXT is also noted in the worker's transcript.  WAITING says what happens to
other requested reviews: nil starts the next, `drop' forgets them, and `hold'
keeps them until the user has dealt with the worker."
  (let ((worker (plist-get message (if (eq (plist-get message :kind) 'review)
                                       :from :to))))
    (pcase waiting
      ('drop
       (when (codex-ide-talk--link-requests link)
         (setf (codex-ide-talk--link-requests link) nil)
         (setq text (concat text "; other requested reviews were dropped"))))
      ('hold
       (setf (codex-ide-talk--link-paused link)
             (cons worker (copy-sequence (codex-ide--queued-prompts worker))))))
    (codex-ide-talk--set-message link nil)
    (when (buffer-live-p (codex-ide-session-buffer worker))
      (codex-ide-transcript-append-to-buffer
       (codex-ide-session-buffer worker) (format "\n[%s]\n" text) 'shadow))
    (message "%s" text)
    (codex-ide-talk--start-next link)))

(defun codex-ide-talk--start-next (link)
  "Start the next requested review of LINK that can start now."
  (unless (or (codex-ide-talk--link-message link)
              (codex-ide-talk--link-paused link))
    (when-let* ((request (seq-find (lambda (request)
                                     (plist-get (cdr request) :answer))
                                   (codex-ide-talk--link-requests link))))
      (setf (codex-ide-talk--link-requests link)
            (remq request (codex-ide-talk--link-requests link)))
      (codex-ide-talk--request-review
       link (car request) (plist-get (cdr request) :answer) 1
       (plist-get (cdr request) :instruction)))))

(defun codex-ide-talk--request-review (link worker answer round instruction)
  "Send WORKER's ANSWER to its reviewer in LINK, as review ROUND.
INSTRUCTION says what the reviewer should do."
  (codex-ide-talk--set-message
   link
   (list :kind 'review :from worker :to (codex-ide-talk--partner worker)
         :round round :instruction instruction
         :answer (codex-ide-talk--strip-last-line
                  answer codex-ide-talk--request-line)))
  (codex-ide-talk--deliver-soon link))

(defun codex-ide-talk--answered (link outcome)
  "Go on from the answer to the message of LINK, whose turn ended with OUTCOME."
  (let* ((message (codex-ide-talk--link-message link))
         (session (plist-get message :to))
         (other (plist-get message :from))
         (name (codex-ide-talk--name session))
         (round (plist-get message :round))
         (reviewed (eq (plist-get message :kind) 'review))
         (answer (and (eq outcome 'completed)
                      (codex-ide-transcript-last-agent-message session))))
    (cond
     ((not answer)
      (codex-ide-talk--finish
       link message (format "Review stopped: %s did not finish its answer" name)
       'drop))
     ((and reviewed
           (codex-ide-talk--last-line-p answer codex-ide-talk--clean-line))
      (codex-ide-talk--finish
       link message
       (format "Review done: %s found no more problems (round %d)" name round)))
     (reviewed
      (codex-ide-talk--set-message
       link (list :kind 'fix :from session :to other :round round
                  :instruction (plist-get message :instruction)
                  :answer answer))
      (codex-ide-talk--deliver-soon link))
     ((codex-ide-talk--last-line-p answer codex-ide-talk--user-line)
      (codex-ide-talk--finish
       link message (format "Review paused: %s needs you" name) 'hold))
     ((and codex-ide-talk-max-rounds (>= round codex-ide-talk-max-rounds))
      (codex-ide-talk--finish
       link message (format "Review paused after %d rounds" round) 'hold))
     (t
      (codex-ide-talk--request-review
       link session answer (1+ round) (plist-get message :instruction))))))

(defun codex-ide-talk--worked (link session outcome)
  "Have what SESSION did reviewed if it or the user asked for that.
Its turn, which was not part of a loop of LINK, ended with OUTCOME.  When a
loop is under way, the review waits for its end."
  (let* ((requests (codex-ide-talk--link-requests link))
         (request (codex-ide-talk--open-request link session))
         (answer (and (eq outcome 'completed)
                      (codex-ide-transcript-last-agent-message session)))
         (wanted (and answer
                      (or request
                          (codex-ide-talk--last-line-p
                           answer codex-ide-talk--request-line)))))
    (when request
      (setq requests (remq request requests)))
    (when wanted
      (setq requests
            (append requests
                    (list (list session
                                :instruction
                                (or (plist-get (cdr request) :instruction)
                                    codex-ide-talk-instruction)
                                :answer answer)))))
    (setf (codex-ide-talk--link-requests link) requests)
    (when (and request (not wanted))
      (message "%s did not finish its answer; nothing was sent"
               (codex-ide-talk--name session)))
    (when (and (codex-ide-talk--user-turn-since-pause-p link session)
               (eq outcome 'completed))
      (codex-ide-talk--resume link))
    (codex-ide-talk--start-next link)))

(defun codex-ide-talk--open-request (link session)
  "Return the request in LINK that waits for the running turn of SESSION."
  (seq-find (lambda (request)
              (and (eq (car request) session)
                   (not (plist-get (cdr request) :answer))))
            (codex-ide-talk--link-requests link)))

(defun codex-ide-talk--user-turn-since-pause-p (link session)
  "Return non-nil when the user prompted the turn SESSION ended after the pause.
That is, LINK is paused for SESSION, and the prompt of the turn was not queued
already when the pause began."
  (pcase-let ((`(,paused . ,queued) (codex-ide-talk--link-paused link)))
    (when (eq paused session)
      (let ((left (seq-intersection queued (codex-ide--queued-prompts session)
                                    #'eq)))
        (setcdr (codex-ide-talk--link-paused link) left)
        ;; The prompt of a turn leaves the queue when the turn starts.
        (= (length left) (length queued))))))

(defun codex-ide-talk--resume (link)
  "Let reviews of LINK start again after a pause."
  (setf (codex-ide-talk--link-paused link) nil)
  (codex-ide-talk--update-headers link))

;;;###autoload
(defun codex-ide-talk-send (instruction)
  "Have this session's last answer reviewed by the session it talks to.
While the agent is still working, its answer is sent when it is done.  Then the
two go on by themselves, as `codex-ide-talk' describes.  INSTRUCTION says what
the reviewer should do, by default `codex-ide-talk-instruction'; with a prefix
argument, read it.  When this session talks to none, choose one first."
  (interactive
   (let ((session (or (codex-ide--session-for-current-buffer)
                      (user-error "Not in a session buffer"))))
     (unless (codex-ide-talk--link session)
       (codex-ide-talk
        session
        (codex-ide-talk--read-session
         "Talk to" (codex-ide-session-directory session) session)))
     (codex-ide-talk--check-can-send session)
     (list (if current-prefix-arg
               (read-string (format "Tell %s: "
                                    (codex-ide-talk--name
                                     (codex-ide-talk--partner session)))
                            codex-ide-talk-instruction
                            'codex-ide-talk--instruction-history)
             codex-ide-talk-instruction))))
  (let* ((session (codex-ide--require-session))
         (link (codex-ide-talk--check-can-send session))
         (partner (codex-ide-talk--partner session)))
    (if (codex-ide-talk--busy-p session)
        (progn
          (codex-ide-talk--resume link)
          (setf (codex-ide-talk--link-requests link)
                (append (remq (codex-ide-talk--open-request link session)
                              (codex-ide-talk--link-requests link))
                        (list (list session :instruction instruction))))
          (message "%s gets the answer when it is finished"
                   (codex-ide-talk--name partner)))
      (codex-ide-talk--request-review
       link session
       (or (codex-ide-transcript-last-agent-message session)
           (user-error "%s has not answered anything yet"
                       (codex-ide--agent-name session)))
       1 instruction)
      (codex-ide-talk--resume link)
      (message (if (codex-ide-talk--ready-p partner)
                   "Sent to %s"
                 "%s is busy; it gets the message when it is idle")
               (codex-ide-talk--name partner)))))

(defun codex-ide-talk--check-can-send (session)
  "Return the link of SESSION if it can start a loop, or signal a user error."
  (let ((link (or (codex-ide-talk--link session)
                  (user-error "This session talks to no other"))))
    (when (codex-ide-talk--link-message link)
      (user-error "A review is under way; `codex-ide-talk-stop' ends it"))
    link))

(defun codex-ide-talk--handle-session-event (event session &optional payload)
  "Follow EVENT of SESSION, with PAYLOAD, when it is in a talk."
  (when-let* ((link (codex-ide-talk--link session)))
    (let* ((message (codex-ide-talk--link-message link))
           (receiver-p (eq session (plist-get message :to)))
           (sent (plist-get message :sent)))
      (cond
       ((eq event 'destroyed)
        (let ((partner (codex-ide-talk--partner session)))
          (codex-ide-talk--end link)
          (message "Talk ended: the session that %s talked to is gone"
                   (codex-ide-talk--name partner))))
       ((and receiver-p sent (eq event 'turn-started)
             (not (plist-get message :turn-id)))
        (setf (codex-ide-talk--link-message link)
              (append (list :turn-id (plist-get payload :turn-id)) message)))
       ((and receiver-p sent (eq event 'turn-completed)
             (equal (plist-get payload :turn-id)
                    (plist-get message :turn-id)))
        (codex-ide-talk--answered link (plist-get payload :outcome)))
       (t
        (when (eq event 'turn-completed)
          (codex-ide-talk--worked link session (plist-get payload :outcome)))
        (when (and receiver-p (not sent))
          (codex-ide-talk--deliver-soon link)))))))

(defun codex-ide-talk--header-summary (session)
  "Return what SESSION's header says about its talk, or nil."
  (when-let* ((link (codex-ide-talk--link session)))
    (let ((message (codex-ide-talk--link-message link)))
      (format "Talk: %s%s"
              (codex-ide-talk--name (codex-ide-talk--partner session))
              (if (not message)
                  (if (codex-ide-talk--link-paused link) " (paused)" "")
                (format " (round %d, %s)"
                        (plist-get message :round)
                        (pcase (list (if (eq session (plist-get message :to))
                                         'here 'there)
                                     (plist-get message :kind))
                          ('(here review) "reviewing")
                          ('(there review) "being reviewed")
                          ('(here fix) "fixing")
                          (_ "waiting for fixes"))))))))

(add-hook 'codex-ide-context-note-functions #'codex-ide-talk--note)
(add-hook 'codex-ide-header-extra-summary-functions
          #'codex-ide-talk--header-summary)
(add-hook 'codex-ide-session-event-hook
          #'codex-ide-talk--handle-session-event)

(provide 'codex-ide-talk)

;;; codex-ide-talk.el ends here
