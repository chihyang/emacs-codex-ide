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
  (codex-ide-disable-line-numbers))

(defun codex-ide-session-list-cell (text face)
  "Return TEXT propertized with FACE for a tabulated list cell."
  (propertize (or text "") 'face face))

(defun codex-ide-session-list--tabulated-entries ()
  "Return tabulated list entries for the current buffer."
  (unless (functionp codex-ide-session-list--entries-function)
    (error "No Codex session list entries function configured"))
  (funcall codex-ide-session-list--entries-function))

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
