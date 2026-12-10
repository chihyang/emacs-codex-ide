;;; codex-ide-renderer-math.el --- Math snippets in rendered markdown -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Finds the LaTeX formulas in a reply and marks them, so later code can
;; draw them.  Marking changes nothing visible: a formula keeps its source
;; text, delimiters included.  It does stop the emphasis passes from
;; treating asterisks or underscores inside a formula as markup.
;;
;; Recognized delimiters:
;;
;;   $$X$$    display math, may span lines
;;   \[X\]    display math, may span lines
;;   \(X\)    inline math, on one line
;;   $X$      inline math, on one line, under Pandoc's rules: the opening
;;            `$' has a non-space character after it, the closing `$' a
;;            non-space character before it, and the first unescaped `$'
;;            must be the closing one, so "$5 and $10" stays text and
;;            "$5 or $x$" finds only "x".  Stricter than Pandoc, the
;;            closing `$' may not be followed by a letter, digit, `-' or
;;            `_', so skill mentions such as "$skill-a/$skill-b" stay
;;            text
;;
;; A delimiter escaped with a backslash does not count, nothing inside
;; already rendered text (code) is examined, and display math never spans
;; a blank line, so a stray delimiter cannot swallow the rest of a reply.
;;
;; Each formula carries two text properties over its whole source:
;; `codex-ide-markdown' (t), which the other markdown passes skip, and
;; `codex-ide-markdown-math', a plist:
;;
;;   :latex    the body between the delimiters
;;   :display  non-nil for display math
;;   :open     the opening delimiter
;;   :close    the closing delimiter
;;
;; `codex-ide-renderer-math-at' and `codex-ide-renderer-math-in-region'
;; return these plists with the formula's :start and :end added.
;; `codex-ide-renderer-math-functions' runs for each formula as it is
;; marked, so a drawing step can plug in; `codex-ide-renderer-math-clear'
;; undoes both the marks and the drawing, and
;; `codex-ide-renderer-math-source-string' strips the drawing from copied
;; text, so drawn formulas copy as their LaTeX.
;;
;; This file depends on no other codex-ide file.

;;; Code:

(require 'seq)

(defvar codex-ide-renderer-math-functions nil
  "Abnormal hook run for each math formula as it is marked.
Each function receives START, END, and the formula's plist (see
`codex-ide-renderer-math-at' for its keys).  Functions must not change
the buffer's text.  They may draw only with the text properties in
`codex-ide-renderer-math-drawing-properties' and with overlays whose
`codex-ide-markdown-math' property is t, because those are what
`codex-ide-renderer-math-clear' removes when the formula is rendered
again.")

(defconst codex-ide-renderer-math-drawing-properties
  '(display help-echo)
  "Text properties a drawing function may put on a formula.
`codex-ide-renderer-math-clear' removes them with the formula's marks.")

(defconst codex-ide-renderer-math--open-pattern
  "\\$\\$\\|\\\\\\[\\|\\\\(\\|\\$"
  "Pattern matching an opening math delimiter, longest first.")

(defconst codex-ide-renderer-math--display-open-pattern
  "\\$\\$\\|\\\\\\["
  "Pattern matching an opening display math delimiter.")

(defconst codex-ide-renderer-math--delimiters
  '(("$$" "$$" t)
    ("\\[" "\\]" t)
    ("\\(" "\\)" nil)
    ("$" "$" nil))
  "Math delimiters as (OPEN CLOSE DISPLAY) lists.")

(defun codex-ide-renderer-math--escaped-p (pos)
  "Return non-nil when the character at POS follows an odd number of backslashes."
  (save-excursion
    (goto-char pos)
    (= 1 (% (- (skip-chars-backward "\\\\")) 2))))

