;;; codex-ide-mention.el --- Prompt mention completion for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; This module owns prompt mention completion for `$skill' and `@path'.
;; Mentions remain prompt text and are interpreted by Codex when the normal
;; prompt submission path sends a turn to app-server.

;;; Code:

(require 'cl-lib)
(require 'button)
(require 'project)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-core)
(require 'codex-ide-protocol)

(declare-function codex-ide-log-message "codex-ide-log" (session format-string &rest args))

(defgroup codex-ide-mention nil
  "Prompt mention completion for Codex IDE prompts."
  :group 'codex-ide)

(defconst codex-ide-mention--skill-sigil "$")
(defconst codex-ide-mention--path-sigil "@")

(defconst codex-ide-mention--providers
  '((skill :sigil "$" :implemented t)
    (file :sigil "@" :implemented t)
    (directory :sigil "@" :implemented t)
    (plugin :sigil "@" :implemented nil))
  "Mention providers known to the prompt mention layer.
The `skill', `file', and `directory' providers are implemented.  The plugin
entry reserves the remaining `@' provider shape without enabling it.")

(defconst codex-ide-mention--skills-cache-key :skills-list)
(defconst codex-ide-mention--skills-cache-errors-key :skills-list-errors)
(defconst codex-ide-mention--skills-cache-state-key :skills-list-state)
(defconst codex-ide-mention--skills-cache-token-key :skills-list-token)
(defconst codex-ide-mention--skills-cache-fetched-at-key
  :skills-list-fetched-at)
(defconst codex-ide-mention--binding-property
  'codex-ide-mention-binding
  "Text property used to remember a selected mention binding.")
(defconst codex-ide-mention--path-overlay-property
  'codex-ide-path-mention-overlay
  "Overlay property identifying active path mention styling.")
(defvar-local codex-ide-mention--refresh-overlays-after-undo-p nil
  "Non-nil when path overlays should be rebuilt after undo or redo.")
(defvar codex-ide-mention--switch-to-files-p nil
  "Non-nil when `@' requests file completion from the buffer picker.")
(defconst codex-ide-mention--common-env-vars
  '("PATH" "HOME" "USER" "SHELL" "PWD" "TMPDIR" "TEMP" "TMP" "LANG"
    "TERM" "XDG_CONFIG_HOME")
  "Environment variable names ignored by `$' mention parsing.")

(defun codex-ide-mention--current-session ()
  "Return the current Codex session for mention completion, or nil."
  (or (and (boundp 'codex-ide--session)
           (codex-ide-session-p codex-ide--session)
           codex-ide--session)
      (codex-ide--get-default-session-for-current-buffer)))

(defun codex-ide-mention--as-list (value)
  "Return VALUE as a list."
  (cond
   ((vectorp value) (append value nil))
   ((listp value) value)
   (t nil)))

(defun codex-ide-mention--skill-enabled-p (skill)
  "Return non-nil when SKILL should be offered in completion."
  (not (memq (alist-get 'enabled skill) '(nil :json-false))))

(defun codex-ide-mention--normalize-skills-response (result)
  "Return normalized skill cache data from app-server RESULT."
  (let (skills errors)
    (dolist (entry (codex-ide-mention--as-list
                    (alist-get 'data result)))
      (setq errors
            (append (codex-ide-mention--as-list
                     (alist-get 'errors entry))
                    errors))
      (dolist (skill (codex-ide-mention--as-list
                      (alist-get 'skills entry)))
        (when (and (stringp (alist-get 'name skill))
                   (not (string-empty-p (alist-get 'name skill))))
          (push skill skills))))
    (list :skills (nreverse skills)
          :errors (nreverse errors))))

(defun codex-ide-mention--store-skill-cache (session result)
  "Store app-server skills RESULT in SESSION metadata."
  (let* ((normalized (codex-ide-mention--normalize-skills-response result))
         (skills (plist-get normalized :skills))
         (errors (plist-get normalized :errors)))
    (codex-ide--session-metadata-put
     session
     codex-ide-mention--skills-cache-key
     skills)
    (codex-ide--session-metadata-put
     session
     codex-ide-mention--skills-cache-errors-key
     errors)
    (codex-ide--session-metadata-put
     session
     codex-ide-mention--skills-cache-state-key
     'ready)
    (codex-ide--session-metadata-put
     session
     codex-ide-mention--skills-cache-fetched-at-key
     (float-time))
    (codex-ide-log-message
     session
     "Skill completion cache refreshed: %d skills%s"
     (length skills)
     (if errors
         (format ", %d errors" (length errors))
       ""))))

(defun codex-ide-mention-refresh-skill-cache (&optional session force-reload)
  "Refresh SESSION's skill completion cache asynchronously.
When FORCE-RELOAD is non-nil, ask app-server to re-scan skills from disk."
  (setq session (or session (codex-ide-mention--current-session)))
  (when (and session
             (process-live-p (codex-ide-session-process session)))
    (let ((token (list 'skills-list (float-time))))
      (codex-ide--session-metadata-put
       session
       codex-ide-mention--skills-cache-token-key
       token)
      (codex-ide--session-metadata-put
       session
       codex-ide-mention--skills-cache-state-key
       'loading)
      (codex-ide-log-message
       session
       "Refreshing skill completion cache%s"
       (if force-reload " with forceReload" ""))
      (codex-ide--list-skills-async
       session
       force-reload
       (lambda (result error)
         (when (eq (codex-ide--session-metadata-get
                    session
                    codex-ide-mention--skills-cache-token-key)
                   token)
           (codex-ide--session-metadata-put
            session
            codex-ide-mention--skills-cache-token-key
            nil)
           (if error
               (progn
                 (codex-ide--session-metadata-put
                  session
                  codex-ide-mention--skills-cache-state-key
                  'error)
                 (codex-ide-log-message
                  session
                  "Skill completion cache refresh failed: %s"
                  (or (alist-get 'message error)
                      (format "%S" error))))
             (codex-ide-mention--store-skill-cache session result))))))))

(defun codex-ide-mention-invalidate-skill-cache (&optional session)
  "Mark SESSION's skill completion cache stale."
  (setq session (or session (codex-ide-mention--current-session)))
  (when session
    (codex-ide--session-metadata-put
     session
     codex-ide-mention--skills-cache-state-key
     'stale)))

(defun codex-ide-mention-refresh-skill-cache-after-change (&optional session)
  "Refresh SESSION's skill completion cache after a `skills/changed' event."
  (setq session (or session (codex-ide-mention--current-session)))
  (when session
    (codex-ide-mention-invalidate-skill-cache session)
    (codex-ide-mention-refresh-skill-cache session t)))

(defun codex-ide-mention--cached-skills (&optional session)
  "Return cached skills for SESSION, triggering a background fetch if needed."
  (setq session (or session (codex-ide-mention--current-session)))
  (when session
    (let ((state (codex-ide--session-metadata-get
                  session
                  codex-ide-mention--skills-cache-state-key)))
      (when (or (null state) (eq state 'stale))
        (codex-ide-mention-refresh-skill-cache
         session
         (eq state 'stale))))
    (codex-ide--session-metadata-get
     session
     codex-ide-mention--skills-cache-key)))

(defun codex-ide-mention--stored-skills (&optional session)
  "Return cached skills for SESSION without triggering a background fetch."
  (setq session (or session (codex-ide-mention--current-session)))
  (when session
    (codex-ide--session-metadata-get
     session
     codex-ide-mention--skills-cache-key)))

(defun codex-ide-mention--available-skills (&optional session)
  "Return enabled cached skills for SESSION."
  (seq-filter #'codex-ide-mention--skill-enabled-p
              (codex-ide-mention--cached-skills session)))

(defun codex-ide-mention--available-stored-skills (&optional session)
  "Return enabled cached skills for SESSION without triggering a fetch."
  (seq-filter #'codex-ide-mention--skill-enabled-p
              (codex-ide-mention--stored-skills session)))

(defun codex-ide-mention--skill-description (skill)
  "Return a completion annotation description for SKILL."
  (let ((interface (alist-get 'interface skill)))
    (or (and (listp interface)
             (alist-get 'shortDescription interface))
        (alist-get 'shortDescription skill)
        (alist-get 'description skill))))

(defun codex-ide-mention--skill-names (&optional session)
  "Return skill names available for `$' mention completion."
  (delete-dups
   (delq nil
         (mapcar (lambda (skill)
                   (alist-get 'name skill))
                 (copy-sequence
                  (codex-ide-mention--available-skills session))))))

(defun codex-ide-mention--skill-lookup (name &optional session)
  "Return the first cached skill named NAME for SESSION, or nil."
  (cl-find name
           (codex-ide-mention--available-skills session)
           :key (lambda (skill)
                  (alist-get 'name skill))
           :test #'string=))

(defun codex-ide-mention-read-skill (&optional session)
  "Read a skill mention for SESSION using native minibuffer completion."
  (setq session (or session (codex-ide-mention--current-session)))
  (let ((names (codex-ide-mention--skill-names session)))
    (if (null names)
        (progn
          (message "No skills available")
          nil)
      (let* ((table
              (lambda (string predicate action)
                (if (eq action 'metadata)
                    `(metadata
                      (category . codex-skill)
                      (annotation-function
                       . ,(lambda (name)
                            (when-let* ((skill
                                        (codex-ide-mention--skill-lookup
                                         name session))
                                       (description
                                        (codex-ide-mention--skill-description
                                         skill)))
                              (concat "  " description)))))
                  (complete-with-action action names string predicate))))
             (name (completing-read "Mention skill: " table nil t))
             (skill (codex-ide-mention--skill-lookup name session)))
        (when-let* ((path (and skill (codex-ide-mention--skill-path skill))))
          (list :sigil codex-ide-mention--skill-sigil
                :kind 'skill
                :name name
                :path path))))))

(defun codex-ide-mention-insert-skill (mention)
  "Insert selected skill MENTION at point with a stable binding."
  (let ((start (point))
        (name (plist-get mention :name)))
    (insert codex-ide-mention--skill-sigil name)
    (add-text-properties
     start
     (point)
     (list codex-ide-mention--binding-property
           (list :sigil codex-ide-mention--skill-sigil
                 :kind 'skill
                 :name name
                 :path (plist-get mention :path))))))

(defun codex-ide-mention--skill-path (skill)
  "Return SKILL's path, or nil."
  (let ((path (alist-get 'path skill)))
    (and (stringp path)
         (not (string-empty-p path))
         path)))

(defun codex-ide-mention--normalize-skill-path (path)
  "Return normalized skill PATH for comparisons."
  (and (stringp path)
       (string-remove-prefix "skill://" path)))

(defun codex-ide-mention--skill-path-p (path)
  "Return non-nil when PATH denotes a skill mention target."
  (and (stringp path)
       (not (string-empty-p path))
       (not (string-prefix-p "app://" path))
       (not (string-prefix-p "mcp://" path))
       (not (string-prefix-p "plugin://" path))))

(defun codex-ide-mention--skill-file-path-p (path)
  "Return non-nil when PATH has the expected on-disk skill file shape."
  (let ((normalized (codex-ide-mention--normalize-skill-path path)))
    (and (stringp normalized)
         (or (string-prefix-p "skill://" path)
             (and (file-name-absolute-p normalized)
                  (string= (file-name-nondirectory normalized)
                           "SKILL.md"))))))

(defun codex-ide-mention--known-skill-path-p (path session)
  "Return non-nil when PATH matches a cached skill path for SESSION."
  (let ((normalized (codex-ide-mention--normalize-skill-path path)))
    (and session
         (stringp normalized)
         (seq-some
          (lambda (skill)
            (when-let* ((skill-path (codex-ide-mention--skill-path skill)))
              (equal normalized
                     (codex-ide-mention--normalize-skill-path skill-path))))
          (codex-ide-mention--available-stored-skills session)))))

(defun codex-ide-mention--linked-skill-mention-p (mention &optional session)
  "Return non-nil when MENTION safely names a skill target."
  (let ((path (plist-get mention :path)))
    (and (equal (plist-get mention :sigil) codex-ide-mention--skill-sigil)
         (eq (plist-get mention :kind) 'skill)
         (codex-ide-mention--skill-path-p path)
         (or (codex-ide-mention--known-skill-path-p path session)
             (codex-ide-mention--skill-file-path-p path)))))

(defun codex-ide-mention--encoded-skill-mention-p (mention &optional session)
  "Return non-nil when MENTION is safe to decode as an encoded skill mention."
  (codex-ide-mention--linked-skill-mention-p mention session))

(defun codex-ide-mention--name-char-p (char)
  "Return non-nil when CHAR is valid in a mention name."
  (and char
       (or (and (>= char ?a) (<= char ?z))
           (and (>= char ?A) (<= char ?Z))
           (and (>= char ?0) (<= char ?9))
           (eq char ?_)
           (eq char ?-))))

(defun codex-ide-mention--common-env-var-p (name)
  "Return non-nil when NAME is a common environment variable."
  (member (upcase name) codex-ide-mention--common-env-vars))

(defun codex-ide-mention--skill-input-item (skill)
  "Return a structured app-server input item for SKILL."
  (when-let* ((name (alist-get 'name skill))
              (path (codex-ide-mention--skill-path skill)))
    `((type . "skill")
      (name . ,name)
      (path . ,path))))

(defun codex-ide-mention--mention-skill (mention)
  "Return a minimal skill alist for a path-specific MENTION."
  (when-let* ((name (plist-get mention :name))
              (path (plist-get mention :path)))
    `((name . ,name)
      (path . ,path)
      (enabled . t))))

(defun codex-ide-mention--path-root (&optional session)
  "Return the project root used for path mentions in SESSION."
  (setq session (or session (codex-ide-mention--current-session)))
  (let* ((directory (file-name-as-directory
                     (expand-file-name
                      (or (and session
                               (codex-ide-session-directory session))
                          default-directory))))
         (project (ignore-errors (project-current nil directory))))
    (file-name-as-directory
     (expand-file-name (if project (project-root project) directory)))))

(defun codex-ide-mention--buffer-path-entries (root)
  "Return file-backed buffer completion entries relative to ROOT.
Entries follow `buffer-list' recency order.  Remote paths are kept opaque so
collecting candidates never invokes a file handler."
  (let ((seen (make-hash-table :test #'equal))
        entries)
    (dolist (buffer (buffer-list))
      (when-let* ((path (buffer-local-value 'buffer-file-name buffer))
                  ((stringp path))
                  ((not (string-empty-p path))))
        (let* ((remote (file-remote-p path))
               (normalized (if remote path (expand-file-name path)))
               (candidate (if remote
                              path
                            (file-relative-name normalized root))))
          (unless (gethash normalized seen)
            (puthash normalized t seen)
            (push (list :candidate candidate
                        :path normalized
                        :buffer buffer
                        :modified (buffer-modified-p buffer)
                        :remote (and remote t))
                  entries)))))
    (nreverse entries)))

(defun codex-ide-mention--buffer-path-annotation (entry)
  "Return a completion annotation for buffer path ENTRY."
  (concat "  ["
          (plist-get entry :candidate)
          (if (plist-get entry :modified) ", modified" "")
          (if (plist-get entry :remote) ", remote" "")
          "]"))

(defun codex-ide-mention--switch-buffer-picker-to-files ()
  "Exit the buffer picker and request native file completion."
  (interactive)
  (setq codex-ide-mention--switch-to-files-p t)
  (exit-minibuffer))

(defun codex-ide-mention--buffer-picker-setup ()
  "Bind `@' to switch the active buffer picker to file completion."
  (local-set-key (kbd "@")
                 #'codex-ide-mention--switch-buffer-picker-to-files))

(defun codex-ide-mention--read-buffer-entry (entries &optional initial-path)
  "Read and return one of the file-backed buffer ENTRIES.
When INITIAL-PATH belongs to an entry, use its buffer as the default choice.
Return `files' when the user presses `@' to switch to file completion."
  (let* ((codex-ide-mention--switch-to-files-p nil)
         (initial-entry
          (and initial-path
               (seq-find (lambda (entry)
                           (equal initial-path (plist-get entry :path)))
                         entries)))
         (candidates (mapcar (lambda (entry)
                               (buffer-name (plist-get entry :buffer)))
                             entries))
         (completion-extra-properties
          (list
           :annotation-function
           (lambda (candidate)
             (when-let* ((entry (seq-find
                                 (lambda (item)
                                   (equal candidate
                                          (buffer-name
                                           (plist-get item :buffer))))
                                 entries)))
               (codex-ide-mention--buffer-path-annotation entry)))
           :display-sort-function #'identity
           :cycle-sort-function #'identity))
         (selected
          (minibuffer-with-setup-hook
              #'codex-ide-mention--buffer-picker-setup
            (completing-read "Mention buffer (@ for files): "
                             candidates nil t nil nil
                             (and initial-entry
                                  (buffer-name
                                   (plist-get initial-entry :buffer)))))))
    (if codex-ide-mention--switch-to-files-p
        'files
      (seq-find (lambda (entry)
                  (equal selected
                         (buffer-name (plist-get entry :buffer))))
                entries))))

(defun codex-ide-mention--read-file-path (root &optional initial-path)
  "Read a file or directory rooted at ROOT, seeded by INITIAL-PATH."
  (let* ((initial-input
          (and initial-path
               (if (file-remote-p initial-path)
                   initial-path
                 (file-relative-name initial-path root))))
         (selected (read-file-name "Mention file or directory: "
                                   root initial-path t initial-input))
         (path (if (file-remote-p selected)
                   selected
                 (expand-file-name selected root)))
         (kind (if (file-directory-p path) 'directory 'file))
         (name (file-relative-name path root)))
    (when (eq kind 'directory)
      (setq name (file-name-as-directory name)
            path (file-name-as-directory path)))
    (list :sigil codex-ide-mention--path-sigil
          :kind kind
          :name name
          :path path)))

(defun codex-ide-mention--buffer-entry-mention (entry)
  "Return a path mention for file-backed buffer ENTRY."
  (list :sigil codex-ide-mention--path-sigil
        :kind 'file
        :name (plist-get entry :candidate)
        :path (plist-get entry :path)
        :source 'buffer
        :buffer (plist-get entry :buffer)))

(defun codex-ide-mention-read-path (&optional session initial-path)
  "Read a buffer-backed or filesystem mention for SESSION.
The first picker contains file-backed buffers; pressing `@' there switches to
native file completion rooted at the project, including `..' navigation.
The returned mention name is relative to that root.
When INITIAL-PATH is non-nil, seed the minibuffer with that path so an existing
mention can be edited in place."
  (setq session (or session (codex-ide-mention--current-session)))
  (let* ((root (codex-ide-mention--path-root session))
         (default-directory root)
         (buffer-entries (codex-ide-mention--buffer-path-entries root)))
    (if (null buffer-entries)
        (codex-ide-mention--read-file-path root initial-path)
      (let ((entry (codex-ide-mention--read-buffer-entry
                    buffer-entries initial-path)))
        (if (eq entry 'files)
            (codex-ide-mention--read-file-path root initial-path)
          (codex-ide-mention--buffer-entry-mention entry))))))

(defun codex-ide-mention-boundary-p (&optional session)
  "Return non-nil when point starts a mention in SESSION.
This deliberately excludes ordinary in-word uses such as email addresses."
  (when-let* ((start (codex-ide-mention--input-start-position session)))
    (and (<= start (point))
         (or (= start (point))
             (let ((before (char-before)))
               (or (memq before '(?\s ?\t ?\n ?\r ?\( ?\[ ?\{))
                   (eq (char-syntax before) ?\s)))))))

(defalias 'codex-ide-mention-path-boundary-p
  #'codex-ide-mention-boundary-p)

(defun codex-ide-mention-open-path (button)
  "Open the file or directory represented by path mention BUTTON."
  (interactive (list (button-at (point))))
  (unless button
    (user-error "No path mention at point"))
  (let ((path (button-get button 'codex-ide-mention-path))
        (kind (button-get button 'codex-ide-mention-kind))
        (buffer (button-get button 'codex-ide-mention-buffer)))
    (cond
     ((buffer-live-p buffer)
      (pop-to-buffer buffer))
     ((eq kind 'directory)
      (dired path))
     (t
      (find-file path)))))

(defun codex-ide-mention--path-button-at-point ()
  "Return the path mention button at or immediately before point."
  (let ((button (or (button-at (point))
                    (and (> (point) (point-min))
                         (button-at (1- (point)))))))
    (and button
         (memq (button-get button 'codex-ide-mention-kind)
               '(file directory))
         button)))

(defun codex-ide-mention-path-at-point-p ()
  "Return non-nil when point is on or just after a path mention."
  (and (codex-ide-mention--path-button-at-point) t))

(defun codex-ide-mention--delete-path-overlays (start end)
  "Delete path mention styling overlays touching START through END."
  (dolist (overlay (overlays-in start end))
    (when (overlay-get overlay codex-ide-mention--path-overlay-property)
      (delete-overlay overlay))))

(defun codex-ide-mention-deactivate-path-overlays (start end)
  "Remove active path mention styling overlays between START and END."
  (codex-ide-mention--delete-path-overlays start end))

(defun codex-ide-mention--dissolve-path-buttons (buttons)
  "Remove path mention behavior and styling from BUTTONS."
  (when buttons
    (let ((inhibit-modification-hooks t))
      (dolist (button (delete-dups buttons))
        (when-let* ((button-start (button-start button))
                    (button-end (button-end button)))
          (codex-ide-mention--delete-path-overlays button-start button-end)
          (remove-text-properties
           button-start
           button-end
           (list codex-ide-mention--binding-property nil
                 'codex-ide-mention-path nil
                 'codex-ide-mention-kind nil
                 'codex-ide-mention-path-source nil
                 'codex-ide-mention-buffer nil
                 'action nil
                 'button nil
                 'category nil
                 'face nil
                 'follow-link nil
                 'help-echo nil
                 'insert-behind-hooks nil
                 'insert-in-front-hooks nil
                 'keymap nil
                 'modification-hooks nil
                 'mouse-face nil
                 'read-only nil
                 'front-sticky nil
                 'rear-nonsticky nil)))))))

(defun codex-ide-mention--path-modification-hook
    (start end &optional old-length)
  "Dissolve path mention metadata when its characters are edited.
START, END, and OLD-LENGTH follow the `modification-hooks' convention."
  ;; Wait until the after-change call so a rejected edit (for example, one
  ;; crossing the read-only prompt boundary) leaves the mention intact.
  (when old-length
    (let (buttons)
      (dolist (position (delete-dups
                         (delq nil
                               (list start
                                     (and (> start (point-min)) (1- start))
                                     (and (< end (point-max)) end)
                                     (and (> end (point-min)) (1- end))))))
        (when-let* ((button (button-at position)))
          (when (memq (button-get button 'codex-ide-mention-kind)
                      '(file directory))
            (push button buttons))))
      (codex-ide-mention--dissolve-path-buttons buttons))))

(defun codex-ide-mention--path-insertion-hook (start end)
  "Dissolve a path mention when text is inserted inside START and END.
Insertion immediately before or after the mention leaves it intact."
  (let ((left-button (and (> start (point-min))
                          (button-at (1- start))))
        (right-button (and (< end (point-max))
                           (button-at end))))
    (when (and left-button
               right-button
               (memq (button-get left-button 'codex-ide-mention-kind)
                     '(file directory))
               (memq (button-get right-button 'codex-ide-mention-kind)
                     '(file directory)))
      (codex-ide-mention--dissolve-path-buttons
       (list left-button right-button)))))

(defun codex-ide-mention--add-path-overlay (start end)
  "Add immediately visible path mention styling from START to END."
  (when (< start end)
    (let ((overlay (make-overlay start end nil t nil)))
      (overlay-put overlay codex-ide-mention--path-overlay-property t)
      (overlay-put overlay 'evaporate t)
      (overlay-put overlay 'face
                   '(codex-ide-path-mention-face
                     codex-ide-user-prompt-face))
      (overlay-put overlay 'priority 1)
      overlay)))

(defun codex-ide-mention-activate-path-overlays (start end)
  "Restore immediate path mention styling between START and END."
  (codex-ide-mention--delete-path-overlays start end)
  (let ((position start))
    (while (< position end)
      (if (get-text-property position 'codex-ide-mention-kind)
          (let ((next (or (next-single-property-change
                           position 'codex-ide-mention-kind nil end)
                          end)))
            (codex-ide-mention--add-path-overlay position next)
            (setq position next))
        (setq position
              (or (next-single-property-change
                   position 'codex-ide-mention-kind nil end)
                  end))))))

(defun codex-ide-mention--path-button-properties (binding)
  "Return clickable path mention button properties for BINDING."
  (let ((properties
         (list codex-ide-mention--binding-property binding
               'codex-ide-mention-path (plist-get binding :path)
               'codex-ide-mention-kind (plist-get binding :kind)
               'codex-ide-mention-path-source (plist-get binding :path-source)
               'codex-ide-mention-buffer (plist-get binding :buffer)
               'action #'codex-ide-mention-open-path
               'follow-link t
               'face 'codex-ide-path-mention-face
               'read-only t
               'front-sticky '(read-only)
               'help-echo (format "Open %s; type @ or use C-c C-e to replace"
                                  (plist-get binding :path))
               'insert-behind-hooks
               '(codex-ide-mention--path-insertion-hook)
               'insert-in-front-hooks
               '(codex-ide-mention--path-insertion-hook)
               'modification-hooks
               '(codex-ide-mention--path-modification-hook))))
    properties))

(defun codex-ide-mention--path-button-string (binding)
  "Return a clickable path mention string for BINDING."
  (let* ((properties (codex-ide-mention--path-button-properties binding))
         (button (apply #'make-text-button
                        (concat codex-ide-mention--path-sigil
                                (plist-get binding :name))
                        nil
                        properties)))
    ;; Keep the first outer edge writable.  The standard `default-button'
    ;; category already supplies `rear-nonsticky' as t, which keeps every
    ;; button property from leaking into text inserted after the token.
    (put-text-property 0 1 'front-sticky nil button)
    button))

(defun codex-ide-mention-insert-path (mention)
  "Insert MENTION as a clickable `@path' at point."
  (let* ((start (point))
         (buffer (plist-get mention :buffer))
         (binding (list :sigil codex-ide-mention--path-sigil
                        :kind (plist-get mention :kind)
                        :name (plist-get mention :name)
                        :path (plist-get mention :path))))
    (when buffer
      (setq binding (append binding
                            (list :path-source 'buffer :buffer buffer))))
    (insert (codex-ide-mention--path-button-string binding))
    (codex-ide-mention--add-path-overlay start (point))))

(defun codex-ide-mention--delete-path-button (button)
  "Delete the complete path mention represented by BUTTON."
  (when-let* ((start (button-start button))
              (end (button-end button)))
    (let ((inhibit-modification-hooks t)
          (inhibit-read-only t))
      (codex-ide-mention--delete-path-overlays start end)
      (delete-region start end)
      (goto-char start))
    t))

(defun codex-ide-mention-delete-path-backward-at-point ()
  "Delete the complete path mention immediately before or around point."
  (and (> (point) (point-min))
       (when-let* ((button (button-at (1- (point)))))
         (and (memq (button-get button 'codex-ide-mention-kind)
                    '(file directory))
              (> (point) (button-start button))
              (codex-ide-mention--delete-path-button button)))))

(defun codex-ide-mention-delete-path-forward-at-point ()
  "Delete the complete path mention at or around point."
  (when-let* ((button (button-at (point))))
    (and (memq (button-get button 'codex-ide-mention-kind)
               '(file directory))
         (codex-ide-mention--delete-path-button button))))

(defun codex-ide-mention-delete-path-at-point ()
  "Delete the complete path mention at or immediately before point."
  (when-let* ((button (codex-ide-mention--path-button-at-point)))
    (codex-ide-mention--delete-path-button button)))

(defun codex-ide-mention-delete-path-in-region (start end)
  "Delete the first complete path mention between START and END."
  (let ((position start)
        button)
    (while (and (< position end) (not button))
      (let ((candidate (button-at position)))
        (if (and candidate
                 (memq (button-get candidate 'codex-ide-mention-kind)
                       '(file directory)))
            (setq button candidate)
          (setq position
                (or (next-single-property-change
                     position 'codex-ide-mention-kind nil end)
                    end)))))
    (when button
      (codex-ide-mention--delete-path-button button))))

(defun codex-ide-mention-replace-path-at-point (&optional session)
  "Reselect the path mention at point for SESSION.
Return non-nil when a replacement was made.  Cancellation leaves the existing
mention unchanged."
  (when-let* ((button (codex-ide-mention--path-button-at-point))
              (start (button-start button))
              (end (button-end button))
              (path (button-get button 'codex-ide-mention-path))
              (mention (codex-ide-mention-read-path session path)))
    (atomic-change-group
      (let ((inhibit-modification-hooks t)
            (inhibit-read-only t))
        (codex-ide-mention--delete-path-overlays start end)
        (delete-region start end)
        (goto-char start)
        (codex-ide-mention-insert-path mention)))
    t))

(defun codex-ide-mention--history-path-encode (path)
  "Return PATH encoded for a history Markdown link target."
  (mapconcat
   (lambda (char)
     (if (memq char '(?% ?\( ?\) ?\s ?\t ?\n ?\r))
         (format "%%%02X" char)
       (char-to-string char)))
   path
   ""))

(defun codex-ide-mention--history-path-decode (path)
  "Return history Markdown link PATH with percent escapes decoded."
  (let ((index 0)
        (out ""))
    (while (< index (length path))
      (if (and (eq (aref path index) ?%)
               (< (+ index 2) (length path)))
          (let ((hex (substring path (1+ index) (+ index 3))))
            (if (string-match-p "\\`[[:xdigit:]][[:xdigit:]]\\'" hex)
                (setq out (concat out
                                  (char-to-string
                                   (string-to-number hex 16)))
                      index (+ index 3))
              (setq out (concat out "%")
                    index (1+ index))))
        (setq out (concat out (char-to-string (aref path index)))
              index (1+ index))))
    out))

(defun codex-ide-mention--skills-by-path (skills)
  "Return hash table mapping normalized skill paths to SKILLS."
  (let ((table (make-hash-table :test 'equal)))
    (dolist (skill skills)
      (when-let* ((path (codex-ide-mention--skill-path skill)))
        (puthash (codex-ide-mention--normalize-skill-path path)
                 skill
                 table)))
    table))

(defun codex-ide-mention--binding-at (text start name)
  "Return valid skill mention binding on TEXT at START for NAME, or nil."
  (let ((binding (get-text-property
                  start
                  codex-ide-mention--binding-property
                  text)))
    (when (and (consp binding)
               (equal (plist-get binding :sigil)
                      codex-ide-mention--skill-sigil)
               (eq (plist-get binding :kind) 'skill)
               (equal (plist-get binding :name) name)
               (codex-ide-mention--skill-path-p
                (plist-get binding :path)))
      binding)))

(defun codex-ide-mention--path-binding-at (text start)
  "Return a valid bound path mention in TEXT at START, or nil."
  (let* ((binding (get-text-property
                   start codex-ide-mention--binding-property text))
         (name (and (consp binding) (plist-get binding :name)))
         (end (and (stringp name) (+ start 1 (length name)))))
    (when (and (consp binding)
               (equal (plist-get binding :sigil)
                      codex-ide-mention--path-sigil)
               (memq (plist-get binding :kind) '(file directory))
               (file-name-absolute-p (plist-get binding :path))
               end
               (<= end (length text))
               (string= (substring-no-properties text start end)
                        (concat codex-ide-mention--path-sigil name)))
      (plist-put (copy-sequence binding) :end end))))

(defun codex-ide-mention--parse-linked-path-at (text start)
  "Return an encoded path mention at START in TEXT, or nil."
  (when (and (< (+ start 2) (length text))
             (eq (aref text start) ?\[)
             (eq (aref text (1+ start)) ?@))
    (let ((label-end (string-match "](" text (+ start 2))))
      (when label-end
        (let ((target-end (string-match ")" text (+ label-end 2))))
          (when target-end
            (let* ((name (substring text (+ start 2) label-end))
                   (target (substring text (+ label-end 2) target-end))
                   (kind (cond
                          ((string-prefix-p "codex-file:" target) 'file)
                          ((string-prefix-p "codex-directory:" target)
                           'directory)))
                   (prefix (and kind
                                (if (eq kind 'file)
                                    "codex-file:"
                                  "codex-directory:")))
                   (path (and prefix
                              (codex-ide-mention--history-path-decode
                               (string-remove-prefix prefix target)))))
              (when (and (not (string-empty-p name))
                         kind
                         (file-name-absolute-p path)
                         (or (eq kind 'file) (string-suffix-p "/" name)))
                (list :sigil codex-ide-mention--path-sigil
                      :kind kind
                      :name name
                      :path path
                      :start start
                      :end (1+ target-end))))))))))

(defun codex-ide-mention--parse-linked-mention-at (text start)
  "Return linked mention at START in TEXT, or nil.
The return value is a plist with :sigil, :kind, :name, :path, :start, and
:end.  Only linked skill mentions are parsed today."
  (when (and (< (1+ start) (length text))
             (eq (aref text start) ?\[)
             (eq (aref text (1+ start)) ?$))
    (let ((name-start (+ start 2))
          name-end)
      (when (and (< name-start (length text))
                 (codex-ide-mention--name-char-p
                  (aref text name-start)))
        (setq name-end (1+ name-start))
        (while (and (< name-end (length text))
                    (codex-ide-mention--name-char-p
                     (aref text name-end)))
          (setq name-end (1+ name-end)))
        (when (and (< name-end (length text))
                   (eq (aref text name-end) ?\]))
          (let ((path-start (1+ name-end)))
            (while (and (< path-start (length text))
                        (memq (aref text path-start) '(?\s ?\t ?\n ?\r)))
              (setq path-start (1+ path-start)))
            (when (and (< path-start (length text))
                       (eq (aref text path-start) ?\())
              (let ((path-end (1+ path-start)))
                (while (and (< path-end (length text))
                            (not (eq (aref text path-end) ?\))))
                  (setq path-end (1+ path-end)))
                (when (and (< path-end (length text))
                           (eq (aref text path-end) ?\)))
                  (let ((path (string-trim
                               (substring text (1+ path-start) path-end))))
                    (unless (string-empty-p path)
                      (list :sigil codex-ide-mention--skill-sigil
                            :kind 'skill
                            :name (substring text name-start name-end)
                            :path (codex-ide-mention--history-path-decode
                                   path)
                            :start start
                            :end (1+ path-end)))))))))))))

(defun codex-ide-mention--collect-mentions (text &optional session)
  "Return supported mentions found in TEXT.
Mentions are represented as plists.  The parser follows Codex TUI mention
syntax for plain `$name' and linked `[$name](path)' skill mentions.  Future
Selected `@' file and directory mentions are recognized by their binding.
SESSION is used to distinguish linked skill mentions from ordinary Markdown
links whose labels happen to start with `$'."
  (let ((index 0)
        mentions)
    (while (< index (length text))
      (let ((char (aref text index)))
        (cond
         ((and (eq char ?\[)
               (codex-ide-mention--parse-linked-path-at text index))
          (let ((mention (codex-ide-mention--parse-linked-path-at text index)))
            (push (plist-put mention :source 'binding) mentions)
            (setq index (plist-get mention :end))))
         ((and (eq char ?\[)
               (codex-ide-mention--parse-linked-mention-at text index))
          (let ((mention (codex-ide-mention--parse-linked-mention-at
                          text
                          index)))
            (when (codex-ide-mention--linked-skill-mention-p
                   mention
                   session)
              (push (plist-put mention :source 'linked) mentions))
            (setq index (plist-get mention :end))))
         ((eq char ?@)
          (if-let* ((binding (codex-ide-mention--path-binding-at text index)))
              (progn
                (push (append binding
                              (list :binding binding
                                    :source 'binding
                                    :start index))
                      mentions)
                (setq index (plist-get binding :end)))
            (setq index (1+ index))))
         ((eq char ?$)
          (let ((name-start (1+ index)))
            (if (or (>= name-start (length text))
                    (not (codex-ide-mention--name-char-p
                          (aref text name-start))))
                (setq index (1+ index))
              (let ((name-end (1+ name-start)))
                (while (and (< name-end (length text))
                            (codex-ide-mention--name-char-p
                             (aref text name-end)))
                  (setq name-end (1+ name-end)))
                (let ((name (substring-no-properties
                             (substring text name-start name-end))))
                  (let ((binding
                         (codex-ide-mention--binding-at
                          text
                          index
                          name)))
                    (unless (and (not binding)
                                 (codex-ide-mention--common-env-var-p name))
                      (push (list :sigil codex-ide-mention--skill-sigil
                                  :kind 'skill
                                  :name name
                                  :path (plist-get binding :path)
                                  :binding binding
                                  :source (if binding 'binding 'plain)
                                  :start index
                                  :end name-end)
                            mentions))))
                (setq index name-end)))))
         (t
          (setq index (1+ index))))))
    (nreverse mentions)))

(defun codex-ide-mention--session-input-with-properties (session prompt)
  "Return SESSION's current input with text properties when it matches PROMPT."
  (when-let* ((start (codex-ide-mention--input-start-position session))
              (end (codex-ide-mention--input-end-position session))
              (buffer (and session (codex-ide-session-buffer session))))
    (when (and (buffer-live-p buffer)
               (<= start end))
      (with-current-buffer buffer
        (let ((text (codex-ide-mention--string-trim-right
                     (buffer-substring start end))))
          (when (string= (substring-no-properties text) prompt)
            text))))))

(defun codex-ide-mention--string-trim-right (text)
  "Return TEXT without trailing whitespace, preserving text properties."
  (if (string-match "[[:space:]\n\r\t]+\\'" text)
      (substring text 0 (match-beginning 0))
    text))

(defun codex-ide-mention--source-text (prompt &optional session)
  "Return PROMPT with mention binding properties when available."
  (or (and session
           (codex-ide-mention--session-input-with-properties
            session
            prompt))
      prompt))

(defun codex-ide-mention--resolve-mentions (mentions skills)
  "Resolve MENTIONS against SKILLS using Codex TUI ordering semantics."
  (let* ((skills-by-path (codex-ide-mention--skills-by-path skills))
         (seen-paths (make-hash-table :test 'equal))
         (seen-names (make-hash-table :test 'equal))
         (binding-names (make-hash-table :test 'equal))
         (linked-paths (make-hash-table :test 'equal))
         linked-mentions
         (plain-names (make-hash-table :test 'equal))
         resolved)
    (dolist (mention mentions)
      (pcase (plist-get mention :source)
        ('binding
         (let* ((name (plist-get mention :name))
                (mention-path (plist-get mention :path))
                (path (codex-ide-mention--normalize-skill-path
                       mention-path))
                (skill (and path (gethash path skills-by-path)))
                (resolved-skill
                 (or skill
                     (codex-ide-mention--mention-skill mention)))
                (skill-path (or (codex-ide-mention--skill-path skill)
                                mention-path)))
           (when name
             (puthash name t binding-names))
           (when (and resolved-skill skill-path)
             (let ((normalized (codex-ide-mention--normalize-skill-path
                                skill-path)))
               (unless (gethash normalized seen-paths)
                 (puthash normalized t seen-paths)
                 (when-let* ((skill-name (alist-get 'name resolved-skill)))
                   (puthash skill-name t seen-names))
                 (push resolved-skill resolved))))))
        ('linked
         (when-let* ((mention-path (plist-get mention :path))
                     (path (codex-ide-mention--normalize-skill-path
                            mention-path)))
           (unless (gethash path linked-paths)
             (push mention linked-mentions))
           (puthash path t linked-paths)))
        (_
         (puthash (plist-get mention :name) t plain-names))))
    (dolist (skill skills)
      (when-let* ((path (codex-ide-mention--skill-path skill))
                  (normalized (codex-ide-mention--normalize-skill-path
                               path)))
        (when (and (gethash normalized linked-paths)
                   (not (gethash normalized seen-paths)))
          (puthash normalized t seen-paths)
          (puthash (alist-get 'name skill) t seen-names)
          (push skill resolved))))
    (dolist (mention (nreverse linked-mentions))
      (when-let* ((mention-path (plist-get mention :path))
                  (normalized (codex-ide-mention--normalize-skill-path
                               mention-path))
                  (skill (codex-ide-mention--mention-skill mention)))
        (unless (gethash normalized seen-paths)
          (puthash normalized t seen-paths)
          (when-let* ((skill-name (alist-get 'name skill)))
            (puthash skill-name t seen-names))
          (push skill resolved))))
    (dolist (skill skills)
      (let ((name (alist-get 'name skill))
            (path (codex-ide-mention--skill-path skill)))
        (when (and name
                   path
                   (gethash name plain-names)
                   (not (gethash name binding-names))
                   (not (gethash name seen-names))
                   (not (gethash
                         (codex-ide-mention--normalize-skill-path path)
                         seen-paths)))
          (puthash name t seen-names)
          (puthash (codex-ide-mention--normalize-skill-path path)
                   t
                   seen-paths)
          (push skill resolved))))
    (nreverse resolved)))

(defun codex-ide-mention-input-items (prompt &optional session)
  "Return structured app-server input items for supported mentions in PROMPT.
Only `$' skill mentions produce input items today."
  (let* ((source (codex-ide-mention--source-text prompt session))
         (mentions (seq-filter
                    (lambda (mention)
                      (eq (plist-get mention :kind) 'skill))
                    (codex-ide-mention--collect-mentions source session)))
         (skills (codex-ide-mention--available-stored-skills session)))
    (vconcat
     (delq nil
           (mapcar #'codex-ide-mention--skill-input-item
                   (codex-ide-mention--resolve-mentions
                    mentions
                    skills))))))

(defun codex-ide-mention-encode-history (prompt &optional session)
  "Encode bound mentions in PROMPT for persistent history."
  (let* ((source (codex-ide-mention--source-text prompt session))
         (mentions (seq-filter
                    (lambda (mention)
                      (eq (plist-get mention :source) 'binding))
                    (codex-ide-mention--collect-mentions source session)))
         (text (substring-no-properties source)))
    (dolist (mention (reverse mentions))
      (let ((start (plist-get mention :start))
            (end (plist-get mention :end))
            (name (plist-get mention :name))
            (path (plist-get mention :path)))
        (setq text
              (concat
               (substring text 0 start)
               (if (memq (plist-get mention :kind) '(file directory))
                   (format "[@%s](codex-%s:%s)"
                           name
                           (symbol-name (plist-get mention :kind))
                           (codex-ide-mention--history-path-encode path))
                 (format "[%s%s](%s)"
                         (plist-get mention :sigil)
                         name
                         (codex-ide-mention--history-path-encode path)))
               (substring text end)))))
    text))

(defun codex-ide-mention-decode-history (prompt &optional session)
  "Decode linked mentions in PROMPT and restore binding properties.
Only links identified as encoded skill or path mentions are decoded.
User-authored Markdown links are preserved."
  (let ((index 0)
        (last 0)
        (out ""))
    (while (< index (length prompt))
      (let* ((path-mention
              (and (eq (aref prompt index) ?\[)
                   (codex-ide-mention--parse-linked-path-at prompt index)))
             (mention
              (or path-mention
                  (and (eq (aref prompt index) ?\[)
                       (codex-ide-mention--parse-linked-mention-at
                        prompt
                        index)))))
        (if (and mention
                 (or path-mention
                     (codex-ide-mention--encoded-skill-mention-p
                      mention
                      session)))
            (let* ((name (plist-get mention :name))
                   (path (plist-get mention :path))
                   (kind (plist-get mention :kind))
                   (visible
                    (if path-mention
                        (codex-ide-mention--path-button-string
                         (list :sigil codex-ide-mention--path-sigil
                               :kind kind
                               :name name
                               :path path))
                      (concat "$" name))))
              (setq out (concat out (substring prompt last index)))
              (unless path-mention
                (add-text-properties
                 0
                 (length visible)
                 (list codex-ide-mention--binding-property
                       (list :sigil codex-ide-mention--skill-sigil
                             :kind 'skill
                             :name name
                             :path path))
                 visible))
              (setq out (concat out visible)
                    index (plist-get mention :end)
                    last index))
          (setq index (1+ index)))))
    (concat out (substring prompt last))))

(defun codex-ide-mention--parse (prompt)
  "Parse PROMPT as a leading `$' skill mention.
Return nil when PROMPT does not begin with `$' after trimming outer
whitespace.  Otherwise return a plist with :name, :display, and :extra."
  (let ((text (string-trim prompt)))
    (when (string-prefix-p "$" text)
      (if (string-match "\\`\\$\\([^[:space:]]*\\)\\([[:space:]\n].*\\)?\\'" text)
          (let ((name (match-string 1 text))
                (extra (string-trim (or (match-string 2 text) ""))))
            (list :name name
                  :display (concat "$" name)
                  :extra extra))
        (list :name ""
              :display "$"
              :extra "")))))

(defun codex-ide-mention-prompt-p (prompt)
  "Return non-nil when PROMPT begins with a `$' skill marker."
  (and (codex-ide-mention--parse prompt) t))

(defun codex-ide-mention-exact-p (prompt &optional session)
  "Return non-nil when PROMPT is exactly a known `$' skill mention."
  (when-let* ((parsed (codex-ide-mention--parse prompt)))
    (let ((name (plist-get parsed :name))
          (extra (plist-get parsed :extra)))
      (and (not (string-empty-p name))
           (string-empty-p extra)
           (codex-ide-mention--skill-lookup name session)))))

(defun codex-ide-mention--input-end-position (session)
  "Return SESSION's active prompt input end position, or nil."
  (when-let* ((marker (and session
                           (codex-ide--session-metadata-get
                            session
                            :input-end-marker)))
              (buffer (and session (codex-ide-session-buffer session))))
    (when (and (buffer-live-p buffer)
               (markerp marker)
               (eq (marker-buffer marker) buffer))
      (marker-position marker))))

(defun codex-ide-mention--input-start-position (session)
  "Return SESSION's active prompt input start position, or nil."
  (when-let* ((marker (and session
                           (codex-ide-session-input-start-marker session)))
              (buffer (and session (codex-ide-session-buffer session))))
    (when (and (buffer-live-p buffer)
               (markerp marker)
               (eq (marker-buffer marker) buffer))
      (marker-position marker))))

(provide 'codex-ide-mention)

;;; codex-ide-mention.el ends here
