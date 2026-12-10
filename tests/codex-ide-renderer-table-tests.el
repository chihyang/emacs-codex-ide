;;; codex-ide-renderer-table-tests.el --- Tests for markdown tables -*- lexical-binding: t; -*-

;;; Commentary:

;; Coverage for `codex-ide-renderer-table': box tables, wrapping, and
;; re-rendering on resize.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'subr-x)
(require 'codex-ide-test-fixtures)
(require 'codex-ide)

(ert-deftest codex-ide-renderer-table-wraps-wide-tables-with-unicode-box ()
  (with-temp-buffer
    (let ((codex-ide-renderer-table-max-width 50)
          (codex-ide-renderer-table-max-cell-width 24)
          (codex-ide-renderer-table-min-cell-width 8)
          (unicode-box-p
           (codex-ide-renderer-table--unicode-box-safe-p)))
      (insert "| Commit | Date | Summary |\n")
      (insert "| --- | --- | --- |\n")
      (insert "| `8a1c3c8` | 2026-04-30 | Added richer incremental markdown rendering that wraps across several visual table rows. |\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (let ((rendered (buffer-string)))
        (should (string-prefix-p (if unicode-box-p "┌" "+") rendered))
        (should (string-match-p (if unicode-box-p "^├" "^+") rendered))
        (should (string-match-p (if unicode-box-p "^└" "^+") rendered))
        (should (string-match-p
                 (concat "^" (if unicode-box-p "│" "|")
                         " 8a1c3c8 " (if unicode-box-p "│" "|")
                         " 2026-04-30 " (if unicode-box-p "│" "|")
                         " Added richer")
                 rendered))
        (should (string-match-p
                 (concat "^" (if unicode-box-p "│" "|")
                         "         " (if unicode-box-p "│" "|")
                         "            " (if unicode-box-p "│" "|")
                         " incremental markdown")
                 rendered))
        (dolist (line (split-string rendered "\n" t))
          (should (<= (string-width line) 50)))))
    (goto-char (point-min))
    (search-forward "8a1c3c8")
    (should (get-text-property (match-beginning 0) 'codex-ide-markdown))
    (should (get-text-property (point-min) 'codex-ide-markdown-table-original))))

(ert-deftest codex-ide-renderer-table-falls-back-from-wide-unicode-box-characters ()
  (with-temp-buffer
    (let ((codex-ide-renderer-table-max-width 50)
          (codex-ide-renderer-table-max-cell-width 24)
          (codex-ide-renderer-table-min-cell-width 8)
          (original-char-width (symbol-function 'char-width))
          (box-characters (string-to-list "─│┌┐└┘├┤┬┴┼")))
      (cl-letf (((symbol-function 'char-width)
                 (lambda (char)
                   (if (memq char box-characters)
                       2
                     (funcall original-char-width char)))))
        (insert "| Commit | Date | Summary |\n")
        (insert "| --- | --- | --- |\n")
        (insert "| `8a1c3c8` | 2026-04-30 | Added richer incremental markdown rendering that wraps across several visual table rows. |\n")
        (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
        (let ((rendered (buffer-string)))
          (should (string-prefix-p "+" rendered))
          (should (string-match-p
                   "^| 8a1c3c8 | 2026-04-30 | Added richer"
                   rendered))
          (dolist (line (split-string rendered "\n" t))
            (should (<= (string-width line) 50))))))))

(ert-deftest codex-ide-renderer-table-wrapping-preserves-file-link-buttons ()
  (with-temp-buffer
    (let ((codex-ide-renderer-table-max-width 42)
          (codex-ide-renderer-table-max-cell-width 20)
          (codex-ide-renderer-table-min-cell-width 8))
      (insert "| File | Summary |\n")
      (insert "| --- | --- |\n")
      (insert "| [`foo.el`](/tmp/foo.el#L3C2) | This wrapped cell keeps the file link active. |\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (should (string-prefix-p
               (if (codex-ide-renderer-table--unicode-box-safe-p)
                   "┌"
                 "+")
               (buffer-string)))
      (goto-char (point-min))
      (search-forward "foo.el")
      (let ((pos (match-beginning 0)))
        (should (button-at pos))
        (should (equal (get-text-property pos 'codex-ide-path) "/tmp/foo.el"))
        (should (equal (get-text-property pos 'codex-ide-line) 3))
        (should (equal (get-text-property pos 'codex-ide-column) 2))))))

(ert-deftest codex-ide-renderer-table-width-uses-rendered-link-label ()
  (with-temp-buffer
    (let ((codex-ide-renderer-table-max-width 20)
          (codex-ide-renderer-table-max-cell-width nil))
      (insert "| File | Note |\n")
      (insert "| --- | --- |\n")
      (insert "| [`foo.el`](/tmp/some/really/long/path/foo.el#L3C2) | ok |\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (let ((rendered (buffer-string)))
        (should (string-match-p "^. foo\\.el . ok" rendered))
        (should-not (string-match-p (regexp-quote "[`foo.el`]") rendered))))
    (goto-char (point-min))
    (search-forward "foo.el")
    (should (button-at (match-beginning 0)))))

(ert-deftest codex-ide-renderer-table-render-width-can-use-window-sized-override ()
  (with-temp-buffer
    (let ((codex-ide-renderer-table-max-width nil)
          (codex-ide-renderer-table-max-cell-width nil)
          (codex-ide-renderer-table-min-cell-width 6)
          (codex-ide-renderer-table-max-width-override 38))
      (insert "| File | Summary |\n")
      (insert "| --- | --- |\n")
      (insert "| [`foo.el`](/tmp/foo.el#L3C2) | This is a long table cell that should wrap after width constraining. |\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (should (string-prefix-p
               (if (codex-ide-renderer-table--unicode-box-safe-p)
                   "┌"
                 "+")
               (buffer-string)))
      (should (equal (get-text-property
                      (point-min)
                      'codex-ide-markdown-table-render-width)
                     38))
      (goto-char (point-min))
      (search-forward "foo.el")
      (should (button-at (match-beginning 0))))))

(ert-deftest codex-ide-renderer-table-width-override-supersedes-static-cap ()
  (let ((codex-ide-renderer-table-max-width 20)
        (codex-ide-renderer-table-max-cell-width nil)
        (codex-ide-renderer-table-min-cell-width 6))
    (should (equal (codex-ide-renderer-table--constrain-widths
                    '(30)
                    40)
                   '(30)))))

(ert-deftest codex-ide-renderer-table-rerenders-existing-table-for-new-width ()
  (with-temp-buffer
    (let ((codex-ide-renderer-table-max-width nil)
          (codex-ide-renderer-table-max-cell-width nil)
          (codex-ide-renderer-table-min-cell-width 6)
          (codex-ide-renderer-table-max-width-override 120))
      (insert "| File | Summary |\n")
      (insert "| --- | --- |\n")
      (insert "| [`foo.el`](/tmp/foo.el#L3C2) | This is a long table cell that should wrap after rerendering. |\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (let ((lines (count-lines (point-min) (point-max))))
        (codex-ide-renderer-table-rerender (point-min) (point-max) 38)
        (should (> (count-lines (point-min) (point-max)) lines)))
      (should (string-prefix-p
               (if (codex-ide-renderer-table--unicode-box-safe-p)
                   "┌"
                 "+")
               (buffer-string)))
      (should (equal (get-text-property
                      (point-min)
                      'codex-ide-markdown-table-render-width)
                     38))
      (goto-char (point-min))
      (search-forward "foo.el")
      (should (button-at (match-beginning 0))))))

(ert-deftest codex-ide-renderer-table-layout-window-prefers-selected-window ()
  (let ((buffer (get-buffer-create " *codex-ide-renderer-table-selected*")))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (set-window-buffer (selected-window) buffer)
          (let ((selected (selected-window)))
            (split-window-right)
            (should (eq (codex-ide-renderer-table-layout-window buffer)
                        selected))))
      (kill-buffer buffer))))

(ert-deftest codex-ide-renderer-table-window-width-leaves-margin ()
  (let ((buffer (get-buffer-create " *codex-ide-renderer-table-margin*")))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (set-window-buffer (selected-window) buffer)
          (let ((codex-ide-renderer-table-window-margin 4))
            (cl-letf (((symbol-function 'window-max-chars-per-line)
                       (lambda (&rest _) 80))
                      ((symbol-function 'window-font-width)
                       (lambda (&rest _) 10)))
              (should (equal
                       (codex-ide-renderer-table-max-width-for-buffer
                        buffer)
                       76)))))
      (kill-buffer buffer))))

(ert-deftest codex-ide-renderer-table-window-width-counts-table-font-columns ()
  ;; A table font wider than the default one fits fewer columns.
  (let ((buffer (get-buffer-create " *codex-ide-renderer-table-font*")))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (set-window-buffer (selected-window) buffer)
          (let ((codex-ide-renderer-table-window-margin 0))
            (cl-letf (((symbol-function 'window-max-chars-per-line)
                       (lambda (&rest _) 119))
                      ((symbol-function 'window-font-width)
                       (lambda (_window &optional face)
                         (if (eq face 'fixed-pitch) 17 15))))
              (should (equal
                       (codex-ide-renderer-table-max-width-for-buffer
                        buffer)
                       105)))))
      (kill-buffer buffer))))

(ert-deftest codex-ide-renderer-table-shrinks-below-minimum-to-fit ()
  (let ((codex-ide-renderer-table-max-cell-width nil)
        (codex-ide-renderer-table-min-cell-width 8))
    (let ((widths (codex-ide-renderer-table--constrain-widths
                   (make-list 6 20) 50)))
      (should (<= (codex-ide-renderer-table--display-width widths) 50))
      (should (cl-every (lambda (width) (>= width 2)) widths)))))

(ert-deftest codex-ide-renderer-table-wrapped-lines-fit-max-width ()
  (with-temp-buffer
    (let ((codex-ide-renderer-table-max-width nil)
          (codex-ide-renderer-table-max-cell-width nil)
          (codex-ide-renderer-table-min-cell-width 8)
          (codex-ide-renderer-table-max-width-override 40))
      (insert "| A | B | C | D | E |\n")
      (insert "| --- | --- | --- | --- | --- |\n")
      (insert "| alpha beta gamma | delta epsilon | zeta eta theta "
              "| iota kappa | lambda mu nu xi |\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (dolist (line (split-string (buffer-string) "\n" t))
        (should (<= (string-width line) 40))))))

(ert-deftest codex-ide-renderer-table-layout-window-uses-smallest-unselected-window ()
  (let ((buffer (get-buffer-create " *codex-ide-renderer-table-smallest*"))
        (other-buffer (get-buffer-create " *codex-ide-renderer-table-other*")))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (set-window-buffer (selected-window) other-buffer)
          (let* ((wide (split-window-right))
                 (narrow (split-window wide nil 'right)))
            (set-window-buffer wide buffer)
            (set-window-buffer narrow buffer)
            (cl-letf (((symbol-function 'window-body-width)
                       (lambda (window &optional _pixelwise)
                         (if (eq window narrow) 40 100))))
              (should (eq (codex-ide-renderer-table-layout-window buffer)
                          narrow)))))
      (kill-buffer buffer)
      (kill-buffer other-buffer))))

(ert-deftest codex-ide-renderer-table-rerender-is-debounced ()
  (with-temp-buffer
    (let ((buffer (current-buffer))
          (scheduled nil)
          (cancelled nil)
          (timer-1 'codex-ide-renderer-test-timer-1)
          (timer-2 'codex-ide-renderer-test-timer-2))
      (cl-letf (((symbol-function 'run-at-time)
                 (lambda (seconds repeat function buffer width)
                   (let ((timer (if scheduled timer-2 timer-1)))
                     (push (list seconds repeat function buffer width timer)
                           scheduled)
                     timer)))
                ((symbol-function 'timerp)
                 (lambda (object)
                   (memq object (list timer-1 timer-2))))
                ((symbol-function 'cancel-timer)
                 (lambda (timer)
                   (push timer cancelled))))
        (codex-ide-renderer-table--schedule-rerender buffer 80)
        (codex-ide-renderer-table--schedule-rerender buffer 72)
        (should (= (length scheduled) 2))
        (should (equal cancelled (list timer-1)))
        (should (equal codex-ide-renderer-table--pending-rerender-width
                       72))
        (should (eq codex-ide-renderer-table--rerender-timer
                    timer-2))))))

(ert-deftest codex-ide-renderer-table-renders-indented-pipe-tables ()
  (with-temp-buffer
    (insert "Indented table inside a list item:\n\n    | Remote | Branch | Purpose |\n    | --- | --- | --- |\n    | upstream | main | PR base |\n    | fork | topic-branch | PR head |\n")
    ;; Without Unicode box characters the box is drawn in ASCII.
    (cl-letf (((symbol-function 'codex-ide-renderer-table--unicode-box-safe-p)
               #'ignore))
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t))
    (should (string-match-p
             (concat "^    \\+----------\\+--------------\\+---------\\+\n"
                     "    | Remote   | Branch       | Purpose |\n"
                     "    \\+----------\\+--------------\\+---------\\+\n"
                     ;; Rows that fit on one line have no lines between.
                     "    | upstream | main         | PR base |\n"
                     "    | fork     | topic-branch | PR head |\n"
                     "    \\+----------\\+--------------\\+---------\\+\n")
             (buffer-string)))
    (should-not (string-match-p "^    |   | Remote" (buffer-string)))))

(ert-deftest codex-ide-renderer-table-makes-web-links-buttons ()
  (with-temp-buffer
    (insert "| Site | Note |\n")
    (insert "| --- | --- |\n")
    (insert "| [Emacs](https://www.gnu.org/software/emacs/) | home |\n")
    (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
    (goto-char (point-min))
    (search-forward "Emacs")
    (let ((button (button-at (match-beginning 0))))
      (should button)
      (should (equal (button-get button 'codex-ide-url)
                     "https://www.gnu.org/software/emacs/")))))

(ert-deftest codex-ide-renderer-table-link-targets-keep-balanced-parens ()
  (with-temp-buffer
    (insert "| Page | Note |\n")
    (insert "| --- | --- |\n")
    (insert "| [Lisp](https://en.wikipedia.org/wiki/Lisp_(language)) | wiki |\n")
    (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
    (should-not (string-match-p "language" (buffer-string)))
    (goto-char (point-min))
    (search-forward "Lisp")
    (should (equal (get-text-property (match-beginning 0) 'codex-ide-url)
                   "https://en.wikipedia.org/wiki/Lisp_(language)"))))

(ert-deftest codex-ide-renderer-table-tables-share-one-look ()
  ;; A table that fits and one that wraps are the same box; only a table
  ;; with a row on several lines has lines between its rows.
  (cl-letf (((symbol-function 'codex-ide-renderer-table--unicode-box-safe-p)
             #'ignore))
    (with-temp-buffer
      (let ((codex-ide-renderer-table-max-width 22)
            (codex-ide-renderer-table-max-cell-width nil)
            (codex-ide-renderer-table-min-cell-width 4))
        (insert "| A | B |\n| --- | --- |\n| one | two |\n| three | four |\n\n")
        (insert "| A | B |\n| --- | --- |\n| one | a cell that wraps |\n| three | four |\n")
        (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
        (let ((tables (split-string (buffer-string) "\n\n" t))
              (borders (lambda (table)
                         (cl-count-if (lambda (line) (string-prefix-p "+" line))
                                      (split-string table "\n" t)))))
          (should (= (length tables) 2))
          (dolist (table tables)
            (should (string-prefix-p "+" table))
            (should (string-match-p "^\\+[-+]+\\+\\'" (string-trim-right table))))
          ;; Borders: top, under the header, bottom; plus one between
          ;; the two body rows of the wrapping table.
          (should (= (funcall borders (nth 0 tables)) 3))
          (should (= (funcall borders (nth 1 tables)) 4)))))))

(ert-deftest codex-ide-renderer-table-line-break-keeps-text-that-fits ()
  (should (= (codex-ide-renderer-table--line-break "PR base" 7) 7))
  (should (= (codex-ide-renderer-table--line-break "PR base x" 7) 7))
  (should (= (codex-ide-renderer-table--line-break "PR base" 6) 2)))

(ert-deftest codex-ide-renderer-table-resizing-keeps-positions-in-their-cells ()
  ;; A narrower window wraps the first row onto more lines, so later rows
  ;; move; point and window start follow their cells, not their lines.
  (let ((buffer (generate-new-buffer " *table-resize*")))
    (unwind-protect
        (save-window-excursion
          (set-window-buffer (selected-window) buffer)
          (with-current-buffer buffer
            (let ((codex-ide-renderer-table-max-width 60)
                  (codex-ide-renderer-table-max-cell-width nil)
                  (codex-ide-renderer-table-min-cell-width 4)
                  (word-at (lambda (pos)
                             (save-excursion
                               (goto-char pos)
                               (skip-chars-forward " │|")
                               (buffer-substring (point) (+ (point) 4))))))
              (insert "| Page | Note |\n| --- | --- |\n")
              (insert "| [docs](https://example.com/one) | alpha beta gamma delta epsilon |\n")
              (insert "| [docs](https://example.com/one) | SECOND cell |\n")
              (insert "| last | THIRD |\n")
              (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
              (let ((lines (count-lines (point-min) (point-max))))
                ;; Point inside the second row's link, window start on
                ;; the last row.
                (goto-char (point-min))
                (search-forward "docs")
                (search-forward "docs")
                (set-window-point (selected-window) (- (point) 2))
                (set-window-start (selected-window)
                                  (save-excursion
                                    (search-forward "last")
                                    (line-beginning-position)))
                (codex-ide-renderer-table--perform-rerender buffer 26)
                (should (> (count-lines (point-min) (point-max)) lines))
                (let ((point (window-point (selected-window))))
                  (should (equal (buffer-substring (- point 2) (+ point 2)) "docs"))
                  (should (equal (get-text-property point 'codex-ide-url)
                                 "https://example.com/one")))
                (should (equal (funcall word-at (window-start (selected-window)))
                               "last"))
                ;; Point inside a plain cell, back to the wide layout.
                (goto-char (point-min))
                (search-forward "SECOND")
                (set-window-point (selected-window) (- (point) 4))
                (codex-ide-renderer-table--perform-rerender buffer 60)
                (should (= (count-lines (point-min) (point-max)) lines))
                (let ((point (window-point (selected-window))))
                  (should (equal (buffer-substring point (+ point 4)) "COND")))
                (should (equal (funcall word-at (window-start (selected-window)))
                               "last"))))))
      (kill-buffer buffer))))

(ert-deftest codex-ide-renderer-table-resizing-keeps-point-in-padding-and-empty-cells ()
  (let ((buffer (generate-new-buffer " *table-padding*")))
    (unwind-protect
        (save-window-excursion
          (set-window-buffer (selected-window) buffer)
          (with-current-buffer buffer
            (let ((codex-ide-renderer-table-max-width 60)
                  (codex-ide-renderer-table-max-cell-width nil)
                  (codex-ide-renderer-table-min-cell-width 4))
              (insert "| Key | Value | Note |\n| --- | --- | --- |\n")
              (insert "| alpha beta gamma delta | x | first |\n")
              (insert "| k | | EMPTY |\n")
              (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
              (let ((cell-at (lambda ()
                               (get-text-property (window-point (selected-window))
                                                  'codex-ide-table-cell))))
                ;; Point in the empty cell of the last row.
                (goto-char (point-min))
                (search-forward "EMPTY")
                (goto-char (match-beginning 0))
                (skip-chars-backward " ")
                (backward-char 1)
                (skip-chars-backward " ")
                (set-window-point (selected-window) (point))
                (should (equal (funcall cell-at) '(2 . 1)))
                (codex-ide-renderer-table--perform-rerender buffer 24)
                (should (equal (funcall cell-at) '(2 . 1)))
                ;; Point on the padding after "x".
                (goto-char (point-min))
                (search-forward " x ")
                (set-window-point (selected-window) (1- (point)))
                (codex-ide-renderer-table--perform-rerender buffer 60)
                (should (equal (funcall cell-at) '(1 . 1)))
                (should (eq (char-before (window-point (selected-window))) ?x))))))
      (kill-buffer buffer))))

(ert-deftest codex-ide-renderer-table-resizing-keeps-point-in-a-later-table ()
  ;; The first table changes height, which moves the second; point in the
  ;; second stays where it was.
  (let ((buffer (generate-new-buffer " *two-tables*")))
    (unwind-protect
        (save-window-excursion
          (set-window-buffer (selected-window) buffer)
          (with-current-buffer buffer
            (let ((codex-ide-renderer-table-max-width 60)
                  (codex-ide-renderer-table-max-cell-width nil)
                  (codex-ide-renderer-table-min-cell-width 4))
              (insert "| A | B |\n| --- | --- |\n")
              (insert "| alpha beta gamma delta epsilon | x |\n\nBetween.\n\n")
              (insert "| C | D |\n| --- | --- |\n| one | TARGET |\n")
              (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
              (goto-char (point-min))
              (search-forward "TARGET")
              (set-window-point (selected-window) (- (point) 3))
              (dolist (width '(20 60 20))
                (codex-ide-renderer-table--perform-rerender buffer width)
                (let ((point (window-point (selected-window))))
                  (should (equal (buffer-substring-no-properties
                                  (- point 3) (+ point 3))
                                 "TARGET")))))))
      (kill-buffer buffer))))

(ert-deftest codex-ide-renderer-table-links-show-labels-whatever-url-hiding ()
  ;; Links in cells show their labels only, so showing or hiding link
  ;; targets leaves tables as they are.
  (with-temp-buffer
    (insert "| Page | Note |\n")
    (insert "| --- | --- |\n")
    (insert "| [docs](https://example.com/a/very/long/path) | ok |\n")
    (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
    (let ((rendered (buffer-string)))
      (should-not (string-match-p "example\\.com" rendered))
      (dolist (hide '(-1 1))
        (codex-ide-renderer-toggle-url-hiding hide)
        (should (equal (buffer-string) rendered))
        (should (equal (codex-ide-test-shown-string)
                       (substring-no-properties rendered)))))
    (goto-char (point-min))
    (search-forward "docs")
    (should (equal (get-text-property (match-beginning 0) 'codex-ide-link-address)
                   "https://example.com/a/very/long/path"))))

(provide 'codex-ide-renderer-table-tests)

;;; codex-ide-renderer-table-tests.el ends here
