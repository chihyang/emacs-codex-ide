;;; codex-ide-claude-extensions-tests.el --- Tests for Claude's skills and plugins -*- lexical-binding: t; -*-

;;; Commentary:

;; `claude' is replaced by canned output, as version 2.1.348 prints it.

;;; Code:

(require 'ert)
(require 'codex-ide)
(require 'codex-ide-claude)
(require 'codex-ide-plugins)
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
       (dolist (name '("*Claude Skills*" "*Claude Plugins*"
                       "*Claude Plugin Detail*"))
         (when (get-buffer name) (kill-buffer name))))))

(defun codex-ide-claude-extensions-test--plugin-list ()
  "Return what `claude plugin list --json --available' prints."
  (json-encode
   '((installed
      . [((id . "tool@market") (version . "1.0") (scope . "project")
          (enabled . t))
         ((id . "verbs@builtin") (version . "unknown") (scope . "user")
          (enabled . :json-false) (displayName . "Spinner verbs")
          (summary . "Words"))])
     (available
      . [((pluginId . "new@market") (name . "new") (description . "New one")
          (marketplaceName . "market") (version . "2.0")
          (source . ((source . "url") (url . "https://example.org/x"))))]))))

(defun codex-ide-claude-extensions-test--settings (&rest sources)
  "Return what `claude' prints when asked for settings that are from SOURCES.
Each is (NAME . SKILL-OVERRIDES), the strongest last."
  (concat
   (json-encode
    `((type . "control_response")
      (response
       . ((subtype . "success") (request_id . "get_settings")
          (response
           . ((effective
               . ((skillOverrides
                   ;; nil would become null, and not {}.
                   . ,(or (seq-uniq (apply #'append
                                           (reverse (mapcar #'cdr sources)))
                                    (lambda (a b) (eq (car a) (car b))))
                          (make-hash-table)))))
              (sources
               . ,(vconcat
                   (mapcar (lambda (source)
                             `((source . ,(car source))
                               (settings . ((skillOverrides
                                             . ,(or (cdr source)
                                                    (make-hash-table)))))))
                           sources)))))))))
   "\n"))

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
              (aliases . ["anthropic-skills:pdf"]))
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

