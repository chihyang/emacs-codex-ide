;;; codex-ide-agent-detail-tests.el --- Tests for Codex agent detail -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for the global agent detail view and relationship navigation.

;;; Code:

(require 'ert)
(require 'codex-ide-agent-detail)
(require 'codex-ide-test-fixtures)

(defun codex-ide-agent-detail-test--thread
    (id title &optional parent-id role)
  "Build a test thread with ID, TITLE, PARENT-ID, and ROLE."
  `((id . ,id)
    (sessionId . "session-tree")
    (parentThreadId . ,parent-id)
    (agentNickname . ,(and role (concat role "-agent")))
    (agentRole . ,role)
    (cwd . "/tmp/project")
    (name . ,title)
    (preview . ,(concat title " preview"))
    (model . "gpt-test")
    (reasoningEffort . "high")
    (source . ,(if parent-id '((subAgent . "review")) "appServer"))
    (status . ((type . "notLoaded")))
    (createdAt . 10)
    (updatedAt . 20)))

(ert-deftest codex-ide-agent-detail-renders-overview-and-relationships ()
  (let* ((parent (codex-ide-agent-detail-test--thread
                  "parent" "Parent task"))
         (current (codex-ide-agent-detail-test--thread
                   "current" "Current task" "parent" "worker"))
         (child (codex-ide-agent-detail-test--thread
                 "child" "Child task" "current" "explorer"))
         (threads `(("parent" . ,parent)
                    ("current" . ,current)))
         (visited nil))
    (cl-letf (((symbol-function 'codex-ide--prepare-session-operations) #'ignore)
              ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
               (lambda (directory)
                 (should (equal directory "/tmp/query/"))
                 'query-session))
              ((symbol-function 'codex-ide--read-thread)
               (lambda (session thread-id &optional _include-turns)
                 (should (eq session 'query-session))
                 `((thread . ,(cdr (assoc thread-id threads))))))
              ((symbol-function 'codex-ide--list-child-threads)
               (lambda (session thread-id &rest _)
                 (should (eq session 'query-session))
                 (if (equal thread-id "current") (list child) nil)))
              ((symbol-function 'codex-ide--list-fork-threads)
               (lambda (&rest _) nil))
              ((symbol-function 'codex-ide--format-thread-updated-at)
               (lambda (value) (format "time-%s" value)))
              ((symbol-function 'pop-to-buffer)
               (lambda (buffer &rest _)
                 (setq visited buffer))))
      (codex-ide-agent-detail-show current "/tmp/query/")
      (should (buffer-live-p visited))
      (with-current-buffer visited
        (should (derived-mode-p 'codex-ide-agent-detail-mode))
        (should (string-match-p "Current task" (buffer-string)))
        (should (string-match-p "Thread ID: +current" (buffer-string)))
        (should (string-match-p "Session ID: +session-tree" (buffer-string)))
        (should (string-match-p "Role: +worker" (buffer-string)))
        (should (string-match-p "Model: +gpt-test" (buffer-string)))
        (should (string-match-p "Parent: +Parent task" (buffer-string)))
        (should (string-match-p "Child task  explorer" (buffer-string)))
        ;; Like the log's detail page: foldable sections under the title.
        (should (eq (key-binding (kbd "TAB"))
                    #'codex-ide-section-toggle-at-point))
        (should (equal (mapcar #'codex-ide-section-value
                               codex-ide-section--root-sections)
                       '(nil "Overview" "Relationships" "Preview")))
        (goto-char (point-min))
        (search-forward "Overview")
        ;; RET on a heading folds it, as on an ibuffer group.
        (should (eq (key-binding (kbd "RET"))
                    #'codex-ide-section-visit-or-toggle))
        (let ((section (codex-ide-section-at-point)))
          (codex-ide-section-visit-or-toggle)
          (should (codex-ide-section-hidden section))
          (codex-ide-section-visit-or-toggle)
          (should-not (codex-ide-section-hidden section))
          (codex-ide-section-toggle-at-point)
          (should (codex-ide-section-hidden section))
          (should (invisible-p (codex-ide-section-body-start section)))
          ;; S-TAB folds every section, then unfolds them all.
          (should (eq (key-binding (kbd "<backtab>"))
                      #'codex-ide-section-toggle-all))
          (codex-ide-section-toggle-all)
          (should (seq-every-p #'codex-ide-section-hidden
                               codex-ide-section--root-sections))
          (codex-ide-section-toggle-all)
          (should-not (seq-some #'codex-ide-section-hidden
                                codex-ide-section--root-sections)))))))

(ert-deftest codex-ide-agent-detail-child-button-navigates-in-place ()
  (let* ((root (codex-ide-agent-detail-test--thread "root" "Root task"))
         (child (codex-ide-agent-detail-test--thread
                 "child" "Child task" "root" "worker"))
         (threads `(("root" . ,root) ("child" . ,child))))
    (with-temp-buffer
      (codex-ide-agent-detail-mode)
      (setq-local codex-ide-agent-detail--query-directory "/tmp/query/"
                  codex-ide-agent-detail--thread-id "root")
      (cl-letf (((symbol-function 'codex-ide--prepare-session-operations) #'ignore)
                ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
                 (lambda (&rest _) 'query-session))
                ((symbol-function 'codex-ide--read-thread)
                 (lambda (_session thread-id &optional _include-turns)
                   `((thread . ,(cdr (assoc thread-id threads))))))
                ((symbol-function 'codex-ide--list-child-threads)
                 (lambda (_session thread-id &rest _)
                   (if (equal thread-id "root") (list child) nil)))
                ((symbol-function 'codex-ide--list-fork-threads)
                 (lambda (&rest _) nil)))
        (codex-ide-agent-detail-refresh)
        (goto-char (point-min))
        (search-forward "Child task")
        (backward-char 1)
        (push-button (point))
        (should (equal codex-ide-agent-detail--thread-id "child"))
        (should (string-match-p "Child task" (buffer-string)))
        (should (string-match-p "Parent: +Root task" (buffer-string)))))))

(ert-deftest codex-ide-agent-detail-lists-fork-relationships ()
  ;; A fork is not a subagent: it has no parent, but a source.
  (let* ((source (codex-ide-agent-detail-test--thread "source" "Source task"))
         (current (append '((forkedFromId . "source"))
                          (codex-ide-agent-detail-test--thread
                           "current" "Current task")))
         (here (append '((forkedFromId . "current"))
                       (codex-ide-agent-detail-test--thread
                        "here" "Fork here")))
         ;; A fork made with /cd runs in another directory.
         (elsewhere (append '((forkedFromId . "current")
                              (cwd . "/tmp/other"))
                            (codex-ide-agent-detail-test--thread
                             "elsewhere" "Fork elsewhere")))
         (threads `(("source" . ,source) ("current" . ,current)
                    ("here" . ,here) ("elsewhere" . ,elsewhere))))
    (with-temp-buffer
      (codex-ide-agent-detail-mode)
      (setq-local codex-ide-agent-detail--query-directory "/tmp/query/"
                  codex-ide-agent-detail--thread-id "current")
      (cl-letf (((symbol-function 'codex-ide--prepare-session-operations) #'ignore)
                ((symbol-function 'codex-ide--ensure-query-session-for-thread-selection)
                 (lambda (&rest _) 'query-session))
                ((symbol-function 'codex-ide--read-thread)
                 (lambda (_session thread-id &optional _include-turns)
                   `((thread . ,(cdr (assoc thread-id threads))))))
                ((symbol-function 'codex-ide--list-child-threads)
                 (lambda (&rest _) nil))
                ((symbol-function 'codex-ide--list-fork-threads)
                 (lambda (_session thread-id)
                   (if (equal thread-id "current") (list here elsewhere) nil))))
        (codex-ide-agent-detail-refresh)
        (let ((text (buffer-string)))
          (should (string-match-p "Parent: +None" text))
          (should (string-match-p "Forked From: +Source task" text))
          (should (string-match-p "Fork here  Stored" text))
          (should (string-match-p "Fork elsewhere  /tmp/other  Stored" text)))
        ;; Each fork opens its own detail in place.
        (goto-char (point-min))
        (search-forward "Fork elsewhere")
        (backward-char 1)
        (push-button (point))
        (should (equal codex-ide-agent-detail--thread-id "elsewhere"))
        (should (string-match-p "Forked From: +Current task" (buffer-string)))
        (goto-char (point-min))
        (search-forward "Current task")
        (backward-char 1)
        (push-button (point))
        (should (equal codex-ide-agent-detail--thread-id "current"))))))

(ert-deftest codex-ide-agent-detail-open-session-resumes-current-thread ()
  (let ((thread (codex-ide-agent-detail-test--thread "open-me" "Open task"))
        opened)
    (with-temp-buffer
      (codex-ide-agent-detail-mode)
      (setq-local codex-ide-agent-detail--thread thread)
      (cl-letf (((symbol-function 'codex-ide--prepare-session-operations) #'ignore)
                ((symbol-function 'codex-ide--show-or-resume-thread)
                 (lambda (thread-id directory)
                   (setq opened (cons thread-id directory)))))
        (codex-ide-agent-detail-open-session))
    (should (equal opened '("open-me" . "/tmp/project"))))))

(ert-deftest codex-ide-agent-detail-opens-session-log ()
  (let ((thread (codex-ide-agent-detail-test--thread "log-me" "Log task"))
        opened)
    (with-temp-buffer
      (codex-ide-agent-detail-mode)
      (setq-local codex-ide-agent-detail--thread thread)
      (cl-letf (((symbol-function 'codex-ide-session-log-open)
                 (lambda (thread-id directory)
                   (push (cons thread-id directory) opened))))
        ;; As in the agents list, l opens the log ...
        (should (eq (key-binding (kbd "l"))
                    #'codex-ide-agent-detail-session-log))
        (codex-ide-agent-detail-session-log)
        ;; ... and so does the button next to "Open session".
        (codex-ide-agent-detail--render)
        (goto-char (point-min))
        (search-forward "Open log")
        (push-button (match-beginning 0))))
    (should (equal opened '(("log-me" . "/tmp/project")
                            ("log-me" . "/tmp/project"))))))

(ert-deftest codex-ide-agent-detail-title-is-complete-with-line-breaks ()
  ;; The whole title is shown, its lines as real lines rather than "↵".
  (should (equal (codex-ide-agent-detail--title
                  '((preview . "Fix the race\n\nIt fails on reload.\n")))
                 "Fix the race\nIt fails on reload."))
  ;; Links to related threads keep it complete on one line.
  (should (equal (codex-ide-agent-detail--one-line-title
                  '((preview . "Fix the race\nIt fails on reload.")))
                 "Fix the race It fails on reload."))
  (should (equal (codex-ide-agent-detail--title '((preview . "\n  \n")))
                 "Untitled"))
  (with-temp-buffer
    (codex-ide-agent-detail-mode)
    ;; Without a name, the heading is the whole first prompt, without the
    ;; Emacs context sent ahead of it, and there is no Preview to repeat it.
    (setq-local codex-ide-agent-detail--thread
                `((id . "t") (cwd . "/tmp/project")
                  (preview . ,(concat "[Emacs session context]\nBe brief.\n"
                                      "[/Emacs session context]\n\n"
                                      "Fix the race\nIt fails on reload."))))
    (codex-ide-agent-detail--render)
    (should (string-prefix-p "Fix the race\nIt fails on reload.\n"
                             (buffer-string)))
    ;; Folded, the title is its first line followed by "…".
    (goto-char (point-min))
    (let ((header (codex-ide-section-at-point)))
      (codex-ide-section-toggle-at-point)
      (should (invisible-p (save-excursion (forward-line 1) (point))))
      (should (equal (overlay-get (codex-ide-section-ellipsis-overlay header)
                                  'before-string)
                     " …"))
      (should (= (overlay-start (codex-ide-section-ellipsis-overlay header))
                 (line-end-position)))
      (codex-ide-section-toggle-at-point)
      (should-not (codex-ide-section-ellipsis-overlay header)))
    (should-not (string-match-p "↵\\|Be brief\\|^Preview$" (buffer-string)))
    ;; A named session shows its prompt under Preview.
    (setf (alist-get 'name codex-ide-agent-detail--thread) "Race fix")
    (codex-ide-agent-detail--render)
    (should (string-prefix-p "Race fix\n" (buffer-string)))
    (should (string-match-p "^Preview\nFix the race\nIt fails on reload\\.$"
                            (buffer-string)))))

(provide 'codex-ide-agent-detail-tests)

;;; codex-ide-agent-detail-tests.el ends here
