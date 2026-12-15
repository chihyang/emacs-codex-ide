;;; codex-ide-claude-extensions-tests.el --- Tests for Claude's skills -*- lexical-binding: t; -*-

;;; Commentary:

;; `claude' is replaced by canned output, as version 2.1.348 prints it.

;;; Code:

(require 'ert)
(require 'codex-ide)
(require 'codex-ide-claude)
(require 'codex-ide-skills)

(defmacro codex-ide-claude-extensions-test--with (outputs &rest body)
  "Run BODY with a Claude that answers as OUTPUTS say.
OUTPUTS is evaluated to an alist of a word among the arguments and (STATUS
OUTPUT ERRORS).  BODY sees `session', `calls', the arguments used so far,
the newest first, and `home' and `project', two new directories."
  (declare (indent 1) (debug (form body)))
  `(let* ((home (file-name-as-directory (make-temp-file "claude-home" t)))
          (project (file-name-as-directory (make-temp-file "project" t)))
          (process-environment
           (cons (concat "CLAUDE_CONFIG_DIR=" home) process-environment))
          (codex-ide-request-timeout 1)
          (codex-ide--sessions nil)
          (session (codex-ide--make-backend-session
                    'claude :directory project :query-only t))
          (outputs ,outputs)
          calls)
     (ignore session)
     (unwind-protect
         (cl-letf (((symbol-function 'codex-ide-claude-extensions--run)
                    (lambda (_directory arguments _input callback)
                      (push arguments calls)
                      (apply callback
                             (cdr (seq-find
                                   (lambda (output)
                                     (member (car output) arguments))
                                   outputs)))))
                   ((symbol-function 'codex-ide--prepare-backend) #'ignore)
                   ((symbol-function 'pop-to-buffer)
                    (lambda (buffer &rest _) (set-buffer buffer))))
           ,@body)
       (delete-directory home t)
       (delete-directory project t)
       (when (get-buffer "*Claude Skills*")
         (kill-buffer "*Claude Skills*")))))

(defun codex-ide-claude-extensions-test--skills ()
  "Return what `claude' prints when it is asked for its skills."
  (mapconcat
   (lambda (answer)
     (concat (json-encode
              `((type . "control_response")
                (response . ((subtype . "success")
                             (request_id . ,(car answer))
                             (response . ,(cdr answer))))))
             "\n"))
   '(("initialize"
      . ((commands
          . [((name . "mine") (description . "My skill (user)")
              (descriptionEnding . " (user)") (argumentHint . "<file>"))
             ((name . "tool:run") (description . "(tool) Run it"))
             ((name . "tool:manual") (description . "(tool) Only by hand"))
             ((name . "pdf") (description . "PDFs (claude.ai sync)")
              (descriptionEnding . " (claude.ai sync)")
              (aliases . ["synced:pdf"]))
             ((name . "context") (builtin . t))])))
     ("get_context_usage"
      . ((skills
          . ((skillFrontmatter
              . [((name . "mine") (source . "userSettings")
                  (path . "/home/skills/mine/SKILL.md"))
                 ((name . "tool:run") (source . "plugin")
                  (pluginName . "tool") (pluginId . "tool@market")
                  (path . "/cache/run.md"))
                 ((name . "pdf") (source . "syncedSkills"))
                 ((name . "bundled") (source . "built-in"))]))))))
   ""))

(defun codex-ide-claude-extensions-test--write (file text)
  "Write TEXT to FILE, making its directory."
  (make-directory (file-name-directory file) t)
  (write-region text nil file nil 'silent))

(defun codex-ide-claude-extensions-test--read (file)
  "Return the text of FILE."
  (with-temp-buffer (insert-file-contents file) (buffer-string)))

(ert-deftest codex-ide-claude-skills-shows-sources-and-what-is-off ()
  (codex-ide-claude-extensions-test--with
      `(("-p" 0 ,(codex-ide-claude-extensions-test--skills) ""))
    (codex-ide-claude-extensions-test--write
     (concat home "settings.json")
     "{\"skillOverrides\":{\"synced:pdf\":\"off\",\"mine\":\"off\"}}")
    ;; The project's settings win.
    (codex-ide-claude-extensions-test--write
     (concat project ".claude/settings.json")
     "{\"skillOverrides\":{\"mine\":\"on\"}}")
    (let ((default-directory project))
      (codex-ide-claude-skills)
      (should (equal (buffer-name) "*Claude Skills*"))
      (let (rows)
        (maphash (lambda (_id item)
                   (let ((skill (cdr item)))
                     (push (list (plist-get skill :name)
                                 (and (plist-get skill :enabled) t)
                                 (codex-ide-skills--scope skill)
                                 (plist-get skill :description))
                           rows)))
                 codex-ide-skills--items-by-id)
        (should (equal (sort rows (lambda (a b) (string< (car a) (car b))))
                       '(("bundled" t "System" nil)
                         ("mine" t "User" "My skill")
                         ("pdf" nil "Synced" "PDFs")
                         ("tool:manual" t "Plugin" "Only by hand")
                         ("tool:run" t "Plugin" "Run it"))))))
    ;; Claude lists only what is on, so the query switches the rest on.
    (let ((settings (json-parse-string (car (last (car calls)))
                                       :object-type 'alist)))
      (should (eq (alist-get 'disableAllHooks settings) t))
      (should (equal (alist-get 'skillOverrides settings)
                     '((synced:pdf . "on")))))))

(ert-deftest codex-ide-claude-extensions-switches-skills-in-the-settings ()
  (codex-ide-claude-extensions-test--with nil
    (let ((file (concat home "settings.json"))
          (text "{
  \"model\": \"opus\",
  \"empty\": {},
  \"list\": [],
  \"nothing\": null,
  \"no\": false,
  \"note\": \"中文/é\"
}
"))
      (codex-ide-claude-extensions-test--write file text)
      (set-file-modes file #o600)
      (codex-ide--set-skill-enabled session "mine" nil)
      (should (equal (codex-ide-claude-extensions--skills-off project)
                     '("mine")))
      (should (= (file-modes file) #o600))
      ;; Everything else is kept, so switching it on restores the file.
      (codex-ide--set-skill-enabled session "mine" t)
      (should (equal (codex-ide-claude-extensions-test--read file) text))
      (should (equal (directory-files home nil "settings") '("settings.json"))))))

(ert-deftest codex-ide-claude-extensions-refuses-what-it-cannot-switch ()
  (codex-ide-claude-extensions-test--with nil
    (let ((file (concat home "settings.json")))
      (should-error (codex-ide--set-skill-enabled session "tool:run" nil)
                    :type 'user-error)
      (should-not (file-exists-p file))
      ;; Settings that cannot be read are never overwritten.
      (codex-ide-claude-extensions-test--write file "{ broken")
      (should-error (codex-ide--set-skill-enabled session "mine" nil))
      (should (equal (codex-ide-claude-extensions-test--read file) "{ broken"))
      (delete-file file)
      (codex-ide-claude-extensions-test--write
       (concat project ".claude/settings.local.json")
       "{\"skillOverrides\":{\"mine\":\"off\"}}")
      (should-error (codex-ide--set-skill-enabled session "mine" t)))))

(ert-deftest codex-ide-claude-extensions-reports-why-claude-failed ()
  (codex-ide-claude-extensions-test--with '(("-p" 1 "" "Not logged in\n"))
    (should (string-match-p "Not logged in"
                            (cadr (should-error
                                   (codex-ide--list-skills session)))))))

(ert-deftest codex-ide-skills-keeps-to-codex-but-slash-command-follows-session ()
  (let (opened)
    (cl-letf (((symbol-function 'codex-ide-skills--open)
               (lambda (&rest args) (setq opened args))))
      (with-temp-buffer
        (codex-ide-skills)
        (should (equal opened '(codex nil)))
        (dolist (backend '(claude codex))
          (let ((session (codex-ide--make-backend-session backend)))
            (setq-local codex-ide--session session)
            (codex-ide-skills)
            (should (equal opened
                           (list 'codex (and (eq backend 'codex) session))))
            (codex-ide-slash-command-skills)
            (should (equal opened (list backend session)))))))))

(provide 'codex-ide-claude-extensions-tests)

;;; codex-ide-claude-extensions-tests.el ends here
