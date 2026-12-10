;;; codex-ide-renderer-core.el --- Shared view primitives for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; The bottom layer of the renderer: helpers every view module uses.
;; Undo and read-only handling for rendered regions, the link and action
;; button keymaps and button navigation, links (parsing markdown link
;; targets into file or web links, making them buttons, and following
;; them, and `codex-ide-renderer-toggle-url-hiding', which shows their
;; targets in full or as one character), and small markdown text helpers shared by the table and
;; markdown passes.
;;
;; It depends on no other codex-ide file.

;;; Code:

(require 'browse-url)
(require 'button)
(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'url-util)

(defmacro codex-ide-renderer--without-undo-recording (&rest body)
  "Run BODY without recording undo entries in the current buffer."
  (declare (indent 0) (debug t))
  `(let ((buffer-undo-list t))
     ,@body))

(defvar codex-ide-renderer-link-keymap
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map button-map)
    map)
  "Keymap used for markdown file and web links.")

(defvar codex-ide-renderer-action-button-keymap
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map button-map)
    (define-key map (kbd "TAB") #'codex-ide-renderer-button-nav-forward)
    (define-key map (kbd "<backtab>") #'codex-ide-renderer-button-nav-backward)
    map)
  "Base keymap used for Codex-owned action buttons.")

(defconst codex-ide-renderer--file-link-nonsticky-properties
  '(action
    button
    category
    codex-ide-column
    codex-ide-line
    codex-ide-link-address
    codex-ide-link-source
    codex-ide-markdown-link-original
    codex-ide-markdown
    codex-ide-path
    codex-ide-url
    display
    face
    follow-link
    codex-ide-link-target
    help-echo
    keymap
    mouse-face)
  "Properties that should not stick to text inserted after file links.")

;;; URL hiding

