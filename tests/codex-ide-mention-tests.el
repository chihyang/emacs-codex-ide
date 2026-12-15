;;; codex-ide-mention-tests.el --- Tests for codex-ide prompt mentions -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for `codex-ide-mention'.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'codex-ide)
(require 'codex-ide-mention)
(require 'codex-ide-test-fixtures)

(defun codex-ide-mention-test--skill
    (name description &optional enabled short-description)
  "Return a test skill named NAME with DESCRIPTION, as listings convert it.
ENABLED and SHORT-DESCRIPTION are as in `codex-ide-mention-test--raw-skill'."
  (codex-ide-protocol-payloads-skill
   (codex-ide-mention-test--raw-skill
    name description enabled short-description)
   nil))

(defun codex-ide-mention-test--raw-skill
    (name description &optional enabled short-description)
  "Return a test skill named NAME with DESCRIPTION.
When ENABLED is nil, the skill is disabled.  SHORT-DESCRIPTION, when non-nil,
is used as the app-server interface short description."
  `((name . ,name)
    (description . ,description)
    (enabled . ,(if enabled t :json-false))
    (path . ,(format "/tmp/%s/SKILL.md" name))
    (scope . "user")
    ,@(when short-description
        `((interface . ((shortDescription . ,short-description)))))))

(defun codex-ide-mention-test--binding (name path)
  "Return a generic skill mention binding for NAME at PATH."
  (list :sigil "$"
        :kind 'skill
        :name name
        :path path))

