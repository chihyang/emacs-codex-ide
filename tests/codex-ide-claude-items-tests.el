;;; codex-ide-claude-items-tests.el --- Tests for Claude's tools as items -*- lexical-binding: t; -*-

;;; Commentary:

;; Claude's tool calls and results as items of codex-ide's model.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'codex-ide-claude-items)

(defun codex-ide-claude-items-tests--start (tool input)
  "Return the item started by calling TOOL with INPUT."
  (codex-ide-claude-items-start
   `((type . "tool_use") (id . "t1") (name . ,tool) (input . ,input))))

(defun codex-ide-claude-items-tests--change (item)
  "Return ITEM's only file change as (KIND PATH DIFF)."
  (let ((changes (alist-get 'changes item)))
    (should (= (length changes) 1))
    (let ((change (car changes)))
      (list (alist-get 'type (alist-get 'kind change))
            (alist-get 'path change) (alist-get 'diff change)))))

(ert-deftest codex-ide-claude-items-bash-reads-exit-code ()
  (let* ((item (codex-ide-claude-items-tests--start
                "Bash" '((command . "make"))))
         (ok (codex-ide-claude-items-complete
              item '((content . "built") (is_error . :json-false))))
         (failed (codex-ide-claude-items-complete
                  item '((content . "Exit code 2\nno rule") (is_error . t))
                  nil "Error: Exit code 2\nno rule"))
         (silent (codex-ide-claude-items-complete
                  item '((content . "Exit code 1") (is_error . t)))))
    (should (equal (alist-get 'type item) "commandExecution"))
    (should (equal (alist-get 'status item) "inProgress"))
    (should (equal (alist-get 'command ok) "make"))
    (should (equal (alist-get 'status ok) "completed"))
    (should (equal (alist-get 'exitCode ok) 0))
    (should (equal (alist-get 'aggregatedOutput ok) "built"))
    (should (equal (alist-get 'status failed) "failed"))
    (should (equal (alist-get 'exitCode failed) 2))
    (should (equal (alist-get 'aggregatedOutput failed) "no rule"))
    (should (equal (alist-get 'exitCode silent) 1))
    (should (equal (alist-get 'aggregatedOutput silent) ""))))

(ert-deftest codex-ide-claude-items-output-like-an-exit-code-is-kept ()
  (let ((item (codex-ide-claude-items-complete
               (codex-ide-claude-items-tests--start
                "Bash" '((command . "cat log")))
               '((content . "Exit code 3\nin a log")))))
    (should (equal (alist-get 'exitCode item) 0))
    (should (equal (alist-get 'aggregatedOutput item)
                   "Exit code 3\nin a log"))))

(ert-deftest codex-ide-claude-items-declined-is-not-failed ()
  (let ((item (codex-ide-claude-items-complete
               (codex-ide-claude-items-tests--start
                "Bash" '((command . "rm x")))
               '((content . "The user declined.") (is_error . t))
               '((permission_decision . ((decision . "reject")))))))
    (should (equal (alist-get 'status item) "declined"))
    (should-not (alist-get 'aggregatedOutput item))))

(ert-deftest codex-ide-claude-items-look-tools-have-command-actions ()
  (let* ((read (codex-ide-claude-items-tests--start
                "Read" '((file_path . "/p/a.el") (offset . 10) (limit . 5))))
         (action (car (alist-get 'commandActions read))))
    (should (equal (alist-get 'command read) "Read /p/a.el (lines 10 to 14)"))
    (should (equal (alist-get 'type action) "read"))
    (should (equal (alist-get 'name action) "a.el")))
  (let ((action (car (alist-get 'commandActions
                                (codex-ide-claude-items-tests--start
                                 "Grep" '((pattern . "foo") (path . "/p")))))))
    (should (equal (alist-get 'type action) "search"))
    (should (equal (alist-get 'query action) "foo")))
  ;; A search of the whole project names no path.
  (should (equal (alist-get 'command (codex-ide-claude-items-tests--start
                                      "Glob" '((pattern . "*.el"))))
                 "Glob *.el")))

(ert-deftest codex-ide-claude-items-edit-uses-the-real-patch-once-made ()
  (let ((item (codex-ide-claude-items-tests--start
               "Edit" '((file_path . "/p/a") (old_string . "x\ny")
                        (new_string . "z")))))
    (should (equal (codex-ide-claude-items-tests--change item)
                   '("update" "/p/a" "@@\n-x\n-y\n+z")))
    (should
     (equal (codex-ide-claude-items-tests--change
             (codex-ide-claude-items-complete
              item '((content . "updated")) nil
              '((filePath . "/p/a")
                (structuredPatch . (((oldStart . 7) (oldLines . 3)
                                     (newStart . 7) (newLines . 2)
                                     (lines . (" w" "-x" "-y" "+z"))))))))
            '("update" "/p/a" "@@ -7,3 +7,2 @@\n w\n-x\n-y\n+z")))))

(ert-deftest codex-ide-claude-items-write-tells-new-from-changed-files ()
  (let ((item (codex-ide-claude-items-tests--start
               "Write" '((file_path . "/p/a") (content . "one\n\n")))))
    (should (equal (codex-ide-claude-items-tests--change
                    (codex-ide-claude-items-complete
                     item '((content . "created")) nil
                     '((type . "create") (filePath . "/p/a")
                       (content . "one\n\n") (structuredPatch))))
                   '("add" "/p/a" "@@ -0,0 +1,2 @@\n+one\n+")))
    (should (equal (car (codex-ide-claude-items-tests--change
                         (codex-ide-claude-items-complete
                          item '((content . "updated")) nil
                          '((type . "update") (filePath . "/p/a")
                            (structuredPatch . (((oldStart . 1) (oldLines . 1)
                                                 (newStart . 1) (newLines . 1)
                                                 (lines . ("-a" "+one")))))))))
                   "update"))))

(ert-deftest codex-ide-claude-items-failed-edit-keeps-the-request-and-error ()
  (let ((item (codex-ide-claude-items-complete
               (codex-ide-claude-items-tests--start
                "Edit" '((file_path . "/p/a") (old_string . "x")
                         (new_string . "z")))
               '((content . "String not found") (is_error . t))
               nil "Error: String not found")))
    (should (equal (alist-get 'status item) "failed"))
    (should (equal (alist-get 'message (alist-get 'error item))
                   "String not found"))
    (should (codex-ide-claude-items-tests--change item))))

(ert-deftest codex-ide-claude-items-mcp-names-may-contain-underscores ()
  (should (equal (codex-ide-claude-items-mcp-name "mcp__my_srv__do_it__now")
                 '("my_srv" . "do_it__now")))
  (should-not (codex-ide-claude-items-mcp-name "Bash"))
  (let ((item (codex-ide-claude-items-complete
               (codex-ide-claude-items-tests--start "mcp__emacs__eval" nil)
               '((content . "42")))))
    (should (equal (alist-get 'server item) "emacs"))
    (should (equal (alist-get 'content (alist-get 'result item))
                   '(((type . "text") (text . "42")))))))

(ert-deftest codex-ide-claude-items-agent-shows-its-own-report ()
  (let* ((item (codex-ide-claude-items-complete
                (codex-ide-claude-items-tests--start
                 "Agent" '((prompt . "count")))
                '((content . (((type . "text") (text . "[wrapper] 4")))))
                nil
                '((agentId . "a1")
                  (content . (((type . "text") (text . "4 lines")))))))
         (state (cdr (assoc "a1" (alist-get 'agentsStates item)))))
    (should (equal (alist-get 'tool item) "spawnAgent"))
    (should (equal (alist-get 'receiverThreadIds item) '("a1")))
    (should (equal (alist-get 'message state) "4 lines"))))

(ert-deftest codex-ide-claude-items-unknown-and-hidden-tools ()
  (let ((item (codex-ide-claude-items-tests--start
               "NewTool" '((a . 1)))))
    (should (equal (alist-get 'type item) "dynamicToolCall"))
    (should (equal (alist-get 'tool item) "NewTool")))
  (should-not (codex-ide-claude-items-tests--start "ToolSearch" nil))
  (should-not (codex-ide-claude-items-tests--start "AskUserQuestion" nil)))

;; Claude sometimes writes numbers as strings.
(ert-deftest codex-ide-claude-items-looks-have-a-title ()
  (cl-flet ((title (tool &rest input)
              (alist-get 'title (codex-ide-claude-items-start
                                 `((id . "t") (name . ,tool)
                                   (input . ,input))))))
    (should (equal (title "Read" '(file_path . "/a/b.el")) "Read /a/b.el"))
    (should (equal (title "Read" '(file_path . "/a/b.el")
                          '(offset . 10) '(limit . "5"))
                   "Read /a/b.el (lines 10 to 14)"))
    (should (equal (title "Grep" '(pattern . "foo") '(path . "/a"))
                   "Searched /a for \"foo\""))
    (should (stringp (title "Glob" '(pattern . "*.el") '(limit . "50"))))
    (should-not (title "Bash" '(command . "ls")))))

(ert-deftest codex-ide-claude-items-plan-files-are-not-shown ()
  (let ((process-environment (cons "CLAUDE_CONFIG_DIR=/c" process-environment)))
    (cl-flet ((item (path)
                (codex-ide-claude-items-start
                 `((id . "t") (name . "Write")
                   (input . ((file_path . ,path) (content . "x")))))))
      (should-not (item "/c/plans/one.md"))
      (should (item "/project/plans/one.md")))))

(provide 'codex-ide-claude-items-tests)

;;; codex-ide-claude-items-tests.el ends here
