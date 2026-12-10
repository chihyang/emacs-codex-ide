;;; codex-ide-renderer-math-tests.el --- Tests for math snippets -*- lexical-binding: t; -*-

;;; Commentary:

;; Coverage for finding and marking math formulas.  Their place in the
;; markdown renderer is covered in `codex-ide-renderer-tests'.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'codex-ide-renderer-math)

(defun codex-ide-renderer-math-test--latex (text)
  "Mark TEXT's math and return the formulas' (LATEX DISPLAY) pairs."
  (with-temp-buffer
    (insert text)
    (codex-ide-renderer-math-mark-region (point-min) (point-max))
    (mapcar (lambda (formula)
              (list (plist-get formula :latex)
                    (and (plist-get formula :display) t)))
            (codex-ide-renderer-math-in-region (point-min) (point-max)))))

(ert-deftest codex-ide-renderer-math-finds-each-delimiter-style ()
  (should (equal (codex-ide-renderer-math-test--latex
                  "a $x_i$ b \\(y\\) c\n\n$$\n\\sum_i a_i\n$$\n\n\\[z\\]\n")
                 '(("x_i" nil) ("y" nil) ("\n\\sum_i a_i\n" t) ("z" t)))))

(ert-deftest codex-ide-renderer-math-follows-pandoc-dollar-rules ()
  (should-not (codex-ide-renderer-math-test--latex "Costs $5 and $10 today.\n"))
  (should-not (codex-ide-renderer-math-test--latex "Pay $ 5 or $ 6.\n"))
  (should (equal (codex-ide-renderer-math-test--latex
                  "Price $5 and $x_i + y$ here.\n")
                 '(("x_i + y" nil)))))

(ert-deftest codex-ide-renderer-math-ignores-escaped-delimiters ()
  (should-not (codex-ide-renderer-math-test--latex "Use \\$x\\$ literally.\n"))
  (should (equal (codex-ide-renderer-math-test--latex "$a \\$ b$\n")
                 '(("a \\$ b" nil)))))

(ert-deftest codex-ide-renderer-math-keeps-display-math-within-a-paragraph ()
  (should-not (codex-ide-renderer-math-test--latex "$$\nx\n\ny\n$$\n"))
  (should-not (codex-ide-renderer-math-test--latex "a $x\ny$ b\n")))

(ert-deftest codex-ide-renderer-math-skips-rendered-text ()
  (with-temp-buffer
    (insert "`$x$` and $y$\n")
    (put-text-property 1 6 'codex-ide-markdown t)
    (codex-ide-renderer-math-mark-region (point-min) (point-max))
    (should (equal (mapcar (lambda (f) (plist-get f :latex))
                           (codex-ide-renderer-math-in-region
                            (point-min) (point-max)))
                   '("y")))))

(ert-deftest codex-ide-renderer-math-at-returns-bounds-and-delimiters ()
  (with-temp-buffer
    (insert "a $x$$y$ b")
    (codex-ide-renderer-math-mark-region (point-min) (point-max))
    (let ((first (codex-ide-renderer-math-at 4))
          (second (codex-ide-renderer-math-at 7)))
      (should (equal (list (plist-get first :start) (plist-get first :end)
                           (plist-get first :open) (plist-get first :close))
                     '(3 6 "$" "$")))
      (should (equal (list (plist-get second :start) (plist-get second :end))
                     '(6 9))))
    (should-not (codex-ide-renderer-math-at 1))))

(ert-deftest codex-ide-renderer-math-runs-hook-for-each-formula ()
  (let ((seen nil))
    (with-temp-buffer
      (insert "$a$ and \\[b\\]")
      (let ((codex-ide-renderer-math-functions
             (list (lambda (start end info)
                     (push (list start end (plist-get info :latex)) seen)))))
        (codex-ide-renderer-math-mark-region (point-min) (point-max))))
    (should (equal (nreverse seen) '((1 4 "a") (9 14 "b"))))))

(ert-deftest codex-ide-renderer-math-open-block-end-reports-streaming-state ()
  (with-temp-buffer
    (insert "$$\nx\n")
    (goto-char (point-min))
    (should (eq (codex-ide-renderer-math-open-block-end (point-max)) 'pending))
    (goto-char (point-max))
    (insert "$$\nafter\n")
    (goto-char (point-min))
    (should (= (codex-ide-renderer-math-open-block-end (point-max))
               (progn (search-forward "after") (match-beginning 0))))
    (erase-buffer)
    (insert "$$\nx\n\nnot math\n")
    (goto-char (point-min))
    (should-not (codex-ide-renderer-math-open-block-end (point-max)))
    (erase-buffer)
    (insert "inline $$x$$ only\n")
    (goto-char (point-min))
    (should-not (codex-ide-renderer-math-open-block-end (point-max)))))

(ert-deftest codex-ide-renderer-math-leaves-skill-mentions-alone ()
  (should-not (codex-ide-renderer-math-test--latex "Try $a,$b first.\n"))
  (should-not (codex-ide-renderer-math-test--latex "Use $skill-a/$skill-b.\n"))
  (should-not (codex-ide-renderer-math-test--latex "Use $plan and $commit.\n"))
  (should (equal (codex-ide-renderer-math-test--latex "Then $x$, and $y$.\n")
                 '(("x" nil) ("y" nil)))))

(ert-deftest codex-ide-renderer-math-open-block-end-skips-inline-code ()
  (with-temp-buffer
    (insert "Use `$$` and `\\[` now.\nmore\n")
    (goto-char (point-min))
    (should-not (codex-ide-renderer-math-open-block-end (point-max)))))

(ert-deftest codex-ide-renderer-math-clear-removes-marks-and-drawing ()
  (with-temp-buffer
    (insert "a $x$ b")
    (let ((codex-ide-renderer-math-functions
           (list (lambda (start end _info)
                   (put-text-property start end 'display "X")
                   (overlay-put (make-overlay start end)
                                'codex-ide-markdown-math t)))))
      (codex-ide-renderer-math-mark-region (point-min) (point-max)))
    (let ((other (make-overlay 1 2)))
      (codex-ide-renderer-math-clear (point-min) (point-max))
      (should (equal (buffer-string) "a $x$ b"))
      (should-not (text-property-not-all (point-min) (point-max) 'display nil))
      (should-not (text-property-not-all (point-min) (point-max)
                                         'codex-ide-markdown-math nil))
      (should (equal (overlays-in (point-min) (point-max)) (list other))))))

(ert-deftest codex-ide-renderer-math-source-string-turns-formulas-into-latex ()
  (let ((string (concat (propertize "a " 'display "A")
                        (propertize "$x$" 'codex-ide-markdown-math '(:latex "x")
                                    'display "IMG" 'help-echo "$x$"))))
    (setq string (codex-ide-renderer-math-source-string string))
    (should (equal (substring-no-properties string) "a $x$"))
    (should (equal (get-text-property 0 'display string) "A"))
    (should-not (get-text-property 2 'display string))
    (should-not (get-text-property 2 'help-echo string))
    (should-not (get-text-property 2 'codex-ide-markdown-math string))))

(provide 'codex-ide-renderer-math-tests)

;;; codex-ide-renderer-math-tests.el ends here
