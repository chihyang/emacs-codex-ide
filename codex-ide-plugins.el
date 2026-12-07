;;; codex-ide-plugins.el --- Browse and manage Codex plugins -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; A package-menu-style browser for plugins advertised by Codex app-server.

;;; Code:

(require 'cl-lib)
(require 'pp)
(require 'seq)
(require 'subr-x)
(require 'codex-ide)
(require 'codex-ide-session-list)

(defconst codex-ide-plugins--buffer-name "*Codex Plugins*")
(defconst codex-ide-plugins--detail-buffer-name "*Codex Plugin Detail*")
(defconst codex-ide-plugins--operation-buffer-name "*Codex Plugin Operations*")

(defvar-local codex-ide-plugins--directory nil)
(defvar-local codex-ide-plugins--session nil)
(defvar-local codex-ide-plugins--items-by-id nil)
(defvar-local codex-ide-plugins--entries-cache nil)
(defvar-local codex-ide-plugins--next-entry-index 0)
(defvar-local codex-ide-plugins--loaded-p nil
  "Non-nil once a complete `plugin/list' catalog has been displayed.")
(defvar-local codex-ide-plugins--loading-p nil)
(defvar-local codex-ide-plugins--load-error nil)
(defvar-local codex-ide-plugins--request-token nil)
(defvar-local codex-ide-plugins--operation-p nil)
(defvar-local codex-ide-plugins-detail--request-token nil)

(defvar codex-ide-plugins-mode-map (make-sparse-keymap)
  "Keymap for `codex-ide-plugins-mode'.")

(defvar codex-ide-plugins-mark-by-map (make-sparse-keymap)
  "Prefix map for marking plugins by displayed columns.")

(define-key codex-ide-plugins-mark-by-map (kbd "i")
            #'codex-ide-plugins-mark-by-installed)
(define-key codex-ide-plugins-mark-by-map (kbd "e")
            #'codex-ide-plugins-mark-by-enabled)
(define-key codex-ide-plugins-mark-by-map (kbd "a")
            #'codex-ide-plugins-mark-by-available)
(define-key codex-ide-plugins-mark-by-map (kbd "n")
            #'codex-ide-plugins-mark-by-name)
(define-key codex-ide-plugins-mark-by-map (kbd "m")
            #'codex-ide-plugins-mark-by-marketplace)
(define-key codex-ide-plugins-mark-by-map (kbd "v")
            #'codex-ide-plugins-mark-by-version)
(define-key codex-ide-plugins-mark-by-map (kbd "d")
            #'codex-ide-plugins-mark-by-description)

(set-keymap-parent codex-ide-plugins-mode-map codex-ide-session-list-mode-map)
(define-key codex-ide-plugins-mode-map (kbd "RET") #'codex-ide-plugins-detail)
(define-key codex-ide-plugins-mode-map (kbd "m") #'codex-ide-plugins-mark)
(define-key codex-ide-plugins-mode-map (kbd "i")
            #'codex-ide-plugins-mark-install)
(define-key codex-ide-plugins-mode-map (kbd "k")
            #'codex-ide-plugins-mark-remove)
(define-key codex-ide-plugins-mode-map (kbd "e")
            #'codex-ide-plugins-mark-enable)
(define-key codex-ide-plugins-mode-map (kbd "d")
            #'codex-ide-plugins-mark-disable)
(define-key codex-ide-plugins-mode-map (kbd "I") #'codex-ide-plugins-install)
(define-key codex-ide-plugins-mode-map (kbd "K") #'codex-ide-plugins-remove)
(define-key codex-ide-plugins-mode-map (kbd "E") #'codex-ide-plugins-enable)
(define-key codex-ide-plugins-mode-map (kbd "D") #'codex-ide-plugins-disable)
(define-key codex-ide-plugins-mode-map (kbd "u") #'codex-ide-plugins-unmark)
(define-key codex-ide-plugins-mode-map (kbd "U")
            #'codex-ide-plugins-unmark-all)
(define-key codex-ide-plugins-mode-map (kbd "x")
            #'codex-ide-plugins-execute-marks)
(define-key codex-ide-plugins-mode-map (kbd "g") #'codex-ide-plugins-refresh)
(define-key codex-ide-plugins-mode-map (kbd "%") codex-ide-plugins-mark-by-map)

(define-derived-mode codex-ide-plugins-mode codex-ide-session-list-mode
  "Codex-Plugins"
  "Mode for browsing and managing Codex plugins."
  (setq-local truncate-string-ellipsis "...")
  (setq-local revert-buffer-function #'codex-ide-plugins--revert-buffer)
  (setq-local tabulated-list-printer #'codex-ide-plugins--print-entry)
  (setq-local mode-line-process
              '(:eval (codex-ide-plugins--mode-line-status))))

(define-derived-mode codex-ide-plugins-detail-mode special-mode
  "Codex-Plugin-Detail"
  "Mode for inspecting a Codex plugin or marketplace error.")

(defun codex-ide-plugins--as-list (value)
  "Return VALUE as a list."
  (cond ((vectorp value) (append value nil))
        ((proper-list-p value) value)
        (t nil)))

(defun codex-ide-plugins--true-p (value)
  "Return non-nil when JSON VALUE represents true."
  (not (memq value '(nil :json-false))))

(defun codex-ide-plugins--installed-p (plugin)
  "Return non-nil when PLUGIN is installed."
  (codex-ide-plugins--true-p (alist-get 'installed plugin)))

(defun codex-ide-plugins--enabled-p (plugin)
  "Return non-nil when PLUGIN is enabled."
  (codex-ide-plugins--true-p (alist-get 'enabled plugin)))

(defun codex-ide-plugins--available-p (plugin)
  "Return non-nil when PLUGIN may be installed and used."
  (and (not (equal (alist-get 'availability plugin) "DISABLED_BY_ADMIN"))
       (not (equal (alist-get 'installPolicy plugin) "NOT_AVAILABLE"))))

(defun codex-ide-plugins--state (plugin)
  "Return PLUGIN's user-facing state."
  (cond ((not (codex-ide-plugins--available-p plugin)) "Unavailable")
        ((and (codex-ide-plugins--installed-p plugin)
              (codex-ide-plugins--enabled-p plugin)) "Enabled")
        ((codex-ide-plugins--installed-p plugin) "Disabled")
        (t "Available")))

(defconst codex-ide-plugins--operation-labels
  '((install "install" "Installing" "Installed")
    (remove "uninstall" "Uninstalling" "Uninstalled")
    (enable "enable" "Enabling" "Enabled")
    (disable "disable" "Disabling" "Disabled"))
  "Verb, progressive, and past-tense labels for each plugin operation.")

(defun codex-ide-plugins--operation-label (kind index)
  "Return label INDEX (0 verb, 1 progressive, 2 past) for operation KIND."
  (nth index (alist-get kind codex-ide-plugins--operation-labels)))

(defun codex-ide-plugins--action-applies-p (kind plugin)
  "Return non-nil when operation KIND applies to PLUGIN's current state.
KIND is `install', `remove', `enable', or `disable'.  Mark keys and the
standalone plugin commands share these rules."
  (let ((installed (codex-ide-plugins--installed-p plugin)))
    (pcase kind
      ('install (and (not installed) (codex-ide-plugins--available-p plugin)))
      ('remove installed)
      ('enable (and installed (not (codex-ide-plugins--enabled-p plugin))))
      ('disable (and installed (codex-ide-plugins--enabled-p plugin))))))

(defun codex-ide-plugins--installed-label (plugin)
  "Return the Installed column label for PLUGIN."
  (if (codex-ide-plugins--installed-p plugin) "Yes" "No"))

(defun codex-ide-plugins--enabled-label (plugin)
  "Return the Enabled column label for PLUGIN."
  (if (codex-ide-plugins--installed-p plugin)
      (if (codex-ide-plugins--enabled-p plugin) "Yes" "No")
    "N/A"))

(defun codex-ide-plugins--available-label (plugin)
  "Return the Available column label for PLUGIN."
  (if (codex-ide-plugins--available-p plugin) "Yes" "No"))

(defun codex-ide-plugins--interface (plugin)
  "Return PLUGIN's interface metadata when it is an alist."
  (let ((interface (alist-get 'interface plugin)))
    (and (listp interface) interface)))

(defun codex-ide-plugins--display-name (plugin)
  "Return PLUGIN's preferred display name."
  (or (alist-get 'displayName (codex-ide-plugins--interface plugin))
      (alist-get 'name plugin) "Unnamed plugin"))

(defun codex-ide-plugins--description (plugin)
  "Return PLUGIN's preferred short description."
  (or (alist-get 'shortDescription (codex-ide-plugins--interface plugin))
      (alist-get 'longDescription (codex-ide-plugins--interface plugin))
      (alist-get 'description plugin) ""))

(defun codex-ide-plugins--version (plugin)
  "Return PLUGIN's best available version."
  (or (alist-get 'localVersion plugin) (alist-get 'version plugin) ""))

(defun codex-ide-plugins--marketplace (plugin)
  "Return marketplace metadata attached to PLUGIN."
  (alist-get 'codex-ide-marketplace plugin))

(defun codex-ide-plugins--marketplace-name (plugin)
  "Return PLUGIN's marketplace display name."
  (let* ((marketplace (codex-ide-plugins--marketplace plugin))
         (interface (and marketplace (alist-get 'interface marketplace))))
    (or (and (listp interface) (alist-get 'displayName interface))
        (and marketplace (alist-get 'name marketplace)) "")))

(defun codex-ide-plugins--normalize-response (response)
  "Flatten plugin/list RESPONSE into plugins and marketplace errors."
  (let (plugins errors)
    (dolist (marketplace
             (codex-ide-plugins--as-list (alist-get 'marketplaces response)))
      (let ((metadata (assq-delete-all 'plugins (copy-tree marketplace))))
        (dolist (plugin
                 (codex-ide-plugins--as-list (alist-get 'plugins marketplace)))
          (push (cons (cons 'codex-ide-marketplace metadata) plugin)
                plugins))))
    (dolist (error
             (codex-ide-plugins--as-list
              (alist-get 'marketplaceLoadErrors response)))
      (push error errors))
    (list :plugins (nreverse plugins) :errors (nreverse errors))))

(defun codex-ide-plugins--plugin-id (plugin index)
  "Return PLUGIN's stable id, using INDEX as a final fallback."
  (or (alist-get 'id plugin)
      (list (alist-get 'name plugin)
            (codex-ide-plugins--marketplace-name plugin) index)))

(defun codex-ide-plugins--plugin-entry (plugin index)
  "Return a tabulated entry for PLUGIN at INDEX."
  (let ((id (codex-ide-plugins--plugin-id plugin index)))
    (puthash id (cons 'plugin plugin) codex-ide-plugins--items-by-id)
    (list id
          (vector
           (codex-ide-session-list-cell
            (codex-ide-plugins--display-name plugin)
            'codex-ide-session-list-primary-face)
           (codex-ide-session-list-cell
            (codex-ide-plugins--version plugin)
            'codex-ide-session-list-id-face)
           (codex-ide-session-list-cell
            (codex-ide-plugins--installed-label plugin)
            'codex-ide-session-list-status-face)
           (codex-ide-session-list-cell
            (codex-ide-plugins--enabled-label plugin)
            'codex-ide-session-list-status-face)
           (codex-ide-session-list-cell
            (codex-ide-plugins--available-label plugin)
            'codex-ide-session-list-status-face)
           (codex-ide-session-list-cell
            (codex-ide-plugins--marketplace-name plugin)
            'codex-ide-session-list-secondary-face)
           (codex-ide-session-list-cell
            (codex-ide-plugins--description plugin)
            'codex-ide-session-list-secondary-face)))))

(defun codex-ide-plugins--error-entry (error index)
  "Return a tabulated entry for marketplace ERROR at INDEX."
  (let ((id (list 'error (alist-get 'marketplacePath error) index)))
    (puthash id (cons 'error error) codex-ide-plugins--items-by-id)
    (list id
          (vector
           (codex-ide-session-list-cell
            "Marketplace error" 'codex-ide-session-list-primary-face)
           ""
           (codex-ide-session-list-cell "Error" 'error)
           "" ""
           (codex-ide-session-list-cell
            (or (alist-get 'marketplacePath error) "")
            'codex-ide-session-list-secondary-face)
           (codex-ide-session-list-cell
            (or (alist-get 'message error) (format "%S" error))
            'codex-ide-session-list-secondary-face)))))

(defun codex-ide-plugins--session-directory (session)
  "Return the normalized project directory for SESSION or the current buffer."
  (codex-ide--normalize-directory
   (or (and session (codex-ide-session-directory session))
       (codex-ide--get-working-directory))))

(defun codex-ide-plugins--live-session (session directory)
  "Return SESSION when its process is live, else a query session for DIRECTORY."
  (if (and (codex-ide-session-p session)
           (process-live-p (codex-ide-session-process session)))
      session
    (codex-ide--prepare-session-operations)
    (codex-ide--ensure-query-session-for-thread-selection directory)))

(defun codex-ide-plugins--request-session ()
  "Return a live app-server session for the current plugins buffer."
  (setq codex-ide-plugins--session
        (codex-ide-plugins--live-session codex-ide-plugins--session
                                         codex-ide-plugins--directory)))

(defun codex-ide-plugins--status-entry (state description &optional face)
  "Return a placeholder row showing STATE and DESCRIPTION with FACE."
  (list (list 'status state)
        (vector
         (codex-ide-session-list-cell "Plugins" 'codex-ide-session-list-primary-face)
         ""
         (codex-ide-session-list-cell state (or face 'shadow))
         "" "" ""
         (codex-ide-session-list-cell
          description 'codex-ide-session-list-secondary-face))))

(defun codex-ide-plugins--entries ()
  "Return cached entries, or a status row when there are none.
`tabulated-list' sorts every entry, so a status row shown beside plugin rows
would be sorted among them.  Once plugin rows exist, loading and error status
is shown by `codex-ide-plugins--mode-line-status' instead.

A copy of the cache is returned because `tabulated-list-print' sorts entries
in place.  The cache therefore keeps its name order, which a stable sort on
another column preserves within equal values; on Emacs versions before 30,
sorting in place could also leave the cache variable pointing into the middle
of the sorted list."
  (or (copy-sequence codex-ide-plugins--entries-cache)
      (cond
       (codex-ide-plugins--loading-p
        (list (codex-ide-plugins--status-entry
               "Loading" "Fetching plugins...")))
       (codex-ide-plugins--load-error
        (list (codex-ide-plugins--status-entry
               "Error" codex-ide-plugins--load-error 'error))))))

(defun codex-ide-plugins--sort-cache-by-name ()
  "Sort cached entries by their Name column.
Sorting by another column is stable, so rows with equal values in that column,
such as all installed plugins, stay in name order."
  (setq codex-ide-plugins--entries-cache
        (sort codex-ide-plugins--entries-cache
              (lambda (a b)
                (string< (aref (cadr a) 0) (aref (cadr b) 0))))))

(defun codex-ide-plugins--mode-line-status ()
  "Return mode-line text describing plugin loading state."
  (cond
   (codex-ide-plugins--loading-p
    (propertize ":Loading catalog" 'face 'shadow))
   (codex-ide-plugins--load-error
    (propertize ":Error" 'face 'error
                'help-echo codex-ide-plugins--load-error))
   (t "")))

(defun codex-ide-plugins--print-entry (id cols)
  "Insert the plugin row ID with column strings COLS at point.
This is a leaner `tabulated-list-printer' for catalogs with tens of thousands
of rows.  It keeps cell faces, row ids, and column names, and omits per-cell
help text.  ASCII cells are padded with plain spaces, whose width is exact.
Cells with other characters, whose displayed width depends on the font, are
padded with a display space aligned to the next column, as
`tabulated-list-print-col' does."
  (if (not (cl-every #'stringp cols))
      (tabulated-list-print-entry id cols)
    (let* ((format tabulated-list-format)
           (last (1- (length format)))
           (beg (point))
           (x (max tabulated-list-padding 0))
           (inhibit-read-only t))
      (insert (make-string x ?\s))
      (dotimes (n (1+ last))
        (let* ((column (aref format n))
               (width (nth 1 column))
               (pad-right (or (plist-get (nthcdr 3 column) :pad-right) 1))
               (label (aref cols n))
               (start (point)))
          (if (= n last)
              (insert label)
            (let* ((ascii (= (length label) (string-bytes label)))
                   (label-width (if ascii
                                    (length label)
                                  (string-width label)))
                   (padding (+ pad-right (max 0 (- width label-width)))))
              (when (> label-width width)
                ;; Like `tabulated-list-print-col', keep the full text for
                ;; buffer search and hide the overflow behind an ellipsis.
                (setq label (truncate-string-to-width label width nil nil t t)
                      padding pad-right))
              (setq x (+ x width pad-right))
              (insert label
                      (if ascii
                          (make-string padding ?\s)
                        (propertize (make-string (max 1 padding) ?\s)
                                    'display `(space :align-to ,x))))))
          (put-text-property start (point)
                             'tabulated-list-column-name (car column))))
      (insert ?\n)
      (add-text-properties
       beg (point) `(tabulated-list-id ,id tabulated-list-entry ,cols)))))

(defun codex-ide-plugins--error-message (error)
  "Return a user-facing message for app-server ERROR."
  (or (and (listp error) (alist-get 'message error))
      (and (symbolp (car-safe error)) (error-message-string error))
      (and error (format "%S" error))
      "Unknown app-server error"))

(defun codex-ide-plugins--append-results (plugins errors &optional replace-existing)
  "Append deduplicated PLUGINS and marketplace ERRORS to the current list.
When REPLACE-EXISTING is non-nil, replace existing rows with the new records
in a single O(n+m) pass rather than one O(n) pass per replacement."
  (let (new-entries
        (replacements (and replace-existing (make-hash-table :test #'equal))))
    (dolist (plugin plugins)
      (let* ((index codex-ide-plugins--next-entry-index)
             (id (codex-ide-plugins--plugin-id plugin index))
             (existing (gethash id codex-ide-plugins--items-by-id)))
        (cond
         ((and existing replace-existing)
          (puthash id (codex-ide-plugins--plugin-entry plugin index)
                   replacements))
         ((not existing)
          (push (codex-ide-plugins--plugin-entry plugin index) new-entries)
          (setq codex-ide-plugins--next-entry-index (1+ index))))))
    (when (and replacements (> (hash-table-count replacements) 0))
      (setq codex-ide-plugins--entries-cache
            (mapcar (lambda (entry)
                      (or (gethash (car entry) replacements) entry))
                    codex-ide-plugins--entries-cache)))
    (dolist (error errors)
      (let ((index codex-ide-plugins--next-entry-index))
        (push (codex-ide-plugins--error-entry error index) new-entries)
        (setq codex-ide-plugins--next-entry-index (1+ index))))
    (setq codex-ide-plugins--entries-cache
          (nconc codex-ide-plugins--entries-cache (nreverse new-entries)))))

(defun codex-ide-plugins--reset-items ()
  "Forget all displayed plugin rows."
  (setq codex-ide-plugins--items-by-id (make-hash-table :test #'equal)
        codex-ide-plugins--entries-cache nil
        codex-ide-plugins--next-entry-index 0))

(defun codex-ide-plugins--plugin-count ()
  "Return the number of plugin rows currently displayed."
  (let ((count 0))
    (maphash (lambda (_id item)
               (when (eq (car item) 'plugin)
                 (setq count (1+ count))))
             codex-ide-plugins--items-by-id)
    count))

(defun codex-ide-plugins--finish-catalog (buffer token result error)
  "Replace BUFFER's rows with the `plugin/list' catalog for load TOKEN.
RESULT and ERROR come from `plugin/list'.  On error, the rows already shown
are kept.  Building and printing tens of thousands of rows allocates heavily,
so garbage collection is deferred until the list is displayed."
  (codex-ide--with-deferred-gc t
    (codex-ide-plugins--finish-catalog-1 buffer token result error)))

(defun codex-ide-plugins--finish-catalog-1 (buffer token result error)
  "Implement `codex-ide-plugins--finish-catalog' for BUFFER and TOKEN.
RESULT and ERROR come from `plugin/list'."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (eq token codex-ide-plugins--request-token)
        (setq codex-ide-plugins--request-token nil
              codex-ide-plugins--loading-p nil)
        (if error
            (progn
              (setq codex-ide-plugins--load-error
                    (codex-ide-plugins--error-message error))
              (message "Codex plugin catalog failed: %s"
                       codex-ide-plugins--load-error))
          (let ((normalized (codex-ide-plugins--normalize-response result)))
            (codex-ide-plugins--reset-items)
            (codex-ide-plugins--append-results
             (plist-get normalized :plugins)
             (plist-get normalized :errors))
            (codex-ide-plugins--sort-cache-by-name)
            (setq codex-ide-plugins--loaded-p t)
            (let ((count (codex-ide-plugins--plugin-count)))
              (message "Loaded %d Codex %s" count
                       (if (= count 1) "plugin" "plugins")))))
        (codex-ide-plugins--refresh-list)))))

(defun codex-ide-plugins--start-load (&optional force-refetch)
  "Load the plugin catalog asynchronously, optionally with FORCE-REFETCH.
The catalog comes from `plugin/list', which Codex answers from its local
catalog cache unless FORCE-REFETCH asks it to refresh that cache remotely.
Partial results are never shown: a first load displays only a loading row,
and a reload keeps the previous complete catalog visible until the new one
replaces it."
  (unless codex-ide-plugins--loading-p
    (let ((buffer (current-buffer))
          (token (list 'plugin-catalog (float-time))))
      (setq codex-ide-plugins--loading-p t
            codex-ide-plugins--load-error nil
            codex-ide-plugins--request-token token)
      (codex-ide-plugins--refresh-list)
      ;; The catalog response is tens of megabytes.  Defer GC from the request
      ;; until the rows are printed; collections over a large Emacs heap can
      ;; otherwise cost more than receiving and rendering the catalog.
      (codex-ide--gc-deferral-begin)
      (condition-case err
          (codex-ide--list-plugins-async
           (codex-ide-plugins--request-session) force-refetch
           (lambda (result error)
             (unwind-protect
                 (codex-ide-plugins--finish-catalog buffer token result error)
               (codex-ide--gc-deferral-end))))
        (error
         (unwind-protect
             (codex-ide-plugins--finish-catalog buffer token nil err)
           (codex-ide--gc-deferral-end)))))))

(defun codex-ide-plugins--item-at-point ()
  "Return the item record at point, or signal a user error."
  (or (and codex-ide-plugins--items-by-id
           (gethash (tabulated-list-get-id) codex-ide-plugins--items-by-id))
      (user-error "No Codex plugin or marketplace error at point")))

(defun codex-ide-plugins--plugin-at-point ()
  "Return the plugin at point, or signal a user error."
  (let ((record (codex-ide-plugins--item-at-point)))
    (unless (eq (car record) 'plugin)
      (user-error "This row is a marketplace error, not a plugin"))
    (cdr record)))

(defun codex-ide-plugins--insert-field (label value)
  "Insert detail field LABEL with VALUE when VALUE is present."
  (when (and value (not (equal value "")))
    (insert (propertize (concat label ": ") 'face 'bold)
            (if (or (listp value) (vectorp value))
                (string-trim-right (pp-to-string value))
              (format "%s" value))
            "\n")))

(defun codex-ide-plugins--insert-names (label values name-key)
  "Insert LABEL section for VALUES, using NAME-KEY for structured entries."
  (let ((items (codex-ide-plugins--as-list values)))
    (when items
      (insert "\n" (propertize (concat label "\n") 'face 'bold))
      (dolist (item items)
        (insert "- " (format "%s" (if (listp item)
                                      (or (alist-get name-key item) item)
                                    item)) "\n")))))

(defun codex-ide-plugins--render-detail (buffer item response error token)
  "Render plugin RESPONSE or ERROR for ITEM in BUFFER when TOKEN is current."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (eq token codex-ide-plugins-detail--request-token)
        (let ((inhibit-read-only t))
          (erase-buffer)
          (if error
              (insert (propertize "Plugin detail failed" 'face 'error)
                      "\n\n" (codex-ide-plugins--error-message error) "\n")
            (let* ((detail (or (alist-get 'plugin response) response))
                   (summary (or (alist-get 'summary detail) item))
                   (interface (codex-ide-plugins--interface summary)))
              (insert (propertize (codex-ide-plugins--display-name summary)
                                  'face '(:height 1.25 :weight bold)) "\n\n")
              (codex-ide-plugins--insert-field
               "State" (codex-ide-plugins--state summary))
              (codex-ide-plugins--insert-field "ID" (alist-get 'id summary))
              (codex-ide-plugins--insert-field "Name" (alist-get 'name summary))
              (codex-ide-plugins--insert-field
               "Marketplace" (or (alist-get 'marketplaceName detail)
                                 (codex-ide-plugins--marketplace-name item)))
              (codex-ide-plugins--insert-field
               "Description" (or (alist-get 'description detail)
                                 (alist-get 'longDescription interface)
                                 (codex-ide-plugins--description summary)))
              (codex-ide-plugins--insert-field
               "Version" (alist-get 'version summary))
              (codex-ide-plugins--insert-field
               "Installed version" (alist-get 'localVersion summary))
              (codex-ide-plugins--insert-field
               "Source" (alist-get 'source summary))
              (codex-ide-plugins--insert-field
               "Category" (alist-get 'category interface))
              (codex-ide-plugins--insert-field
               "Developer" (alist-get 'developerName interface))
              (codex-ide-plugins--insert-field
               "Website" (alist-get 'websiteUrl interface))
              (codex-ide-plugins--insert-names
               "Skills" (alist-get 'skills detail) 'name)
              (codex-ide-plugins--insert-names
               "Apps" (alist-get 'apps detail) 'name)
              (codex-ide-plugins--insert-names
               "MCP servers" (alist-get 'mcpServers detail) 'name)
              (codex-ide-plugins--insert-names
               "Hooks" (alist-get 'hooks detail) 'key)))
          (setq codex-ide-plugins-detail--request-token nil)
          (goto-char (point-min)))))))

(defun codex-ide-plugins--show-detail (kind item)
  "Show details for ITEM of KIND without blocking Emacs."
  (let ((buffer (get-buffer-create codex-ide-plugins--detail-buffer-name)))
    (if (eq kind 'error)
        (with-current-buffer buffer
          (let ((inhibit-read-only t))
            (erase-buffer)
            (codex-ide-plugins-detail-mode)
            (insert (propertize "Plugin marketplace error"
                                'face '(:height 1.25 :weight bold)) "\n\n")
            (codex-ide-plugins--insert-field
             "Marketplace path" (alist-get 'marketplacePath item))
            (codex-ide-plugins--insert-field
             "Message" (alist-get 'message item))
            (goto-char (point-min))))
      (let ((session (codex-ide-plugins--request-session))
            (token (list 'plugin-read (float-time))))
        (with-current-buffer buffer
          (let ((inhibit-read-only t))
            (erase-buffer)
            (codex-ide-plugins-detail-mode)
            (setq codex-ide-plugins-detail--request-token token)
            (insert "Loading plugin details...\n")))
        (condition-case err
            (codex-ide--read-plugin-async
             session item (codex-ide-plugins--marketplace item)
             (lambda (result error)
               (codex-ide-plugins--render-detail
                buffer item result error token)))
          (error
           (codex-ide-plugins--render-detail
            buffer item nil err token)))))
    (pop-to-buffer buffer)))

(defun codex-ide-plugins-detail ()
  "Inspect the plugin or marketplace error at point."
  (interactive)
  (pcase-let ((`(,kind . ,item) (codex-ide-plugins--item-at-point)))
    (codex-ide-plugins--show-detail kind item)))

(defun codex-ide-plugins--mark-when (predicate character)
  "Mark the plugin at point with CHARACTER when PREDICATE accepts it.
Point always advances to the next line, as in `package-menu-mode', whether or
not the row was marked.  Rows that are not plugins are never marked."
  (let* ((item (and codex-ide-plugins--items-by-id
                    (gethash (tabulated-list-get-id)
                             codex-ide-plugins--items-by-id)))
         (plugin (and (eq (car item) 'plugin) (cdr item))))
    (if (and plugin (funcall predicate plugin))
        (tabulated-list-put-tag (char-to-string character) t)
      (forward-line 1))))

(defun codex-ide-plugins-mark ()
  "Mark the plugin at point generically and advance."
  (interactive)
  (codex-ide-plugins--mark-when #'always ?>))

(defun codex-ide-plugins-mark-install ()
  "Mark the available plugin at point for installation and advance.
Only advances when the plugin is already installed or unavailable."
  (interactive)
  (codex-ide-plugins--mark-when
   (apply-partially #'codex-ide-plugins--action-applies-p 'install) ?I))

(defun codex-ide-plugins-mark-remove ()
  "Mark the installed plugin at point for removal and advance.
Only advances when the plugin is not installed."
  (interactive)
  (codex-ide-plugins--mark-when
   (apply-partially #'codex-ide-plugins--action-applies-p 'remove) ?K))

(defun codex-ide-plugins-mark-enable ()
  "Mark the disabled installed plugin at point for enabling and advance.
Only advances when the plugin is not installed or is already enabled."
  (interactive)
  (codex-ide-plugins--mark-when
   (apply-partially #'codex-ide-plugins--action-applies-p 'enable) ?E))

(defun codex-ide-plugins-mark-disable ()
  "Mark the enabled plugin at point for disabling and advance.
Only advances when the plugin is not installed or not enabled."
  (interactive)
  (codex-ide-plugins--mark-when
   (apply-partially #'codex-ide-plugins--action-applies-p 'disable) ?D))

(defun codex-ide-plugins-unmark ()
  "Remove the mark at point and advance."
  (interactive)
  (if (tabulated-list-get-id)
      (tabulated-list-put-tag " " t)
    (forward-line 1)))

(defun codex-ide-plugins--marks ()
  "Return marked row ids and characters in buffer order."
  (let (marks)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((mark (and (memq (char-after (line-beginning-position))
                                     '(?> ?I ?K ?E ?D))
                               (char-after (line-beginning-position))))
                    (id (tabulated-list-get-id)))
          (push (cons id mark) marks))
        (forward-line 1)))
    (nreverse marks)))

(defun codex-ide-plugins--clear-marks (&optional ids)
  "Clear all marks, or only marks whose ids occur in IDS."
  (let ((count 0))
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((id (tabulated-list-get-id))
                    ((or (null ids) (member id ids)))
                    ((memq (char-after (line-beginning-position))
                           '(?> ?I ?K ?E ?D))))
          (tabulated-list-put-tag " ")
          (setq count (1+ count)))
        (forward-line 1)))
    count))

(defun codex-ide-plugins-unmark-all ()
  "Remove every mark from the plugin list."
  (interactive)
  (let ((count (codex-ide-plugins--clear-marks)))
    (message "Cleared %d plugin %s" count (if (= count 1) "mark" "marks"))))

(defun codex-ide-plugins--column-value (plugin column)
  "Return PLUGIN's full displayed value for COLUMN."
  (pcase column
    ('installed (codex-ide-plugins--installed-label plugin))
    ('enabled (codex-ide-plugins--enabled-label plugin))
    ('available (codex-ide-plugins--available-label plugin))
    ('name (codex-ide-plugins--display-name plugin))
    ('marketplace (codex-ide-plugins--marketplace-name plugin))
    ('version (codex-ide-plugins--version plugin))
    ('description (codex-ide-plugins--description plugin))))

(defun codex-ide-plugins--mark-by-column (column label regexp)
  "Generically mark plugins whose COLUMN named LABEL matches REGEXP."
  (let ((case-fold-search t) (count 0))
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((id (tabulated-list-get-id))
                    (record (gethash id codex-ide-plugins--items-by-id))
                    ((eq (car record) 'plugin))
                    ((string-match-p regexp
                                     (codex-ide-plugins--column-value
                                      (cdr record) column))))
          (unless (eq (char-after (line-beginning-position)) ?>)
            (setq count (1+ count)))
          (tabulated-list-put-tag ">"))
        (forward-line 1)))
    (message "Marked %d Codex %s matching %s"
             count (if (= count 1) "plugin" "plugins") label)))

(defun codex-ide-plugins--read-and-mark-column (column label)
  "Read a regexp and mark plugins by COLUMN named LABEL."
  (codex-ide-plugins--mark-by-column
   column label (read-regexp (format "Mark by %s regexp: " label))))

(defun codex-ide-plugins-mark-by-installed ()
  "Mark plugins whose installed status matches a regexp."
  (interactive) (codex-ide-plugins--read-and-mark-column 'installed "Installed"))
(defun codex-ide-plugins-mark-by-enabled ()
  "Mark plugins whose enabled status matches a regexp."
  (interactive) (codex-ide-plugins--read-and-mark-column 'enabled "Enabled"))
(defun codex-ide-plugins-mark-by-available ()
  "Mark plugins whose available status matches a regexp."
  (interactive) (codex-ide-plugins--read-and-mark-column 'available "Available"))
(defun codex-ide-plugins-mark-by-name ()
  "Mark plugins whose name matches a regexp."
  (interactive) (codex-ide-plugins--read-and-mark-column 'name "Name"))
(defun codex-ide-plugins-mark-by-marketplace ()
  "Mark plugins whose marketplace matches a regexp."
  (interactive)
  (codex-ide-plugins--read-and-mark-column 'marketplace "Marketplace"))
(defun codex-ide-plugins-mark-by-version ()
  "Mark plugins whose version matches a regexp."
  (interactive) (codex-ide-plugins--read-and-mark-column 'version "Version"))
(defun codex-ide-plugins-mark-by-description ()
  "Mark plugins whose description matches a regexp."
  (interactive)
  (codex-ide-plugins--read-and-mark-column 'description "Description"))

(defun codex-ide-plugins--actions (marks &optional generic-action)
  "Return operations represented by MARKS.
When GENERIC-ACTION is non-nil, apply it only to generic marks."
  (delq nil
        (mapcar
         (lambda (mark)
           (when-let* ((action
                        (if generic-action
                            (and (eq (cdr mark) ?>) generic-action)
                          (pcase (cdr mark)
                            (?I 'install) (?K 'remove)
                            (?E 'enable) (?D 'disable))))
                       (record (gethash (car mark)
                                        codex-ide-plugins--items-by-id))
                       ((eq (car record) 'plugin)))
             (list action (car mark) (cdr record))))
         marks)))

(defun codex-ide-plugins--confirm-actions (actions)
  "Return non-nil when the user confirms plugin ACTIONS."
  (let (parts)
    (dolist (kind '(install remove enable disable))
      (let ((count (seq-count (lambda (action) (eq (car action) kind)) actions)))
        (when (> count 0)
          (push (format "%s %d %s" (capitalize (symbol-name kind)) count
                        (if (= count 1) "plugin" "plugins")) parts))))
    (yes-or-no-p (concat (string-join (nreverse parts) " and ") "? "))))

(defun codex-ide-plugins--refresh-completion-caches ()
  "Refresh skill mention caches for live non-query sessions."
  (dolist (session codex-ide--sessions)
    (when (and (not (codex-ide-session-query-only session))
               (process-live-p (codex-ide-session-process session)))
      (codex-ide-mention-refresh-skill-cache-after-change session))))

(defun codex-ide-plugins--show-failures (failures &optional hint)
  "Show plugin operation FAILURES in a diagnostic buffer, ending with HINT."
  (let ((buffer (get-buffer-create codex-ide-plugins--operation-buffer-name)))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "Codex plugin operations failed\n\n")
        (dolist (failure failures)
          (insert "Plugin: " (car failure) "\n"
                  "Error: " (codex-ide-plugins--error-message
                             (cdr failure)) "\n\n"))
        (when hint
          (insert hint "\n"))
        (special-mode)))
    (display-buffer buffer)))

(defun codex-ide-plugins--uninstall-id (plugin)
  "Return the id with which to uninstall PLUGIN.
Codex uninstalls a remote plugin only when given its remote id, such as
\"plugins~Plugin_...\"; a \"name@marketplace\" id takes the local path,
which succeeds without uninstalling the remote plugin."
  (or (alist-get 'remotePluginId plugin) (alist-get 'id plugin)))

(defun codex-ide-plugins--perform-action (session kind plugin)
  "Perform KIND on PLUGIN using SESSION."
  (pcase kind
    ('install
     (codex-ide--install-plugin
      session plugin (codex-ide-plugins--marketplace plugin)))
    ('remove (codex-ide--uninstall-plugin
              session (codex-ide-plugins--uninstall-id plugin)))
    ('enable (codex-ide--set-plugin-enabled
              session (alist-get 'id plugin) t))
    ('disable (codex-ide--set-plugin-enabled
               session (alist-get 'id plugin) nil))))

(defun codex-ide-plugins--perform-action-async
    (session kind plugin callback)
  "Perform KIND on PLUGIN using SESSION, then invoke CALLBACK."
  (pcase kind
    ('install
     (codex-ide--install-plugin-async
      session plugin (codex-ide-plugins--marketplace plugin) callback))
    ('remove
     (codex-ide--uninstall-plugin-async
      session (codex-ide-plugins--uninstall-id plugin) callback))
    ('enable
     (codex-ide--set-plugin-enabled-async
      session (alist-get 'id plugin) t callback))
    ('disable
     (codex-ide--set-plugin-enabled-async
      session (alist-get 'id plugin) nil callback))))

(defun codex-ide-plugins--run-actions (session actions callback)
  "Perform plugin ACTIONS in order using SESSION, then call CALLBACK.
Each action is (KIND ID PLUGIN).  CALLBACK receives the ids that succeeded
and the (NAME . ERROR) failures, both in action order."
  (let (succeeded failures)
    (cl-labels
        ((fail (plugin error)
           (push (cons (codex-ide-plugins--display-name plugin) error)
                 failures))
         (run (remaining)
           (if (null remaining)
               (funcall callback (nreverse succeeded) (nreverse failures))
             (pcase-let ((`(,kind ,id ,plugin) (car remaining)))
               (condition-case err
                   (codex-ide-plugins--perform-action-async
                    session kind plugin
                    (lambda (_result error)
                      (if error
                          (fail plugin error)
                        (push id succeeded))
                      (run (cdr remaining))))
                 (error
                  (fail plugin err)
                  (run (cdr remaining))))))))
      (run actions))))

(defun codex-ide-plugins--after-actions (succeeded failures buffer hint)
  "Refresh state after plugin operations and report FAILURES.
SUCCEEDED lists the ids of plugins that changed.  Their rows are updated in
the plugin list BUFFER when it is non-nil.  HINT ends the failure report."
  (when succeeded
    (codex-ide-plugins--refresh-completion-caches)
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (codex-ide-plugins--refresh-states succeeded))))
  (when failures
    (codex-ide-plugins--show-failures failures hint)))

(defun codex-ide-plugins--execute-actions (actions)
  "Confirm and execute plugin ACTIONS asynchronously in order."
  (when (codex-ide-plugins--confirm-actions actions)
    (when codex-ide-plugins--operation-p
      (user-error "Codex plugin operations are already running"))
    (let ((session (codex-ide-plugins--request-session))
          (buffer (current-buffer)))
      (setq codex-ide-plugins--operation-p t)
      (codex-ide-plugins--run-actions
       session actions
       (lambda (succeeded failures)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (setq codex-ide-plugins--operation-p nil)
             (when succeeded
               (codex-ide-plugins--clear-marks succeeded))))
         (codex-ide-plugins--after-actions
          succeeded failures buffer
          "Failed rows remain marked. Refresh with g and retry."))))))

(defun codex-ide-plugins-execute-marks ()
  "Execute all special plugin marks."
  (interactive)
  (let* ((marks (codex-ide-plugins--marks))
         (actions (codex-ide-plugins--actions marks)))
    (unless marks (user-error "No Codex plugins marked"))
    (unless actions (user-error "No I, R, E, or D marks to execute"))
    (codex-ide-plugins--execute-actions actions)))

(defun codex-ide-plugins--execute-current-action (kind)
  "Execute KIND for generic marks, or for the plugin at point."
  (let ((actions (codex-ide-plugins--actions
                  (codex-ide-plugins--marks) kind)))
    (unless actions
      (setq actions
            (list (list kind (tabulated-list-get-id)
                        (codex-ide-plugins--plugin-at-point)))))
    (codex-ide-plugins--execute-actions actions)))

(defun codex-ide-plugins-install ()
  "Install generically marked plugins, or the plugin at point."
  (interactive) (codex-ide-plugins--execute-current-action 'install))
(defun codex-ide-plugins-remove ()
  "Remove generically marked plugins, or the plugin at point."
  (interactive) (codex-ide-plugins--execute-current-action 'remove))
(defun codex-ide-plugins-enable ()
  "Enable generically marked plugins, or the plugin at point."
  (interactive) (codex-ide-plugins--execute-current-action 'enable))
(defun codex-ide-plugins-disable ()
  "Disable generically marked plugins, or the plugin at point."
  (interactive) (codex-ide-plugins--execute-current-action 'disable))

(defun codex-ide-plugins--restore-marks (marks)
  "Restore MARKS after refreshing the list."
  (save-excursion
    (goto-char (point-min))
    (while (not (eobp))
      (when-let* ((id (tabulated-list-get-id))
                  (mark (alist-get id marks nil nil #'equal)))
        (tabulated-list-put-tag (char-to-string mark)))
      (forward-line 1))))

(defun codex-ide-plugins--goto-id (id)
  "Move to the row identified by ID and return non-nil on success."
  (when id
    (goto-char (point-min))
    (let (found)
      (while (and (not found) (not (eobp)))
        (if (equal (tabulated-list-get-id) id)
            (setq found t)
          (forward-line 1)))
      found)))

;;; Updating rows after plugin operations

(defun codex-ide-plugins--uninstalled-record (plugin)
  "Return a copy of PLUGIN marked as not installed and not enabled."
  (let ((record (copy-sequence plugin)))
    (setf (alist-get 'installed record) :json-false
          (alist-get 'enabled record) :json-false)
    record))

(defun codex-ide-plugins--changed-records (changed-ids installed)
  "Return updated plugin records for rows whose state changed.
INSTALLED is a list of plugin records from `plugin/installed'.  Rows for
installed plugins are updated when their installed or enabled state differs.
Ids in CHANGED-IDS that are absent from INSTALLED are no longer installed."
  (let ((installed-ids (make-hash-table :test #'equal))
        records)
    (dolist (plugin installed)
      (let* ((id (alist-get 'id plugin))
             (item (gethash id codex-ide-plugins--items-by-id))
             (current (and (eq (car item) 'plugin) (cdr item))))
        (puthash id t installed-ids)
        (when (and current
                   (not (and (eq (codex-ide-plugins--installed-p current)
                                 (codex-ide-plugins--installed-p plugin))
                             (eq (codex-ide-plugins--enabled-p current)
                                 (codex-ide-plugins--enabled-p plugin)))))
          (push plugin records))))
    (dolist (id changed-ids)
      (let ((item (gethash id codex-ide-plugins--items-by-id)))
        (when (and (eq (car item) 'plugin)
                   (not (gethash id installed-ids))
                   (codex-ide-plugins--installed-p (cdr item)))
          (push (codex-ide-plugins--uninstalled-record (cdr item))
                records))))
    (nreverse records)))

(defun codex-ide-plugins--replace-row (entry)
  "Reprint the row for tabulated ENTRY in place, keeping its mark."
  (when (codex-ide-plugins--goto-id (car entry))
    (let ((inhibit-read-only t)
          (tag (char-after (line-beginning-position))))
      (delete-region (line-beginning-position) (line-beginning-position 2))
      (funcall tabulated-list-printer (car entry) (cadr entry))
      (forward-line -1)
      (unless (memq tag '(nil ?\s))
        (tabulated-list-put-tag (char-to-string tag))))))

(defun codex-ide-plugins--update-rows (records)
  "Replace the rows for plugin RECORDS without reprinting the whole list.
Rows keep their current position, so a list sorted by a changed column is
re-sorted on the next refresh or sort."
  (when records
    (let ((replacements (make-hash-table :test #'equal))
          (id (tabulated-list-get-id))
          (column (current-column)))
      (dolist (record records)
        (let ((entry (codex-ide-plugins--plugin-entry record 0)))
          (puthash (car entry) entry replacements)))
      (setq codex-ide-plugins--entries-cache
            (mapcar (lambda (entry)
                      (or (gethash (car entry) replacements) entry))
                    codex-ide-plugins--entries-cache))
      (maphash (lambda (_id entry) (codex-ide-plugins--replace-row entry))
               replacements)
      (if (codex-ide-plugins--goto-id id)
          (move-to-column column)
        (goto-char (point-min))))))

(defun codex-ide-plugins--refresh-states (changed-ids)
  "Update rows for CHANGED-IDS from the small `plugin/installed' response.
Plugin operations change only installed and enabled state, so this avoids
reloading the full catalog.  If the request fails, reload the catalog."
  (let ((buffer (current-buffer)))
    (condition-case nil
        (codex-ide--installed-plugins-async
         (codex-ide-plugins--request-session)
         (lambda (result error)
           (when (buffer-live-p buffer)
             (with-current-buffer buffer
               (if error
                   (codex-ide-plugins--start-load)
                 (codex-ide-plugins--update-rows
                  (codex-ide-plugins--changed-records
                   changed-ids
                   (codex-ide-plugins--response-plugins result))))))))
      (error (codex-ide-plugins--start-load)))))

(defun codex-ide-plugins--refresh-list ()
  "Refresh plugins while preserving point, sorting, and marks."
  (let* ((id (tabulated-list-get-id))
         (line (line-number-at-pos))
         (column (current-column))
         (marks (codex-ide-plugins--marks))
         (entries (funcall tabulated-list-entries)))
    (let ((tabulated-list-entries entries))
      (tabulated-list-print t))
    (unless (codex-ide-plugins--goto-id id)
      (goto-char (point-min))
      (forward-line (1- (max 1 line))))
    (move-to-column column)
    (codex-ide-plugins--restore-marks marks)
    (force-mode-line-update)))

(defun codex-ide-plugins-refresh (&optional force-refetch noconfirm)
  "Refresh plugin catalogs after confirmation.
With a prefix argument FORCE-REFETCH, bypass remote catalog caches.
When NOCONFIRM is non-nil, refresh without asking."
  (interactive "P")
  (cond
   (codex-ide-plugins--loading-p
    (message "Codex plugin catalogs are already loading"))
   ((or noconfirm
        (y-or-n-p (if force-refetch
                      "Refetch remote Codex plugin catalogs? "
                    "Refresh Codex plugin list? ")))
    (codex-ide-plugins--start-load force-refetch))))

(defun codex-ide-plugins--revert-buffer (&optional _ignore-auto noconfirm)
  "Refresh plugins for `revert-buffer', honoring NOCONFIRM.
`revert-buffer' passes IGNORE-AUTO as t without a prefix argument, so it
is not treated as a request to bypass remote catalog caches."
  (codex-ide-plugins-refresh nil noconfirm))

;;;###autoload
(defun codex-ide-plugins (&optional session)
  "Browse plugins available to SESSION or the current project."
  (interactive)
  (setq session (or session (codex-ide--get-default-session-for-current-buffer)))
  (let* ((directory (codex-ide-plugins--session-directory session))
         (existing (get-buffer codex-ide-plugins--buffer-name))
         (buffer
          (if (and (buffer-live-p existing)
                   (with-current-buffer existing
                     (and (derived-mode-p 'codex-ide-plugins-mode)
                          (equal codex-ide-plugins--directory directory))))
              existing
            (codex-ide-session-list--setup
             codex-ide-plugins--buffer-name
             #'codex-ide-plugins-mode
             [("Name"        26 t)
              ("Version"     14 t)
              ("Installed"   10 t)
              ("Enabled"      9 t)
              ("Available"   10 t)
              ("Marketplace" 22 t)
              ("Description" 48 t)]
             #'codex-ide-plugins--entries
             #'ignore
             ;; Reversed so "Yes" sorts before "No": installed plugins first.
             '("Installed" . t)
             (lambda ()
               (setq-local default-directory directory
                           codex-ide-plugins--directory directory
                           codex-ide-plugins--session session
                           codex-ide-plugins--entries-cache nil
                           codex-ide-plugins--next-entry-index 0
                           codex-ide-plugins--loaded-p nil
                           codex-ide-plugins--loading-p nil
                           codex-ide-plugins--load-error nil
                           codex-ide-plugins--request-token nil))))))
    (pop-to-buffer buffer)
    (with-current-buffer buffer
      (unless (or codex-ide-plugins--loaded-p
                  codex-ide-plugins--loading-p)
        (codex-ide-plugins--start-load)))))

;;; Plugin commands outside the plugin list

(defun codex-ide-plugins--browser-buffer ()
  "Return the plugin list buffer when it shows a loaded catalog."
  (let ((buffer (get-buffer codex-ide-plugins--buffer-name)))
    (and (buffer-live-p buffer)
         (with-current-buffer buffer
           (and (derived-mode-p 'codex-ide-plugins-mode)
                codex-ide-plugins--loaded-p))
         buffer)))

(defun codex-ide-plugins--browser-plugins (directory)
  "Return the plugins loaded in the plugin list for DIRECTORY, if any."
  (when-let* ((buffer (codex-ide-plugins--browser-buffer)))
    (with-current-buffer buffer
      (when (equal codex-ide-plugins--directory directory)
        (let (plugins)
          (maphash (lambda (_id item)
                     (when (eq (car item) 'plugin)
                       (push (cdr item) plugins)))
                   codex-ide-plugins--items-by-id)
          plugins)))))

(defun codex-ide-plugins--response-plugins (response)
  "Return the plugins in a `plugin/list' or `plugin/installed' RESPONSE."
  (plist-get (codex-ide-plugins--normalize-response response) :plugins))

(defun codex-ide-plugins--fetch-plugins (kind session directory)
  "Return plugins that operation KIND may apply to, using SESSION.
Installing needs the full catalog: reuse the plugin list for DIRECTORY when it
has loaded, else read Codex's cached catalog.  Other operations only need the
small `plugin/installed' response."
  (if (not (eq kind 'install))
      (codex-ide-plugins--response-plugins
       (codex-ide--installed-plugins session))
    (or (codex-ide-plugins--browser-plugins directory)
        (progn
          (message "Loading Codex plugin catalog...")
          ;; The catalog is tens of megabytes; see `--start-load'.
          (codex-ide--with-deferred-gc t
            (let ((codex-ide-request-timeout
                   (max codex-ide-request-timeout 120)))
              (prog1 (codex-ide-plugins--response-plugins
                      (codex-ide--list-plugins session))
                (message "Loading Codex plugin catalog...done"))))))))

(defun codex-ide-plugins--completion-alist (plugins)
  "Return completion candidates for PLUGINS as (STRING . PLUGIN), by name.
Candidates are display names; a name shared by several plugins also shows
the marketplace."
  (let ((counts (make-hash-table :test #'equal))
        candidates)
    (dolist (plugin plugins)
      (cl-incf (gethash (codex-ide-plugins--display-name plugin) counts 0)))
    (dolist (plugin plugins)
      (let ((name (codex-ide-plugins--display-name plugin)))
        (push (cons (if (> (gethash name counts) 1)
                        (format "%s [%s]" name
                                (codex-ide-plugins--marketplace-name plugin))
                      name)
                    plugin)
              candidates)))
    (sort candidates (lambda (a b) (string-collate-lessp
                                    (car a) (car b) nil t)))))

(defun codex-ide-plugins--completion-annotator (candidates)
  "Return an annotation function for completion CANDIDATES.
Annotations show each plugin's version, marketplace, and description."
  (let ((column (+ 2 (apply #'max 0 (mapcar (lambda (candidate)
                                                (string-width (car candidate)))
                                              candidates)))))
    (lambda (string)
      (when-let* ((plugin (cdr (assoc string candidates))))
        (concat
         (propertize " " 'display `(space :align-to ,column))
         (propertize
          (string-join
           (seq-remove #'string-empty-p
                       (list (codex-ide-plugins--version plugin)
                             (codex-ide-plugins--marketplace-name plugin)
                             (codex-ide-plugins--description plugin)))
           "  ")
          'face 'completions-annotations))))))

(defun codex-ide-plugins--read-plugin (kind plugins)
  "Read one of PLUGINS that operation KIND applies to, with completion."
  (let* ((candidates
          (codex-ide-plugins--completion-alist
           (seq-filter (apply-partially #'codex-ide-plugins--action-applies-p
                                        kind)
                       plugins)))
         (annotate (codex-ide-plugins--completion-annotator candidates))
         (verb (codex-ide-plugins--operation-label kind 0)))
    (unless candidates
      (user-error "No Codex plugins to %s" verb))
    (cdr (assoc (completing-read
                 (format "%s Codex plugin: " (capitalize verb))
                 (lambda (string predicate action)
                   (if (eq action 'metadata)
                       `(metadata (category . codex-plugin)
                                  (annotation-function . ,annotate))
                     (complete-with-action action candidates string predicate)))
                 nil t)
                candidates))))

(defun codex-ide-plugins--find-plugin (kind id-or-name plugins)
  "Return the plugin in PLUGINS whose id or name is ID-OR-NAME for KIND."
  (let ((plugin (seq-find (lambda (plugin)
                            (member id-or-name
                                    (list (alist-get 'id plugin)
                                          (alist-get 'name plugin)
                                          (codex-ide-plugins--display-name
                                           plugin))))
                          plugins)))
    (cond
     ((null plugin)
      (user-error "No Codex plugin %s to %s" id-or-name
                  (codex-ide-plugins--operation-label kind 0)))
     ((not (codex-ide-plugins--action-applies-p kind plugin))
      (user-error "Cannot %s Codex plugin %s in its current state"
                  (codex-ide-plugins--operation-label kind 0) id-or-name))
     (t plugin))))

(defun codex-ide-plugins--command-session (session)
  "Return (LIVE-SESSION . DIRECTORY) for SESSION or the current buffer."
  (let* ((session (or session
                      (codex-ide--get-default-session-for-current-buffer)))
         (directory (codex-ide-plugins--session-directory session)))
    (cons (codex-ide-plugins--live-session session directory) directory)))

(defun codex-ide-plugins--command-args (kind)
  "Read interactive arguments for the standalone operation KIND command."
  (pcase-let ((`(,session . ,directory)
               (codex-ide-plugins--command-session nil)))
    (list (codex-ide-plugins--read-plugin
           kind (codex-ide-plugins--fetch-plugins kind session directory))
          session)))

(defun codex-ide-plugins--run-command (kind plugin session)
  "Perform operation KIND on PLUGIN using SESSION.
PLUGIN is a plugin record, or a plugin id or name to look up.  Rows in an
open plugin list are updated afterwards, as after executing marks."
  (pcase-let* ((`(,session . ,directory)
                (codex-ide-plugins--command-session session))
               (plugin (if (stringp plugin)
                           (codex-ide-plugins--find-plugin
                            kind plugin
                            (codex-ide-plugins--fetch-plugins
                             kind session directory))
                         plugin))
               (name (codex-ide-plugins--display-name plugin)))
    (message "%s Codex plugin %s..."
             (codex-ide-plugins--operation-label kind 1) name)
    (codex-ide-plugins--run-actions
     session (list (list kind (alist-get 'id plugin) plugin))
     (lambda (succeeded failures)
       (codex-ide-plugins--after-actions
        succeeded failures (codex-ide-plugins--browser-buffer) nil)
       (when succeeded
         (message "%s Codex plugin %s"
                  (codex-ide-plugins--operation-label kind 2) name))))))

;;;###autoload
(defun codex-ide-plugin-install (plugin &optional session)
  "Install Codex PLUGIN, read with completion over installable plugins.
From Lisp, PLUGIN may be a plugin id or name.  SESSION defaults to the
current buffer's session or a background session for its project."
  (interactive (codex-ide-plugins--command-args 'install))
  (codex-ide-plugins--run-command 'install plugin session))

;;;###autoload
(defun codex-ide-plugin-uninstall (plugin &optional session)
  "Uninstall Codex PLUGIN, read with completion over installed plugins.
From Lisp, PLUGIN may be a plugin id or name.  SESSION defaults to the
current buffer's session or a background session for its project."
  (interactive (codex-ide-plugins--command-args 'remove))
  (codex-ide-plugins--run-command 'remove plugin session))

;;;###autoload
(defun codex-ide-plugin-enable (plugin &optional session)
  "Enable Codex PLUGIN, read with completion over disabled installed plugins.
From Lisp, PLUGIN may be a plugin id or name.  SESSION defaults to the
current buffer's session or a background session for its project."
  (interactive (codex-ide-plugins--command-args 'enable))
  (codex-ide-plugins--run-command 'enable plugin session))

;;;###autoload
(defun codex-ide-plugin-disable (plugin &optional session)
  "Disable Codex PLUGIN, read with completion over enabled plugins.
From Lisp, PLUGIN may be a plugin id or name.  SESSION defaults to the
current buffer's session or a background session for its project."
  (interactive (codex-ide-plugins--command-args 'disable))
  (codex-ide-plugins--run-command 'disable plugin session))

(provide 'codex-ide-plugins)

;;; codex-ide-plugins.el ends here
