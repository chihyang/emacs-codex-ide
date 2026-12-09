;;; codex-ide-agents-tests.el --- Tests for codex-ide agents list -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for the tabulated session browser, global or for one directory.

;;; Code:

(require 'ert)
(require 'codex-ide-test-fixtures)
(require 'codex-ide-agents)

(defun codex-ide-agents-test--thread
    (id directory title status updated-at)
  "Build test thread ID in DIRECTORY with TITLE, STATUS, and UPDATED-AT."
  `((id . ,id)
    (cwd . ,directory)
    (name . ,title)
    (preview . ,title)
    (status . ((type . ,status)))
    (updatedAt . ,updated-at)))

(ert-deftest codex-ide-agents-renders-flat-sessions-across-directories ()
  (let* ((root-dir (codex-ide-test--make-temp-project))
         (project-a (expand-file-name "alpha" root-dir))
         (project-b (expand-file-name "beta" root-dir))
         (threads
          (list
           (codex-ide-agents-test--thread
            "thread-a" project-a "First task" "notLoaded" 20)
           (codex-ide-agents-test--thread
            "thread-b" project-b "Second task" "active" 10))))
    (make-directory project-a t)
    (make-directory project-b t)
    (codex-ide-test-with-fixture root-dir
      (cl-letf (((symbol-function 'codex-ide--prepare-session-operations)
                 #'ignore)
                ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
                 (lambda (_directory) 'query-session))
                ((symbol-function 'codex-ide--list-threads-across-directories)
                 (lambda (session &rest args)
                   (should (eq session 'query-session))
                   (unless (plist-get args :archived) threads)))
                ((symbol-function 'codex-ide--format-thread-updated-at)
                 (lambda (value) (format "updated-%s" value)))
                ((symbol-function 'pop-to-buffer)
                 (lambda (buffer &rest _) buffer)))
        (codex-ide-agents)
        (with-current-buffer "*Codex Agents*"
          (should (derived-mode-p 'codex-ide-agents-mode))
          (should
           (equal (mapcar #'car (append tabulated-list-format nil))
                  '("Session" "Status" "Running In" "Updated" "Directory")))
          (should (= (nth 1 (aref tabulated-list-format 0)) 15))
          (should (eq (nth 2 (aref tabulated-list-format 3))
                      #'codex-ide-agents--updated-less-p))
          (should (string-match-p "First task" (buffer-string)))
          (should (string-match-p "Second task" (buffer-string)))
          (should (string-match-p "Stored" (buffer-string)))
          (should (string-match-p "External" (buffer-string)))
          (let ((entries (funcall tabulated-list-entries)))
            (should
             (equal
              (mapcar
               (lambda (entry)
                 (substring-no-properties (aref (cadr entry) 4)))
               entries)
              ;; Directories are shown as `abbreviate-file-name' shows them.
              (mapcar #'abbreviate-file-name (list project-a project-b)))))
          (should-not (string-match-p "Thread ID" (buffer-string))))))))

