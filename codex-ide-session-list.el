;;; codex-ide-session-list.el --- Shared tabulated session list UI -*- lexical-binding: t; -*-

;;; Commentary:

;; Shared `tabulated-list-mode' helpers used by Codex session list buffers.

;;; Code:

(require 'codex-ide)
(require 'hl-line)
(require 'seq)
(require 'tabulated-list)
(require 'codex-ide-help)
(require 'codex-ide-utils)

(defvar codex-ide-display-buffer-pop-up-action)
(defvar codex-ide--display-buffer-other-window-pop-up-action)

(defface codex-ide-session-list-primary-face
  '((t :inherit default :weight semibold))
  "Face used for the primary column in Codex list views."
  :group 'codex-ide)

(defface codex-ide-session-list-secondary-face
  '((t :inherit shadow))
  "Face used for secondary columns in Codex list views."
  :group 'codex-ide)

(defface codex-ide-session-list-id-face
  '((t :inherit font-lock-constant-face))
  "Face used for thread and identifier columns in Codex list views."
  :group 'codex-ide)

(defface codex-ide-session-list-status-face
  '((t :inherit font-lock-keyword-face :weight semibold))
  "Face used for status columns in Codex list views."
  :group 'codex-ide)

(defface codex-ide-session-list-time-face
  '((t :inherit font-lock-doc-face))
  "Face used for timestamp columns in Codex list views."
  :group 'codex-ide)

(defface codex-ide-session-list-current-row-face
  '((t :inherit hl-line :extend t))
  "Face used to highlight the current row in Codex list views."
  :group 'codex-ide)

;; Ensure a live reload replaces any concrete colors left by an older version.
(face-spec-set 'codex-ide-session-list-current-row-face
               '((t :inherit hl-line :extend t))
               'face-defface-spec)

(defvar-local codex-ide-session-list--entries-function nil
  "Function that returns `tabulated-list-entries' for the current buffer.")

(defvar-local codex-ide-session-list--visit-function nil
  "Function called with the current row id when visiting an entry.")

(defvar codex-ide-session-list-mode-map
  (make-sparse-keymap)
  "Keymap for `codex-ide-session-list-mode'.")

