;;; codex-ide-session-mode-tests.el --- Tests for codex-ide session mode -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for `codex-ide-session-mode'.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'codex-ide)
(require 'codex-ide-session-mode)

(defun codex-ide-session-mode-test--flatten-imenu-labels (index)
  "Return INDEX labels in depth-first order for assertions."
  (let (labels)
    (cl-labels ((walk (entry)
                  (push (car entry) labels)
                  (unless (markerp (cdr entry))
                    (mapc #'walk (cdr entry)))))
      (mapc #'walk index))
    (nreverse labels)))

(ert-deftest codex-ide-session-mode-docstring-lists-key-bindings ()
  (let ((doc (documentation #'codex-ide-session-mode t)))
    (dolist (binding '("* \\<codex-ide-session-mode-map>\\[codex-ide-submit]"
                       "* \\[codex-ide-interrupt]"
                       "* \\[codex-ide-agents]"
                       "* \\[codex-ide-session-diff-open]"
                       "* \\[codex-ide-apply-config-preset]"
                       "* \\[codex-ide-previous-prompt-line]"
                       "* \\[codex-ide-session-mode-nav-forward]"
                       "* \\<codex-ide-session-prompt-minor-mode-map>\\[codex-ide-previous-prompt-history]"
                       "* \\[codex-ide-session-mode-read-shell-command-or-insert-bang]"
                       "* \\[codex-ide-session-mode-read-path-mention-or-insert-at]"
                       "* \\[codex-ide-session-mode-read-skill-mention-or-insert-dollar]"
                       "* \\[codex-ide-session-mode-read-slash-command-or-insert-slash]"))
      (should (string-match-p (regexp-quote binding) doc)))))

(ert-deftest codex-ide-session-mode-binds-session-diff-open ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (should (eq (key-binding (kbd "C-c C-d"))
                #'codex-ide-session-diff-open))))

(ert-deftest codex-ide-session-mode-binds-agents-browser ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (should (eq (key-binding (kbd "C-c C-a"))
                #'codex-ide-agents))
    ;; The main menu, with plugins and skills, is a chord away too.
    (should (eq (key-binding (kbd "C-c C-o"))
                #'codex-ide-menu))))

(ert-deftest codex-ide-session-mode-binds-apply-config-preset ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (should (eq (key-binding (kbd "C-c C-p"))
                #'codex-ide-apply-config-preset))))

(ert-deftest codex-ide-session-mode-prompt-bang-reads-shell-command ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (codex-ide-session-prompt-minor-mode 1)
    (should (eq (key-binding (kbd "!"))
                #'codex-ide-session-mode-read-shell-command-or-insert-bang))))

(ert-deftest codex-ide-session-mode-prompt-at-reads-path-mention ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (codex-ide-session-prompt-minor-mode 1)
    (should (eq (key-binding (kbd "@"))
                #'codex-ide-session-mode-read-path-mention-or-insert-at))))

(ert-deftest codex-ide-session-mode-binds-path-mention-edit ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (should (eq (key-binding (kbd "C-c C-e"))
                #'codex-ide-session-mode-edit-path-mention))))

(ert-deftest codex-ide-session-mode-binds-path-mention-removal ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (should (eq (key-binding (kbd "C-c C-r"))
                #'codex-ide-session-mode-remove-path-mention))))

(ert-deftest codex-ide-session-mode-prompt-dollar-reads-skill-mention ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (codex-ide-session-prompt-minor-mode 1)
    (should (eq (key-binding (kbd "$"))
                #'codex-ide-session-mode-read-skill-mention-or-insert-dollar))))

(ert-deftest codex-ide-session-mode-dollar-completes-skill-at-boundary ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :status "idle")))
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (insert "Use ")
      (cl-letf (((symbol-function 'codex-ide-mention-read-skill)
                 (lambda (_session)
                   '(:kind skill :name "imagegen"
                     :path "/tmp/imagegen/SKILL.md"))))
        (codex-ide-session-mode-read-skill-mention-or-insert-dollar))
      (should (equal (codex-ide--current-input session)
                     "Use $imagegen"))
      (let ((binding (get-text-property
                      (- (point) (length "$imagegen"))
                      codex-ide-mention--binding-property)))
        (should (equal (plist-get binding :name) "imagegen"))))))

(ert-deftest codex-ide-session-mode-dollar-stays-literal-inside-word ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :status "idle"))
          read-called)
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (insert "price")
      (cl-letf (((symbol-function 'codex-ide-mention-read-skill)
                 (lambda (&rest _) (setq read-called t))))
        (let ((last-command-event ?$))
          (codex-ide-session-mode-read-skill-mention-or-insert-dollar)))
      (should-not read-called)
      (should (equal (codex-ide--current-input session) "price$")))))

(ert-deftest codex-ide-session-mode-at-completes-path-at-boundary ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :directory "/tmp/project"
                    :status "idle")))
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (insert "Open ")
      (cl-letf (((symbol-function 'codex-ide-mention-read-path)
                 (lambda (_session)
                   '(:kind file :name "README.md"
                     :path "/tmp/project/README.md"))))
        (codex-ide-session-mode-read-path-mention-or-insert-at))
      (should (equal (codex-ide--current-input session)
                     "Open @README.md"))
      (let ((start (- (point) (length "@README.md"))))
        (should (button-at start))
        (should (equal (get-char-property start 'face)
                       '(codex-ide-path-mention-face
                         codex-ide-user-prompt-face)))))))

(ert-deftest codex-ide-session-mode-at-replaces-path-mention-at-point ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :directory "/tmp/project"
                    :status "idle")))
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (codex-ide-mention-insert-path
       '(:kind file :name "README.md" :path "/tmp/project/README.md"))
      (goto-char (+ (codex-ide-session-input-start-marker session) 3))
      (cl-letf (((symbol-function 'codex-ide-mention-read-path)
                 (lambda (_session initial-path)
                   (should (equal initial-path "/tmp/project/README.md"))
                   '(:kind file :name "NEWS.md"
                     :path "/tmp/project/NEWS.md"))))
        (codex-ide-session-mode-read-path-mention-or-insert-at))
      (should (equal (codex-ide--current-input session) "@NEWS.md")))))

(ert-deftest codex-ide-session-mode-path-mention-rejects-direct-edit ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :directory "/tmp/project"
                    :status "idle")))
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (codex-ide-mention-insert-path
       '(:kind file :name "README.md" :path "/tmp/project/README.md"))
      (goto-char (+ (codex-ide-session-input-start-marker session) 3))
      (should-error (insert "X") :type 'text-read-only)
      (let ((start (marker-position
                    (codex-ide-session-input-start-marker session))))
        (should (equal (codex-ide--current-input session) "@README.md"))
        (should (button-at start))
        (should (equal (get-char-property start 'face)
                       '(codex-ide-path-mention-face
                         codex-ide-user-prompt-face)))))))

(ert-deftest codex-ide-session-mode-delete-removes-whole-path-mention ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :directory "/tmp/project"
                    :status "idle")))
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (codex-ide-mention-insert-path
       '(:kind file :name "README.md" :path "/tmp/project/README.md"))
      (codex-ide-delete-backward-or-remove-attached-image 1)
      (should (equal (codex-ide--current-input session) ""))
      (codex-ide-mention-insert-path
       '(:kind file :name "README.md" :path "/tmp/project/README.md"))
      (goto-char (codex-ide-session-input-start-marker session))
      (codex-ide-delete-forward-or-remove-attached-image 1)
      (should (equal (codex-ide--current-input session) "")))))

(ert-deftest codex-ide-session-mode-path-mention-undo-redo-restores-overlay-only ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (buffer-enable-undo)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :directory "/tmp/project"
                    :status "idle")))
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (codex-ide-mention-insert-path
       '(:kind file :name "README.md" :path "/tmp/project/README.md"))
      (setq buffer-undo-list nil)
      (codex-ide-mention-delete-path-backward-at-point)
      (undo-boundary)
      (undo-only 1)
      (should codex-ide-mention--refresh-overlays-after-undo-p)
      (should-not
       (condition-case nil
           (progn (codex-ide--refresh-input-placeholder session) nil)
         (text-read-only t)))
      (let ((start (marker-position
                    (codex-ide-session-input-start-marker session))))
        (should (button-at start))
        (should (equal (get-char-property start 'face)
                       '(codex-ide-path-mention-face
                         codex-ide-user-prompt-face))))
      (undo-redo 1)
      (should codex-ide-mention--refresh-overlays-after-undo-p)
      (should-not
       (condition-case nil
           (progn (codex-ide--refresh-input-placeholder session) nil)
         (text-read-only t)))
      (should (equal (codex-ide--current-input session) "")))))

(ert-deftest codex-ide-session-mode-submitted-path-does-not-style-next-character ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :directory "/tmp/project"
                    :status "idle")))
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (codex-ide-mention-insert-path
       '(:kind file :name "README.md" :path "/tmp/project/README.md"))
      (let ((comma (copy-marker (point) nil)))
        (insert ", next")
        (codex-ide--freeze-active-input-prompt session)
        (should (eq (char-after comma) ?,))
        (should-not (get-text-property comma 'codex-ide-mention-kind))
        (should (eq (get-char-property comma 'face)
                    'codex-ide-user-prompt-face))
        (should-not
         (seq-some
          (lambda (overlay)
            (overlay-get overlay codex-ide-mention--path-overlay-property))
          (overlays-at comma)))))))

(ert-deftest codex-ide-session-mode-remove-path-mention-finds-region-token ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :directory "/tmp/project"
                    :status "idle")))
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (insert "A ")
      (codex-ide-mention-insert-path
       '(:kind file :name "README.md" :path "/tmp/project/README.md"))
      (set-mark (codex-ide-session-input-start-marker session))
      (activate-mark)
      (codex-ide-session-mode-remove-path-mention)
      (should (equal
               (buffer-substring-no-properties
                (codex-ide-session-input-start-marker session)
                (codex-ide--input-end-position session))
               "A ")))))

(ert-deftest codex-ide-session-mode-at-stays-literal-inside-word ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :status "idle"))
          read-called)
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (insert "person")
      (cl-letf (((symbol-function 'codex-ide-mention-read-path)
                 (lambda (&rest _) (setq read-called t))))
        (let ((last-command-event ?@))
          (codex-ide-session-mode-read-path-mention-or-insert-at)))
      (should-not read-called)
      (should (equal (codex-ide--current-input session) "person@")))))

(ert-deftest codex-ide-session-mode-prompt-slash-reads-command ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (codex-ide-session-prompt-minor-mode 1)
    (should (eq (key-binding (kbd "/"))
                #'codex-ide-session-mode-read-slash-command-or-insert-slash))))

(ert-deftest codex-ide-session-mode-leading-slash-reads-and-submits-command ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :status "idle"))
          submitted)
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (cl-letf (((symbol-function 'codex-ide-slash-command-read)
                 (lambda (&optional _session) '("test" ignore "Test command.")))
                ((symbol-function 'codex-ide-submit)
                 (lambda () (interactive) (setq submitted t))))
        (codex-ide-session-mode-read-slash-command-or-insert-slash))
      (should submitted)
      (should (equal (codex-ide--current-input session) "/test")))))

(ert-deftest codex-ide-session-mode-leading-slash-inserts-agent-command ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :status "idle"))
          submitted hint)
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (cl-letf (((symbol-function 'codex-ide-slash-command-read)
                 (lambda (&optional _session) '("color" nil "Color." "[red]")))
                ((symbol-function 'message)
                 (lambda (format &rest args)
                   (setq hint (apply #'format format args))))
                ((symbol-function 'codex-ide-submit)
                 (lambda () (interactive) (setq submitted t))))
        (codex-ide-session-mode-read-slash-command-or-insert-slash))
      (should-not submitted)
      (should (equal hint "/color [red]"))
      ;; Arguments can be typed right away.
      (insert "red")
      (should (equal (codex-ide--current-input session) "/color red")))))

(ert-deftest codex-ide-session-mode-slash-stays-literal-in-nonempty-prompt ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :status "idle"))
          read-called)
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session nil)
      (goto-char (codex-ide-session-input-start-marker session))
      (insert "path")
      (cl-letf (((symbol-function 'codex-ide-slash-command-read)
                 (lambda () (setq read-called t))))
        (let ((last-command-event ?/))
          (codex-ide-session-mode-read-slash-command-or-insert-slash)))
      (should-not read-called)
      (should (equal (codex-ide--current-input session) "path/")))))

(ert-deftest codex-ide-session-mode-imenu-indexes-user-prompts ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((inhibit-read-only t)
          first-pos
          second-pos
          index)
      (insert "> first prompt\nassistant reply\n> second prompt\nmore detail\n")
      (goto-char (point-min))
      (setq first-pos (+ (line-beginning-position) 2))
      (codex-ide-renderer-style-user-prompt-region
       (line-beginning-position)
       (line-end-position))
      (forward-line 2)
      (setq second-pos (+ (line-beginning-position) 2))
      (let ((start (line-beginning-position)))
        (forward-line 2)
        (codex-ide-renderer-style-user-prompt-region start (point)))
      (setq index (codex-ide-session-mode--imenu-create-index))
      (should (equal (codex-ide-session-mode-test--flatten-imenu-labels index)
                     '("first prompt" "second prompt↵more detail")))
      (should (= (marker-position (cdr (nth 0 index))) first-pos))
      (should (= (marker-position (cdr (nth 1 index))) second-pos)))))

(ert-deftest codex-ide-session-mode-imenu-uses-numbered-empty-prompt-labels ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((inhibit-read-only t)
          index)
      (insert "> \n")
      (goto-char (point-min))
      (codex-ide-renderer-style-user-prompt-region
       (line-beginning-position)
       (line-end-position))
      (setq index (codex-ide-session-mode--imenu-create-index))
      (should (equal (codex-ide-session-mode-test--flatten-imenu-labels index)
                     '("Prompt 1"))))))

(ert-deftest codex-ide-session-mode-imenu-normalizes-label-whitespace ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((inhibit-read-only t)
          index)
      (insert ">   prompt\twith\n spaced   words  \n# Heading\twith   spaces\n")
      (goto-char (point-min))
      (let ((start (line-beginning-position)))
        (forward-line 2)
        (codex-ide-renderer-style-user-prompt-region start (point)))
      (add-text-properties
       (point)
       (point-max)
       `(,codex-ide-agent-item-type-property "agentMessage"))
      (setq index (codex-ide-session-mode--imenu-create-index))
      (should (equal (codex-ide-session-mode-test--flatten-imenu-labels index)
                     '("prompt with↵spaced words"))))))

(ert-deftest codex-ide-session-mode-imenu-ignores-agent-messages ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((inhibit-read-only t)
          index)
      (insert "> do work\n# Implementation\nDetails\n## Validation\nDone\n")
      (goto-char (point-min))
      (codex-ide-renderer-style-user-prompt-region
       (line-beginning-position)
       (line-end-position))
      (forward-line 1)
      (let ((start (point)))
        (goto-char (point-max))
        (add-text-properties
         start
         (point)
         `(,codex-ide-agent-item-type-property "agentMessage")))
      (setq index (codex-ide-session-mode--imenu-create-index))
      (should (equal (codex-ide-session-mode-test--flatten-imenu-labels index)
                     '("do work"))))))

(ert-deftest codex-ide-session-mode-imenu-keeps-prompts-in-buffer-order ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (let ((inhibit-read-only t)
          index)
      (insert "> first prompt\nAgent one\n> second prompt\nAgent two\n")
      (goto-char (point-min))
      (codex-ide-renderer-style-user-prompt-region
       (line-beginning-position)
       (line-end-position))
      (forward-line 1)
      (add-text-properties
       (line-beginning-position)
       (line-end-position)
       `(,codex-ide-agent-item-type-property "agentMessage"))
      (forward-line 1)
      (codex-ide-renderer-style-user-prompt-region
       (line-beginning-position)
       (line-end-position))
      (forward-line 1)
      (add-text-properties
       (line-beginning-position)
       (line-end-position)
       `(,codex-ide-agent-item-type-property "agentMessage"))
      (setq index (codex-ide-session-mode--imenu-create-index))
      (should (equal (codex-ide-session-mode-test--flatten-imenu-labels index)
                     '("first prompt" "second prompt"))))))

(ert-deftest codex-ide-session-mode-theme-refresh-subscribes-and-tears-down-hooks ()
  (let ((schedule-count 0)
        (codex-ide-session-mode--theme-refresh-buffers nil)
        (buffer (generate-new-buffer " *codex-ide-session-theme-test*")))
    (unwind-protect
        (with-current-buffer buffer
          (cl-letf (((symbol-function 'codex-ide-renderer-schedule-theme-refresh)
                     (lambda ()
                       (setq schedule-count (1+ schedule-count)))))
            (codex-ide-session-mode)
            (should (memq (current-buffer) codex-ide-session-mode--theme-refresh-buffers))
            (should (memq #'codex-ide-session-mode--handle-theme-change
                          enable-theme-functions))
            (should (memq #'codex-ide-session-mode--handle-theme-change
                          disable-theme-functions))
            (should (= schedule-count 1))
            (run-hook-with-args 'enable-theme-functions 'test-theme)
            (run-hook-with-args 'disable-theme-functions 'test-theme)
            (should (= schedule-count 3))
            (fundamental-mode)
            (should-not (memq (current-buffer) codex-ide-session-mode--theme-refresh-buffers))
            (should-not (memq #'codex-ide-session-mode--handle-theme-change
                              enable-theme-functions))
            (should-not (memq #'codex-ide-session-mode--handle-theme-change
                              disable-theme-functions))
            (codex-ide-session-mode)
            (should (memq (current-buffer) codex-ide-session-mode--theme-refresh-buffers))
            (should (memq #'codex-ide-session-mode--handle-theme-change
                          enable-theme-functions))
            (should (memq #'codex-ide-session-mode--handle-theme-change
                          disable-theme-functions))
            (should (= schedule-count 4))
            (run-hook-with-args 'enable-theme-functions 'test-theme)
            (should (= schedule-count 5))
            (kill-buffer buffer)
            (should-not (memq buffer codex-ide-session-mode--theme-refresh-buffers))
            (should-not (memq #'codex-ide-session-mode--handle-theme-change
                              enable-theme-functions))
            (should-not (memq #'codex-ide-session-mode--handle-theme-change
                              disable-theme-functions))))
      (when (buffer-live-p buffer)
        (kill-buffer buffer)))))

(ert-deftest codex-ide-session-mode-notifies-session-diff-of-point-turn ()
  (let* ((buffer (generate-new-buffer " *codex-ide-session-diff-point-test*"))
         (session (make-instance 'codex-ide-session :buffer buffer))
         notified)
    (unwind-protect
        (with-current-buffer buffer
          (codex-ide-session-mode)
          (setq-local codex-ide--session session)
          (let ((inhibit-read-only t))
            (insert "> first\nresult\n\n> second\nresult\n"))
          (goto-char (point-min))
          (let ((first-marker (copy-marker (point) nil)))
            (search-forward "> second")
            (let ((second-marker (copy-marker (match-beginning 0) nil)))
              (codex-ide--record-turn-start session "turn-1" first-marker)
              (codex-ide--record-turn-start session "turn-2" second-marker)
              (cl-letf (((symbol-function
                          'codex-ide-session-diff-transcript-point-changed)
                         (lambda (notified-session turn-id)
                           (setq notified
                                 (list notified-session turn-id)))))
                (codex-ide-session-mode--notify-diff-point-changed)
                (should (equal notified (list session "turn-2")))))))
      (when (buffer-live-p buffer)
        (kill-buffer buffer)))))

(ert-deftest codex-ide-session-mode-flyspell-checks-only-the-prompt ()
  (with-temp-buffer
    (codex-ide-session-mode)
    (insert "Codex wrote teh reply.\n")
    (let ((session (make-codex-ide-session
                    :buffer (current-buffer)
                    :status "idle")))
      (setq-local codex-ide--session session)
      (codex-ide--insert-input-prompt session "my draf")
      (let ((check (get 'codex-ide-session-mode 'flyspell-mode-predicate)))
        (should (functionp check))
        (goto-char (point-min))
        (search-forward "teh")
        (should-not (funcall check))
        (goto-char (point-max))
        (search-backward "draf")
        (should (funcall check))))))

(provide 'codex-ide-session-mode-tests)

;;; codex-ide-session-mode-tests.el ends here
