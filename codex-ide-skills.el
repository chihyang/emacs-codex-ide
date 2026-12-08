;;; codex-ide-skills.el --- Browse and manage Codex skills -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; A package-menu-style browser for skills discovered by Codex app-server.
;; The browser shares list presentation with the agents view while keeping
;; skill discovery, details, and enablement operations in this module.

;;; Code:

(require 'cl-lib)
(require 'button)
(require 'pp)
(require 'seq)
(require 'subr-x)
(require 'codex-ide)
(require 'codex-ide-session-list)
(require 'codex-ide-help)
(require 'codex-ide-utils)

(defconst codex-ide-skills--buffer-name "*Codex Skills*")
(defconst codex-ide-skills--detail-buffer-name "*Codex Skill Detail*")
(defconst codex-ide-skills--operation-buffer-name
  "*Codex Skills Operation*")

(defvar-local codex-ide-skills--directory nil
  "Directory whose discovered skills are displayed in this buffer.")

(defvar-local codex-ide-skills--session nil
  "App-server session preferred for requests from this buffer.")

(defvar-local codex-ide-skills--items-by-id nil
  "Displayed skill and error records keyed by row id.")

(defvar-local codex-ide-skills--force-reload nil
  "Non-nil when the next skills request should bypass app-server caches.")

(defvar-local codex-ide-skills--event-listener nil
  "Function registered on `codex-ide-session-event-hook' for this buffer.")

(defvar-local codex-ide-skills--refresh-timer nil
  "Pending coalesced refresh timer for this skills buffer.")

(defvar-local codex-ide-skills-detail--source-path nil
  "Local `SKILL.md' path displayed in this detail buffer.")

(defvar codex-ide-skills-mode-map (make-sparse-keymap)
  "Keymap for `codex-ide-skills-mode'.")

(defvar codex-ide-skills-mark-by-map (make-sparse-keymap)
  "Prefix map for marking skills by displayed columns.")

(define-key codex-ide-skills-mark-by-map (kbd "n")
            #'codex-ide-skills-mark-by-name)
(define-key codex-ide-skills-mark-by-map (kbd "a")
            #'codex-ide-skills-mark-by-availability)
(define-key codex-ide-skills-mark-by-map (kbd "c")
            #'codex-ide-skills-mark-by-scope)
(define-key codex-ide-skills-mark-by-map (kbd "d")
            #'codex-ide-skills-mark-by-description)
(define-key codex-ide-skills-mark-by-map (kbd "l")
            #'codex-ide-skills-mark-by-location)

(defvar codex-ide-skills-filter-map (make-sparse-keymap)
  "Prefix map for filtering skills, as `/' in `package-menu-mode'.")

(set-keymap-parent codex-ide-skills-filter-map
                   codex-ide-session-list-filter-map)
(define-key codex-ide-skills-filter-map (kbd "n")
            #'codex-ide-skills-filter-by-name)
(define-key codex-ide-skills-filter-map (kbd "a")
            #'codex-ide-skills-filter-by-availability)
(define-key codex-ide-skills-filter-map (kbd "c")
            #'codex-ide-skills-filter-by-scope)
(define-key codex-ide-skills-filter-map (kbd "d")
            #'codex-ide-skills-filter-by-description)
(define-key codex-ide-skills-filter-map (kbd "l")
            #'codex-ide-skills-filter-by-location)

(set-keymap-parent codex-ide-skills-mode-map codex-ide-session-list-mode-map)
(define-key codex-ide-skills-mode-map (kbd "RET") #'codex-ide-skills-detail)
(define-key codex-ide-skills-mode-map (kbd "SPC")
            #'codex-ide-session-list-show-or-scroll-up)
(define-key codex-ide-skills-mode-map (kbd "DEL")
            #'codex-ide-session-list-show-or-scroll-down)
(define-key codex-ide-skills-mode-map (kbd "v")
            #'codex-ide-skills-visit-source)
(define-key codex-ide-skills-mode-map (kbd "m") #'codex-ide-skills-mark)
(define-key codex-ide-skills-mode-map (kbd "e")
            #'codex-ide-skills-mark-enable)
(define-key codex-ide-skills-mode-map (kbd "d")
            #'codex-ide-skills-mark-disable)
(define-key codex-ide-skills-mode-map (kbd "u") #'codex-ide-skills-unmark)
(define-key codex-ide-skills-mode-map (kbd "U")
            #'codex-ide-skills-unmark-all)
(define-key codex-ide-skills-mode-map (kbd "x")
            #'codex-ide-skills-execute-marks)
(define-key codex-ide-skills-mode-map (kbd "E") #'codex-ide-skills-enable)
(define-key codex-ide-skills-mode-map (kbd "D") #'codex-ide-skills-disable)
(define-key codex-ide-skills-mode-map (kbd "%") codex-ide-skills-mark-by-map)
(define-key codex-ide-skills-mode-map (kbd "/") codex-ide-skills-filter-map)

(defvar codex-ide-skills-detail-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    map)
  "Keymap for `codex-ide-skills-detail-mode'.")

(define-key codex-ide-skills-detail-mode-map (kbd "v")
            #'codex-ide-skills-visit-source)

(define-derived-mode codex-ide-skills-mode codex-ide-session-list-mode
  "Codex-Skills"
  "Mode for browsing and managing Codex skills.
\\<codex-ide-skills-mode-map>\\[codex-ide-skills-filter-by-name] and the other `/' keys filter the list;
\\[codex-ide-session-list-clear-filters] shows every skill again."
  (setq-local truncate-string-ellipsis "...")
  (setq-local mode-line-process
              '(:eval (codex-ide-session-list-mode-line-filters)))
  (setq-local revert-buffer-function #'codex-ide-skills-refresh)
  (setq-local codex-ide-session-list-detail-function #'codex-ide-skills-detail)
  (codex-ide-skills--teardown-events)
  (codex-ide-skills--setup-events))

(define-derived-mode codex-ide-skills-detail-mode special-mode
  "Codex-Skill-Detail"
  "Mode for inspecting a Codex skill or discovery error."
  (codex-ide-disable-line-numbers))

(defun codex-ide-skills--as-list (value)
  "Return VALUE as a list."
  (cond
   ((vectorp value) (append value nil))
   ((proper-list-p value) value)
   (t nil)))

(defun codex-ide-skills--enabled-p (skill)
  "Return non-nil when SKILL is enabled."
  (not (memq (alist-get 'enabled skill) '(nil :json-false))))

(defun codex-ide-skills--description (skill)
  "Return SKILL's preferred short description."
  (let ((interface (alist-get 'interface skill)))
    (or (and (listp interface)
             (alist-get 'shortDescription interface))
        (alist-get 'shortDescription skill)
        (alist-get 'description skill)
        "")))

(defun codex-ide-skills--path (skill)
  "Return SKILL's path as a string, or nil."
  (let ((path (alist-get 'path skill)))
    (and (stringp path) (not (string-empty-p path)) path)))

(defun codex-ide-skills--path-within-p (path directory)
  "Return non-nil when PATH is within DIRECTORY."
  (and (stringp path)
       (stringp directory)
       (not (string-match-p "\\`[[:alpha:]][[:alnum:]+.-]*://" path))
       (let ((expanded-path (expand-file-name path))
             (expanded-directory
              (file-name-as-directory (expand-file-name directory))))
         (string-prefix-p
          expanded-directory
          expanded-path
          (memq system-type '(windows-nt ms-dos cygwin))))))

(defun codex-ide-skills--scope (skill)
  "Return a user-facing scope for SKILL."
  (let* ((raw (alist-get 'scope skill))
         (path (codex-ide-skills--path skill))
         (cwd (alist-get 'codex-ide-cwd skill))
         (raw-name (and raw (downcase (format "%s" raw)))))
    (cond
     ((equal raw-name "repo") "Project")
     ((equal raw-name "admin") "Admin")
     ((member raw-name '("system" "user" "project" "plugin"))
      (capitalize raw-name))
     ((and path
           (or (string-prefix-p "plugin://" path)
               (string-match-p "[/\\\\]plugins[/\\\\]" path)))
      "Plugin")
     ((and path (string-match-p "[/\\\\]\\.system[/\\\\]" path))
      "System")
     ((codex-ide-skills--path-within-p path cwd) "Project")
     ((codex-ide-skills--path-within-p path (expand-file-name "~/")) "User")
     (t "Unknown"))))

(defun codex-ide-skills--location (item)
  "Return ITEM's abbreviated path or location."
  (let ((path (alist-get 'path item)))
    (if (and (stringp path)
             (not (string-match-p "\\`[[:alpha:]][[:alnum:]+.-]*://" path)))
        (abbreviate-file-name path)
      (or path ""))))

(defun codex-ide-skills--local-source-path (item)
  "Return ITEM's locally readable source path, or nil."
  (when-let* ((path (codex-ide-skills--path item))
              ((not (string-match-p
                     "\\`[[:alpha:]][[:alnum:]+.-]*://" path)))
              (expanded (expand-file-name
                         path (or (alist-get 'codex-ide-cwd item)
                                  default-directory)))
              ((file-readable-p expanded)))
    expanded))

(defun codex-ide-skills--copy-with-cwd (item cwd)
  "Return a copy of ITEM annotated with its discovery CWD."
  (append (copy-tree item) `((codex-ide-cwd . ,cwd))))

(defun codex-ide-skills--normalize-response (response)
  "Return all valid skills and discovery errors from RESPONSE."
  (let (skills errors)
    (dolist (entry (codex-ide-skills--as-list (alist-get 'data response)))
      (let ((cwd (alist-get 'cwd entry)))
        (dolist (skill (codex-ide-skills--as-list (alist-get 'skills entry)))
          (when (and (stringp (alist-get 'name skill))
                     (not (string-empty-p (alist-get 'name skill))))
            (push (codex-ide-skills--copy-with-cwd skill cwd) skills)))
        (dolist (error (codex-ide-skills--as-list (alist-get 'errors entry)))
          (push (codex-ide-skills--copy-with-cwd error cwd) errors))))
    (list :skills (nreverse skills) :errors (nreverse errors))))

(defun codex-ide-skills--row-id (kind item index)
  "Return a stable row id for KIND ITEM at INDEX."
  (list kind
        (or (alist-get 'path item)
            (alist-get 'name item)
            (alist-get 'message item)
            index)
        (alist-get 'codex-ide-cwd item)
        index))

(defun codex-ide-skills--skill-entry (skill index)
  "Return a tabulated entry for SKILL at INDEX."
  (let* ((id (codex-ide-skills--row-id 'skill skill index))
         (availability (if (codex-ide-skills--enabled-p skill)
                           "Available"
                         "Disabled")))
    (puthash id (cons 'skill skill) codex-ide-skills--items-by-id)
    (list id
          (vector
           (codex-ide-session-list-cell
            availability 'codex-ide-session-list-status-face)
           (codex-ide-session-list-cell
            (alist-get 'name skill)
            'codex-ide-session-list-primary-face)
           (codex-ide-session-list-cell
            (codex-ide-skills--scope skill)
            'codex-ide-session-list-secondary-face)
           (codex-ide-session-list-cell
            (codex-ide-skills--description skill)
            'codex-ide-session-list-secondary-face)
           (codex-ide-session-list-cell
            (codex-ide-skills--location skill)
            'codex-ide-session-list-secondary-face)))))

(defun codex-ide-skills--error-entry (error index)
  "Return a tabulated discovery-error entry for ERROR at INDEX."
  (let ((id (codex-ide-skills--row-id 'error error index)))
    (puthash id (cons 'error error) codex-ide-skills--items-by-id)
    (list id
          (vector
           (codex-ide-session-list-cell
            "Error" 'error)
           (codex-ide-session-list-cell
            "Discovery error" 'codex-ide-session-list-primary-face)
           (codex-ide-session-list-cell
            "Unknown" 'codex-ide-session-list-secondary-face)
           (codex-ide-session-list-cell
            (or (alist-get 'message error) (format "%S" error))
            'codex-ide-session-list-secondary-face)
           (codex-ide-session-list-cell
            (codex-ide-skills--location error)
            'codex-ide-session-list-secondary-face)))))

(defun codex-ide-skills--request-session ()
  "Return a live app-server session for the current skills buffer."
  (if (and (codex-ide-session-p codex-ide-skills--session)
           (process-live-p (codex-ide-session-process
                            codex-ide-skills--session)))
      codex-ide-skills--session
    (codex-ide--prepare-session-operations)
    (setq codex-ide-skills--session
          (codex-ide--ensure-query-session-for-thread-selection
           codex-ide-skills--directory))))

(defun codex-ide-skills--entries ()
  "Return skills entries for the current browser."
  (let* ((session (codex-ide-skills--request-session))
         (response (codex-ide--list-skills
                    session codex-ide-skills--force-reload))
         (normalized (codex-ide-skills--normalize-response response))
         (skills (plist-get normalized :skills))
         (errors (plist-get normalized :errors))
         entries)
    (setq codex-ide-skills--force-reload nil
          codex-ide-skills--items-by-id (make-hash-table :test #'equal))
    (cl-loop for skill in skills
             for index from 0
             do (push (codex-ide-skills--skill-entry skill index) entries))
    (cl-loop for error in errors
             for index from 0
             do (push (codex-ide-skills--error-entry error index) entries))
    (nreverse entries)))

(defun codex-ide-skills--item-at-point ()
  "Return the item record at point, or signal a user error."
  (or (and codex-ide-skills--items-by-id
           (gethash (tabulated-list-get-id) codex-ide-skills--items-by-id))
      (user-error "No Codex skill or discovery error at point")))

(defun codex-ide-skills--skill-at-point ()
  "Return the skill at point, or signal a user error."
  (let ((item (codex-ide-skills--item-at-point)))
    (unless (eq (car item) 'skill)
      (user-error "This row is a discovery error, not a skill"))
    (cdr item)))

(defun codex-ide-skills--insert-field (label value)
  "Insert detail field LABEL with VALUE when VALUE is present."
  (when value
    (insert (propertize (concat label ": ") 'face 'bold)
            (format "%s" value)
            "\n")))

(defun codex-ide-skills--insert-dependencies (dependencies)
  "Insert human-readable skill DEPENDENCIES."
  (when-let* ((tools (codex-ide-skills--as-list
                      (alist-get 'tools dependencies))))
    (insert "\n" (propertize "Tool dependencies\n" 'face 'bold))
    (dolist (tool tools)
      (insert "- " (format "%s" (or (alist-get 'value tool) "Unknown")))
      (when-let* ((type (alist-get 'type tool)))
        (insert " (" (format "%s" type) ")"))
      (insert "\n")
      (dolist (field '((description . "Description")
                       (transport . "Transport")
                       (command . "Command")
                       (url . "URL")))
        (when-let* ((value (alist-get (car field) tool)))
          (insert "  " (cdr field) ": " (format "%s" value) "\n"))))))

(defun codex-ide-skills--insert-source (item)
  "Insert ITEM's local skill source when it is readable."
  (insert "\n" (propertize "Instructions\n" 'face 'bold))
  (if-let* ((path (codex-ide-skills--local-source-path item)))
      (progn
        (insert-text-button
         "Open SKILL.md"
         'follow-link t
         'help-echo path
         'action (lambda (_button) (find-file path)))
        (insert "  (or press v)\n\n")
        (let ((start (point)))
          (insert-file-contents path)
          (unless (bolp) (insert "\n"))
          (add-text-properties start (point) '(face fixed-pitch))))
    (insert "Source is not available on this Emacs host.\n")))

(defun codex-ide-skills--show-detail (kind item)
  "Show detail for ITEM of KIND."
  (let ((buffer (get-buffer-create codex-ide-skills--detail-buffer-name)))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (codex-ide-skills-detail-mode)
        (setq codex-ide-skills-detail--source-path
              (and (eq kind 'skill)
                   (codex-ide-skills--local-source-path item)))
        (if (eq kind 'skill)
            (let ((interface (alist-get 'interface item)))
              (insert (propertize (or (and (listp interface)
                                           (alist-get 'displayName interface))
                                      (alist-get 'name item)
                                      "Skill")
                                  'face '(:height 1.25 :weight bold))
                      "\n\n")
              (codex-ide-skills--insert-field
               "Availability" (if (codex-ide-skills--enabled-p item)
                                   "Available" "Disabled"))
              (codex-ide-skills--insert-field "Name" (alist-get 'name item))
              (codex-ide-skills--insert-field
               "Scope" (codex-ide-skills--scope item))
              (codex-ide-skills--insert-field
               "Plugin" (alist-get 'pluginId item))
              (codex-ide-skills--insert-field
               "Short description" (codex-ide-skills--description item))
              (codex-ide-skills--insert-field
               "Description" (alist-get 'description item))
              (when (listp interface)
                (codex-ide-skills--insert-field
                 "Default prompt" (alist-get 'defaultPrompt interface)))
              (codex-ide-skills--insert-field "Path" (alist-get 'path item))
              (codex-ide-skills--insert-field
               "Discovery cwd" (alist-get 'codex-ide-cwd item))
              (when-let* ((dependencies (alist-get 'dependencies item)))
                (codex-ide-skills--insert-dependencies dependencies))
              (codex-ide-skills--insert-source item))
          (insert (propertize "Skill discovery error"
                              'face '(:height 1.25 :weight bold))
                  "\n\n")
          (codex-ide-skills--insert-field "Message" (alist-get 'message item))
          (codex-ide-skills--insert-field "Path" (alist-get 'path item))
          (codex-ide-skills--insert-field
           "Discovery cwd" (alist-get 'codex-ide-cwd item))
          (insert "\n" (propertize "Raw data\n" 'face 'bold)
                  (pp-to-string item)))
        (goto-char (point-min))))
    (pop-to-buffer buffer)))

(defun codex-ide-skills-detail ()
  "Inspect the skill or discovery error at point."
  (interactive)
  (pcase-let ((`(,kind . ,item) (codex-ide-skills--item-at-point)))
    (codex-ide-skills--show-detail kind item)))

(defun codex-ide-skills-visit-source ()
  "Visit the local `SKILL.md' source for the current skill."
  (interactive)
  (let ((path (if (derived-mode-p 'codex-ide-skills-detail-mode)
                  codex-ide-skills-detail--source-path
                (codex-ide-skills--local-source-path
                 (codex-ide-skills--skill-at-point)))))
    (unless path
      (user-error "Skill source is not available on this Emacs host"))
    (find-file path)))

(defun codex-ide-skills--mark-with-character (character &optional applies)
  "Mark the skill at point with CHARACTER and advance one row.
When APPLIES, called with the skill, returns nil, or the row is not a
skill, skip the row silently, as `package-menu-mode' does."
  (let ((item (and codex-ide-skills--items-by-id
                   (gethash (tabulated-list-get-id)
                            codex-ide-skills--items-by-id))))
    (codex-ide-session-list-put-mark
     (and (eq (car item) 'skill)
          (or (null applies) (funcall applies (cdr item))))
     character)))

(defun codex-ide-skills-mark ()
  "Mark the skill at point generically and advance."
  (interactive)
  (codex-ide-skills--mark-with-character ?>))

(defun codex-ide-skills-mark-enable ()
  "Mark the disabled skill at point for enabling and advance."
  (interactive)
  (codex-ide-skills--mark-with-character
   ?E (lambda (skill) (not (codex-ide-skills--enabled-p skill)))))

(defun codex-ide-skills-mark-disable ()
  "Mark the enabled skill at point for disabling and advance."
  (interactive)
  (codex-ide-skills--mark-with-character ?D #'codex-ide-skills--enabled-p))

(defun codex-ide-skills-unmark ()
  "Remove the mark at point and advance."
  (interactive)
  (codex-ide-session-list-put-mark t ?\s))

(defun codex-ide-skills--marks ()
  "Return marked row ids and characters in buffer order."
  (let (marks)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((mark (and (memq (char-after (line-beginning-position))
                                     '(?> ?E ?D))
                               (char-after (line-beginning-position))))
                    (id (tabulated-list-get-id)))
          (push (cons id mark) marks))
        (forward-line 1)))
    (nreverse marks)))

(defun codex-ide-skills--clear-marks (&optional ids)
  "Clear all marks, or only marks whose row ids occur in IDS."
  (let ((count 0))
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((id (tabulated-list-get-id))
                    ((or (null ids) (member id ids)))
                    ((memq (char-after (line-beginning-position)) '(?> ?E ?D))))
          (tabulated-list-put-tag " ")
          (setq count (1+ count)))
        (forward-line 1)))
    count))

(defun codex-ide-skills-unmark-all ()
  "Remove every mark from the skills list."
  (interactive)
  (let ((count (+ (codex-ide-skills--clear-marks)
                  (codex-ide-session-list-forget-hidden-marks))))
    (message "Cleared %d skill %s" count (if (= count 1) "mark" "marks"))))

(defun codex-ide-skills--column-value (skill column)
  "Return SKILL's full displayed value for COLUMN."
  (pcase column
    ('name (or (alist-get 'name skill) ""))
    ('availability
     (if (codex-ide-skills--enabled-p skill) "Available" "Disabled"))
    ('scope (codex-ide-skills--scope skill))
    ('description (codex-ide-skills--description skill))
    ('location (codex-ide-skills--location skill))))

(defun codex-ide-skills--mark-by-column (column label regexp)
  "Generically mark skills whose COLUMN named LABEL matches REGEXP."
  (let ((case-fold-search t) (count 0))
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((id (tabulated-list-get-id))
                    (record (gethash id codex-ide-skills--items-by-id))
                    ((eq (car record) 'skill))
                    ((string-match-p
                      regexp
                      (codex-ide-skills--column-value (cdr record) column))))
          (unless (eq (char-after (line-beginning-position)) ?>)
            (setq count (1+ count)))
          (tabulated-list-put-tag ">"))
        (forward-line 1)))
    (message "Marked %d Codex %s matching %s"
             count (if (= count 1) "skill" "skills") label)))

(defun codex-ide-skills--read-and-mark-column (column label)
  "Read a regexp and mark skills by COLUMN named LABEL."
  (codex-ide-skills--mark-by-column
   column label (read-regexp (format "Mark by %s regexp: " label))))

(defun codex-ide-skills-mark-by-name ()
  "Mark skills whose full name matches a regexp."
  (interactive)
  (codex-ide-skills--read-and-mark-column 'name "Name"))

(defun codex-ide-skills-mark-by-availability ()
  "Mark skills whose availability matches a regexp."
  (interactive)
  (codex-ide-skills--read-and-mark-column 'availability "Availability"))

(defun codex-ide-skills-mark-by-scope ()
  "Mark skills whose scope matches a regexp."
  (interactive)
  (codex-ide-skills--read-and-mark-column 'scope "Scope"))

(defun codex-ide-skills-mark-by-description ()
  "Mark skills whose description matches a regexp."
  (interactive)
  (codex-ide-skills--read-and-mark-column 'description "Description"))

(defun codex-ide-skills-mark-by-location ()
  "Mark skills whose full location matches a regexp."
  (interactive)
  (codex-ide-skills--read-and-mark-column 'location "Location"))

;;; Filters

(defun codex-ide-skills-filter-by-name ()
  "Show only skills whose full name matches a regexp."
  (interactive)
  (codex-ide-session-list-filter-by-column "Name"))

(defun codex-ide-skills-filter-by-availability ()
  "Show only skills whose availability matches a regexp."
  (interactive)
  (codex-ide-session-list-filter-by-column "Availability"))

(defun codex-ide-skills-filter-by-scope ()
  "Show only skills whose scope matches a regexp."
  (interactive)
  (codex-ide-session-list-filter-by-column "Scope"))

(defun codex-ide-skills-filter-by-description ()
  "Show only skills whose description matches a regexp."
  (interactive)
  (codex-ide-session-list-filter-by-column "Description"))

(defun codex-ide-skills-filter-by-location ()
  "Show only skills whose full location matches a regexp."
  (interactive)
  (codex-ide-session-list-filter-by-column "Location"))

;;; Operations

(defun codex-ide-skills--actions (marks &optional generic-action)
  "Return operations represented by MARKS.
When GENERIC-ACTION is non-nil, use it only for generic marks."
  (delq nil
        (mapcar
         (lambda (mark)
           (when-let* ((action
                        (if generic-action
                            (and (eq (cdr mark) ?>) generic-action)
                          (pcase (cdr mark) (?E 'enable) (?D 'disable))))
                       (record (gethash (car mark)
                                        codex-ide-skills--items-by-id))
                       ((eq (car record) 'skill)))
             (list action (car mark) (cdr record))))
         marks)))

(defun codex-ide-skills--confirm-actions (actions)
  "Return non-nil when the user confirms ACTIONS."
  (let ((enable-count (seq-count (lambda (action)
                                   (eq (car action) 'enable))
                                 actions))
        (disable-count (seq-count (lambda (action)
                                    (eq (car action) 'disable))
                                  actions)))
    (yes-or-no-p
     (format "%s%s? "
             (if (> enable-count 0)
                 (format "Enable %d %s"
                         enable-count
                         (if (= enable-count 1) "skill" "skills"))
               "")
             (if (> disable-count 0)
                 (format "%sdisable %d %s"
                         (if (> enable-count 0) " and " "")
                         disable-count
                         (if (= disable-count 1) "skill" "skills"))
               "")))))

(defun codex-ide-skills--refresh-completion-caches ()
  "Refresh skill mention caches for live non-query sessions."
  (dolist (session codex-ide--sessions)
    (when (and (not (codex-ide-session-query-only session))
               (process-live-p (codex-ide-session-process session)))
      (codex-ide-mention-refresh-skill-cache-after-change session))))

(defun codex-ide-skills--show-failures (failures)
  "Show skill operation FAILURES in a diagnostic buffer."
  (let ((buffer (get-buffer-create codex-ide-skills--operation-buffer-name)))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "Codex skill operations failed\n\n")
        (dolist (failure failures)
          (insert "Skill: " (car failure) "\n"
                  "Error: " (error-message-string (cdr failure)) "\n\n"))
        (insert "Failed rows remain marked. Refresh with g and retry.\n")
        (special-mode)))
    (display-buffer buffer)))

(defun codex-ide-skills--execute-actions (actions)
  "Confirm and execute skill ACTIONS."
  (when (codex-ide-skills--confirm-actions actions)
    (let ((session (codex-ide-skills--request-session)) succeeded failures)
      (dolist (action actions)
        (let* ((kind (nth 0 action))
               (id (nth 1 action))
               (skill (nth 2 action))
               (name (or (alist-get 'name skill) "Unnamed skill"))
               (path (codex-ide-skills--path skill)))
          (condition-case err
              (progn
                (unless path
                  (error "Skill has no configurable path"))
                (codex-ide--set-skill-enabled session path (eq kind 'enable))
                (push id succeeded))
            (error (push (cons name err) failures)))))
      (when succeeded
        (codex-ide-skills--clear-marks succeeded)
        (codex-ide-skills--refresh-completion-caches)
        (setq codex-ide-skills--force-reload t)
        (codex-ide-skills--refresh-list))
      (when failures
        (codex-ide-skills--show-failures (nreverse failures))))))

(defun codex-ide-skills-execute-marks ()
  "Execute all special enable and disable marks."
  (interactive)
  (let* ((marks (codex-ide-skills--marks))
         (actions (codex-ide-skills--actions marks)))
    (unless marks (user-error "No Codex skills marked"))
    (unless actions (user-error "No E or D marks to execute"))
    (codex-ide-skills--execute-actions actions)))

(defun codex-ide-skills--execute-current-action (kind)
  "Execute KIND for generic marks, or for the skill at point."
  (let ((actions (codex-ide-skills--actions
                  (codex-ide-skills--marks) kind)))
    (unless actions
      (let ((skill (codex-ide-skills--skill-at-point))
            (id (tabulated-list-get-id)))
        (setq actions (list (list kind id skill)))))
    (codex-ide-skills--execute-actions actions)))

(defun codex-ide-skills-enable ()
  "Enable generically marked skills, or the skill at point."
  (interactive)
  (codex-ide-skills--execute-current-action 'enable))

(defun codex-ide-skills-disable ()
  "Disable generically marked skills, or the skill at point."
  (interactive)
  (codex-ide-skills--execute-current-action 'disable))

(defun codex-ide-skills--goto-id (id)
  "Move to the row identified by ID and return non-nil on success."
  (when id
    (goto-char (point-min))
    (let (found)
      (while (and (not found) (not (eobp)))
        (if (equal (tabulated-list-get-id) id)
            (setq found t)
          (forward-line 1)))
      found)))

(defun codex-ide-skills--refresh-list ()
  "Refresh skills while preserving point, sorting, and marks."
  (let* ((id (tabulated-list-get-id))
         (line (line-number-at-pos))
         (column (current-column))
         (marks (codex-ide-session-list-capture-marks))
         (entries (funcall tabulated-list-entries)))
    (let ((tabulated-list-entries entries))
      (tabulated-list-print t))
    (unless (codex-ide-skills--goto-id id)
      (goto-char (point-min))
      (forward-line (1- (max 1 line))))
    (move-to-column column)
    (codex-ide-session-list-restore-marks marks)))

(defun codex-ide-skills-refresh (&optional _ignore-auto _noconfirm)
  "Force app-server to rescan skills and refresh the browser."
  (interactive)
  (setq codex-ide-skills--force-reload t)
  (codex-ide-skills--refresh-list))

(defun codex-ide-skills--run-event-refresh (buffer)
  "Refresh skills BUFFER after an app-server change event."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq codex-ide-skills--refresh-timer nil)
      (when (and (derived-mode-p 'codex-ide-skills-mode)
                 (get-buffer-window buffer 'visible))
        (condition-case err
            (codex-ide-skills-refresh)
          (error (message "Codex skills refresh failed: %s"
                          (error-message-string err))))))))

(defun codex-ide-skills--handle-session-event (event session _payload)
  "Schedule a refresh when SESSION reports skills EVENT."
  (when (and (eq event 'skills-changed)
             (or (null session)
                 (equal (codex-ide-session-directory session)
                        codex-ide-skills--directory))
             (not (timerp codex-ide-skills--refresh-timer)))
    (setq codex-ide-skills--refresh-timer
          (run-with-idle-timer
           0.1 nil #'codex-ide-skills--run-event-refresh (current-buffer)))))

(defun codex-ide-skills--setup-events ()
  "Subscribe the current skills buffer to skill-change events."
  (unless codex-ide-skills--event-listener
    (let ((buffer (current-buffer)))
      (setq codex-ide-skills--event-listener
            (lambda (event session payload)
              (when (buffer-live-p buffer)
                (with-current-buffer buffer
                  (codex-ide-skills--handle-session-event
                   event session payload)))))))
  (add-hook 'codex-ide-session-event-hook codex-ide-skills--event-listener)
  (add-hook 'kill-buffer-hook #'codex-ide-skills--teardown-events nil t)
  (add-hook 'change-major-mode-hook #'codex-ide-skills--teardown-events nil t))

(defun codex-ide-skills--teardown-events ()
  "Remove event subscriptions and timers for the current skills buffer."
  (when (timerp codex-ide-skills--refresh-timer)
    (cancel-timer codex-ide-skills--refresh-timer))
  (setq codex-ide-skills--refresh-timer nil)
  (when codex-ide-skills--event-listener
    (remove-hook 'codex-ide-session-event-hook codex-ide-skills--event-listener)
    (setq codex-ide-skills--event-listener nil))
  (remove-hook 'kill-buffer-hook #'codex-ide-skills--teardown-events t)
  (remove-hook 'change-major-mode-hook #'codex-ide-skills--teardown-events t))

;;;###autoload
(defun codex-ide-skills (&optional session)
  "Browse skills available to SESSION or the current project."
  (interactive)
  (setq session (or session
                    (codex-ide--get-default-session-for-current-buffer)))
  (let* ((directory
          (codex-ide--normalize-directory
           (or (and session (codex-ide-session-directory session))
               (codex-ide--get-working-directory))))
         (buffer
          (codex-ide-session-list--setup
           codex-ide-skills--buffer-name
           #'codex-ide-skills-mode
           [("Availability" 14 t)
            ("Name" 24 t)
            ("Scope" 10 t)
            ("Description" 42 t)
            ("Location" 36 t)]
           #'codex-ide-skills--entries
           #'ignore
           '("Name" . nil)
           (lambda ()
             (setq-local default-directory directory
                         codex-ide-skills--directory directory
                         codex-ide-skills--session session)))))
    (pop-to-buffer buffer)))

;;; Command menu

(codex-ide-help-define
 'codex-ide-skills-mode
 '(("Open"
    (codex-ide-skills-detail "details")
    (codex-ide-session-list-show-or-scroll-up "show details")
    (codex-ide-session-list-show-or-scroll-down "scroll details back")
    (codex-ide-skills-visit-source "visit source"))
   ("Mark"
    (codex-ide-skills-mark "mark")
    (codex-ide-skills-mark-enable "mark to enable")
    (codex-ide-skills-mark-disable "mark to disable")
    (codex-ide-skills-unmark "unmark")
    (codex-ide-skills-unmark-all "unmark all")
    (codex-ide-skills-execute-marks "act on marks"))
   ("Act now"
    (codex-ide-skills-enable "enable")
    (codex-ide-skills-disable "disable"))
   ("Filter"
    (codex-ide-skills-filter-by-name "name")
    (codex-ide-skills-filter-by-scope "scope")
    (codex-ide-skills-filter-by-availability "availability")
    (codex-ide-skills-filter-by-location "location")
    (codex-ide-skills-filter-by-description "description")
    (codex-ide-session-list-filter-marked "marked")
    (codex-ide-session-list-clear-filters "show all"))
   ("Mark by"
    (codex-ide-skills-mark-by-name "name")
    (codex-ide-skills-mark-by-scope "scope")
    (codex-ide-skills-mark-by-availability "availability")
    (codex-ide-skills-mark-by-location "location")
    (codex-ide-skills-mark-by-description "description"))))

(define-key codex-ide-skills-detail-mode-map (kbd "?") #'codex-ide-help)

(codex-ide-help-define
 'codex-ide-skills-detail-mode
 '(("Skill"
    (codex-ide-skills-visit-source "visit source"))))

(provide 'codex-ide-skills)

;;; codex-ide-skills.el ends here
