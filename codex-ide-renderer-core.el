;;; codex-ide-renderer-core.el --- Shared view primitives for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; The bottom layer of the renderer: helpers every view module uses.
;; Undo and read-only handling for rendered regions, the link and action
;; button keymaps and button navigation, links (parsing markdown link
;; targets into file or web links, making them buttons, and following
;; them, and `codex-ide-renderer-toggle-url-hiding', which shows or hides
;; their targets), and small markdown text helpers shared by the table and
;; markdown passes.
;;
;; It depends on no other codex-ide file.

;;; Code:

(require 'browse-url)
(require 'button)
(require 'cl-lib)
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
    codex-ide-markdown-link-original
    codex-ide-markdown
    codex-ide-path
    codex-ide-url
    display
    face
    follow-link
    help-echo
    invisible
    keymap
    mouse-face)
  "Properties that should not stick to text inserted after file links.")

;;; URL hiding

(defconst codex-ide-renderer-url-invisibility 'codex-ide-renderer-url
  "The `invisible' value of a rendered link's markup and target.
A link keeps its markdown source, `[label](target)'; everything but the
label carries this value, so `codex-ide-renderer-hide-urls' shows or
hides it through the buffer's invisibility spec.")

(defcustom codex-ide-renderer-hide-urls t
  "Whether links in rendered replies show only their labels.
A link keeps its markdown source, `[label](target)', in the buffer.
When non-nil, only the label shows, and following it opens the target;
when nil, the whole source shows, and the target is a link too.
Copying always copies the source.  `codex-ide-renderer-toggle-url-hiding'
changes it in one buffer, like `markdown-toggle-url-hiding'."
  :type 'boolean
  :group 'codex-ide)

(defun codex-ide-renderer-toggle-url-hiding (&optional arg)
  "Toggle whether links in this buffer hide their targets.
With a prefix ARG, hide them when ARG is positive, else show them.  Sets
`codex-ide-renderer-hide-urls' for this buffer only."
  (interactive (list (or current-prefix-arg 'toggle)))
  (setq-local codex-ide-renderer-hide-urls
              (if (eq arg 'toggle)
                  (not codex-ide-renderer-hide-urls)
                (> (prefix-numeric-value arg) 0)))
  (codex-ide-renderer--apply-url-hiding)
  (force-window-update (current-buffer))
  (when (called-interactively-p 'interactive)
    (message "Link targets %s"
             (if codex-ide-renderer-hide-urls "hidden" "shown"))))

(defun codex-ide-renderer--apply-url-hiding ()
  "Make the invisibility spec match `codex-ide-renderer-hide-urls'."
  (if codex-ide-renderer-hide-urls
      (unless (or (eq buffer-invisibility-spec t)
                  (memq codex-ide-renderer-url-invisibility
                        buffer-invisibility-spec))
        (add-to-invisibility-spec codex-ide-renderer-url-invisibility))
    (remove-from-invisibility-spec codex-ide-renderer-url-invisibility)))

(defun codex-ide-renderer--map-invisible (start end function)
  "Replace each `invisible' value from START to END by FUNCTION's result."
  (let ((pos start))
    (while (< pos end)
      (let* ((next (next-single-property-change pos 'invisible nil end))
             (value (get-text-property pos 'invisible))
             (updated (funcall function value)))
        (unless (equal value updated)
          (put-text-property pos next 'invisible updated))
        (setq pos next)))))

(defun codex-ide-renderer--hide-as-url (start end)
  "Make the text from START to END hidden by URL hiding.
Keep any other reason it is invisible."
  (codex-ide-renderer--map-invisible
   start end
   (lambda (value)
     (cond
      ((null value) codex-ide-renderer-url-invisibility)
      ((eq value codex-ide-renderer-url-invisibility) value)
      ((and (listp value) (memq codex-ide-renderer-url-invisibility value))
       value)
      ((listp value) (cons codex-ide-renderer-url-invisibility value))
      (t (list codex-ide-renderer-url-invisibility value))))))

(defun codex-ide-renderer--unhide-url (start end)
  "Undo `codex-ide-renderer--hide-as-url' from START to END."
  (codex-ide-renderer--map-invisible
   start end
   (lambda (value)
     (cond
      ((eq value codex-ide-renderer-url-invisibility) nil)
      ((and (listp value) (memq codex-ide-renderer-url-invisibility value))
       (let ((rest (remq codex-ide-renderer-url-invisibility value)))
         (if (cdr rest) rest (car rest))))
      (t value)))))

(defun codex-ide-renderer-render-link-source (start end label target)
  "Render the markdown link from START to END, keeping its source.
LABEL and TARGET are cons cells of their start and end.  The label
shows as the link; the brackets, parentheses, any backticks around the
label, and the target are hidden while `codex-ide-renderer-hide-urls'.
Return non-nil when the target is followable, otherwise change nothing."
  (let* ((target-text (buffer-substring-no-properties (car target) (cdr target)))
         (link (codex-ide-renderer-link-properties target-text)))
    (when link
      (let* ((code (string-match-p
                    "\\``[^`\n]+`\\'"
                    (buffer-substring-no-properties (car label) (cdr label))))
             (label-start (if code (1+ (car label)) (car label)))
             (label-end (if code (1- (cdr label)) (cdr label))))
        (codex-ide-renderer-make-link-button
         start end target-text link
         'codex-ide-markdown t
         'rear-nonsticky codex-ide-renderer--file-link-nonsticky-properties)
        (dolist (markup (list (cons start label-start)
                              (cons label-end (car target))
                              (cons (cdr target) end)))
          (put-text-property (car markup) (cdr markup) 'face 'shadow))
        (codex-ide-renderer--hide-as-url start label-start)
        (codex-ide-renderer--hide-as-url label-end end)
        (codex-ide-renderer--apply-url-hiding)
        t))))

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