(ert-deftest codex-ide-claude-extensions-lists-plugins ()
  (codex-ide-claude-extensions-test--with
      `(("list" 0 ,(codex-ide-claude-extensions-test--plugin-list) ""))
    (let ((plugins (plist-get (codex-ide--list-plugins session) :plugins)))
      (should (equal (mapcar (lambda (plugin) (plist-get plugin :id)) plugins)
                     '("tool@market" "verbs@builtin" "new@market")))
      (pcase-let ((`(,tool ,verbs ,new) plugins))
        (should (equal (plist-get tool :name) "tool"))
        (should (plist-get tool :enabled))
        (should (equal (plist-get tool :scope) "project"))
        (should (plist-get verbs :installed))
        (should-not (plist-get verbs :enabled))
        (should-not (plist-get verbs :version))
        ;; What Claude brings along can be disabled, but not removed.
        (should (codex-ide-plugins--action-applies-p 'enable verbs))
        (should-not (codex-ide-plugins--action-applies-p 'remove verbs))
        (should (codex-ide-plugins--action-applies-p 'remove tool))
        (should (codex-ide-plugins--action-applies-p 'install new))
        (should (equal (plist-get new :source-label)
                       "https://example.org/x"))))))

(ert-deftest codex-ide-claude-plugins-opens-a-list-of-its-own ()
  (codex-ide-claude-extensions-test--with
      `(("list" 0 ,(codex-ide-claude-extensions-test--plugin-list) ""))
    (let ((default-directory project))
      (codex-ide-claude-plugins)
      (should (equal (buffer-name) "*Claude Plugins*"))
      (should (eq codex-ide-plugins--backend 'claude))
      (should (string-match-p "Spinner verbs" (buffer-string)))
      ;; Commands used here concern Claude's plugins too.
      (should (codex-ide-claude-session-p
               (car (codex-ide-plugins--command-session nil)))))))

(ert-deftest codex-ide-claude-extensions-changes-plugins ()
  (codex-ide-claude-extensions-test--with
      `(("list" 0 ,(json-encode '[((id . "tool@market") (scope . "project"))])
         "")
        ("install" 0 "{\"outcome\":\"ok\"}" "")
        ("uninstall" 0 "{\"outcome\":\"ok\"}" "")
        ("disable" 1 "{\"message\":\"is already disabled\"}" "also this"))
    (let (reloads result)
      (cl-letf (((symbol-function 'codex-ide-claude--reload-plugins-everywhere)
                 (lambda () (push t reloads))))
        (codex-ide--install-plugin-async session '(:id "new@market") nil
                                         (lambda (&rest args)
                                           (setq result args)))
        (should-not (cadr result))
        (should (equal (car calls) '("plugin" "install" "--scope" "user"
                                     "--json" "--" "new@market")))
        (codex-ide--uninstall-plugin-async session "tool@market" #'ignore)
        (should (equal (car calls) '("plugin" "uninstall" "--scope" "project"
                                     "--json" "--" "tool@market")))
        (should (= (length reloads) 2))
        (codex-ide--set-plugin-enabled-async
         session "tool@market" nil (lambda (&rest args) (setq result args)))
        (should (equal (codex-ide--request-error-message (cadr result))
                       "is already disabled"))
        (should (= (length reloads) 2))))))

(ert-deftest codex-ide-claude-extensions-refuses-to-guess-a-scope ()
  (codex-ide-claude-extensions-test--with
      `(("list" 0 ,(json-encode
                    '[((id . "tool@market") (scope . "user"))
                      ((id . "tool@market") (scope . "project"))])
         "")
        ("uninstall" 0 "{\"outcome\":\"ok\"}" ""))
    (let (result)
      (codex-ide--uninstall-plugin-async
       session "tool@market" (lambda (&rest args) (setq result args)))
      (should (string-match-p "user, project"
                              (codex-ide--request-error-message
                               (cadr result))))
      (should-not (seq-some (lambda (call) (member "uninstall" call))
                            calls)))))

(ert-deftest codex-ide-claude-extensions-ignores-installs-of-other-projects ()
  (let ((list '[((id . "both@market") (scope . "user"))
                ((id . "both@market") (scope . "project")
                 (projectPath . "/elsewhere"))
                ((id . "theirs@market") (scope . "project") (enabled . t)
                 (projectPath . "/elsewhere"))]))
    (codex-ide-claude-extensions-test--with
        `(("--available" 0 ,(json-encode `((installed . ,list)
                                           (available . [])))
           "")
          ("list" 0 ,(json-encode list) "")
          ("uninstall" 0 "{\"outcome\":\"ok\"}" ""))
      (should (equal (mapcar (lambda (plugin) (plist-get plugin :id))
                             (plist-get (codex-ide--installed-plugins session)
                                        :plugins))
                     '("both@market")))
      ;; They can still be installed here.
      (let ((theirs (seq-find (lambda (plugin)
                                (equal (plist-get plugin :id) "theirs@market"))
                              (plist-get (codex-ide--list-plugins session)
                                         :plugins))))
        (should (codex-ide-plugins--action-applies-p 'install theirs)))
      (codex-ide--uninstall-plugin-async session "both@market" #'ignore)
      (should (equal (car calls) '("plugin" "uninstall" "--scope" "user"
                                   "--json" "--" "both@market"))))))

(ert-deftest codex-ide-claude-extensions-reads-what-a-plugin-contains ()
  (codex-ide-claude-extensions-test--with
      '(("details" 0 "codex 1.0.6
  Description: Use Codex.
  Source: codex@market

Component inventory
  Skills (2)  review, status
  Agents (1)  rescue
  Hooks (2)  SessionStart, Stop  (harness-only — no model context cost)
  MCP servers (0)
" ""))
    (let (detail)
      (codex-ide--read-plugin-async
       session '(:id "codex@market" :installed t) nil
       (lambda (result _error) (setq detail result)))
      (should (equal (plist-get detail :skills) '("review" "status")))
      (should (equal (plist-get detail :agents) '("rescue")))
      (should (equal (plist-get detail :hooks) '("SessionStart" "Stop")))
      (should-not (plist-get detail :mcp-servers))
      (should (equal (plist-get detail :description) "Use Codex."))
      ;; Claude tells nothing about those that are not installed.
      (setq calls nil)
      (codex-ide--read-plugin-async session '(:id "new@market") nil
                                    (lambda (result _error)
                                      (setq detail result)))
      (should-not calls)
      (should (equal (plist-get (plist-get detail :summary) :id)
                     "new@market")))))

(ert-deftest codex-ide-claude-skills-shows-sources-and-what-is-off ()
  (codex-ide-claude-extensions-test--with
      `(("-p" 0 ,(concat
                  (codex-ide-claude-extensions-test--settings
                   '("userSettings" (anthropic-skills:pdf . "off") (mine . "off"))
                   '("projectSettings" (mine . "on")))
                  (codex-ide-claude-extensions-test--skills))
         ""))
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
                     '((anthropic-skills:pdf . "on")))))))

(ert-deftest codex-ide-claude-extensions-switches-skills-in-the-settings ()
  (codex-ide-claude-extensions-test--with
      `(("-p" 0 ,(codex-ide-claude-extensions-test--settings
                  '("userSettings" (mine . "off"))
                  '("projectSettings" (other . "on")))
         ""))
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
      (codex-ide--set-skill-enabled session '("mine") nil)
      (should (equal (alist-get 'skillOverrides
                                (codex-ide-claude-extensions--read-settings
                                 file))
                     '((mine . "off"))))
      (should (= (file-modes file) #o600))
      ;; Everything else is kept, so switching it on restores the file.
      (codex-ide--set-skill-enabled session '("mine") t)
      (should (equal (codex-ide-claude-extensions-test--read file) text))
      (should (equal (directory-files home nil "settings") '("settings.json"))))))

(ert-deftest codex-ide-claude-extensions-heeds-both-names-of-a-skill ()
  ;; As Claude does: the second name wins, and a plugin's skill stays on.
  (pcase-dolist (`(,overrides ,pdf)
                 '((nil t)
                   (((pdf . "off")) nil)
                   (((anthropic-skills:pdf . "off")) nil)
                   (((pdf . "on") (anthropic-skills:pdf . "off")) nil)
                   (((pdf . "off") (anthropic-skills:pdf . "on")) t)))
    (let ((skills (plist-get
                   (codex-ide-claude-payloads-skills
                    '(((name . "pdf") (aliases . ("anthropic-skills:pdf")))
                      ((name . "tool:run")))
                    nil (cons '(tool:run . "off") overrides) "/tmp/")
                   :skills)))
      (should (eq (and (plist-get (car skills) :enabled) t) pdf))
      (should (equal (plist-get (car skills) :reference)
                     '("pdf" "anthropic-skills:pdf")))
      (should (plist-get (cadr skills) :enabled))))
  (codex-ide-claude-extensions-test--with
      `(("-p" 0 ,(codex-ide-claude-extensions-test--settings '("userSettings"))
         ""))
    (let ((file (concat home "settings.json"))
          (names '("pdf" "anthropic-skills:pdf")))
      (cl-flet ((overrides ()
                  (alist-get 'skillOverrides
                             (codex-ide-claude-extensions--read-settings
                              file))))
        (codex-ide-claude-extensions-test--write
         file "{\"skillOverrides\":{\"anthropic-skills:pdf\":\"off\",\"x\":\"off\"}}")
        (codex-ide--set-skill-enabled session names t)
        (should (equal (overrides) '((x . "off"))))
        (codex-ide-claude-extensions-test--write
         file "{\"skillOverrides\":{\"anthropic-skills:pdf\":\"on\"}}")
        (codex-ide--set-skill-enabled session names nil)
        (should (equal (overrides) '((pdf . "off"))))
        ;; Other settings decide by either name.
        (setq outputs
              `(("-p" 0 ,(codex-ide-claude-extensions-test--settings
                          '("localSettings" (anthropic-skills:pdf . "off")))
                 "")))
        (should-error (codex-ide--set-skill-enabled session names t)
                      :type 'user-error)
        (should (equal (overrides) '((pdf . "off"))))))))

(ert-deftest codex-ide-claude-extensions-refuses-what-it-cannot-switch ()
  (codex-ide-claude-extensions-test--with
      `(("-p" 0 ,(codex-ide-claude-extensions-test--settings
                  '("userSettings")
                  '("localSettings" (on . "on") (off . "off")))
         ""))
    (let ((file (concat home "settings.json")))
      (should-error (codex-ide--set-skill-enabled session '("tool:run") nil)
                    :type 'user-error)
      ;; What goes before the user's settings decides, wherever Claude found
      ;; it, and a refusal does not change other projects.
      (should-error (codex-ide--set-skill-enabled session '("on") nil)
                    :type 'user-error)
      (should-error (codex-ide--set-skill-enabled session '("off") t)
                    :type 'user-error)
      (should-not (file-exists-p file))
      ;; Settings that cannot be read are never overwritten.
      (codex-ide-claude-extensions-test--write file "{ broken")
      (should-error (codex-ide--set-skill-enabled session '("mine") nil))
      (should (equal (codex-ide-claude-extensions-test--read file) "{ broken"))
      ;; Nor is anything written when Claude does not say what applies.
      (delete-file file)
      (setq outputs '(("-p" 1 "" "Too old\n")))
      (should-error (codex-ide--set-skill-enabled session '("mine") nil))
      (should-not (file-exists-p file)))))

(ert-deftest codex-ide-claude-extensions-needs-complete-settings ()
  (cl-flet ((reply (response)
              `(("-p" 0 ,(format "{\"type\":\"control_response\",\"response\":\
{\"subtype\":\"success\",\"request_id\":\"get_settings\",\"response\":%s}}\n"
                                 response)
                 ""))))
    (codex-ide-claude-extensions-test--with nil
      (let ((file (concat home "settings.json")))
        (dolist (response
                 (append
                  '("{\"applied\":{}}" "{\"effective\":{}}" "{\"sources\":[]}"
                    "\"text\"" "null" "[]")
                  (mapcar (lambda (sources)
                            (format "{\"effective\":{},\"sources\":%s}" sources))
                          '("null" "{}" "\"none\"" "[{}]" "[null]" "[[]]"
                            "[{\"source\":\"localSettings\"}]"
                            "[{\"settings\":{}}]"
                            "[{\"source\":null,\"settings\":{}}]"
                            "[{\"source\":\"localSettings\",\"settings\":null}]"
                            "[{\"source\":\"localSettings\",\"settings\":[]}]"
                            "[{\"source\":\"localSettings\",
                               \"settings\":{\"skillOverrides\":[]}}]"
                            ;; One good record does not excuse another.
                            "[{\"source\":\"userSettings\",\"settings\":{}},{}]"))
                  (mapcar (lambda (effective)
                            (format "{\"effective\":%s,\"sources\":[]}" effective))
                          '("null" "[]" "{\"skillOverrides\":null}"))))
          (setq outputs (reply response))
          (should-error (codex-ide--set-skill-enabled session '("mine") nil))
          (should-error (codex-ide--list-skills session))
          (should-not (file-exists-p file)))
        ;; That nothing else is set is an answer.
        (dolist (sources '("[]" "[{\"source\":\"localSettings\",\"settings\":{}}]"))
          (setq outputs (reply (format "{\"effective\":{},\"sources\":%s}"
                                       sources)))
          (codex-ide--set-skill-enabled session '("mine") nil)
          (should (file-exists-p file))
          (delete-file file))))))

(ert-deftest codex-ide-claude-extensions-reports-why-claude-failed ()
  (codex-ide-claude-extensions-test--with '(("-p" 1 "" "Not logged in\n")
                                            ("list" 1 "" "No network\n"))
    (should (string-match-p "Not logged in"
                            (cadr (should-error
                                   (codex-ide--list-skills session)))))
    (should (string-match-p "No network"
                            (cadr (should-error
                                   (codex-ide--list-plugins session)))))))

(ert-deftest codex-ide-browsers-keep-to-codex-but-slash-commands-follow-session ()
  (let (opened)
    (cl-letf (((symbol-function 'codex-ide-skills--open)
               (lambda (&rest args) (push args opened)))
              ((symbol-function 'codex-ide-plugins--open)
               (lambda (&rest args) (push args opened))))
      (with-temp-buffer
        (codex-ide-skills)
        (codex-ide-plugins)
        (should (equal opened '((codex nil) (codex nil))))
        (setq opened nil)
        (let ((session (codex-ide--make-backend-session 'claude)))
          (setq-local codex-ide--session session)
          (codex-ide-skills)
          (codex-ide-plugins)
          (should (equal opened '((codex nil) (codex nil))))
          (setq opened nil)
          (codex-ide-slash-command-skills)
          (codex-ide-slash-command-plugins)
          (should (equal opened `((claude ,session) (claude ,session)))))
        (setq opened nil)
        (let ((session (codex-ide--make-backend-session 'codex)))
          (setq-local codex-ide--session session)
          (codex-ide-skills)
          (codex-ide-plugins)
          (should (equal opened `((codex ,session) (codex ,session)))))))))

(ert-deftest codex-ide-plugin-commands-keep-to-codex-outside-plugin-buffers ()
  (cl-letf (((symbol-function 'codex-ide--backend-query-session)
             (lambda (backend &rest _) backend)))
    (with-temp-buffer
      (setq-local codex-ide--session
                  (codex-ide--make-backend-session 'claude))
      (should (eq (car (codex-ide-plugins--command-session nil)) 'codex))
      (setq codex-ide-plugins--backend 'claude)
      (should (eq (car (codex-ide-plugins--command-session nil)) 'claude)))))

(provide 'codex-ide-claude-extensions-tests)

;;; codex-ide-claude-extensions-tests.el ends here
