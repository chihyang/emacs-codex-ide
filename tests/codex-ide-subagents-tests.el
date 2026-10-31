;;; codex-ide-subagents-tests.el --- Tests for Codex subagent switching -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for `codex-ide-subagents'.

;;; Code:

(require 'ert)
(require 'codex-ide-subagents)

(defun codex-ide-subagents-test--thread
    (id &optional parent-id nickname title status)
  "Build test thread ID with PARENT-ID, NICKNAME, TITLE, and STATUS."
  `((id . ,id)
    (parentThreadId . ,parent-id)
    (agentNickname . ,nickname)
    (name . ,title)
    (cwd . "/tmp/project/")
    (status . ((type . ,(or status "notLoaded"))))))

(ert-deftest codex-ide-subagents-root-thread-climbs-parent-chain ()
  (let* ((root (codex-ide-subagents-test--thread "root"))
         (parent (codex-ide-subagents-test--thread "parent" "root"))
         (child (codex-ide-subagents-test--thread "child" "parent"))
         (threads `(("root" . ,root) ("parent" . ,parent)))
         reads)
    (cl-letf (((symbol-function 'codex-ide-subagents--read-thread)
               (lambda (_session thread-id)
                 (push thread-id reads)
                 (cdr (assoc thread-id threads)))))
      (should (eq (codex-ide-subagents--root-thread 'session child) root))
      (should (equal (nreverse reads) '("parent" "root"))))))

(ert-deftest codex-ide-subagents-thread-tree-includes-nested-descendants ()
  (let* ((root (codex-ide-subagents-test--thread "root"))
         (child-a (codex-ide-subagents-test--thread "child-a" "root"))
         (grandchild
          (codex-ide-subagents-test--thread "grandchild" "child-a"))
         (child-b (codex-ide-subagents-test--thread "child-b" "root"))
         (children `(("root" . (,child-a ,child-b))
                     ("child-a" . (,grandchild)))))
    (cl-letf (((symbol-function 'codex-ide--list-child-threads)
               (lambda (_session thread-id &rest _)
                 (cdr (assoc thread-id children)))))
      (let ((tree (codex-ide-subagents--thread-tree 'session root)))
        (should (equal (mapcar (lambda (thread) (alist-get 'id thread)) tree)
                       '("root" "child-a" "grandchild" "child-b")))
        (should
         (equal
          (mapcar (lambda (thread)
                    (alist-get codex-ide-subagents--depth-key thread))
                  tree)
          '(0 1 2 1)))))))

(ert-deftest codex-ide-subagents-current-selection-does-not-open-buffer ()
  (with-temp-buffer
    (let* ((current
            (codex-ide-subagents-test--thread
             "current" nil nil "Main task" "idle"))
           (session
            (make-codex-ide-session
             :thread-id "current"
             :directory "/tmp/project/"))
           opened)
      (setq-local codex-ide--session session)
      (cl-letf (((symbol-function 'codex-ide-subagents--read-thread)
                 (lambda (&rest _) current))
                ((symbol-function 'codex-ide-subagents--root-thread)
                 (lambda (_session thread) thread))
                ((symbol-function 'codex-ide-subagents--thread-tree)
                 (lambda (_session root) (list root)))
                ((symbol-function 'codex-ide-subagents--pick)
                 (lambda (threads current-thread-id)
                   (should (equal current-thread-id "current"))
                   (car threads)))
                ((symbol-function 'codex-ide--show-or-resume-thread)
                 (lambda (&rest args) (setq opened args))))
        (codex-ide-subagents)
        (should-not opened)))))

(ert-deftest codex-ide-subagents-requires-current-thread ()
  (with-temp-buffer
    (setq-local codex-ide--session
                (make-codex-ide-session :directory "/tmp/project/"))
    (should-error (codex-ide-subagents) :type 'user-error)))

(ert-deftest codex-ide-subagents-selected-child-opens-session-buffer ()
  (with-temp-buffer
    (let* ((current
            (codex-ide-subagents-test--thread "current" nil nil "Main task"))
           (child
            (codex-ide-subagents-test--thread
             "child" "current" "worker" "Review task"))
           (session
            (make-codex-ide-session
             :thread-id "current"
             :directory "/tmp/project/"))
           opened)
      (setq-local codex-ide--session session)
      (cl-letf (((symbol-function 'codex-ide-subagents--read-thread)
                 (lambda (&rest _) current))
                ((symbol-function 'codex-ide-subagents--root-thread)
                 (lambda (_session thread) thread))
                ((symbol-function 'codex-ide-subagents--thread-tree)
                 (lambda (&rest _) (list current child)))
                ((symbol-function 'codex-ide-subagents--pick)
                 (lambda (&rest _) child))
                ((symbol-function 'codex-ide--show-or-resume-thread)
                 (lambda (thread-id directory)
                   (setq opened (cons thread-id directory)))))
        (codex-ide-subagents)
        (should (equal opened '("child" . "/tmp/project/")))))))

(ert-deftest codex-ide-subagents-picker-marks-current-and-shows-status ()
  (let* ((current
          (codex-ide-subagents-test--thread
           "current" nil nil "Main task" "idle"))
         (child
          (codex-ide-subagents-test--thread
           "child" "current" "worker" "Review task" "running"))
         (threads
          (list (codex-ide-subagents--thread-with-depth current 0)
                (codex-ide-subagents--thread-with-depth child 1)))
         affixation)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _)
                 (setq affixation
                       (funcall
                        (plist-get completion-extra-properties
                                   :affixation-function)
                        (mapcar #'car collection)))
                 (caar collection))))
      (should (equal (alist-get 'id
                                (codex-ide-subagents--pick threads "current"))
                     "current"))
      (should (equal (mapcar #'cadr affixation) '("* " "    ")))
      (should (string-match-p "idle, current" (nth 2 (car affixation))))
      (should (string-match-p "running" (nth 2 (cadr affixation)))))))

(provide 'codex-ide-subagents-tests)

;;; codex-ide-subagents-tests.el ends here