(set-keymap-parent codex-ide-session-list-mode-map tabulated-list-mode-map)
(define-key codex-ide-session-list-mode-map
            (kbd "RET")
            #'codex-ide-session-list-display-session-at-point)
(define-key codex-ide-session-list-mode-map
            (kbd "M-<return>")
            #'codex-ide-session-list-display-session-at-point-other-window)
(define-key codex-ide-session-list-mode-map (kbd "n") #'codex-ide-session-list-next)
(define-key codex-ide-session-list-mode-map (kbd "p") #'codex-ide-session-list-previous)
(define-key codex-ide-session-list-mode-map
            (kbd "C-M-j")
            #'codex-ide-session-list-display-session-at-point-other-window)

(define-derived-mode codex-ide-session-list-mode tabulated-list-mode "Codex-Session-List"
  "Parent mode for Codex session list buffers."
  ;; Rows with long descriptions, though truncated on screen, otherwise make
  ;; the mode line show ?? as the line number.
  (setq-local line-number-display-limit-width
              (max 100000 line-number-display-limit-width))
  (codex-ide-disable-line-numbers))

(defun codex-ide-session-list-time-column (name sort)
  "Return the column NAME of times, sorted by SORT, as wide as they need.
Its width follows `codex-ide-time-style'.  See `tabulated-list-format'."
  (list name (max (string-width name) (codex-ide-time-width)) sort))

(defun codex-ide-session-list-cell (text face)
  "Return TEXT propertized with FACE for a tabulated list cell.
Line breaks become spaces, since a row is one line."
  (setq text (or text ""))
  ;; Lists can have tens of thousands of rows, few with line breaks.
  (when (string-match-p "[\n\r]" text)
    (setq text (replace-regexp-in-string "[ \t]*[\n\r][ \t\n\r]*" " " text)))
  (propertize text 'face face))

(defvar-local codex-ide-session-list-filters nil
  "The list's active filter, represented as a zero- or one-element list.
The filter is a plist with `:label' and `:value', shown in the mode line, and
`:predicate', called with a `tabulated-list-entries' element (ID COLS).")

(defvar-local codex-ide-session-list--all-entries nil
  "Every entry the entries function last returned, whether shown or not.")

(defvar-local codex-ide-session-list--hidden-marks nil
  "Marks of rows that filters hide, as (ROW-ID . CHARACTER) pairs.
They come back when a filter change shows their rows again.")

(defvar codex-ide-session-list--reuse-entries nil
  "Non-nil while re-filtering the last entries without fetching them again.")

(defun codex-ide-session-list--tabulated-entries ()
  "Return the entries the current filters show.
Call the entries function first, unless `codex-ide-session-list--reuse-entries'
asks to re-filter the entries it last returned.  The result is a fresh list,
since `tabulated-list-print' sorts it in place."
  (unless (functionp codex-ide-session-list--entries-function)
    (error "No Codex session list entries function configured"))
  (unless (and codex-ide-session-list--reuse-entries
               codex-ide-session-list--all-entries)
    (setq codex-ide-session-list--all-entries
          (funcall codex-ide-session-list--entries-function)))
  (seq-filter #'codex-ide-session-list-shown-p
              codex-ide-session-list--all-entries))

(defun codex-ide-session-list-display-session-at-point ()
  "Display the session for the row at point in another window when possible."
  (interactive)
  (unless (functionp codex-ide-session-list--visit-function)
    (user-error "Nothing to visit in this list"))
  (let ((id (tabulated-list-get-id)))
    (unless id
      (user-error "No list entry at point"))
    (let ((codex-ide-display-buffer-pop-up-action
           codex-ide--display-buffer-other-window-pop-up-action))
      (funcall codex-ide-session-list--visit-function id))))

(defun codex-ide-session-list-display-session-at-point-other-window ()
  "Display the session for the row at point in another window."
  (interactive)
  (codex-ide-session-list-display-session-at-point))

(defun codex-ide-session-list-selected-ids ()
  "Return ids from the current row or every row touched by the active region."
  (if (use-region-p)
      (let ((ids nil)
            (end (max (region-beginning) (1- (region-end)))))
        (save-excursion
          (goto-char (region-beginning))
          (beginning-of-line)
          (while (<= (point) end)
            (when-let* ((id (tabulated-list-get-id)))
              (push id ids))
            (forward-line 1)))
        (or (nreverse ids)
            (user-error "No list entries in region")))
    (let ((id (tabulated-list-get-id)))
      (unless id
        (user-error "No list entry at point"))
      (list id))))

(defun codex-ide-session-list--setup
    (buffer-name mode format entries-function visit-function
                 &optional sort-key setup-function)
  "Create and return a session list buffer.
BUFFER-NAME names the buffer.  MODE is the major mode function to call.
FORMAT is assigned to `tabulated-list-format'.  ENTRIES-FUNCTION computes
the rows, and VISIT-FUNCTION handles session display commands.  SORT-KEY initializes
`tabulated-list-sort-key' when non-nil.  SETUP-FUNCTION is called in the
buffer before the first render when non-nil."
  (let ((buffer (get-buffer-create buffer-name)))
    (with-current-buffer buffer
      (funcall mode)
      (setq tabulated-list-format format
            tabulated-list-padding 2
            tabulated-list-sort-key sort-key
            codex-ide-session-list--entries-function entries-function
            codex-ide-session-list--visit-function visit-function
            tabulated-list-entries #'codex-ide-session-list--tabulated-entries)
      (setq-local hl-line-face 'codex-ide-session-list-current-row-face)
      (hl-line-mode 1)
      (when (functionp setup-function)
        (funcall setup-function))
      (tabulated-list-init-header)
      (tabulated-list-print t))
    buffer))

;;; Marks and details shared by the lists

(defun codex-ide-session-list-put-mark (applies character)
  "Mark the row at point with CHARACTER when APPLIES, then advance.
As in `package-menu-mode', a mark that does not apply to the row, such as
closing a session that is not running, is skipped silently: point still
moves to the next row, so marking down a list never stops."
  (if (and applies (tabulated-list-get-id))
      (tabulated-list-put-tag (char-to-string character) t)
    (forward-line 1)))

(defvar-local codex-ide-session-list-detail-function nil
  "Command that shows the details of the row at point, or nil.
Lists with details set it; \\[codex-ide-session-list-show-or-scroll-up]
calls it.")

(defvar-local codex-ide-session-list--detail-source nil
  "In a details buffer, (LIST-BUFFER . ROW-ID) of the row it shows.")

(defun codex-ide-session-list--shown-window ()
  "Return the window that shows the details of the row at point, or nil."
  (let ((source (cons (current-buffer) (tabulated-list-get-id))))
    (seq-find (lambda (window)
                (equal (buffer-local-value 'codex-ide-session-list--detail-source
                                           (window-buffer window))
                       source))
              (window-list nil 'no-minibuffer))))

(defun codex-ide-session-list--show-or-scroll (scroll)
  "Show the details of the row at point, or SCROLL them when shown.
Point stays in the list, as with \\`SPC' in the session log."
  (if-let* ((window (codex-ide-session-list--shown-window)))
      (with-selected-window window
        (funcall scroll))
    (unless codex-ide-session-list-detail-function
      (user-error "This list has no details to show"))
    (let ((source (cons (current-buffer) (tabulated-list-get-id))))
      (unless (cdr source)
        (user-error "Nothing at point"))
      (save-selected-window
        (call-interactively codex-ide-session-list-detail-function)
        ;; The details command selects the window it shows them in.
        (with-current-buffer (window-buffer (selected-window))
          (setq-local codex-ide-session-list--detail-source source))))))

(defun codex-ide-session-list--follow ()
  "Show the row at point in a visible details window of this list.
Do nothing when no window shows details from this list, or when it already
shows this row."
  (when (and (tabulated-list-get-id)
             (seq-some (lambda (window)
                         (eq (car-safe (buffer-local-value
                                        'codex-ide-session-list--detail-source
                                        (window-buffer window)))
                             (current-buffer)))
                       (window-list nil 'no-minibuffer))
             (not (codex-ide-session-list--shown-window)))
    (codex-ide-session-list--show-or-scroll #'ignore)))

(defun codex-ide-session-list-next (&optional n)
  "Move to the Nth next row, updating the details window when visible.
As \\`n' does in the session log and in Magit's log."
  (interactive "p")
  (line-move (or n 1))
  (codex-ide-session-list--follow))

(defun codex-ide-session-list-previous (&optional n)
  "Move to the Nth previous row, updating the details window when visible."
  (interactive "p")
  (line-move (- (or n 1)))
  (codex-ide-session-list--follow))

(defun codex-ide-session-list-show-or-scroll-up ()
  "Show the details of the row at point in another window.
When they are already shown, scroll them up instead, as \\`SPC' does in
the session log and in Magit."
  (interactive)
  (codex-ide-session-list--show-or-scroll #'scroll-up-command))

(defun codex-ide-session-list-show-or-scroll-down ()
  "Scroll the details of the row at point down, showing them if needed."
  (interactive)
  (codex-ide-session-list--show-or-scroll #'scroll-down-command))

;;; Filters shared by the lists

(defvar codex-ide-session-list-filter-map
  (make-sparse-keymap)
  "Filter keys every filterable list shares, as `/' in `package-menu-mode'.
A list's own `/' map inherits from this one and adds its columns.")

(define-key codex-ide-session-list-filter-map (kbd "m")
            #'codex-ide-session-list-filter-marked)
(define-key codex-ide-session-list-filter-map (kbd "/")
            #'codex-ide-session-list-clear-filters)

(defun codex-ide-session-list-shown-p (entry)
  "Return non-nil when every active filter shows ENTRY."
  (seq-every-p (lambda (filter) (funcall (plist-get filter :predicate) entry))
               codex-ide-session-list-filters))

(defun codex-ide-session-list-mode-line-filters ()
  "Return the active filters for the mode line, as ibuffer shows its own."
  (when codex-ide-session-list-filters
    (propertize
     (format " [%s]"
             (mapconcat (lambda (filter)
                          (format "%s:%s"
                                  (plist-get filter :label)
                                  (plist-get filter :value)))
                        codex-ide-session-list-filters
                        " "))
     'face 'warning
     'help-echo "Filtered list; / / shows every row")))

(defun codex-ide-session-list--row-marks ()
  "Return the marks of the shown rows, as (ROW-ID . CHARACTER) pairs."
  (let (marks)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((id (tabulated-list-get-id))
                    (mark (char-after (line-beginning-position)))
                    ((not (eq mark ?\s))))
          (push (cons id mark) marks))
        (forward-line 1)))
    (nreverse marks)))

(defun codex-ide-session-list-capture-marks ()
  "Return every mark of the list, on shown rows and on rows filters hide.
Pass the result to `codex-ide-session-list-restore-marks' after reprinting."
  (append (codex-ide-session-list--row-marks)
          codex-ide-session-list--hidden-marks))

(defun codex-ide-session-list-restore-marks (marks)
  "Put MARKS back on the rows shown, and keep the rest for later.
MARKS are (ROW-ID . CHARACTER) pairs, as from
`codex-ide-session-list-capture-marks'.  Marks of rows that filters hide
are kept until a filter change shows the rows; marks of rows that no
longer exist are dropped."
  (let ((pending (copy-sequence marks)))
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((id (tabulated-list-get-id))
                    (mark (assoc id pending)))
          (tabulated-list-put-tag (char-to-string (cdr mark)))
          (setq pending (delq mark pending)))
        (forward-line 1)))
    (setq codex-ide-session-list--hidden-marks
          (seq-filter (lambda (mark)
                        (assoc (car mark) codex-ide-session-list--all-entries))
                      pending))))

(defun codex-ide-session-list-forget-hidden-marks ()
  "Drop the marks of rows that filters hide, and return how many there were."
  (prog1 (length codex-ide-session-list--hidden-marks)
    (setq codex-ide-session-list--hidden-marks nil)))

(defun codex-ide-session-list--refilter ()
  "Show the last fetched entries that the current filters allow."
  (let ((marks (codex-ide-session-list-capture-marks)))
    (let ((codex-ide-session-list--reuse-entries t))
      (tabulated-list-print t))
    (codex-ide-session-list-restore-marks marks))
  (force-mode-line-update)
  (message "Showing %d of %d rows"
           (seq-count #'codex-ide-session-list-shown-p
                      codex-ide-session-list--all-entries)
           (length codex-ide-session-list--all-entries)))

(defun codex-ide-session-list-set-filter (filter)
  "Replace the list's active filter with FILTER.
FILTER is a plist as described in `codex-ide-session-list-filters'."
  (setq codex-ide-session-list-filters (list filter))
  (codex-ide-session-list--refilter))

(define-obsolete-function-alias 'codex-ide-session-list-add-filter
  #'codex-ide-session-list-set-filter "2026-12-08")

(defun codex-ide-session-list--column-index (column)
  "Return the index of the column named COLUMN in `tabulated-list-format'."
  (or (seq-position tabulated-list-format column
                    (lambda (format name) (equal (car format) name)))
      (error "No column named %s" column)))

(defun codex-ide-session-list--cell-text (entry index)
  "Return the text ENTRY shows in the column at INDEX."
  (let ((cell (aref (cadr entry) index)))
    (or (if (consp cell) (car cell) cell) "")))

(defun codex-ide-session-list--column-filter-choices (index)
  "Return distinct non-empty values from column INDEX of all fetched rows."
  (sort
   (delete-dups
    (delq nil
          (mapcar
           (lambda (entry)
             (let ((text (substring-no-properties
                          (codex-ide-session-list--cell-text entry index))))
               (unless (string-empty-p text) text)))
           codex-ide-session-list--all-entries)))
   #'string<))

(defun codex-ide-session-list--validate-regexp (regexp)
  "Return REGEXP, or signal `user-error' when it is invalid."
  (condition-case error-data
      (progn (string-match-p regexp "") regexp)
    (invalid-regexp
     (user-error "%s" (error-message-string error-data)))))

(defun codex-ide-session-list-filter-by-column (column &optional complete)
  "Read a value and show only rows whose COLUMN matches it.
COLUMN is a column name of `tabulated-list-format'.  Matching ignores case
and sees a cell's full text, not the truncated text the list displays.

With COMPLETE non-nil, offer all fetched values in COLUMN as completion
candidates.  Choosing one matches it exactly; any other input is a regexp."
  (let* ((index (codex-ide-session-list--column-index column))
         (choices (and complete
                       (codex-ide-session-list--column-filter-choices index)))
         (value (if complete
                    (completing-read
                     (format "Filter by %s (choose or regexp): " column)
                     choices nil nil nil 'regexp-history)
                  (read-regexp (format "Filter by %s regexp: " column))))
         (exact (and complete (member value choices))))
    (unless exact
      (codex-ide-session-list--validate-regexp value))
    (codex-ide-session-list-set-filter
     (list :label (downcase column)
           :value value
           :predicate
           (lambda (entry)
             (let ((text (codex-ide-session-list--cell-text entry index)))
               (if exact
                   (string= value text)
                 (let ((case-fold-search t))
                   (string-match-p value text)))))))))

(defun codex-ide-session-list-filter-marked ()
  "Show only the marked rows."
  (interactive)
  (let ((ids (mapcar #'car (codex-ide-session-list--row-marks))))
    (unless ids
      (user-error "No marked rows"))
    (codex-ide-session-list-set-filter
     (list :label "marked"
           :value (number-to-string (length ids))
           :predicate (lambda (entry) (member (car entry) ids))))))

(defun codex-ide-session-list-clear-filters ()
  "Show every row again."
  (interactive)
  (setq codex-ide-session-list-filters nil)
  (codex-ide-session-list--refilter))

;;; Command menu

(define-key codex-ide-session-list-mode-map (kbd "?") #'codex-ide-help)

(codex-ide-help-define
 'codex-ide-session-list-mode
 '(("Open"
    (codex-ide-session-list-display-session-at-point "open")
    (codex-ide-session-list-display-session-at-point-other-window
     "open in other window"))
   ("Move"
    (codex-ide-session-list-next "next row")
    (codex-ide-session-list-previous "previous row"))
   ("Table"
    (tabulated-list-sort "sort by column")
    (tabulated-list-widen-current-column "widen column")
    (tabulated-list-narrow-current-column "narrow column"))))

(provide 'codex-ide-session-list)

;;; codex-ide-session-list.el ends here
