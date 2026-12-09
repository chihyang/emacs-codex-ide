;;; codex-ide-renderer-core.el --- Shared view primitives for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; The bottom layer of the renderer: helpers every view module uses.
;; Undo and read-only handling for rendered regions, the link and action
;; button keymaps and button navigation, file links (parsing markdown link
;; targets and visiting them), and small markdown text helpers shared by
;; the table and markdown passes.
;;
;; It depends on no other codex-ide file.

;;; Code:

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
  "Keymap used for markdown file links.")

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
    display
    face
    follow-link
    help-echo
    keymap
    mouse-face)
  "Properties that should not stick to text inserted after file links.")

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

(defun codex-ide-renderer-open-file-link (&optional _button)
  "Open the file link described by text properties at point."
  (interactive)
  (codex-ide-renderer--visit-file-link #'find-file))

(defun codex-ide-renderer-open-file-link-other-window (&optional _button)
  "Open the file link described by text properties at point in another window."
  (interactive)
  (codex-ide-renderer--visit-file-link #'find-file-other-window))

(defun codex-ide-renderer--visit-file-link (open-file-fn)
  "Open the file link at point using OPEN-FILE-FN."
  (let ((path (get-text-property (point) 'codex-ide-path))
        (line (get-text-property (point) 'codex-ide-line))
        (column (get-text-property (point) 'codex-ide-column)))
    (unless (and path (file-exists-p path))
      (user-error "File does not exist: %s" (or path "unknown")))
    (funcall open-file-fn path)
    (goto-char (point-min))
    (when line
      (forward-line (1- line)))
    (when column
      (move-to-column (max 0 (1- column))))))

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
