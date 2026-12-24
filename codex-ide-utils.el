;;; codex-ide-utils.el --- Shared utility helpers for codex-ide -*- lexical-binding: t; -*-

;;; Commentary:

;; Small shared helpers that do not belong in larger feature modules.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(cl-defun codex-ide-read-entry
    (prompt entries &key name annotation category default setup)
  "Read one of ENTRIES with PROMPT and return it.
This is the picker behind `@' mentions: NAME returns an entry's candidate
string and ANNOTATION, when non-nil, its annotation.  CATEGORY, when
non-nil, is the completion category of the candidates, such as `buffer',
so that completion UIs and packages that act by category, like Marginalia
and Embark, treat them as they treat other completions of that category.
Candidates keep the order of ENTRIES, and the answer must match one of
them.  DEFAULT is the entry offered by default, and SETUP, when non-nil,
runs in the minibuffer.  Return nil when the minibuffer is left without a
matching answer."
  (let* ((table (mapcar (lambda (entry) (cons (funcall name entry) entry))
                        entries))
         (names (mapcar #'car table))
         (collection
          (if category
              (lambda (string predicate action)
                (if (eq action 'metadata)
                    `(metadata (category . ,category))
                  (complete-with-action action names string predicate)))
            names))
         (completion-extra-properties
          (list :annotation-function
                (and annotation
                     (lambda (candidate)
                       (when-let* ((entry (cdr (assoc candidate table))))
                         (funcall annotation entry))))
                :display-sort-function #'identity
                :cycle-sort-function #'identity))
         (selected (minibuffer-with-setup-hook (or setup #'ignore)
                     (completing-read prompt collection nil t nil nil
                                      (and default (funcall name default))))))
    (cdr (assoc selected table))))

(defun codex-ide-short-turn-id (turn-id)
  "Return a compact display label for TURN-ID.
For dash-delimited ids, return the final non-empty segment.  Return nil when
TURN-ID is not a non-empty string."
  (when (stringp turn-id)
    (let ((trimmed (string-trim turn-id)))
      (unless (string-empty-p trimmed)
        (or (car (last (split-string trimmed "-" t)))
            trimmed)))))

(defun codex-ide--human-time-normalize (timestamp)
  "Return TIMESTAMP as an Emacs time value, or nil when it cannot be parsed."
  (cond
   ((null timestamp) nil)
   ((numberp timestamp)
    ;; App/server payloads may use Unix seconds or milliseconds.
    (seconds-to-time
     (if (> timestamp 100000000000)
         (/ timestamp 1000.0)
       timestamp)))
   ((stringp timestamp)
    (let ((trimmed (string-trim timestamp)))
      (cond
       ((string-match-p "\\`[0-9]+\\'" trimmed)
        (codex-ide--human-time-normalize (string-to-number trimmed)))
       (t
        (or (ignore-errors (parse-iso8601-time-string trimmed))
            (ignore-errors (date-to-time trimmed)))))))
   (t timestamp)))

(defcustom codex-ide-time-style 'age
  "How lists and logs show when something happened.
The styles are those of `magit-log-margin':

  `age'              how long ago, as \" 3 days\"
  `age-abbreviated'  the same with its unit as one character, as \" 3d\"
  a string           the time itself, formatted by `format-time-string',
                     as \"%Y-%m-%d %H:%M\"

Ages keep their counts two columns wide, so their units line up."
  :type '(choice (const :tag "Age" age)
                 (const :tag "Abbreviated age" age-abbreviated)
                 (string :tag "Time format"))
  :group 'codex-ide)

(defconst codex-ide--age-units
  '((?Y "year" "years" 31556952)
    (?M "month" "months" 2629746)
    (?w "week" "weeks" 604800)
    (?d "day" "days" 86400)
    (?h "hour" "hours" 3600)
    (?m "minute" "minutes" 60)
    (?s "second" "seconds" 1))
  "Units of an age, longest first: (CHARACTER SINGULAR PLURAL SECONDS).")

(defun codex-ide-format-time (timestamp &optional style now)
  "Return TIMESTAMP shown in STYLE, or nil when it cannot be read.
STYLE defaults to `codex-ide-time-style'.  TIMESTAMP is in seconds or
milliseconds since the epoch, or a date string.  Ages are counted to NOW,
in seconds since the epoch, which defaults to the current time."
  (when-let* ((time (codex-ide--human-time-normalize timestamp)))
    (let ((style (or style codex-ide-time-style)))
      (if (stringp style)
          (format-time-string style time)
        (let* ((age (max 0 (- (or now (float-time)) (float-time time))))
               (unit (or (seq-find (lambda (unit) (>= age (nth 3 unit)))
                                   codex-ide--age-units)
                         (car (last codex-ide--age-units))))
               (count (floor age (nth 3 unit))))
          (if (eq style 'age-abbreviated)
              (format "%2d%c" count (nth 0 unit))
            (format "%2d %s" count
                    (if (= count 1) (nth 1 unit) (nth 2 unit)))))))))

(defun codex-ide-time-width (&optional style)
  "Return the width of the widest time shown in STYLE.
STYLE defaults to `codex-ide-time-style'."
  (let ((style (or style codex-ide-time-style)))
    (cond
     ((stringp style)
      ;; The last second of a year has the longest numbers.
      (string-width (format-time-string
                     style (encode-time '(59 59 23 31 12 2026 nil -1 nil)))))
     ((eq style 'age-abbreviated) 3)
     (t (+ 3 (apply #'max (mapcar (lambda (unit) (length (nth 2 unit)))
                                  codex-ide--age-units)))))))

(defcustom codex-ide-disable-line-numbers t
  "Whether to turn off line numbers in Codex buffers that are not text.
With `global-display-line-numbers-mode', `global-linum-mode', or
`global-nlinum-mode' on, line numbers number nothing useful in lists,
logs, and detail pages, and in sectioned buffers they sit between the
fringe, which shows whether a section is folded, and its heading.  Like `magit-section-disable-line-numbers', this turns them off
there; session and prompt buffers keep them."
  :type 'boolean
  :group 'codex-ide)

(defun codex-ide-disable-line-numbers ()
  "Turn off line numbers here, as `codex-ide-disable-line-numbers' says.
Only the modes whose global mode is on are turned off, so a buffer still
gets line numbers when its mode hook or the user turns them on.
Call it from a major mode's body: turning the minor mode off there also
keeps the global mode from turning it back on after the mode's hooks."
  ;; As `magit-section-mode' does: each mode only when its global mode is
  ;; on, and `linum' and `nlinum' only when present.
  (when codex-ide-disable-line-numbers
    (when (and (fboundp 'linum-mode)
               (bound-and-true-p global-linum-mode))
      (linum-mode -1))
    (when (and (fboundp 'nlinum-mode)
               (bound-and-true-p global-nlinum-mode))
      (nlinum-mode -1))
    (when (and (fboundp 'display-line-numbers-mode)
               (bound-and-true-p global-display-line-numbers-mode))
      (display-line-numbers-mode -1))))

(provide 'codex-ide-utils)

;;; codex-ide-utils.el ends here
