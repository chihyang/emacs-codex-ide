;;; codex-ide-renderer-markdown.el --- Markdown rendering pipeline for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; Renders the markdown of a reply in place.  The passes run in order:
;; fenced code blocks, tables, file links, inline code, math (marked, not
;; drawn; see `codex-ide-renderer-math'), then emphasis.  Passes coordinate
;; through the `codex-ide-markdown' text property: a later pass skips
;; text an earlier one rendered.  Rendering a region again first clears
;; it, restoring any source a pass replaced.
;;
;; While a reply streams, completed lines are rendered as they arrive,
;; the current line only for closed inline code and file links, and
;; fenced code, tables and display math are held back until they close;
;; a trailing half-written span is hidden briefly so raw markup does not
;; flash.
;;
;; It depends on `codex-ide-renderer-core', `codex-ide-renderer-code',
;; `codex-ide-renderer-table' and `codex-ide-renderer-math'.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'codex-ide-renderer-core)
(require 'codex-ide-renderer-code)
(require 'codex-ide-renderer-table)
(require 'codex-ide-renderer-math)

(defconst codex-ide-renderer-markdown--streaming-deferred-invisibility
  'codex-ide-renderer-markdown-deferred
  "Invisible property value for delayed streaming markdown tails.")

(defvar-local codex-ide-renderer-markdown--streaming-defer-timer nil
  "Timer used to reveal delayed streaming markdown tails.")

(defvar codex-ide-renderer-markdown-streaming-deferred-reveal-function nil
  "Optional function that reveals delayed streaming markdown in a buffer.

When non-nil, the function is called with one live BUFFER argument and should
return non-nil when it handled the reveal.  Transcript controllers use this to
route timer-triggered buffer mutations through their own transaction layer
without making the renderer depend on transcript state.")

(define-obsolete-variable-alias 'codex-ide-renderer-render-markdown-during-streaming
  'codex-ide-renderer-markdown-render-during-streaming "2026-12-09")

(defcustom codex-ide-renderer-markdown-render-during-streaming t
  "Whether to apply incremental markdown rendering while text streams."
  :type 'boolean
  :group 'codex-ide)

(defcustom codex-ide-renderer-markdown-render-max-chars 30000
  "Maximum markdown span size to render with rich markdown."
  :type '(choice (const :tag "No limit" nil)
                 (integer :tag "Maximum characters"))
  :group 'codex-ide)

(defcustom codex-ide-renderer-markdown-streaming-defer-delay 3.0
  "Seconds to hide trailing incomplete inline markdown while streaming.
When nil or zero, trailing incomplete inline markdown is displayed
immediately."
  :type '(choice (const :tag "Disabled" nil)
                 (number :tag "Seconds"))
  :group 'codex-ide)

(defun codex-ide-renderer-markdown--clear-properties (start end)
  "Clear Codex markdown rendering properties between START and END."
  (codex-ide-renderer-markdown--clear-streaming-deferred start end)
  (let ((end-marker (copy-marker end t)))
    (save-excursion
      (goto-char start)
      (while (< (point) (marker-position end-marker))
        (let* ((pos (point))
               (next (min
                      (or (next-single-property-change
                           pos 'codex-ide-markdown nil (marker-position end-marker))
                          (marker-position end-marker))
                      (or (next-single-property-change
                           pos 'codex-ide-markdown-code-fontified nil
                           (marker-position end-marker))
                          (marker-position end-marker))
                      (or (next-single-property-change
                           pos 'codex-ide-markdown-math nil
                           (marker-position end-marker))
                          (marker-position end-marker)))))
          (cond
           ((and (get-text-property pos 'codex-ide-markdown)
                 (get-text-property pos 'codex-ide-markdown-table-original))
            (let ((original (get-text-property
                             pos
                             'codex-ide-markdown-table-original)))
              (delete-region pos next)
              (goto-char pos)
              (insert original)))
           ((and (get-text-property pos 'codex-ide-markdown)
                 (get-text-property pos 'codex-ide-markdown-link-original))
            (let ((original (get-text-property
                             pos
                             'codex-ide-markdown-link-original)))
              (delete-region pos next)
              (goto-char pos)
              (insert original)))
           ((and (get-text-property pos 'codex-ide-markdown)
                 (get-text-property pos 'codex-ide-markdown-code-fontified))
            (remove-text-properties
             pos next
             '(mouse-face nil
			  help-echo nil
			  keymap nil
			  category nil
			  button nil
			  action nil
			  follow-link nil
			  display nil
			  codex-ide-path nil
			  codex-ide-line nil
			  codex-ide-column nil
			  codex-ide-url nil
			  codex-ide-link-address nil
			  codex-ide-link-source nil
			  codex-ide-markdown-link-original nil
			  codex-ide-markdown-table-original nil
			  codex-ide-markdown-table-render-width nil
			  codex-ide-markdown-code-content nil
			  codex-ide-markdown nil))
            (goto-char next))
           ((get-text-property pos 'codex-ide-markdown-math)
            ;; Math keeps its text and adds no face; clear only the marks
            ;; and whatever drew the formula.
            (codex-ide-renderer-math-clear pos next)
            (goto-char next))
           ((get-text-property pos 'codex-ide-markdown)
            (remove-text-properties
             pos next
             '(font-lock-face nil
			      face nil
			      mouse-face nil
			      help-echo nil
			      keymap nil
			      category nil
			      button nil
			      action nil
			      follow-link nil
			      display nil
			      codex-ide-path nil
			      codex-ide-line nil
			      codex-ide-column nil
			      codex-ide-url nil
			      codex-ide-link-target nil
			      codex-ide-link-address nil
			      codex-ide-link-source nil
			      codex-ide-markdown-link-original nil
			      codex-ide-markdown-table-original nil
			      codex-ide-markdown-table-render-width nil
			      codex-ide-markdown-code-content nil
			      codex-ide-markdown-code-fontified nil
			      codex-ide-markdown nil))
            (goto-char next))
           (t
            (goto-char next))))))
    (set-marker end-marker nil)))

(defun codex-ide-renderer-markdown--clear-streaming-deferred (start end)
  "Reveal delayed streaming markdown between START and END."
  (let ((bounded-start (min (max start (point-min)) (point-max)))
        (bounded-end (min (max end (point-min)) (point-max))))
    (when (< bounded-start bounded-end)
      (let ((pos bounded-start))
        (while (< pos bounded-end)
          (let ((next
                 (min
                  (or (next-single-property-change
                       pos
                       'invisible
                       nil
                       bounded-end)
                      bounded-end)
                  (or (next-single-property-change
                       pos
                       'codex-ide-markdown-deferred
                       nil
                       bounded-end)
                      bounded-end))))
            (when (or (eq (get-text-property pos 'invisible)
                          codex-ide-renderer-markdown--streaming-deferred-invisibility)
                      (get-text-property pos 'codex-ide-markdown-deferred))
              (remove-text-properties
               pos next
               '(invisible nil
			   isearch-open-invisible nil
			   codex-ide-markdown-deferred nil)))
            (setq pos next)))))))

(defun codex-ide-renderer-markdown-clear-streaming-deferred (start end)
  "Reveal delayed streaming markdown between START and END."
  (codex-ide-renderer--without-undo-recording
   (let ((inhibit-read-only t))
     (codex-ide-renderer-markdown--clear-streaming-deferred start end))))

(defun codex-ide-renderer-markdown--reveal-streaming-deferred (buffer)
  "Reveal delayed streaming markdown in BUFFER."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq codex-ide-renderer-markdown--streaming-defer-timer nil))
    (unless (and (functionp codex-ide-renderer-markdown-streaming-deferred-reveal-function)
                 (funcall codex-ide-renderer-markdown-streaming-deferred-reveal-function
                          buffer))
      (with-current-buffer buffer
        (codex-ide-renderer--without-undo-recording
         (let ((inhibit-read-only t))
           (codex-ide-renderer-markdown--clear-streaming-deferred
            (point-min)
            (point-max))))))))

(defun codex-ide-renderer-markdown--cancel-streaming-defer-timer ()
  "Cancel any pending streaming markdown reveal timer."
  (when (timerp codex-ide-renderer-markdown--streaming-defer-timer)
    (cancel-timer codex-ide-renderer-markdown--streaming-defer-timer))
  (setq codex-ide-renderer-markdown--streaming-defer-timer nil))

(defun codex-ide-renderer-markdown-reveal-streaming-deferred (start end)
  "Cancel pending deferred markdown reveal and reveal START to END."
  (codex-ide-renderer-markdown--cancel-streaming-defer-timer)
  (codex-ide-renderer--without-undo-recording
   (let ((inhibit-read-only t))
     (codex-ide-renderer-markdown--clear-streaming-deferred start end))))

(defun codex-ide-renderer-markdown--last-unmatched-single-backtick (text)
  "Return the last unmatched single-backtick position in TEXT, or nil.
Runs of three or more backticks are fenced-code delimiters and are
intentionally ignored."
  (let ((pos 0)
        (open nil))
    (while (string-match "`+" text pos)
      (let ((run-start (match-beginning 0))
            (run-end (match-end 0)))
        (when (= (- run-end run-start) 1)
          (setq open (if open nil run-start)))
        (setq pos run-end)))
    open))

(defun codex-ide-renderer-markdown--incomplete-link-start (text)
  "Return the last incomplete markdown link start in TEXT, or nil."
  (let ((pos 0)
        start)
    (while (string-match
            "\\[[^]\n]+\\](\\(?:[^()\n]\\|([^()\n]*)\\)*\\(?:([^()\n]*\\)?\\'"
            text pos)
      (setq start (match-beginning 0)
            pos (1+ (match-beginning 0))))
    start))

(defun codex-ide-renderer-markdown--streaming-line-in-open-fence-p (start line-start)
  "Return non-nil when LINE-START is inside an unclosed fence from START."
  (let ((open nil))
    (save-excursion
      (goto-char start)
      (while (re-search-forward "^[ \t]*```[^`\n]*[ \t]*$" line-start t)
        (setq open (not open))))
    open))

(defun codex-ide-renderer-markdown--streaming-current-line-inline-region (start end)
  "Return current-line inline markdown region between START and END, or nil."
  (when (< start end)
    (save-excursion
      (goto-char end)
      (unless (bolp)
        (let* ((line-start (max start (line-beginning-position)))
               (line (buffer-substring-no-properties line-start end)))
          (unless (or (codex-ide-renderer-markdown--fence-line-p line)
                      (codex-ide-renderer-markdown--streaming-line-in-open-fence-p
                       start
                       line-start))
            (cons line-start end)))))))

(defun codex-ide-renderer-markdown--render-streaming-current-line-inline
    (start end)
  "Render completed inline markdown spans on the current streaming line."
  (when-let* ((region (codex-ide-renderer-markdown--streaming-current-line-inline-region
                       start
                       end)))
    (let ((line-start (car region))
          (line-end-marker (copy-marker (cdr region) t)))
      (save-excursion
        (goto-char line-start)
        (while (re-search-forward
                codex-ide-renderer-markdown--link-pattern
                (min (marker-position line-end-marker) (point-max))
                t)
          (let ((next-marker (copy-marker (match-end 1) t)))
            (unless (get-text-property (match-beginning 1) 'codex-ide-markdown)
              (codex-ide-renderer-markdown-maybe-render-region
               (match-beginning 1)
               (match-end 1)))
            (goto-char
             (min (marker-position line-end-marker)
                  (point-max)
                  (max (point) (marker-position next-marker))))
            (set-marker next-marker nil)))
        (goto-char line-start)
        (while (re-search-forward
                codex-ide-renderer-markdown--inline-code-pattern
                (min (marker-position line-end-marker) (point-max))
                t)
          (unless (get-text-property (match-beginning 0) 'codex-ide-markdown)
            (codex-ide-renderer-markdown-maybe-render-region
             (match-beginning 0)
             (match-end 0)))))
      (set-marker line-end-marker nil))))

(defun codex-ide-renderer-markdown--streaming-deferred-span (start end)
  "Return the trailing incomplete inline markdown span between START and END."
  (when (and codex-ide-renderer-markdown-streaming-defer-delay
             (> codex-ide-renderer-markdown-streaming-defer-delay 0)
             (< start end))
    (when-let* ((region (codex-ide-renderer-markdown--streaming-current-line-inline-region
                         start
                         end)))
      (let* ((line-start (car region))
             (tail (buffer-substring-no-properties line-start end))
             (candidates
              (delq nil
                    (list
                     (codex-ide-renderer-markdown--incomplete-link-start tail)
                     (codex-ide-renderer-markdown--last-unmatched-single-backtick tail)))))
        (when candidates
          (cons (+ line-start (apply #'min candidates)) end))))))

(defun codex-ide-renderer-markdown--streaming-table-context-before-p (start line-start)
  "Return non-nil when LINE-START follows markdown table content."
  (save-excursion
    (goto-char line-start)
    (and (> line-start start)
         (= 0 (forward-line -1))
         (or (get-text-property (line-beginning-position)
                                'codex-ide-markdown-table-original)
             (codex-ide-renderer-table-row-line-p
              (buffer-substring-no-properties
               (line-beginning-position)
               (line-end-position)))
             (codex-ide-renderer-table-separator-line-p
              (buffer-substring-no-properties
               (line-beginning-position)
               (line-end-position)))))))

(defun codex-ide-renderer-markdown--streaming-trailing-table-source-span (start end)
  "Return a trailing raw table source span between START and END, or nil."
  (catch 'span
    (save-excursion
      (goto-char start)
      (while (< (point) end)
        (let* ((line-start (point))
               (line-end (line-end-position))
               (line (buffer-substring-no-properties line-start line-end)))
          (cond
           ((get-text-property line-start 'codex-ide-markdown-table-original)
            (forward-line 1))
           ((codex-ide-renderer-table-potential-header-line-p line)
            (let ((candidate-start line-start))
              (save-excursion
                (forward-line 1)
                (cond
                 ((>= (point) end)
                  (throw 'span (cons candidate-start end)))
                 ((codex-ide-renderer-table-separator-line-p
                   (buffer-substring-no-properties
                    (point)
                    (line-end-position)))
                  (forward-line 1)
                  (let ((table-tail t))
                    (while (and table-tail
                                (< (point) end))
                      (let ((row (buffer-substring-no-properties
                                  (point)
                                  (line-end-position))))
                        (cond
                         ((codex-ide-renderer-table-row-line-p row)
                          (forward-line 1))
                         ((string-match-p "\\`[ \t]*|" row)
                          (goto-char end))
                         (t
                          (setq table-tail nil)))))
                    (when (and table-tail
                               (>= (point) end))
                      (throw 'span (cons candidate-start end)))))))
              (forward-line 1)))
           (t
            (forward-line 1))))))
    nil))

(defun codex-ide-renderer-markdown--streaming-deferred-table-row-span (start end)
  "Return a trailing in-progress table row span between START and END."
  (when (and codex-ide-renderer-markdown-streaming-defer-delay
             (> codex-ide-renderer-markdown-streaming-defer-delay 0)
             (< start end))
    (save-excursion
      (goto-char end)
      (unless (bolp)
        (let* ((line-start (max start (line-beginning-position)))
               (line (buffer-substring-no-properties line-start end)))
          (when (and (string-match-p "\\`[ \t]*|" line)
                     (codex-ide-renderer-markdown--streaming-table-context-before-p
                      start
                      line-start))
            (cons line-start end)))))))

(defun codex-ide-renderer-markdown--defer-streaming-tail (start end)
  "Temporarily hide trailing incomplete streaming markdown."
  (codex-ide-renderer--without-undo-recording
   (let ((inhibit-read-only t)
         (bounded-start (min (max start (point-min)) (point-max)))
         (bounded-end (min (max end (point-min)) (point-max))))
     (codex-ide-renderer-markdown--clear-streaming-deferred
      bounded-start
      bounded-end)
     (if-let* ((span (or (codex-ide-renderer-markdown--streaming-trailing-table-source-span
                          bounded-start
                          bounded-end)
                         (codex-ide-renderer-markdown--streaming-deferred-table-row-span
                          bounded-start
                          bounded-end)
                         (codex-ide-renderer-markdown--streaming-deferred-span
                          bounded-start
                          bounded-end))))
         (progn
           (add-to-invisibility-spec
            codex-ide-renderer-markdown--streaming-deferred-invisibility)
           (add-text-properties
            (car span)
            (cdr span)
            `(invisible ,codex-ide-renderer-markdown--streaming-deferred-invisibility
			codex-ide-markdown-deferred t))
           (codex-ide-renderer-markdown--cancel-streaming-defer-timer)
           (setq codex-ide-renderer-markdown--streaming-defer-timer
                 (run-at-time
                  codex-ide-renderer-markdown-streaming-defer-delay
                  nil
                  #'codex-ide-renderer-markdown--reveal-streaming-deferred
                  (current-buffer))))
       (codex-ide-renderer-markdown--cancel-streaming-defer-timer)))))

(defun codex-ide-renderer-markdown--streaming-open-fence-tail (start end)
  "Return provisional open fenced-code block data between START and END."
  (let (open)
    (save-excursion
      (goto-char start)
      (while (re-search-forward "^[ \t]*```\\([^`\n]*\\)[ \t]*$" end t)
        (let* ((fence-start (match-beginning 0))
               (fence-end (match-end 0))
               (line-end (codex-ide-renderer--markdown-line-region-end end))
               (language (string-trim (or (match-string-no-properties 1) ""))))
          (if open
              (setq open nil)
            (setq open (list fence-start line-end language)))
          (goto-char (max line-end fence-end)))))
    open))

(defun codex-ide-renderer-markdown--render-streaming-open-fence (start end)
  "Render an unclosed fenced code block between START and END."
  (when-let* ((open (codex-ide-renderer-markdown--streaming-open-fence-tail start end)))
    (pcase-let ((`(,fence-start ,code-start ,language) open))
      (codex-ide-renderer--without-undo-recording
       (let ((inhibit-read-only t))
         (codex-ide-renderer-markdown--clear-properties fence-start end)
         (add-text-properties
          fence-start code-start
          '(display ""
		    codex-ide-markdown t))
         (when (< code-start end)
           (add-text-properties
            code-start end
            '(codex-ide-markdown t
				 codex-ide-markdown-code-content t))
           (add-face-text-property code-start end 'fixed-pitch 'append)
           (codex-ide-renderer-code-fontify-region
            code-start
            end
            language)))))))

(defconst codex-ide-renderer-markdown--link-pattern
  (concat "\\(\\[\\([^]\n]+\\)\\](\\("
          codex-ide-renderer-link-target-regexp
          "\\))\\)")
  "Pattern matching a simple inline markdown link `[label](target)`.")

(defconst codex-ide-renderer-markdown--inline-code-pattern
  "`\\([^`\n]+\\)`"
  "Pattern matching inline markdown code spans.")

(defconst codex-ide-renderer-markdown--bold-asterisk-pattern
  "\\(^\\|[^*]\\)\\(\\*\\*\\([^*\n ]\\(?:[^*\n]*[^*\n ]\\)?\\)\\*\\*\\)"
  "Pattern matching bold markdown emphasis delimited by `**`.")

(defconst codex-ide-renderer-markdown--bold-underscore-pattern
  "\\(^\\|[^_]\\)\\(__\\([^_\n ]\\(?:[^\n]*?[^_\n ]\\)?\\)__\\)"
  "Pattern matching bold markdown emphasis delimited by `__`.")

(defconst codex-ide-renderer-markdown--italic-asterisk-pattern
  "\\(^\\|[^*]\\)\\(\\*\\([^*\n ]\\(?:[^*\n]*[^*\n ]\\)?\\)\\*\\)"
  "Pattern matching italic markdown emphasis delimited by `*`.")

(defconst codex-ide-renderer-markdown--italic-underscore-pattern
  "\\(^\\|[^_]\\)\\(_\\([^_\n ]\\(?:[^_\n]*[^_\n ]\\)?\\)_\\)"
  "Pattern matching italic markdown emphasis delimited by `_`.")

(defun codex-ide-renderer-markdown--region-unrendered-p (start end)
  "Return non-nil when START to END has no markdown-rendered text."
  (not (text-property-not-all start end 'codex-ide-markdown nil)))

(defun codex-ide-renderer-markdown--emphasis-delimiters-unrendered-p
    (span-start content-start content-end span-end)
  "Return non-nil when emphasis delimiters have not already been rendered."
  (and (codex-ide-renderer-markdown--region-unrendered-p span-start content-start)
       (codex-ide-renderer-markdown--region-unrendered-p content-end span-end)))

(defun codex-ide-renderer-markdown--emphasis-underscore-boundary-p (start end)
  "Return non-nil when underscores from START to END are markdown delimiters."
  (and (not (codex-ide-renderer--markdown-inline-word-char-p
             (char-before start)))
       (not (codex-ide-renderer--markdown-inline-word-char-p
             (char-after end)))))

(defun codex-ide-renderer-markdown--render-emphasis (start end pattern face &optional underscore)
  "Render markdown emphasis matching PATTERN with FACE between START and END."
  (goto-char start)
  (while (re-search-forward pattern end t)
    (let ((span-start (match-beginning 2))
          (span-end (match-end 2))
          (content-start (match-beginning 3))
          (content-end (match-end 3)))
      (when (and (codex-ide-renderer-markdown--emphasis-delimiters-unrendered-p
                  span-start content-start content-end span-end)
                 (or (not underscore)
                     (codex-ide-renderer-markdown--emphasis-underscore-boundary-p
                      span-start span-end)))
        (let ((content-length (- content-end content-start)))
          (add-face-text-property content-start content-end face 'append)
          (delete-region content-end span-end)
          (delete-region span-start content-start)
          (goto-char (+ span-start content-length)))))))

(defun codex-ide-renderer-markdown--copy-as-source (copy beg end delete)
  "Copy BEG to END with COPY, giving the markdown it was rendered from.
COPY is the previous `filter-buffer-substring-function', called with
BEG, END and DELETE.  A table copied whole gives its markdown; anything
else, a table's parts included, gives its text with links as their
source (see `codex-ide-renderer-link-source-string')."
  (if delete
      (funcall copy beg end delete)
    (mapconcat
     (lambda (segment)
       (or (nth 2 segment)
           (codex-ide-renderer-link-source-string
            (funcall copy (nth 0 segment) (nth 1 segment) nil))))
     (codex-ide-renderer-table-source-segments beg end)
     "")))

(defun codex-ide-renderer-markdown--setup-copying ()
  "Make copying from the current buffer give rendered markdown's source.
See `codex-ide-renderer-markdown--copy-as-source'."
  (add-function :around (local 'filter-buffer-substring-function)
                #'codex-ide-renderer-markdown--copy-as-source))

(cl-defun codex-ide-renderer-markdown-render-region (start end &optional allow-trailing-tables)
  "Apply lightweight markdown rendering between START and END."
  (codex-ide-renderer--without-undo-recording
   (save-excursion
     (let ((region-read-only
            (codex-ide-renderer--fully-read-only-region-p start end))
           (inhibit-read-only t)
           (end-marker (copy-marker end t)))
       (codex-ide-renderer-markdown--clear-properties start (marker-position end-marker))
       (codex-ide-renderer-markdown--setup-copying)
       (goto-char start)
       (codex-ide-renderer-code-render-fenced-blocks
        start
        (marker-position end-marker))
       (goto-char start)
       (codex-ide-renderer-table-render
        start
        (marker-position end-marker)
        allow-trailing-tables)
       (goto-char start)
       (while (re-search-forward
               codex-ide-renderer-markdown--link-pattern
               (marker-position end-marker)
               t)
         (unless (or (get-text-property (match-beginning 1) 'codex-ide-markdown)
                     (get-text-property (1- (match-end 1)) 'codex-ide-markdown))
           (codex-ide-renderer-render-link-source
            (match-beginning 1) (match-end 1)
            (cons (match-beginning 2) (match-end 2))
            (cons (match-beginning 3) (match-end 3)))))
       (goto-char start)
       (while (re-search-forward
               codex-ide-renderer-markdown--inline-code-pattern
               (marker-position end-marker)
               t)
         (unless (or (get-text-property (match-beginning 0) 'codex-ide-markdown)
                     (get-text-property (1- (match-end 0)) 'codex-ide-markdown))
           (let ((code-start (match-beginning 1))
                 (code-end (match-end 1)))
             (add-text-properties
              code-start code-end
              '(face font-lock-keyword-face
                     codex-ide-markdown t))
             (add-text-properties
              (match-beginning 0) code-start
              '(display ""
			codex-ide-markdown t))
             (add-text-properties
              code-end (match-end 0)
              '(display ""
			codex-ide-markdown t)))))
       (codex-ide-renderer-math-mark-region start (marker-position end-marker))
       (codex-ide-renderer-markdown--render-emphasis
        start
        (marker-position end-marker)
        codex-ide-renderer-markdown--bold-asterisk-pattern
        'bold)
       (codex-ide-renderer-markdown--render-emphasis
        start
        (marker-position end-marker)
        codex-ide-renderer-markdown--bold-underscore-pattern
        'bold
        t)
       (codex-ide-renderer-markdown--render-emphasis
        start
        (marker-position end-marker)
        codex-ide-renderer-markdown--italic-asterisk-pattern
        'italic)
       (codex-ide-renderer-markdown--render-emphasis
        start
        (marker-position end-marker)
        codex-ide-renderer-markdown--italic-underscore-pattern
        'italic
        t)
       (when region-read-only
         (codex-ide-renderer-freeze-region start (marker-position end-marker)))
       (set-marker end-marker nil)))))

(defun codex-ide-renderer-markdown--region-over-size-limit-p (start end)
  "Return non-nil when START to END should stay plain for performance."
  (and (integerp codex-ide-renderer-markdown-render-max-chars)
       (or (<= codex-ide-renderer-markdown-render-max-chars 0)
           (> (- end start) codex-ide-renderer-markdown-render-max-chars))))

(defun codex-ide-renderer-markdown-maybe-render-region (start end &optional allow-trailing-tables)
  "Render markdown between START and END unless the region is too large."
  (if (codex-ide-renderer-markdown--region-over-size-limit-p start end)
      (progn
        (codex-ide-renderer--without-undo-recording
         (save-excursion
           (let ((inhibit-read-only t))
             (codex-ide-renderer-markdown--clear-properties start end))))
        nil)
    (codex-ide-renderer-markdown-render-region start end allow-trailing-tables)
    t))

(defun codex-ide-renderer-markdown--streaming-complete-line-limit (end)
  "Return the completed-line boundary at or before END."
  (save-excursion
    (goto-char end)
    (if (or (bobp) (bolp))
        (point)
      (line-beginning-position))))

(defun codex-ide-renderer-markdown--fence-line-p (line)
  "Return non-nil when LINE is a fenced-code delimiter."
  (string-match-p "\\`[ \t]*```[^`\n]*[ \t]*\\'" line))

(defun codex-ide-renderer-markdown--streaming-table-block-end (limit)
  "Return the raw markdown table block end at point, or nil."
  (let* ((header-start (point))
         (header (buffer-substring-no-properties
                  header-start
                  (line-end-position))))
    (when (codex-ide-renderer-table-row-line-p header)
      (save-excursion
        (forward-line 1)
        (when (< (point) limit)
          (let ((separator (buffer-substring-no-properties
                            (point)
                            (line-end-position))))
            (when (codex-ide-renderer-table-separator-line-p separator)
              (forward-line 1)
              (while (and (< (point) limit)
                          (codex-ide-renderer-table-row-line-p
                           (buffer-substring-no-properties
                            (point)
                            (line-end-position))))
                (forward-line 1))
              (min (point) limit))))))))

(defun codex-ide-renderer-markdown--streaming-pending-table-header-p (line limit)
  "Return non-nil when LINE may be a table header awaiting more input."
  (and (codex-ide-renderer-table-row-line-p line)
       (save-excursion
         (forward-line 1)
         (or (>= (point) limit)
             (codex-ide-renderer-table-separator-line-p
              (buffer-substring-no-properties
               (point)
               (line-end-position)))))))

(defun codex-ide-renderer-markdown--streaming-segments (start limit)
  "Return stream-safe markdown segments from START to LIMIT."
  (let ((segments nil)
        (segment-start start)
        (next-position limit)
        (stop nil))
    (save-excursion
      (goto-char start)
      (while (and (< (point) limit)
                  (not stop))
        (let* ((line-start (point))
               (line (buffer-substring-no-properties
                      line-start
                      (line-end-position))))
          (cond
           ((codex-ide-renderer-markdown--fence-line-p line)
            (when (< segment-start line-start)
              (push (list (copy-marker segment-start)
                          (copy-marker line-start)
                          nil)
                    segments))
            (let ((closing-end nil))
              (save-excursion
                (forward-line 1)
                (when (re-search-forward
                       "^[ \t]*```[ \t]*$"
                       limit
                       t)
                  (setq closing-end
                        (codex-ide-renderer--markdown-line-region-end limit))))
              (if closing-end
                  (progn
                    (push (list (copy-marker line-start)
                                (copy-marker closing-end)
                                nil)
                          segments)
                    (goto-char closing-end)
                    (setq segment-start closing-end))
                (setq next-position line-start
                      stop t))))
           ((let ((table-end
                   (codex-ide-renderer-markdown--streaming-table-block-end limit)))
              (when table-end
                (if (= table-end limit)
                    (progn
                      (when (< segment-start line-start)
                        (push (list (copy-marker segment-start)
                                    (copy-marker line-start)
                                    nil)
                              segments))
                      (setq next-position line-start
                            stop t))
                  (goto-char table-end))
                t)))
           ((let ((math-end (codex-ide-renderer-math-open-block-end limit)))
              (pcase math-end
                ('nil nil)
                ('pending
                 (when (< segment-start line-start)
                   (push (list (copy-marker segment-start)
                               (copy-marker line-start)
                               nil)
                         segments))
                 (setq next-position line-start
                       stop t)
                 t)
                (_
                 (goto-char math-end)
                 t))))
           ((codex-ide-renderer-markdown--streaming-pending-table-header-p line limit)
            (when (< segment-start line-start)
              (push (list (copy-marker segment-start)
                          (copy-marker line-start)
                          nil)
                    segments))
            (setq next-position line-start
                  stop t))
           (t
            (forward-line 1))))))
    (unless stop
      (setq next-position limit)
      (when (< segment-start limit)
        (push (list (copy-marker segment-start)
                    (copy-marker limit)
                    nil)
              segments)))
    (list (nreverse segments) (copy-marker next-position))))

(defun codex-ide-renderer-markdown-render-streaming (start end &optional state-marker)
  "Incrementally render stream-safe markdown from START to END.
When STATE-MARKER is non-nil, it tracks the next dirty position."
  (let* ((render-start (if (and (markerp state-marker)
                                (marker-buffer state-marker))
                           (marker-position state-marker)
                         start))
         (end-marker (copy-marker end t))
         (limit (codex-ide-renderer-markdown--streaming-complete-line-limit end)))
    (unwind-protect
        (prog1
            (when (< render-start limit)
              (pcase-let ((`(,segments ,next-marker)
                           (codex-ide-renderer-markdown--streaming-segments
                            render-start
                            limit)))
                (dolist (segment segments)
                  (let ((segment-start (marker-position (nth 0 segment)))
                        (segment-end (marker-position (nth 1 segment)))
                        (allow-trailing-tables (nth 2 segment)))
                    (when (< segment-start segment-end)
                      (codex-ide-renderer-markdown-maybe-render-region
                       segment-start
                       segment-end
                       allow-trailing-tables)))
                  (set-marker (nth 0 segment) nil)
                  (set-marker (nth 1 segment) nil))
                (when (markerp state-marker)
                  (set-marker state-marker (marker-position next-marker)))
                (prog1 (marker-position next-marker)
                  (set-marker next-marker nil))))
          (let ((current-end (min (marker-position end-marker) (point-max))))
            (codex-ide-renderer-markdown--render-streaming-open-fence
             start
             current-end)
            (codex-ide-renderer-markdown--render-streaming-current-line-inline
             start
             current-end)
            (codex-ide-renderer-markdown--defer-streaming-tail
             start
             current-end)))
      (set-marker end-marker nil))))

(provide 'codex-ide-renderer-markdown)

;;; codex-ide-renderer-markdown.el ends here
