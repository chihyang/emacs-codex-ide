;;; codex-ide-plugins-tests.el --- Tests for plugin management -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for the native Codex plugin browser and management operations.

;;; Code:

(require 'ert)
(require 'codex-ide-test-fixtures)
(require 'codex-ide-plugins)

(defun codex-ide-plugins-test--raw-plugin (name id installed enabled)
  "Return Codex's plugin NAME with ID, INSTALLED, and ENABLED."
  (copy-tree
   `((name . ,name)
     (id . ,id)
     (installed . ,(if installed t :json-false))
     (enabled . ,(if enabled t :json-false))
     (availability . "AVAILABLE")
     (installPolicy . "AVAILABLE")
     (version . "1.2.3")
     (interface . ((displayName . ,(capitalize name))
                   (shortDescription . ,(format "%s description" name)))))))

(defun codex-ide-plugins-test--plugin
    (name id installed enabled &optional marketplace)
  "Return a test plugin NAME with ID, INSTALLED, ENABLED, and MARKETPLACE.
The plugin is converted as listings convert it; MARKETPLACE is Codex's."
  (codex-ide-protocol-payloads-plugin
   (codex-ide-plugins-test--raw-plugin name id installed enabled)
   (or marketplace '((name . "test-market")))))

(defmacro codex-ide-plugins-test--with-list (plugins &rest body)
  "Create a rendered plugin list containing PLUGINS, then run BODY."
  (declare (indent 1) (debug t))
  `(with-temp-buffer
     (codex-ide-plugins-mode)
     (setq-local codex-ide-plugins--directory "/tmp/project/"
                 codex-ide-plugins--items-by-id
                 (make-hash-table :test #'equal))
     (setq tabulated-list-format
           [("Name" 26 t) ("Version" 14 t)
            ("Installed" 10 t) ("Enabled" 9 t) ("Available" 10 t)
            ("Marketplace" 22 t) ("Description" 48 t)]
           tabulated-list-padding 2
           tabulated-list-entries
           (cl-loop for plugin in ,plugins
                    for index from 0
                    collect (codex-ide-plugins--plugin-entry plugin index)))
     (tabulated-list-init-header)
     (tabulated-list-print)
     (goto-char (point-min))
     ,@body))

(ert-deftest codex-ide-plugins-normalizes-marketplaces-and-errors ()
  (let* ((response
          '((marketplaces
             . (((name . "local")
                 (path . "/tmp/marketplace.json")
                 (plugins . (((name . "alpha") (id . "alpha@local")))))))
            (marketplaceLoadErrors
             . (((marketplacePath . "/tmp/broken.json")
                 (message . "Broken marketplace"))))))
         (normalized (codex-ide-protocol-payloads-plugins response))
         (plugin (car (plist-get normalized :plugins))))
    (should (equal (plist-get plugin :name) "alpha"))
    (should (equal (codex-ide-plugins--marketplace plugin)
                   '(:name "local" :path "/tmp/marketplace.json"
                     :display-name "local")))
    (should (equal (plist-get (car (plist-get normalized :errors)) :path)
                   "/tmp/broken.json"))
    (should (= (length (plist-get normalized :errors)) 1))))

(ert-deftest codex-ide-plugins-classifies-states ()
  (let ((available (codex-ide-plugins-test--raw-plugin
                    "available" "available@test" nil nil))
        (enabled (codex-ide-plugins-test--raw-plugin
                  "enabled" "enabled@test" t t))
        (disabled (codex-ide-plugins-test--raw-plugin
                   "disabled" "disabled@test" t nil))
        (admin-disabled (codex-ide-plugins-test--raw-plugin
                         "admin" "admin@test" nil nil))
        (policy-disabled (codex-ide-plugins-test--raw-plugin
                          "policy" "policy@test" nil nil)))
    (setf (alist-get 'availability admin-disabled) "DISABLED_BY_ADMIN")
    (setf (alist-get 'installPolicy policy-disabled) "NOT_AVAILABLE")
    (should (equal (mapcar (lambda (plugin)
                             (and (codex-ide-plugins--available-p
                                   (codex-ide-protocol-payloads-plugin plugin))
                                  t))
                           (list available enabled disabled
                                 admin-disabled policy-disabled))
                   '(t t t nil nil)))))

(ert-deftest codex-ide-plugins-mode-exposes-package-style-bindings ()
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "RET"))
              #'codex-ide-plugins-detail))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "SPC"))
              #'codex-ide-session-list-show-or-scroll-up))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "DEL"))
              #'codex-ide-session-list-show-or-scroll-down))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "i"))
              #'codex-ide-plugins-mark-install))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "k"))
              #'codex-ide-plugins-mark-remove))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "K"))
              #'codex-ide-plugins-remove))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "e"))
              #'codex-ide-plugins-mark-enable))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "D"))
              #'codex-ide-plugins-disable))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "x"))
              #'codex-ide-plugins-execute-marks))
  (should-not (commandp (lookup-key codex-ide-plugins-mode-map (kbd "+"))))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "% i"))
              #'codex-ide-plugins-mark-by-installed))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "% e"))
              #'codex-ide-plugins-mark-by-enabled))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "% a"))
              #'codex-ide-plugins-mark-by-available))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "% n"))
              #'codex-ide-plugins-mark-by-name))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "% m"))
              #'codex-ide-plugins-mark-by-marketplace)))

;; Plugin/list mock and response helpers.

(defmacro codex-ide-plugins-test--with-empty-list (&rest body)
  "Run BODY in an empty plugin list that renders `codex-ide-plugins--entries'."
  (declare (indent 0) (debug t))
  `(with-temp-buffer
     (codex-ide-plugins-mode)
     (setq-local codex-ide-plugins--directory "/tmp/project/")
     (codex-ide-plugins--reset-items)
     (setq tabulated-list-format
           [("Name" 26 t) ("Version" 14 t)
            ("Installed" 10 t) ("Enabled" 9 t) ("Available" 10 t)
            ("Marketplace" 22 t) ("Description" 48 t)]
           tabulated-list-padding 2
           tabulated-list-entries #'codex-ide-plugins--entries)
     (tabulated-list-init-header)
     (tabulated-list-print)
     ,@body))

(defun codex-ide-plugins-test--response (&rest plugins)
  "Return a plugin listing containing PLUGINS, as listings are converted."
  (list :plugins plugins :errors nil))

(defmacro codex-ide-plugins-test--capturing-requests (&rest body)
  "Run BODY while capturing the `plugin/list' request.
Binds `list-callback', `list-force', and `list-calls' for BODY."
  (declare (indent 0) (debug t))
  `(let (list-callback list-force (list-calls 0))
     (cl-letf (((symbol-function 'codex-ide-plugins--request-session)
                (lambda () (make-codex-ide-session
                            :directory "/tmp/project/")))
               ((symbol-function 'codex-ide--list-plugins-async)
                (lambda (_session force callback)
                  (setq list-calls (1+ list-calls)
                        list-force force
                        list-callback callback))))
       ,@body)))

(ert-deftest codex-ide-plugins-open-shows-only-complete-catalog ()
  ;; The first load shows only a loading row; installed plugins are not shown
  ;; on their own while the complete catalog is still on its way.
  (codex-ide-plugins-test--with-empty-list
    (codex-ide-plugins-test--capturing-requests
      (codex-ide-plugins--start-load)
      (should codex-ide-plugins--loading-p)
      ;; Only the complete catalog is requested.
      (should (= list-calls 1))
      (should (functionp list-callback))
      (should-not list-force)
      (should (= (count-lines (point-min) (point-max)) 1))
      (should (string-match-p "Fetching plugins" (buffer-string)))
      (funcall list-callback
               (codex-ide-plugins-test--response
                (codex-ide-plugins-test--plugin
                 "installed" "installed@test" t t)
                (codex-ide-plugins-test--plugin
                 "catalog" "catalog@test" nil nil))
               nil)
      (should-not codex-ide-plugins--loading-p)
      (should codex-ide-plugins--loaded-p)
      (should (= (length codex-ide-plugins--entries-cache) 2))
      (should (string-match-p "Installed" (buffer-string)))
      (should (string-match-p "Catalog" (buffer-string)))
      (should-not (string-match-p "Fetching" (buffer-string)))
      (should (equal (codex-ide-plugins--mode-line-status) "")))))

(ert-deftest codex-ide-plugins-load-defers-gc-until-catalog-is-handled ()
  (let (events)
    (cl-letf (((symbol-function 'codex-ide--gc-deferral-begin)
               (lambda () (push 'begin events)))
              ((symbol-function 'codex-ide--gc-deferral-end)
               (lambda () (push 'end events))))
      (codex-ide-plugins-test--with-empty-list
        (codex-ide-plugins-test--capturing-requests
          (codex-ide-plugins--start-load)
          (should (equal events '(begin)))
          (funcall list-callback nil '((message . "Catalog unavailable")))
          (should (equal events '(end begin))))))
    (setq events nil)
    (cl-letf (((symbol-function 'codex-ide--gc-deferral-begin)
               (lambda () (push 'begin events)))
              ((symbol-function 'codex-ide--gc-deferral-end)
               (lambda () (push 'end events)))
              ((symbol-function 'codex-ide-plugins--request-session)
               (lambda () (error "No session"))))
      (codex-ide-plugins-test--with-empty-list
        (codex-ide-plugins--start-load)
        (should (equal events '(end begin)))))))

(ert-deftest codex-ide-plugins-empty-catalog-finishes-loading ()
  (codex-ide-plugins-test--with-empty-list
    (codex-ide-plugins-test--capturing-requests
      (codex-ide-plugins--start-load)
      (funcall list-callback (codex-ide-plugins-test--response) nil)
      (should codex-ide-plugins--loaded-p)
      (should-not codex-ide-plugins--loading-p)
      (should-not codex-ide-plugins--entries-cache)
      (should-not (string-match-p "Fetching" (buffer-string))))))

(ert-deftest codex-ide-plugins-reload-keeps-rows-until-catalog-arrives ()
  (codex-ide-plugins-test--with-empty-list
    (codex-ide-plugins-test--capturing-requests
      (codex-ide-plugins--start-load)
      (funcall list-callback
               (codex-ide-plugins-test--response
                (codex-ide-plugins-test--plugin "old" "old@test" nil nil))
               nil)
      (setq list-callback nil)
      (codex-ide-plugins--start-load t)
      (should (eq list-force t))
      ;; The previous complete catalog stays visible, with status only in the
      ;; mode line.
      (should (string-match-p "Old" (buffer-string)))
      (should (= (count-lines (point-min) (point-max)) 1))
      (should (string-match-p "Loading"
                              (codex-ide-plugins--mode-line-status)))
      (funcall list-callback
               (codex-ide-plugins-test--response
                (codex-ide-plugins-test--plugin "new" "new@test" nil nil))
               nil)
      (should (= (length codex-ide-plugins--entries-cache) 1))
      (should (string-match-p "New" (buffer-string)))
      (should-not (string-match-p "Old" (buffer-string))))))

(ert-deftest codex-ide-plugins-first-load-error-renders-error-row ()
  (codex-ide-plugins-test--with-empty-list
    (codex-ide-plugins-test--capturing-requests
      (codex-ide-plugins--start-load)
      (funcall list-callback nil '((message . "Catalog unavailable")))
      (should-not codex-ide-plugins--loading-p)
      (should (equal codex-ide-plugins--load-error "Catalog unavailable"))
      (should (string-match-p "Catalog unavailable" (buffer-string))))))

(ert-deftest codex-ide-plugins-reload-error-keeps-previous-catalog ()
  (codex-ide-plugins-test--with-empty-list
    (codex-ide-plugins-test--capturing-requests
      (codex-ide-plugins--start-load)
      (funcall list-callback
               (codex-ide-plugins-test--response
                (codex-ide-plugins-test--plugin "old" "old@test" nil nil))
               nil)
      (codex-ide-plugins--start-load)
      (funcall list-callback nil '((message . "Catalog unavailable")))
      (should (string-match-p "Old" (buffer-string)))
      (should-not (string-match-p "Catalog unavailable" (buffer-string)))
      (should (equal (get-text-property
                      1 'help-echo (codex-ide-plugins--mode-line-status))
                     "Catalog unavailable")))))

(ert-deftest codex-ide-plugins-printer-aligns-truncates-and-keeps-properties ()
  (let ((plain (codex-ide-plugins-test--plugin "plain" "plain@test" nil nil))
        (wide (codex-ide-plugins-test--plugin "wide" "wide@test" nil nil))
        (long (codex-ide-plugins-test--plugin "long" "long@test" t t)))
    (plist-put plain :display-name (string-to-multibyte "Plain"))
    (plist-put wide :display-name "插件名称")
    (plist-put long :display-name (make-string 40 ?n))
    (codex-ide-plugins-test--with-list (list plain wide long)
      (should (eq tabulated-list-printer #'codex-ide-plugins--print-entry))
      (cl-flet ((version-column (id)
                  (goto-char (point-min))
                  (while (not (equal (tabulated-list-get-id) id))
                    (forward-line 1))
                  (let ((start (point)))
                    (goto-char (prop-match-beginning
                                (text-property-search-forward
                                 'tabulated-list-column-name "Version"
                                 #'equal)))
                    (should (looking-at-p "1\\.2\\.3"))
                    (string-width
                     (buffer-substring-no-properties start (point))))))
        ;; Wide characters are padded by display width.
        (should (= (version-column "plain@test")
                   (version-column "wide@test")))
        ;; Long names keep their full text for buffer search.  Characters past
        ;; 23 are displayed as a three-character ellipsis, so the displayed
        ;; width matches the column and only the raw text is longer.
        (should (= (version-column "long@test")
                   (+ (version-column "plain@test") (- 40 26)))))
      (goto-char (point-min))
      (should (search-forward (make-string 40 ?n) nil t))
      (should (equal (get-text-property (1- (point)) 'display) "..."))
      (should (vectorp (tabulated-list-get-entry)))
      (goto-char (point-min))
      (should (search-forward "插件名称" nil t))
      (should (eq (get-text-property (match-beginning 0) 'face)
                  'codex-ide-session-list-primary-face))
      ;; Non-ASCII cells align the next column by display position, so a font
      ;; whose glyph widths differ from `string-width' cannot shift the row.
      (should (equal (get-text-property (point) 'display)
                     '(space :align-to 29)))
      ;; ASCII cells use plain spaces, even when the string is multibyte as
      ;; strings returned by `json-parse-string' are.
      (goto-char (point-min))
      (while (not (equal (tabulated-list-get-id) "plain@test"))
        (forward-line 1))
      (search-forward "Plain")
      (should-not (get-text-property (point) 'display)))))

(ert-deftest codex-ide-plugins-uninstalled-enabled-column-uses-ascii ()
  (let ((plugin (codex-ide-plugins-test--plugin
                 "available" "available@test" nil nil)))
    (should (equal (codex-ide-plugins--enabled-label plugin) "N/A"))))

(ert-deftest codex-ide-plugins-detail-loads-asynchronously ()
  (let ((plugin (codex-ide-plugins-test--plugin
                 "alpha" "alpha@test" nil nil))
        callback detail-buffer)
    (codex-ide-plugins-test--with-list (list plugin)
      (cl-letf (((symbol-function 'codex-ide-plugins--request-session)
                 (lambda () 'session))
                ((symbol-function 'codex-ide--read-plugin-async)
                 (lambda (_session _plugin _marketplace received-callback)
                   (setq callback received-callback)))
                ((symbol-function 'pop-to-buffer)
                 (lambda (buffer &rest _)
                   (setq detail-buffer buffer))))
        (codex-ide-plugins-detail))
      (should (functionp callback))
      ;; The catalog record is shown at once while plugin/read is pending.
      (with-current-buffer detail-buffer
        (should (string-match-p "Alpha" (buffer-string)))
        (should (string-match-p "alpha description" (buffer-string)))
        (should (string-match-p "Loading skills" (buffer-string))))
      (funcall callback
               (list :summary plugin :description "Full detail")
               nil)
      (with-current-buffer detail-buffer
        (should (string-match-p "Alpha" (buffer-string)))
        (should (string-match-p "Full detail" (buffer-string)))
        (should-not (string-match-p "Loading skills" (buffer-string))))
      (kill-buffer detail-buffer))))

(ert-deftest codex-ide-plugins-detail-shows-readable-source-and-marketplace ()
  (let ((plugin (codex-ide-plugins-test--plugin "alpha" "alpha@test" nil nil)))
    (plist-put plugin :source-label "local /tmp/alpha")
    (with-temp-buffer
      (codex-ide-plugins--insert-detail
       plugin '(:marketplace-name "raw-market-name"))
      (should (string-match-p "^Source: local /tmp/alpha$" (buffer-string)))
      ;; The catalog's marketplace display name wins over the raw name.
      (should (string-match-p "^Marketplace: test-market$" (buffer-string))))))

(defun codex-ide-plugins-test--detail-buttons ()
  "Return the operations of buttons in the current buffer, in order."
  (let (kinds)
    (save-excursion
      (goto-char (point-min))
      (while (forward-button 1 nil nil t)
        (push (button-get (button-at (point)) 'codex-ide-plugin-operation)
              kinds)))
    (nreverse kinds)))

(ert-deftest codex-ide-plugins-detail-shows-status-and-buttons ()
  (let ((available (codex-ide-plugins-test--plugin "a" "a@test" nil nil))
        (disabled (codex-ide-plugins-test--plugin "d" "d@test" t nil))
        (enabled (codex-ide-plugins-test--plugin "e" "e@test" t t))
        (blocked (codex-ide-plugins-test--plugin "b" "b@test" nil nil)))
    (plist-put blocked :available nil)
    (cl-flet ((render (plugin)
                (with-temp-buffer
                  (codex-ide-plugins--insert-detail plugin nil)
                  (list (buffer-substring-no-properties
                         (point-min) (point-max))
                        (codex-ide-plugins-test--detail-buttons)))))
      (pcase-let ((`(,text ,buttons) (render available)))
        (should (string-match-p "^Installed: No  \\[?Install\\]?$" text))
        (should (string-match-p "^Enabled: N/A$" text))
        (should (string-match-p "^Available: Yes$" text))
        (should (equal buttons '(install))))
      (pcase-let ((`(,text ,buttons) (render disabled)))
        (should (string-match-p "^Installed: Yes  \\[?Uninstall\\]?$" text))
        (should (string-match-p "^Enabled: No  \\[?Enable\\]?$" text))
        (should (equal buttons '(remove enable))))
      (pcase-let ((`(,text ,buttons) (render enabled)))
        (should (string-match-p "^Enabled: Yes  \\[?Disable\\]?$" text))
        (should (equal buttons '(remove disable))))
      (pcase-let ((`(,text ,buttons) (render blocked)))
        (should (string-match-p "^Available: No$" text))
        (should (equal buttons nil))))))

(ert-deftest codex-ide-plugins-detail-button-runs-operation-and-refreshes ()
  (let ((plugin (codex-ide-plugins-test--plugin "a" "a@test" nil nil))
        actions detail-buffer)
    (cl-letf (((symbol-function 'codex-ide--read-plugin-async)
               (lambda (_session _plugin _marketplace callback)
                 (funcall callback (list :skills '("s1"))
                          nil)))
              ((symbol-function 'pop-to-buffer)
               (lambda (buffer &rest _) (setq detail-buffer buffer)))
              ((symbol-function 'y-or-n-p) (lambda (_) t))
              ((symbol-function 'codex-ide-plugins--command-session)
               (lambda (session) (cons session "/tmp/project/")))
              ((symbol-function 'codex-ide-plugins--perform-action-async)
               (lambda (session kind plugin callback)
                 (push (list session kind (plist-get plugin :id)) actions)
                 (funcall callback '((status . "ok")) nil)))
              ((symbol-function 'codex-ide-plugins--refresh-completion-caches)
               #'ignore)
              ((symbol-function 'codex-ide-plugins--browser-buffer) #'ignore)
              ;; Codex's installed list can lag behind a remote install, so
              ;; the view must not depend on it after an operation.
              ((symbol-function 'codex-ide--installed-plugins-async)
               (lambda (&rest _) (error "Installed plugins requested"))))
      (codex-ide-plugins--show-detail 'plugin plugin 'session)
      (with-current-buffer detail-buffer
        (goto-char (point-min))
        (forward-button 1)
        (push-button)
        (should (equal actions '((session install "a@test"))))
        ;; The view now shows the new state and its buttons, and keeps the
        ;; plugin/read details.
        (should (string-match-p "^Installed: Yes" (buffer-string)))
        (should (string-match-p "^Enabled: Yes" (buffer-string)))
        (should (string-match-p "s1" (buffer-string)))
        (should (equal (codex-ide-plugins-test--detail-buttons)
                       '(remove disable))))
      (kill-buffer detail-buffer))))

(ert-deftest codex-ide-plugins-detail-keeps-catalog-record-on-error ()
  (let ((plugin (codex-ide-plugins-test--plugin "alpha" "alpha@test" nil nil))
        detail-buffer)
    (cl-letf (((symbol-function 'codex-ide--read-plugin-async)
               (lambda (_session _plugin _marketplace callback)
                 (funcall callback nil '((message . "offline")))))
              ((symbol-function 'pop-to-buffer)
               (lambda (buffer &rest _) (setq detail-buffer buffer))))
      (codex-ide-plugins--show-detail 'plugin plugin 'session))
    (with-current-buffer detail-buffer
      (should (string-match-p "alpha description" (buffer-string)))
      (should (string-match-p "Plugin detail failed" (buffer-string)))
      (should (string-match-p "offline" (buffer-string))))
    (kill-buffer detail-buffer)))

(ert-deftest codex-ide-plugins-refresh-only-force-refetches-with-prefix ()
  (with-temp-buffer
    (codex-ide-plugins-mode)
    (let (forces)
      (cl-letf (((symbol-function 'codex-ide-plugins--start-load)
                 (lambda (&optional force) (push force forces)))
                ((symbol-function 'y-or-n-p) (lambda (_prompt) t)))
        (let ((current-prefix-arg nil))
          (call-interactively (key-binding (kbd "g"))))
        (let ((current-prefix-arg '(4)))
          (call-interactively (key-binding (kbd "g")))))
      (should (equal (nreverse forces) '(nil (4)))))))

(ert-deftest codex-ide-plugins-refresh-asks-for-confirmation ()
  (with-temp-buffer
    (codex-ide-plugins-mode)
    (let (started prompts)
      (cl-letf (((symbol-function 'codex-ide-plugins--start-load)
                 (lambda (&optional _force) (setq started t)))
                ((symbol-function 'y-or-n-p)
                 (lambda (prompt) (push prompt prompts) nil)))
        (call-interactively (key-binding (kbd "g"))))
      (should (= (length prompts) 1))
      (should-not started))))

(ert-deftest codex-ide-plugins-revert-buffer-uses-cached-refresh ()
  (with-temp-buffer
    (codex-ide-plugins-mode)
    (let (forces asked)
      (cl-letf (((symbol-function 'codex-ide-plugins--start-load)
                 (lambda (&optional force) (push force forces)))
                ((symbol-function 'y-or-n-p)
                 (lambda (_prompt) (setq asked t) t)))
        ;; Interactive `revert-buffer' passes IGNORE-AUTO as t.
        (revert-buffer t)
        (should asked)
        (setq asked nil)
        (revert-buffer t t)
        (should-not asked))
      (should (equal forces '(nil nil))))))

(ert-deftest codex-ide-plugins-has-no-capital-g-binding ()
  (should-not (memq (lookup-key codex-ide-plugins-mode-map (kbd "G"))
                    '(revert-buffer codex-ide-plugins-refresh))))

(ert-deftest codex-ide-plugins-reuses-loaded-buffer-without-refetching ()
  (let* ((directory (codex-ide--normalize-directory "/tmp/project"))
         (session (make-codex-ide-session :directory directory))
         (buffer (get-buffer-create codex-ide-plugins--buffer-name))
         started)
    (unwind-protect
        (progn
          (with-current-buffer buffer
            (codex-ide-plugins-mode)
            (setq-local codex-ide-plugins--directory directory
                        codex-ide-plugins--loaded-p t
                        codex-ide-plugins--loading-p nil))
          (cl-letf (((symbol-function 'pop-to-buffer) #'ignore)
                    ((symbol-function 'codex-ide-plugins--start-load)
                     (lambda (&rest _) (setq started t))))
            (should (eq (codex-ide-plugins session) nil))
            (should-not started)))
      (kill-buffer buffer))))

(ert-deftest codex-ide-plugins-special-marks-and-unmark-all ()
  (let ((available (codex-ide-plugins-test--plugin
                    "available" "available@test" nil nil))
        (enabled (codex-ide-plugins-test--plugin
                  "enabled" "enabled@test" t t)))
    (codex-ide-plugins-test--with-list (list available enabled)
      (codex-ide-plugins-mark-install)
      (codex-ide-plugins-mark-disable)
      (should (equal (mapcar #'cdr (codex-ide-plugins--marks)) '(?I ?D)))
      (codex-ide-plugins-unmark-all)
      (should-not (codex-ide-plugins--marks)))))

(ert-deftest codex-ide-plugins-inapplicable-marks-advance-without-marking ()
  ;; Like `package-menu-mode', mark keys always advance to the next line,
  ;; but only mark rows the operation applies to.
  (let ((plugins (cl-loop for name in '("a" "b" "c" "d" "e")
                          collect (codex-ide-plugins-test--plugin
                                   name (concat name "@test") nil nil))))
    (plist-put (nth 0 plugins) :available nil)
    (codex-ide-plugins-test--with-list plugins
      (dolist (command '(codex-ide-plugins-mark-install
                         codex-ide-plugins-mark-remove
                         codex-ide-plugins-mark-enable
                         codex-ide-plugins-mark-disable))
        (let ((line (line-number-at-pos)))
          (funcall command)
          (should (= (line-number-at-pos) (1+ line)))))
      (should-not (codex-ide-plugins--marks))
      ;; Unmarking an unmarked row also advances.
      (let ((line (line-number-at-pos)))
        (codex-ide-plugins-unmark)
        (should (= (line-number-at-pos) (1+ line)))))))

(ert-deftest codex-ide-plugins-mark-keys-advance-past-non-plugin-rows ()
  (codex-ide-plugins-test--with-empty-list
    (codex-ide-plugins-test--capturing-requests
      (codex-ide-plugins--start-load)
      (goto-char (point-min))
      ;; The only row is the loading status row.
      (codex-ide-plugins-mark)
      (should (eobp))
      (should-not (codex-ide-plugins--marks)))))

(ert-deftest codex-ide-plugins-column-marking-uses-full-values ()
  (let ((alpha (codex-ide-plugins-test--plugin
                "alpha" "alpha@test" nil nil))
        (beta (codex-ide-plugins-test--plugin
               "beta" "beta@test" nil nil)))
    (plist-put beta :short-description
               "A uniquely matching complete description")
    (codex-ide-plugins-test--with-list (list alpha beta)
      (codex-ide-plugins--mark-by-column
       'description "Description" "uniquely matching")
      (should (= (length (codex-ide-plugins--marks)) 1))
      (should (equal (caar (codex-ide-plugins--marks)) "beta@test")))))

(ert-deftest codex-ide-plugins-capital-action-prefers-generic-marks ()
  (let ((alpha (codex-ide-plugins-test--plugin
                "alpha" "alpha@test" nil nil))
        (beta (codex-ide-plugins-test--plugin
               "beta" "beta@test" nil nil))
        captured)
    (codex-ide-plugins-test--with-list (list alpha beta)
      (codex-ide-plugins-mark)
      (cl-letf (((symbol-function 'codex-ide-plugins--execute-actions)
                 (lambda (actions) (setq captured actions))))
        (codex-ide-plugins-install))
      (should (= (length captured) 1))
      (should (eq (caar captured) 'install))
      (should (equal (plist-get (nth 2 (car captured)) :name) "alpha")))))

(defun codex-ide-plugins-test--row (id)
  "Return the text of the row for ID in the current plugin list."
  (save-excursion
    (goto-char (point-min))
    (while (and (not (eobp)) (not (equal (tabulated-list-get-id) id)))
      (forward-line 1))
    (buffer-substring-no-properties (line-beginning-position)
                                    (line-end-position))))

(ert-deftest codex-ide-plugins-execute-marks-runs-each-operation ()
  (let ((available (codex-ide-plugins-test--plugin
                    "available" "available@test" nil nil))
        (enabled (codex-ide-plugins-test--plugin
                  "enabled" "enabled@test" t t))
        actions reloaded)
    (codex-ide-plugins-test--with-list (list available enabled)
      (codex-ide-plugins-mark-install)
      (codex-ide-plugins-mark-disable)
      (cl-letf (((symbol-function 'codex-ide-plugins--confirm-actions)
                 (lambda (_) t))
                ((symbol-function 'codex-ide-plugins--request-session)
                 (lambda () 'session))
                ((symbol-function 'codex-ide-plugins--perform-action-async)
                 (lambda (session kind plugin callback)
                   (push (list session kind (plist-get plugin :id)) actions)
                   (funcall callback '((status . "ok")) nil)))
                ((symbol-function
                  'codex-ide-plugins--refresh-completion-caches)
                 #'ignore)
                ((symbol-function 'codex-ide-plugins--start-load)
                 (lambda (&rest _) (setq reloaded t)))
                ((symbol-function 'codex-ide--installed-plugins-async)
                 (lambda (&rest _) (error "Installed plugins requested"))))
        (codex-ide-plugins-execute-marks))
      ;; The rows show each operation's outcome at once, without reloading
      ;; the catalog or asking Codex, whose installed list may lag behind.
      (should-not reloaded)
      (should (string-match-p "  Yes +Yes "
                              (codex-ide-plugins-test--row "available@test")))
      (should (string-match-p "  Yes +No "
                              (codex-ide-plugins-test--row "enabled@test")))
      (should (equal (nreverse actions)
                     '((session install "available@test")
                       (session disable "enabled@test"))))
      (should-not (codex-ide-plugins--marks)))))

(ert-deftest codex-ide-plugins-apply-actions-updates-changed-rows-in-place ()
  (let ((new (codex-ide-plugins-test--plugin "new" "new@test" nil nil))
        (gone (codex-ide-plugins-test--plugin "gone" "gone@test" t t))
        (kept (codex-ide-plugins-test--plugin "kept" "kept@test" t t))
        (other (codex-ide-plugins-test--plugin "other" "other@test" nil nil))
        printed)
    (codex-ide-plugins-test--with-list (list new gone kept other)
      (setq codex-ide-plugins--entries-cache tabulated-list-entries)
      ;; A mark on an unrelated row and point on a changed row are kept.
      (codex-ide-plugins--goto-id "kept@test")
      (tabulated-list-put-tag ">")
      (codex-ide-plugins--goto-id "new@test")
      (forward-char 4)
      (let ((column (current-column))
            (lines (count-lines (point-min) (point-max)))
            (other-row (codex-ide-plugins-test--row "other@test"))
            (kept-row (codex-ide-plugins-test--row "kept@test"))
            (printer tabulated-list-printer))
        (cl-letf (((symbol-function 'codex-ide-plugins--request-session)
                   (lambda () 'session))
                  ((symbol-function 'codex-ide--list-plugins-async)
                   (lambda (&rest _) (error "Full catalog reloaded")))
                  ((symbol-function 'tabulated-list-print)
                   (lambda (&rest _) (error "Whole list reprinted"))))
          (setq-local tabulated-list-printer
                      (lambda (id cols)
                        (push id printed)
                        (funcall printer id cols)))
          (codex-ide-plugins--apply-actions
           `((install "new@test" ,new)
             (remove "gone@test" ,gone)
             ;; Plugins without a row are ignored.
             (install "absent@test"
                      ,(codex-ide-plugins-test--plugin
                        "absent" "absent@test" nil nil)))))
        ;; Only the two changed rows were printed.
        (should (equal (sort printed #'string<) '("gone@test" "new@test")))
        (should (= (count-lines (point-min) (point-max)) lines))
        (should (string-match-p "  Yes +Yes "
                                (codex-ide-plugins-test--row "new@test")))
        (should (string-match-p "  No +N/A "
                                (codex-ide-plugins-test--row "gone@test")))
        (should (equal (codex-ide-plugins-test--row "other@test") other-row))
        (should (equal (codex-ide-plugins-test--row "kept@test") kept-row))
        (should (string-prefix-p ">" kept-row))
        (should (equal (tabulated-list-get-id) "new@test"))
        (should (= (current-column) column))
        ;; The cached entries and item records follow the new state, so a
        ;; later sort shows the same data.
        (should (codex-ide-plugins--installed-p
                 (cdr (gethash "new@test" codex-ide-plugins--items-by-id))))
        (should-not (codex-ide-plugins--installed-p
                     (cdr (gethash "gone@test"
                                   codex-ide-plugins--items-by-id))))
        (should (equal (aref (cadr (assoc "gone@test"
                                          codex-ide-plugins--entries-cache))
                             2)
                       "No"))
        ;; The original records are not modified.
        (should-not (codex-ide-plugins--installed-p new))
        (should (codex-ide-plugins--installed-p gone))))))

(ert-deftest codex-ide-plugins-default-sort-shows-installed-first-by-name ()
  (let ((directory (codex-ide--normalize-directory "/tmp/project"))
        list-callback)
    (unwind-protect
        (cl-letf (((symbol-function 'pop-to-buffer) #'ignore)
                  ((symbol-function 'codex-ide-plugins--request-session)
                   (lambda () (make-codex-ide-session :directory directory)))
                  ((symbol-function 'codex-ide--list-plugins-async)
                   (lambda (_session _force callback)
                     (setq list-callback callback))))
          (codex-ide-plugins (make-codex-ide-session :directory directory))
          (funcall list-callback
                   (codex-ide-plugins-test--response
                    (codex-ide-plugins-test--plugin "delta" "delta@test" nil nil)
                    (codex-ide-plugins-test--plugin "charlie" "charlie@test" t t)
                    (codex-ide-plugins-test--plugin "bravo" "bravo@test" nil nil)
                    (codex-ide-plugins-test--plugin "alpha" "alpha@test" t nil))
                   nil)
          (with-current-buffer codex-ide-plugins--buffer-name
            (should (equal tabulated-list-sort-key '("Installed" . t)))
            (let (ids)
              (goto-char (point-min))
              (while (not (eobp))
                (push (tabulated-list-get-id) ids)
                (forward-line 1))
              (should (equal (nreverse ids)
                             '("alpha@test" "charlie@test"
                               "bravo@test" "delta@test"))))
            ;; Sorting the displayed list does not reorder or truncate the
            ;; cached entries.
            (tabulated-list-sort 0)
            (should (equal (mapcar #'car codex-ide-plugins--entries-cache)
                           '("alpha@test" "bravo@test"
                             "charlie@test" "delta@test")))))
      (when (get-buffer codex-ide-plugins--buffer-name)
        (kill-buffer codex-ide-plugins--buffer-name)))))

;;; Plugin commands outside the plugin list

(ert-deftest codex-ide-plugins-action-applies-matches-plugin-state ()
  (let ((available (codex-ide-plugins-test--plugin "a" "a@test" nil nil))
        (enabled (codex-ide-plugins-test--plugin "e" "e@test" t t))
        (disabled (codex-ide-plugins-test--plugin "d" "d@test" t nil))
        (blocked (codex-ide-plugins-test--plugin "b" "b@test" nil nil)))
    (plist-put blocked :available nil)
    (should (equal (mapcar
                    (lambda (kind)
                      (mapcar (lambda (plugin)
                                (and (codex-ide-plugins--action-applies-p
                                      kind plugin)
                                     t))
                              (list available enabled disabled blocked)))
                    '(install remove enable disable))
                   '((t nil nil nil)
                     (nil t t nil)
                     (nil nil t nil)
                     (nil t nil nil))))))

(ert-deftest codex-ide-plugins-read-plugin-offers-applicable-plugins ()
  (let ((zeta (codex-ide-plugins-test--plugin "zeta" "zeta@test" nil nil))
        (alpha (codex-ide-plugins-test--plugin
                "alpha" "alpha@one" nil nil '((name . "one"))))
        (alpha-two (codex-ide-plugins-test--plugin
                    "alpha" "alpha@two" nil nil '((name . "two"))))
        (installed (codex-ide-plugins-test--plugin "inst" "inst@test" t t))
        offered annotation)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt table &rest _)
                 (setq offered (all-completions "" table)
                       annotation
                       (funcall (alist-get 'annotation-function
                                           (cdr (funcall table "" nil
                                                         'metadata)))
                                "Zeta"))
                 "Alpha [two]")))
      (should (eq (codex-ide-plugins--read-plugin
                   'install (list zeta alpha installed alpha-two))
                  alpha-two)))
    ;; Installed plugins are not offered for installation, candidates are
    ;; sorted, and shared names show their marketplace.
    (should (equal offered '("Alpha [one]" "Alpha [two]" "Zeta")))
    (should (string-match-p "1\\.2\\.3  test-market  zeta description"
                            (substring-no-properties annotation)))
    (should-error (codex-ide-plugins--read-plugin 'enable (list zeta))
                  :type 'user-error)))

(ert-deftest codex-ide-plugins-install-reuses-loaded-plugin-list ()
  (let ((plugin (codex-ide-plugins-test--plugin "a" "a@test" nil nil))
        requested)
    (codex-ide-plugins-test--with-list (list plugin)
      (setq codex-ide-plugins--loaded-p t)
      (let ((buffer (current-buffer)))
        (cl-letf (((symbol-function 'codex-ide-plugins--browser-buffer)
                   (lambda () buffer))
                  ((symbol-function 'codex-ide--list-plugins)
                   (lambda (&rest _) (setq requested 'list) nil))
                  ((symbol-function 'codex-ide--installed-plugins)
                   (lambda (&rest _)
                     (setq requested 'installed)
                     (codex-ide-plugins-test--response
                      (codex-ide-plugins-test--plugin "i" "i@test" t t)))))
          (with-temp-buffer
            (should (equal (codex-ide-plugins--fetch-plugins
                            'install 'session "/tmp/project/")
                           (list plugin)))
            (should-not requested)
            ;; Another project's catalog may differ, so it is fetched.
            (codex-ide-plugins--fetch-plugins 'install 'session "/tmp/other/")
            (should (eq requested 'list))
            (should (equal (mapcar (lambda (plugin) (plist-get plugin :id))
                                   (codex-ide-plugins--fetch-plugins
                                    'remove 'session "/tmp/project/"))
                           '("i@test")))
            (should (eq requested 'installed))))))))

(ert-deftest codex-ide-plugins-command-runs-operation-and-updates-list ()
  (let ((plugin (codex-ide-plugins-test--plugin "a" "a@test" t t))
        actions messages)
    (codex-ide-plugins-test--with-list (list plugin)
      (let ((buffer (current-buffer)))
        (cl-letf (((symbol-function 'codex-ide-plugins--command-session)
                   (lambda (_) (cons 'session "/tmp/project/")))
                  ((symbol-function 'codex-ide-plugins--fetch-plugins)
                   (lambda (&rest _) (list plugin)))
                  ((symbol-function 'codex-ide-plugins--perform-action-async)
                   (lambda (session kind plugin callback)
                     (push (list session kind (plist-get plugin :id)) actions)
                     (funcall callback '((status . "ok")) nil)))
                  ((symbol-function
                    'codex-ide-plugins--refresh-completion-caches)
                   #'ignore)
                  ((symbol-function 'codex-ide-plugins--browser-buffer)
                   (lambda () buffer))
                  ((symbol-function 'message)
                   (lambda (format &rest args)
                     (push (apply #'format-message format args) messages))))
          (with-temp-buffer
            (codex-ide-plugin-disable "a@test")
            (should-error (codex-ide-plugin-enable "a@test")
                          :type 'user-error)
            (should-error (codex-ide-plugin-uninstall "missing@test")
                          :type 'user-error))
          (should (equal actions '((session disable "a@test"))))
          (should (string-match-p "  Yes +No "
                                  (codex-ide-plugins-test--row "a@test")))
          (should (equal (car messages) "Disabled Codex plugin A")))))))

(ert-deftest codex-ide-plugins-command-reports-failures ()
  (let ((plugin (codex-ide-plugins-test--plugin "a" "a@test" nil nil))
        shown refreshed)
    (cl-letf (((symbol-function 'codex-ide-plugins--command-session)
               (lambda (_) (cons 'session "/tmp/project/")))
              ((symbol-function 'codex-ide-plugins--perform-action-async)
               (lambda (_session _kind _plugin callback)
                 (funcall callback nil '((message . "denied")))))
              ((symbol-function 'codex-ide-plugins--apply-actions)
               (lambda (&rest _) (setq refreshed t)))
              ((symbol-function 'codex-ide-plugins-detail--apply-actions)
               (lambda (&rest _) (setq refreshed t)))
              ((symbol-function 'codex-ide-plugins--show-failures)
               (lambda (failures hint) (setq shown (list failures hint)))))
      (codex-ide-plugin-install plugin))
    (should-not refreshed)
    (should (equal shown '((("A" . ((message . "denied")))) nil)))))

(ert-deftest codex-ide-plugins-describe-offers-relevant-plugins ()
  (let ((available (codex-ide-plugins-test--plugin "a" "a@test" nil nil))
        (installed (codex-ide-plugins-test--plugin "i" "i@test" t nil))
        (blocked (codex-ide-plugins-test--plugin "b" "b@test" nil nil))
        offered described)
    (plist-put blocked :available nil)
    (cl-letf (((symbol-function 'codex-ide-plugins--command-session)
               (lambda (_) (cons 'session "/tmp/project/")))
              ((symbol-function 'codex-ide-plugins--fetch-plugins)
               (lambda (kind &rest _)
                 (should (eq kind 'describe))
                 (list available installed blocked)))
              ((symbol-function 'completing-read)
               (lambda (_prompt table &rest _)
                 (setq offered (all-completions "" table))
                 "I"))
              ((symbol-function 'codex-ide-plugins--show-detail)
               (lambda (kind plugin session)
                 (setq described (list kind (plist-get plugin :id) session)))))
      (call-interactively #'codex-ide-describe-plugin)
      (should (equal offered '("A" "I")))
      (should (equal described '(plugin "i@test" session)))
      ;; A prefix argument offers every plugin; Lisp callers may name any.
      (let ((current-prefix-arg '(4)))
        (call-interactively #'codex-ide-describe-plugin))
      (should (equal offered '("A" "B" "I")))
      (codex-ide-describe-plugin "b@test")
      (should (equal described '(plugin "b@test" session)))
      (should-error (codex-ide-describe-plugin nil) :type 'user-error)
      (should-error (codex-ide-plugin-enable nil) :type 'user-error))))

(ert-deftest codex-ide-plugins-describe-defaults-to-plugin-at-point ()
  (let ((alpha (codex-ide-plugins-test--plugin "alpha" "alpha@test" nil nil))
        (beta (codex-ide-plugins-test--plugin "beta" "beta@test" nil nil))
        default)
    (codex-ide-plugins-test--with-list (list alpha beta)
      (forward-line 1)
      (cl-letf (((symbol-function 'codex-ide-plugins--command-session)
                 (lambda (_) (cons 'session "/tmp/project/")))
                ((symbol-function 'codex-ide-plugins--fetch-plugins)
                 (lambda (&rest _) (list alpha beta)))
                ((symbol-function 'completing-read)
                 (lambda (_prompt _table _pred _require _initial _history def)
                   (setq default def)
                   def))
                ((symbol-function 'codex-ide-plugins--show-detail) #'ignore))
        (call-interactively #'codex-ide-describe-plugin)))
    (should (equal default "Beta"))))

(ert-deftest codex-ide-plugins-uninstall-uses-remote-plugin-id ()
  ;; Codex uninstalls remote plugins only by their remote id.
  (let ((remote (codex-ide-plugins-test--plugin "r" "r@remote" t t))
        (local (codex-ide-plugins-test--plugin "l" "l@local" t t))
        ids)
    (plist-put remote :remote-id "plugins~Plugin_abc")
    (cl-letf (((symbol-function 'codex-ide--uninstall-plugin-async)
               (lambda (_session id callback)
                 (push id ids)
                 (funcall callback nil nil))))
      (codex-ide-plugins--perform-action-async 'session 'remove remote #'ignore)
      (codex-ide-plugins--perform-action-async 'session 'remove local #'ignore))
    (should (equal (nreverse ids) '("plugins~Plugin_abc" "l@local")))))

(ert-deftest codex-ide-plugins-detail-revert-reloads-plugin ()
  (let ((plugin (codex-ide-plugins-test--plugin "a" "a@test" t t))
        reads detail-buffer)
    (cl-letf (((symbol-function 'codex-ide--read-plugin-async)
               (lambda (&rest _) (setq reads (1+ (or reads 0)))))
              ((symbol-function 'pop-to-buffer)
               (lambda (buffer &rest _) (setq detail-buffer buffer)))
              ((symbol-function 'codex-ide-plugins--command-session)
               (lambda (session) (cons session "/tmp/project/")))
              ((symbol-function 'codex-ide--installed-plugins-async)
               (lambda (_session callback)
                 (funcall callback (codex-ide-plugins-test--response) nil))))
      (codex-ide-plugins--show-detail 'plugin plugin 'session)
      (with-current-buffer detail-buffer
        (revert-buffer)
        (should (= reads 2))
        ;; The plugin is no longer in plugin/installed, so it shows as
        ;; uninstalled.
        (should (string-match-p "^Installed: No" (buffer-string))))
      (kill-buffer detail-buffer))))

;; Filters

(ert-deftest codex-ide-plugins-filter-keys-share-the-list-filters ()
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "/ i"))
              #'codex-ide-plugins-filter-by-installed))
  ;; `/ m' is the shared marked filter, so the marketplace is on `/ M'.
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "/ M"))
              #'codex-ide-plugins-filter-by-marketplace))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "/ m"))
              #'codex-ide-session-list-filter-marked))
  (should (eq (lookup-key codex-ide-plugins-mode-map (kbd "/ /"))
              #'codex-ide-session-list-clear-filters)))

(ert-deftest codex-ide-plugins-filter-by-installed-and-update-rows ()
  (let ((alpha (codex-ide-plugins-test--plugin "alpha" "alpha@test" t t))
        (beta (codex-ide-plugins-test--plugin "beta" "beta@test" nil nil)))
    (codex-ide-plugins-test--with-list (list alpha beta)
      (let ((entries tabulated-list-entries))
        (setq-local codex-ide-plugins--entries-cache entries
                    codex-ide-session-list--entries-function
                    #'codex-ide-plugins--entries)
        (setq tabulated-list-entries
              #'codex-ide-session-list--tabulated-entries))
      (tabulated-list-print)
      (cl-letf (((symbol-function 'read-regexp) (lambda (&rest _) "no")))
        (codex-ide-plugins-filter-by-installed))
      (should (equal (mapcar #'car (funcall tabulated-list-entries))
                     '("beta@test")))
      ;; Installing beta in place updates the rows filters re-filter.
      (plist-put beta :installed t)
      (codex-ide-plugins--update-rows (list beta))
      (codex-ide-session-list-clear-filters)
      (cl-letf (((symbol-function 'read-regexp) (lambda (&rest _) "no")))
        (codex-ide-plugins-filter-by-installed))
      (should-not (funcall tabulated-list-entries)))))

(provide 'codex-ide-plugins-tests)

;;; codex-ide-plugins-tests.el ends here
