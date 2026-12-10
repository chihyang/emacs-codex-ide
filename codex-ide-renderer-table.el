;;; codex-ide-renderer-table.el --- Markdown tables for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; Renders markdown pipe tables as box tables fitted to the window,
;; formats inline markdown inside cells, keeps each table's source for
;; restoring, and re-renders tables when a window showing them is
;; resized.
;;
;; It depends only on `codex-ide-renderer-core'.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-renderer-core)

(define-obsolete-variable-alias 'codex-ide-renderer-markdown-table-max-width
  'codex-ide-renderer-table-max-width "2026-12-09")

(defcustom codex-ide-renderer-table-max-width 100
  "Maximum width for rendered markdown tables before cells are wrapped.
When a session buffer is visible, its window width takes precedence.
When nil, markdown tables without a visible session window use their
natural rendered width."
  :type '(choice (const :tag "No limit" nil)
                 (integer :tag "Maximum columns"))
  :group 'codex-ide)

(define-obsolete-variable-alias 'codex-ide-renderer-markdown-table-max-cell-width
  'codex-ide-renderer-table-max-cell-width "2026-12-09")

(defcustom codex-ide-renderer-table-max-cell-width 60
  "Maximum width for a rendered markdown table cell before wrapping."
  :type '(choice (const :tag "No per-cell limit" nil)
                 (integer :tag "Maximum columns"))
  :group 'codex-ide)

(define-obsolete-variable-alias 'codex-ide-renderer-markdown-table-min-cell-width
  'codex-ide-renderer-table-min-cell-width "2026-12-09")

(defcustom codex-ide-renderer-table-min-cell-width 8
  "Minimum width used when shrinking markdown table columns."
  :type 'integer
  :group 'codex-ide)

(define-obsolete-variable-alias 'codex-ide-renderer-markdown-table-rerender-delay
  'codex-ide-renderer-table-rerender-delay "2026-12-09")

(defcustom codex-ide-renderer-table-rerender-delay 0.15
  "Seconds to debounce markdown table rerendering after window size changes.
When nil, visible session tables are rerendered immediately after a
window size change."
  :type '(choice (const :tag "Immediate" nil)
                 (number :tag "Seconds"))
  :group 'codex-ide)

(define-obsolete-variable-alias 'codex-ide-renderer-markdown-table-window-margin
  'codex-ide-renderer-table-window-margin "2026-12-09")

(defcustom codex-ide-renderer-table-window-margin 4
  "Columns to leave unused when sizing markdown tables to a window."
  :type 'integer
  :group 'codex-ide)

(defvar codex-ide-renderer-table-max-width-override nil
  "Dynamic table max width used while rendering markdown tables.")

(defvar codex-ide-renderer-table--resize-buffers nil
  "Live buffers subscribed to markdown table resize rerendering.")

(defvar-local codex-ide-renderer-table--rerender-timer nil
  "Pending markdown table resize rerender timer for this buffer.")

(defvar-local codex-ide-renderer-table--pending-rerender-width nil
  "Latest requested markdown table rerender width for this buffer.")

(defun codex-ide-renderer-table-layout-window (buffer)
  "Return the window whose width should drive BUFFER's table layout."
  (let ((windows (get-buffer-window-list buffer nil t)))
    (cond
     ((memq (selected-window) windows)
      (selected-window))
     (windows
      (car
       (sort (copy-sequence windows)
             (lambda (left right)
               (< (window-body-width left) (window-body-width right)))))))))

(defun codex-ide-renderer-table--column-scale (window)
  "Return the width of a table column in WINDOW, in default columns.
Tables are drawn in the `fixed-pitch' face, whose font can be wider or
narrower than the default one."
  (let ((default-width (window-font-width window))
        (table-width (window-font-width window 'fixed-pitch)))
    (if (and (> default-width 0) (> table-width 0))
        (/ (float table-width) default-width)
      1.0)))

(defun codex-ide-renderer-table-max-width-for-buffer (buffer)
  "Return the effective markdown table max width for BUFFER.
The width counts table columns that fit in the text area of BUFFER's
layout window, after line numbers and the margin."
  (when-let* ((window (codex-ide-renderer-table-layout-window buffer)))
    (max 1
         (- (floor (window-max-chars-per-line window)
                   (codex-ide-renderer-table--column-scale window))
            (max 0 codex-ide-renderer-table-window-margin)))))

(defun codex-ide-renderer-table--bounds-at (pos)
  "Return the start and end of the rendered table at POS, or nil."
  (when (and (< pos (point-max))
             (get-text-property pos 'codex-ide-markdown-table-original))
    (cons (if (and (> pos (point-min))
                   (get-text-property (1- pos) 'codex-ide-markdown-table-original))
              (previous-single-property-change
               pos 'codex-ide-markdown-table-original nil (point-min))
            pos)
          (next-single-property-change
           pos 'codex-ide-markdown-table-original nil (point-max)))))

(defun codex-ide-renderer-table-source-segments (beg end)
  "Return BEG to END split at tables, as a list of (START END SOURCE).
SOURCE is the markdown of a table the segment covers whole, or the whole
but for its final newline; it is nil for other text and parts of tables."
  (let ((pos beg)
        (segments nil))
    (while (< pos end)
      (let* ((bounds (codex-ide-renderer-table--bounds-at pos))
             (next (if bounds
                       (min end (cdr bounds))
                     (or (next-single-property-change
                          pos 'codex-ide-markdown-table-original nil end)
                         end)))
             (original (and bounds
                            (get-text-property
                             pos 'codex-ide-markdown-table-original)))
             (whole (and bounds
                         (= pos (car bounds))
                         (or (= next (cdr bounds))
                             (and (= next (1- (cdr bounds)))
                                  (eq (char-after next) ?\n))))))
        (push (list pos next
                    (and whole
                         (if (and (< next (cdr bounds))
                                  (string-suffix-p "\n" original))
                             (substring original 0 -1)
                           original)))
              segments)
        (setq pos next)))
    (nreverse segments)))

(defun codex-ide-renderer-table--cell-at (pos)
  "Return the cell, (ROW . COLUMN), whose text is at POS, or nil."
  (and (< pos (point-max))
       (get-text-property pos 'codex-ide-table-cell)))

(defun codex-ide-renderer-table--cell-char-p (pos cell)
  "Return non-nil when POS holds a non-blank character of CELL's text."
  (and (equal (codex-ide-renderer-table--cell-at pos) cell)
       (not (memq (char-after pos) '(?\s ?\t ?\n)))))

(defun codex-ide-renderer-table--location (pos)
  "Return where POS is in the table at it, to find again after re-rendering.
Nil when POS is not in a table.  A cell's text is the same in every
layout but for blanks at wrapped line breaks, so the location is the
cell, (ROW . COLUMN), and how many of its non-blank characters come
before POS.  A cell includes its padding, as `tabulated-list-mode'
entries do.  A position outside any cell, such as a border, is kept as
the next cell's first character on a later line and the lines up to it."
  (when-let* ((bounds (codex-ide-renderer-table--bounds-at pos)))
    (let* ((table-start (car bounds))
           (table-end (cdr bounds))
           (cell-pos (or (and (codex-ide-renderer-table--cell-at pos) pos)
                         (text-property-not-all pos table-end
                                                'codex-ide-table-cell nil)
                         (let ((before (previous-single-property-change
                                        pos 'codex-ide-table-cell nil
                                        table-start)))
                           (and before (> before table-start) (1- before)))))
           (cell (and cell-pos (codex-ide-renderer-table--cell-at cell-pos))))
      (when cell
        ;; A marker, as tables above may change height first.
        (list :start (copy-marker table-start)
              :cell cell
              :offset (cl-loop for at from table-start below cell-pos
                               count (codex-ide-renderer-table--cell-char-p
                                      at cell))
              :ahead (> cell-pos pos)
              :lines-before (if (> cell-pos pos)
                                (count-lines pos (save-excursion
                                                   (goto-char cell-pos)
                                                   (line-beginning-position)))
                              0)
              :line-start (save-excursion (goto-char pos) (bolp)))))))

(defun codex-ide-renderer-table--find-location (location)
  "Return the position LOCATION describes in the re-rendered table."
  (let* ((start (marker-position (plist-get location :start)))
         (end (or (cdr (codex-ide-renderer-table--bounds-at start)) start))
         (cell (plist-get location :cell))
         (offset (plist-get location :offset))
         (count 0)
         (found nil)
         (last nil))
    (cl-loop for at from start below end
             when (codex-ide-renderer-table--cell-char-p at cell)
             do (setq last at)
             (when (= count offset)
               (setq found at))
             (setq count (1+ count))
             until found)
    ;; Past the cell's last character, as on its padding, or in an empty
    ;; cell, stays in the cell: after its text, else at its start.
    (let ((pos (or found
                   (and last (1+ last))
                   (cl-loop for at from start below end
                            when (equal (codex-ide-renderer-table--cell-at at) cell)
                            return at)
                   start)))
      ;; A position before its cell, as on a border, goes back the same
      ;; number of lines, to the line's start.
      (if (and (plist-get location :ahead)
               (or (> (plist-get location :lines-before) 0)
                   (plist-get location :line-start)))
          (save-excursion
            (goto-char pos)
            (forward-line (- (plist-get location :lines-before)))
            (line-beginning-position))
        pos))))

(defun codex-ide-renderer-table--capture-window-positions (buffer)
  "Return window position state for visible windows displaying BUFFER.
A position inside a table is also kept as a location in it, since
re-rendering the table replaces its text."
  (with-current-buffer buffer
    (mapcar
     (lambda (window)
       (list :window window
             :start-marker (copy-marker (window-start window))
             :point-marker (copy-marker (window-point window))
             :start-location (codex-ide-renderer-table--location
                              (window-start window))
             :point-location (codex-ide-renderer-table--location
                              (window-point window))))
     (get-buffer-window-list buffer nil t))))

(defun codex-ide-renderer-table--restore-window-positions (states)
  "Restore window positions from STATES."
  (dolist (state states)
    (let ((window (plist-get state :window))
          (start-marker (plist-get state :start-marker))
          (point-marker (plist-get state :point-marker))
          (start-location (plist-get state :start-location))
          (point-location (plist-get state :point-location)))
      (unwind-protect
          (when (and (window-live-p window)
                     (markerp point-marker)
                     (marker-buffer point-marker))
            (with-current-buffer (marker-buffer point-marker)
              (let ((start (if start-location
                               (codex-ide-renderer-table--find-location
                                start-location)
                             (and (markerp start-marker)
                                  (marker-buffer start-marker)
                                  (marker-position start-marker))))
                    (point (if point-location
                               (codex-ide-renderer-table--find-location
                                point-location)
                             (marker-position point-marker))))
                (when start
                  (set-window-start window start t))
                (set-window-point window point)
                (when (eq window (selected-window))
                  (goto-char point)))))
        (when (markerp start-marker)
          (set-marker start-marker nil))
        (when (markerp point-marker)
          (set-marker point-marker nil))
        (dolist (location (list start-location point-location))
          (when location
            (set-marker (plist-get location :start) nil)))))))

(defun codex-ide-renderer-table--perform-rerender
    (buffer table-max-width)
  "Rerender visible markdown tables in BUFFER for TABLE-MAX-WIDTH."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq codex-ide-renderer-table--rerender-timer nil
            codex-ide-renderer-table--pending-rerender-width nil)
      (when (and table-max-width
                 (get-buffer-window-list buffer nil t)
                 (text-property-not-all
                  (point-min)
                  (point-max)
                  'codex-ide-markdown-table-original
                  nil))
        (let ((window-states
               (codex-ide-renderer-table--capture-window-positions buffer)))
          (unwind-protect
              (codex-ide-renderer-table-rerender
               (point-min)
               (point-max)
               table-max-width)
            (codex-ide-renderer-table--restore-window-positions window-states)))))))

(defun codex-ide-renderer-table--schedule-rerender
    (buffer table-max-width)
  "Schedule a debounced markdown table rerender for BUFFER."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq codex-ide-renderer-table--pending-rerender-width
            table-max-width)
      (when (timerp codex-ide-renderer-table--rerender-timer)
        (cancel-timer codex-ide-renderer-table--rerender-timer))
      (setq codex-ide-renderer-table--rerender-timer
            (if codex-ide-renderer-table-rerender-delay
                (run-at-time
                 codex-ide-renderer-table-rerender-delay
                 nil
                 #'codex-ide-renderer-table--perform-rerender
                 buffer
                 table-max-width)
              nil))
      (unless codex-ide-renderer-table-rerender-delay
        (codex-ide-renderer-table--perform-rerender
         buffer
         table-max-width)))))

(defun codex-ide-renderer-table--handle-window-size-change (&optional _frame)
  "Schedule table rerenders for visible session buffers after window changes."
  (setq codex-ide-renderer-table--resize-buffers
        (cl-remove-if-not
         #'buffer-live-p
         codex-ide-renderer-table--resize-buffers))
  (dolist (buffer codex-ide-renderer-table--resize-buffers)
    (when-let* ((table-max-width
                 (codex-ide-renderer-table-max-width-for-buffer
                  buffer)))
      (codex-ide-renderer-table--schedule-rerender
       buffer
       table-max-width))))

(defun codex-ide-renderer-table-setup-resize ()
  "Enable resize-driven markdown table rerendering for the current buffer."
  (cl-pushnew (current-buffer)
              codex-ide-renderer-table--resize-buffers)
  (add-hook 'window-size-change-functions
            #'codex-ide-renderer-table--handle-window-size-change))

(defun codex-ide-renderer-table-teardown-resize ()
  "Disable resize-driven markdown table rerendering for the current buffer."
  (when (timerp codex-ide-renderer-table--rerender-timer)
    (cancel-timer codex-ide-renderer-table--rerender-timer))
  (setq codex-ide-renderer-table--rerender-timer nil
        codex-ide-renderer-table--pending-rerender-width nil
        codex-ide-renderer-table--resize-buffers
        (delq (current-buffer)
              (cl-remove-if-not
               #'buffer-live-p
               codex-ide-renderer-table--resize-buffers)))
  (unless codex-ide-renderer-table--resize-buffers
    (remove-hook 'window-size-change-functions
                 #'codex-ide-renderer-table--handle-window-size-change)))

(defun codex-ide-renderer-table-row-line-p (line)
  "Return non-nil when LINE looks like a markdown pipe table row."
  (string-match-p "\\`[ \t]*|.*|[ \t]*\\'" line))

(defun codex-ide-renderer-table-separator-line-p (line)
  "Return non-nil when LINE looks like a markdown table separator row."
  (string-match-p
   "\\`[ \t]*|[ \t]*:?-+:?[ \t]*\\(?:|[ \t]*:?-+:?[ \t]*\\)+|[ \t]*\\'"
   line))

(defun codex-ide-renderer-table--parse-row (line)
  "Split markdown pipe table LINE into trimmed cell strings."
  (let ((trimmed (string-trim line)))
    (mapcar #'string-trim
            (split-string
             (string-remove-prefix "|"
                                   (string-remove-suffix "|" trimmed))
             "|"))))

(defun codex-ide-renderer-table-potential-header-line-p (line)
  "Return non-nil when LINE could be a markdown table header."
  (and (codex-ide-renderer-table-row-line-p line)
       (>= (length (codex-ide-renderer-table--parse-row line)) 2)))

(defun codex-ide-renderer-table--column-alignments (separator)
  "Return column alignments parsed from markdown table SEPARATOR."
  (mapcar
   (lambda (cell)
     (let ((trimmed (string-trim cell)))
       (cond
        ((and (string-prefix-p ":" trimmed)
              (string-suffix-p ":" trimmed))
         'center)
        ((string-suffix-p ":" trimmed)
         'right)
        (t 'left))))
   (codex-ide-renderer-table--parse-row separator)))

(defconst codex-ide-renderer-table--inline-pattern
  (concat
   "\\(\\[\\([^]\n]+\\)\\](\\("
   codex-ide-renderer-link-target-regexp
   "\\))\\)"
   "\\|`\\([^`\n]+\\)`"
   "\\|<[bB][rR][ \t]*/?>"
   "\\|\\(\\*\\*\\([^*\n ]\\(?:[^*\n]*[^*\n ]\\)?\\)\\*\\*\\)"
   "\\|\\(__\\([^_\n ]\\(?:[^\n]*?[^_\n ]\\)?\\)__\\)"
   "\\|\\(\\*\\([^*\n ]\\(?:[^*\n]*[^*\n ]\\)?\\)\\*\\)"
   "\\|\\(_\\([^_\n ]\\(?:[^_\n]*[^_\n ]\\)?\\)_\\)"))

(defun codex-ide-renderer-table--render-cell (cell)
  "Return CELL rendered as visible table text."
  (let ((pos 0)
        (parts nil))
    (while (string-match codex-ide-renderer-table--inline-pattern cell pos)
      (let ((match-start (match-beginning 0))
            (match-end (match-end 0)))
        (when (> match-start pos)
          (push (substring cell pos match-start) parts))
        (cond
         ((match-beginning 2)
          (let ((label (match-string 2 cell))
                (target (match-string 3 cell)))
            (push
             (or (codex-ide-renderer-link-label-string label target)
                 (propertize
                  (codex-ide-renderer--normalize-markdown-link-label label)
                  'face 'link
                  'mouse-face 'highlight
                  'help-echo target))
             parts)))
         ((match-beginning 4)
          (push (propertize (match-string 4 cell)
                            'face 'font-lock-keyword-face)
                parts))
         ((string-match-p "\\`<[bB][rR][ \t]*/?>\\'" (match-string 0 cell))
          (push "\n" parts))
         ((match-beginning 6)
          (push (propertize (match-string 6 cell) 'face 'bold) parts))
         ((match-beginning 8)
          (push
           (if (codex-ide-renderer--markdown-inline-underscore-boundary-p
                cell match-start match-end)
               (propertize (match-string 8 cell) 'face 'bold)
             (match-string 0 cell))
           parts))
         ((match-beginning 10)
          (push (propertize (match-string 10 cell) 'face 'italic) parts))
         ((match-beginning 12)
          (push
           (if (codex-ide-renderer--markdown-inline-underscore-boundary-p
                cell match-start match-end)
               (propertize (match-string 12 cell) 'face 'italic)
             (match-string 0 cell))
           parts)))
        (setq pos match-end)))
    (when (< pos (length cell))
      (push (substring cell pos) parts))
    (apply #'concat (nreverse parts))))

(defun codex-ide-renderer-table--pad-cell (cell width alignment)
  "Return CELL padded to WIDTH using ALIGNMENT."
  (let* ((cell-width (string-width cell))
         (padding (max 0 (- width cell-width))))
    (pcase alignment
      ('right
       (concat (make-string padding ?\s) cell))
      ('center
       (let* ((left (/ padding 2))
              (right (- padding left)))
         (concat (make-string left ?\s)
                 cell
                 (make-string right ?\s))))
      (_
       (concat cell (make-string padding ?\s))))))

(defun codex-ide-renderer-table--box-border
    (widths left intersection right &optional horizontal)
  "Return a box border for WIDTHS.
Use LEFT, INTERSECTION, and RIGHT as the border junction characters.
HORIZONTAL defaults to the Unicode box-drawing horizontal character."
  (concat
   left
   (mapconcat
    (lambda (width)
      (make-string (+ width 2) (or horizontal ?─)))
    widths
    intersection)
   right
   "\n"))

(defun codex-ide-renderer-table--unicode-box-safe-p ()
  "Return non-nil when Unicode box characters occupy one column each."
  (seq-every-p (lambda (char) (= (char-width char) 1))
               (string-to-list "─│┌┐└┘├┤┬┴┼")))

(defun codex-ide-renderer-table--display-width (widths)
  "Return the rendered display width for a table with WIDTHS."
  (+ (apply #'+ widths)
     (* 3 (length widths))
     1))

(defun codex-ide-renderer-table--shrink-widths (widths max-width)
  "Return WIDTHS reduced to fit MAX-WIDTH where possible.
Columns shrink, widest first, to `codex-ide-renderer-table-min-cell-width';
when the table is still too wide, they shrink below it, down to two
columns each, which still fits one wide character."
  (let ((widths (copy-sequence widths)))
    (dolist (minimum (list (max 2 codex-ide-renderer-table-min-cell-width) 2))
      (setq widths
            (codex-ide-renderer-table--shrink-widths-to
             widths max-width minimum)))
    widths))

(defun codex-ide-renderer-table--shrink-widths-to (widths max-width minimum)
  "Return WIDTHS reduced to fit MAX-WIDTH, no column below MINIMUM.
WIDTHS is modified."
  (while (and (> (codex-ide-renderer-table--display-width widths)
                 max-width)
              (seq-some (lambda (width) (> width minimum)) widths))
    (let ((widest-index nil)
          (widest-width 0)
          (index 0))
      (dolist (width widths)
        (when (and (> width minimum)
                   (> width widest-width))
          (setq widest-index index
                widest-width width))
        (setq index (1+ index)))
      (when widest-index
        (setf (nth widest-index widths)
              (1- (nth widest-index widths))))))
  widths)

(defun codex-ide-renderer-table--constrain-widths
    (widths &optional table-max)
  "Return table WIDTHS constrained by markdown table width settings."
  (let* ((cell-max codex-ide-renderer-table-max-cell-width)
         (table-max (or table-max
                        codex-ide-renderer-table-max-width))
         (widths
          (mapcar
           (lambda (width)
             (if (and cell-max (> cell-max 0))
                 (min width cell-max)
               width))
           widths)))
    (if (and table-max (> table-max 0)
             (> (codex-ide-renderer-table--display-width widths)
                table-max))
        (codex-ide-renderer-table--shrink-widths widths table-max)
      widths)))

(defun codex-ide-renderer-table--whitespace-char-p (char)
  "Return non-nil when CHAR is horizontal whitespace."
  (or (= char ?\s)
      (= char ?\t)))

(defun codex-ide-renderer-table--trim-right (text)
  "Return TEXT without trailing horizontal whitespace."
  (let ((end (length text)))
    (while (and (> end 0)
                (codex-ide-renderer-table--whitespace-char-p
                 (aref text (1- end))))
      (setq end (1- end)))
    (substring text 0 end)))

(defun codex-ide-renderer-table--skip-whitespace (text start)
  "Return the next non-whitespace index in TEXT at or after START."
  (let ((pos start))
    (while (and (< pos (length text))
                (codex-ide-renderer-table--whitespace-char-p
                 (aref text pos)))
      (setq pos (1+ pos)))
    pos))

(defun codex-ide-renderer-table--line-break (text width)
  "Return a word-break index for TEXT within WIDTH columns.
TEXT is not broken when it all fits."
  (let ((pos 0)
        (display-width 0)
        (last-space nil)
        (last-fit 0))
    (while (and (< pos (length text))
                (<= (+ display-width (char-width (aref text pos))) width))
      (let ((char (aref text pos)))
        (setq display-width (+ display-width (char-width char))
              pos (1+ pos))
        (if (codex-ide-renderer-table--whitespace-char-p char)
            (setq last-space (1- pos))
          (setq last-fit pos))))
    (cond
     ;; All of TEXT fits, or a word ends right at WIDTH.
     ((or (= pos (length text))
          (and (> pos 0)
               (codex-ide-renderer-table--whitespace-char-p (aref text pos))))
      pos)
     ((and last-space (> last-space 0))
      last-space)
     ((> last-fit 0)
      last-fit)
     (t
      (min 1 (length text))))))

(defun codex-ide-renderer-table--wrap-cell (cell width)
  "Return CELL split into propertized lines no wider than WIDTH."
  (apply
   #'append
   (mapcar
    (lambda (segment)
      (let ((pos (codex-ide-renderer-table--skip-whitespace segment 0))
            (lines nil))
        (while (< pos (length segment))
          (let* ((remaining (substring segment pos))
                 (break (codex-ide-renderer-table--line-break
                         remaining
                         width))
                 (line (codex-ide-renderer-table--trim-right
                        (substring remaining 0 break))))
            (push line lines)
            (setq pos (codex-ide-renderer-table--skip-whitespace
                       segment
                       (+ pos break)))))
        (or (nreverse lines)
            (list ""))))
    (split-string cell "\n"))))

(defun codex-ide-renderer-table--cell-width (cell)
  "Return the maximum display width of any hard-broken line in CELL."
  (apply #'max 1 (mapcar #'string-width (split-string cell "\n"))))

(defun codex-ide-renderer-table--format-box-line
    (cells widths alignments &optional vertical row)
  "Return one box table line from CELLS.
VERTICAL defaults to the Unicode box-drawing vertical character.  When
ROW, the table row's index, each cell is tagged with its (ROW . COLUMN)
in `codex-ide-table-cell', padding included, so a position in it can be
found after another layout; only the bars between cells are left out."
  (let ((bar (string (or vertical ?│))))
    (concat
     bar
     (mapconcat
      #'identity
      (cl-loop for cell in cells
               for width in widths
               for alignment in alignments
               for column from 0
               collect (let ((text (concat " "
                                           (codex-ide-renderer-table--pad-cell
                                            cell width alignment)
                                           " ")))
                         (when row
                           (put-text-property 0 (length text) 'codex-ide-table-cell
                                              (cons row column) text))
                         text))
      bar)
     bar
     "\n")))

(defun codex-ide-renderer-table--format-box-row
    (cells widths alignments &optional vertical row)
  "Return a wrapped box table row from CELLS.
VERTICAL defaults to the Unicode box-drawing vertical character.  ROW is
the row's index, for `codex-ide-renderer-table--format-box-line'."
  (let* ((wrapped-cells
          (cl-mapcar
           #'codex-ide-renderer-table--wrap-cell
           cells
           widths))
         (height (apply #'max 1 (mapcar #'length wrapped-cells)))
         (lines nil))
    (dotimes (line-index height)
      (push
       (codex-ide-renderer-table--format-box-line
        (mapcar
         (lambda (cell-lines)
           (or (nth line-index cell-lines) ""))
         wrapped-cells)
        widths
        alignments
        vertical
        row)
       lines))
    (apply #'concat (nreverse lines))))

(defun codex-ide-renderer-table--leading-indentation (line)
  "Return indentation before the opening table pipe in LINE."
  (if (string-match "\\`\\([ \t]*\\)|" line)
      (match-string 1 line)
    ""))

(defun codex-ide-renderer-table--effective-max-width (indent)
  "Return the table max width after accounting for INDENT."
  (when-let* ((table-max (or codex-ide-renderer-table-max-width-override
                             codex-ide-renderer-table-max-width)))
    (when (> table-max 0)
      (max 1 (- table-max (string-width indent))))))

(defun codex-ide-renderer-table--prefix-lines (text prefix)
  "Return TEXT with PREFIX added to each non-empty line."
  (if (string-empty-p prefix)
      text
    (mapconcat
     (lambda (line)
       (if (string-empty-p line)
           line
         (concat prefix line)))
     (split-string text "\n")
     "\n")))

(defun codex-ide-renderer-table--display-string (lines)
  "Return a rendered display string for markdown table LINES, or nil."
  (when (>= (length lines) 2)
    (let* ((header (car lines))
           (separator (cadr lines))
           (body (cddr lines)))
      (when (and (codex-ide-renderer-table-row-line-p header)
                 (codex-ide-renderer-table-separator-line-p separator))
        (let* ((indent (codex-ide-renderer-table--leading-indentation header))
               (alignments (codex-ide-renderer-table--column-alignments separator))
               (raw-rows (mapcar #'codex-ide-renderer-table--parse-row
                                 (cons header
                                       (seq-filter #'codex-ide-renderer-table-row-line-p
                                                   body))))
               (column-count (apply #'max (mapcar #'length raw-rows)))
               (normalized-alignments
                (append alignments
                        (make-list (max 0 (- column-count (length alignments)))
                                   'left)))
               (rendered-rows
                (mapcar
                 (lambda (row)
                   (append
                    (mapcar #'codex-ide-renderer-table--render-cell row)
                    (make-list (max 0 (- column-count (length row))) "")))
                 raw-rows))
	       (widths
                (cl-loop for column from 0 below column-count
                         collect (apply #'max 1
                                        (mapcar (lambda (row)
                                                  (codex-ide-renderer-table--cell-width
                                                   (nth column row)))
                                                rendered-rows))))
               (constrained-widths
                (codex-ide-renderer-table--constrain-widths
                 widths
                 (codex-ide-renderer-table--effective-max-width
                  indent)))
	       (unicode-box-p
                (codex-ide-renderer-table--unicode-box-safe-p))
	       (horizontal (if unicode-box-p ?─ ?-))
	       (vertical (if unicode-box-p ?│ ?|))
               (border
                (lambda (left middle right)
                  (codex-ide-renderer-table--box-border
                   constrained-widths
                   (if unicode-box-p left "+")
                   (if unicode-box-p middle "+")
                   (if unicode-box-p right "+")
                   horizontal)))
               (row-text
                (lambda (row index)
                  (codex-ide-renderer-table--format-box-row
                   row constrained-widths normalized-alignments vertical index)))
               ;; Every table is the same box.  Lines between body rows
               ;; are drawn only when a row takes several lines, where
               ;; they tell rows apart.
               (header (funcall row-text (car rendered-rows) 0))
               (body (cl-loop for row in (cdr rendered-rows)
                              for index from 1
                              collect (funcall row-text row index)))
               (row-lines-p
                (seq-some (lambda (text)
                            (> (cl-count ?\n text) 1))
                          (cons header body)))
	       (table-text
                (concat
                 (funcall border "┌" "┬" "┐")
                 header
                 (funcall border "├" "┼" "┤")
                 (mapconcat #'identity
                            body
                            (if row-lines-p
                                (funcall border "├" "┼" "┤")
                              ""))
                 (funcall border "└" "┴" "┘")))
               (table-text (codex-ide-renderer-table--prefix-lines table-text indent)))
          (add-face-text-property
           0 (length table-text) 'fixed-pitch 'append table-text)
          table-text)))))

(defun codex-ide-renderer-table--block-at-point (end &optional allow-trailing)
  "Return markdown table data at point as (START END LINES), or nil."
  (let* ((header-start (line-beginning-position))
         (header-end (line-end-position))
         (header (buffer-substring-no-properties header-start header-end)))
    (when (and (not (get-text-property header-start 'codex-ide-markdown))
               (codex-ide-renderer-table-row-line-p header))
      (save-excursion
        (forward-line 1)
        (when (< (point) end)
          (let* ((separator-start (line-beginning-position))
                 (separator-end (line-end-position))
                 (separator
                  (buffer-substring-no-properties separator-start separator-end)))
            (when (and (not (get-text-property separator-start 'codex-ide-markdown))
                       (codex-ide-renderer-table-separator-line-p separator))
              (let ((lines (list header separator))
                    (block-end
                     (save-excursion
                       (goto-char separator-start)
                       (codex-ide-renderer--markdown-line-region-end end))))
                (forward-line 1)
                (while (and (< (point) end)
                            (let* ((row-start (line-beginning-position))
                                   (row-end (line-end-position))
                                   (row
                                    (buffer-substring-no-properties
                                     row-start row-end)))
                              (and (not (get-text-property
                                         row-start 'codex-ide-markdown))
                                   (codex-ide-renderer-table-row-line-p row))))
                  (let* ((row-start (line-beginning-position))
                         (row-end (line-end-position))
                         (row (buffer-substring-no-properties row-start row-end)))
                    (setq lines (append lines (list row))
                          block-end (codex-ide-renderer--markdown-line-region-end end)))
                  (forward-line 1))
                (when (or allow-trailing
                          (< block-end end))
                  (list header-start block-end lines))))))))))

(defun codex-ide-renderer-table-render (start end &optional allow-trailing)
  "Render markdown pipe tables between START and END."
  (let ((end-marker (copy-marker end t)))
    (goto-char start)
    (while (< (point) (marker-position end-marker))
      (if-let* ((table (codex-ide-renderer-table--block-at-point
			(marker-position end-marker)
			allow-trailing)))
          (pcase-let ((`(,block-start ,block-end ,lines) table))
            (if-let* ((rendered (codex-ide-renderer-table--display-string lines)))
                (let ((original (buffer-substring-no-properties
                                 block-start
                                 block-end))
                      (read-only-table
                       (codex-ide-renderer--fully-read-only-region-p
                        block-start
                        block-end)))
                  (goto-char block-start)
                  (delete-region block-start block-end)
                  (insert rendered)
                  (add-text-properties
                   block-start
                   (point)
                   `(codex-ide-markdown t
					codex-ide-markdown-table-original ,original
					codex-ide-markdown-table-render-width
					,(or codex-ide-renderer-table-max-width-override
                                             codex-ide-renderer-table-max-width)))
                  (when read-only-table
                    (codex-ide-renderer-freeze-region block-start (point)))
                  (goto-char (point)))
              (goto-char block-end)))
        (forward-line 1)))
    (set-marker end-marker nil)))

(defun codex-ide-renderer-table-rerender (start end table-max-width)
  "Rerender already-rendered markdown tables between START and END.
TABLE-MAX-WIDTH is the effective table width to use for this pass."
  (codex-ide-renderer--without-undo-recording
   (save-excursion
     (let ((inhibit-read-only t)
           (end-marker (copy-marker end t))
           (codex-ide-renderer-table-max-width-override
            table-max-width))
       (goto-char start)
       (while (< (point) (marker-position end-marker))
         (let* ((pos (point))
                (original (get-text-property
                           pos
                           'codex-ide-markdown-table-original))
                (render-width (get-text-property
                               pos
                               'codex-ide-markdown-table-render-width))
                (next (or (next-single-property-change
                           pos
                           'codex-ide-markdown-table-original
                           nil
                           (marker-position end-marker))
                          (marker-position end-marker))))
           (cond
            ((and original
                  (not (equal render-width table-max-width)))
             (if-let* ((rendered (codex-ide-renderer-table--display-string
                                  (split-string original "\n" t))))
                 (let ((read-only-table
                        (codex-ide-renderer--fully-read-only-region-p
                         pos
                         next)))
                   (delete-region pos next)
                   (goto-char pos)
                   (insert rendered)
                   (add-text-properties
                    pos
                    (point)
                    `(codex-ide-markdown t
                                         codex-ide-markdown-table-original ,original
                                         codex-ide-markdown-table-render-width
                                         ,table-max-width))
                   (when read-only-table
                     (codex-ide-renderer-freeze-region pos (point))))
               (goto-char next)))
            (t
             (goto-char next)))))
       (set-marker end-marker nil)))))

(provide 'codex-ide-renderer-table)

;;; codex-ide-renderer-table.el ends here
