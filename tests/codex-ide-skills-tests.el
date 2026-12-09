;;; codex-ide-skills-tests.el --- Tests for skill management -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for the native Codex skills browser and management operations.

;;; Code:

(require 'ert)
(require 'codex-ide-test-fixtures)
(require 'codex-ide-skills)

(defun codex-ide-skills-test--skill (name path enabled &optional scope)
  "Return a test skill NAME at PATH with ENABLED and SCOPE, as converted."
  (codex-ide-protocol-payloads-skill
   (codex-ide-skills-test--raw-skill name path enabled scope)
   nil))

(defun codex-ide-skills-test--raw-skill (name path enabled &optional scope)
  "Return Codex's skill NAME at PATH with ENABLED and optional SCOPE."
  `((name . ,name)
    (path . ,path)
    (enabled . ,(if enabled t :json-false))
    (scope . ,scope)
    (description . ,(format "%s description" name))))

(defun codex-ide-skills-test--list-response (_session force)
  "Return one disabled skill and assert FORCE is nil."
  (should-not force)
  (codex-ide-protocol-payloads-skills
   '((data . [((cwd . "/tmp/")
              (skills
               . [((name . "disabled-skill")
                   (path . "/tmp/.agents/skills/disabled/SKILL.md")
                   (enabled . :json-false)
                   (description . "Disabled description"))])
              (errors . []))]))))

(defmacro codex-ide-skills-test--with-list (skills &rest body)
  "Create a rendered skills list containing SKILLS, then run BODY."
  (declare (indent 1) (debug t))
  `(with-temp-buffer
     (codex-ide-skills-mode)
     (setq-local codex-ide-skills--directory "/tmp/project/"
                 codex-ide-skills--items-by-id (make-hash-table :test #'equal))
     (setq tabulated-list-format
           [("Availability" 14 t) ("Name" 24 t) ("Scope" 10 t)
            ("Description" 42 t) ("Location" 36 t)]
           tabulated-list-padding 2
           tabulated-list-entries
           (cl-loop for skill in ,skills
                    for index from 0
                    collect (codex-ide-skills--skill-entry skill index)))
     (tabulated-list-init-header)
     (tabulated-list-print)
     (goto-char (point-min))
     ,@body))

(ert-deftest codex-ide-skills-normalizes-enabled-disabled-and-errors ()
  (let* ((response
          `((data . [((cwd . "/tmp/project")
                      (skills . [,(codex-ide-skills-test--raw-skill
                                   "enabled" "/tmp/project/enabled/SKILL.md" t)
                                 ,(codex-ide-skills-test--raw-skill
                                   "disabled" "/tmp/disabled/SKILL.md" nil)])
                      (errors . [((message . "Broken skill")
                                  (path . "/tmp/broken/SKILL.md"))]))])))
         (normalized (codex-ide-protocol-payloads-skills response)))
    (should (equal (mapcar (lambda (skill) (plist-get skill :name))
                           (plist-get normalized :skills))
                   '("enabled" "disabled")))
    (should (equal (plist-get (car (plist-get normalized :skills)) :cwd)
                   "/tmp/project"))
    (should (= (length (plist-get normalized :errors)) 1))))

(ert-deftest codex-ide-skills-classifies-common-scopes ()
  (let ((project (codex-ide-skills-test--skill
                  "project" "/tmp/project/.agents/skills/project/SKILL.md" t))
        (plugin (codex-ide-skills-test--skill
                 "plugin" "plugin://market/example/SKILL.md" t))
        (system (codex-ide-skills-test--skill
                 "system" "/tmp/.system/system/SKILL.md" t))
        (repo (codex-ide-skills-test--skill
               "repo" "/tmp/project/.agents/skills/repo/SKILL.md" t "repo"))
        (admin (codex-ide-skills-test--skill
                "admin" "/opt/admin/SKILL.md" t "admin"))
        (explicit (codex-ide-skills-test--skill
                   "explicit" "/opt/skill/SKILL.md" t "user")))
    (setq project (plist-put project :cwd "/tmp/project/"))
    (should (equal (codex-ide-skills--scope project) "Project"))
    (should (equal (codex-ide-skills--scope plugin) "Plugin"))
    (should (equal (codex-ide-skills--scope system) "System"))
    (should (equal (codex-ide-skills--scope repo) "Project"))
    (should (equal (codex-ide-skills--scope admin) "Admin"))
    (setq explicit (plist-put explicit :plugin-id "example-plugin"))
    (should (equal (codex-ide-skills--scope explicit) "User"))))

(ert-deftest codex-ide-skills-mode-exposes-package-style-bindings ()
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "RET"))
              #'codex-ide-skills-detail))
  ;; Details are on SPC and DEL, as in the other lists; i is not a key.
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "SPC"))
              #'codex-ide-session-list-show-or-scroll-up))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "DEL"))
              #'codex-ide-session-list-show-or-scroll-down))
  (should-not (lookup-key codex-ide-skills-mode-map (kbd "i")))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "v"))
              #'codex-ide-skills-visit-source))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "e"))
              #'codex-ide-skills-mark-enable))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "E"))
              #'codex-ide-skills-enable))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "d"))
              #'codex-ide-skills-mark-disable))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "D"))
              #'codex-ide-skills-disable))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "u"))
              #'codex-ide-skills-unmark))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "U"))
              #'codex-ide-skills-unmark-all))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "x"))
              #'codex-ide-skills-execute-marks))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "% n"))
              #'codex-ide-skills-mark-by-name))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "% a"))
              #'codex-ide-skills-mark-by-availability))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "% c"))
              #'codex-ide-skills-mark-by-scope))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "% d"))
              #'codex-ide-skills-mark-by-description))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "% l"))
              #'codex-ide-skills-mark-by-location)))

(ert-deftest codex-ide-skills-renders-requested-columns-and-disabled-rows ()
  (let ((session (make-codex-ide-session :directory "/tmp/")))
    (cl-letf (((symbol-function 'codex-ide--prepare-session-operations) #'ignore)
              ((symbol-function
                'codex-ide--ensure-query-session-for-thread-selection)
               (lambda (_directory) 'query-session))
              ((symbol-function 'process-live-p) (lambda (_) nil))
              ((symbol-function 'codex-ide--list-skills)
               (lambda (session force)
                 (should (eq session 'query-session))
                 (codex-ide-skills-test--list-response session force)))
              ((symbol-function 'pop-to-buffer)
               (lambda (buffer &rest _) buffer)))
      (codex-ide-skills session)
      (unwind-protect
          (with-current-buffer codex-ide-skills--buffer-name
            (should
             (equal (mapcar #'car (append tabulated-list-format nil))
                    '("Availability" "Name" "Scope" "Description" "Location")))
            (should (string-match-p
                     "Availability"
                     (format "%S" header-line-format)))
            (should (string-match-p "Disabled" (buffer-string)))
            (should (string-match-p "disabled-skill" (buffer-string)))
            (should (string-match-p "Project" (buffer-string))))
        (when-let* ((buffer (get-buffer codex-ide-skills--buffer-name)))
          (kill-buffer buffer))))))

(ert-deftest codex-ide-skills-detail-renders-metadata-dependencies-and-source ()
  (let* ((directory (make-temp-file "codex-ide-skill-" t))
         (source (expand-file-name "SKILL.md" directory))
         (skill (codex-ide-protocol-payloads-skill
                 `((name . "test-skill")
                  (path . ,source)
                  (enabled . t)
                  (scope . "user")
                  (description . "Full description")
                  (pluginId . "example-plugin")
                  (interface . ((displayName . "Test Skill")
                                (shortDescription . "Short description")
                                (defaultPrompt . "Run the workflow")))
                  (dependencies
                   . ((tools . [((type . "mcp")
                                 (value . "calendar")
                                 (description . "Calendar access")
                                 (transport . "stdio"))]))))
                 nil)))
    (unwind-protect
        (progn
          (write-region "# Test instructions\n\nDo the work.\n" nil source nil 'silent)
          (cl-letf (((symbol-function 'pop-to-buffer)
                     (lambda (buffer &rest _) buffer)))
            (codex-ide-skills--show-detail 'skill skill))
          (with-current-buffer codex-ide-skills--detail-buffer-name
            (let ((contents (buffer-string)))
              (should (derived-mode-p 'codex-ide-skills-detail-mode))
              (should (equal codex-ide-skills-detail--source-path source))
              (should (string-match-p "Availability: Available" contents))
              (should (string-match-p "Plugin: example-plugin" contents))
              (should (string-match-p "Default prompt: Run the workflow" contents))
              (should (string-match-p "calendar (mcp)" contents))
              (should (string-match-p "# Test instructions" contents)))))
      (when-let* ((buffer (get-buffer codex-ide-skills--detail-buffer-name)))
        (kill-buffer buffer))
      (delete-directory directory t))))

(ert-deftest codex-ide-skills-uses-width-stable-truncation-ellipsis ()
  (with-temp-buffer
    (codex-ide-skills-mode)
    (should (equal truncate-string-ellipsis "..."))
    (let ((truncated
           (truncate-string-to-width (make-string 60 ?x) 20 nil nil t t)))
      (should (equal (get-text-property (1- (length truncated))
                                        'display
                                        truncated)
                     "...")))))

(ert-deftest codex-ide-skills-entries-preserve-full-resizable-text ()
  (with-temp-buffer
    (codex-ide-skills-mode)
    (setq-local codex-ide-skills--items-by-id (make-hash-table :test #'equal))
    (let* ((description
            "A complete description retained when its column is narrow")
           (location "/a/complete/location/retained/for/column/resizing/SKILL.md")
           (skill (codex-ide-protocol-payloads-skill
                   `((name . "resizable-skill")
                     (path . ,location)
                     (enabled . t)
                     (description . ,description))
                   nil))
           (columns (cadr (codex-ide-skills--skill-entry skill 0))))
      (should (equal (substring-no-properties (aref columns 3)) description))
      (should (equal (substring-no-properties (aref columns 4)) location)))))

(ert-deftest codex-ide-skills-special-marks-and-unmark-all ()
  (let ((enabled (codex-ide-skills-test--skill
                  "enabled" "/tmp/enabled/SKILL.md" t))
        (disabled (codex-ide-skills-test--skill
                   "disabled" "/tmp/disabled/SKILL.md" nil)))
    (codex-ide-skills-test--with-list (list enabled disabled)
				      (codex-ide-skills-mark-disable)
				      (should (eq (cdar (codex-ide-skills--marks)) ?D))
				      (codex-ide-skills-mark-enable)
				      (should (equal (mapcar #'cdr (codex-ide-skills--marks)) '(?D ?E)))
				      (codex-ide-skills-unmark-all)
				      (should-not (codex-ide-skills--marks)))))

(ert-deftest codex-ide-skills-marks-skip-skills-they-cannot-apply-to ()
  (let ((enabled (codex-ide-skills-test--skill
                  "enabled" "/tmp/enabled/SKILL.md" t))
        (disabled (codex-ide-skills-test--skill
                   "disabled" "/tmp/disabled/SKILL.md" nil)))
    (codex-ide-skills-test--with-list (list enabled disabled)
      ;; As in package-menu: enabling an enabled skill is skipped
      ;; silently, and point moves on to the next row.
      (let ((first (point)))
        (codex-ide-skills-mark-enable)
        (should (> (point) first))
        (should-not (codex-ide-skills--marks))
        ;; The disabled skill below is marked.
        (codex-ide-skills-mark-enable)
        (should (equal (mapcar #'cdr (codex-ide-skills--marks)) '(?E)))))))

(ert-deftest codex-ide-skills-column-marking-uses-full-values ()
  (let ((alpha (codex-ide-skills-test--skill
                "alpha" "/long/location/alpha/SKILL.md" t "project"))
        (beta (codex-ide-skills-test--skill
               "beta" "/long/location/beta/SKILL.md" nil "user")))
    (codex-ide-skills-test--with-list (list alpha beta)
				      (codex-ide-skills--mark-by-column 'location "Location" "beta")
				      (should (= (length (codex-ide-skills--marks)) 1))
				      (should (eq (cdar (codex-ide-skills--marks)) ?>)))))

(ert-deftest codex-ide-skills-capital-action-prefers-generic-marks ()
  (let ((alpha (codex-ide-skills-test--skill
                "alpha" "/tmp/alpha/SKILL.md" nil))
        (beta (codex-ide-skills-test--skill
               "beta" "/tmp/beta/SKILL.md" nil))
        captured)
    (codex-ide-skills-test--with-list (list alpha beta)
				      (codex-ide-skills-mark)
				      (cl-letf (((symbol-function 'codex-ide-skills--execute-actions)
						 (lambda (actions) (setq captured actions))))
					(codex-ide-skills-enable))
				      (should (= (length captured) 1))
				      (should (eq (caar captured) 'enable))
				      (should (equal (plist-get (nth 2 (car captured)) :name) "alpha")))))

(ert-deftest codex-ide-skills-execute-marks-sends-config-writes ()
  (let ((enabled (codex-ide-skills-test--skill
                  "enabled" "/tmp/enabled/SKILL.md" t))
        (disabled (codex-ide-skills-test--skill
                   "disabled" "/tmp/disabled/SKILL.md" nil))
        writes refreshed)
    (codex-ide-skills-test--with-list (list enabled disabled)
				      (codex-ide-skills-mark-disable)
				      (codex-ide-skills-mark-enable)
				      (cl-letf (((symbol-function 'codex-ide-skills--confirm-actions)
						 (lambda (_) t))
						((symbol-function 'codex-ide-skills--request-session)
						 (lambda () 'session))
						((symbol-function 'codex-ide--set-skill-enabled)
						 (lambda (session path value)
						   (push (list session path value) writes)))
						((symbol-function
						  'codex-ide-skills--refresh-completion-caches)
						 #'ignore)
						((symbol-function 'codex-ide-skills--refresh-list)
						 (lambda () (setq refreshed t))))
					(codex-ide-skills-execute-marks))
				      (should refreshed)
				      (should (equal (nreverse writes)
						     '((session "/tmp/enabled/SKILL.md" nil)
						       (session "/tmp/disabled/SKILL.md" t))))
				      (should-not (codex-ide-skills--marks)))))

(ert-deftest codex-ide-skills-event-refresh-is-coalesced ()
  (with-temp-buffer
    (codex-ide-skills-mode)
    (setq-local codex-ide-skills--directory "/tmp/project/")
    (let (scheduled)
      (cl-letf (((symbol-function 'run-with-idle-timer)
                 (lambda (&rest _)
                   (setq scheduled (1+ (or scheduled 0)))
                   'skills-timer))
                ((symbol-function 'timerp)
                 (lambda (timer) (eq timer 'skills-timer))))
        (let ((session (make-codex-ide-session :directory "/tmp/project/")))
          (codex-ide-skills--handle-session-event
           'skills-changed session nil)
          (codex-ide-skills--handle-session-event
           'skills-changed session nil)))
      (should (= scheduled 1)))))

;; Filters

(defun codex-ide-skills-test--filterable ()
  "Serve the current list's rows through its filters, and reprint it."
  (let ((entries tabulated-list-entries))
    (setq-local codex-ide-session-list--entries-function (lambda () entries))
    (setq tabulated-list-entries #'codex-ide-session-list--tabulated-entries)
    (tabulated-list-print)
    (goto-char (point-min))))

(defun codex-ide-skills-test--shown-names ()
  "Return the names of the skills the list shows."
  (mapcar (lambda (entry)
            (substring-no-properties (aref (cadr entry) 1)))
          (funcall tabulated-list-entries)))

(ert-deftest codex-ide-skills-filter-keys-share-the-list-filters ()
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "/ n"))
              #'codex-ide-skills-filter-by-name))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "/ c"))
              #'codex-ide-skills-filter-by-scope))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "/ m"))
              #'codex-ide-session-list-filter-marked))
  (should (eq (lookup-key codex-ide-skills-mode-map (kbd "/ /"))
              #'codex-ide-session-list-clear-filters)))

(ert-deftest codex-ide-skills-filter-by-scope-keeps-hidden-marks ()
  (let ((alpha (codex-ide-skills-test--skill
                "alpha" "/tmp/alpha/SKILL.md" nil "project"))
        (beta (codex-ide-skills-test--skill
               "beta" "/tmp/beta/SKILL.md" t "user")))
    (codex-ide-skills-test--with-list (list alpha beta)
      (codex-ide-skills-test--filterable)
      (codex-ide-skills-mark-enable)
      (cl-letf (((symbol-function 'read-regexp) (lambda (&rest _) "user")))
        (codex-ide-skills-filter-by-scope))
      (should (equal (codex-ide-skills-test--shown-names) '("beta")))
      (should (string-match-p "scope:user"
                              (codex-ide-session-list-mode-line-filters)))
      ;; Unmarking everything includes the marks filters hide.
      (codex-ide-skills-unmark-all)
      (codex-ide-session-list-clear-filters)
      (should-not (codex-ide-skills--marks)))))

(provide 'codex-ide-skills-tests)

;;; codex-ide-skills-tests.el ends here