(ert-deftest codex-ide-mention-provider-shape-reflects-implemented-paths ()
  (let ((file-provider (alist-get 'file codex-ide-mention--providers))
        (directory-provider (alist-get 'directory codex-ide-mention--providers))
        (plugin-provider (alist-get 'plugin codex-ide-mention--providers)))
    (should (equal (plist-get file-provider :sigil) "@"))
    (should (plist-get file-provider :implemented))
    (should (equal (plist-get directory-provider :sigil) "@"))
    (should (plist-get directory-provider :implemented))
    (should (equal (plist-get plugin-provider :sigil) "@"))
    (should-not (plist-get plugin-provider :implemented))))

(ert-deftest codex-ide-mention-reads-skills-with-native-annotated-completion ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session))
        candidates annotation category)
    (codex-ide--session-metadata-put
     session
     :skills-list
     (list (codex-ide-mention-test--skill
            "imagegen" "Generate images." t)))
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _)
                 (setq candidates (all-completions "" collection))
                 (let ((metadata (completion-metadata "" collection nil)))
                   (setq category
                         (completion-metadata-get metadata 'category))
                   (setq annotation
                         (funcall (completion-metadata-get
                                   metadata 'annotation-function)
                                  "imagegen")))
                 "imagegen")))
      (let ((mention (codex-ide-mention-read-skill session)))
        (should (equal candidates '("imagegen")))
        (should (eq category 'codex-skill))
        (should (equal annotation "  Generate images."))
        (should (eq (plist-get mention :kind) 'skill))
        (should (equal (plist-get mention :name) "imagegen"))
        (should (equal (plist-get mention :path)
                       "/tmp/imagegen/SKILL.md"))))))

(ert-deftest codex-ide-mention-pathless-skill-completes-and-resolves ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session))
        (expected '((:type skill :name "example:review" :reference (review 7))))
        annotation hint)
    (codex-ide--session-metadata-put
     session :skills-list
     '((:name "example:review" :enabled t :reference (review 7)
        :argument-hint "<file>" :description "Review a file.")))
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt table &rest _)
                 (setq annotation
                       (funcall (completion-metadata-get
                                 (completion-metadata "" table nil)
                                 'annotation-function)
                                "example:review"))
                 "example:review"))
              ((symbol-function 'message)
               (lambda (format &rest args)
                 (setq hint (apply #'format format args)))))
      (with-temp-buffer
        (codex-ide-mention-insert-skill
         (codex-ide-mention-read-skill session))
        (insert " src.el")
        (should (equal annotation "  <file>  Review a file."))
        (should (equal hint "$example:review <file>"))
        (let ((prompt (buffer-string)))
          (should (equal (codex-ide-mention-input-items prompt) expected))
          (should (equal (codex-ide-mention-encode-history prompt)
                         "$example:review src.el"))
          (should (equal (codex-ide-mention-input-items
                          (substring-no-properties prompt) session)
                         expected)))))))

(ert-deftest codex-ide-mention-inserts-skill-with-binding ()
  (with-temp-buffer
    (codex-ide-mention-insert-skill
     '(:kind skill :name "imagegen" :path "/tmp/imagegen/SKILL.md"))
    (should (equal (buffer-string) "$imagegen"))
    (let ((binding (get-text-property
                    (point-min) codex-ide-mention--binding-property)))
      (should (eq (plist-get binding :kind) 'skill))
      (should (equal (plist-get binding :name) "imagegen"))
      (should (equal (plist-get binding :path)
                     "/tmp/imagegen/SKILL.md")))))

(ert-deftest codex-ide-mention-uses-native-file-reader-with-parent-navigation ()
  (let* ((root (file-name-as-directory (make-temp-file "codex-paths-" t)))
         (session (make-codex-ide-session :directory root))
         (parent (file-name-directory (directory-file-name root)))
         reader-args)
    (unwind-protect
        (cl-letf (((symbol-function 'codex-ide-mention--buffer-path-entries)
                   (lambda (_) nil))
                  ((symbol-function 'read-file-name)
                   (lambda (prompt directory default must-match &rest _)
                     (setq reader-args
                           (list prompt directory default must-match))
                     "../")))
          (let ((mention (codex-ide-mention-read-path session)))
            (should (equal reader-args
                           (list "Mention file or directory: " root nil t)))
            (should (eq (plist-get mention :kind) 'directory))
            (should (equal (plist-get mention :name) "../"))
            (should (equal (plist-get mention :path) parent))))
      (delete-directory root t))))

(ert-deftest codex-ide-mention-file-reader-starts-in-session-directory ()
  ;; A project backend may claim a far larger root, as Projectile does with
  ;; a home directory holding a package.json; the picker ignores it.
  (let* ((root (file-name-as-directory (make-temp-file "codex-paths-" t)))
         (session (make-codex-ide-session :directory root))
         reader-directory)
    (unwind-protect
        (cl-letf (((symbol-function 'project-current)
                   (lambda (&rest _) (cons 'transient "~/")))
                  ((symbol-function 'codex-ide-mention--buffer-path-entries)
                   (lambda (_) nil))
                  ((symbol-function 'read-file-name)
                   (lambda (_prompt directory &rest _)
                     (setq reader-directory directory)
                     "a.el")))
          (let ((mention (codex-ide-mention-read-path session)))
            (should (equal reader-directory root))
            (should (equal (plist-get mention :name) "a.el"))))
      (delete-directory root t))))

(ert-deftest codex-ide-mention-file-reader-seeds-existing-path ()
  (let* ((root (file-name-as-directory (make-temp-file "codex-paths-" t)))
         (session (make-codex-ide-session :directory root))
         (initial-path (expand-file-name "src/old.el" root))
         reader-args)
    (unwind-protect
        (cl-letf (((symbol-function 'codex-ide-mention--buffer-path-entries)
                   (lambda (_) nil))
                  ((symbol-function 'read-file-name)
                   (lambda (prompt directory default must-match initial)
                     (setq reader-args
                           (list prompt directory default must-match initial))
                     "src/new.el")))
          (let ((mention (codex-ide-mention-read-path session initial-path)))
            (should
             (equal reader-args
                    (list "Mention file or directory: "
                          root initial-path t "src/old.el")))
            (should (equal (plist-get mention :name) "src/new.el"))
            (should (equal (plist-get mention :path)
                           (expand-file-name "src/new.el" root)))))
      (delete-directory root t))))

(ert-deftest codex-ide-mention-buffer-reader-uses-buffer-name-and-path ()
  (let* ((root (file-name-as-directory (make-temp-file "codex-paths-" t)))
         (session (make-codex-ide-session :directory root))
         (buffer (generate-new-buffer "open.el"))
         prompt candidates category sorted annotation)
    (unwind-protect
        (progn
          (with-current-buffer buffer
            (setq-local buffer-file-name (expand-file-name "src/open.el" root))
            (set-buffer-modified-p t))
          (cl-letf (((symbol-function 'buffer-list) (lambda () (list buffer)))
                    ((symbol-function 'completing-read)
                     (lambda (actual-prompt collection &rest _)
                       (setq prompt actual-prompt
                             candidates (all-completions "" collection)
                             category (completion-metadata-get
                                       (completion-metadata "" collection nil)
                                       'category)
                             sorted
                             (funcall
                              (plist-get completion-extra-properties
                                         :display-sort-function)
                              '("other.el" "open.el"))
                             annotation
                             (funcall
                              (plist-get completion-extra-properties
                                         :annotation-function)
                              "open.el"))
                       "open.el")))
            (let ((mention (codex-ide-mention-read-path session)))
              (should (equal prompt "Mention buffer (@ for files): "))
              (should (equal candidates '("open.el")))
              ;; Candidates are buffer names, for UIs that act by category.
              (should (eq category 'buffer))
              (should (equal sorted '("other.el" "open.el")))
              (should (equal annotation "  [src/open.el, modified]"))
              (should (eq (plist-get mention :kind) 'file))
              (should (eq (plist-get mention :source) 'buffer))
              (should (eq (plist-get mention :buffer) buffer))
              (should (equal (plist-get mention :path)
                             (expand-file-name "src/open.el" root))))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (set-buffer-modified-p nil))
        (kill-buffer buffer))
      (delete-directory root t))))

(ert-deftest codex-ide-mention-buffer-reader-switches-to-native-files ()
  (let* ((root (file-name-as-directory (make-temp-file "codex-paths-" t)))
         (session (make-codex-ide-session :directory root))
         (initial-path (expand-file-name "src/old.el" root))
         reader-args)
    (unwind-protect
        (cl-letf (((symbol-function 'codex-ide-mention--buffer-path-entries)
                   (lambda (_)
                     '((:candidate "open.el" :path "/tmp/open.el"))))
                  ((symbol-function 'codex-ide-mention--read-buffer-entry)
                   (lambda (_entries actual-initial-path)
                     (should (equal actual-initial-path initial-path))
                     'files))
                  ((symbol-function 'read-file-name)
                   (lambda (prompt directory default must-match initial)
                     (setq reader-args
                           (list prompt directory default must-match initial))
                     "README.md")))
          (let ((mention (codex-ide-mention-read-path session initial-path)))
            (should (equal reader-args
                           (list "Mention file or directory: "
                                 root initial-path t "src/old.el")))
            (should (equal (plist-get mention :name) "README.md"))
            (should (equal (plist-get mention :path)
                           (expand-file-name "README.md" root)))))
      (delete-directory root t))))

(ert-deftest codex-ide-mention-buffer-picker-binds-at-to-file-switch ()
  (with-temp-buffer
    (use-local-map (make-sparse-keymap))
    (codex-ide-mention--buffer-picker-setup)
    (should (eq (key-binding (kbd "@"))
                #'codex-ide-mention--switch-buffer-picker-to-files))))

(ert-deftest codex-ide-mention-buffer-picker-second-at-is-not-inserted ()
  (with-temp-buffer
    (insert "unchanged")
    (let ((codex-ide-mention--switch-to-files-p nil)
          exited)
      (cl-letf (((symbol-function 'exit-minibuffer)
                 (lambda () (setq exited t))))
        (codex-ide-mention--switch-buffer-picker-to-files))
      (should exited)
      (should codex-ide-mention--switch-to-files-p)
      (should (equal (buffer-string) "unchanged")))))

(ert-deftest codex-ide-mention-remote-buffer-candidate-avoids-file-io ()
  (let* ((root (file-name-as-directory (make-temp-file "codex-paths-" t)))
         (session (make-codex-ide-session :directory root))
         (buffer (generate-new-buffer "remote.el"))
         (remote-path "/ssh:host:/project/remote.el")
         (original-file-directory-p (symbol-function 'file-directory-p))
         directory-probes)
    (unwind-protect
        (progn
          (with-current-buffer buffer
            (setq-local buffer-file-name remote-path))
          (cl-letf (((symbol-function 'buffer-list) (lambda () (list buffer)))
                    ((symbol-function 'completing-read)
                     (lambda (_prompt collection &rest _)
                       (should (equal (all-completions "" collection)
                                      '("remote.el")))
                       "remote.el"))
                    ((symbol-function 'file-directory-p)
                     (lambda (path)
                       (push path directory-probes)
                       (funcall original-file-directory-p path))))
            (let ((mention (codex-ide-mention-read-path session)))
              (should (eq (plist-get mention :source) 'buffer))
              (should (eq (plist-get mention :buffer) buffer))
              (should (equal (plist-get mention :name) remote-path))
              (should (equal (plist-get mention :path) remote-path))
              (should-not (member remote-path directory-probes)))))
      (when (buffer-live-p buffer)
        (kill-buffer buffer))
      (delete-directory root t))))

(ert-deftest codex-ide-mention-inserts-clickable-file-path ()
  (with-temp-buffer
    (let ((path "/tmp/project/README.md"))
      (codex-ide-mention-insert-path
       (list :kind 'file :name "README.md" :path path))
      (should (equal (buffer-string) "@README.md"))
      (let ((button (button-at (point-min)))
            (binding (get-text-property
                      (point-min) codex-ide-mention--binding-property)))
        (should button)
        (should (eq (button-get button 'action)
                    #'codex-ide-mention-open-path))
        (should (eq (plist-get binding :kind) 'file))
        (should (equal (plist-get binding :path) path))
        (should (eq (get-text-property (point-min) 'face)
                    'codex-ide-path-mention-face))))))

(ert-deftest codex-ide-mention-path-stays-visible-through-prompt-overlay ()
  (with-temp-buffer
    (codex-ide-mention-insert-path
     '(:kind file :name "README.md" :path "/tmp/project/README.md"))
    (insert " trailing text")
    (let ((prompt-overlay (make-overlay (point-min) (point-max))))
      (overlay-put prompt-overlay 'face 'codex-ide-user-prompt-face)
      (should (equal (get-char-property (point-min) 'face)
                     '(codex-ide-path-mention-face
                       codex-ide-user-prompt-face)))
      (should (eq (get-char-property
                   (+ (point-min) (length "@README.md"))
                   'face)
                  'codex-ide-user-prompt-face))
      (should-not (get-text-property
                   (+ (point-min) (length "@README.md"))
                   'codex-ide-mention-kind)))))

(ert-deftest codex-ide-mention-allows-text-before-path ()
  (with-temp-buffer
    (codex-ide-mention-insert-path
     '(:kind file :name "README.md" :path "/tmp/project/README.md"))
    (goto-char (point-min))
    (insert "Read ")
    (should (equal (buffer-string) "Read @README.md"))
    (let* ((mention-start (+ (point-min) (length "Read ")))
           (prompt-overlay (make-overlay (point-min) (point-max))))
      (overlay-put prompt-overlay 'face 'codex-ide-user-prompt-face)
      (should (button-at mention-start))
      (should (eq (get-char-property (point-min) 'face)
                  'codex-ide-user-prompt-face))
      (should (equal (get-char-property mention-start 'face)
                     '(codex-ide-path-mention-face
                       codex-ide-user-prompt-face))))))

(ert-deftest codex-ide-mention-editing-path-is-read-only-and-stays-highlighted ()
  (with-temp-buffer
    (codex-ide-mention-insert-path
     '(:kind file :name "README.md" :path "/tmp/project/README.md"))
    (goto-char (+ (point-min) 2))
    (should-error (insert "X") :type 'text-read-only)
    (should (equal (buffer-string) "@README.md"))
    (should (button-at (point-min)))
    (should (get-text-property
             (point-min) codex-ide-mention--binding-property))
    (should (equal (get-char-property (point-min) 'face)
                   '(codex-ide-path-mention-face
                     codex-ide-user-prompt-face)))))

(ert-deftest codex-ide-mention-rejected-edit-preserves-path-binding ()
  (with-temp-buffer
    (insert (propertize "> " 'read-only t
                        'rear-nonsticky '(read-only)))
    (let ((mention-start (point)))
      (codex-ide-mention-insert-path
       '(:kind file :name "README.md" :path "/tmp/project/README.md"))
      (should-error (delete-region (1- mention-start) (1+ mention-start))
                    :type 'text-read-only)
      (should (equal (buffer-string) "> @README.md"))
      (should (button-at mention-start))
      (should (equal (get-char-property mention-start 'face)
                     '(codex-ide-path-mention-face
                       codex-ide-user-prompt-face))))))

(ert-deftest codex-ide-mention-replaces-path-at-point-atomically ()
  (with-temp-buffer
    (codex-ide-mention-insert-path
     '(:kind file :name "README.md" :path "/tmp/project/README.md"))
    (goto-char (+ (point-min) 3))
    (cl-letf (((symbol-function 'codex-ide-mention-read-path)
               (lambda (_session initial-path)
                 (should (equal initial-path "/tmp/project/README.md"))
                 '(:kind directory :name "src/" :path "/tmp/project/src/"))))
      (should (codex-ide-mention-replace-path-at-point nil)))
    (should (equal (buffer-string) "@src/"))
    (should (button-at (point-min)))
    (should (eq (button-get (button-at (point-min))
                            'codex-ide-mention-kind)
                'directory))))

(ert-deftest codex-ide-mention-cancelled-replacement-keeps-path ()
  (with-temp-buffer
    (codex-ide-mention-insert-path
     '(:kind file :name "README.md" :path "/tmp/project/README.md"))
    (goto-char (+ (point-min) 3))
    (cl-letf (((symbol-function 'codex-ide-mention-read-path)
               (lambda (&rest _) nil)))
      (should-not (codex-ide-mention-replace-path-at-point nil)))
    (should (equal (buffer-string) "@README.md"))
    (should (button-at (point-min)))))

(ert-deftest codex-ide-mention-click-opens-file-or-directory ()
  (let (opened-file opened-directory)
    (cl-letf (((symbol-function 'find-file)
               (lambda (path &rest _) (setq opened-file path)))
              ((symbol-function 'dired)
               (lambda (path &rest _) (setq opened-directory path))))
      (with-temp-buffer
        (codex-ide-mention-insert-path
         '(:kind file :name "README.md" :path "/tmp/README.md"))
        (button-activate (button-at (point-min))))
      (with-temp-buffer
        (codex-ide-mention-insert-path
         '(:kind directory :name "src/" :path "/tmp/src/"))
        (button-activate (button-at (point-min)))))
    (should (equal opened-file "/tmp/README.md"))
    (should (equal opened-directory "/tmp/src/"))))

(ert-deftest codex-ide-mention-click-prefers-live-buffer ()
  (let ((target (generate-new-buffer "open.el"))
        opened-buffer
        opened-file)
    (unwind-protect
        (cl-letf (((symbol-function 'pop-to-buffer)
                   (lambda (buffer &rest _) (setq opened-buffer buffer)))
                  ((symbol-function 'find-file)
                   (lambda (path &rest _) (setq opened-file path))))
          (with-temp-buffer
            (codex-ide-mention-insert-path
             (list :kind 'file
                   :name "open.el"
                   :path "/tmp/project/open.el"
                   :source 'buffer
                   :buffer target))
            (button-activate (button-at (point-min)))
            (should (eq opened-buffer target))
            (should-not opened-file)))
      (when (buffer-live-p target)
        (kill-buffer target)))))

(ert-deftest codex-ide-mention-path-history-round-trip-restores-button ()
  (with-temp-buffer
    (codex-ide-mention-insert-path
     '(:kind directory :name "src/" :path "/tmp/project/src/"))
    (insert " please")
    (let* ((encoded (codex-ide-mention-encode-history (buffer-string)))
           (decoded (codex-ide-mention-decode-history encoded))
           (binding (get-text-property
                     0 codex-ide-mention--binding-property decoded)))
      (should (equal encoded
                     "[@src/](codex-directory:/tmp/project/src/) please"))
      (should (equal (substring-no-properties decoded) "@src/ please"))
      (should (eq (plist-get binding :kind) 'directory))
      (should (equal (plist-get binding :path) "/tmp/project/src/"))
      (with-temp-buffer
        (insert decoded)
        (should (button-at (point-min)))))))

(ert-deftest codex-ide-mention-remote-path-round-trips-as-opaque-data ()
  (let ((remote-path "/ssh:stale-host:/related/project/src/remote.el"))
    (with-temp-buffer
      (codex-ide-mention-insert-path
       `(:kind file :name "src/remote.el" :path ,remote-path))
      (let* ((encoded (codex-ide-mention-encode-history (buffer-string)))
             (decoded (codex-ide-mention-decode-history encoded))
             (binding (get-text-property
                       0 codex-ide-mention--binding-property decoded)))
        (should
         (equal encoded
                (concat "[@src/remote.el](codex-file:" remote-path ")")))
        (should (equal (substring-no-properties decoded) "@src/remote.el"))
        (should (equal (plist-get binding :path) remote-path))))))

(ert-deftest codex-ide-mention-path-does-not-produce-skill-input-item ()
  (with-temp-buffer
    (let* ((session (make-codex-ide-session :buffer (current-buffer)))
           (codex-ide--session-metadata (make-hash-table :test 'eq)))
      (codex-ide-mention-insert-path
       '(:kind file :name "README.md" :path "/tmp/README.md"))
      (should-not (codex-ide-mention-input-items
                   (buffer-string) session)))))

(ert-deftest codex-ide-mention-builds-skills-list-params ()
  (let ((session (make-codex-ide-session
                  :directory "/tmp/project")))
    (should (equal (codex-ide--skills-list-params session nil)
                   '((cwds . ["/tmp/project"]))))
    (should (equal (codex-ide--skills-list-params session t)
                   '((cwds . ["/tmp/project"])
                     (forceReload . t))))))

(ert-deftest codex-ide-mention-normalizes-enabled-and-disabled-skills ()
  (let* ((result
          `((data . (((cwd . "/tmp/project")
                      (errors . (((message . "bad skill")
                                  (path . "/tmp/bad/SKILL.md"))))
                      (skills . (,(codex-ide-mention-test--raw-skill
                                   "imagegen"
                                   "Generate images."
                                   t)
                                 ,(codex-ide-mention-test--raw-skill
                                   "disabled"
                                   "Disabled skill."
                                   nil))))))))
         (normalized (codex-ide-protocol-payloads-skills result)))
    (should (equal (mapcar (lambda (skill)
                             (plist-get skill :name))
                           (plist-get normalized :skills))
                   '("imagegen" "disabled")))
    (should (= (length (plist-get normalized :errors)) 1))))

(ert-deftest codex-ide-mention-exact-p-requires-known-skill-without-extra-text ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (codex-ide--session-metadata-put
     session
     :skills-list
     (list (codex-ide-mention-test--skill
            "imagegen"
            "Generate images."
            t)))
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (should (codex-ide-mention-exact-p "$imagegen" session))
    (should (codex-ide-mention-exact-p " $imagegen " session))
    (should-not (codex-ide-mention-exact-p "$missing" session))
    (should-not (codex-ide-mention-exact-p "$imagegen make a logo" session))
    (should-not (codex-ide-mention-exact-p "use $imagegen" session))))

(ert-deftest codex-ide-mention-builds-skill-input-items ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (codex-ide--session-metadata-put
     session
     :skills-list
     (list (codex-ide-mention-test--skill
            "imagegen"
            "Generate images."
            t)
           (codex-ide-mention-test--skill
            "skill-creator"
            "Create skills."
            t)
           (codex-ide-mention-test--skill
            "disabled"
            "Disabled skill."
            nil)))
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (let ((items (append (codex-ide-mention-input-items
                          "Use $imagegen, $skill-creator, $PATH, and $disabled."
                          session)
                         nil)))
      (should (equal (mapcar (lambda (item)
                               (plist-get item :name))
                             items)
                     '("imagegen" "skill-creator")))
      (should (equal (mapcar (lambda (item)
                               (plist-get item :type))
                             items)
                     '(skill skill))))))

(ert-deftest codex-ide-mention-input-items-does-not-refresh-cold-cache ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session))
        refreshed)
    (cl-letf (((symbol-function 'codex-ide-mention-refresh-skill-cache)
               (lambda (&rest _)
                 (setq refreshed t))))
      (should-not (append (codex-ide-mention-input-items
                           "$imagegen"
                           session)
                          nil))
      (should-not refreshed))))

(ert-deftest codex-ide-mention-bound-skill-input-item-survives-cold-cache ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session))
        (prompt "$foo"))
    (add-text-properties
     0
     (length prompt)
     (list codex-ide-mention--binding-property
           (codex-ide-mention-test--binding
            "foo"
            "skill:///tmp/foo/SKILL.md"))
     prompt)
    (let ((items (append (codex-ide-mention-input-items
                          prompt
                          session)
                         nil)))
      (should (= (length items) 1))
      (should (equal (plist-get (car items) :type) 'skill))
      (should (equal (plist-get (car items) :name) "foo"))
      (should (equal (plist-get (car items) :path)
                     "skill:///tmp/foo/SKILL.md")))))

(ert-deftest codex-ide-mention-linked-skill-input-item-survives-cold-cache ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (let ((items (append (codex-ide-mention-input-items
                          "Use [$foo](skill:///tmp/foo)."
                          session)
                         nil)))
      (should (= (length items) 1))
      (should (equal (plist-get (car items) :type) 'skill))
      (should (equal (plist-get (car items) :name) "foo"))
      (should (equal (plist-get (car items) :path)
                     "skill:///tmp/foo")))))

(ert-deftest codex-ide-mention-ordinary-markdown-links-do-not-create-skill-items ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (codex-ide--session-metadata-put
     session
     :skills-list
     (list (codex-ide-mention-test--skill
            "price"
            "A skill with the same visible label."
            t)))
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (dolist (prompt '("See [$price](docs.md)."
                      "See [$price](https://example.com)."))
      (should-not (append (codex-ide-mention-input-items
                           prompt
                           session)
                          nil)))))

(ert-deftest codex-ide-mention-history-skill-path-survives-cold-cache ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (let* ((decoded (codex-ide-mention-decode-history
                     "Use [$foo](skill:///tmp/foo)."
                     session))
           (items (append (codex-ide-mention-input-items
                           decoded
                           session)
                          nil)))
      (should (equal (substring-no-properties decoded) "Use $foo."))
      (should (= (length items) 1))
      (should (equal (plist-get (car items) :name) "foo"))
      (should (equal (plist-get (car items) :path)
                     "skill:///tmp/foo")))))

(ert-deftest codex-ide-mention-deduplicates-skill-input-items ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (codex-ide--session-metadata-put
     session
     :skills-list
     (list (codex-ide-mention-test--skill
            "imagegen"
            "Generate images."
            t)))
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (let ((items (append (codex-ide-mention-input-items
                          "$imagegen then $imagegen"
                          session)
                         nil)))
      (should (= (length items) 1))
      (should (equal (plist-get (car items) :name) "imagegen")))))

(ert-deftest codex-ide-mention-linked-mention-resolves-by-path ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (codex-ide--session-metadata-put
     session
     :skills-list
     (list (codex-ide-mention-test--skill
            "imagegen"
            "Generate images."
            t)
           (codex-ide-mention-test--skill
            "other"
            "Other skill."
            t)))
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (let* ((path (plist-get
                  (codex-ide-mention--skill-lookup "other" session)
                  :path))
           (items (append (codex-ide-mention-input-items
                           (format "Use [$not-the-name](%s)" path)
                           session)
                          nil)))
      (should (= (length items) 1))
      (should (equal (plist-get (car items) :name) "other")))))

(ert-deftest codex-ide-mention-linked-mention-overrides-env-var-filter ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (codex-ide--session-metadata-put
     session
     :skills-list
     '(((name . "PATH")
        (description . "Env-like skill.")
        (enabled . t)
        (path . "/tmp/PATH/SKILL.md")
        (scope . "user"))))
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (let ((items (append (codex-ide-mention-input-items
                          "Use [$PATH](/tmp/PATH/SKILL.md)."
                          session)
                         nil)))
      (should (= (length items) 1))
      (should (equal (plist-get (car items) :name) "PATH")))))

(ert-deftest codex-ide-mention-binding-overrides-name-fallback ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (codex-ide--session-metadata-put
     session
     :skills-list
     (list (codex-ide-mention-test--skill
            "same"
            "First same-name skill."
            t)
           '((name . "same")
             (description . "Second same-name skill.")
             (enabled . t)
             (path . "/tmp/same-second/SKILL.md")
             (scope . "user"))))
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (let ((prompt "$same"))
      (add-text-properties
       0
       (length prompt)
       (list codex-ide-mention--binding-property
             (codex-ide-mention-test--binding
              "same"
              "/tmp/same-second/SKILL.md"))
       prompt)
      (let ((items (append (codex-ide-mention-input-items
                            prompt
                            session)
                           nil)))
        (should (= (length items) 1))
        (should (equal (plist-get (car items) :path)
                       "/tmp/same-second/SKILL.md"))))))

(ert-deftest codex-ide-mention-binding-overrides-env-var-filter ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (codex-ide--session-metadata-put
     session
     :skills-list
     '(((name . "PATH")
        (description . "Env-like skill.")
        (enabled . t)
        (path . "/tmp/PATH/SKILL.md")
        (scope . "user"))))
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (let ((prompt "$PATH"))
      (add-text-properties
       0
       (length prompt)
       (list codex-ide-mention--binding-property
             (codex-ide-mention-test--binding
              "PATH"
              "/tmp/PATH/SKILL.md"))
       prompt)
      (let ((items (append (codex-ide-mention-input-items
                            prompt
                            session)
                           nil)))
        (should (= (length items) 1))
        (should (equal (plist-get (car items) :name) "PATH"))
        (should (equal (codex-ide-mention-encode-history prompt)
                       "[$PATH](/tmp/PATH/SKILL.md)"))))))

(ert-deftest codex-ide-mention-edited-binding-falls-back-to-visible-name ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (codex-ide--session-metadata-put
     session
     :skills-list
     (list (codex-ide-mention-test--skill
            "imagegen"
            "Generate images."
            t)
           (codex-ide-mention-test--skill
            "other"
            "Other skill."
            t)))
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (let ((prompt "$other"))
      (add-text-properties
       0
       (length prompt)
       (list codex-ide-mention--binding-property
             (codex-ide-mention-test--binding
              "imagegen"
              "/tmp/imagegen/SKILL.md"))
       prompt)
      (let ((items (append (codex-ide-mention-input-items
                            prompt
                            session)
                           nil)))
        (should (= (length items) 1))
        (should (equal (plist-get (car items) :name) "other"))))))

(ert-deftest codex-ide-mention-encodes-and-decodes-history-mentions ()
  (let ((prompt "$imagegen now"))
    (add-text-properties
     0
     (length "$imagegen")
     (list codex-ide-mention--binding-property
           (codex-ide-mention-test--binding
            "imagegen"
            "/tmp/imagegen/SKILL.md"))
     prompt)
    (let* ((encoded (codex-ide-mention-encode-history prompt))
           (decoded (codex-ide-mention-decode-history encoded))
           (binding (get-text-property
                     0
                     codex-ide-mention--binding-property
                     decoded)))
      (should (equal encoded "[$imagegen](/tmp/imagegen/SKILL.md) now"))
      (should (equal (substring-no-properties decoded) "$imagegen now"))
      (should (equal (plist-get binding :sigil) "$"))
      (should (eq (plist-get binding :kind) 'skill))
      (should (equal (plist-get binding :name) "imagegen"))
      (should (equal (plist-get binding :path)
                     "/tmp/imagegen/SKILL.md")))))

(ert-deftest codex-ide-mention-history-escapes-skill-path-target ()
  (let ((prompt "$foo now")
        (path "/tmp/foo)bar%baz/SKILL.md"))
    (add-text-properties
     0
     (length "$foo")
     (list codex-ide-mention--binding-property
           (codex-ide-mention-test--binding "foo" path))
     prompt)
    (let* ((encoded (codex-ide-mention-encode-history prompt))
           (decoded (codex-ide-mention-decode-history encoded))
           (binding (get-text-property
                     0
                     codex-ide-mention--binding-property
                     decoded)))
      (should (equal encoded "[$foo](/tmp/foo%29bar%25baz/SKILL.md) now"))
      (should (equal (substring-no-properties decoded) "$foo now"))
      (should (equal (plist-get binding :path) path)))))

(ert-deftest codex-ide-mention-decode-history-preserves-user-markdown-link ()
  (let* ((prompt "See [$price](docs.md) for details.")
         (decoded (codex-ide-mention-decode-history prompt)))
    (should (equal (substring-no-properties decoded) prompt))
    (should-not
     (cl-loop for index below (length decoded)
              thereis (get-text-property
                       index
                       codex-ide-mention--binding-property
                       decoded)))))

(ert-deftest codex-ide-mention-decode-history-decodes-known-skill-path ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session)))
    (codex-ide--session-metadata-put
     session
     :skills-list
     (list (codex-ide-protocol-payloads-skill
            '((name . "imagegen")
              (description . "Generate images.")
              (enabled . t)
              (path . "/virtual/imagegen")
              (scope . "user"))
            nil)))
    (codex-ide--session-metadata-put session :skills-list-state 'ready)
    (let* ((decoded (codex-ide-mention-decode-history
                     "[$imagegen](/virtual/imagegen) now"
                     session))
           (binding (get-text-property
                     0
                     codex-ide-mention--binding-property
                     decoded)))
      (should (equal (substring-no-properties decoded) "$imagegen now"))
      (should (equal (plist-get binding :path) "/virtual/imagegen")))))

(ert-deftest codex-ide-mention-refresh-skill-cache-stores-async-result ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session
                  :directory "/tmp/project"
                  :process 'process))
        force-reload-seen)
    (cl-letf (((symbol-function 'process-live-p)
               (lambda (_process) t))
              ((symbol-function 'codex-ide-log-message)
               (lambda (&rest _) nil))
              ((symbol-function 'codex-ide--list-skills-async)
               (lambda (_session force-reload callback)
                 (setq force-reload-seen force-reload)
                 (funcall callback
                          (codex-ide-protocol-payloads-skills
                          `((data . (((cwd . "/tmp/project")
                                      (errors . nil)
                                      (skills . (,(codex-ide-mention-test--raw-skill
                                                   "imagegen"
                                                   "Generate images."
                                                   t))))))))
                          nil))))
      (codex-ide-mention-refresh-skill-cache session t))
    (should force-reload-seen)
    (should (equal (codex-ide-mention--skill-names session) '("imagegen")))))

(ert-deftest codex-ide-initialize-session-warms-mention-cache ()
  (let ((project-dir (codex-ide-test--make-temp-project))
        warmed)
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
       (let ((session (codex-ide--create-process-session)))
         (cl-letf (((symbol-function 'codex-ide--request-sync)
                    (lambda (_session method _params)
                      (should (equal method "initialize"))
                      '((ok . t))))
                   ((symbol-function 'codex-ide-mention-refresh-skill-cache)
                    (lambda (target-session &optional force-reload)
                      (setq warmed (list target-session force-reload)))))
           (codex-ide--initialize-session session)
           (should (equal warmed (list session nil)))))))))

(ert-deftest codex-ide-skills-changed-refreshes-mention-cache ()
  (codex-ide-test-with-fixture temporary-file-directory
    (with-temp-buffer
      (let ((session (make-codex-ide-session
                      :buffer (current-buffer)
                      :directory default-directory
                      :thread-id "thread-1"
                      :status "idle"))
            refreshed events)
        (setq-local codex-ide--session session)
        (let ((codex-ide-session-event-hook
               (list (lambda (event event-session _payload)
                       (push (list event event-session) events)))))
          (cl-letf (((symbol-function 'codex-ide-log-message)
                     (lambda (&rest _) nil))
                    ((symbol-function
                      'codex-ide-mention-refresh-skill-cache-after-change)
                     (lambda (target-session)
                       (setq refreshed target-session))))
            (codex-ide--handle-notification
             session
             '((method . "skills/changed")
               (params . nil)))))
        (should (eq refreshed session))
        (should (equal events (list (list 'skills-changed session))))))))

(provide 'codex-ide-mention-tests)

;;; codex-ide-mention-tests.el ends here