(defun codex-ide-renderer-math--rendered-p (start end)
  "Return non-nil when any text from START to END is already rendered."
  (text-property-not-all start end 'codex-ide-markdown nil))

(defun codex-ide-renderer-math--paragraph-end (pos limit)
  "Return the start of the first blank line after POS, or LIMIT."
  (save-excursion
    (goto-char pos)
    (if (re-search-forward "\n[ \t]*\n" limit t)
        (1+ (match-beginning 0))
      limit)))

(defun codex-ide-renderer-math--close (open body-start limit)
  "Return (BODY-END . END) for the delimiter closing OPEN, or nil.
Search from BODY-START, no further than LIMIT.  Display math stops at a
blank line, inline math at the end of the line."
  (pcase-let ((`(,close ,display)
               (cdr (assoc open codex-ide-renderer-math--delimiters))))
    (save-excursion
      (goto-char body-start)
      (let ((bound (if display
                       (codex-ide-renderer-math--paragraph-end body-start limit)
                     (min limit (line-end-position))))
            (found nil))
        (while (and (not found)
                    (search-forward close bound t))
          (let ((body-end (match-beginning 0))
                (end (match-end 0)))
            (unless (codex-ide-renderer-math--escaped-p body-end)
              (cond
               ((not (equal open "$"))
                (when (> body-end body-start)
                  (setq found (cons body-end end))))
               ;; The first unescaped `$' must close inline math, so in
               ;; "$5 and $x$" the price opens nothing.
               ((and (> body-end body-start)
                     (codex-ide-renderer-math--dollar-close-p body-end end))
                (setq found (cons body-end end)))
               (t
                (setq found 'none))))))
        (and (consp found) found)))))

(defun codex-ide-renderer-math--dollar-close-p (body-end end)
  "Return non-nil when the `$' from BODY-END to END can close inline math.
It needs a non-space character before it, and none of a letter, digit,
`-' or `_' after it, which would make it a skill mention's sigil."
  (let ((before (char-before body-end))
        (after (char-after end)))
    (and (not (memq before '(?\s ?\t ?\n)))
         (not (and after
                   (or (memq after '(?- ?_))
                       (string-match-p "[[:alnum:]]" (string after))))))))

(defun codex-ide-renderer-math--dollar-open-p (body-start)
  "Return non-nil when a `$' ending at BODY-START can open inline math."
  (let ((after (char-after body-start)))
    (and after
         (not (memq after '(?\s ?\t ?\n))))))

(defun codex-ide-renderer-math--mark (start body-start body-end end open)
  "Mark the formula from START to END, opened by OPEN.
Its body runs from BODY-START to BODY-END."
  (pcase-let* ((`(,close ,display)
                (cdr (assoc open codex-ide-renderer-math--delimiters)))
               (info (list :latex (buffer-substring-no-properties
                                   body-start body-end)
                           :display display
                           :open open
                           :close close)))
    (add-text-properties start end
                         `(codex-ide-markdown t
                           codex-ide-markdown-math ,info))
    (run-hook-with-args 'codex-ide-renderer-math-functions start end info)))

(defun codex-ide-renderer-math-mark-region (start end)
  "Find and mark the math formulas between START and END.
Leave point after the last formula examined."
  (goto-char start)
  (while (re-search-forward codex-ide-renderer-math--open-pattern end t)
    (let* ((open-start (match-beginning 0))
           (body-start (match-end 0))
           (open (match-string-no-properties 0))
           (close (and (not (get-text-property open-start 'codex-ide-markdown))
                       (not (codex-ide-renderer-math--escaped-p open-start))
                       (or (not (equal open "$"))
                           (codex-ide-renderer-math--dollar-open-p body-start))
                       (codex-ide-renderer-math--close open body-start end))))
      (when (and close
                 (not (codex-ide-renderer-math--rendered-p
                       open-start (cdr close))))
        (codex-ide-renderer-math--mark
         open-start body-start (car close) (cdr close) open)
        (goto-char (cdr close))))))

(defun codex-ide-renderer-math--line-code-spans (line-start line-end)
  "Return the closed inline code spans from LINE-START to LINE-END.
Each is a (START . END) pair.  Streaming scans lines before inline code
is rendered, so it finds the spans itself."
  (save-excursion
    (goto-char line-start)
    (let ((spans nil))
      (while (re-search-forward "`[^`\n]+`" line-end t)
        (push (cons (match-beginning 0) (match-end 0)) spans))
      spans)))

(defun codex-ide-renderer-math-open-block-end (limit)
  "Return where a display formula opened on the current line ends.
Search from the start of the current line, no further than LIMIT.
Return nil when the line leaves no display formula open, `pending' when
one is open and neither its closing delimiter nor a blank line comes
before LIMIT, and otherwise the end of the line holding the closing
delimiter.  Streaming uses this to hold an unfinished formula back."
  (save-excursion
    (let* ((line-end (line-end-position))
           (code-spans (codex-ide-renderer-math--line-code-spans
                        (line-beginning-position) line-end))
           (result nil))
      (beginning-of-line)
      (while (and (not result)
                  (re-search-forward
                   codex-ide-renderer-math--display-open-pattern line-end t))
        (let ((open-start (match-beginning 0))
              (open (match-string-no-properties 0))
              (body-start (match-end 0)))
          (unless (or (get-text-property open-start 'codex-ide-markdown)
                      (codex-ide-renderer-math--escaped-p open-start)
                      (seq-some (lambda (span)
                                  (and (<= (car span) open-start)
                                       (< open-start (cdr span))))
                                code-spans))
            (let ((close (codex-ide-renderer-math--close
                          open body-start limit)))
              (cond
               ((null close)
                (when (>= (codex-ide-renderer-math--paragraph-end
                           body-start limit)
                          limit)
                  (setq result 'pending)))
               ((> (cdr close) line-end)
                (goto-char (cdr close))
                (setq result (min limit (1+ (line-end-position)))))
               (t
                (goto-char (cdr close))))))))
      result)))

(defun codex-ide-renderer-math-source-string (string)
  "Turn the formulas in STRING into plain LaTeX, and return STRING.
Remove their drawing and their marks, so wherever STRING is inserted
its formulas show their source and are not drawn again.  Fit for
`filter-buffer-substring-function', so copying drawn formulas yields
their source."
  (let ((pos 0)
        (len (length string))
        (drawing (apply #'append
                        '(codex-ide-markdown-math nil codex-ide-markdown nil)
                        (mapcar (lambda (property) (list property nil))
                                codex-ide-renderer-math-drawing-properties))))
    (while (< pos len)
      (let ((next (next-single-property-change
                   pos 'codex-ide-markdown-math string len)))
        (when (get-text-property pos 'codex-ide-markdown-math string)
          (remove-text-properties pos next drawing string))
        (setq pos next)))
    string))

(defun codex-ide-renderer-math-clear (start end)
  "Remove the math marks and drawing between START and END.
The formulas' text is left as it is."
  (remove-overlays start end 'codex-ide-markdown-math t)
  (remove-text-properties
   start end
   (apply #'append
          '(codex-ide-markdown-math nil codex-ide-markdown nil)
          (mapcar (lambda (property) (list property nil))
                  codex-ide-renderer-math-drawing-properties))))

(defun codex-ide-renderer-math-at (pos)
  "Return the math formula at POS as a plist, or nil.
The plist holds :start and :end, the bounds of the formula's source
including its delimiters, plus :latex, :display, :open and :close (see
the commentary of `codex-ide-renderer-math')."
  (when-let* ((info (get-text-property pos 'codex-ide-markdown-math)))
    (let ((start (if (and (> pos (point-min))
                          (eq (get-text-property (1- pos)
                                                 'codex-ide-markdown-math)
                              info))
                     (previous-single-property-change
                      pos 'codex-ide-markdown-math nil (point-min))
                   pos))
          (end (next-single-property-change
                pos 'codex-ide-markdown-math nil (point-max))))
      (append (list :start start :end end) info))))

(defun codex-ide-renderer-math-in-region (start end)
  "Return the math formulas overlapping START to END, in buffer order.
Each is a plist as returned by `codex-ide-renderer-math-at'."
  (let ((pos start)
        (formulas nil))
    (while (< pos end)
      (if-let* ((formula (codex-ide-renderer-math-at pos)))
          (progn
            (push formula formulas)
            (setq pos (plist-get formula :end)))
        (setq pos (next-single-property-change
                   pos 'codex-ide-markdown-math nil end))))
    (nreverse formulas)))

(provide 'codex-ide-renderer-math)

;;; codex-ide-renderer-math.el ends here