(ert-deftest codex-ide-agents-filters-narrow-and-widen-without-refetching ()
  ;; `codex-ide-sessions' is the agents list filtered to one directory, as
  ;; package-menu filters with `/'; `/ /' shows every session again.
  (let* ((root-dir (codex-ide-test--make-temp-project))
         (project (expand-file-name "alpha" root-dir))
         (link (expand-file-name "alpha-link" root-dir))
         (other (expand-file-name "beta" root-dir))
         (empty (expand-file-name "gamma" root-dir))
         (fetches 0)
         created-in)
    (dolist (directory (list project other empty))
      (make-directory directory t))
    (make-symbolic-link project link)
    (codex-ide-test-with-fixture root-dir
      (cl-letf (((symbol-function 'codex-ide--prepare-session-operations)
                 #'ignore)
                ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
                 (lambda (_directory) 'query-session))
                ((symbol-function 'codex-ide--list-threads-across-directories)
                 (lambda (_session &rest args)
                   (setq fetches (1+ fetches))
                   (unless (plist-get args :archived)
                     (list
                      (codex-ide-agents-test--thread
                       "thread-a" project "Local task" "notLoaded" 30)
                      ;; Recorded through a symbolic link to the project.
                      (codex-ide-agents-test--thread
                       "thread-l" link "Linked task" "notLoaded" 20)
                      (codex-ide-agents-test--thread
                       "thread-b" other "Other task" "active" 10)))))
                ((symbol-function 'codex-ide)
                 (lambda (&rest _) (setq created-in default-directory)))
                ((symbol-function 'pop-to-buffer)
                 (lambda (buffer &rest _) buffer)))
        (let ((default-directory (file-name-as-directory project)))
          (codex-ide-sessions))
        (with-current-buffer "*Codex Agents*"
          (cl-flet ((shown ()
                      (let ((codex-ide-session-list--reuse-entries t))
                        (sort (mapcar (lambda (entry) (car (car entry)))
                                      (funcall tabulated-list-entries))
                              #'string<))))
            (should (equal (shown) '("thread-a" "thread-l")))
            (should (string-match-p "directory:"
                                    (codex-ide-session-list-mode-line-filters)))
            (should (= fetches 2))
            ;; A mark on a row a filter hides comes back with the row.
            (should (codex-ide-agents--goto-thread-id "thread-a"))
            (codex-ide-agents-mark)
            (cl-letf (((symbol-function 'read-regexp)
                       (lambda (&rest _) "Other")))
              (codex-ide-agents-filter-by-title))
            ;; A new filter replaces the directory preset and sees every row.
            (should (equal (shown) '("thread-b")))
            (should
             (equal (substring-no-properties
                     (codex-ide-session-list-mode-line-filters))
                    " [session:Other]"))
            (codex-ide-session-list-clear-filters)
            (should (equal (shown) '("thread-a" "thread-b" "thread-l")))
            (should-not (codex-ide-session-list-mode-line-filters))
            (should (equal (codex-ide-agents--marks) '(("thread-a" . ?>))))
            ;; Each new filter replaces the previous one, as in package-menu.
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (prompt choices _predicate require-match
                                &rest _)
                         (should-not require-match)
                         (if (string-match-p "directory" (downcase prompt))
                             (progn
                               (should
                                (equal
                                 choices
                                 (sort
                                  (mapcar #'abbreviate-file-name
                                          (list project link other))
                                  #'string<)))
                               (abbreviate-file-name other))
                           (should (member "Stored" choices))
                           "Stored"))))
              (codex-ide-agents-filter-by-directory)
              (should (equal (shown) '("thread-b")))
              (codex-ide-agents-filter-by-status))
            (should (equal (shown) '("thread-a" "thread-l")))
            (should
             (equal (substring-no-properties
                     (codex-ide-session-list-mode-line-filters))
                    " [status:Stored]"))
            ;; Directory completion is optional: unmatched input is a regexp.
            (codex-ide-session-list-clear-filters)
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (&rest _) "alpha")))
              (codex-ide-agents-filter-by-directory))
            (should (equal (shown) '("thread-a" "thread-l")))
            ;; An existing parent directory is still a regexp, not exact.
            (cl-letf (((symbol-function 'completing-read)
                       ;; As shown, which abbreviates a directory under HOME.
                       (lambda (&rest _) (abbreviate-file-name root-dir))))
              (codex-ide-agents-filter-by-directory))
            (should (equal (shown) '("thread-a" "thread-b" "thread-l")))
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (&rest _) "[")))
              (should-error (codex-ide-agents-filter-by-directory)
                            :type 'user-error))
            (should (equal (shown) '("thread-a" "thread-b" "thread-l")))
            ;; Update times age, so they are only matched by a regexp.
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (&rest _) (error "Should not complete")))
                      ((symbol-function 'read-regexp)
                       (lambda (&rest _) "no such time")))
              (codex-ide-agents-filter-by-updated))
            (should (equal (shown) nil))
            ;; Only marked rows.
            (codex-ide-session-list-clear-filters)
            (codex-ide-session-list-filter-marked)
            (should (equal (shown) '("thread-a")))
            ;; Narrowing and widening reuse the fetched sessions.
            (should (= fetches 2))
            ;; In an empty list filtered by directory, c starts a session
            ;; in that directory.  `codex-ide-sessions' installs this exact
            ;; preset even when that directory has no sessions to complete.
            (codex-ide-session-list-clear-filters)
            (codex-ide-session-list-set-filter
             (codex-ide-agents--directory-filter empty))
            (should-not (shown))
            (goto-char (point-min))
            (codex-ide-agents-create)
            (should (equal created-in
                           (file-name-as-directory
                            (codex-ide--normalize-directory empty))))))))))

(ert-deftest codex-ide-agents-shows-archived-rows-in-status-column ()
  (let ((active (codex-ide-agents-test--thread
                 "active" "/tmp/active" "Active task" "notLoaded" 10))
        (archived (codex-ide-agents-test--thread
                   "archived" "/tmp/archived" "Archived task" "notLoaded" 20))
        requests)
    (with-temp-buffer
      (let ((codex-ide-agents-auto-refresh-interval nil))
        (codex-ide-agents-mode))
      (setq-local codex-ide-agents--query-directory "/tmp/query/")
      (cl-letf (((symbol-function 'codex-ide--prepare-session-operations) #'ignore)
                ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
                 (lambda (&rest _) 'query-session))
                ((symbol-function 'codex-ide--list-threads-across-directories)
                 (lambda (_session &rest args)
                   (push (plist-get args :archived) requests)
                   (if (plist-get args :archived)
                       (list archived)
                     (list active)))))
        (let ((entries (codex-ide-agents--entries)))
          (should (equal requests '(t nil)))
          (should (equal (mapcar (lambda (entry) (caar entry)) entries)
                         '("archived" "active")))
          (should (equal (substring-no-properties
                          (aref (cadr (car entries)) 1))
                         "Archived")))))))

(ert-deftest codex-ide-agents-running-in-shows-associated-emacs-buffer ()
  (let* ((project-dir (codex-ide-test--make-temp-project))
         (recorded-dir (expand-file-name "recorded-elsewhere" project-dir)))
    (make-directory recorded-dir t)
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
        (let* ((session (codex-ide--create-process-session))
               (thread
                (codex-ide-agents-test--thread
                 "thread-local" recorded-dir "Local task" "notLoaded" 20)))
          (setf (codex-ide-session-thread-id session) "thread-local"
                (codex-ide-session-status session) "idle")
          (let ((cells (cadr (codex-ide-agents--entry thread))))
            (should (equal (substring-no-properties (aref cells 1)) "Idle"))
            (should (equal (substring-no-properties (aref cells 2)) "Emacs")))
          (setf (codex-ide-session-status session) "running")
          (setcdr (assq 'status thread) '((type . "active")))
          (let ((cells (cadr (codex-ide-agents--entry thread))))
            (should (equal (substring-no-properties (aref cells 2)) "Emacs")))
          (setf (codex-ide-session-thread-id session) "different-thread")
          (let ((cells (cadr (codex-ide-agents--entry thread))))
            (should (equal (substring-no-properties (aref cells 2))
                           "External"))))))))

(ert-deftest codex-ide-agents-return-resumes-row-thread-in-its-directory ()
  (let* ((root-dir (codex-ide-test--make-temp-project))
         (project-dir (expand-file-name "project" root-dir))
         (thread
          (codex-ide-agents-test--thread
           "thread-visit" project-dir "Visit me" "notLoaded" 20))
         (visited nil))
    (make-directory project-dir t)
    (codex-ide-test-with-fixture root-dir
      (cl-letf (((symbol-function 'codex-ide--prepare-session-operations)
                 #'ignore)
                ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
                 (lambda (_directory) 'query-session))
                ((symbol-function 'codex-ide--list-threads-across-directories)
                 (lambda (&rest _) (list thread)))
                ((symbol-function 'codex-ide--show-or-resume-thread)
                 (lambda (thread-id directory)
                   (setq visited (cons thread-id directory))))
                ((symbol-function 'pop-to-buffer)
                 (lambda (buffer &rest _) buffer)))
        (codex-ide-agents)
        (with-current-buffer "*Codex Agents*"
          (goto-char (point-min))
          (search-forward "Visit me")
          (beginning-of-line)
          (call-interactively
           #'codex-ide-session-list-display-session-at-point))
        (should (equal visited (cons "thread-visit" project-dir)))))))

(ert-deftest codex-ide-agents-inherits-list-navigation-bindings ()
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "RET"))
              #'codex-ide-session-list-display-session-at-point))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "M-<return>"))
              #'codex-ide-session-list-display-session-at-point-other-window))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "g"))
              #'revert-buffer))
  ;; "l" no longer refreshes (that is "g"); it opens the session log.
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "l"))
              #'codex-ide-session-log))
  ;; Details are on SPC and DEL, as in the other lists and the session log.
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "SPC"))
              #'codex-ide-session-list-show-or-scroll-up))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "DEL"))
              #'codex-ide-session-list-show-or-scroll-down))
  (should-not (lookup-key codex-ide-agents-mode-map (kbd "i")))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "c"))
              #'codex-ide-agents-create))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "f"))
              #'codex-ide-agents-mark-fork))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "e"))
              #'codex-ide-agents-rename))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "m"))
              #'codex-ide-agents-mark))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "k"))
              #'codex-ide-agents-mark-close))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "d"))
              #'codex-ide-agents-mark-delete))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "a"))
              #'codex-ide-agents-mark-archive))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "r"))
              #'codex-ide-agents-mark-unarchive))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "u"))
              #'codex-ide-agents-unmark))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "U"))
              #'codex-ide-agents-unmark-all))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "x"))
              #'codex-ide-agents-execute-marks))
  (should-not (lookup-key codex-ide-agents-mode-map (kbd "X")))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "K"))
              #'codex-ide-agents-close))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "D"))
              #'codex-ide-agents-delete))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "A"))
              #'codex-ide-agents-archive))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "R"))
              #'codex-ide-agents-unarchive))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "F"))
              #'codex-ide-agents-fork))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "t"))
              #'codex-ide-agents-toggle-auto-refresh))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "% t"))
              #'codex-ide-agents-mark-by-title))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "% s"))
              #'codex-ide-agents-mark-by-status))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "% r"))
              #'codex-ide-agents-mark-by-running-in))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "% u"))
              #'codex-ide-agents-mark-by-updated))
  (should (eq (lookup-key codex-ide-agents-mode-map (kbd "% d"))
              #'codex-ide-agents-mark-by-directory)))

(defmacro codex-ide-agents-test--with-selected-row (&rest body)
  "Run BODY in an agents buffer with one selected test row."
  (declare (indent 0))
  `(with-temp-buffer
     (codex-ide-agents-mode)
     (let ((thread (codex-ide-agents-test--thread
                    "thread-delete" "/tmp/project" "Delete me" "notLoaded" 20)))
       (setq-local codex-ide-agents--query-directory "/tmp/query/"
                   codex-ide-agents--threads-by-id
                   (make-hash-table :test #'equal))
       (puthash "thread-delete" thread codex-ide-agents--threads-by-id)
       (setq tabulated-list-format [("Session" 15 t)]
             tabulated-list-padding 2
             tabulated-list-entries
             (list (list (cons "thread-delete" "/tmp/project")
                         (vector "Delete me"))))
       (tabulated-list-init-header)
       (tabulated-list-print)
       (goto-char (point-min))
       (search-forward "Delete me")
       (beginning-of-line)
       ,@body)))

(ert-deftest codex-ide-agents-create-uses-selected-row-directory ()
  (let ((directory (codex-ide-test--make-temp-project))
        captured-directory
        choose-directory)
    (codex-ide-agents-test--with-selected-row
      (setf (alist-get 'cwd
                       (gethash "thread-delete"
                                codex-ide-agents--threads-by-id))
            directory)
      (cl-letf (((symbol-function 'codex-ide)
                 (lambda (&optional choose)
                   (setq captured-directory default-directory
                         choose-directory choose))))
        (codex-ide-agents-create)))
    (should (equal captured-directory (file-name-as-directory directory)))
    (should-not choose-directory)))

(ert-deftest codex-ide-agents-create-rejects-unavailable-directory ()
  (let ((directory (expand-file-name
                    "missing-codex-directory"
                    (codex-ide-test--make-temp-project)))
        created)
    (codex-ide-agents-test--with-selected-row
      (setf (alist-get 'cwd
                       (gethash "thread-delete"
                                codex-ide-agents--threads-by-id))
            directory)
      (cl-letf (((symbol-function 'codex-ide)
                 (lambda (&rest _) (setq created t))))
        (let ((err (should-error (codex-ide-agents-create) :type 'user-error)))
          (should (string-match-p "directory is unavailable"
                                  (error-message-string err))))))
    (should-not created)))

(ert-deftest codex-ide-agents-x-forks-marked-session-and-opens-fork ()
  (let ((directory (codex-ide-test--make-temp-project))
        forked opened refreshed prompt)
    (codex-ide-agents-test--with-selected-row
      (setf (alist-get 'cwd
                       (gethash "thread-delete"
                                codex-ide-agents--threads-by-id))
            directory)
      (codex-ide-agents-mark-fork)
      (forward-line -1)
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (text) (setq prompt text) t))
                ((symbol-function 'codex-ide--prepare-session-operations)
                 #'ignore)
                ((symbol-function
                  'codex-ide--ensure-query-session-for-thread-selection)
                 (lambda (&rest _) 'query-session))
                ((symbol-function 'codex-ide--fork-thread)
                 (lambda (session thread-id &rest _)
                   (setq forked (list session thread-id))
                   '((thread . ((id . "forked-thread"))))))
                ((symbol-function 'codex-ide-agents-refresh)
                 (lambda (&rest _) (setq refreshed t)))
                ((symbol-function 'codex-ide--show-or-resume-thread)
                 (lambda (thread-id thread-directory)
                   (setq opened (cons thread-id thread-directory)))))
        (codex-ide-agents-execute-marks))
      (should (eq (char-after (line-beginning-position)) ?\s)))
    (should (equal forked '(query-session "thread-delete")))
    (should (equal opened
                   (cons "forked-thread" (file-name-as-directory directory))))
    (should refreshed)
    (should (string-match-p "Fork Codex session Delete me" prompt))))

(ert-deftest codex-ide-agents-confirmation-shortens-long-session-title ()
  (let* ((codex-ide-agents-minibuffer-title-width 20)
         (thread (codex-ide-agents-test--thread
                  "thread-long"
                  default-directory
                  "A session title that is much too long for a prompt"
                  "notLoaded"
                  10))
         prompt)
    (cl-letf (((symbol-function 'yes-or-no-p)
               (lambda (text) (setq prompt text) t)))
      (should (codex-ide-agents--confirm-action 'fork (list thread))))
    (should (equal prompt
                   "Fork Codex session A session title t... (thread-long)? "))))

(ert-deftest codex-ide-agents-create-rejects-row-without-directory ()
  (let (created)
    (codex-ide-agents-test--with-selected-row
      (setf (alist-get 'cwd
                       (gethash "thread-delete"
                                codex-ide-agents--threads-by-id))
            nil)
      (cl-letf (((symbol-function 'codex-ide)
                 (lambda (&rest _) (setq created t))))
        (let ((err (should-error (codex-ide-agents-create) :type 'user-error)))
          (should (string-match-p "has no working directory"
                                  (error-message-string err))))))
    (should-not created)))

(ert-deftest codex-ide-agents-create-failure-shows-error-and-tip ()
  (let ((directory (codex-ide-test--make-temp-project))
        shown)
    (unwind-protect
        (progn
          (codex-ide-agents-test--with-selected-row
            (setf (alist-get 'cwd
                             (gethash "thread-delete"
                                      codex-ide-agents--threads-by-id))
                  directory)
            (cl-letf (((symbol-function 'codex-ide)
                       (lambda (&rest _) (error "startup rejected")))
                      ((symbol-function 'display-buffer)
                       (lambda (buffer &rest _) (setq shown buffer))))
              (codex-ide-agents-create)))
          (should (buffer-live-p shown))
          (with-current-buffer shown
            (should (derived-mode-p 'special-mode))
            (should (string-match-p "session creation failed"
                                    (buffer-string)))
            (should (string-match-p "startup rejected" (buffer-string)))
            (should (string-match-p "Tip:" (buffer-string)))))
      (when (buffer-live-p shown)
        (kill-buffer shown)))))

(ert-deftest codex-ide-agents-rename-seeds-name-requests-and-refreshes ()
  (let (initial-input request refreshed)
    (codex-ide-agents-test--with-selected-row
      (cl-letf (((symbol-function 'read-string)
                 (lambda (_prompt initial &rest _)
                   (setq initial-input initial)
                   "Renamed session"))
                ((symbol-function 'codex-ide--prepare-session-operations)
                 #'ignore)
                ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
                 (lambda (directory)
                   (should (equal directory "/tmp/query/"))
                   'query-session))
                ((symbol-function 'codex-ide--set-thread-name)
                 (lambda (session thread-id name)
                   (setq request (list session thread-id name))))
                ((symbol-function 'codex-ide-agents-refresh)
                 (lambda (&rest _) (setq refreshed t))))
        (codex-ide-agents-rename)))
    (should (equal initial-input "Delete me"))
    (should (equal request
                   '(query-session "thread-delete" "Renamed session")))
    (should refreshed)))

(ert-deftest codex-ide-agents-rename-rejects-empty-name-before-request ()
  (let (prepared requested)
    (codex-ide-agents-test--with-selected-row
      (cl-letf (((symbol-function 'read-string)
                 (lambda (&rest _) "   "))
                ((symbol-function 'codex-ide--prepare-session-operations)
                 (lambda () (setq prepared t)))
                ((symbol-function 'codex-ide--set-thread-name)
                 (lambda (&rest _) (setq requested t))))
        (should-error (codex-ide-agents-rename) :type 'user-error)))
    (should-not prepared)
    (should-not requested)))

(ert-deftest codex-ide-agents-rename-failure-shows-error-without-refresh ()
  (let (refreshed shown)
    (unwind-protect
        (progn
          (codex-ide-agents-test--with-selected-row
            (cl-letf (((symbol-function 'read-string)
                       (lambda (&rest _) "Renamed session"))
                      ((symbol-function 'codex-ide--prepare-session-operations)
                       #'ignore)
                      ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
                       (lambda (&rest _) 'query-session))
                      ((symbol-function 'codex-ide--set-thread-name)
                       (lambda (&rest _) (error "rename rejected")))
                      ((symbol-function 'codex-ide-agents-refresh)
                       (lambda (&rest _) (setq refreshed t)))
                      ((symbol-function 'display-buffer)
                       (lambda (buffer &rest _) (setq shown buffer))))
              (codex-ide-agents-rename)))
          (should-not refreshed)
          (should (buffer-live-p shown))
          (with-current-buffer shown
            (should (derived-mode-p 'special-mode))
            (should (string-match-p "session rename failed" (buffer-string)))
            (should (string-match-p "thread-delete" (buffer-string)))
            (should (string-match-p "rename rejected" (buffer-string)))
            (should (string-match-p "Tip:" (buffer-string)))))
      (when (buffer-live-p shown)
        (kill-buffer shown)))))

(ert-deftest codex-ide-agents-mark-and-unmark-without-action ()
  (let (deleted)
    (codex-ide-agents-test--with-selected-row
      (cl-letf (((symbol-function 'codex-ide-delete-session-thread)
                 (lambda (&rest _) (setq deleted t))))
        (codex-ide-agents-mark)
        (forward-line -1)
        (should (eq (char-after (line-beginning-position)) ?>))
        (codex-ide-agents-unmark)
        (forward-line -1)
        (should (eq (char-after (line-beginning-position)) ?\s))))
    (should-not deleted)))

(ert-deftest codex-ide-agents-action-keys-use-distinct-mark-characters ()
  (codex-ide-agents-test--with-selected-row
   (cl-letf (((symbol-function 'codex-ide-agents--action-problem) #'ignore))
    (dolist (case '((codex-ide-agents-mark-delete . ?D)
                    (codex-ide-agents-mark-close . ?K)
                    (codex-ide-agents-mark-archive . ?A)
                    (codex-ide-agents-mark-unarchive . ?R)
                    (codex-ide-agents-mark-fork . ?F)))
      (funcall (car case))
      (forward-line -1)
      (should (eq (char-after (line-beginning-position)) (cdr case))))))
  (should (equal (mapcar #'codex-ide-agents--action-for-mark
                         '(?> ?D ?K ?A ?R ?F))
                 '(nil delete close archive unarchive fork))))

(ert-deftest codex-ide-agents-x-ignores-generic-only-marks ()
  (let (confirmed)
    (codex-ide-agents-test--with-selected-row
      (codex-ide-agents-mark)
      (forward-line -1)
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (&rest _) (setq confirmed t))))
        (let ((err (should-error
                    (codex-ide-agents-execute-marks)
                    :type 'user-error)))
          (should (string-match-p "No D, K, A, R, or F marks"
                                  (error-message-string err)))))
      (should (eq (char-after (line-beginning-position)) ?>)))
    (should-not confirmed)))

(ert-deftest codex-ide-agents-marks-skip-sessions-they-cannot-apply-to ()
  ;; As in package-menu: a mark that would fail is not placed, and point
  ;; still moves on.  The test session is stored, not archived.
  (let (confirmed)
    (cl-letf (((symbol-function 'yes-or-no-p)
               (lambda (&rest _) (setq confirmed t))))
      (codex-ide-agents-test--with-selected-row
        (let ((row (point)))
          (dolist (mark '(codex-ide-agents-mark-close
                          codex-ide-agents-mark-unarchive))
            (goto-char row)
            (funcall mark)
            (should (> (point) row))
            (goto-char row)
            (should (eq (char-after) ?\s)))
          ;; Marks that apply are placed.
          (codex-ide-agents-mark-archive)
          (goto-char row)
          (should (eq (char-after) ?A))
          (codex-ide-agents-unmark-all)
          ;; Acting now on the row says why it cannot be done ...
          (let ((err (should-error (codex-ide-agents-close) :type 'user-error)))
            (should (string-match-p "not running in this Emacs"
                                    (error-message-string err))))
          ;; ... and generic marks on such rows are left alone.
          (codex-ide-agents-mark)
          (goto-char row)
          (let ((err (should-error (codex-ide-agents-unarchive)
                                   :type 'user-error)))
            (should (string-match-p "No marked Codex session can be unarchived"
                                    (error-message-string err))))
          (should (eq (char-after) ?>)))))
    (should-not confirmed)))

(ert-deftest codex-ide-agents-generic-mark-applies-to-active-and-archived-rows ()
  (codex-ide-agents-test--with-selected-row
    (codex-ide-agents-mark)
    (forward-line -1)
    (should (eq (char-after (line-beginning-position)) ?>))
    (setf (alist-get 'archived
                     (gethash "thread-delete" codex-ide-agents--threads-by-id))
          t)
    (codex-ide-agents-unmark-all)
    (should (eq (char-after (line-beginning-position)) ?\s))
    (should-not (codex-ide-agents--marked-threads))))

(ert-deftest codex-ide-agents-mark-by-each-full-column-value ()
  (let ((matching
         (codex-ide-agents-test--thread
          "matching" "/tmp/NeedleDirectory" "A long matching title" "notLoaded" 20))
        (other
         (codex-ide-agents-test--thread
          "other" "/tmp/other" "Other" "notLoaded" 10)))
    (setf (alist-get 'archived matching) t)
    (with-temp-buffer
      (codex-ide-agents-mode)
      (setq-local codex-ide-agents--threads-by-id
                  (make-hash-table :test #'equal))
      (puthash "matching" matching codex-ide-agents--threads-by-id)
      (puthash "other" other codex-ide-agents--threads-by-id)
      (setq tabulated-list-format [("Session" 15 t)]
            tabulated-list-padding 2
            tabulated-list-entries
            (list (list (cons "matching" "/tmp/NeedleDirectory")
                        (vector "A long matching title"))
                  (list (cons "other" "/tmp/other") (vector "Other"))))
      (tabulated-list-init-header)
      (tabulated-list-print)
      (cl-letf (((symbol-function 'codex-ide-agents--thread-session)
                 (lambda (thread)
                   (and (equal (alist-get 'id thread) "matching")
                        'local-session)))
                ((symbol-function 'codex-ide--format-thread-updated-at)
                 (lambda (value) (format "updated-%s" value))))
        (dolist (case '((title "LONG MATCHING")
                        (status "ARCHIVED")
                        (running-in "EMACS")
                        (updated "UPDATED-20")
                        (directory "NEEDLEDIRECTORY")))
          (codex-ide-agents--clear-marks)
          (codex-ide-agents--mark-by-column
           (car case) "test column" (cadr case))
          (should (equal (mapcar (lambda (thread) (alist-get 'id thread))
                                 (codex-ide-agents--marked-threads))
                         '("matching"))))))))

(ert-deftest codex-ide-agents-archive-actions-confirm-and-dispatch ()
  (let (requests refreshed prompt)
    (codex-ide-agents-test--with-selected-row
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (text) (setq prompt text) t))
                ((symbol-function 'codex-ide--prepare-session-operations) #'ignore)
                ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
                 (lambda (&rest _) 'query-session))
                ((symbol-function 'codex-ide--set-thread-archived)
                 (lambda (session thread-id archived)
                   (push (list session thread-id archived) requests)))
                ((symbol-function 'codex-ide-agents-refresh)
                 (lambda (&rest _) (setq refreshed t))))
        (codex-ide-agents-mark-archive)
        (forward-line -1)
        (codex-ide-agents-archive)
        (should (equal requests '((query-session "thread-delete" t))))
        (should (string-match-p "Archive Codex session Delete me" prompt))
        (forward-line -1)
        (should (eq (char-after (line-beginning-position)) ?\s))
        (setf (alist-get 'archived
                         (gethash "thread-delete" codex-ide-agents--threads-by-id))
              t)
        (codex-ide-agents-mark-unarchive)
        (forward-line -1)
        (codex-ide-agents-unarchive)
        (forward-line -1)
        (should (eq (char-after (line-beginning-position)) ?\s))))
    (should (equal (car requests) '(query-session "thread-delete" nil)))
    (should (string-match-p "Unarchive Codex session Delete me" prompt))
    (should refreshed)))

(ert-deftest codex-ide-agents-archive-cancel-and-failure-keep-mark ()
  (let (requested shown)
    (unwind-protect
        (codex-ide-agents-test--with-selected-row
          (codex-ide-agents-mark-archive)
          (forward-line -1)
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil))
                    ((symbol-function 'codex-ide--set-thread-archived)
                     (lambda (&rest _) (setq requested t))))
            (codex-ide-agents-archive))
          (should-not requested)
          (should (eq (char-after (line-beginning-position)) ?A))
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                    ((symbol-function 'codex-ide--prepare-session-operations) #'ignore)
                    ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
                     (lambda (&rest _) 'query-session))
                    ((symbol-function 'codex-ide--set-thread-archived)
                     (lambda (&rest _) (error "archive rejected")))
                    ((symbol-function 'display-buffer)
                     (lambda (buffer &rest _) (setq shown buffer))))
            (codex-ide-agents-archive))
          (should (eq (char-after (line-beginning-position)) ?A))
          (should (buffer-live-p shown))
          (with-current-buffer shown
            (should (string-match-p "Archive failed: archive rejected"
                                    (buffer-string)))
            (should (string-match-p "Tip:" (buffer-string)))))
      (when (buffer-live-p shown)
        (kill-buffer shown)))))

(ert-deftest codex-ide-agents-batch-archive-reuses-session-and-keeps-failed-mark ()
  (let (shown)
    (unwind-protect
        (codex-ide-agents-test--with-selected-row
          (let ((second
                 (codex-ide-agents-test--thread
                  "second" "/tmp/project" "Archive two" "notLoaded" 10)))
            (puthash "second" second codex-ide-agents--threads-by-id)
            (setq tabulated-list-entries
                  (append tabulated-list-entries
                          (list (list (cons "second" "/tmp/project")
                                      (vector "Archive two")))))
            (tabulated-list-print t))
          (goto-char (point-min))
          (codex-ide-agents-mark-archive)
          (search-forward "Archive two")
          (beginning-of-line)
          (codex-ide-agents-mark-archive)
          (let ((query-count 0))
            (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                    ((symbol-function 'codex-ide--prepare-session-operations) #'ignore)
                    ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
                     (lambda (&rest _)
                       (setq query-count (1+ query-count))
                       'query-session))
                    ((symbol-function 'codex-ide--set-thread-archived)
                     (lambda (_session id _archive)
                       (when (equal id "second") (error "archive rejected"))))
                    ((symbol-function 'codex-ide-agents-refresh) #'ignore)
                    ((symbol-function 'display-buffer)
                     (lambda (buffer &rest _) (setq shown buffer))))
              (codex-ide-agents-execute-marks))
            (should (= query-count 1)))
          (goto-char (point-min))
          (should (eq (char-after (line-beginning-position)) ?\s))
          (forward-line 1)
          (should (eq (char-after (line-beginning-position)) ?A)))
      (when (buffer-live-p shown)
        (kill-buffer shown)))))

(ert-deftest codex-ide-agents-unmark-all-clears-generic-marks ()
  (codex-ide-agents-test--with-selected-row
    (codex-ide-agents-mark)
    (forward-line -1)
    (should (eq (char-after (line-beginning-position)) ?>))
    (codex-ide-agents-unmark-all)
    (should (eq (char-after (line-beginning-position)) ?\s))
    (should-not (codex-ide-agents--marked-threads))))

(ert-deftest codex-ide-agents-unmark-all-clears-deletion-marks ()
  (codex-ide-agents-test--with-selected-row
    (codex-ide-agents-mark-delete)
    (forward-line -1)
    (should (eq (char-after (line-beginning-position)) ?D))
    (codex-ide-agents-unmark-all)
    (should (eq (char-after (line-beginning-position)) ?\s))
    (should-not (codex-ide-agents--marked-threads))))

(ert-deftest codex-ide-agents-delete-current-confirms-and-refreshes ()
  (let (deleted refreshed prompt)
    (codex-ide-agents-test--with-selected-row
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (text) (setq prompt text) t))
                ((symbol-function 'codex-ide-delete-session-thread)
                 (lambda (thread-id skip-confirmation)
                   (setq deleted (cons thread-id skip-confirmation))))
                ((symbol-function 'codex-ide-agents-refresh)
                 (lambda (&rest _) (setq refreshed t))))
        (codex-ide-agents-delete)))
    (should (string-match-p "Delete me" prompt))
    (should (equal deleted '("thread-delete" . t)))
    (should refreshed)))

(ert-deftest codex-ide-agents-close-marked-confirms-and-refreshes ()
  (let (closed refreshed prompt)
    (codex-ide-agents-test--with-selected-row
      (cl-letf (((symbol-function 'codex-ide-agents--thread-session)
                 (lambda (&rest _) 'local-session))
                ((symbol-function 'codex-ide-agents--active-close-count)
                 (lambda (&rest _) 1))
                ((symbol-function 'yes-or-no-p)
                 (lambda (text) (setq prompt text) t))
                ((symbol-function 'codex-ide--close-session)
                 (lambda (session) (setq closed session)))
                ((symbol-function 'codex-ide-agents-refresh)
                 (lambda (&rest _) (setq refreshed t))))
        (codex-ide-agents-mark-close)
        (forward-line -1)
        (codex-ide-agents-close)))
    (should (eq closed 'local-session))
    (should refreshed)
    (should (string-match-p "Close local Codex session Delete me" prompt))
    (should (string-match-p "active session will be interrupted" prompt))))

(ert-deftest codex-ide-agents-close-marked-cancel-keeps-session ()
  (let (closed refreshed)
    (codex-ide-agents-test--with-selected-row
      (cl-letf (((symbol-function 'codex-ide-agents--thread-session)
                 (lambda (&rest _) 'local-session))
                ((symbol-function 'codex-ide-agents--active-close-count)
                 (lambda (&rest _) 0))
                ((symbol-function 'yes-or-no-p) (lambda (&rest _) nil))
                ((symbol-function 'codex-ide--close-session)
                 (lambda (&rest _) (setq closed t)))
                ((symbol-function 'codex-ide-agents-refresh)
                 (lambda (&rest _) (setq refreshed t))))
        (codex-ide-agents-mark-close)
        (forward-line -1)
        (codex-ide-agents-close)))
    (should-not closed)
    (should-not refreshed)))

(ert-deftest codex-ide-agents-capital-action-prefers-generic-marks ()
  (let ((first-thread
         (codex-ide-agents-test--thread
          "thread-first" "/tmp/first" "First" "notLoaded" 30))
        (second-thread
         (codex-ide-agents-test--thread
          "thread-second" "/tmp/second" "Second" "notLoaded" 20))
        (third-thread
         (codex-ide-agents-test--thread
          "thread-third" "/tmp/third" "Third" "notLoaded" 10))
        deleted refreshed prompt first-mark second-mark)
    (with-temp-buffer
      (codex-ide-agents-mode)
      (setq-local codex-ide-agents--threads-by-id
                  (make-hash-table :test #'equal))
      (puthash "thread-first" first-thread codex-ide-agents--threads-by-id)
      (puthash "thread-second" second-thread codex-ide-agents--threads-by-id)
      (puthash "thread-third" third-thread codex-ide-agents--threads-by-id)
      (setq tabulated-list-format [("Session" 15 t)]
            tabulated-list-padding 2
            tabulated-list-entries
            (list (list (cons "thread-first" "/tmp/first")
                        (vector "First"))
                  (list (cons "thread-second" "/tmp/second")
                        (vector "Second"))
                  (list (cons "thread-third" "/tmp/third")
                        (vector "Third"))))
      (tabulated-list-init-header)
      (tabulated-list-print)
      (goto-char (point-min))
      (search-forward "First")
      (beginning-of-line)
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (text) (setq prompt text) t))
                ((symbol-function 'codex-ide-delete-session-thread)
                 (lambda (thread-id skip-confirmation)
                   (push (cons thread-id skip-confirmation) deleted)))
                ((symbol-function 'codex-ide-agents-refresh)
                 (lambda (&rest _) (setq refreshed (1+ (or refreshed 0))))))
        (codex-ide-agents-mark)
        (search-forward "Second")
        (beginning-of-line)
        (codex-ide-agents-mark-archive)
        (search-forward "Third")
        (beginning-of-line)
        (codex-ide-agents-delete)
        (goto-char (point-min))
        (setq first-mark (char-after (line-beginning-position)))
        (forward-line 1)
        (setq second-mark (char-after (line-beginning-position)))))
    (should (equal deleted '(("thread-first" . t))))
    (should (= refreshed 1))
    (should (string-match-p "Permanently delete Codex session First" prompt))
    (should (eq first-mark ?\s))
    (should (eq second-mark ?A))))

(ert-deftest codex-ide-agents-x-dispatches-each-special-mark ()
  (let ((delete-thread
         (codex-ide-agents-test--thread
          "delete" "/tmp/delete" "Delete" "notLoaded" 30))
        (archive-thread
         (codex-ide-agents-test--thread
          "archive" "/tmp/archive" "Archive" "notLoaded" 20))
        deleted archived prompt refreshed)
    (with-temp-buffer
      (codex-ide-agents-mode)
      (setq-local codex-ide-agents--query-directory "/tmp/query/"
                  codex-ide-agents--threads-by-id
                  (make-hash-table :test #'equal))
      (puthash "delete" delete-thread codex-ide-agents--threads-by-id)
      (puthash "archive" archive-thread codex-ide-agents--threads-by-id)
      (setq tabulated-list-format [("Session" 15 t)]
            tabulated-list-padding 2
            tabulated-list-entries
            (list (list (cons "delete" "/tmp/delete") (vector "Delete"))
                  (list (cons "archive" "/tmp/archive") (vector "Archive"))))
      (tabulated-list-init-header)
      (tabulated-list-print)
      (goto-char (point-min))
      (codex-ide-agents-mark-delete)
      (search-forward "Archive")
      (beginning-of-line)
      (codex-ide-agents-mark-archive)
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (text) (setq prompt text) t))
                ((symbol-function 'codex-ide-delete-session-thread)
                 (lambda (thread-id skip-confirmation)
                   (setq deleted (cons thread-id skip-confirmation))))
                ((symbol-function 'codex-ide--prepare-session-operations) #'ignore)
                ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
                 (lambda (&rest _) 'query-session))
                ((symbol-function 'codex-ide--set-thread-archived)
                 (lambda (session thread-id value)
                   (setq archived (list session thread-id value))))
                ((symbol-function 'codex-ide-agents-refresh)
                 (lambda (&rest _) (setq refreshed t))))
        (codex-ide-agents-execute-marks)))
    (should (equal deleted '("delete" . t)))
    (should (equal archived '(query-session "archive" t)))
    (should refreshed)
    (should (string-match-p "permanently delete 1" prompt))
    (should (string-match-p "archive 1" prompt))))

(ert-deftest codex-ide-agents-x-ignores-generic-marks-in-mixed-batch ()
  (let ((delete-thread
         (codex-ide-agents-test--thread
          "delete" "/tmp/delete" "Delete" "notLoaded" 30))
        (generic-thread
         (codex-ide-agents-test--thread
          "generic" "/tmp/generic" "Generic" "notLoaded" 20))
        deleted generic-mark)
    (with-temp-buffer
      (codex-ide-agents-mode)
      (setq-local codex-ide-agents--threads-by-id
                  (make-hash-table :test #'equal))
      (puthash "delete" delete-thread codex-ide-agents--threads-by-id)
      (puthash "generic" generic-thread codex-ide-agents--threads-by-id)
      (setq tabulated-list-format [("Session" 15 t)]
            tabulated-list-padding 2
            tabulated-list-entries
            (list (list (cons "delete" "/tmp/delete") (vector "Delete"))
                  (list (cons "generic" "/tmp/generic") (vector "Generic"))))
      (tabulated-list-init-header)
      (tabulated-list-print)
      (goto-char (point-min))
      (codex-ide-agents-mark-delete)
      (search-forward "Generic")
      (beginning-of-line)
      (codex-ide-agents-mark)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                ((symbol-function 'codex-ide-delete-session-thread)
                 (lambda (thread-id skip-confirmation)
                   (push (cons thread-id skip-confirmation) deleted)))
                ((symbol-function 'codex-ide-agents-refresh) #'ignore))
        (codex-ide-agents-execute-marks))
      (goto-char (point-min))
      (forward-line 1)
      (setq generic-mark (char-after (line-beginning-position))))
    (should (equal deleted '(("delete" . t))))
    (should (eq generic-mark ?>))))

(ert-deftest codex-ide-agents-close-failure-retains-mark-and-shows-error ()
  (let (refreshed shown)
    (unwind-protect
        (progn
          (codex-ide-agents-test--with-selected-row
            (cl-letf (((symbol-function 'codex-ide-agents--thread-session)
                       (lambda (&rest _) 'local-session))
                      ((symbol-function 'codex-ide-agents--active-close-count)
                       (lambda (&rest _) 0))
                      ((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                      ((symbol-function 'codex-ide--close-session)
                       (lambda (&rest _) (error "close rejected")))
                      ((symbol-function 'codex-ide-agents-refresh)
                       (lambda (&rest _) (setq refreshed t)))
                      ((symbol-function 'display-buffer)
                       (lambda (buffer &rest _) (setq shown buffer))))
              (codex-ide-agents-mark-close)
              (forward-line -1)
              (codex-ide-agents-close)
              (should (eq (char-after (line-beginning-position)) ?K))))
          (should-not refreshed)
          (should (buffer-live-p shown))
          (with-current-buffer shown
            (should (string-match-p "Close failed: close rejected"
                                    (buffer-string)))))
      (when (buffer-live-p shown)
        (kill-buffer shown)))))

(ert-deftest codex-ide-agents-delete-current-requires-no-mark-and-confirms ()
  (let (deleted prompt)
    (codex-ide-agents-test--with-selected-row
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (text) (setq prompt text) t))
                ((symbol-function 'codex-ide-delete-session-thread)
                 (lambda (thread-id skip-confirmation)
                   (setq deleted (cons thread-id skip-confirmation))))
                ((symbol-function 'codex-ide-agents-refresh) #'ignore))
        (codex-ide-agents-delete)))
    (should (string-match-p "Delete me" prompt))
    (should (equal deleted '("thread-delete" . t)))))

(ert-deftest codex-ide-agents-delete-cancel-keeps-session ()
  (let (deleted refreshed)
    (codex-ide-agents-test--with-selected-row
      (codex-ide-agents-mark-delete)
      (forward-line -1)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil))
                ((symbol-function 'codex-ide-delete-session-thread)
                 (lambda (&rest _) (setq deleted t)))
                ((symbol-function 'codex-ide-agents-refresh)
                 (lambda (&rest _) (setq refreshed t))))
        (codex-ide-agents-delete)))
    (should-not deleted)
    (should-not refreshed)))

(ert-deftest codex-ide-agents-delete-failure-shows-error-and-tip ()
  (let (refreshed shown)
    (unwind-protect
        (progn
          (codex-ide-agents-test--with-selected-row
            (codex-ide-agents-mark-delete)
            (forward-line -1)
            (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                      ((symbol-function 'codex-ide-delete-session-thread)
                       (lambda (&rest _) (error "rollout missing")))
                      ((symbol-function 'codex-ide-agents-refresh)
                       (lambda (&rest _) (setq refreshed t)))
                      ((symbol-function 'display-buffer)
                       (lambda (buffer &rest _) (setq shown buffer))))
              (codex-ide-agents-delete)))
          (should-not refreshed)
          (should (buffer-live-p shown))
          (with-current-buffer shown
            (should (derived-mode-p 'special-mode))
            (should (string-match-p "thread-delete" (buffer-string)))
            (should (string-match-p "rollout missing" (buffer-string)))
            (should (string-match-p "Tip:" (buffer-string)))))
      (when (buffer-live-p shown)
        (kill-buffer shown)))))

(ert-deftest codex-ide-agents-detail-inspects-row-thread ()
  (let ((threads-by-id (make-hash-table :test #'equal))
        (query-directory "/tmp/query/")
        (thread (codex-ide-agents-test--thread
                 "thread-detail" "/tmp/project" "Inspect me" "notLoaded" 20))
        inspected)
    (puthash "thread-detail" thread threads-by-id)
    (with-temp-buffer
      (codex-ide-agents-mode)
      (setq-local codex-ide-agents--threads-by-id
                  threads-by-id
                  codex-ide-agents--query-directory
                  query-directory)
      (setq tabulated-list-format [("Session" 15 t)]
            tabulated-list-entries
            (list (list (cons "thread-detail" "/tmp/project")
                        (vector "Inspect me"))))
      (tabulated-list-init-header)
      (tabulated-list-print)
      (goto-char (point-min))
      (search-forward "Inspect me")
      (beginning-of-line)
      (cl-letf (((symbol-function 'codex-ide-agent-detail-show)
                 (lambda (selected directory)
                   (setq inspected (list selected directory)))))
        (codex-ide-agents-detail)))
    (should (equal inspected (list thread "/tmp/query/")))))

(ert-deftest codex-ide-agents-uses-width-stable-truncation-ellipsis ()
  (with-temp-buffer
    (codex-ide-agents-mode)
    (should (equal truncate-string-ellipsis "..."))
    (let ((truncated
           (truncate-string-to-width (make-string 60 ?x) 15 nil nil t t)))
      (should (equal (get-text-property (1- (length truncated))
                                        'display
                                        truncated)
                     "...")))))

(ert-deftest codex-ide-agents-sorts-updated-by-raw-timestamp ()
  (let ((codex-ide-agents--threads-by-id (make-hash-table :test #'equal))
        (older (codex-ide-agents-test--thread
                "older" "/tmp/older" "Older" "notLoaded" 10))
        (newer (codex-ide-agents-test--thread
                "newer" "/tmp/newer" "Newer" "notLoaded" 20)))
    (puthash "older" older codex-ide-agents--threads-by-id)
    (puthash "newer" newer codex-ide-agents--threads-by-id)
    (let ((older-entry (codex-ide-agents--entry older))
          (newer-entry (codex-ide-agents--entry newer)))
      (should (codex-ide-agents--updated-less-p older-entry newer-entry))
      (should-not (codex-ide-agents--updated-less-p newer-entry older-entry)))))

(ert-deftest codex-ide-agents-refresh-preserves-selection-sort-and-marks ()
  (with-temp-buffer
    (let ((codex-ide-agents-auto-refresh-interval nil))
      (codex-ide-agents-mode))
    (setq-local codex-ide-agents--query-directory "/tmp/query/")
    (let ((entries
           (list (list (cons "thread-a" "/tmp/a") (vector "Alpha"))
                 (list (cons "thread-b" "/tmp/b") (vector "Beta")))))
      (setq tabulated-list-format [("Session" 15 t)]
            tabulated-list-padding 2
            tabulated-list-sort-key '("Session" . nil)
            tabulated-list-entries entries)
      (tabulated-list-init-header)
      (tabulated-list-print)
      (goto-char (point-min))
      (search-forward "Alpha")
      (beginning-of-line)
      (tabulated-list-put-tag "D")
      (search-forward "Beta")
      (beginning-of-line)
      (setq tabulated-list-entries (lambda () (reverse entries)))
      (codex-ide-agents-refresh)
      (should (equal (car-safe (tabulated-list-get-id)) "thread-b"))
      (should (equal tabulated-list-sort-key '("Session" . nil)))
      (goto-char (point-min))
      (search-forward "Alpha")
      (beginning-of-line)
      (should (eq (char-after (line-beginning-position)) ?D)))))

(ert-deftest codex-ide-agents-refresh-keeps-line-when-selected-row-disappears ()
  (with-temp-buffer
    (let ((codex-ide-agents-auto-refresh-interval nil))
      (codex-ide-agents-mode))
    (setq-local codex-ide-agents--query-directory "/tmp/query/")
    (let ((entries
           (list (list (cons "thread-a" "/tmp/a") (vector "Alpha"))
                 (list (cons "thread-b" "/tmp/b") (vector "Beta"))
                 (list (cons "thread-c" "/tmp/c") (vector "Gamma")))))
      (setq tabulated-list-format [("Session" 15 nil)]
            tabulated-list-padding 2
            tabulated-list-entries entries)
      (tabulated-list-init-header)
      (tabulated-list-print)
      (goto-char (point-min))
      (search-forward "Beta")
      (beginning-of-line)
      (let ((line (line-number-at-pos)))
        (setq tabulated-list-entries
              (list (nth 0 entries)
                    (nth 2 entries)
                    (list (cons "thread-d" "/tmp/d") (vector "Delta"))))
        (codex-ide-agents-refresh)
        (should (= (line-number-at-pos) line))))))

(ert-deftest codex-ide-agents-refresh-preserves-nonselected-window-point ()
  (let ((agents-buffer (generate-new-buffer " *codex-agents-point-test*")))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (let* ((other-window (selected-window))
                 (agents-window (split-window-below))
                 (entries
                  (cl-loop for index from 1 to 12
                           collect
                           (list (cons (format "thread-%d" index)
                                       (format "/tmp/%d" index))
                                 (vector (format "Session %d" index))))))
            (set-window-buffer agents-window agents-buffer)
            (with-current-buffer agents-buffer
              (let ((codex-ide-agents-auto-refresh-interval nil))
                (codex-ide-agents-mode))
              (setq-local codex-ide-agents--query-directory "/tmp/query/")
              (setq tabulated-list-format [("Session" 15 nil)]
                    tabulated-list-padding 2
                    tabulated-list-entries entries)
              (tabulated-list-init-header)
              (tabulated-list-print)
              (goto-char (point-min))
              (search-forward "Session 8")
              (beginning-of-line)
              (set-window-point agents-window (point)))
            ;; Reproduce a background refresh while another window is
            ;; selected and the buffer's own point is unrelated.
            (select-window other-window)
            (with-current-buffer agents-buffer
              (goto-char (point-min))
              (codex-ide-agents-refresh)
              (goto-char (window-point agents-window))
              (should (equal (car-safe (tabulated-list-get-id))
                             "thread-8")))))
      (when (buffer-live-p agents-buffer)
        (kill-buffer agents-buffer)))))

(ert-deftest codex-ide-agents-session-events-coalesce-refreshes ()
  (with-temp-buffer
    (let ((codex-ide-agents-auto-refresh-interval nil))
      (codex-ide-agents-mode))
    (setq-local codex-ide-agents--query-directory "/tmp/query/")
    (let (scheduled)
      (cl-letf (((symbol-function 'codex-ide-agents--visible-p)
                 (lambda () t))
                ((symbol-function 'run-with-idle-timer)
                 (lambda (&rest _)
                   (setq scheduled (1+ (or scheduled 0)))
                   'agents-refresh-timer))
                ((symbol-function 'timerp)
                 (lambda (value) (eq value 'agents-refresh-timer))))
        (codex-ide-agents--handle-session-event 'status-changed nil nil)
        (codex-ide-agents--handle-session-event 'turn-started nil nil)
        (codex-ide-agents--handle-session-event 'thread-name-updated nil nil)
        (codex-ide-agents--handle-session-event 'unrelated nil nil))
      (should (= scheduled 1)))))

(ert-deftest codex-ide-agents-poll-schedules-only-while-visible-and-safe ()
  (with-temp-buffer
    (let ((codex-ide-agents-auto-refresh-interval nil))
      (codex-ide-agents-mode))
    (setq-local codex-ide-agents--query-directory "/tmp/query/")
    (let (visible scheduled)
      (cl-letf (((symbol-function 'codex-ide-agents--visible-p)
                 (lambda () visible))
                ((symbol-function 'codex-ide-agents--schedule-refresh)
                 (lambda () (setq scheduled (1+ (or scheduled 0))))))
        (codex-ide-agents--poll (current-buffer))
        (should-not scheduled)
        (setq visible t
              codex-ide-agents--interaction-active t)
        (codex-ide-agents--poll (current-buffer))
        (should-not scheduled)
        (setq codex-ide-agents--interaction-active nil)
        (codex-ide-agents--poll (current-buffer)))
      (should (= scheduled 1)))))

(ert-deftest codex-ide-agents-background-failure-retains-list-and-warns ()
  (with-temp-buffer
    (let ((codex-ide-agents-auto-refresh-interval nil))
      (codex-ide-agents-mode))
    (let ((inhibit-read-only t))
      (insert "last good agents list"))
    (let ((before (buffer-string)) displayed)
      (cl-letf (((symbol-function 'codex-ide-agents--refresh-list)
                 (lambda () (error "daemon unavailable")))
                ((symbol-function 'display-buffer)
                 (lambda (&rest _) (setq displayed t))))
        (codex-ide-agents--background-refresh))
      (should (equal (buffer-string) before))
      (should-not displayed)
      (should (equal codex-ide-agents--last-refresh-error
                     "daemon unavailable"))
      (should (string-match-p
               "refresh failed"
               (substring-no-properties
                (codex-ide-agents--mode-line-refresh-status)))))))

(ert-deftest codex-ide-agents-auto-refresh-cleans-up-timers-and-hook ()
  (let ((buffer (generate-new-buffer " *codex-agents-auto-refresh-test*"))
        listener poll-timer cancelled
        (original-cancel-timer (symbol-function 'cancel-timer)))
    (unwind-protect
        (progn
          (with-current-buffer buffer
            (let ((codex-ide-agents-auto-refresh-interval 60))
              (codex-ide-agents-mode))
            (setq listener codex-ide-agents--event-listener
                  poll-timer codex-ide-agents--poll-timer))
          (cl-letf (((symbol-function 'cancel-timer)
                     (lambda (timer)
                       (push timer cancelled)
                       (funcall original-cancel-timer timer))))
            (kill-buffer buffer))
          (should (memq poll-timer cancelled))
          (should-not (memq listener codex-ide-session-event-hook)))
      (when (buffer-live-p buffer)
        (kill-buffer buffer)))))

(ert-deftest codex-ide-agents-disabled-polling-keeps-event-refresh ()
  (with-temp-buffer
    (let ((codex-ide-agents-auto-refresh-interval nil))
      (codex-ide-agents-mode))
    (should-not codex-ide-agents--poll-timer)
    (should (memq codex-ide-agents--event-listener
                  codex-ide-session-event-hook))))

(ert-deftest codex-ide-agents-toggle-auto-refresh-controls-all-background-updates ()
  (with-temp-buffer
    (let ((codex-ide-agents-auto-refresh-interval 60))
      (codex-ide-agents-mode))
    (should codex-ide-agents--auto-refresh-enabled)
    (should (timerp codex-ide-agents--poll-timer))
    (should codex-ide-agents--event-listener)
    (codex-ide-agents-toggle-auto-refresh)
    (should-not codex-ide-agents--auto-refresh-enabled)
    (should-not codex-ide-agents--poll-timer)
    (should-not codex-ide-agents--refresh-timer)
    (should-not codex-ide-agents--event-listener)
    (should (string-match-p
             "auto refresh off"
             (substring-no-properties
              (codex-ide-agents--mode-line-refresh-status))))
    (codex-ide-agents-toggle-auto-refresh)
    (should codex-ide-agents--auto-refresh-enabled)
    (should (timerp codex-ide-agents--poll-timer))
    (should codex-ide-agents--event-listener)))

(provide 'codex-ide-agents-tests)

;;; codex-ide-agents-tests.el ends here