(defcustom codex-ide-renderer-hide-urls t
  "Whether links in rendered replies show their targets as one character.
A link keeps its markdown source, `[label](target)', in the buffer.
When non-nil, the target shows as `codex-ide-renderer-url-character',
as with `markdown-hide-urls', so a link reads `[label](∞)'; when nil,
the whole target shows.  Either way, following the link opens its
target and copying it gives its source.
`codex-ide-renderer-toggle-url-hiding' changes this in one buffer, like
`markdown-toggle-url-hiding'."
  :type 'boolean
  :group 'codex-ide)

(defcustom codex-ide-renderer-url-character "∞"
  "The text a hidden link target shows as, if the frame can display it.
Otherwise hidden targets show as \"...\"."
  :type 'string
  :group 'codex-ide)

(defun codex-ide-renderer-toggle-url-hiding (&optional arg)
  "Toggle whether links in this buffer show their targets in full.
With a prefix ARG, hide targets when ARG is positive, else show them.
Sets `codex-ide-renderer-hide-urls' for this buffer only."
  (interactive (list (or current-prefix-arg 'toggle)))
  (setq-local codex-ide-renderer-hide-urls
              (if (eq arg 'toggle)
                  (not codex-ide-renderer-hide-urls)
                (> (prefix-numeric-value arg) 0)))
  ;; Hidden targets are a conditional display spec, so redisplay is all
  ;; they need.  Links in tables show their labels only, so tables keep
  ;; their layout.
  (force-window-update (current-buffer))
  (when (called-interactively-p 'interactive)
    (message "Link targets %s"
             (if codex-ide-renderer-hide-urls "hidden" "shown"))))

(defun codex-ide-renderer-hidden-url-string ()
  "Return the text a hidden link target displays as."
  (let ((character codex-ide-renderer-url-character))
    (if (and (stringp character)
             (not (string-empty-p character))
             (seq-every-p #'char-displayable-p character))
        character
      "...")))

(defun codex-ide-renderer--hidden-url-display ()
  "Return the display spec that shows a target as one character when hidden."
  `(when codex-ide-renderer-hide-urls
     . ,(codex-ide-renderer-hidden-url-string)))

(defun codex-ide-renderer-link-source-string (string)
  "Return copied STRING with its links as their markdown source.
A link kept as source loses its hidden-target display, so it never
pastes as `[label](∞)'; a link shown as its label alone (see
`codex-ide-renderer-link-label-string') is replaced by its source when
STRING has the whole label."
  (let ((pos 0)
        (length (length string)))
    (while (< pos length)
      (let ((next (next-single-property-change
                   pos 'codex-ide-link-target string length)))
        (when (get-text-property pos 'codex-ide-link-target string)
          (remove-text-properties pos next '(display nil) string))
        (setq pos next))))
  (let ((pos 0)
        (length (length string))
        (parts nil))
    (while (< pos length)
      (let* ((next (next-single-property-change
                    pos 'codex-ide-link-source string length))
             (source (get-text-property pos 'codex-ide-link-source string))
             (text (substring string pos next)))
        (push (if (and source (equal (substring-no-properties text) (car source)))
                  (cdr source)
                text)
              parts)
        (setq pos next)))
    (apply #'concat (nreverse parts))))

(defun codex-ide-renderer-render-link-source (start end label target)
  "Render the markdown link from START to END, keeping its source.
LABEL and TARGET are cons cells of their start and end.  The whole link
follows the target; its brackets and parentheses are dimmed, and while
`codex-ide-renderer-hide-urls' the target shows as one character.
Return non-nil when the target is followable, otherwise change nothing."
  (let* ((target-text (buffer-substring-no-properties (car target) (cdr target)))
         (link (codex-ide-renderer-link-properties target-text)))
    (when link
      (codex-ide-renderer-make-link-button
       start end target-text link
       'codex-ide-markdown t
       'rear-nonsticky codex-ide-renderer--file-link-nonsticky-properties)
      (dolist (markup (list (cons start (car label))
                            (cons (cdr label) (car target))
                            (cons (cdr target) end)))
        (put-text-property (car markup) (cdr markup) 'face 'shadow))
      (add-text-properties
       (car target) (cdr target)
       (list 'display (codex-ide-renderer--hidden-url-display)
             'codex-ide-link-target t))
      t)))

(defun codex-ide-renderer-link-label-string (label target)
  "Return markdown link LABEL and TARGET as a link showing LABEL only.
For views that lay out text by its width, such as table cells: the
link's width never changes, as a target that can be shown would.  The
target shows in the echo area, `w' copies it, and copying the whole
label gives the link's source (see `codex-ide-renderer-link-source-string').
Nil when TARGET is not followable."
  (when-let* ((link (codex-ide-renderer-link-properties target)))
    (let ((shown (codex-ide-renderer--normalize-markdown-link-label label)))
      (with-temp-buffer
        (insert shown)
        (codex-ide-renderer-make-link-button
         (point-min) (point-max) target link
         'codex-ide-markdown t
         'codex-ide-link-source (cons shown (format "[%s](%s)" label target))
         'rear-nonsticky codex-ide-renderer--file-link-nonsticky-properties)
        (buffer-string)))))

(defun codex-ide-renderer-copy-link-target ()
  "Copy the target of the link at point, as the reply wrote it."
  (interactive)
  (let ((target (get-text-property (point) 'codex-ide-link-address)))
    (unless target
      (user-error "No link at point"))
    (kill-new target)
    (message "Copied: %s" target)))

(define-key codex-ide-renderer-link-keymap
            (kbd "w")
            #'codex-ide-renderer-copy-link-target)

(define-key codex-ide-renderer-link-keymap
            (kbd "M-<return>")
            #'codex-ide-renderer-open-file-link-other-window)

(define-key codex-ide-renderer-link-keymap
            (kbd "C-M-j")
            #'codex-ide-renderer-open-file-link-other-window)

(define-key codex-ide-renderer-link-keymap
            (kbd "TAB")
            #'codex-ide-renderer-button-nav-forward)

(define-key codex-ide-renderer-link-keymap
            (kbd "<backtab>")
            #'codex-ide-renderer-button-nav-backward)

(defun codex-ide-renderer-button-nav-forward ()
  "Move to the next Codex focal point from a rendered button or link."
  (interactive)
  (if (fboundp 'codex-ide-nav-forward)
      (codex-ide-nav-forward)
    (user-error "No Codex navigation available in this buffer")))

(defun codex-ide-renderer-button-nav-backward ()
  "Move to the previous Codex focal point from a rendered button or link."
  (interactive)
  (if (fboundp 'codex-ide-nav-backward)
      (codex-ide-nav-backward)
    (user-error "No Codex navigation available in this buffer")))

(define-obsolete-function-alias
  'codex-ide-renderer-link-nav-forward
  #'codex-ide-renderer-button-nav-forward
  "2026-05-01")

(define-obsolete-function-alias
  'codex-ide-renderer-link-nav-backward
  #'codex-ide-renderer-button-nav-backward
  "2026-05-01")

(defun codex-ide-renderer-make-region-writable (start end)
  "Make the region from START to END writable."
  (when (< start end)
    (remove-text-properties start end
                            '(read-only t
					rear-nonsticky (read-only)
					front-sticky (read-only)))))

(defun codex-ide-renderer-freeze-region (start end)
  "Make the region from START to END read-only."
  (when (< start end)
    (remove-text-properties start end
                            '(read-only nil
					rear-nonsticky nil
					front-sticky nil))
    (add-text-properties start end '(read-only t
					       rear-nonsticky (read-only)
					       front-sticky (read-only)))))

(defun codex-ide-renderer--fully-read-only-region-p (start end)
  "Return non-nil when every character from START to END is read-only."
  (and (< start end)
       (not (text-property-not-all start end 'read-only t))))

(defun codex-ide-renderer--normalize-file-link-target (target)
  "Return file link TARGET with permissive outer wrappers removed."
  (string-trim
   (replace-regexp-in-string "\\\\/" "/" target t t)
   "[ <]+"
   "[ >]+"))

(defun codex-ide-renderer--decode-file-link-target (target)
  "Return TARGET with percent-encoded path characters decoded."
  (url-unhex-string target))

(defun codex-ide-renderer-parse-file-link-target (target)
  "Parse markdown file TARGET into (PATH LINE COLUMN), or nil."
  (let ((normalized (codex-ide-renderer--normalize-file-link-target target)))
    (cond
     ((string-match "\\`\\(/[^\n]+\\)#L\\([0-9]+\\)\\(?:C\\([0-9]+\\)\\)?\\'" normalized)
      (list (codex-ide-renderer--decode-file-link-target
             (match-string 1 normalized))
            (string-to-number (match-string 2 normalized))
            (when-let* ((column (match-string 3 normalized)))
              (string-to-number column))))
     ((string-match "\\`\\(/[^\n]+\\):\\([0-9]+\\)\\(?::\\([0-9]+\\)\\)?\\'" normalized)
      (list (codex-ide-renderer--decode-file-link-target
             (match-string 1 normalized))
            (string-to-number (match-string 2 normalized))
            (when-let* ((column (match-string 3 normalized)))
              (string-to-number column))))
     ((string-prefix-p "/" normalized)
      (list (codex-ide-renderer--decode-file-link-target normalized) nil nil))
     (t nil))))

(defconst codex-ide-renderer-link-target-regexp
  "\\(?:[^()\n]\\|([^()\n]*)\\)+"
  "Regexp matching a markdown link target, without its parentheses.
As in CommonMark, the target may hold balanced parentheses (one level
here), so a link to a page like `Lisp_(language)' is not cut short.")

(defun codex-ide-renderer-parse-web-link-target (target)
  "Return markdown link TARGET as a URL to browse, or nil.
Only targets with a web or mail scheme count."
  (let ((normalized (codex-ide-renderer--normalize-file-link-target target)))
    (when (string-match-p "\\`\\(?:https?://\\|ftp://\\|mailto:\\)[^ \t\n]+\\'"
                          normalized)
      normalized)))

(defun codex-ide-renderer-link-properties (target)
  "Return button properties that follow markdown link TARGET, or nil.
TARGET is a file link (see `codex-ide-renderer-parse-file-link-target')
or a web link (see `codex-ide-renderer-parse-web-link-target'); nil means
it is neither, so the link is not followable."
  (if-let* ((parsed (codex-ide-renderer-parse-file-link-target target)))
      (list 'action #'codex-ide-renderer-open-file-link
            'codex-ide-path (nth 0 parsed)
            'codex-ide-line (nth 1 parsed)
            'codex-ide-column (nth 2 parsed))
    (when-let* ((url (codex-ide-renderer-parse-web-link-target target)))
      (list 'action #'codex-ide-renderer-open-file-link
            'codex-ide-url url))))

(defun codex-ide-renderer-make-link-button (start end target link &rest properties)
  "Make the text from START to END a button following TARGET.
LINK is TARGET's properties from `codex-ide-renderer-link-properties'.
PROPERTIES are added to the button's text."
  (apply #'make-text-button
         start end
         'follow-link t
         'keymap codex-ide-renderer-link-keymap
         'help-echo target
         'codex-ide-link-address target
         'face 'link
         (append link properties)))

(defun codex-ide-renderer-open-file-link (&optional button)
  "Follow the link at BUTTON, or at point.
Visit a file link's file, or browse a web link."
  (interactive)
  (codex-ide-renderer--visit-link button #'find-file))

(defun codex-ide-renderer-open-file-link-other-window (&optional button)
  "Follow the link at BUTTON, or at point, in another window.
Visit a file link's file in another window, or browse a web link."
  (interactive)
  (codex-ide-renderer--visit-link button #'find-file-other-window))

(defun codex-ide-renderer--visit-link (button open-file-fn)
  "Follow the link at BUTTON, or at point, using OPEN-FILE-FN for files.
A mouse click passes the clicked button, which need not be at point."
  (let* ((pos (if (or (integerp button) (markerp button)) button (point)))
         (url (get-text-property pos 'codex-ide-url))
         (path (get-text-property pos 'codex-ide-path))
         (line (get-text-property pos 'codex-ide-line))
         (column (get-text-property pos 'codex-ide-column)))
    (if url
        (browse-url url)
      (unless (and path (file-exists-p path))
        (user-error "File does not exist: %s" (or path "unknown")))
      (funcall open-file-fn path)
      (goto-char (point-min))
      (when line
        (forward-line (1- line)))
      (when column
        (move-to-column (max 0 (1- column)))))))

(defun codex-ide-renderer--normalize-markdown-link-label (label)
  "Return LABEL with markdown code delimiters stripped when present."
  (save-match-data
    (if (string-match "\\``\\([^`\n]+\\)`\\'" label)
        (match-string 1 label)
      label)))

(defun codex-ide-renderer--markdown-line-region-end (&optional limit)
  "Return the current line end position, including a trailing newline when present."
  (let* ((line-end (line-end-position))
         (newline-end (if (< line-end (point-max))
                          (1+ line-end)
                        line-end)))
    (min (or limit newline-end) newline-end)))

(defun codex-ide-renderer--markdown-inline-word-char-p (char)
  "Return non-nil when CHAR is a word-like markdown delimiter neighbor."
  (and char
       (string-match-p "[[:alnum:]_]" (char-to-string char))))

(defun codex-ide-renderer--markdown-inline-underscore-boundary-p (text start end)
  "Return non-nil when underscores at START and END in TEXT are markdown delimiters."
  (and (not (codex-ide-renderer--markdown-inline-word-char-p
             (and (> start 0) (aref text (1- start)))))
       (not (codex-ide-renderer--markdown-inline-word-char-p
             (and (< end (length text)) (aref text end))))))

(provide 'codex-ide-renderer-core)

;;; codex-ide-renderer-core.el ends here
